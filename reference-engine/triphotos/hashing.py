"""Task 5 — perceptual hashing with original/thumbnail fallback.

Decision 4/9: photos are hashed from the original file when it exists on disk,
otherwise from Photos' cached derivative (thumbnail).  The source actually
used is always reported — ``hash_source`` is one of ``original``,
``thumbnail`` or ``none``, never a silent lie.  Videos are never hashed.

Hashes are cached in a JSON file keyed by uuid + content fingerprint
(mtime/size of the source), so a rescan of an unchanged library recomputes
nothing.
"""

from __future__ import annotations

import json
import os
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional, Sequence

from .reader import Asset

ORIGINAL = "original"
THUMBNAIL = "thumbnail"
NONE = "none"

#: derivative/thumbnail locations inside a .photoslibrary bundle
DERIVATIVE_DIRS = ("resources/derivatives", "resources/renders")
#: thumbnail variants Photos caches next to the full-size derivative
THUMB_SUFFIXES = ("_1_105_c.jpeg", "_1_100_o.jpeg", "_1_201_a.jpeg", "_1_101_o.jpeg")

_heif_registered = False


def _ensure_heif() -> None:
    """Teach PIL to open HEIC/HEIF — iPhone photos are HEIC by default.

    pillow-heif registers a Pillow plugin; the call is idempotent.  Missing
    dependency degrades gracefully: the decode failure surfaces as a
    :attr:`HashResult.error`, never a silent skip.
    """
    global _heif_registered
    if _heif_registered:
        return
    try:
        import pillow_heif
    except ImportError:
        return
    pillow_heif.register_heif_opener()
    # AVIF support was split out in pillow-heif 1.6+; older versions lack it
    avif = getattr(pillow_heif, "register_avif_opener", None)
    if avif:
        avif()
    _heif_registered = True


def _default_phash(path: Path) -> str:
    """8x8 perceptual hash of an image file, as a hex string."""
    import imagehash
    from PIL import Image

    _ensure_heif()
    with Image.open(path) as img:
        img = img.convert("RGB")
        return str(imagehash.phash(img))


@dataclass(frozen=True)
class HashResult:
    uuid: str
    phash: Optional[str]
    hash_source: str                     # original | thumbnail | none
    error: Optional[str] = None
    source_path: Optional[str] = None

    @property
    def ok(self) -> bool:
        return self.phash is not None

    def as_dict(self) -> Dict[str, Optional[str]]:
        return {
            "uuid": self.uuid,
            "phash": self.phash,
            "hash_source": self.hash_source,
            "error": self.error,
            "source_path": self.source_path,
        }


def _fingerprint(path: Path) -> str:
    try:
        st = path.stat()
        return f"{int(st.st_mtime)}:{st.st_size}"
    except OSError:
        return "missing"


class HashCache:
    """Persistent, content-addressed hash cache (Decision 4)."""

    def __init__(self, path: Optional[Path] = None):
        self.path = Path(path) if path else None
        self.entries: Dict[str, Dict[str, str]] = {}
        self.hits = 0
        self.misses = 0
        if self.path and self.path.exists():
            try:
                self.entries = json.loads(self.path.read_text())
            except (OSError, ValueError):
                self.entries = {}

    def get(self, uuid: str, fingerprint: str) -> Optional[Dict[str, str]]:
        entry = self.entries.get(uuid)
        if entry and entry.get("fingerprint") == fingerprint:
            self.hits += 1
            return entry
        self.misses += 1
        return None

    def put(self, uuid: str, fingerprint: str, result: HashResult) -> None:
        self.entries[uuid] = {
            "fingerprint": fingerprint,
            "phash": result.phash or "",
            "hash_source": result.hash_source,
        }

    def save(self) -> None:
        if not self.path:
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.entries, indent=0, sort_keys=True))
        os.replace(tmp, self.path)


class Hasher:
    """Hashes photo assets, preferring originals over cached thumbnails."""

    def __init__(self, library: Path,
                 cache: Optional[HashCache] = None,
                 phash_fn: Optional[Callable[[Path], str]] = None,
                 derivative_dirs: Optional[Sequence[str]] = None):
        self.library = Path(library)
        self.cache = cache if cache is not None else HashCache()
        self.phash_fn = phash_fn or _default_phash
        self.derivative_dirs = tuple(derivative_dirs or DERIVATIVE_DIRS)
        self.computed = 0
        self.skipped_videos = 0

    # -- path resolution -------------------------------------------------
    def thumbnail_path(self, uuid: str) -> Optional[Path]:
        """Best-effort lookup of Photos' cached derivative for ``uuid``."""
        for rel in self.derivative_dirs:
            root = self.library / rel
            if not root.is_dir():
                continue
            for suffix in THUMB_SUFFIXES:
                candidate = root / uuid[0] / f"{uuid}{suffix}"
                if candidate.exists():
                    return candidate
            # schema drift tolerance: search one level of buckets
            for bucket in root.iterdir():
                if not bucket.is_dir():
                    continue
                try:
                    for candidate in bucket.glob(f"{uuid}*"):
                        if candidate.is_file() and candidate.suffix.lower() in (
                            ".jpeg", ".jpg", ".png", ".heic"
                        ):
                            return candidate
                except OSError:
                    continue
        return None

    def source_for(self, asset: Asset) -> tuple:
        """(source_kind, path) — original if present on disk, else thumbnail."""
        original = asset.original_path(self.library)
        if original and original.exists() and original.stat().st_size > 0:
            return ORIGINAL, original
        thumb = self.thumbnail_path(asset.uuid)
        if thumb:
            return THUMBNAIL, thumb
        return NONE, None

    # -- hashing ---------------------------------------------------------
    def hash_asset(self, asset: Asset) -> HashResult:
        if asset.is_video:
            # Decision 9: videos are never hashed
            self.skipped_videos += 1
            return HashResult(asset.uuid, None, NONE, error="video skipped")

        source, path = self.source_for(asset)
        if source is NONE or path is None:
            return HashResult(asset.uuid, None, NONE,
                              error="no original on disk and no cached thumbnail")

        fingerprint = f"{source}:{_fingerprint(path)}"
        cached = self.cache.get(asset.uuid, fingerprint)
        if cached is not None:
            return HashResult(asset.uuid, cached.get("phash") or None,
                              cached.get("hash_source") or source,
                              source_path=str(path))

        try:
            digest = self.phash_fn(path)
        except Exception as exc:                     # corrupt / unreadable file
            return HashResult(asset.uuid, None, source, error=f"{type(exc).__name__}: {exc}",
                              source_path=str(path))
        self.computed += 1
        result = HashResult(asset.uuid, digest, source, source_path=str(path))
        self.cache.put(asset.uuid, fingerprint, result)
        return result

    def hash_many(self, assets: Iterable[Asset],
                  progress: Optional[Callable[[int, int], None]] = None,
                  ) -> Dict[str, HashResult]:
        """Hash every *photo* asset; videos are counted and skipped."""
        items = list(assets)
        results: Dict[str, HashResult] = {}
        for i, asset in enumerate(items, 1):
            results[asset.uuid] = self.hash_asset(asset)
            if progress:
                progress(i, len(items))
        self.cache.save()
        return results


def hashes_only(results: Dict[str, HashResult]) -> Dict[str, str]:
    """{uuid: phash} for successfully hashed assets — the grouping input."""
    return {u: r.phash for u, r in results.items() if r.phash}
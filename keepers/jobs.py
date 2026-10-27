"""Task 10a — the scan pipeline: copy -> read -> group -> hash -> suggest.

Runs the whole engine on a background thread so the UI thread stays free,
reports phase-by-phase progress, and persists everything to ``analysis.json``
in the app data dir (Architecture Decision 7).  A scan is resumable:

* the DB copy is skipped if it is newer than the library's live DB and the
  WAL is empty (nothing changed since the last snapshot),
* the hash cache is content-addressed, so re-hashing an unchanged library
  recomputes nothing (``HashCache.hits`` > 0),
* the analysis is written only when the scan finishes, so a crash mid-run
  leaves the previous analysis intact and a fresh scan to redo.

The engine stays importable and testable in isolation; this module only
*drives* it.  ``ScanJob`` is deliberately a plain class with a ``run()``
method (not a thread subclass) so tests can call ``run()`` synchronously.
"""

from __future__ import annotations

import json
import os
import sqlite3
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Dict, List, Optional

from triphotos.copy_db import CopyError, copy_db
from triphotos.grouping import GroupingResult, GroupingSettings, group_assets
from triphotos.hashing import HashCache, Hasher, HashResult
from triphotos.reader import Asset, AssetReader, SchemaError

PHASE_COPY = "copy"
PHASE_READ = "read"
PHASE_GROUP = "group"
PHASE_HASH = "hash"
PHASE_DONE = "done"
PHASE_FAILED = "failed"
PHASE_CANCELLED = "cancelled"

#: raised inside a scan phase when the user closes the library mid-scan
class CancelledError(Exception):
    pass

#: the analysis file name; the review UI and commit flow read from here
ANALYSIS_FILENAME = "analysis.json"


@dataclass
class ScanState:
    """Progress snapshot the UI polls via /api/scan."""

    phase: str = "idle"                    # idle|copy|read|group|hash|score|done|failed
    percent: float = 0.0
    message: str = ""
    counts: Dict[str, int] = field(default_factory=dict)
    errors: List[str] = field(default_factory=list)
    started_at: Optional[float] = None
    finished_at: Optional[float] = None

    @property
    def running(self) -> bool:
        return self.phase in (PHASE_COPY, PHASE_READ, PHASE_GROUP, PHASE_HASH)

    def as_dict(self) -> Dict[str, object]:
        return {
            "phase": self.phase,
            "running": self.running,
            "percent": round(self.percent, 2),
            "message": self.message,
            "counts": dict(self.counts),
            "errors": list(self.errors),
            "started_at": self.started_at,
            "finished_at": self.finished_at,
        }


class ScanJob:
    """Runs one full scan against a library, reporting progress live."""

    def __init__(self, library: Path, db_copy: Path, analysis_path: Path,
                 hash_cache_path: Optional[Path] = None,
                 settings: Optional[GroupingSettings] = None,
                 data_dir: Optional[Path] = None,
                 progress: Optional[Callable[[ScanState], None]] = None,
                 hasher_factory: Optional[Callable[..., Hasher]] = None):
        self.library = Path(library)
        self.db_copy = Path(db_copy)
        self.analysis_path = Path(analysis_path)
        self.hash_cache_path = Path(hash_cache_path) if hash_cache_path else \
            (data_dir and Path(data_dir) / "hash-cache.json")
        self.settings = settings or GroupingSettings()
        self.progress = progress
        self.hasher_factory = hasher_factory
        self.state = ScanState()
        self._hasher: Optional[Hasher] = None
        self._cancel = threading.Event()

    def cancel(self) -> None:
        """Ask the running scan to stop.  The library was closed while it was
        in flight; a daemon thread that kept going would resurrect
        state.scan as running and the UI would keep showing the scan page."""
        self._cancel.set()

    # -- progress --------------------------------------------------------
    def _emit(self, phase: str, percent: float, message: str,
              counts: Optional[Dict[str, int]] = None) -> None:
        self.state.phase = phase
        self.state.percent = percent
        self.state.message = message
        if counts is not None:
            self.state.counts.update(counts)   # phases add, never erase
        if self.progress:
            self.progress(self.state)

    def _finish(self) -> None:
        self.state.finished_at = time.time()
        self._emit(PHASE_DONE, 100.0, "Scan complete", self.state.counts)

    def _fail(self, message: str) -> None:
        self.state.phase = PHASE_FAILED
        self.state.message = message
        self.state.finished_at = time.time()
        self.state.errors.append(message)
        if self.progress:
            self.progress(self.state)

    # -- pipeline --------------------------------------------------------
    def run(self) -> ScanState:
        """Execute the full scan; returns the final :class:`ScanState`."""
        try:
            self.state.started_at = time.time()
            self._emit(PHASE_COPY, 0.0, "Copying the library database…")

            assets = self._read()
            hashes = self._hash(assets)
            result = self._group(assets, hashes)
            self._write_analysis(assets, result, hashes)
            self._finish()
        except (CopyError, SchemaError, sqlite3.Error, OSError) as exc:
            self._fail(str(exc))
        except CancelledError:
            self._emit(PHASE_CANCELLED, 0.0, "Scan cancelled — library closed")
            self._fail("scan cancelled: the library was closed")
        except Exception as exc:                    # defensive: never lose the UI
            self._fail(f"unexpected error: {type(exc).__name__}: {exc}")
        return self.state

    # -- phases ----------------------------------------------------------
    def _copy(self) -> None:
        if self._cancel.is_set():
            raise CancelledError("scan cancelled")
        live = self.library / "database" / "Photos.sqlite"
        # resumable: a copy at least as new as the live DB with a drained WAL
        # means nothing changed since the last snapshot — skip the 756 MB copy
        if self.db_copy.exists() and live.exists():
            wal = live.with_name(live.name + "-wal")
            fresh = (self.db_copy.stat().st_mtime >= live.stat().st_mtime
                     and not wal.exists())
            if fresh:
                return
        copy_db(self.library, self.db_copy, checkpoint=True)

    def _read(self) -> List[Asset]:
        self._copy()
        if self._cancel.is_set():
            raise CancelledError("scan cancelled")
        self._emit(PHASE_READ, 5.0, "Reading the library…")
        reader = AssetReader(self.db_copy, library_path=self.library)
        assets = reader.read_all()
        self._emit(PHASE_READ, 20.0, f"Read {len(assets)} assets",
                   {"assets": len(assets)})
        return assets

    def _group(self, assets: List[Asset],
               hashes: Dict[str, HashResult]) -> GroupingResult:
        if self._cancel.is_set():
            raise CancelledError("scan cancelled")
        self._emit(PHASE_GROUP, 76.0, "Grouping by time, bursts and hashes…")
        phashes = {u: r.phash for u, r in hashes.items() if r.phash}
        result = group_assets(assets, self.settings, phashes)
        n_groups = len(result.groups)
        n_ungrouped = len(result.ungrouped_uuids) + len(result.undated_uuids)
        self._emit(PHASE_GROUP, 84.0,
                   f"Found {n_groups} candidate groups",
                   {"groups": n_groups, "ungrouped": n_ungrouped})
        return result

    def _hash(self, assets: List[Asset]) -> Dict[str, HashResult]:
        self._emit(PHASE_HASH, 25.0, "Computing perceptual hashes…")
        cache = HashCache(self.hash_cache_path)
        hasher = (self.hasher_factory(cache=cache, library=self.library)
                  if self.hasher_factory
                  else Hasher(self.library, cache=cache))

        photos = [a for a in assets if a.is_photo]

        def step(done: int, total: int) -> None:
            if self._cancel.is_set():
                raise CancelledError("scan cancelled")
            frac = done / max(1, total)
            self._emit(PHASE_HASH, 25.0 + 50.0 * frac,
                       f"Hashing {done}/{total} photos…",
                       {"hashed": hasher.computed, "cache_hits": cache.hits})

        results = hasher.hash_many(photos, progress=step)
        self._hasher = hasher                 # reused for thumbnail paths
        videos = len(assets) - len(photos)    # Hasher never sees these
        self._emit(PHASE_HASH, 75.0,
                   f"Computed {hasher.computed} hashes, "
                   f"{cache.hits} from cache, {videos} videos skipped",
                   {"hashed": hasher.computed, "cache_hits": cache.hits,
                    "videos": videos})
        return results

    # -- persist ---------------------------------------------------------
    def _write_analysis(self, assets: List[Asset], result: GroupingResult,
                        hashes: Dict[str, HashResult]) -> None:
        if self._cancel.is_set():
            raise CancelledError("scan cancelled")
        self.analysis_path.parent.mkdir(parents=True, exist_ok=True)

        # thumbnails: the review UI needs a way to show each asset.  We point
        # at the original when it exists on disk, else the cached derivative
        # (same resolution order the hasher uses), so the UI can lazy-load.
        hasher = self._hasher or Hasher(self.library)
        thumbs: Dict[str, Optional[str]] = {}
        for a in assets:
            src, path = hasher.source_for(a)
            thumbs[a.uuid] = str(path) if path is not None else None

        analysis = {
            "library": str(self.library),
            "db_copy": str(self.db_copy),
            "settings": {
                "tight_seconds": self.settings.tight_seconds,
                "loose_seconds": self.settings.loose_seconds,
                "phash_max_distance": self.settings.phash_max_distance,
            },
            "generated_at": time.time(),
            "assets": {a.uuid: self._asset_dict(a) for a in assets},
            "thumbnails": thumbs,
            "groups": [g.as_dict() for g in result.groups],
            "ungrouped_uuids": result.ungrouped_uuids,
            "undated_uuids": result.undated_uuids,
            "hashes": {u: h.as_dict() for u, h in hashes.items()},
        }
        tmp = self.analysis_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(analysis, indent=1))
        os.replace(tmp, self.analysis_path)

    @staticmethod
    def _asset_dict(a: Asset) -> Dict[str, object]:
        return {
            "uuid": a.uuid,
            "kind": a.kind,
            "date_created": a.date_created.isoformat() if a.date_created else None,
            "tz_offset": a.tz_offset,
            "width": a.width,
            "height": a.height,
            "latitude": a.latitude,
            "longitude": a.longitude,
            "favorite": a.favorite,
            "hidden": a.hidden,
            "edited": a.edited,
            "trashed": a.trashed,
            "is_screenshot": a.is_screenshot,
            "filename": a.filename,
            "original_filename": a.original_filename,
            "file_size": a.file_size,
            "burst_id": a.burst_id,
            "directory": a.directory,
        }
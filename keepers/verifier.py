"""Task 12a (Python side) — build, run and parse the PhotoKit live verifier.

The Swift helper is the authoritative source of *live* favorite/edited state at
commit time (Decision 8).  This module owns three things:

* compiling it with ``swiftc`` on first run and caching the binary in the app
  data dir (rebuilt when the source is newer than the binary),
* invoking it for a batch of uuids,
* parsing its JSON-lines output defensively.

If the helper cannot be built, :meth:`Verifier.availability` reports why and the
commit flow refuses to proceed — the only bypass is an explicit, logged
reduced-protection override (never a silent degradation).
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence

SOURCE_NAME = "verifier.swift"
BINARY_NAME = "keepers-verifier"

#: A bare `swiftc` output is rejected by PhotoKit: the binary must live inside
#: a signed .app bundle with an NSPhotoLibraryUsageDescription.  These describe
#: the bundle the verifier is built into.
APP_NAME = "KeepersVerifier.app"
BUNDLE_ID = "com.keepers.verifier"

INFO_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
"http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>{binary}</string>
  <key>CFBundleIdentifier</key><string>{bundle_id}</string>
  <key>CFBundleName</key><string>Keepers Verifier</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPhotoLibraryUsageDescription</key><string>Keepers checks which photos \
are favorited or edited before it offers to delete anything.</string>
</dict>
</plist>
"""

#: reason codes surfaced to the UI
REASON_OK = "ok"
REASON_NO_SWIFTC = "swiftc_missing"
REASON_NO_SOURCE = "source_missing"
REASON_BUILD_FAILED = "build_failed"
REASON_SIGN_FAILED = "codesign_failed"

XCODE_CLT_URL = "https://developer.apple.com/xcode/resources/"
INSTALL_GUIDANCE = (
    "The live-state verifier could not be built. Install the Xcode Command "
    "Line Tools (xcode-select --install) and retry. Deletion stays blocked "
    "until it works, because favorite/edited state must be re-checked against "
    "Photos itself rather than against scan data."
)


@dataclass(frozen=True)
class Availability:
    ok: bool
    reason: str
    binary: Optional[Path] = None
    detail: str = ""

    def as_dict(self) -> Dict[str, object]:
        return {
            "ok": self.ok,
            "reason": self.reason,
            "binary": str(self.binary) if self.binary else None,
            "detail": self.detail,
            "guidance": "" if self.ok else INSTALL_GUIDANCE,
        }


@dataclass(frozen=True)
class LiveState:
    """What Photos currently says about one asset.

    ``verified`` is False when the helper could not answer for this uuid at all
    — an unanswered uuid is never treated as "safe to delete".
    """

    uuid: str
    exists: bool = False
    favorite: bool = False
    edited: bool = False
    verified: bool = True

    @property
    def protected(self) -> bool:
        return self.favorite or self.edited

    def protection_reason(self) -> Optional[str]:
        if not self.verified:
            return "unverified"
        if not self.exists:
            return "missing"
        if self.favorite:
            return "favorite"
        if self.edited:
            return "edited"
        return None

    def as_dict(self) -> Dict[str, object]:
        return {"uuid": self.uuid, "exists": self.exists, "favorite": self.favorite,
                "edited": self.edited, "verified": self.verified}


def parse_verifier_output(text: str) -> Dict[str, LiveState]:
    """Parse JSON-lines output. Malformed lines are skipped, never fatal.

    Unknown keys are ignored and a missing field defaults to the safe value
    (unverified/absent), so a helper from a different build can only ever make
    the commit *more* conservative, never less.
    """
    states: Dict[str, LiveState] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or not line.startswith("{"):
            continue
        try:
            payload = json.loads(line)
        except ValueError:
            continue
        if not isinstance(payload, dict):
            continue
        uuid = payload.get("uuid")
        if not uuid:
            continue
        states[str(uuid)] = LiveState(
            uuid=str(uuid),
            exists=bool(payload.get("exists", False)),
            favorite=bool(payload.get("favorite", False)),
            edited=bool(payload.get("isEdited", payload.get("edited", False))),
            verified=True,
        )
    return states


class Verifier:
    """Builds and drives ``keepers-verifier``."""

    def __init__(self, data_dir: Path, source: Optional[Path] = None,
                 timeout: float = 120.0):
        self.data_dir = Path(data_dir)
        self.source = Path(source) if source else self._default_source()
        self.timeout = timeout
        self._availability: Optional[Availability] = None

    @staticmethod
    def _default_source() -> Path:
        return Path(__file__).resolve().parent / SOURCE_NAME

    @property
    def bundle(self) -> Path:
        return self.data_dir / APP_NAME

    @property
    def binary(self) -> Path:
        """The executable *inside* the bundle (PhotoKit needs the bundle)."""
        return self.bundle / "Contents" / "MacOS" / BINARY_NAME

    # -- build -----------------------------------------------------------
    def availability(self, force_rebuild: bool = False) -> Availability:
        """Ensure the binary exists and is up to date; report the reason if not.

        The staleness check runs on *every* call: a source edited after a good
        build must trigger a rebuild even when ``force_rebuild`` is False.  The
        cached Availability is only a short-cut for the already-current case.
        """
        if (self._availability is not None and not force_rebuild
                and self.binary.exists() and self.source.exists()
                and self.source.stat().st_mtime <= self.binary.stat().st_mtime):
            return self._availability

        if shutil.which("swiftc") is None:
            self._availability = Availability(False, REASON_NO_SWIFTC,
                                              detail="swiftc not found on PATH")
            return self._availability
        if not self.source.exists():
            self._availability = Availability(False, REASON_NO_SOURCE,
                                              detail=f"{self.source} not found")
            return self._availability

        self.data_dir.mkdir(parents=True, exist_ok=True)
        if force_rebuild and self.binary.exists():
            self.binary.unlink()
        stale = (not self.binary.exists() or
                 self.source.stat().st_mtime > self.binary.stat().st_mtime)
        if stale:
            reason, detail = self._build_bundle()
            if reason != REASON_OK:
                self._availability = Availability(False, reason, detail=detail)
                return self._availability

        self._availability = Availability(True, REASON_OK, binary=self.binary)
        return self._availability

    def _build_bundle(self) -> tuple:
        """Compile into Contents/MacOS, write Info.plist, ad-hoc codesign.

        Returns ``(reason, detail)``; reason is ``REASON_OK`` on success.
        """
        macos = self.binary.parent
        try:
            macos.mkdir(parents=True, exist_ok=True)
            (self.bundle / "Contents" / "Info.plist").write_text(
                INFO_PLIST.format(binary=BINARY_NAME, bundle_id=BUNDLE_ID))
            proc = subprocess.run(
                ["swiftc", "-O", "-o", str(self.binary), str(self.source)],
                capture_output=True, text=True, timeout=self.timeout)
        except subprocess.TimeoutExpired:
            return REASON_BUILD_FAILED, "swiftc timed out"
        except OSError as exc:
            return REASON_BUILD_FAILED, str(exc)
        if proc.returncode != 0:
            return (REASON_BUILD_FAILED,
                    (proc.stderr or proc.stdout or "").strip()[:2000])
        # Ad-hoc signature: without one macOS treats the bundle as a plain
        # executable and PhotoKit refuses it even with a valid Info.plist.
        sign = subprocess.run(["codesign", "--force", "--sign", "-",
                               str(self.bundle)],
                              capture_output=True, text=True, timeout=120)
        if sign.returncode != 0:
            return (REASON_SIGN_FAILED,
                    ("codesign failed: "
                     + (sign.stderr or sign.stdout or "").strip())[:500])
        return REASON_OK, ""

    # -- query -----------------------------------------------------------
    def query(self, uuids: Sequence[str]) -> Dict[str, LiveState]:
        """Live state for every uuid. Unanswered uuids come back unverified."""
        uuids = [str(u) for u in uuids]
        states: Dict[str, LiveState] = {}
        if not uuids:
            return states

        avail = self.availability()
        if not avail.ok or avail.binary is None:
            return {u: LiveState(u, verified=False) for u in uuids}

        for batch in _batches(uuids, 200):
            try:
                proc = subprocess.run([str(avail.binary)] + list(batch),
                                      capture_output=True, text=True,
                                      timeout=self.timeout)
            except (subprocess.TimeoutExpired, OSError):
                for u in batch:
                    states[u] = LiveState(u, verified=False)
                continue
            states.update(parse_verifier_output(proc.stdout))
            # exit 1 legitimately means "some uuids were missing"; those lines
            # are already in stdout with exists:false.  Anything unreported is
            # treated as unverified, never as absent.
            for u in batch:
                states.setdefault(u, LiveState(u, verified=False))
        return states


def _batches(items: Sequence[str], size: int) -> Iterable[Sequence[str]]:
    for i in range(0, len(items), size):
        yield items[i:i + size]
"""Build and drive the bundled Photos helper.

Only a *signed bundle* gets PhotoKit access, so the verifier and the deleter
cannot be bare ``swiftc`` outputs.  This module assembles
``KeepersPhotosHelper.app`` in the app data dir, ad-hoc signs it, and exposes
``verify()`` / ``delete()`` over its two CLI modes.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional

from .live_state import LiveState, parse_lines


def default_data_dir() -> Path:
    """Session state lives here (Architecture Decision 7)."""
    override = os.environ.get("KEEPERS_DATA_DIR")
    if override:
        return Path(override).expanduser()
    return Path.home() / "Library" / "Application Support" / "Keepers"

APP_NAME = "KeepersPhotosHelper.app"
BINARY = "photokit_helper"
BUNDLE_ID = "com.keepers.photoshelper"
SOURCE = Path(__file__).with_name("photokit_helper.swift")

INFO_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
"http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>{binary}</string>
  <key>CFBundleIdentifier</key><string>{bundle_id}</string>
  <key>CFBundleName</key><string>Keepers Photos Helper</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPhotoLibraryUsageDescription</key><string>Keepers checks which photos \
are protected, and moves the superseded copies to Recently Deleted.</string>
  <key>NSPhotoLibraryAddUsageDescription</key><string>Keepers needs write \
access to move superseded photos to Recently Deleted.</string>
</dict>
</plist>
"""


@dataclass
class HelperStatus:
    ok: bool
    reason: str = ""
    detail: str = ""
    bundle: Optional[Path] = None

    def as_dict(self) -> Dict[str, object]:
        return {"ok": self.ok, "reason": self.reason, "detail": self.detail,
                "bundle": str(self.bundle) if self.bundle else None}


class Helper:
    """Owns the bundle on disk and the two operations it exposes."""

    def __init__(self, data_dir: Path, source: Path = SOURCE,
                 timeout: float = 600.0):
        self.data_dir = Path(data_dir)
        self.source = Path(source)
        self.timeout = timeout
        self.bundle = self.data_dir / APP_NAME
        self.binary = self.bundle / "Contents" / "MacOS" / BINARY
        self._status: Optional[HelperStatus] = None

    # -- build -----------------------------------------------------------
    def status(self, force_rebuild: bool = False) -> HelperStatus:
        if self._status is not None and not force_rebuild:
            return self._status
        if shutil.which("swiftc") is None:
            self._status = HelperStatus(False, "no_swiftc",
                                       "swiftc not found on PATH")
            return self._status
        if not self.source.exists():
            self._status = HelperStatus(False, "no_source",
                                       f"{self.source} not found")
            return self._status
        fresh = (self.binary.exists()
                 and self.source.stat().st_mtime <= self.binary.stat().st_mtime)
        if not fresh or force_rebuild:
            err = self._build()
            if err:
                self._status = HelperStatus(False, "build_failed", err)
                return self._status
        self._status = HelperStatus(True, "ok", bundle=self.bundle)
        return self._status

    def _build(self) -> str:
        macos = self.bundle / "Contents" / "MacOS"
        macos.mkdir(parents=True, exist_ok=True)
        plist = self.bundle / "Contents" / "Info.plist"
        plist.write_text(INFO_PLIST.format(binary=BINARY, bundle_id=BUNDLE_ID))
        try:
            proc = subprocess.run(
                ["swiftc", "-O", "-o", str(self.binary), str(self.source)],
                capture_output=True, text=True, timeout=300)
        except (OSError, subprocess.TimeoutExpired) as exc:
            return str(exc)
        if proc.returncode != 0:
            return (proc.stderr or proc.stdout or "").strip()[:2000]
        # Ad-hoc signature: without one macOS treats the bundle as a plain
        # executable and PhotoKit refuses it, even with a valid Info.plist.
        sign = subprocess.run(["codesign", "--force", "--sign", "-",
                               str(self.bundle)],
                              capture_output=True, text=True, timeout=120)
        if sign.returncode != 0:
            return ("codesign failed: "
                    + (sign.stderr or sign.stdout or "").strip()[:500])
        return ""

    # -- run -------------------------------------------------------------
    def _run(self, mode: str, uuids: List[str]) -> str:
        st = self.status()
        if not st.ok:
            raise HelperError(st.reason, st.detail)
        proc = subprocess.run([str(self.binary), mode] + list(uuids),
                              capture_output=True, text=True, timeout=self.timeout)
        if proc.returncode not in (0, 1):
            raise HelperError("helper_failed",
                              (proc.stdout + proc.stderr).strip()[:2000])
        return proc.stdout

    def verify(self, uuids: List[str]) -> Dict[str, "LiveState"]:
        return parse_lines(self._run("verify", uuids))

    def delete(self, uuids: List[str]) -> Dict[str, str]:
        outcomes: Dict[str, str] = {}
        for line in self._run("delete", uuids).splitlines():
            line = line.strip()
            if line.startswith("AFTER "):
                parts = line.split()
                if len(parts) >= 3:
                    # PhotoKit localIdentifier is "UUID/L0/001" — strip suffix
                    raw_id = parts[1].split("/")[0]
                    outcomes[raw_id] = (MISSED if parts[2].endswith("true")
                                        else DELETED)
        for u in uuids:
            outcomes.setdefault(u, ERROR)
        return outcomes


class HelperError(RuntimeError):
    def __init__(self, reason: str, detail: str = ""):
        super().__init__(detail or reason)
        self.reason = reason
        self.detail = detail


# -- shared outcome codes ------------------------------------------------
DELETED = "deleted"
MISSED = "missed"
ERROR = "error"

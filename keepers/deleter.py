"""Task 12b — the commit flow: guards, live re-check, batched delete, log.

Order of operations (all of it happens *after* the user confirms):

1. **Right library** — open the chosen library in Photos ourselves and compare
   the visible asset count with the scan count.  Mismatch aborts.
2. **Live state** — every delete candidate is re-checked against PhotoKit via
   the Swift helper (Decision 8).  Favorites, edited items, items that no
   longer exist, and items the helper could not answer for are all skipped and
   reported, unless that specific item carries an explicit override.
3. **Delete** — batched calls to the signed PhotoKit helper bundle (Task 2
   refuted AppleScript: ``delete`` only accepts albums/folders, −10000 on
   media items). ``PHAssetChangeRequest.deleteAssets`` moves items to
   Recently Deleted; Photos remains the only component that modifies the
   library.
4. **Log** — one entry per uuid with an outcome code, appended to
   ``deletion-log.json``.

Nothing in this module deletes anything without ``confirmed=True``.
"""

from __future__ import annotations

import json
import os
import subprocess
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Dict, List, Optional, Sequence

from triphotos.plan import OVERRIDE_PROTECT, OVERRIDE_VIDEO, DeletionPlan

from .helper import Helper, HelperError, default_data_dir
from .live_state import LiveState
from .verifier import Availability, Verifier

BATCH_SIZE = 50
#: how far the visible count may drift from the scan count before we bail
#: tolerance for Photos visible count vs scan count (Decision 8).  Photos'
#: AppleScript `count media items` excludes hidden assets, burst duplicates,
#: and raw sidecars that exist as DB rows, so visible count can be ~20% lower.
COUNT_TOLERANCE_RATIO = 0.25

# outcome codes written to the deletion log
DELETED = "deleted"
MISSED = "missed"
ERROR = "error"
SKIPPED_FAVORITE = "skipped_favorite"
SKIPPED_EDITED = "skipped_edited"
SKIPPED_MISSING = "skipped_missing"
SKIPPED_UNVERIFIED = "skipped_unverified"
ABORTED = "aborted"

# abort reason codes
ABORT_NOT_CONFIRMED = "not_confirmed"
ABORT_PLAN_INVALID = "plan_invalid"
ABORT_VERIFIER_UNAVAILABLE = "verifier_unavailable"
ABORT_LIBRARY_MISMATCH = "library_mismatch"
ABORT_LIBRARY_UNREADABLE = "library_unreadable"
ABORT_EMPTY_PLAN = "nothing_to_delete"


class BridgeError(RuntimeError):
    """The Photos AppleScript bridge could not be used at all."""


class PhotosBridge:
    """Everything that talks to the Photos application.

    Reads (visible count, opening a library) stay on the AppleScript bridge,
    which works fine for those; *deletion* goes through the signed PhotoKit
    helper bundle — AppleScript ``delete`` refuses media items (Task 2).
    """

    def __init__(self, timeout: float = 300.0, helper: Optional[Helper] = None,
                 data_dir: Optional[Path] = None):
        self.timeout = timeout
        self._helper = helper
        self._data_dir = Path(data_dir) if data_dir else None

    @property
    def helper(self) -> Helper:
        if self._helper is None:
            self._helper = Helper(self._data_dir or default_data_dir())
        return self._helper

    def _osascript(self, script: str, *args: str) -> str:
        proc = subprocess.run(["osascript", "-e", script] + list(args),
                              capture_output=True, text=True, timeout=self.timeout)
        if proc.returncode != 0:
            raise BridgeError((proc.stderr or proc.stdout).strip()
                              or "osascript failed")
        return proc.stdout

    def open_library(self, library_path: Path) -> None:
        """Make Photos open *our* library, so we never delete from another one."""
        proc = subprocess.run(["open", "-a", "Photos", str(library_path)],
                              capture_output=True, text=True, timeout=self.timeout)
        if proc.returncode != 0:
            raise BridgeError((proc.stderr or proc.stdout).strip()
                              or "could not open the library in Photos")

    def visible_count(self) -> int:
        raw = self._osascript('tell application "Photos" to count of media items')
        try:
            return int(raw.strip())
        except ValueError:
            raise BridgeError(f"unexpected media count: {raw!r}")

    def app_running(self) -> bool:
        proc = subprocess.run(["pgrep", "-x", "Photos"], capture_output=True)
        return proc.returncode == 0

    def delete_ids(self, uuids: Sequence[str]) -> Dict[str, str]:
        """Move a batch to Recently Deleted via the PhotoKit helper.

        Returns {uuid: deleted|missed|error}.  A helper that cannot even run
        (no swiftc, build/sign failure) raises :class:`BridgeError` so the
        Committer records the whole batch as errors rather than half-deleting.
        """
        if not uuids:
            return {}
        try:
            return self.helper.delete([str(u) for u in uuids])
        except HelperError as exc:
            raise BridgeError(f"photo helper {exc.reason}: {exc.detail}") from exc


@dataclass
class CommitOutcome:
    uuid: str
    outcome: str
    detail: str = ""
    overrides: List[str] = field(default_factory=list)

    def as_dict(self) -> Dict[str, object]:
        return {"uuid": self.uuid, "outcome": self.outcome, "detail": self.detail,
                "overrides": list(self.overrides)}


@dataclass
class CommitReport:
    aborted_reason: Optional[str] = None
    abort_detail: str = ""
    outcomes: List[CommitOutcome] = field(default_factory=list)
    reduced_protection: bool = False
    started_at: float = field(default_factory=time.time)
    finished_at: Optional[float] = None
    library: Optional[str] = None
    planned_delete: int = 0
    estimated_bytes: int = 0
    visible_count: Optional[int] = None
    scan_count: Optional[int] = None
    verifier: Dict[str, object] = field(default_factory=dict)

    @property
    def ok(self) -> bool:
        return self.aborted_reason is None

    @property
    def deleted(self) -> List[str]:
        return [o.uuid for o in self.outcomes if o.outcome == DELETED]

    @property
    def skipped(self) -> List[CommitOutcome]:
        return [o for o in self.outcomes if o.outcome.startswith("skipped")]

    @property
    def failed(self) -> List[CommitOutcome]:
        return [o for o in self.outcomes if o.outcome in (ERROR, MISSED)]

    def as_dict(self) -> Dict[str, object]:
        return {
            "ok": self.ok,
            "aborted_reason": self.aborted_reason,
            "abort_detail": self.abort_detail,
            "library": self.library,
            "planned_delete": self.planned_delete,
            "estimated_bytes": self.estimated_bytes,
            "scan_count": self.scan_count,
            "visible_count": self.visible_count,
            "verifier": dict(self.verifier),
            "reduced_protection": self.reduced_protection,
            "deleted_count": len(self.deleted),
            "skipped_count": len(self.skipped),
            "failed_count": len(self.failed),
            "started_at": self.started_at,
            "finished_at": self.finished_at,
            "outcomes": [o.as_dict() for o in self.outcomes],
        }

    def summary(self) -> str:
        if not self.ok:
            return f"Aborted ({self.aborted_reason}): {self.abort_detail}"
        return (f"{len(self.deleted)} deleted, {len(self.skipped)} skipped, "
                f"{len(self.failed)} failed")


class Committer:
    """Turns a validated plan into Recently-Deleted items, with guard rails."""

    def __init__(self, bridge: PhotosBridge, verifier: Optional[Verifier] = None,
                 data_dir: Optional[Path] = None,
                 batch_size: int = BATCH_SIZE,
                 progress_cb: Optional[Callable[[int, int, int], None]] = None):
        self.bridge = bridge
        self.verifier = verifier
        self.data_dir = Path(data_dir) if data_dir else None
        self.batch_size = batch_size
        #: called as progress_cb(done_batches, total_batches, deleted_so_far)
        self.progress_cb = progress_cb

    # -- guards ----------------------------------------------------------
    def _check_library(self, report: CommitReport, library: Path,
                       scan_count: Optional[int]) -> bool:
        if not library.exists():
            report.aborted_reason = ABORT_LIBRARY_UNREADABLE
            report.abort_detail = f"{library} is not accessible"
            return False
        try:
            self.bridge.open_library(library)
            visible = self.bridge.visible_count()
        except BridgeError as exc:
            report.aborted_reason = ABORT_LIBRARY_UNREADABLE
            report.abort_detail = str(exc)
            return False
        report.visible_count = visible
        report.scan_count = scan_count
        if scan_count:
            drift = abs(visible - scan_count) / max(1, scan_count)
            if drift > COUNT_TOLERANCE_RATIO:
                report.aborted_reason = ABORT_LIBRARY_MISMATCH
                report.abort_detail = (
                    f"Photos shows {visible} items but the scan counted "
                    f"{scan_count} — this is not the library that was reviewed"
                )
                return False
        return True

    def _check_verifier(self, report: CommitReport,
                        reduced_protection: bool) -> bool:
        if self.verifier is None:
            report.verifier = {"ok": False, "reason": "no_verifier_configured"}
            if not reduced_protection:
                report.aborted_reason = ABORT_VERIFIER_UNAVAILABLE
                report.abort_detail = "no live-state verifier configured; " \
                                      "deletion blocked (Decision 8)"
                return False
            # explicit, loud, logged bypass
            report.reduced_protection = True
            report.verifier["reduced_protection"] = True
            return True
        avail: Availability = self.verifier.availability()
        report.verifier = avail.as_dict()
        if avail.ok:
            return True
        if not reduced_protection:
            report.aborted_reason = ABORT_VERIFIER_UNAVAILABLE
            report.abort_detail = avail.detail or avail.reason
            return False
        # explicit, loud, logged bypass (Decision 8)
        report.reduced_protection = True
        report.verifier["reduced_protection"] = True
        return True

    # -- commit ----------------------------------------------------------
    def commit(self, plan: DeletionPlan, *, library: Path,
               scan_count: Optional[int] = None, confirmed: bool = False,
               per_item_overrides: Optional[Dict[str, set]] = None,
               reduced_protection: bool = False,
               dry_run: bool = False) -> CommitReport:
        """Execute ``plan``.  Nothing is deleted unless ``confirmed`` is True."""
        per_item_overrides = per_item_overrides or {}
        report = CommitReport(library=str(library), scan_count=scan_count)
        targets = plan.delete_uuids
        report.planned_delete = len(targets)
        report.estimated_bytes = plan.estimated_bytes

        def finish(result: CommitReport) -> CommitReport:
            result.finished_at = time.time()
            self._log(result)
            return result

        if not confirmed:
            report.aborted_reason = ABORT_NOT_CONFIRMED
            report.abort_detail = "commit requires an explicit confirmation"
            return finish(report)
        if plan.violations:
            report.aborted_reason = ABORT_PLAN_INVALID
            report.abort_detail = (
                "plan has unresolved violations: "
                + ", ".join(sorted({v.code for v in plan.violations})))
            return finish(report)
        if not targets:
            report.aborted_reason = ABORT_EMPTY_PLAN
            report.abort_detail = "the plan contains no items to delete"
            return finish(report)

        if not self._check_verifier(report, reduced_protection):
            return finish(report)
        if not self._check_library(report, Path(library), scan_count):
            return finish(report)

        # ---- live re-check of every candidate (Decision 8) ----
        live: Dict[str, LiveState] = {}
        if self.verifier is not None:
            live = self.verifier.query(targets)

        allowed: List[str] = []
        allowed_overrides: Dict[str, List[str]] = {}
        for uuid in targets:
            overrides = set(per_item_overrides.get(uuid, ())) | set(
                plan.overrides.get(uuid, ()))
            state = live.get(uuid)
            if state is None or not state.verified:
                if self.verifier is None:
                    allowed.append(uuid)          # reduced protection, logged
                    allowed_overrides[uuid] = sorted(overrides)
                    continue
                report.outcomes.append(CommitOutcome(
                    uuid, SKIPPED_UNVERIFIED,
                    "the live verifier did not answer for this item",
                    sorted(overrides)))
                continue
            reason = state.protection_reason()
            if reason in ("favorite", "edited") and OVERRIDE_PROTECT not in overrides:
                report.outcomes.append(CommitOutcome(
                    uuid,
                    SKIPPED_FAVORITE if state.favorite else SKIPPED_EDITED,
                    f"live state says {reason}; protected",
                    sorted(overrides)))
                continue
            if reason == "missing":
                report.outcomes.append(CommitOutcome(
                    uuid, SKIPPED_MISSING, "no longer present in the library",
                    sorted(overrides)))
                continue
            allowed.append(uuid)
            allowed_overrides[uuid] = sorted(overrides)

        if dry_run:
            for uuid in allowed:
                report.outcomes.append(CommitOutcome(
                    uuid, "dry_run", "would delete",
                    allowed_overrides.get(uuid, [])))
            return finish(report)

        # ---- delete in batches through Photos ----
        total_batches = max(1, (len(allowed) + self.batch_size - 1) // self.batch_size)
        deleted_so_far = 0
        for i in range(0, len(allowed), self.batch_size):
            batch = allowed[i:i + self.batch_size]
            try:
                outcomes = self.bridge.delete_ids(batch)
            except BridgeError as exc:
                for uuid in batch:
                    report.outcomes.append(CommitOutcome(
                        uuid, ERROR, str(exc), allowed_overrides.get(uuid, [])))
                if self.progress_cb:
                    self.progress_cb(i // self.batch_size + 1, total_batches,
                                     deleted_so_far)
                continue
            for uuid in batch:
                outcome = outcomes.get(uuid, ERROR)
                report.outcomes.append(CommitOutcome(
                    uuid, outcome, "", allowed_overrides.get(uuid, [])))
                if outcome == DELETED:
                    deleted_so_far += 1
            if self.progress_cb:
                self.progress_cb(i // self.batch_size + 1, total_batches,
                                 deleted_so_far)

        return finish(report)

    # -- log -------------------------------------------------------------
    def _log(self, report: CommitReport) -> None:
        if self.data_dir is None:
            return
        self.data_dir.mkdir(parents=True, exist_ok=True)
        path = self.data_dir / "deletion-log.json"
        entries: List[dict] = []
        if path.exists():
            try:
                loaded = json.loads(path.read_text())
                if isinstance(loaded, list):
                    entries = loaded
            except (OSError, ValueError):
                entries = []
        entries.append(report.as_dict())
        tmp = path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(entries, indent=2))
        os.replace(tmp, path)
        report.verifier["log_path"] = str(path)
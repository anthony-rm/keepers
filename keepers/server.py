"""Task 8 — local HTTP API + shared app state.

The Flask app is deliberately UI-agnostic: the pywebview window embeds it, but
the same API is usable headlessly (``python -m keepers --headless``) and in
tests, so the shell can be swapped without touching engine or UI code
(Architecture Decision 6).
"""

from __future__ import annotations

import json
import os
import socket
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Dict, Optional

from flask import Flask, jsonify, request, send_from_directory

from .helper import default_data_dir
from .jobs import ScanJob, ScanState
from .library import (LibrarySummary, PickerApi, ensure_copy, is_photos_library,
                      summarise)
from .review import ReviewDecisionStore, ReviewModel, validate_settings
from .verifier import Verifier

APP_NAME = "Keepers"
APP_VERSION = "0.1.0"

UI_DIR = Path(__file__).parent / "ui"


@dataclass
class AppState:
    """Mutable state shared between the HTTP handlers and the UI."""

    data_dir: Path = field(default_factory=default_data_dir)
    library_path: Optional[Path] = None
    library_summary: Optional[LibrarySummary] = None
    library_error: Optional[str] = None
    library_state: str = "none"      # none | picking | ready | error
    picker: Optional[PickerApi] = None
    scan: ScanState = field(default_factory=ScanState)
    scan_job: Optional[ScanJob] = None
    scan_thread: Optional[threading.Thread] = None
    #: override the ScanJob class (tests inject a fake hasher through it)
    scan_job_factory: Optional[Callable] = None
    #: the review model, loaded lazily from analysis.json
    review: Optional[ReviewModel] = None
    review_mtime: float = 0.0
    #: the live-state verifier, built lazily on first commit attempt
    #: (tests inject a fake through verifier_factory)
    verifier: Optional[Verifier] = None
    #: override how the verifier is obtained (tests inject a fake)
    verifier_factory: Optional[Callable[[], Verifier]] = None
    #: override the whole commit step (tests inject a fake Committer)
    committer_factory: Optional[Callable] = None
    #: commit state: none | confirming | committing | done | aborted
    commit_state: str = "none"
    commit_report: Optional[Dict[str, Any]] = None
    started_at: float = field(default_factory=time.time)
    pid: int = field(default_factory=os.getpid)
    errors: list = field(default_factory=list)

    def __post_init__(self):
        self.data_dir = Path(self.data_dir)
        try:
            self.data_dir.mkdir(parents=True, exist_ok=True)
        except OSError:
            pass
        self._restore_library()

    def _restore_library(self) -> None:
        """Re-adopt the library chosen in a previous session, if still valid."""
        try:
            data = json.loads(self.library_file.read_text())
        except (OSError, ValueError):
            return
        raw = (data or {}).get("path")
        if not raw:
            return
        from .library import is_photos_library
        path = Path(raw)
        try:
            if is_photos_library(path):
                self.library_path = path
                self.library_state = "ready"
        except OSError:
            return

    def remember_library(self, path: Path) -> None:
        """Persist the choice so a restart keeps it (cleared by close)."""
        try:
            self.library_file.write_text(json.dumps({"path": str(path)}))
        except OSError:
            pass

    def forget_library(self) -> None:
        """Drop the cached choice and everything derived from it.

        Deletes the DB copy, the analysis and the saved review decisions so a
        fresh pick starts clean — this is the 'close the library' action.
        """
        # Stop any scan that was running for the old library first: a daemon
        # thread that keeps calling _scan_progress would otherwise resurrect
        # state.scan as running and the UI would keep showing the scan page
        # long after the library is closed.
        if self.scan_thread is not None and self.scan_thread.is_alive():
            self.scan_job.cancel() if hasattr(self.scan_job, "cancel") else None
        if self.picker is not None:
            self.picker.cancel()   # invalidate any in-flight DB-copy thread
        self.library_path = None
        self.library_summary = None
        self.library_error = None
        self.library_state = "none"
        self.scan = ScanState()
        self.scan_job = None
        self.scan_thread = None
        self.review = None
        self.review_mtime = 0.0
        self.commit_state = "none"
        self.commit_report = None
        for name in ("library.json", "analysis.json", "review.json",
                     "Photos.sqlite", "Photos.sqlite-wal", "Photos.sqlite-shm"):
            p = self.data_dir / name
            try:
                if p.is_file():
                    p.unlink()
            except OSError:
                pass

    @property
    def db_copy(self) -> Path:
        return self.data_dir / "Photos.sqlite"

    @property
    def library_file(self) -> Path:
        """The remembered library choice, so a restart keeps it."""
        return self.data_dir / "library.json"

    @property
    def analysis_path(self) -> Path:
        return self.data_dir / "analysis.json"

    @property
    def review_store(self) -> ReviewDecisionStore:
        """Where the user's review decisions live between sessions."""
        return ReviewDecisionStore(self.data_dir / "review.json")

    def load_review(self) -> Optional[ReviewModel]:
        """The review model, re-read only when analysis.json changed."""
        path = self.analysis_path
        if not path.exists():
            return None
        mtime = path.stat().st_mtime
        if self.review is not None and mtime == self.review_mtime:
            return self.review
        self.review = ReviewModel.load(path)
        self.review_mtime = mtime
        return self.review

    def health(self) -> Dict[str, Any]:
        return {
            "status": "ok",
            "app": APP_NAME,
            "version": APP_VERSION,
            "pid": self.pid,
            "uptime_s": round(time.time() - self.started_at, 3),
            "data_dir": str(self.data_dir),
            "data_dir_writable": os.access(self.data_dir, os.W_OK),
            "library_path": str(self.library_path) if self.library_path else None,
            "library_state": self.library_state,
            "library_summary": self.library_summary.as_dict()
            if self.library_summary else None,
            "library_error": self.library_error,
            "analysis_present": self.analysis_path.exists(),
            "analysis_path": str(self.analysis_path),
            "db_copy_present": self.db_copy.exists(),
            "scan": self.scan.as_dict(),
            "errors": list(self.errors),
        }


def create_app(state: Optional[AppState] = None) -> Flask:
    state = state or AppState()
    if state.picker is None:
        state.picker = PickerApi(state)     # dialog only needed for the panel
    picker = state.picker                   # guaranteed non-None from here
    app = Flask(APP_NAME, static_folder=None)
    app.config["KEEPERS_STATE"] = state

    # -- UI --------------------------------------------------------------
    @app.get("/")
    def index():
        return send_from_directory(UI_DIR, "index.html")

    @app.get("/ui/<path:filename>")
    def ui_assets(filename: str):
        return send_from_directory(UI_DIR, filename)

    # -- library ----------------------------------------------------------
    @app.post("/api/library/pick")
    def pick_library():
        """Open the native panel and start the copy in the background.

        The panel is opened from the window thread by the JS calling
        ``pywebview.api.pick_library``; this endpoint is the fallback for
        headless use and for tests, and takes a path directly.
        """
        body = request.get_json(silent=True) or {}
        raw = body.get("path")
        if raw:
            library = Path(raw).expanduser()
            if not is_photos_library(library):
                return jsonify({"ok": False,
                                "error": f"{library.name} is not a Photos library"}), 400
            picker.begin(library)
            return jsonify({"ok": True, "library": str(library)})
        # no path given: ask the bound picker to open the panel
        result = picker.pick_library(body.get("directory", ""))
        return jsonify(result)

    @app.get("/api/library/summary")
    def library_summary():
        return jsonify({
            "state": state.library_state,
            "path": str(state.library_path) if state.library_path else None,
            "summary": state.library_summary.as_dict()
            if state.library_summary else None,
            "error": state.library_error,
        })

    @app.delete("/api/library")
    def close_library():
        """Forget the chosen library and everything derived from it.

        Drops the cached choice, the DB copy, the analysis and the saved review
        decisions so the next launch shows the onboarding screen.  Nothing is
        deleted from the user's Photos library — only Keepers' own data dir.
        """
        state.forget_library()
        return jsonify({"ok": True})

    @app.get("/api/analysis")
    def analysis_status():
        """Whether an analysis exists right now — the UI's review gate."""
        return jsonify({
            "present": state.analysis_path.is_file(),
            "library_path": str(state.library_path) if state.library_path else None,
        })

    # -- scan -------------------------------------------------------------
    @app.post("/api/scan/start")
    def scan_start():
        """Begin a full scan in the background.  Requires a picked library."""
        if state.library_path is None:
            return jsonify({"ok": False, "error": "no library selected"}), 400
        if state.scan.running:
            return jsonify({"ok": False, "error": "a scan is already running"}), 409
        # the pick already copied the DB; the job re-copies only if needed
        state.scan = ScanState(phase="idle", started_at=time.time())
        # Thread the persisted settings into the scan so it groups with what
        # the user actually set, not the defaults (AD3).
        from triphotos.grouping import GroupingSettings
        settings = _stored_settings(state)
        make = state.scan_job_factory or ScanJob
        job = make(state.library_path, state.db_copy,
                   state.data_dir / "analysis.json",
                   hash_cache_path=state.data_dir / "hash-cache.json",
                   data_dir=state.data_dir,
                   settings=settings,
                   progress=_scan_progress)
        state.scan_job = job

        def _run():
            job.run()

        state.scan_thread = threading.Thread(target=_run, name="keepers-scan",
                                             daemon=True)
        state.scan_thread.start()
        return jsonify({"ok": True})

    @app.get("/api/scan")
    def scan_status():
        return jsonify(state.scan.as_dict())

    @app.get("/api/scan/running")
    def scan_running():
        """Whether anything is currently in flight — the UI's poll gate.

        The poll interval must never be running at rest: it starts when a
        scan or library copy begins and stops the moment it ends.  This
        endpoint is the single source of truth for that decision.
        """
        return jsonify({
            "running": state.scan.running or state.library_state == "picking",
        })

    @app.get("/api/thumb/<path:uuid>")
    def thumb(uuid: str):
        """Stream one asset's image file for the review UI (lazy loading).

        Reads the thumbnail path from the latest analysis; serves the original
        when present, else the cached derivative.
        """
        analysis = state.data_dir / "analysis.json"
        if not analysis.exists():
            return jsonify({"error": "no analysis yet"}), 404
        try:
            data = json.loads(analysis.read_text())
            path = (data.get("thumbnails") or {}).get(uuid)
        except (OSError, ValueError):
            return jsonify({"error": "analysis unreadable"}), 500
        if not path:
            return jsonify({"error": "no thumbnail for this asset"}), 404
        p = Path(path)
        if not p.is_file():
            return jsonify({"error": "thumbnail file missing"}), 404
        return send_from_directory(p.parent, p.name)

    def _scan_progress(s: ScanState) -> None:
        # the job runs on a bg thread; mirror fields into the shared object so
        # the UI never reads a half-replaced reference
        shared = state.scan
        shared.phase = s.phase
        shared.percent = s.percent
        shared.message = s.message
        shared.counts = s.counts
        shared.errors = s.errors
        shared.started_at = s.started_at
        shared.finished_at = s.finished_at

    def _stored_settings(state) -> Optional[Any]:
        """The settings block persisted in analysis.json, as a GroupingSettings.

        Falls back to None (ScanJob's default) when there is no analysis or
        the stored block is absent/incomplete.
        """
        from triphotos.grouping import GroupingSettings
        model = state.load_review()
        if model is None:
            return None
        s = model.analysis.get("settings") or {}
        try:
            return GroupingSettings(
                tight_seconds=float(s.get("tight_seconds", 10.0)),
                loose_seconds=float(s.get("loose_seconds", 60.0)),
                phash_max_distance=int(s.get("phash_max_distance", 10)),
            )
        except (TypeError, ValueError):
            return None

    # -- settings --------------------------------------------------------
    @app.get("/api/settings")
    def settings():
        """The grouping settings the last scan used, or the defaults.

        Reads the ``settings`` block the scan wrote into analysis.json, so a
        rescan that actually used different values reports those values back.
        """
        model = state.load_review()
        if model is None:
            from triphotos.grouping import GroupingSettings
            s = GroupingSettings()
            return jsonify({"tight_seconds": s.tight_seconds,
                            "loose_seconds": s.loose_seconds,
                            "phash_max_distance": s.phash_max_distance})
        s = model.analysis.get("settings") or {}
        # None -> the default, so a fresh UI shows sensible values
        def _or(v, d):
            return d if v is None else v
        return jsonify({
            "tight_seconds": _or(s.get("tight_seconds"), 10.0),
            "loose_seconds": _or(s.get("loose_seconds"), 60.0),
            "phash_max_distance": _or(s.get("phash_max_distance"), 10),
        })

    @app.post("/api/settings")
    def set_settings():
        """Change the time windows; the UI offers a rescan after this.

        Values are validated and persisted into analysis.json (AD3) so a
        restart keeps them and the next scan actually groups with them.  An
        invalid combo (loose < tight) is rejected with a plain-language 400
        instead of being accepted and silently ignored.
        """
        body = request.get_json(silent=True) or {}
        tight = body.get("tight_seconds")
        loose = body.get("loose_seconds")
        phash = body.get("phash_max_distance")
        err = validate_settings(tight, loose, phash)
        if err:
            return jsonify({"ok": False, "error": err}), 400
        model = state.load_review()
        if model is not None:
            s = model.analysis.setdefault("settings", {})
            s["tight_seconds"] = float(tight)
            s["loose_seconds"] = float(loose)
            s["phash_max_distance"] = int(phash)
            model.persist_settings()
            state.review = None        # invalidate the cached model
        return jsonify({"ok": True,
                        "tight_seconds": float(tight),
                        "loose_seconds": float(loose),
                        "phash_max_distance": int(phash),
                        "rescan_needed": True})

    # -- review state persistence (UX plan Task 1) ------------------------
    @app.get("/api/review")
    def review_state():
        """The user's saved review decisions, keyed to the analysis.

        ``stale`` means the analysis was rewritten after the decisions were
        saved; the UI surfaces them as "review again" and never applies them
        silently to different groups.
        """
        model = state.load_review()
        if model is None:
            return jsonify({"stored": False, "stale": False,
                            "selections": {}, "overrides": {}})
        mtime = state.analysis_path.stat().st_mtime
        return jsonify(state.review_store.load(mtime))

    @app.put("/api/review")
    def save_review_state():
        """Save a full snapshot of the UI's selections and overrides.

        ``verified`` is the set of group_ids the user has reviewed in this
        session; those groups are skipped from the review queue until every
        group has been reviewed at least once.
        """
        model = state.load_review()
        if model is None:
            return jsonify({"error": "no analysis yet — run a scan"}), 400
        body = request.get_json(silent=True) or {}
        selections = body.get("selections") or {}
        overrides = body.get("overrides") or {}
        verified = body.get("verified") or []
        if not isinstance(selections, dict) or not isinstance(overrides, dict):
            return jsonify({"error":
                            "selections and overrides must be objects"}), 400
        if not isinstance(verified, list):
            return jsonify({"error": "verified must be a list of group ids"}), 400
        mtime = state.analysis_path.stat().st_mtime
        state.review_store.save(mtime, selections, overrides, verified)
        return jsonify({"ok": True})

    # -- review ----------------------------------------------------------
    @app.get("/api/groups")
    def groups():
        """Group cards for the review queue; paged for lazy scrolling.

        Groups the user has already reviewed this session (the ``verified``
        set persisted in review.json) are skipped, so the queue only surfaces
        unreviewed groups.  Ordered by decreasing confidence.
        """
        model = state.load_review()
        if model is None:
            return jsonify({"total": 0, "offset": 0, "groups": [],
                            "error": "no analysis yet — run a scan"}), 200
        offset = request.args.get("offset", type=int, default=0)
        limit = request.args.get("limit", type=int, default=None)
        stored = state.review_store.load(state.analysis_path.stat().st_mtime)
        # A stale snapshot (the analysis was rewritten) describes groups that
        # no longer exist — its verified ids must not hide fresh groups.
        verified = set() if stored.get("stale") else set(stored.get("verified") or [])
        return jsonify(model.list_groups(offset=offset, limit=limit,
                                         exclude=verified))

    @app.get("/api/groups/<group_id>")
    def group_detail(group_id: str):
        model = state.load_review()
        if model is None:
            return jsonify({"error": "no analysis yet — run a scan"}), 404
        detail = model.detail(group_id)
        if detail is None:
            return jsonify({"error": "unknown group"}), 404
        return jsonify(detail)

    @app.post("/api/plan")
    def plan():
        """Validate the UI's selections; the summary the commit screen shows.

        Nothing here deletes: this endpoint only answers "what would happen".
        """
        model = state.load_review()
        if model is None:
            return jsonify({"error": "no analysis yet — run a scan"}), 400
        body = request.get_json(silent=True) or {}
        selections = body.get("selections") or {}
        overrides = body.get("overrides") or {}
        if not isinstance(selections, dict):
            return jsonify({"error": "selections must be an object"}), 400
        result = model.build_plan(selections, overrides)
        return jsonify({"ok": result.ok,
                        "summary": result.summary(),
                        "items": [i.as_dict() for i in
                                  sorted(result.items.values(),
                                         key=lambda i: i.uuid)]})

    # -- commit ----------------------------------------------------------
    def _get_verifier() -> Verifier:
        if state.verifier is None:
            state.verifier = ((state.verifier_factory or (lambda: Verifier(state.data_dir)))())
        return state.verifier

    def _committer():
        """The Committer, with the verifier and bridge wired from app state."""
        from .deleter import Committer, PhotosBridge
        if state.committer_factory is not None:
            return state.committer_factory()
        def _progress(done, total, deleted):
            # mirror progress into the shared report so the UI's
            # GET /api/commit poll sees live batch progress (UX Task 6)
            if state.commit_report:
                state.commit_report["progress"] = {
                    "done": done, "total": total, "deleted": deleted,
                }
        return Committer(PhotosBridge(data_dir=state.data_dir),
                         verifier=_get_verifier(),
                         data_dir=state.data_dir,
                         progress_cb=_progress)

    @app.post("/api/commit")
    def commit():
        """Execute the plan — the last step of the product.

        Two-phase by design: ``confirm`` re-validates the plan and reports the
        summary the user approves; ``run`` performs the guarded deletion.  A
        third call with ``confirm=false`` is a dry run that deletes nothing.

        Guards, in order: confirmation required → plan valid → verifier
        available (blocked unless an explicit reduced-protection override) →
        correct library open → live re-check of every candidate → batched
        delete through Photos → deletion-log.json.  See
        ``keepers.deleter.Committer.commit``.
        """
        body = request.get_json(silent=True) or {}
        action = body.get("action", "confirm")
        if action not in ("confirm", "run", "dry_run"):
            return jsonify({"error": "action must be confirm|run|dry_run"}), 400

        model = state.load_review()
        if model is None:
            return jsonify({"error": "no analysis yet — run a scan"}), 400
        selections = body.get("selections") or {}
        overrides = body.get("overrides") or {}
        if not isinstance(selections, dict):
            return jsonify({"error": "selections must be an object"}), 400

        try:
            plan = model.build_plan(selections, overrides)
        except Exception as exc:                     # defensive, never 500
            return jsonify({"error": f"could not build plan: {exc}"}), 400

        library = state.library_path
        if library is None:
            return jsonify({"error": "no library selected"}), 400

        if action == "confirm":
            # Phase 1: re-validate and show the summary the user approves.
            # Nothing is deleted; this is the same answer /api/plan gives, but
            # enriched with the verifier's availability so the user knows
            # whether commit will actually be able to run.
            state.commit_state = "confirming"
            avail = _get_verifier().availability()
            state.commit_report = {
                "phase": "confirm",
                "plan_ok": plan.ok,
                "summary": plan.summary(),
                "verifier": avail.as_dict(),
                "library": str(library),
                "scan_count": len(model.analysis.get("assets") or {}),
                "log_path": str(state.data_dir / "deletion-log.json"),
            }
            return jsonify(state.commit_report)

        # action in (run, dry_run) — the real thing.
        confirmed = bool(body.get("confirmed"))
        reduced = bool(body.get("reduced_protection"))
        per_item = body.get("per_item_overrides") or {}
        state.commit_state = "committing"
        try:
            report = _committer().commit(
                plan, library=Path(library),
                scan_count=len(model.analysis.get("assets") or {}),
                confirmed=confirmed,
                per_item_overrides=per_item,
                reduced_protection=reduced,
                dry_run=(action == "dry_run"),
            )
        except Exception as exc:                     # defensive, never 500
            state.commit_state = "aborted"
            state.commit_report = {"phase": "run", "ok": False,
                                   "aborted_reason": "error",
                                   "abort_detail": str(exc)}
            return jsonify(state.commit_report), 500

        state.commit_state = "done" if report.ok else "aborted"
        state.commit_report = {"phase": "run", **report.as_dict()}
        return jsonify(state.commit_report)

    @app.get("/api/commit")
    def commit_status():
        """The last commit's outcome, for the UI to render post-commit."""
        return jsonify({"state": state.commit_state,
                        "report": state.commit_report})

    # -- API -------------------------------------------------------------
    @app.get("/api/health")
    def health():
        return jsonify(state.health())

    @app.errorhandler(404)
    def not_found(_err):
        if request.path.startswith("/api/"):
            return jsonify({"error": "not_found", "path": request.path}), 404
        return "Not found", 404

    @app.errorhandler(500)
    def server_error(err):
        state.errors.append(str(err))
        return jsonify({"error": "internal_error", "message": str(err)}), 500

    return app


def find_free_port(host: str = "127.0.0.1") -> int:
    """Ask the OS for an unused localhost port."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind((host, 0))
        return int(sock.getsockname()[1])


class ServerThread:
    """Runs the Flask app on a daemon thread with a clean shutdown path."""

    def __init__(self, app: Flask, host: str = "127.0.0.1", port: int = 0):
        from werkzeug.serving import make_server

        self.host = host
        self.port = port or find_free_port(host)
        self._server = make_server(host, self.port, app, threaded=True)
        self._thread = threading.Thread(target=self._server.serve_forever,
                                        name="keepers-http", daemon=True)

    @property
    def url(self) -> str:
        return f"http://{self.host}:{self.port}/"

    def start(self) -> "ServerThread":
        self._thread.start()
        return self

    def stop(self) -> None:
        self._server.shutdown()
        self._thread.join(timeout=5)

    def wait_until_ready(self, timeout: float = 5.0) -> bool:
        deadline = time.time() + timeout
        while time.time() < deadline:
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
                sock.settimeout(0.2)
                if sock.connect_ex((self.host, self.port)) == 0:
                    return True
            time.sleep(0.05)
        return False
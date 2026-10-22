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
from typing import Any, Dict, Optional

from flask import Flask, jsonify, request, send_from_directory

APP_NAME = "Keepers"
APP_VERSION = "0.1.0"

UI_DIR = Path(__file__).parent / "ui"


def default_data_dir() -> Path:
    """Session state lives here (Architecture Decision 7)."""
    override = os.environ.get("KEEPERS_DATA_DIR")
    if override:
        return Path(override).expanduser()
    return Path.home() / "Library" / "Application Support" / APP_NAME


@dataclass
class AppState:
    """Mutable state shared between the HTTP handlers and the UI."""

    data_dir: Path = field(default_factory=default_data_dir)
    library_path: Optional[Path] = None
    started_at: float = field(default_factory=time.time)
    pid: int = field(default_factory=os.getpid)
    scan: Dict[str, Any] = field(default_factory=lambda: {
        "phase": "idle", "percent": 0.0, "message": "", "counts": {},
    })
    errors: list = field(default_factory=list)

    def __post_init__(self):
        self.data_dir = Path(self.data_dir)
        try:
            self.data_dir.mkdir(parents=True, exist_ok=True)
        except OSError:
            pass

    @property
    def db_copy(self) -> Path:
        return self.data_dir / "Photos.sqlite"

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
            "db_copy_present": self.db_copy.exists(),
            "scan": dict(self.scan),
            "errors": list(self.errors),
        }


def create_app(state: Optional[AppState] = None) -> Flask:
    state = state or AppState()
    app = Flask(APP_NAME, static_folder=None)
    app.config["KEEPERS_STATE"] = state

    # -- UI --------------------------------------------------------------
    @app.get("/")
    def index():
        return send_from_directory(UI_DIR, "index.html")

    @app.get("/ui/<path:filename>")
    def ui_assets(filename: str):
        return send_from_directory(UI_DIR, filename)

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
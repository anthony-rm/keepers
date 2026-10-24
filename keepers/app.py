"""Task 8 — entry point: one process serving the API and owning the window.

Usage:
    python -m keepers                 # open the native window
    python -m keepers --headless      # API only (no window), for probes/tests
    python -m keepers --port 8123     # pin the port

Lifecycle contract: one instance per user session (file lock in the app data
dir), the HTTP server dies with the window, and no stray process is left
behind (Architecture Decision 6).
"""

from __future__ import annotations

import argparse
import errno
import os
import sys
from pathlib import Path
from typing import Optional, Sequence

from .library import PickerApi
from .server import APP_NAME, APP_VERSION, AppState, ServerThread, create_app, default_data_dir

LOCK_NAME = "keepers.lock"


class SingleInstance:
    """Advisory file lock: a second launch exits instead of double-serving."""

    def __init__(self, data_dir: Path):
        self.path = Path(data_dir) / LOCK_NAME
        self._fh = None

    def acquire(self) -> bool:
        import fcntl

        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._fh = open(self.path, "a+")
        try:
            fcntl.flock(self._fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            if exc.errno in (errno.EACCES, errno.EAGAIN):
                return False
            raise
        self._fh.seek(0)
        self._fh.truncate()
        self._fh.write(str(os.getpid()))
        self._fh.flush()
        return True

    def release(self) -> None:
        if self._fh is None:
            return
        try:
            import fcntl
            fcntl.flock(self._fh.fileno(), fcntl.LOCK_UN)
        finally:
            self._fh.close()
            self._fh = None


def parse_args(argv: Optional[Sequence[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="keepers", description=f"{APP_NAME} — {APP_VERSION}")
    parser.add_argument("--headless", action="store_true",
                        help="run the HTTP API without opening a window")
    parser.add_argument("--port", type=int, default=0,
                        help="pin the localhost port (default: random free port)")
    parser.add_argument("--data-dir", type=Path, default=None,
                        help="override the app data directory")
    parser.add_argument("--debug", action="store_true", help="Flask debug mode")
    return parser.parse_args(argv)


def _open_window(url: str, state: AppState, debug: bool = False) -> None:
    import webview

    api = PickerApi(state)

    def _bind(window):
        state.picker = PickerApi(state, get_dialog=window.create_file_dialog)

    webview.create_window(
        APP_NAME,
        url,
        width=1280,
        height=860,
        min_size=(900, 600),
        text_select=False,
        js_api=api,
    )
    # the window is only known after create_window returns, so bind the real
    # dialog source lazily on first shown event
    for w in webview.windows:
        w.events.shown += _bind
    webview.start(debug=debug)


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_args(argv)
    data_dir = args.data_dir or default_data_dir()

    lock = SingleInstance(data_dir)
    if not lock.acquire():
        print(f"{APP_NAME} is already running (lock: {lock.path}).", file=sys.stderr)
        return 1

    state = AppState(data_dir=data_dir)
    app = create_app(state)
    server = ServerThread(app, host="127.0.0.1", port=args.port).start()
    if not server.wait_until_ready():
        print("server failed to start", file=sys.stderr)
        lock.release()
        return 1
    print(f"{APP_NAME} {APP_VERSION} serving {server.url} (pid {state.pid})",
          file=sys.stderr if args.headless else sys.stdout, flush=True)

    try:
        if args.headless:
            while True:
                import time
                time.sleep(3600)
        else:
            _open_window(server.url, state, debug=args.debug)
    except KeyboardInterrupt:
        pass
    finally:
        server.stop()
        lock.release()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
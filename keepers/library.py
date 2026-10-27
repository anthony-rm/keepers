"""Task 9 — pick a library, validate it, and summarise it for the UI.

The picker is *not* the access method: Task 1 established that Full Disk
Access on the host process is what makes the bundle readable.  The picker's
job is therefore to let the user choose which library, to confirm the chosen
path is actually a Photos library, and to hand back the facts the UI needs
to show — name, asset count, db size, how many originals are on disk.

The native dialog itself runs on the window's thread (pywebview's
``create_file_dialog``), so the picker is given the window rather than
importing pywebview directly: that keeps the engine testable without a
display, and lets the app swap the dialog layer without touching this code.
"""

from __future__ import annotations

import sqlite3
import threading
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Dict, List, Optional, Sequence

from triphotos.copy_db import CopyError, copy_db
from triphotos.reader import AssetReader, SchemaError

PHOTOS_EXTENSION = ".photoslibrary"


@dataclass
class LibrarySummary:
    """Everything the UI shows on the library card."""

    path: str
    name: str
    db_path: str
    db_size_bytes: int
    asset_count: int
    originals_on_disk: int
    schema_table: str = ""
    n_fields: int = 0
    missing_fields: List[str] = field(default_factory=list)
    iCloud_optimized: bool = False
    error: Optional[str] = None

    @property
    def ok(self) -> bool:
        return self.error is None

    @property
    def originals_missing(self) -> int:
        return self.asset_count - self.originals_on_disk

    def as_dict(self) -> Dict[str, object]:
        return {
            "path": self.path,
            "name": self.name,
            "db_path": self.db_path,
            "db_size_mb": round(self.db_size_bytes / 1e6, 1),
            "asset_count": self.asset_count,
            "originals_on_disk": self.originals_on_disk,
            "originals_missing": self.originals_missing,
            "schema_table": self.schema_table,
            "n_fields": self.n_fields,
            "missing_fields": list(self.missing_fields),
            "iCloud_optimized": self.iCloud_optimized,
            "error": self.error,
        }


def is_photos_library(path: Path) -> bool:
    """A Photos library has a ``database/Photos.sqlite`` inside the bundle."""
    return (path.is_dir()
            and path.suffix == PHOTOS_EXTENSION
            and (path / "database" / "Photos.sqlite").is_file())


def summarise(library: Path, db_copy: Path) -> LibrarySummary:
    """Read the (copied) DB and report what the scan will see.

    ``db_copy`` is the copy Keepers owns, never the live library file.
    """
    name = library.name
    if not is_photos_library(library):
        return LibrarySummary(str(library), name, str(db_copy), 0, 0, 0,
                              error=f"{name} is not a Photos library "
                                    f"(expected a {PHOTOS_EXTENSION} bundle "
                                    f"with database/Photos.sqlite inside)")
    try:
        db_size = db_copy.stat().st_size
    except OSError:
        db_size = 0
    try:
        reader = AssetReader(db_copy, library_path=library)
    except SchemaError as exc:
        return LibrarySummary(str(library), name, str(db_copy), db_size, 0, 0,
                              error=f"unsupported schema: {exc}")
    except sqlite3.Error as exc:
        return LibrarySummary(str(library), name, str(db_copy), db_size, 0, 0,
                              error=f"could not read the database: {exc}")

    try:
        count = reader.count(include_trashed=False)
    except sqlite3.Error as exc:
        return LibrarySummary(str(library), name, str(db_copy), db_size, 0, 0,
                              error=f"could not count assets: {exc}")

    schema = reader.schema
    missing = [k for k, v in schema.fields.items() if not v]
    originals = 0
    try:
        for a in reader.read():
            original = a.original_path(library)
            if original is not None and original.exists():
                originals += 1
    except sqlite3.Error:
        pass

    return LibrarySummary(
        path=str(library), name=name, db_path=str(db_copy),
        db_size_bytes=db_size, asset_count=count,
        originals_on_disk=originals,
        schema_table=schema.table or "", n_fields=len(schema.fields),
        missing_fields=missing,
        iCloud_optimized=(count > 0 and originals < count),
    )


def pick_library(
    get_dialog: Callable[..., Optional[Sequence[str]]],
    directory: str = "",
) -> Optional[Path]:
    """Open a native open-panel and return the chosen library, or None.

    ``get_dialog`` is the window's ``create_file_dialog`` (or a test stub),
    so this module never imports pywebview.  Directories are preferred: a
    Photos library is a bundle, and the open-panel treats bundles as files
    unless the caller asks for directories.
    """
    chosen = get_dialog(
        directory=directory,
        allow_multiple=False,
        file_types=(f"Photos libraries (*{PHOTOS_EXTENSION})",),
    )
    if not chosen:
        return None
    return Path(chosen[0])


def ensure_copy(library: Path, db_copy: Path) -> Path:
    """Snapshot the live DB (with WAL sidecars) into the app data dir.

    Returns the path to the copy.  Raises :class:`CopyError` if the live
    database cannot be read — the FDA grant, not this code, is what decides
    that, and the caller turns the exception into a clear UI message.
    """
    return copy_db(library, db_copy, checkpoint=True)


class PickerApi:
    """Bound to the pywebview window as its ``js_api``.

    The native dialog runs on the window thread, so the JS calls a method on
    this object rather than reaching for pywebview directly: that keeps the
    picker testable without a display, and lets the app swap the dialog
    layer without touching this code.
    """

    def __init__(self, state, get_dialog: Optional[Callable] = None):
        self.state = state
        self._get_dialog = get_dialog
        self._lock = threading.Lock()
        self._thread: Optional[threading.Thread] = None
        self._generation = 0

    # -- the one thing JS calls ------------------------------------------
    def pick_library(self, directory: str = "") -> Dict[str, object]:
        """Open the panel; on accept, copy the DB and summarise in the bg.

        Returns immediately — a 756 MB copy takes ~10 s, and blocking the
        window thread for that would freeze the UI.  The summary lands on
        ``state.library_summary`` and shows up in the next ``/api/health``.
        """
        if self._thread is not None and self._thread.is_alive():
            return {"ok": False, "error": "a pick is already in progress"}
        get_dialog = self._get_dialog or self._default_dialog
        library = pick_library(get_dialog, directory=directory)
        if library is None:
            return {"ok": False, "error": "cancelled"}
        if not is_photos_library(library):
            return {"ok": False, "error": f"{library.name} is not a Photos library"}
        self.begin(library)
        return {"ok": True, "library": str(library)}

    def begin(self, library: Path) -> None:
        """Start the background copy + summarise for an already-chosen path.

        Used by both the native panel and the ``/api/library/pick`` endpoint
        (headless / test path) — neither needs the dialog to do the work.
        """
        self._generation += 1
        self.state.library_path = library
        self.state.library_summary = None
        self.state.library_error = None
        self.state.library_state = "picking"
        self._thread = threading.Thread(
            target=self._prepare, args=(library,), name="keepers-pick",
            daemon=True)
        self._thread.start()

    def cancel(self) -> None:
        """Drop the current pick so its background thread can't resurrect the
        state.  The thread is a daemon; it may be mid-copy_db() (which is not
        cancellable), so a generation guard is the only safe way to ignore its
        completion callback without joining it."""
        with self._lock:
            self._generation += 1

    def _default_dialog(self, **kwargs):
        import webview

        window = webview.active_window()
        if window is None:
            raise RuntimeError("no window to host the dialog")
        return window.create_file_dialog(**kwargs)

    def _prepare(self, library: Path) -> None:
        # Snapshot the generation at the start of this pick.  If the library was
        # closed (or a new pick begun) while the copy was in flight, this thread
        # is a daemon and can't be joined — the generation guard is the only
        # safe way to drop its completion callback without blocking.
        generation = self._generation
        try:
            db_copy = self.state.data_dir / "Photos.sqlite"
            ensure_copy(library, db_copy)
            summary = summarise(library, db_copy)
            with self._lock:
                if generation != self._generation:
                    return          # a newer pick or a close superseded us
                self.state.library_summary = summary
                if summary.ok:
                    self.state.library_state = "ready"
                    self.state.library_error = None
                else:
                    self.state.library_state = "error"
                    self.state.library_error = summary.error
        except CopyError as exc:
            with self._lock:
                if generation != self._generation:
                    return
                self.state.library_summary = LibrarySummary(
                    str(library), library.name, "", 0, 0, 0,
                    error=f"could not read {library.name}: {exc}")
                self.state.library_state = "error"
                self.state.library_error = str(exc)
        except OSError as exc:
            with self._lock:
                if generation != self._generation:
                    return
                self.state.library_summary = LibrarySummary(
                    str(library), library.name, "", 0, 0, 0,
                    error=f"could not access {library.name}: {exc}")
                self.state.library_state = "error"
                self.state.library_error = str(exc)
"""Copy a Photos database bundle out of the library, with the WAL sidecars.

A naive ``cp`` of a live WAL-mode database is a *partial* snapshot: everything
Photos has not yet checkpointed lives in ``Photos.sqlite-wal`` and silently
vanishes when the copy is opened with ``immutable=1``.  This helper copies the
main file plus the -wal/-shm sidecars, then runs ``PRAGMA integrity_check``
and ``PRAGMA wal_checkpoint(TRUNCATE)`` on the copy so the scan sees a single
consistent file.

Usage:
    python -m triphotos.copy_db <library> <dest.sqlite>
"""

from __future__ import annotations

import shutil
import sqlite3
import sys
from pathlib import Path

from triphotos.reader import WAL_SIDECARS


class CopyError(RuntimeError):
    pass


def copy_db(library: Path, dest: Path, *, checkpoint: bool = True) -> Path:
    """Copy ``library/database/Photos.sqlite`` and its sidecars to ``dest``."""
    db_dir = library / "database"
    if not db_dir.is_dir():
        raise CopyError(f"{library} has no database/ directory — not a Photos library")
    src = db_dir / "Photos.sqlite"
    if not src.exists():
        raise CopyError(f"{src} does not exist")
    dest.parent.mkdir(parents=True, exist_ok=True)

    # copy the main file first, then the sidecars, so a crash between the two
    # leaves a partial-but-recoverable copy rather than a misleading one
    shutil.copy2(src, dest)
    for side in WAL_SIDECARS:
        side_src = db_dir / ("Photos" + side)
        if side_src.exists():
            shutil.copy2(side_src, dest.with_name(dest.name + side))

    if checkpoint:
        # fold the WAL into the main file and drop the sidecars, so the copy
        # is a single self-contained database
        con = sqlite3.connect(str(dest))
        try:
            state = con.execute("PRAGMA integrity_check").fetchone()[0]
            if state != "ok":
                raise CopyError(f"integrity_check: {state}")
            con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            con.commit()
        finally:
            con.close()
        for side in WAL_SIDECARS:
            side_copy = dest.with_name(dest.name + side)
            if side_copy.exists():
                side_copy.unlink()
    return dest


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(f"usage: {argv[0]} <library> <dest.sqlite>")
        return 64
    library, dest = Path(argv[1]), Path(argv[2])
    try:
        out = copy_db(library, dest)
    except CopyError as exc:
        print(f"FAIL {exc}")
        return 1
    print(f"copied -> {out} ({out.stat().st_size / 1e6:.1f} MB)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
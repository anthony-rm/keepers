#!/usr/bin/env python3
"""Task 1 probe: obtain read access to the Photos library DB and dump its schema.

The real library is NEVER written to. We only ever copy ``Photos.sqlite``
(plus its -wal/-shm sidecars) out of the bundle.

Modes
-----
direct <libpath>   Try to copy the DB from the given .photoslibrary path.
dump   <dbfile>    Print schema + table info of an already-copied DB.
locate             List .photoslibrary bundles visible to this process.

Exit codes: 0 = success, 2 = access denied (TCC), 3 = other error.
"""

from __future__ import annotations

import os
import shutil
import sqlite3
import sys
from pathlib import Path

APP_DATA = Path.home() / "Library" / "Application Support" / "Keepers"
DEFAULT_LIB = Path.home() / "Pictures" / "Photothèque.photoslibrary"


def db_path(lib: Path) -> Path:
    return lib / "database" / "Photos.sqlite"


def locate() -> int:
    pics = Path.home() / "Pictures"
    found = sorted(p for p in pics.glob("*.photoslibrary"))
    for p in found:
        ok = os.access(db_path(p), os.R_OK)
        print(f"{p}  db_readable={ok}")
    if not found:
        print("no .photoslibrary found in ~/Pictures")
    return 0


def direct(lib: Path) -> int:
    src = db_path(lib)
    print(f"source : {src}")
    if not src.exists():
        # exists() swallows the TCC error -> report explicitly
        try:
            os.stat(src)
        except OSError as exc:
            print(f"stat failed: {exc}")
    APP_DATA.mkdir(parents=True, exist_ok=True)
    dst = APP_DATA / "Photos.sqlite"
    try:
        shutil.copy2(src, dst)
    except PermissionError as exc:
        print(f"DENIED: {exc}")
        print("access_method=fda-or-picker-required")
        return 2
    except OSError as exc:
        print(f"ERROR: {exc}")
        return 3
    for sidecar in ("-wal", "-shm"):
        s = Path(str(src) + sidecar)
        try:
            shutil.copy2(s, str(dst) + sidecar)
        except OSError:
            pass  # sidecars are optional
    print(f"copied {dst} ({dst.stat().st_size} bytes)")
    print("access_method=direct")
    return 0


def dump(dbfile: Path) -> int:
    print(f"# db: {dbfile} ({dbfile.stat().st_size} bytes)")
    con = sqlite3.connect(f"file:{dbfile}?mode=ro&immutable=1", uri=True)
    cur = con.cursor()
    tables = [
        r[0]
        for r in cur.execute(
            "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
        )
    ]
    print(f"# tables ({len(tables)}): {', '.join(tables)}")
    for name in ("ZASSET", "ZGENERICASSET", "ZADDITIONALASSETATTRIBUTES", "ZEXTENDEDATTRIBUTES"):
        if name not in tables:
            print(f"\n## {name}: ABSENT")
            continue
        cols = [r[1] for r in cur.execute(f"PRAGMA table_info({name})")]
        n = cur.execute(f"SELECT COUNT(*) FROM {name}").fetchone()[0]
        print(f"\n## {name}  rows={n}  cols={len(cols)}")
        print("   " + ", ".join(cols))
    return 0


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__)
        return 3
    mode = argv[1]
    if mode == "direct":
        return direct(Path(argv[2]) if len(argv) > 2 else DEFAULT_LIB)
    if mode == "dump":
        return dump(Path(argv[2]))
    if mode == "locate":
        return locate()
    print(f"unknown mode {mode!r}")
    return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv))
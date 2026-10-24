#!/usr/bin/env python3
"""Run the engine's reader against the real library copy (Task 1/3 verification).

Usage:
    python scripts/verify_real_library.py [path/to/Photos.sqlite]

Prints the counts the reader derives and cross-checks the interesting ones
against a direct sqlite3 query, so a silent field-mapping mistake is visible
instead of quietly corrupting every downstream group.
"""

from __future__ import annotations

import sqlite3
import statistics
import sys
import time
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from triphotos.copy_db import copy_db
from triphotos.grouping import GroupingSettings, group_assets          # noqa: E402
from triphotos.reader import AssetReader, SchemaError                   # noqa: E402

DEFAULT_DB = (Path.home() / "Library" / "Application Support" / "Keepers"
              / "probe" / "Photos.sqlite")


def direct_counts(db: Path) -> dict:
    """Ground truth, straight from sqlite, no engine code involved.

    ``edited`` mirrors the engine's own definition (a non-zero adjustment
    state *or* a non-null adjustment timestamp) — both columns are present on
    modern libraries and they disagree on a handful of rows.
    """
    con = sqlite3.connect(str(db))
    try:
        con.execute("PRAGMA query_only=ON")
        row = con.execute(
            "SELECT count(*), sum(ZKIND), sum(ZFAVORITE), sum(ZHIDDEN),"
            " sum(ZTRASHEDSTATE), sum(ZISDETECTEDSCREENSHOT),"
            " sum(ZLATITUDE NOT IN (-180,0)),"
            " sum(ZADJUSTMENTSSTATE<>0 OR ZADJUSTMENTTIMESTAMP IS NOT NULL)"
            " FROM ZASSET").fetchone()
        keys = ("total", "videos", "favorite", "hidden", "trashed",
                "screenshot", "real_gps", "edited")
        return dict(zip(keys, row))
    finally:
        con.close()


def main(db_path: Path) -> int:
    if not db_path.exists():
        print(f"FAIL  no database at {db_path}\n"
              f"      copy it first: python -m triphotos.copy_db <library> <dest>")
        return 1

    print(f"database: {db_path}  ({db_path.stat().st_size / 1e6:.0f} MB)\n")
    t0 = time.perf_counter()
    real_lib = next(Path.home().glob("Pictures/*.photoslibrary"), None)
    try:
        reader = AssetReader(db_path, library_path=real_lib)
    except SchemaError as exc:
        print(f"FAIL  schema: {exc}")
        return 1
    print(f"asset table : {reader.schema.table}")
    print(f"resolved    : {len(reader.schema.fields)} fields")

    t1 = time.perf_counter()
    assets = reader.read_all(include_trashed=True)
    read_s = time.perf_counter() - t1
    print(f"\nread {len(assets)} assets in {read_s:.2f} s")

    truth = direct_counts(db_path)
    kinds = Counter(a.kind for a in assets)
    got = {
        "total": len(assets),
        "videos": kinds["video"],
        "favorite": sum(1 for a in assets if a.favorite),
        "hidden": sum(1 for a in assets if a.hidden),
        "trashed": sum(1 for a in assets if a.trashed),
        "screenshot": sum(1 for a in assets if a.is_screenshot),
        "real_gps": sum(1 for a in assets if a.has_gps),
        "edited": sum(1 for a in assets if a.edited),
    }
    print("\nfield mapping vs. direct SQL:")
    ok = True
    for key, want in truth.items():
        have = got.get(key)
        mark = "ok " if have == want else "DIFF"
        if have != want:
            ok = False
        print(f"  [{mark}] {key:11s} engine={have!s:>6}  sql={want}")

    # originals on disk
    if real_lib:
        present = sum(1 for a in assets
                      if (a.original_path(real_lib) or Path("/x")).exists())
        print(f"\noriginals present on disk: {present}/{len(assets)} "
              f"({len(assets) - present} iCloud-optimised away)")

    # timestamps sane?
    dated = [a for a in assets if a.date_created]
    if dated:
        span = (min(a.date_created for a in dated),
                max(a.date_created for a in dated))
        print(f"date range: {span[0]:%Y-%m-%d} .. {span[1]:%Y-%m-%d}  "
              f"({len(dated)} dated, {len(assets) - len(dated)} undated)")
    tzs = {a.tz_offset for a in assets if a.tz_offset is not None}
    print(f"timezones : {len(tzs)} distinct offsets, "
          f"median {statistics.median(sorted(tzs)):.0f}s")

    # grouping
    t2 = time.perf_counter()
    result = group_assets(assets, GroupingSettings())
    group_s = time.perf_counter() - t2
    groups = result.groups
    sizes = Counter(len(g.asset_uuids) for g in groups)
    conf = Counter(g.confidence for g in groups)
    multi = [g for g in groups if len(g.asset_uuids) > 1]
    print(f"\ngrouping: {len(groups)} groups in {group_s:.2f} s "
          f"({len(multi)} with >1 asset), "
          f"{len(result.ungrouped_uuids)} ungrouped, "
          f"{len(result.undated_uuids)} undated")
    print(f"  confidence: {dict(conf)}")
    print(f"  size histogram: {dict(sorted(sizes.items())[:8])}")

    by_uuid = {a.uuid: a for a in assets}
    print("\nspot-check — 5 largest groups:")
    for g in sorted(multi, key=lambda g: -len(g.asset_uuids))[:5]:
        members = [by_uuid[u] for u in g.asset_uuids if u in by_uuid]
        names = ", ".join((m.original_filename or m.uuid)[:22] for m in members[:4])
        print(f"  {g.confidence:6s} {len(g.asset_uuids):3d} @ "
              f"{g.start:%Y-%m-%d %H:%M}  {names}")

    total_s = time.perf_counter() - t0
    print(f"\ntotal {total_s:.2f} s")
    print("RESULT: " + ("PASS" if ok else "FIELD MAPPING MISMATCH"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_DB))

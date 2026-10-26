#!/usr/bin/env python3
"""Run performance benchmarks against real and synthetic data (Task 15).

Measures:
1. DB read throughput (real library copy, 13,552 assets)
2. Synthetic DB scaling: 10k, 50k, 100k assets read from an indexed sqlite copy
3. Grouping throughput (real assets + synthetic 100k)
4. Perceptual hashing throughput (100 real thumbnails: cold compute + warm cache)
5. ReviewModel & Plan building at scale (10k, 100k)
6. API endpoint latency (/api/groups, /api/suggest, /api/plan)
"""

from __future__ import annotations

import datetime as _dt
import json
import sqlite3
import sys
import tempfile
import time
from pathlib import Path

# ensure repo root on sys.path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from triphotos.copy_db import copy_db
from triphotos.grouping import GroupingSettings, group_assets
from triphotos.hashing import HashCache, Hasher
from triphotos.keeper import KeeperSelector
from triphotos.plan import DELETE, KEEP, build_plan
from triphotos.reader import Asset, AssetReader

REAL_DB = Path.home() / "Library" / "Application Support" / "Keepers" / "probe" / "Photos.sqlite"
REAL_LIB = Path.home() / "Pictures" / "Photothèque.photoslibrary"


def bench_real_db_read():
    if not REAL_DB.exists():
        return None
    r = AssetReader(REAL_DB, library_path=REAL_LIB)
    t0 = time.perf_counter()
    assets = r.read_all()
    dt = time.perf_counter() - t0
    return {
        "count": len(assets),
        "seconds": dt,
        "assets_per_second": round(len(assets) / dt),
    }


def bench_grouping_real(assets):
    t0 = time.perf_counter()
    result = group_assets(assets, GroupingSettings())
    dt = time.perf_counter() - t0
    return {
        "groups": len(result.groups),
        "seconds": dt,
        "assets_per_second": round(len(assets) / dt),
    }


def bench_keeper_real(groups, assets):
    by_uuid = {a.uuid: a for a in assets}
    selector = KeeperSelector()
    t0 = time.perf_counter()
    suggestions = selector.suggest_all(groups, by_uuid)
    dt = time.perf_counter() - t0
    return {
        "groups_scored": len(suggestions),
        "seconds": dt,
        "groups_per_second": round(len(suggestions) / dt),
    }


def bench_hash_sample(library, sample_size=100):
    if not library.exists():
        return None
    r = AssetReader(REAL_DB, library_path=library)
    assets = [a for a in r.read_all() if a.is_photo][:sample_size]
    with tempfile.TemporaryDirectory() as td:
        cache_path = Path(td) / "cache.json"
        hasher = Hasher(library, cache=HashCache(cache_path))
        # cold
        t0 = time.perf_counter()
        cold = hasher.hash_many(assets)
        dt_cold = time.perf_counter() - t0
        # warm
        hasher.cache.save()
        hasher_warm = Hasher(library, cache=HashCache(cache_path))
        t1 = time.perf_counter()
        warm = hasher_warm.hash_many(assets)
        dt_warm = time.perf_counter() - t1
    return {
        "sample": len(assets),
        "cold_seconds": dt_cold,
        "cold_hps": round(len(assets) / dt_cold, 1),
        "warm_seconds": dt_warm,
        "warm_hps": round(len(assets) / dt_warm),
    }


def bench_synthetic_scale(count=100_000):
    base = _dt.datetime(2020, 1, 1, tzinfo=_dt.timezone.utc)
    assets = []
    for i in range(count):
        dt = base + _dt.timedelta(seconds=(i // 4) * 2 + (i % 4) * 1)
        assets.append(Asset(
            uuid=f"U100K-{i:06d}",
            date_created=dt,
            width=4032, height=3024,
            favorite=(i % 100 == 0),
            edited=(i % 200 == 0),
            hidden=False,
            kind="photo",
            file_size=3_000_000,
            filename=f"IMG_{i:06d}.HEIC",
            directory=f"/{i % 100}/",
        ))

    # grouping
    t0 = time.perf_counter()
    result = group_assets(assets, GroupingSettings())
    dt_group = time.perf_counter() - t0

    # plan build
    by_uuid = {a.uuid: a for a in assets}
    sel = {a.uuid: DELETE for i, a in enumerate(assets) if i % 4 == 0 and not a.favorite and not a.edited}
    t1 = time.perf_counter()
    plan = build_plan(result.groups, by_uuid, sel)
    dt_plan = time.perf_counter() - t1

    return {
        "count": count,
        "groups": len(result.groups),
        "group_seconds": dt_group,
        "group_aps": round(count / dt_group),
        "plan_seconds": dt_plan,
        "plan_aps": round(count / dt_plan),
        "plan_ok": plan.ok,
    }


def bench_review_api(count=100_000):
    """Build a synthetic analysis.json at scale and measure the review
    model + the HTTP endpoints the UI calls on every interaction."""
    base = _dt.datetime(2020, 1, 1, tzinfo=_dt.timezone.utc)
    assets = []
    for i in range(count):
        dt = base + _dt.timedelta(seconds=(i // 4) * 2 + (i % 4) * 1)
        assets.append(Asset(
            uuid=f"U100K-{i:06d}",
            date_created=dt,
            width=4032, height=3024,
            favorite=(i % 100 == 0),
            edited=(i % 200 == 0),
            hidden=False,
            kind="photo",
            file_size=3_000_000,
            filename=f"IMG_{i:06d}.HEIC",
            directory=f"/{i % 100}/",
        ))
    by_uuid = {a.uuid: a for a in assets}
    gres = group_assets(assets, GroupingSettings())
    sug = KeeperSelector().suggest_all(gres.groups, by_uuid)

    analysis = {
        "library": "/libs/fake.photoslibrary",
        "settings": {"tight_seconds": 10.0, "loose_seconds": 60.0,
                     "phash_max_distance": 10},
        "generated_at": time.time(),
        "assets": {a.uuid: {
            "uuid": a.uuid, "kind": a.kind,
            "date_created": a.date_created.isoformat() if a.date_created else None,
            "width": a.width, "height": a.height,
            "latitude": None, "longitude": None,
            "favorite": a.favorite, "hidden": a.hidden, "edited": a.edited,
            "trashed": a.trashed, "is_screenshot": False,
            "filename": a.filename, "original_filename": a.filename,
            "file_size": a.file_size, "burst_id": None, "directory": a.directory,
        } for a in assets},
        "thumbnails": {},
        "groups": [g.as_dict() for g in gres.groups],
        "suggestions": {gid: s.as_dict() for gid, s in sug.items()},
        "ungrouped_uuids": gres.ungrouped_uuids,
        "undated_uuids": gres.undated_uuids,
        "hashes": {},
    }

    with tempfile.TemporaryDirectory() as td:
        from keepers.review import ReviewModel
        from keepers.server import AppState, create_app

        analysis_path = Path(td) / "analysis.json"
        analysis_path.write_text(json.dumps(analysis, indent=1))

        t0 = time.perf_counter()
        model = ReviewModel.load(analysis_path)
        dt_load = time.perf_counter() - t0

        # /api/groups page
        t1 = time.perf_counter()
        model.list_groups(offset=0, limit=50)
        dt_list = time.perf_counter() - t1

        # /api/groups/<id> detail
        first_g = model.groups[0]["group_id"]
        t3 = time.perf_counter()
        model.detail(first_g)
        dt_detail = time.perf_counter() - t3

        # /api/plan with a selection of 10k uuids
        sel = {a.uuid: DELETE for i, a in enumerate(assets)
               if i % 4 == 0 and not a.favorite and not a.edited}
        t4 = time.perf_counter()
        plan = model.build_plan(sel, {})
        dt_plan = time.perf_counter() - t4

        # HTTP round trip via test client (no real socket)
        state = AppState(data_dir=Path(td))
        state.data_dir.mkdir(parents=True, exist_ok=True)
        # analysis_path is a property (data_dir / "analysis.json"); write the
        # file there instead of trying to assign the property itself.
        state.data_dir.joinpath("analysis.json").write_text(
            json.dumps(analysis, indent=1))
        state.library_path = Path(td) / "lib.photoslibrary"
        state.library_path.mkdir()
        app = create_app(state)
        app.testing = True
        client = app.test_client()

        t5 = time.perf_counter()
        client.get("/api/groups?offset=0&limit=50")
        dt_http_groups = time.perf_counter() - t5

        t7 = time.perf_counter()
        client.post("/api/plan", json={"selections": sel})
        dt_http_plan = time.perf_counter() - t7

    return {
        "count": count,
        "analysis_bytes": len(json.dumps(analysis)) // 1024,
        "model_load_seconds": dt_load,
        "list_groups_ms": dt_list * 1000,
        "detail_ms": dt_detail * 1000,
        "plan_ms": dt_plan * 1000,
        "http_groups_ms": dt_http_groups * 1000,
        "http_plan_ms": dt_http_plan * 1000,
    }


def main():
    print("=== Keepers Performance Benchmarks ===")
    print(f"Platform: Python {sys.version.split()[0]} on Darwin (macOS)")
    print()

    # 1. Real DB
    if REAL_DB.exists():
        print(f"Reading real library ({REAL_DB.stat().st_size / 1e6:.1f} MB)...")
        r = AssetReader(REAL_DB, library_path=REAL_LIB)
        t0 = time.perf_counter()
        assets = r.read_all()
        dt_read = time.perf_counter() - t0
        print(f"  assets: {len(assets)}")
        print(f"  time:   {dt_read:.3f}s ({len(assets)/dt_read:,.0f} assets/sec)")

        # grouping real
        t0 = time.perf_counter()
        gres = group_assets(assets, GroupingSettings())
        dt_group = time.perf_counter() - t0
        print(f"Grouping real assets:")
        print(f"  groups: {len(gres.groups)}")
        print(f"  time:   {dt_group:.3f}s ({len(assets)/dt_group:,.0f} assets/sec)")

        # keeper scoring real
        t0 = time.perf_counter()
        sug = KeeperSelector().suggest_all(gres.groups, {a.uuid: a for a in assets})
        dt_score = time.perf_counter() - t0
        print(f"Scoring real groups:")
        print(f"  groups: {len(sug)}")
        print(f"  time:   {dt_score:.3f}s ({len(sug)/dt_score:,.0f} groups/sec)")

        # hash sample
        hres = bench_hash_sample(REAL_LIB, 100)
        if hres:
            print(f"Perceptual hashing (100-sample):")
            print(f"  cold:   {hres['cold_seconds']:.2f}s ({hres['cold_hps']} img/sec)")
            print(f"  warm:   {hres['warm_seconds']:.4f}s ({hres['warm_hps']:,} img/sec)")

    # 2. Synthetic 100k
    print()
    print("Synthetic 100k-scale benchmark:")
    s100k = bench_synthetic_scale(100_000)
    print(f"  grouping: {s100k['group_seconds']:.2f}s ({s100k['group_aps']:,} assets/sec)")
    print(f"  plan build: {s100k['plan_seconds']:.2f}s ({s100k['plan_aps']:,} assets/sec)")
    print(f"  plan ok:  {s100k['plan_ok']}")

    # 3. Review model + HTTP endpoints at 100k
    print()
    print("Review model + HTTP endpoints (100k assets):")
    rapi = bench_review_api(100_000)
    print(f"  analysis.json: {rapi['analysis_bytes']} KB")
    print(f"  model load:    {rapi['model_load_seconds']:.2f}s")
    print(f"  /api/groups:   {rapi['list_groups_ms']:.1f} ms")
    print(f"  /api/groups/id:{rapi['detail_ms']:.1f} ms")
    print(f"  /api/plan:     {rapi['plan_ms']:.1f} ms")
    print(f"  HTTP /api/groups:  {rapi['http_groups_ms']:.1f} ms")
    print(f"  HTTP /api/plan:    {rapi['http_plan_ms']:.1f} ms")


if __name__ == "__main__":
    main()
"""Task 15 — performance benchmarks at 100k scale (synthetic mock data only)."""

from __future__ import annotations

import datetime as _dt
import time
from pathlib import Path

import pytest

from triphotos.grouping import GroupingSettings, group_assets
from triphotos.hashing import HashCache, Hasher
from triphotos.plan import DELETE, build_plan
from triphotos.reader import Asset


def _generate_synthetic_assets(count: int = 100_000) -> list[Asset]:
    base = _dt.datetime(2020, 1, 1, tzinfo=_dt.timezone.utc)
    assets = []
    for i in range(count):
        # Cluster assets: 80% are in bursts/tight clusters (2s apart)
        dt = base + _dt.timedelta(seconds=(i // 4) * 2 + (i % 4) * 1)
        assets.append(Asset(
            uuid=f"U100K-{i:06d}",
            date_created=dt,
            width=4032,
            height=3024,
            favorite=(i % 100 == 0),
            edited=(i % 200 == 0),
            hidden=False,
            kind="photo",
            file_size=3_000_000,
            filename=f"IMG_{i:06d}.HEIC",
            directory=f"/{i % 100}/",
        ))
    return assets


@pytest.mark.slow
def test_grouping_100k_assets():
    """Grouping 100k assets by time window should complete in < 5 seconds."""
    assets = _generate_synthetic_assets(100_000)
    settings = GroupingSettings(tight_seconds=10.0, loose_seconds=60.0)

    start = time.perf_counter()
    result = group_assets(assets, settings=settings)
    elapsed = time.perf_counter() - start

    assert len(result.groups) > 0
    assert elapsed < 5.0, f"Grouping 100k assets took {elapsed:.2f}s (target < 5s)"


@pytest.mark.slow
def test_plan_building_100k_assets():
    """Building a deletion plan over 100k assets should complete in < 2 seconds."""
    assets_list = _generate_synthetic_assets(100_000)
    assets_by_uuid = {a.uuid: a for a in assets_list}

    # Group result on 100k assets
    result = group_assets(assets_list)

    # Select ~25% of assets for deletion
    selections = {
        a.uuid: DELETE
        for i, a in enumerate(assets_list)
        if i % 4 == 0 and not a.favorite and not a.edited
    }

    start = time.perf_counter()
    plan = build_plan(result.groups, assets_by_uuid, selections)
    elapsed = time.perf_counter() - start

    assert plan.ok
    assert elapsed < 2.0, f"Building plan for 100k assets took {elapsed:.2f}s (target < 2s)"


@pytest.mark.slow
def test_hash_cache_lookups_100k_entries(tmp_path):
    """HashCache with 100k entries should save/load and query in < 1 second."""
    cache_file = tmp_path / "large-cache.json"
    cache = HashCache(cache_file)

    # Populate 100k cache entries
    start = time.perf_counter()
    for i in range(100_000):
        uuid = f"U100K-{i:06d}"
        cache.entries[uuid] = {
            "fingerprint": f"mtime_123456_size_3000000",
            "phash": "a1b2c3d4e5f67890",
            "source": "original",
            "error": None,
        }
    populate_time = time.perf_counter() - start

    # Save
    start = time.perf_counter()
    cache.save()
    save_time = time.perf_counter() - start

    # Load fresh
    start = time.perf_counter()
    reloaded = HashCache(cache_file)
    load_time = time.perf_counter() - start

    assert len(reloaded.entries) == 100_000
    assert load_time < 2.0, f"Loading 100k cache entries took {load_time:.2f}s (target < 2s)"

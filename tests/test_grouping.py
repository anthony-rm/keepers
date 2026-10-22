"""Task 4 — grouping and confidence tests."""

from __future__ import annotations

import datetime as _dt
import random

import pytest

from triphotos.grouping import (
    GroupingSettings, group_assets, haversine_m, hamming_hex,
)
from triphotos.reader import Asset

BASE = _dt.datetime(2024, 7, 14, 15, 0, 0, tzinfo=_dt.timezone.utc)


def mk(uuid, offset_s, **kw):
    """Asset at BASE + offset_s seconds."""
    kw.setdefault("kind", "photo")
    kw.setdefault("width", 4032)
    kw.setdefault("height", 3024)
    return Asset(uuid=uuid, date_created=BASE + _dt.timedelta(seconds=offset_s), **kw)


def settings(**kw):
    return GroupingSettings(**kw)


# ---------------------------------------------------------------------------
# window mechanics
# ---------------------------------------------------------------------------


def test_tight_chain_forms_one_group():
    assets = [mk("a", 0), mk("b", 3), mk("c", 7)]
    res = group_assets(assets, settings(tight_seconds=10, loose_seconds=60))
    assert len(res.groups) == 1
    g = res.groups[0]
    assert g.kind == "tight"
    assert g.asset_uuids == ("a", "b", "c")
    assert g.size == 3
    assert g.signals.max_gap_s == pytest.approx(4.0)
    assert g.signals.time_span_s == pytest.approx(7.0)
    assert res.ungrouped_uuids == []


def test_boundary_gap_is_inclusive_then_exclusive():
    assets = [mk("a", 0), mk("b", 10), mk("c", 30)]
    res = group_assets(assets, settings(tight_seconds=10, loose_seconds=60))
    assert [g.asset_uuids for g in res.groups] == [("a", "b")]
    assert res.ungrouped_uuids == ["c"]

    res2 = group_assets(assets, settings(tight_seconds=9.9, loose_seconds=60))
    # both tight pairs break up; all three leftovers chain inside the loose window
    assert [g.kind for g in res2.groups] == ["loose"]
    assert res2.groups[0].asset_uuids == ("a", "b", "c")
    assert res2.groups[0].confidence == "low"


def test_windows_come_from_settings_not_constants():
    assets = [mk("a", 0), mk("b", 20), mk("c", 40)]
    # with a loose window of 15 s nothing chains at all
    assert group_assets(assets, settings(tight_seconds=10, loose_seconds=15)).groups == []
    wide = group_assets(assets, settings(tight_seconds=25, loose_seconds=60))
    assert len(wide.groups) == 1 and wide.groups[0].size == 3
    assert wide.groups[0].kind == "tight"
    # a huge loose window merges far-apart leftovers
    assert group_assets(assets, settings(tight_seconds=1, loose_seconds=600)).groups[0].size == 3


def test_settings_validation():
    with pytest.raises(ValueError):
        GroupingSettings(tight_seconds=60, loose_seconds=10)
    with pytest.raises(ValueError):
        GroupingSettings(tight_seconds=-1)


def test_singletons_and_undated_are_not_groups():
    assets = [mk("solo", 0), Asset(uuid="nodate"),
              mk("pair1", 500), mk("pair2", 503)]
    res = group_assets(assets, settings(tight_seconds=10, loose_seconds=60))
    assert [g.asset_uuids for g in res.groups] == [("pair1", "pair2")]
    assert res.ungrouped_uuids == ["solo"]
    assert res.undated_uuids == ["nodate"]


def test_no_asset_belongs_to_two_groups():
    assets = []
    for i in range(60):
        assets.append(mk(f"u{i}", i * 3))
    res = group_assets(assets, settings(tight_seconds=10, loose_seconds=30))
    seen = [u for g in res.groups for u in g.asset_uuids]
    assert len(seen) == len(set(seen))
    assert set(seen) | set(res.ungrouped_uuids) == {a.uuid for a in assets}


# ---------------------------------------------------------------------------
# signals
# ---------------------------------------------------------------------------


def test_burst_linked_group_is_high_confidence():
    assets = [mk(f"b{i}", i * 2, burst_id="BURST-7") for i in range(4)]
    [g] = group_assets(assets, settings()).groups
    assert g.signals.burst_linked is True
    assert g.confidence == "high"


def test_party_scene_same_time_different_subjects_is_low_confidence():
    """Close in time, different subjects: loose window, weak signals -> low."""
    assets = [
        mk("p1", 0, width=4032, height=3024, latitude=48.8566, longitude=2.3522),
        mk("p2", 30, width=1920, height=1080, latitude=48.8700, longitude=2.3600),
        mk("p3", 58, width=3024, height=4032, latitude=48.8800, longitude=2.4000),
    ]
    [g] = group_assets(assets, settings(tight_seconds=10, loose_seconds=60)).groups
    assert g.kind == "loose" and g.confidence == "low"
    assert g.signals.gps_close is False
    assert g.signals.same_dimensions is False
    assert g.signals.dimension_variants == 3
    assert g.signals.burst_linked is False


def test_gps_proximity_signal():
    near = [mk("n1", 0, latitude=48.8566, longitude=2.3522),
            mk("n2", 4, latitude=48.85660, longitude=2.35230)]
    [g] = group_assets(near, settings(gps_max_meters=100)).groups
    assert g.signals.gps_close is True
    assert g.signals.gps_max_meters < 20

    far = near + [mk("n3", 8, latitude=48.9000, longitude=2.4000)]
    [g2] = group_assets(far, settings(gps_max_meters=100)).groups
    assert g2.signals.gps_close is False
    assert g2.confidence == "medium"  # still a tight window

    no_gps = [mk("x", 0), mk("y", 3)]
    [g3] = group_assets(no_gps, settings()).groups
    assert g3.signals.gps_close is None


def test_phash_similarity_drives_confidence():
    assets = [mk("a", 0), mk("b", 5), mk("c", 9)]
    same = {"a": "ff00ff00ff00ff00", "b": "ff00ff00ff00ff01", "c": "ff00ff00ff00ff00"}
    [g] = group_assets(assets, settings(phash_max_distance=4), phashes=same).groups
    assert g.signals.phash_similar is True
    assert g.signals.phash_pairs == 3
    assert g.confidence == "high"

    different = {"a": "ffffffffffffffff", "b": "0000000000000000", "c": "0f0f0f0f0f0f0f0f"}
    [g2] = group_assets(assets, settings(phash_max_distance=4), phashes=different).groups
    assert g2.signals.phash_similar is False
    assert g2.confidence == "medium"


def test_videos_are_grouped_but_never_compared():
    assets = [
        mk("p1", 0, width=4032, height=3024),
        mk("v1", 3, kind="video", width=1920, height=1080, filename="clip.MOV"),
        mk("p2", 6, width=4032, height=3024),
    ]
    [g] = group_assets(assets, settings()).groups
    assert set(g.asset_uuids) == {"p1", "v1", "p2"}
    # the 1920x1080 video must not count as a dimension variant
    assert g.signals.dimension_variants == 1
    assert g.signals.same_dimensions is True
    # and a video hash must never influence the photo comparison
    hashes = {"p1": "ffffffffffffffff", "p2": "ffffffffffffffff", "v1": "0000000000000000"}
    [g2] = group_assets(assets, settings(phash_max_distance=2), phashes=hashes).groups
    assert g2.signals.phash_pairs == 1
    assert g2.signals.phash_similar is True


def test_haversine_and_hamming_helpers():
    assert haversine_m(48.8566, 2.3522, 48.8566, 2.3522) == pytest.approx(0, abs=1e-6)
    # Paris -> Lyon is ~392 km
    assert 380_000 < haversine_m(48.8566, 2.3522, 45.7640, 4.8357) < 400_000
    assert hamming_hex("0000", "000f") == 4
    assert hamming_hex("ff", "ffff") is None      # length mismatch is incomparable
    assert hamming_hex("", "ff") is None


# ---------------------------------------------------------------------------
# determinism
# ---------------------------------------------------------------------------


def test_output_is_deterministic_under_input_permutation():
    assets = [mk(f"u{i}", i * 4, burst_id="B" if i < 3 else None) for i in range(12)]
    reference = group_assets(assets, settings()).groups
    for seed in range(5):
        shuffled = assets[:]
        random.Random(seed).shuffle(shuffled)
        again = group_assets(shuffled, settings()).groups
        assert [(g.group_id, g.group_key, g.asset_uuids, g.confidence) for g in again] == \
               [(g.group_id, g.group_key, g.asset_uuids, g.confidence) for g in reference]


def test_groups_are_ordered_chronologically():
    assets = [mk("late", 300), mk("late2", 302), mk("early", 0), mk("early2", 3)]
    groups = group_assets(assets, settings()).groups
    assert [g.asset_uuids for g in groups] == [("early", "early2"), ("late", "late2")]
    assert groups[0].start < groups[1].start


def test_for_asset_lookup():
    res = group_assets([mk("a", 0), mk("b", 2), mk("solo", 999)], settings())
    assert res.for_asset("a") is res.for_asset("b")
    assert res.for_asset("solo") is None
    assert res.grouped_asset_count == 2
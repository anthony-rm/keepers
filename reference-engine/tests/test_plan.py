"""Task 7 — deletion plan tests."""

from __future__ import annotations

import datetime as _dt
import json

import pytest

from triphotos.grouping import Group, GroupSignals, group_assets
from triphotos.plan import (
    DELETE, KEEP, KNOWN_OVERRIDES, OVERRIDE_DELETE_ALL, OVERRIDE_PROTECT,
    OVERRIDE_VIDEO, PlanRejected, V_BAD_OVERRIDE, V_DELETE_ALL, V_DELETE_VIDEO,
    V_LAST_KEEPER, V_NOT_IN_GROUP, V_PROTECTED_EDITED, V_PROTECTED_FAVORITE,
    V_PROTECTED_HIDDEN, V_UNKNOWN_UUID, build_plan,
)
from triphotos.reader import Asset

BASE = _dt.datetime(2024, 9, 9, 18, 0, 0, tzinfo=_dt.timezone.utc)


def photo(uuid, offset=0, **kw):
    kw.setdefault("kind", "photo")
    return Asset(uuid=uuid, date_created=BASE + _dt.timedelta(seconds=offset), **kw)


def make_group(uuid_list, group_id="g00001"):
    return Group(group_id=group_id, group_key="key", kind="tight", confidence="high",
                 asset_uuids=tuple(uuid_list), start=BASE, end=BASE,
                 signals=GroupSignals(time_span_s=5.0, max_gap_s=5.0))


def codes(plan):
    return sorted(v.code for v in plan.violations)


@pytest.fixture
def scene():
    assets = [
        photo("a", 0, width=4032, height=3024, file_size=3_000_000),
        photo("b", 2, width=3000, height=2000, file_size=2_000_000),
        photo("fav", 4, favorite=True, file_size=1_500_000),
    ]
    by_uuid = {a.uuid: a for a in assets}
    groups = [make_group(["a", "b", "fav"])]
    return groups, by_uuid


def test_valid_plan_summary(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"a": KEEP, "b": DELETE, "fav": KEEP},
                      reasons={"b": "superseded by a"})
    assert plan.ok
    assert plan.delete_uuids == ["b"]
    assert set(plan.keep_uuids) == {"a", "fav"}
    s = plan.summary()
    assert s["delete_count"] == 1 and s["keep_count"] == 2
    assert s["estimated_bytes"] == 2_000_000
    assert s["groups_affected"] == 1
    assert plan.items["b"].reason == "superseded by a"


def test_unselected_group_members_are_kept(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"b": DELETE})
    assert plan.ok
    assert plan.delete_uuids == ["b"]
    assert set(plan.keep_uuids) == {"a", "fav"}
    assert plan.items["a"].reason == "not selected"


def test_full_group_selection_deletes_every_marked_photo():
    # The full-group rule was removed 2026-11-16: marking every photo in a
    # group is a valid, executable plan. (Previously the group was reverted
    # to keep with a delete_all_in_group violation.) A second, unmarked
    # group keeps the library-level no_asset_survives rule out of the way —
    # it is about nuking the whole library, not one group.
    assets = [photo("a"), photo("b", 2), photo("c", 4),
              photo("x", 900), photo("y", 903)]
    by_uuid = {a.uuid: a for a in assets}
    plan = build_plan([make_group(["a", "b", "c"], "g1"),
                       make_group(["x", "y"], "g2")], by_uuid,
                      {"a": DELETE, "b": DELETE, "c": DELETE})
    assert plan.ok
    assert plan.delete_uuids == ["a", "b", "c"]
    assert not any(v.code == V_DELETE_ALL for v in plan.violations)


def test_partial_group_deletions_still_work_alongside_a_full_one():
    """Unrelated to any former full-group rule: deleting one group entirely
    must not interact with valid partial deletions in other groups."""
    assets = [photo("a", 0, width=4032, height=3024, file_size=3_000_000),
              photo("b", 2, width=3000, height=2000, file_size=2_000_000),
              photo("c", 4, width=2000, height=1500, file_size=1_000_000),
              photo("x", 6, width=4032, height=3024, file_size=3_000_000),
              photo("y", 8, width=3000, height=2000, file_size=2_000_000),
              photo("z", 10, width=2000, height=1500, file_size=1_000_000)]
    by_uuid = {a.uuid: a for a in assets}
    groups = [make_group(["a", "b", "c"], "g1"),
              make_group(["x", "y", "z"], "g2")]
    # g1: delete all three; g2: delete x and y, keep z
    plan = build_plan(groups, by_uuid,
                      {"a": DELETE, "b": DELETE, "c": DELETE,
                       "x": DELETE, "y": DELETE, "z": KEEP})
    assert plan.ok
    assert sorted(plan.delete_uuids) == ["a", "b", "c", "x", "y"]
    assert plan.items["z"].action == KEEP


def test_protection_still_fires_in_a_fully_marked_group(scene):
    """The protection cascade is untouched by the full-group removal: the
    favorite still blocks and reverts, the rest of the group still deletes."""
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"a": DELETE, "b": DELETE, "fav": DELETE})
    assert codes(plan) == [V_PROTECTED_FAVORITE]
    assert plan.items["fav"].action == KEEP
    assert set(plan.delete_uuids) == {"a", "b"}


def test_legacy_delete_all_override_decodes_but_does_nothing():
    """A session saved before 2026-11-16 may carry the delete_all override.
    It decodes as recognized (the string stays in KNOWN_OVERRIDES) and is
    inert: with the full-group rule gone nothing reads it. The second,
    unmarked group keeps the library-level no_asset_survives rule out of
    the way."""
    assets = [photo("a"), photo("b", 2), photo("fav", 4, favorite=True),
              photo("x", 900), photo("y", 903)]
    by_uuid = {a.uuid: a for a in assets}
    plan = build_plan(
        [make_group(["a", "b", "fav"], "g1"), make_group(["x", "y"], "g2")],
        by_uuid,
        {"a": DELETE, "b": DELETE, "fav": DELETE},
        overrides={u: {"delete_all", "protect"} for u in ("a", "b", "fav")},
    )
    assert plan.ok
    assert plan.delete_uuids == ["a", "b", "fav"]
    assert OVERRIDE_DELETE_ALL in KNOWN_OVERRIDES


def test_delete_favorite_without_override_is_blocked(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"fav": DELETE, "a": KEEP, "b": KEEP})
    assert codes(plan) == [V_PROTECTED_FAVORITE]
    assert plan.items["fav"].action == KEEP
    assert "favorited" in plan.violations[0].message


def test_delete_favorite_with_override_is_allowed(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"fav": DELETE, "a": KEEP, "b": KEEP},
                      overrides={"fav": {OVERRIDE_PROTECT}})
    assert plan.ok
    assert plan.delete_uuids == ["fav"]
    assert plan.summary()["overrides"] == {"fav": ["protect"]}


@pytest.mark.parametrize("flag,code", [
    ({"edited": True}, V_PROTECTED_EDITED),
    ({"hidden": True}, V_PROTECTED_HIDDEN),
])
def test_delete_edited_or_hidden_without_override_is_blocked(flag, code):
    assets = [photo("x", **flag), photo("y", 2)]
    by_uuid = {a.uuid: a for a in assets}
    plan = build_plan([make_group(["x", "y"])], by_uuid, {"x": DELETE, "y": KEEP})
    assert codes(plan) == [code]
    assert plan.items["x"].action == KEEP


def test_delete_video_without_override_is_blocked():
    assets = [photo("vid", kind="video"), photo("p", 2)]
    by_uuid = {a.uuid: a for a in assets}
    plan = build_plan([make_group(["vid", "p"])], by_uuid, {"vid": DELETE, "p": KEEP})
    assert codes(plan) == [V_DELETE_VIDEO]
    assert plan.items["vid"].action == KEEP

    ok_plan = build_plan([make_group(["vid", "p"])], by_uuid,
                         {"vid": DELETE, "p": KEEP},
                         overrides={"vid": {OVERRIDE_VIDEO}})
    assert ok_plan.ok and ok_plan.delete_uuids == ["vid"]


def test_unknown_uuid_is_rejected(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"a": KEEP, "b": DELETE, "ghost": DELETE})
    assert V_UNKNOWN_UUID in codes(plan)
    assert "ghost" not in plan.items


def test_ungrouped_uuid_is_rejected(scene):
    groups, by_uuid = scene
    by_uuid = dict(by_uuid)
    by_uuid["loner"] = photo("loner", 900)
    plan = build_plan(groups, by_uuid, {"loner": DELETE, "a": KEEP})
    assert codes(plan) == [V_NOT_IN_GROUP]
    assert "loner" not in plan.delete_uuids


def test_unknown_override_code_is_rejected(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"b": DELETE}, overrides={"b": {"yolo"}})
    assert V_BAD_OVERRIDE in codes(plan)


def test_bad_action_is_rejected(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"b": "maybe"})
    assert V_BAD_OVERRIDE in codes(plan)
    assert "maybe" not in plan.items


def test_last_keeper_rule():
    assets = [photo("a"), photo("b", 2)]
    by_uuid = {a.uuid: a for a in assets}
    plan = build_plan([make_group(["a", "b"])], by_uuid, {"a": DELETE, "b": DELETE},
                      overrides={u: {OVERRIDE_DELETE_ALL} for u in ("a", "b")})
    # the group override lets the full-group deletion rule pass, but the
    # library-level invariant still refuses to empty the plan
    assert V_LAST_KEEPER in codes(plan)


def test_summary_is_recomputed_from_the_plan_not_the_selection(scene):
    """Selection says delete; protection reverts it; summary must follow the plan."""
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"fav": DELETE})
    assert plan.summary()["delete_count"] == 0
    assert plan.summary()["keep_count"] == 3
    assert plan.summary()["estimated_bytes"] == 0


def test_strict_mode_raises(scene):
    groups, by_uuid = scene
    with pytest.raises(PlanRejected) as excinfo:
        build_plan(groups, by_uuid, {"fav": DELETE, "a": KEEP, "b": KEEP}, strict=True)
    assert [v.code for v in excinfo.value.violations] == [V_PROTECTED_FAVORITE]


def test_settings_are_carried_into_the_plan(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"b": DELETE},
                      settings={"tight_seconds": 10, "loose_seconds": 60})
    assert plan.summary()["settings"] == {"tight_seconds": 10, "loose_seconds": 60}


def test_plan_round_trips_to_json(scene, tmp_path):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"b": DELETE}, reasons={"b": "superseded by a"})
    path = tmp_path / "plan.json"
    plan.save(path)
    data = json.loads(path.read_text())
    assert data["summary"]["delete_count"] == 1
    entry = next(i for i in data["items"] if i["uuid"] == "b")
    assert entry["action"] == DELETE and entry["group_id"] == "g00001"
    assert not path.with_suffix(".json.tmp").exists()


def test_plan_against_a_real_grouping_run():
    """Integration: grouping -> plan, using the engine end to end."""
    assets = [photo(f"p{i}", i * 3, width=4032, height=3024,
                    file_size=1_000_000 + i) for i in range(4)]
    grouping = group_assets(assets)
    assert len(grouping.groups) == 1
    by_uuid = {a.uuid: a for a in assets}
    plan = build_plan(grouping.groups, by_uuid,
                      {"p0": KEEP, "p1": DELETE, "p2": DELETE, "p3": DELETE})
    assert plan.ok
    assert plan.delete_uuids == ["p1", "p2", "p3"]
    assert plan.summary()["estimated_bytes"] == 1_000_001 + 1_000_002 + 1_000_003
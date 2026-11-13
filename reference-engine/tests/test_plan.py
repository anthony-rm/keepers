"""Task 7 — deletion plan tests."""

from __future__ import annotations

import datetime as _dt
import json

import pytest

from triphotos.grouping import Group, GroupSignals, group_assets
from triphotos.plan import (
    DELETE, KEEP, OVERRIDE_DELETE_ALL, OVERRIDE_PROTECT, OVERRIDE_VIDEO,
    PlanRejected, V_BAD_OVERRIDE, V_DELETE_ALL, V_DELETE_VIDEO, V_LAST_KEEPER,
    V_NOT_IN_GROUP, V_PROTECTED_EDITED, V_PROTECTED_FAVORITE, V_PROTECTED_HIDDEN,
    V_UNKNOWN_UUID, build_plan,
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


def test_delete_all_is_reverted_but_does_not_block_other_deletions():
    # The whole group is selected for delete -> reverted to KEEP.  The plan
    # stays executable so other valid deletions across the library still run.
    assets = [photo("a"), photo("b", 2), photo("c", 4)]
    by_uuid = {a.uuid: a for a in assets}
    plan = build_plan([make_group(["a", "b", "c"])], by_uuid,
                      {"a": DELETE, "b": DELETE, "c": DELETE})
    assert codes(plan) == [V_DELETE_ALL]
    # the violation is reported but does not block execution (the group was
    # reverted to KEEP, so it is safe; nothing is actually deleted)
    assert plan.ok
    assert plan.delete_uuids == []
    assert all(i.action == KEEP for i in plan.items.values())
    assert plan.items["a"].reason == "reverted: full-group deletion blocked"


def test_delete_all_does_not_block_valid_deletions_in_other_groups():
    """The user's report: a full-group slip in one group must not block
    deleting superseded photos in other groups."""
    assets = [photo("a", 0, width=4032, height=3024, file_size=3_000_000),
              photo("b", 2, width=3000, height=2000, file_size=2_000_000),
              photo("c", 4, width=2000, height=1500, file_size=1_000_000),
              photo("x", 6, width=4032, height=3024, file_size=3_000_000),
              photo("y", 8, width=3000, height=2000, file_size=2_000_000),
              photo("z", 10, width=2000, height=1500, file_size=1_000_000)]
    by_uuid = {a.uuid: a for a in assets}
    groups = [make_group(["a", "b", "c"], "g1"),
              make_group(["x", "y", "z"], "g2")]
    # g1: delete a, b, c (full group slip) -> reverted to keep
    # g2: delete x and y, keep z (valid partial deletion)
    plan = build_plan(groups, by_uuid,
                      {"a": DELETE, "b": DELETE, "c": DELETE,
                       "x": DELETE, "y": DELETE, "z": KEEP})
    assert plan.ok
    assert sorted(plan.delete_uuids) == ["x", "y"]      # the valid ones survive
    # the full-group slip is reverted and reported
    assert any(v.code == V_DELETE_ALL for v in plan.violations)
    assert plan.items["a"].action == KEEP
    assert plan.items["b"].action == KEEP
    assert plan.items["c"].action == KEEP
    # the valid deletions are still planned
    assert plan.items["x"].action == DELETE
    assert plan.items["y"].action == DELETE
    assert plan.items["z"].action == KEEP


def test_delete_all_of_a_group_with_a_favorite_reports_the_favorite_first(scene):
    """Cascade: protection fires before the full-group rule, so the group is
    no longer fully deleted by the time that rule is evaluated."""
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid, {"a": DELETE, "b": DELETE, "fav": DELETE})
    assert codes(plan) == [V_PROTECTED_FAVORITE]
    assert plan.items["fav"].action == KEEP
    assert set(plan.delete_uuids) == {"a", "b"}


def test_delete_all_allowed_with_explicit_group_override(scene):
    groups, by_uuid = scene
    plan = build_plan(groups, by_uuid,
                      {"a": DELETE, "b": DELETE, "fav": DELETE},
                      overrides={u: {OVERRIDE_DELETE_ALL, OVERRIDE_PROTECT}
                                 for u in ("a", "b", "fav")})
    assert V_DELETE_ALL not in codes(plan)
    assert set(plan.delete_uuids) == {"a", "b", "fav"}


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
"""Task 13 — protection rules hardening unit tests (isolated mock data only)."""

from __future__ import annotations

import datetime as _dt
from pathlib import Path
from unittest.mock import MagicMock

import pytest

from keepers.deleter import Committer, CommitOutcome, DELETED, SKIPPED_EDITED, SKIPPED_FAVORITE, SKIPPED_MISSING
from keepers.live_state import LiveState
from triphotos.plan import (
    DELETE,
    KEEP,
    OVERRIDE_DELETE_ALL,
    OVERRIDE_PROTECT,
    OVERRIDE_VIDEO,
    V_DELETE_ALL,
    V_DELETE_VIDEO,
    V_PROTECTED_EDITED,
    V_PROTECTED_FAVORITE,
    V_PROTECTED_HIDDEN,
    DeletionPlan,
    PlanItem,
    build_plan,
)
from triphotos.reader import Asset


def _mock_asset(uuid: str, **kwargs) -> Asset:
    defaults = {
        "uuid": uuid,
        "kind": "photo",
        "date_created": _dt.datetime(2024, 1, 1, tzinfo=_dt.timezone.utc),
        "favorite": False,
        "edited": False,
        "hidden": False,
        "trashed": False,
        "file_size": 1024,
    }
    defaults.update(kwargs)
    return Asset(**defaults)


class MockGroup:
    def __init__(self, group_id: str, uuids: list[str]):
        self.group_id = group_id
        self.asset_uuids = tuple(uuids)


# ---------------------------------------------------------------------------
# Unit tests: Plan protection rules
# ---------------------------------------------------------------------------


def test_plan_refuses_deleting_favorite_without_override():
    assets = {"A1": _mock_asset("A1", favorite=True), "A2": _mock_asset("A2")}
    groups = [MockGroup("g1", ["A1", "A2"])]
    plan = build_plan(groups, assets, {"A1": DELETE})
    assert not plan.ok
    assert any(v.code == V_PROTECTED_FAVORITE for v in plan.violations)
    assert plan.items["A1"].action == KEEP


def test_plan_refuses_deleting_edited_without_override():
    assets = {"A1": _mock_asset("A1", edited=True), "A2": _mock_asset("A2")}
    groups = [MockGroup("g1", ["A1", "A2"])]
    plan = build_plan(groups, assets, {"A1": DELETE})
    assert not plan.ok
    assert any(v.code == V_PROTECTED_EDITED for v in plan.violations)


def test_plan_refuses_deleting_hidden_without_override():
    assets = {"A1": _mock_asset("A1", hidden=True), "A2": _mock_asset("A2")}
    groups = [MockGroup("g1", ["A1", "A2"])]
    plan = build_plan(groups, assets, {"A1": DELETE})
    assert not plan.ok
    assert any(v.code == V_PROTECTED_HIDDEN for v in plan.violations)


def test_plan_refuses_deleting_video_without_override():
    assets = {"V1": _mock_asset("V1", kind="video"), "A2": _mock_asset("A2")}
    groups = [MockGroup("g1", ["V1", "A2"])]
    plan = build_plan(groups, assets, {"V1": DELETE})
    assert not plan.ok
    assert any(v.code == V_DELETE_VIDEO for v in plan.violations)


def test_plan_allows_video_deletion_with_explicit_override():
    assets = {"V1": _mock_asset("V1", kind="video"), "A2": _mock_asset("A2")}
    groups = [MockGroup("g1", ["V1", "A2"])]
    plan = build_plan(groups, assets, {"V1": DELETE}, overrides={"V1": {OVERRIDE_VIDEO}})
    assert plan.ok
    assert plan.items["V1"].action == DELETE


def test_plan_refuses_entire_group_deletion_without_override():
    assets = {"A1": _mock_asset("A1"), "A2": _mock_asset("A2")}
    groups = [MockGroup("g1", ["A1", "A2"])]
    plan = build_plan(groups, assets, {"A1": DELETE, "A2": DELETE})
    # the group is reverted to keep; the violation is reported but no longer
    # blocks other groups' valid deletions (the user's complaint)
    assert any(v.code == V_DELETE_ALL for v in plan.violations)
    assert plan.ok
    assert plan.delete_uuids == []
    assert plan.items["A1"].action == KEEP
    assert plan.items["A2"].action == KEEP


def test_plan_allows_entire_group_deletion_with_group_override():
    assets = {"A1": _mock_asset("A1"), "A2": _mock_asset("A2"), "K1": _mock_asset("K1")}
    groups = [MockGroup("g1", ["A1", "A2"]), MockGroup("g2", ["K1"])]
    plan = build_plan(groups, assets, {"A1": DELETE, "A2": DELETE, "K1": KEEP}, overrides={"A1": {OVERRIDE_DELETE_ALL}})
    assert plan.ok
    assert plan.items["A1"].action == DELETE
    assert plan.items["A2"].action == DELETE


# ---------------------------------------------------------------------------
# Unit tests: Committer live re-check protection (mocked verifier & bridge)
# ---------------------------------------------------------------------------


def _mock_verifier(live_states: dict[str, LiveState]) -> MagicMock:
    """A verifier whose .query() returns the given live states."""
    v = MagicMock()
    v.availability.return_value.ok = True
    v.availability.return_value.reason = "ok"
    v.availability.return_value.detail = ""
    v.availability.return_value.as_dict.return_value = {"ok": True}
    v.query.side_effect = lambda uuids: {u: live_states[u] for u in uuids if u in live_states}
    return v


def _mock_bridge() -> MagicMock:
    b = MagicMock()
    b.open_library.return_value = None
    b.visible_count.return_value = 100
    b.delete_ids.return_value = {"A1": "deleted"}
    return b


def test_committer_skips_post_scan_favorited_asset(tmp_path):
    live = {
        "A1": LiveState(uuid="A1", exists=True, favorite=True, edited=False, verified=True),
    }
    committer = Committer(bridge=_mock_bridge(), verifier=_mock_verifier(live), data_dir=tmp_path)
    plan = DeletionPlan(items={"A1": PlanItem("A1", DELETE, group_id="g1")})

    fake_lib = tmp_path / "Fake.photoslibrary"
    fake_lib.mkdir()

    report = committer.commit(plan, library=fake_lib, scan_count=100, confirmed=True)
    assert report.ok
    assert len(report.deleted) == 0
    assert len(report.skipped) == 1
    assert report.skipped[0].outcome == SKIPPED_FAVORITE


def test_committer_skips_post_scan_edited_asset(tmp_path):
    live = {
        "A1": LiveState(uuid="A1", exists=True, favorite=False, edited=True, verified=True),
    }
    committer = Committer(bridge=_mock_bridge(), verifier=_mock_verifier(live), data_dir=tmp_path)
    plan = DeletionPlan(items={"A1": PlanItem("A1", DELETE, group_id="g1")})

    fake_lib = tmp_path / "Fake.photoslibrary"
    fake_lib.mkdir()

    report = committer.commit(plan, library=fake_lib, scan_count=100, confirmed=True)
    assert report.ok
    assert len(report.deleted) == 0
    assert len(report.skipped) == 1
    assert report.skipped[0].outcome == SKIPPED_EDITED


def test_committer_skips_post_scan_missing_asset(tmp_path):
    live = {
        "A1": LiveState(uuid="A1", exists=False, favorite=False, edited=False, verified=True),
    }
    committer = Committer(bridge=_mock_bridge(), verifier=_mock_verifier(live), data_dir=tmp_path)
    plan = DeletionPlan(items={"A1": PlanItem("A1", DELETE, group_id="g1")})

    fake_lib = tmp_path / "Fake.photoslibrary"
    fake_lib.mkdir()

    report = committer.commit(plan, library=fake_lib, scan_count=100, confirmed=True)
    assert report.ok
    assert len(report.deleted) == 0
    assert len(report.skipped) == 1
    assert report.skipped[0].outcome == SKIPPED_MISSING

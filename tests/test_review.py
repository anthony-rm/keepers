"""Task 11 — review model over analysis.json + the review HTTP endpoints."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from keepers.deleter import Committer, PhotosBridge
from keepers.live_state import LiveState
from keepers.review import ReviewModel
from keepers.server import AppState, create_app

# A tiny, fully hand-built analysis: two groups, one favorite, one video.
ANALYSIS = {
    "library": "/libs/Test.photoslibrary",
    "settings": {"tight_seconds": 10.0, "loose_seconds": 60.0,
                 "phash_max_distance": 10},
    "assets": {
        "KEEP1": {"uuid": "KEEP1", "kind": "photo", "date_created": "2024-05-01T10:00:00",
                  "width": 4000, "height": 3000, "favorite": False, "edited": False,
                  "hidden": False, "trashed": False, "is_screenshot": False,
                  "filename": "KEEP1.JPG", "original_filename": "KEEP1.JPG",
                  "file_size": 5_000_000, "latitude": 48.85, "longitude": 2.35,
                  "directory": "/0/", "burst_id": None},
        "DEL1": {"uuid": "DEL1", "kind": "photo", "date_created": "2024-05-01T10:00:02",
                 "width": 4000, "height": 3000, "favorite": False, "edited": False,
                 "hidden": False, "trashed": False, "is_screenshot": False,
                 "filename": "DEL1.JPG", "original_filename": "DEL1.JPG",
                 "file_size": 4_000_000, "latitude": 48.85, "longitude": 2.35,
                 "directory": "/0/", "burst_id": None},
        "FAV1": {"uuid": "FAV1", "kind": "photo", "date_created": "2024-05-02T09:00:00",
                 "width": 4000, "height": 3000, "favorite": True, "edited": False,
                 "hidden": False, "trashed": False, "is_screenshot": False,
                 "filename": "FAV1.JPG", "original_filename": "FAV1.JPG",
                 "file_size": 3_000_000, "latitude": None, "longitude": None,
                 "directory": "/0/", "burst_id": None},
        "VID1": {"uuid": "VID1", "kind": "video", "date_created": "2024-05-02T09:00:03",
                 "width": 1920, "height": 1080, "favorite": False, "edited": False,
                 "hidden": False, "trashed": False, "is_screenshot": False,
                 "filename": "VID1.MOV", "original_filename": "VID1.MOV",
                 "file_size": 40_000_000, "latitude": None, "longitude": None,
                 "directory": "/0/", "burst_id": None},
    },
    "thumbnails": {"KEEP1": "/t/KEEP1.JPG", "DEL1": "/t/DEL1.JPG",
                   "FAV1": "/t/FAV1.JPG", "VID1": None},
    "groups": [
        {"group_id": "g1", "group_key": "KEEP1", "kind": "tight",
         "confidence": "high", "asset_uuids": ["KEEP1", "DEL1"],
         "start": "2024-05-01T10:00:00", "end": "2024-05-01T10:00:02",
         "signals": {"time_span_s": 2.0, "max_gap_s": 2.0, "gps_close": True,
                     "gps_max_meters": 3.0, "same_dimensions": True,
                     "dimension_variants": 1, "burst_linked": False,
                     "phash_similar": True, "phash_pairs": 1}},
        {"group_id": "g2", "group_key": "FAV1", "kind": "tight",
         "confidence": "medium", "asset_uuids": ["FAV1", "VID1"],
         "start": "2024-05-02T09:00:00", "end": "2024-05-02T09:00:03",
         "signals": {"time_span_s": 3.0, "max_gap_s": 3.0, "gps_close": None,
                     "gps_max_meters": None, "same_dimensions": False,
                     "dimension_variants": 2, "burst_linked": False,
                     "phash_similar": None, "phash_pairs": 0}},
    ],
    "suggestions": {
        "g1": {"group_id": "g1", "keep": ["KEEP1"], "delete_suggested": ["DEL1"],
               "protected": ["KEEP1"], "reasons": {"DEL1": "superseded by KEEP1"},
               "scores": {"DEL1": {"quality": 0.9, "resolution": 0.85, "file_size": 0.95}},
               "revert": {"DEL1": "reverted: full-group deletion blocked"}},
        "g2": {"group_id": "g2", "keep": ["FAV1"], "delete_suggested": ["VID1"],
               "protected": ["FAV1"], "reasons": {"VID1": "video — kept by default, never ranked against photos"},
               "scores": {}},
    },
    "hashes": {},
    "ungrouped_uuids": [],
    "undated_uuids": [],
}


@pytest.fixture
def analysis_path(tmp_path):
    p = tmp_path / "analysis.json"
    p.write_text(json.dumps(ANALYSIS))
    return p


# ---------------------------------------------------------------------------
# ReviewModel
# ---------------------------------------------------------------------------


def test_groups_list_is_compact_and_paged(analysis_path):
    model = ReviewModel.load(analysis_path)
    page = model.list_groups(offset=0, limit=1)
    assert page["total"] == 2
    assert len(page["groups"]) == 1
    card = page["groups"][0]
    assert set(card) == {"group_id", "kind", "confidence", "size", "cover_uuid",
                         "time", "place"}
    assert card["size"] == 2
    assert card["place"] == "48.85, 2.35"
    assert "2024-05-01 10:00" in card["time"]


def test_cover_prefers_a_group_member_with_a_thumbnail(analysis_path):
    model = ReviewModel.load(analysis_path)
    assert model.by_id["g1"]["cover_uuid"] == "KEEP1"
    assert model.by_id["g2"]["cover_uuid"] == "FAV1"     # VID1 has no thumb


def test_detail_prechecks_engine_keepers(analysis_path):
    model = ReviewModel.load(analysis_path)
    detail = model.detail("g1")
    assert detail["size"] == 2
    by_uuid = {a["uuid"]: a for a in detail["assets"]}
    assert by_uuid["KEEP1"]["suggested"] == "keep"
    assert by_uuid["DEL1"]["suggested"] == "delete"


def test_detail_marks_protection(analysis_path):
    model = ReviewModel.load(analysis_path)
    by_uuid = {a["uuid"]: a for a in model.detail("g2")["assets"]}
    assert by_uuid["FAV1"]["protected"] == "favorite"
    assert by_uuid["FAV1"]["favorite"] is True
    assert by_uuid["VID1"]["protected"] == "video"
    assert by_uuid["VID1"]["video"] is True
    # protected assets are never pre-selected for deletion
    assert by_uuid["FAV1"]["suggested"] == "keep"


def test_unknown_group_is_none(analysis_path):
    assert ReviewModel.load(analysis_path).detail("nope") is None


def test_plan_preselecting_the_engine_suggestion_is_valid(analysis_path):
    model = ReviewModel.load(analysis_path)
    plan = model.build_plan({"DEL1": "delete", "VID1": "delete"})
    # the video needs an explicit override, so it must come back as keep+violation
    assert plan.delete_uuids == ["DEL1"]
    codes = {v.code for v in plan.violations}
    assert "delete_video" in codes
    assert plan.estimated_bytes == 4_000_000


def test_plan_refuses_deleting_a_favorite(analysis_path):
    model = ReviewModel.load(analysis_path)
    plan = model.build_plan({"FAV1": "delete", "VID1": "keep"})
    assert plan.delete_uuids == []
    assert any(v.code == "delete_favorite" for v in plan.violations)


def test_plan_accepts_an_explicit_protect_override(analysis_path):
    model = ReviewModel.load(analysis_path)
    plan = model.build_plan({"FAV1": "delete", "VID1": "keep"},
                            overrides={"FAV1": ["protect"]})
    assert plan.delete_uuids == ["FAV1"]


def test_detail_projects_reasons_and_scores(analysis_path):
    """Task 4: the engine's rationale reaches the UI, not just the analysis."""
    model = ReviewModel.load(analysis_path)
    by_uuid = {a["uuid"]: a for a in (model.detail("g1") or {})["assets"]}
    # reasons/scores are carried per asset from the suggestion block
    assert by_uuid["DEL1"]["reason"] == "superseded by KEEP1"
    assert by_uuid["DEL1"]["scores"]["quality"] == 0.9


def test_detail_surfaces_full_group_revert_reason(analysis_path):
    """A plan-level revert must be visible, not silent (Task 4)."""
    model = ReviewModel.load(analysis_path)
    # deleting every member of g1 is blocked by the plan model
    plan = model.build_plan({"KEEP1": "delete", "DEL1": "delete"})
    assert plan.violations
    assert any(v.code == "delete_all_in_group" for v in plan.violations)
    kept = [i for i in plan.items.values() if i.action == "keep"]
    assert any(i.reason == "reverted: full-group deletion blocked" for i in kept)


# ---------------------------------------------------------------------------
# HTTP endpoints
# ---------------------------------------------------------------------------


@pytest.fixture
def client(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.analysis_path.write_text(json.dumps(ANALYSIS))
    # a real library path on disk, so commit guard checks can run
    lib = tmp_path / "lib.photoslibrary"
    lib.mkdir(exist_ok=True)
    state.library_path = lib
    app = create_app(state)
    app.testing = True
    return app.test_client(), state


def test_groups_endpoint_pages(client):
    c, _ = client
    body = c.get("/api/groups?offset=0&limit=1").get_json()
    assert body["total"] == 2 and len(body["groups"]) == 1
    body = c.get("/api/groups").get_json()
    assert len(body["groups"]) == 2


def test_groups_endpoint_before_a_scan(tmp_path):
    state = AppState(data_dir=tmp_path / "empty")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    app = create_app(state)
    app.testing = True
    body = app.test_client().get("/api/groups").get_json()
    assert body["total"] == 0 and "scan" in body["error"]


def test_group_detail_endpoint(client):
    c, _ = client
    assert c.get("/api/groups/g1").get_json()["size"] == 2
    assert c.get("/api/groups/nope").status_code == 404


def test_plan_endpoint_returns_the_summary_the_commit_screen_shows(client):
    c, _ = client
    res = c.post("/api/plan", json={"selections": {"DEL1": "delete"}})
    body = res.get_json()
    assert res.status_code == 200
    assert body["summary"]["delete_count"] == 1
    assert body["summary"]["keep_count"] == 3
    assert body["ok"] is True


def test_plan_endpoint_surfaces_violations(client):
    c, _ = client
    body = c.post("/api/plan",
                  json={"selections": {"FAV1": "delete"}}).get_json()
    assert body["ok"] is False
    codes = {v["code"] for v in body["summary"]["violations"]}
    assert "delete_favorite" in codes


def test_plan_endpoint_rejects_a_bad_body(client):
    c, _ = client
    assert c.post("/api/plan", json={"selections": [1, 2]}).status_code == 400


def test_plan_endpoint_reverts_full_group_deletion_without_blocking(client):
    """delete_all_in_group reverts the group to keep; the plan stays
    executable so other groups' valid deletions are not blocked."""
    c, _ = client
    body = c.post("/api/plan",
                  json={"selections": {"KEEP1": "delete", "DEL1": "delete"}}).get_json()
    assert body["ok"] is True
    codes = {v["code"] for v in body["summary"]["violations"]}
    assert "delete_all_in_group" in codes
    # the full group is reverted to keep — nothing survives for deletion
    assert body["summary"]["delete_count"] == 0
    assert body["summary"]["keep_count"] == 4
    actions = {i["uuid"]: i["action"] for i in body["items"]}
    assert actions["KEEP1"] == "keep"
    assert actions["DEL1"] == "keep"


# ---------------------------------------------------------------------------#
# review persistence (Task 14 — verified groups + confidence ordering)
# ---------------------------------------------------------------------------#


def test_review_store_round_trips_verified(tmp_path):
    from keepers.review import ReviewDecisionStore
    store = ReviewDecisionStore(tmp_path / "review.json")
    store.save(123.0, {"A": "delete"}, {"A": ["protect"]}, verified=["g1", "g2"])
    out = store.load(123.0)
    assert out["verified"] == ["g1", "g2"]
    assert out["selections"] == {"A": "delete"}
    assert out["stale"] is False


def test_groups_exclude_verified_and_order_by_confidence(client):
    c, state = client
    # nothing verified yet -> both groups present, ordered high first
    body = c.get("/api/groups").get_json()
    assert body["total"] == 2
    assert [g["group_id"] for g in body["groups"]] == ["g1", "g2"]  # g1 high, g2 medium
    # mark g1 verified -> only g2 remains
    c.put("/api/review", json={"selections": {"DEL1": "delete"}, "overrides": {},
                               "verified": ["g1"]})
    body = c.get("/api/groups").get_json()
    assert body["total"] == 1
    assert body["groups"][0]["group_id"] == "g2"


def test_groups_endpoint_rejects_bad_verified(client):
    c, _ = client
    assert c.put("/api/review", json={"selections": {}, "overrides": {},
                                      "verified": "not-a-list"}).status_code == 400


def test_stale_verified_does_not_hide_fresh_groups(client, tmp_path):
    """After a rescan (analysis rewritten), old verified ids must not filter."""
    c, state = client
    c.put("/api/review", json={"selections": {}, "overrides": {},
                               "verified": ["g1", "g2"]})
    assert c.get("/api/groups").get_json()["total"] == 0
    # a rescan rewrites analysis.json -> the snapshot goes stale
    state.analysis_path.write_text(json.dumps(ANALYSIS))
    body = c.get("/api/groups").get_json()
    assert body["total"] == 2


# ---------------------------------------------------------------------------#
# commit endpoint (Task 11 — the product's last step)
# ---------------------------------------------------------------------------#


def test_commit_confirm_reports_summary_and_verifier(client):
    c, state = client
    state.verifier_factory = lambda: _AlwaysOkVerifier()
    body = c.post("/api/commit", json={"action": "confirm",
                                       "selections": {"DEL1": "delete"}}).get_json()
    assert body["phase"] == "confirm"
    assert body["plan_ok"] is True
    assert body["summary"]["delete_count"] == 1
    assert body["summary"]["keep_count"] == 3
    assert body["library"] is not None
    # verifier availability is reported, so the UI can warn before commit
    assert body["verifier"]["ok"] is True


def test_commit_confirm_refuses_an_invalid_plan(client):
    c, state = client
    state.verifier_factory = lambda: _AlwaysOkVerifier()
    body = c.post("/api/commit",
                  json={"action": "confirm",
                        "selections": {"FAV1": "delete"}}).get_json()
    assert body["phase"] == "confirm"
    assert body["plan_ok"] is False
    codes = {v["code"] for v in body["summary"]["violations"]}
    assert "delete_favorite" in codes


def test_commit_run_requires_explicit_confirmation(client):
    c, _ = client
    body = c.post("/api/commit",
                  json={"action": "run", "selections": {"DEL1": "delete"}}).get_json()
    assert body["ok"] is False
    assert body["aborted_reason"] == "not_confirmed"


def test_commit_dry_run_deletes_nothing(client, tmp_path):
    """A dry run must never touch Photos; the report says so."""
    c, state = client
    deleted = []

    class TrackingBridge(PhotosBridge):
        def __init__(self):
            super().__init__()

        def open_library(self, library_path):
            pass

        def visible_count(self):
            return 4   # matches the 4 assets in the analysis

        def delete_ids(self, uuids):
            deleted.extend(uuids)
            return {u: "deleted" for u in uuids}

    state.committer_factory = lambda: Committer(TrackingBridge(),
                                                verifier=_AlwaysOkVerifier(),
                                                data_dir=tmp_path)
    body = c.post("/api/commit",
                  json={"action": "dry_run", "confirmed": True,
                        "selections": {"DEL1": "delete"}}).get_json()
    assert body["ok"] is True
    assert deleted == []
    assert any(o["outcome"] == "dry_run" for o in body["outcomes"])


def test_commit_run_blocks_when_verifier_unavailable(client):
    c, state = client
    state.verifier_factory = lambda: _AlwaysUnavailableVerifier()
    body = c.post("/api/commit",
                  json={"action": "run", "confirmed": True,
                        "selections": {"DEL1": "delete"},
                        "reduced_protection": False}).get_json()
    assert body["ok"] is False
    assert body["aborted_reason"] == "verifier_unavailable"


def test_commit_run_proceeds_with_reduced_protection(client):
    c, state = client
    state.verifier_factory = lambda: _AlwaysUnavailableVerifier()
    state.committer_factory = lambda: _FakeCommitter()
    body = c.post("/api/commit",
                  json={"action": "run", "confirmed": True,
                        "selections": {"DEL1": "delete"},
                        "reduced_protection": True}).get_json()
    assert body["ok"] is True
    assert body["reduced_protection"] is True


def test_commit_status_endpoint_reports_state(client):
    c, state = client
    state.verifier_factory = lambda: _AlwaysOkVerifier()
    c.post("/api/commit", json={"action": "confirm",
                                "selections": {"DEL1": "delete"}})
    body = c.get("/api/commit").get_json()
    assert body["state"] == "confirming"
    assert body["report"]["phase"] == "confirm"


def test_commit_endpoint_rejects_bad_action(client):
    c, _ = client
    assert c.post("/api/commit",
                  json={"action": "frob", "selections": {}}).status_code == 400


def test_commit_endpoint_requires_a_library(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.analysis_path.write_text(json.dumps(ANALYSIS))
    app = create_app(state)
    app.testing = True
    body = app.test_client().post("/api/commit",
                                  json={"action": "confirm",
                                        "selections": {"DEL1": "delete"}}).get_json()
    assert "no library" in body["error"]


# -- helpers -----------------------------------------------------------------


class _AlwaysOkVerifier:
    def availability(self):
        from keepers.verifier import Availability
        return Availability(True, "ok", binary="fake")

    def query(self, uuids):
        return {u: LiveState(u, exists=True) for u in uuids}


class _AlwaysUnavailableVerifier:
    def availability(self):
        from keepers.verifier import Availability, REASON_NO_SWIFTC
        return Availability(False, REASON_NO_SWIFTC, detail="swiftc missing")


class _FakeCommitter:
    def __init__(self):
        from keepers.deleter import CommitReport, CommitOutcome
        self._report = CommitReport(planned_delete=1, reduced_protection=True)
        self._report.outcomes.append(CommitOutcome("DEL1", "deleted", ""))
        self._report.finished_at = self._report.started_at

    def commit(self, plan, **kw):
        return self._report
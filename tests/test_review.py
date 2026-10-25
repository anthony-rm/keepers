"""Task 11 — review model over analysis.json + the review HTTP endpoints."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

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
               "protected": ["KEEP1"], "reasons": {}, "scores": {}},
        "g2": {"group_id": "g2", "keep": ["FAV1"], "delete_suggested": ["VID1"],
               "protected": ["FAV1"], "reasons": {}, "scores": {}},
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


# ---------------------------------------------------------------------------
# HTTP endpoints
# ---------------------------------------------------------------------------


@pytest.fixture
def client(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.analysis_path.write_text(json.dumps(ANALYSIS))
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
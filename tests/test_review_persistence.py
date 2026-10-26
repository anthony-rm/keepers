"""UX plan Task 1 — review-state persistence + analysis-driven visibility.

The two criticals from the evaluation:
* decisions live in JS memory only and are lost on restart, and
* a fresh session cannot reach the review view because it was gated on a
  per-session ``phase === 'done'``.
Both are verified here against the API and the model, mirroring the probes
that exposed them (``probe_restart.py`` / ``probe_settings.py``).
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from keepers.review import ReviewDecisionStore
from keepers.server import AppState, create_app

from test_review import ANALYSIS


@pytest.fixture
def appdata(tmp_path):
    """An app data dir with a written analysis.json."""
    d = tmp_path / "appdata"
    d.mkdir(parents=True, exist_ok=True)
    (d / "analysis.json").write_text(json.dumps(ANALYSIS))
    return d


def make_client(appdata):
    state = AppState(data_dir=appdata)
    app = create_app(state)
    app.testing = True
    return app.test_client(), state


# ---------------------------------------------------------------------------
# ReviewDecisionStore
# ---------------------------------------------------------------------------


def test_store_round_trip(tmp_path):
    path = tmp_path / "review.json"
    store = ReviewDecisionStore(path)
    store.save(123.0, {"DEL1": "delete"}, {"FAV1": ["protect"]})
    got = store.load(123.0)
    assert got["stored"] is True
    assert got["stale"] is False
    assert got["selections"] == {"DEL1": "delete"}
    assert got["overrides"] == {"FAV1": ["protect"]}


def test_store_reports_stale_when_analysis_mtime_changes(tmp_path):
    store = ReviewDecisionStore(tmp_path / "review.json")
    store.save(100.0, {"DEL1": "delete"}, {})
    # a rescan rewrote analysis.json -> different mtime
    assert store.load(200.0)["stale"] is True


def test_store_absent_analysis_is_not_stored(tmp_path):
    got = ReviewDecisionStore(tmp_path / "nope.json").load(1.0)
    assert got == {"stored": False, "stale": False,
                   "selections": {}, "overrides": {}, "verified": []}


def test_store_corrupt_file_is_treated_as_absent(tmp_path):
    path = tmp_path / "review.json"
    path.write_text("not json{{{")
    got = ReviewDecisionStore(path).load(1.0)
    assert got["stored"] is False


# ---------------------------------------------------------------------------
# /api/review endpoint — the restart probe's mirror
# ---------------------------------------------------------------------------


def test_review_endpoint_round_trip_survives_a_restart(appdata):
    """PUT then GET returns the decisions; a NEW AppState still sees them."""
    c, _ = make_client(appdata)
    res = c.put("/api/review", json={"selections": {"DEL1": "delete"},
                                     "overrides": {"FAV1": ["protect"]}})
    assert res.status_code == 200 and res.get_json()["ok"] is True

    # fresh AppState over the same data dir = a simulated restart
    c2, _ = make_client(appdata)
    body = c2.get("/api/review").get_json()
    assert body["stored"] is True
    assert body["stale"] is False
    assert body["selections"] == {"DEL1": "delete"}
    assert body["overrides"] == {"FAV1": ["protect"]}


def test_review_endpoint_flags_stale_after_a_rescan(appdata):
    c, _ = make_client(appdata)
    c.put("/api/review", json={"selections": {"DEL1": "delete"}, "overrides": {}})
    # rewrite analysis.json -> different mtime (a rescan)
    p = appdata / "analysis.json"
    data = json.loads(p.read_text())
    p.write_text(json.dumps(data))
    c2, _ = make_client(appdata)
    body = c2.get("/api/review").get_json()
    assert body["stale"] is True


def test_review_endpoint_before_a_scan(tmp_path):
    state = AppState(data_dir=tmp_path / "empty")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    app = create_app(state)
    app.testing = True
    body = app.test_client().get("/api/review").get_json()
    assert body == {"stored": False, "stale": False,
                    "selections": {}, "overrides": {}}


def test_review_put_requires_an_analysis(tmp_path):
    state = AppState(data_dir=tmp_path / "empty")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    app = create_app(state)
    app.testing = True
    res = app.test_client().put("/api/review", json={"selections": {}})
    assert res.status_code == 400


def test_review_put_rejects_a_non_object_body(appdata):
    c, _ = make_client(appdata)
    assert c.put("/api/review", json={"selections": [1, 2]}).status_code == 400


# ---------------------------------------------------------------------------
# Visibility: review is reachable with an analysis alone (AD2)
# ---------------------------------------------------------------------------


def test_review_renders_with_an_analysis_and_no_scan(appdata):
    """A fresh session lands on the review view; no 'done' phase is needed."""
    c, state = make_client(appdata)
    groups = c.get("/api/groups?offset=0&limit=1").get_json()
    assert groups["total"] == 2          # the review section's gate
    # and the decisions a prior session saved are served to this session
    c.put("/api/review", json={"selections": {"DEL1": "delete"}, "overrides": {}})
    state2 = AppState(data_dir=appdata)   # restart
    c2 = create_app(state2).test_client()
    assert c2.get("/api/review").get_json()["selections"] == {"DEL1": "delete"}
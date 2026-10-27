"""The UX-polish contract: what a user can see, and what they cannot.

These tests drive the real API (pick -> scan -> review -> commit) with an
analysis present, then assert on the served page.  They pin the intent in
``docs/intent/keepers-ux.md``: the backend keeps computing metadata, the UI
never shows it.
"""

from __future__ import annotations

from pathlib import Path

from keepers.server import AppState, create_app
from tests.conftest import make_analysis
from triphotos.grouping import Group


# ---------------------------------------------------------------------------
# A populated review session: two groups, one favorite, one edited.
# ---------------------------------------------------------------------------

def _assets():
    return {
        "A1": {"uuid": "A1", "kind": "photo", "filename": "IMG_0001.HEIC",
               "width": 4032, "height": 3024, "file_size": 2400000,
               "created": "2024-03-01T09:00:00Z", "place": "Athens",
               "favorite": False, "edited": False, "hidden": False},
        "A2": {"uuid": "A2", "kind": "photo", "filename": "IMG_0002.HEIC",
               "width": 4032, "height": 3024, "file_size": 2500000,
               "created": "2024-03-01T09:00:02Z", "place": "Athens",
               "favorite": False, "edited": False, "hidden": False},
        "B1": {"uuid": "B1", "kind": "photo", "filename": "IMG_0003.HEIC",
               "width": 4032, "height": 3024, "file_size": 2600000,
               "created": "2024-03-01T09:10:00Z", "place": "Athens",
               "favorite": True, "edited": False, "hidden": False},
        "B2": {"uuid": "B2", "kind": "photo", "filename": "IMG_0004.HEIC",
               "width": 4032, "height": 3024, "file_size": 2700000,
               "created": "2024-03-01T09:10:02Z", "place": "Athens",
               "favorite": False, "edited": True, "hidden": False},
    }


def _groups():
    return [
        Group(group_id="g1", asset_uuids=["A1", "A2"], kind="burst",
              confidence="high", time="2024-03-01T09:00:00Z", place="Athens"),
        Group(group_id="g2", asset_uuids=["B1", "B2"], kind="burst",
              confidence="medium", time="2024-03-01T09:10:00Z", place="Athens"),
    ]


def _session(tmp_path: Path):
    """An app state with a finished scan and a library remembered."""
    state = AppState()
    state.data_dir = tmp_path / "data"
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.library_path = tmp_path / "Test.photoslibrary"
    state.analysis_path = state.data_dir / "analysis.json"
    analysis = make_analysis(_groups(), _assets(),
                             thumbnails={u: u for u in _assets()})
    state.analysis_path.write_text(__import__("json").dumps(analysis))
    app = create_app(state)
    app.config["TESTING"] = True
    return app.test_client(), state


def _page(client) -> str:
    return client.get("/").get_data(as_text=True)


# ---------------------------------------------------------------------------
# The API still computes everything (backend untouched)
# ---------------------------------------------------------------------------

def test_backend_still_computes_the_metadata_the_ui_hides(tmp_path):
    client, _state = _session(tmp_path)
    detail = client.get("/api/groups/g1").get_json()
    # the group carries time, place, confidence and size — the UI just
    # refuses to render them
    assert detail["time"] == "2024-03-01T09:00:00Z"
    assert detail["place"] == "Athens"
    assert detail["confidence"] == "high"
    assert detail["size"] == 2


def test_plan_endpoint_still_reports_counts_and_bytes(tmp_path):
    client, _state = _session(tmp_path)
    res = client.post("/api/plan", json={"selections": {"A2": "delete"}})
    body = res.get_json()
    assert body["ok"] is True
    assert body["summary"]["delete_count"] == 1
    assert body["summary"]["estimated_bytes"] == 2500000


# ---------------------------------------------------------------------------
# The served page carries no metadata, no jargon, no stacked cards
# ---------------------------------------------------------------------------

def test_served_page_has_no_group_metadata(tmp_path):
    """Time, place, confidence and photo count are computed but never drawn."""
    client, _state = _session(tmp_path)
    page = _page(client)
    assert "Athens" not in page
    assert "2024-03-01" not in page
    assert "High match" not in page
    assert "Medium match" not in page
    assert "confChip" not in page


def test_served_page_has_no_asset_counts_on_the_review_screen(tmp_path):
    client, _state = _session(tmp_path)
    page = _page(client)
    # the stat strip (Assets / Database MB / Originals on disk) is gone
    assert "stat-strip" not in page
    assert "id=\"summary\"" not in page
    assert "plan-bytes" not in page


def test_scan_screen_is_one_card(tmp_path):
    client, _state = _session(tmp_path)
    page = _page(client)
    assert 'id="scan-progress-card"' in page
    assert 'id="scan-done"' not in page
    assert 'id="scan-meta"' not in page


def test_review_defaults_to_keep_and_marks_only_deletions(tmp_path):
    """The cell markup has no always-on verdict tag; only the mark."""
    client, _state = _session(tmp_path)
    page = _page(client)
    assert 'class="cell-mark"' in page
    assert "cell-body" not in page
    # paint() toggles the delete class and nothing labels a kept photo
    assert "cell.classList.toggle('keep', cur === 'keep')" in page


def test_commit_is_one_button_with_no_dry_run(tmp_path):
    client, _state = _session(tmp_path)
    page = _page(client)
    assert 'id="commit"' in page
    assert "commitNow()" in page
    assert 'id="commit-dry"' not in page
    assert 'id="commit-run"' not in page
    assert 'id="commit-modal"' not in page
    assert "Dry run" not in page


def test_recovery_window_is_described_once_quietly(tmp_path):
    client, _state = _session(tmp_path)
    page = _page(client)
    assert page.count("Recently Deleted") <= 4   # note, result, footer, gate
    assert "Deleted photos go to Recently Deleted" in page


def test_protected_assets_keep_their_badge_but_use_plain_words(tmp_path):
    """Protection is a real constraint the user must see — but it must not
    read as an internal code name."""
    client, _state = _session(tmp_path)
    page = _page(client)
    # the favorite chip still exists (accessibility + the delete guard)
    assert "chip fav" in page
    # ...but the jargon label does not
    assert "reduced protection" not in page.lower()


def test_health_endpoint_still_exposes_the_library_card(tmp_path):
    """The backend contract is unchanged: /api/health still reports the
    summary the UI simply stopped rendering."""
    client, state = _session(tmp_path)
    body = client.get("/api/health").get_json()
    assert body["library_state"] == "ready"
    assert body["analysis_present"] is True


def test_review_queue_position_is_the_only_orientation(tmp_path):
    client, _state = _session(tmp_path)
    page = _page(client)
    assert 'id="review-pos"' in page
    assert 'id="review-total"' in page
    assert "Review queue" not in page
    assert "section-label\">Library" not in page

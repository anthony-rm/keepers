"""The UX-polish contract: the backend keeps computing, the UI never shows.

Two halves:

* the API half drives the real endpoints over a populated analysis and
  asserts the metadata (time, place, confidence, counts, bytes) is still
  computed — simplification of the copy must not degrade grouping or the
  protection rules;
* the page half asserts the served HTML carries none of it — not as values,
  not as labels, not as the machinery that would render them.

Source of truth: ``docs/intent/keepers-ux.md``; spec:
``docs/specs/keepers-ux-polish.md``.
"""

from __future__ import annotations

import json
import re

import pytest

from keepers.server import AppState, create_app
from tests.test_review import ANALYSIS   # 2 groups, 1 favourite, 1 video


@pytest.fixture
def client(tmp_path):
    """A test client over an app whose scan is already finished.

    ``AppState.analysis_path`` is derived from ``data_dir``, so the analysis
    is written where the app already looks for it.
    """
    state = AppState(data_dir=tmp_path / "appdata")
    state.library_path = tmp_path / "Test.photoslibrary"
    state.library_state = "ready"
    state.analysis_path.write_text(json.dumps(ANALYSIS))
    app = create_app(state)
    app.testing = True
    return app.test_client()


def _page(client) -> str:
    return client.get("/").get_data(as_text=True)


def _visible(html: str) -> str:
    """The page with code comments stripped.

    Comments legitimately name the jargon the UI deliberately hides, so the
    ban applies to what a user can see, not to the source.
    """
    html = re.sub(r"<!--.*?-->", "", html, flags=re.S)
    html = re.sub(r"/\*.*?\*/", "", html, flags=re.S)
    html = re.sub(r"(?m)^\s*//.*$", "", html)
    return html


# ---------------------------------------------------------------------------
# Backend untouched: everything is still computed
# ---------------------------------------------------------------------------

def test_group_detail_still_computes_time_place_and_confidence(client):
    detail = client.get("/api/groups/g1").get_json()
    assert detail["time"]
    assert detail["place"] == "48.85, 2.35"
    assert detail["confidence"] == "high"
    assert detail["size"] == 2


def test_plan_still_reports_counts_and_recoverable_bytes(client):
    body = client.post("/api/plan",
                       json={"selections": {"DEL1": "delete"}}).get_json()
    assert body["ok"] is True
    assert body["summary"]["delete_count"] == 1
    assert body["summary"]["estimated_bytes"] == 4_000_000


def test_protection_rules_still_fire_behind_the_simplified_ui(client):
    """Dropping the per-item override toggles must not weaken the guard."""
    body = client.post("/api/plan",
                       json={"selections": {"FAV1": "delete"}}).get_json()
    assert body["summary"]["delete_count"] == 0
    codes = {v["code"] for v in body["summary"]["violations"]}
    assert "delete_favorite" in codes


def test_health_still_carries_the_library_card(client):
    """The stat strip left the page, not the API."""
    body = client.get("/api/health").get_json()
    assert body["analysis_present"] is True
    assert body["library_state"] == "ready"


# ---------------------------------------------------------------------------
# The served page shows none of it
# ---------------------------------------------------------------------------

def test_page_never_renders_the_computed_values(client):
    """Strongest form of the ban: the values the API just returned appear
    nowhere in the markup — no place, no timestamp, no byte count, no uuid."""
    page = _page(client)
    detail = client.get("/api/groups/g1").get_json()
    assert detail["place"] not in page
    assert "48.85" not in page
    assert "2024-05-01" not in page
    assert "High match" not in page
    assert "Medium match" not in page
    assert "5000000" not in page and "4000000" not in page
    for uuid in ANALYSIS["assets"]:
        assert uuid not in page, uuid


def test_page_has_no_metadata_machinery(client):
    """Not just the values — the elements and helpers that would draw them."""
    page = _page(client)
    for gone in ("confChip", "detail.time", "detail.place", "stat-strip",
                 'id="summary"', "plan-bytes", "asset_count",
                 "originals_on_disk", "iCloud_optimized", "a.scores"):
        assert gone not in page, gone


def test_page_carries_no_banned_jargon(client):
    text = _visible(_page(client))
    for banned in ("candidate groups", "originals on disk",
                   "copying the database", "reading assets",
                   "grouping near-duplicates", "computing hashes",
                   "ranking the keepers", "reduced protection", "superseded",
                   "burst", "Tight window", "Loose window",
                   "Similarity threshold", "perceptual hash"):
        assert banned not in text, banned


def test_scan_screen_is_one_card(client):
    page = _page(client)
    assert 'id="scan-progress-card"' in page
    for gone in ('id="scan-done"', 'id="scan-meta"', 'id="scan-enter-review"'):
        assert gone not in page, gone


def test_review_offers_only_a_position_counter(client):
    page = _page(client)
    assert 'id="review-pos"' in page and 'id="review-total"' in page
    assert "Review queue" not in page


def test_commit_is_one_button_with_no_dry_run(client):
    page = _page(client)
    assert 'id="commit"' in page and "commitNow()" in page
    for gone in ('id="commit-dry"', 'id="commit-run"', 'id="commit-modal"',
                 "Dry run"):
        assert gone not in page, gone
    assert "Deleted photos go to Recently Deleted" in page


def test_protected_assets_still_get_a_visible_badge(client):
    """Protection is a real constraint, not internal jargon — it stays."""
    assert "chip fav" in _page(client)
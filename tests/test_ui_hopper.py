"""The served HTML must carry the hopper's three menus.

The UI is now three menus, not one stacked page: pick a library, then a scan
page with a clear loading animation, then the review page.  These tests pin
the markup so a later edit can't silently collapse the structure back into a
single stacked view.
"""

from __future__ import annotations

import re

from keepers.server import AppState, create_app


def _html() -> str:
    state = AppState()
    return create_app(state).test_client().get("/").get_data(as_text=True)


def test_three_menus_are_present():
    html = _html()
    assert 'id="setup-view"' in html
    assert 'id="scan-view"' in html
    assert 'id="review-view"' in html
    assert 'id="working-view"' in html


def test_scan_page_has_a_loading_animation():
    html = _html()
    assert 'class="scan-spinner"' in html
    assert 'id="scan-message"' in html
    assert 'id="scanfill"' in html
    # The scan page is a single loading card: when the scan finishes it is
    # replaced by the review page, so there is no separate "scan complete"
    # card to stack on top of it.
    assert 'id="scan-done"' not in html


def test_scan_complete_replaces_the_progress_card():
    """The done state must hide the progress card, not stack it under the
    completion card (the reported 'Scanning / Finishing up…' glitch)."""
    html = _html()
    # the progress card is a named element so refreshScan can toggle it
    assert 'id="scan-progress-card"' in html
    # on scan done, the progress card is hidden and only the done card shows
    assert "progressCard.style.display = 'none'" in html


def test_review_page_does_not_show_the_scan_button():
    html = _html()
    assert 'id="scan"' not in html          # the manual Scan button is gone
    assert 'id="scanbar"' not in html
    assert 'id="scan-status"' not in html


def test_topbar_menu_carry_the_actions():
    html = _html()
    assert 'id="menu"' in html
    assert 'closeLibrary()' in html
    assert 'openSettings()' in html


def test_keeper_function_is_fully_removed():
    """The keeper heuristic was deleted: no ranking, no suggestion, no ribbon.
    Every photo starts neutral and the user decides."""
    html = _html()
    assert 'keeper-ribbon' not in html
    assert 'isKeeper' not in html
    assert 'SUGGESTED' not in html
    assert 'a.suggested' not in html
    assert 'openKeeperInfo' not in html
    assert 'closeKeeperInfo' not in html
    assert 'keeper-modal' not in html


def test_unselect_button_and_review_mode_are_present():
    html = _html()
    assert 'id="unselect-all"' in html
    assert 'id="review-mode"' in html
    assert 'enterReviewMode()' in html


def test_undo_button_and_ready_button_are_gone():
    html = _html()
    assert 'id="undo"' not in html
    assert 'Undo' not in html
    assert 'when you\'re ready' not in html
    assert 'when you are ready' not in html
    # the U key no longer does undo — it clears the group's choices
    assert 'unselAll()' in html


def test_detail_cells_carry_no_filename_or_metadata():
    html = _html()
    assert 'a.filename' not in html       # the filename is no longer rendered
    assert 'a.uuid.slice(0, 8)' not in html
    assert 'a.width' not in html
    assert 'factorText' not in html       # the scoring factors are gone
    assert 'a.scores' not in html
    assert 'cell .fname' not in html      # the filename CSS is gone too


def test_favorites_get_their_own_chip():
    html = _html()
    assert "a.protected === 'favorite' ? 'chip fav'" in html


def test_close_library_clears_the_copying_pill():
    """After a library is closed, refresh()'s no-library branch must hide the
    loading indicator and re-enable the pick button — otherwise the stale
    text lingers on the onboarding screen."""
    html = _html()
    # the no-library branch of refresh() hides the pill and re-enables pick
    assert "if (status) status.style.display = 'none';" in html
    assert "if (pickAgain) pickAgain.disabled = false;" in html


def _visible_text(html: str) -> str:
    """The served page with code comments stripped.

    Comments legitimately name the jargon the UI deliberately hides, so the
    metadata ban applies to what a user can see, not to the source.
    """
    html = re.sub(r"<!--.*?-->", "", html, flags=re.S)
    html = re.sub(r"/\*.*?\*/", "", html, flags=re.S)
    html = re.sub(r"(?m)^\s*//.*$", "", html)
    return html


def test_no_technical_metadata_anywhere():
    """Phase 1: the forbidden strings from the UX spec never appear in the
    served page — the backend keeps computing them, the user never sees them."""
    text = _visible_text(_html())
    for banned in ("candidate groups", "originals on disk",
                   "copying the database", "reading assets",
                   "grouping near-duplicates", "computing hashes",
                   "ranking the keepers", "reduced protection",
                   "superseded", "burst",
                   "Tight window", "Loose window", "Similarity threshold",
                   "perceptual hash"):
        assert banned not in text, banned


def test_onboarding_has_exactly_one_control():
    """Phase 1 Task 3 + Phase 2 Task 8: one short line, one pick button,
    nothing else interactive."""
    html = _html()
    setup = html.split('id="setup-view"', 1)[1].split('</div>', 1)[0]
    assert setup.count("<button") == 1
    assert "Choose photo library…" in html
    assert "setup-line" in html
    assert "kicker" not in html


def test_commit_button_carries_the_exact_count():
    """Phase 1 Task 4 + Phase 2 Task 7: one button, label set from the plan,
    disabled when nothing is marked, no dry run, no thumbnails."""
    html = _html()
    assert 'id="commit"' in html
    assert "commitNow()" in html
    assert "n + ' marked photo'" in html
    assert "commitBtn.disabled = !p.ok || n === 0" in html
    assert "dry_run" not in html.split("</head>")[1]
    assert "Recently Deleted" in html


def test_review_cells_show_only_a_mark():
    """Phase 2 Task 5: photos to delete are marked, photos to keep are not.
    The old always-on keep/delete tag is gone; a red dot marks the chosen
    ones and nothing else."""
    html = _html()
    assert 'class="cell-mark"' in html
    # the mark is styled in, never labelled: paint() only toggles the class
    assert "cell.classList.toggle('delete'" in html
    assert ".verdict" not in html


def test_scan_finishes_replaces_the_scan_page():
    """Phase 2 Task 6: when the scan finishes the scan page is hidden and the
    review page is shown — the review grid is the completion confirmation."""
    html = _html()
    assert "view.style.display = 'none';" in html
    assert "document.getElementById('review-view').style.display = 'block';" in html


def test_header_bar_is_gone():
    """Phase 3 Task 12: no top bar, no brand block, no global menu button.
    The actions live in the review toolbar instead."""
    html = _html()
    assert "<header>" not in html
    assert 'class="brand"' not in html
    assert "closeLibrary()" in html
    assert "openSettings()" in html


def test_delete_all_has_a_confirmation_modal():
    html = _html()
    assert 'id="delete-all-modal"' in html
    assert 'id="delete-all-title"' in html
    assert 'Delete every photo in this group?' in html
    assert 'confirmDeleteAll()' in html
    assert 'closeDeleteAll()' in html
    assert 'delete_all' in html              # the override code the modal sends


def test_delete_all_guard_is_wired_into_both_toggle_paths():
    html = _html()
    # the grid-cell toggle
    assert 'toggleAsset(uuid, cell, paint)' in html
    assert 'maybeConfirmDeleteAll(snapshot)' in html
    # the fullscreen Space toggle
    assert 'rmToggle()' in html
    # the snapshot is captured before the toggle so "no" can restore it
    assert 'const snapshot = Object.assign({}, SELECTIONS);' in html
"""The served HTML must carry the hopper's three menus.

The UI is now three menus, not one stacked page: pick a library, then a scan
page with a clear loading animation, then the review page.  These tests pin
the markup so a later edit can't silently collapse the structure back into a
single stacked view.
"""

from __future__ import annotations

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
    assert 'id="scan-done"' in html
    assert 'id="scan-enter-review"' in html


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
    'copying the database' pill and re-enable the pick button — otherwise the
    stale text lingers on the onboarding screen."""
    html = _html()
    # the no-library branch of refresh() hides the pill and re-enables pick
    assert "if (status) status.style.display = 'none';" in html
    assert "if (pickAgain) pickAgain.disabled = false;" in html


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
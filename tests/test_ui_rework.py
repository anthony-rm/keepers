"""UX rework: close-library, analysis gate, keeper rules, review mode.

These tests pin the backend half of the changes the reviewer asked for:
the DELETE /api/library endpoint, the /api/analysis gate, the remembered
library choice surviving a restart, and the keeper rules modal content.
"""

from __future__ import annotations

import json

import pytest

from keepers.server import AppState, create_app

from test_review import ANALYSIS


# --------------------------------------------------------------------------- #
# /api/analysis — the review gate
# --------------------------------------------------------------------------- #

def test_analysis_endpoint_reports_absence_before_a_scan(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    body = create_app(state).test_client().get("/api/analysis").get_json()
    assert body["present"] is False
    assert body["library_path"] is None


def test_analysis_endpoint_reports_presence_after_a_scan(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.analysis_path.write_text(json.dumps(ANALYSIS))
    body = create_app(state).test_client().get("/api/analysis").get_json()
    assert body["present"] is True


def test_health_carries_analysis_present(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.analysis_path.write_text(json.dumps(ANALYSIS))
    body = create_app(state).test_client().get("/api/health").get_json()
    assert body["analysis_present"] is True


# --------------------------------------------------------------------------- #
# DELETE /api/library — close the library and clear the cached choice
# --------------------------------------------------------------------------- #

def test_close_library_drops_everything(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.analysis_path.write_text(json.dumps(ANALYSIS))
    (state.data_dir / "Photos.sqlite").write_bytes(b"x")
    lib = tmp_path / "lib.photoslibrary"
    lib.mkdir()
    state.library_path = lib
    state.library_state = "ready"
    state.remember_library(lib)

    res = create_app(state).test_client().delete("/api/library")
    assert res.status_code == 200
    assert res.get_json()["ok"] is True

    assert state.library_path is None
    assert state.library_state == "none"
    assert not state.analysis_path.exists()
    assert not (state.data_dir / "Photos.sqlite").exists()
    assert not state.library_file.exists()


def test_close_library_survives_a_restart(tmp_path):
    """Closing must also clear the remembered choice, so a restart shows the
    onboarding screen instead of re-adopting the old library."""
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    lib = tmp_path / "lib.photoslibrary"
    lib.mkdir()
    state.library_path = lib
    state.library_state = "ready"
    state.remember_library(lib)

    create_app(state).test_client().delete("/api/library")

    # a fresh AppState over the same dir = a simulated restart
    state2 = AppState(data_dir=tmp_path / "appdata")
    assert state2.library_path is None
    assert state2.library_state == "none"


def test_remembered_library_survives_a_restart(tmp_path):
    lib = tmp_path / "lib.photoslibrary"
    lib.mkdir()
    (lib / "database").mkdir()
    (lib / "database" / "Photos.sqlite").write_bytes(b"SQLite format 3")

    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.library_path = lib
    state.library_state = "ready"
    state.remember_library(lib)

    # a fresh AppState over the same dir = a simulated restart
    state2 = AppState(data_dir=tmp_path / "appdata")
    assert state2.library_path == lib
    assert state2.library_state == "ready"


def test_remembered_library_is_not_adopted_when_invalid(tmp_path):
    """A remembered path that no longer exists must not resurrect the state."""
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    state.library_file.write_text(json.dumps({"path": str(tmp_path / "gone.photoslibrary")}))

    state2 = AppState(data_dir=tmp_path / "appdata")
    assert state2.library_path is None
    assert state2.library_state == "none"


# --------------------------------------------------------------------------- #
# The keeper rules modal — the backend half is the ranking order itself
# --------------------------------------------------------------------------- #

def test_rank_key_order_is_the_documented_one():
    from triphotos.keeper import ScoreBreakdown
    fav = ScoreBreakdown(uuid="f", favorite=True, pixels=1, sharpness=1.0, file_size=1)
    big = ScoreBreakdown(uuid="b", pixels=10_000_000, sharpness=999.0, file_size=1000000000)
    hidden = ScoreBreakdown(uuid="h", hidden=True, pixels=10_000_000, sharpness=999.0)
    assert fav.rank_key > big.rank_key > hidden.rank_key


def test_protected_assets_are_never_suggested_for_deletion():
    from triphotos.keeper import KeeperSelector
    import datetime as _dt
    from triphotos.reader import Asset
    BASE = _dt.datetime(2024, 2, 9, 9, 0, 0, tzinfo=_dt.timezone.utc)
    sel = KeeperSelector(resolve_image_path=lambda a: None)
    sug = sel.suggest_group("g1", [
        Asset(uuid="v", kind="video", filename="v.MOV", date_created=BASE),
        Asset(uuid="f", filename="f.jpg", favorite=True, date_created=BASE),
        Asset(uuid="e", filename="e.jpg", edited=True, date_created=BASE),
        Asset(uuid="h", filename="h.jpg", hidden=True, date_created=BASE),
        Asset(uuid="p1", filename="p1.jpg", date_created=BASE),
        Asset(uuid="p2", filename="p2.jpg", width=1000, height=750, date_created=BASE),
    ])
    assert set(sug.keep) == {"v", "f", "e", "h"}
    assert set(sug.delete_suggested) == {"p1", "p2"}
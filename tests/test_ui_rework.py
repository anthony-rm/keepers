"""UX rework: close-library, analysis gate, review mode.

These tests pin the backend half of the changes the reviewer asked for:
the DELETE /api/library endpoint, the /api/analysis gate, and the
remembered library choice surviving a restart.  The keeper-ranking feature
was removed: there is no suggestion heuristic, the user chooses.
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
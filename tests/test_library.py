"""Task 9 — library picker, validation, and summary."""

from __future__ import annotations

import shutil
import time
from pathlib import Path

import pytest

from keepers.library import (LibrarySummary, PickerApi, is_photos_library,
                             summarise)
from keepers.server import AppState, create_app


# ---------------------------------------------------------------------------
# fixture: a real on-disk .photoslibrary bundle around the modern_db
# ---------------------------------------------------------------------------


@pytest.fixture
def bundle(tmp_path, modern_db):
    """A `Test.photoslibrary` with a database/Photos.sqlite and one original.

    ``modern_db`` is a temp ``.sqlite``; we move it into the bundle layout
    ``AssetReader`` and ``Asset.original_path`` expect, then insert rows so
    ``count``/``summarise`` see a populated library.
    """
    lib = tmp_path / "Test.photoslibrary"
    (lib / "database").mkdir(parents=True)
    (lib / "originals" / "0").mkdir(parents=True)

    # one photo with an original on disk, one video without (iCloud-away)
    modern_db.add(uuid="P1", kind=0, filename="P1.HEIC",
                  original_filename="P1.HEIC", directory="/0/",
                  width=4000, height=3000)
    modern_db.add(uuid="V1", kind=1, filename="V1.MOV",
                  original_filename="V1.MOV", directory="/0/")
    modern_db.con.commit()
    (lib / "originals" / "0" / "P1.HEIC").write_bytes(b"fake heic bytes")

    db_path = lib / "database" / "Photos.sqlite"
    shutil.move(str(modern_db.path), str(db_path))
    modern_db.con.close()
    return lib


# ---------------------------------------------------------------------------
# is_photos_library / summarise
# ---------------------------------------------------------------------------


def test_plain_directory_is_not_a_library(tmp_path):
    assert is_photos_library(tmp_path) is False


def test_missing_database_is_not_a_library(tmp_path):
    lib = tmp_path / "Empty.photoslibrary"
    lib.mkdir()
    assert is_photos_library(lib) is False


def test_valid_bundle_is_recognised(bundle):
    assert is_photos_library(bundle) is True


def test_summarise_counts_assets_and_finds_the_original(bundle):
    s = summarise(bundle, bundle / "database" / "Photos.sqlite")
    assert s.ok, s.error
    assert s.asset_count == 2
    assert s.originals_on_disk == 1           # only P1 is on disk
    assert s.originals_missing == 1
    assert s.iCloud_optimized is True          # one original away
    assert s.schema_table == "ZASSET"


def test_summarise_reports_the_name_and_size(bundle):
    s = summarise(bundle, bundle / "database" / "Photos.sqlite")
    assert s.name == "Test.photoslibrary"
    assert s.db_size_bytes == (bundle / "database" / "Photos.sqlite").stat().st_size


def test_summarise_alien_schema_is_a_clear_error(tmp_path):
    lib = tmp_path / "Alien.photoslibrary"
    (lib / "database").mkdir(parents=True)
    # an sqlite file with no asset table at all
    db = lib / "database" / "Photos.sqlite"
    import sqlite3
    con = sqlite3.connect(db)
    con.execute("CREATE TABLE ZSOMETHINGELSE (Z_PK INTEGER PRIMARY KEY)")
    con.commit()
    con.close()

    s = summarise(lib, db)
    assert not s.ok and s.error
    assert "schema" in s.error.lower()


def test_summarise_not_a_library(tmp_path):
    s = summarise(tmp_path / "nope.photoslibrary", tmp_path / "nope.sqlite")
    assert not s.ok
    assert "not a Photos library" in s.error


# ---------------------------------------------------------------------------
# PickerApi — background copy with an injected dialog
# ---------------------------------------------------------------------------


def test_pick_cancelled_returns_no_path():
    state = AppState(data_dir=Path("/tmp/x"))
    api = PickerApi(state, get_dialog=lambda **kw: None)
    res = api.pick_library()
    assert res == {"ok": False, "error": "cancelled"}


def test_pick_rejects_a_non_library(tmp_path):
    state = AppState(data_dir=tmp_path / "d")
    api = PickerApi(state, get_dialog=lambda **kw: (str(tmp_path),))
    res = api.pick_library()
    assert not res["ok"]
    assert "not a Photos library" in res["error"]


def test_pick_populates_the_summary_in_background(bundle):
    state = AppState(data_dir=Path(str(bundle.parent / "d")))
    api = PickerApi(state,
                    get_dialog=lambda **kw: (str(bundle),))
    state.picker = api
    res = api.pick_library()
    assert res["ok"] and res["library"] == str(bundle)
    for _ in range(40):                       # the bg thread finishes in ms
        if state.library_summary is not None:
            break
        time.sleep(0.05)
    assert state.library_summary is not None
    assert state.library_summary.asset_count == 2


# ---------------------------------------------------------------------------
# HTTP API
# ---------------------------------------------------------------------------


@pytest.fixture
def client(tmp_path):
    state = AppState(data_dir=tmp_path / "d")
    state.picker = PickerApi(state)
    app = create_app(state)
    app.testing = True
    return app.test_client(), state


def test_pick_endpoint_rejects_non_library(client):
    c, _ = client
    res = c.post("/api/library/pick", json={"path": "/tmp"})
    assert res.status_code == 400
    assert "not a Photos library" in res.get_json()["error"]


def test_summary_endpoint_reflects_a_finished_pick(client, bundle):
    c, state = client
    res = c.post("/api/library/pick", json={"path": str(bundle)})
    assert res.status_code == 200
    _wait_for_summary(state)
    body = c.get("/api/library/summary").get_json()
    assert body["summary"]["asset_count"] == 2
    assert body["path"].endswith("Test.photoslibrary")


def test_close_during_a_pick_does_not_let_the_copy_thread_resurrect_state(client, bundle):
    """Closing a library while its DB copy is in flight must not let the
    background thread write state back on completion — the generation guard
    is the only safe way to drop a daemon thread's callback."""
    c, state = client
    res = c.post("/api/library/pick", json={"path": str(bundle)})
    assert res.status_code == 200
    # the copy is in flight — close before it finishes
    close = c.delete("/api/library")
    assert close.status_code == 200
    # the copy thread may still be running; poll until it settles
    body = c.get("/api/library/summary").get_json()
    for _ in range(60):
        if body["state"] != "picking":
            break
        time.sleep(0.05)
        body = c.get("/api/library/summary").get_json()
    # the close wins: the library is gone, not resurrected by the copy thread
    assert body["state"] == "none"
    assert body["path"] is None
    assert body["summary"] is None


def test_summary_endpoint_empty_before_a_pick(client):
    c, _ = client
    body = c.get("/api/library/summary").get_json()
    assert body["state"] == "none"
    assert body["summary"] is None


def test_health_now_carries_the_library_card(client, bundle):
    c, state = client
    c.post("/api/library/pick", json={"path": str(bundle)})
    _wait_for_summary(state)
    body = c.get("/api/health").get_json()
    assert body["library_state"] in ("ready", "picking")
    assert body["library_summary"]["asset_count"] == 2


def _wait_for_summary(state, timeout: float = 5.0) -> None:
    import time

    deadline = time.time() + timeout
    while time.time() < deadline:
        if state.library_summary is not None:
            return
        time.sleep(0.05)
    raise AssertionError("the background pick never produced a summary")
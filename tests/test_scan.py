"""Task 10a — scan pipeline: phases, progress, persistence, HTTP layer."""

from __future__ import annotations

import json
import shutil
import time
from pathlib import Path

import pytest

from keepers.jobs import (ANALYSIS_FILENAME, PHASE_DONE, PHASE_FAILED,
                          PHASE_HASH, ScanJob, ScanState)
from keepers.library import PickerApi
from keepers.server import AppState, create_app
from triphotos.hashing import HashCache, Hasher, HashResult
from triphotos.reader import Asset


# ---------------------------------------------------------------------------
# fake hasher: image decoding (HEIC) is not in play for the pipeline itself
# ---------------------------------------------------------------------------


class FakeHasher(Hasher):
    def __init__(self, library, cache=None, **kw):
        super().__init__(library, cache=cache or HashCache(None))
        self.computed = 0
        self.skipped_videos = 0

    def hash_asset(self, asset):
        self.computed += 1
        digest = int.from_bytes(asset.uuid.encode(), "big") & (2**64 - 1)
        return HashResult(asset.uuid, f"{digest:016x}", "original", None)

    def hash_many(self, assets, progress=None):
        items = list(assets)
        out = {}
        for i, a in enumerate(items, 1):
            out[a.uuid] = self.hash_asset(a)
            if progress:
                progress(i, len(items))
        return out


# ---------------------------------------------------------------------------
# a small library with a burst of 3 near-identical shots + 1 lone shot
# ---------------------------------------------------------------------------


@pytest.fixture
def lib(tmp_path, modern_db):
    library = tmp_path / "Scan.photoslibrary"
    (library / "database").mkdir(parents=True)
    (library / "originals" / "0").mkdir(parents=True)
    base = 800_000_000                       # 2025-ish, unix epoch seconds
    for i in range(3):                       # burst: 2 s apart
        modern_db.add(uuid=f"B{i}", kind=0, filename=f"B{i}.JPG",
                      original_filename=f"B{i}.JPG", directory="/0/",
                      width=4000, height=3000,
                      date_created=base + i * 2, favorite=(i == 1))
        (library / "originals" / "0" / f"B{i}.JPG").write_bytes(b"jpg")
    modern_db.add(uuid="L1", kind=0, filename="L1.JPG",
                  original_filename="L1.JPG", directory="/0/",
                  width=1000, height=700, date_created=base + 90000)
    (library / "originals" / "0" / "L1.JPG").write_bytes(b"jpg")
    modern_db.con.commit()
    db_path = library / "database" / "Photos.sqlite"
    shutil.move(str(modern_db.path), str(db_path))
    modern_db.con.close()
    return library


def _job(library, tmp_path, **kw):
    data = tmp_path / "appdata"
    data.mkdir(exist_ok=True)
    return ScanJob(library, data / "Photos.sqlite", data / ANALYSIS_FILENAME,
                   hash_cache_path=data / "hash-cache.json",
                   hasher_factory=lambda cache=None, library=None: FakeHasher(
                       library or Path("."), cache=cache),
                   **kw)


# ---------------------------------------------------------------------------
# ScanJob.run — synchronous
# ---------------------------------------------------------------------------


def test_scan_runs_to_done_and_writes_analysis(lib, tmp_path):
    job = _job(lib, tmp_path)
    state = job.run()
    assert state.phase == PHASE_DONE, state.message
    assert state.percent == 100.0
    analysis = json.loads((tmp_path / "appdata" / ANALYSIS_FILENAME)
                          .read_text())
    assert analysis["library"] == str(lib)
    assert set(analysis["assets"]) == {"B0", "B1", "B2", "L1"}
    # the 2-second burst must land in one group, L1 must not be in it
    groups = [g for g in analysis["groups"] if "B0" in g["asset_uuids"]]
    assert len(groups) == 1
    assert "L1" not in groups[0]["asset_uuids"]
    # no automatic keeper suggestion is written any more
    assert "suggestions" not in analysis


def test_scan_reports_progress_per_phase(lib, tmp_path):
    seen = []
    job = _job(lib, tmp_path, progress=lambda s: seen.append(s.phase))
    job.run()
    # the copy phase is skipped-free: every phase must have been announced
    for phase in ("copy", "read", "group", "hash", "done"):
        assert phase in seen


def test_scan_hash_progress_is_monotonic(lib, tmp_path):
    percents = []
    job = _job(lib, tmp_path,
               progress=lambda s: percents.append(s.percent)
               if s.phase == PHASE_HASH else None)
    job.run()
    assert percents == sorted(percents)


def test_copy_skipped_when_snapshot_is_fresh(lib, tmp_path, monkeypatch):
    import os as _os

    job = _job(lib, tmp_path)
    live = lib / "database" / "Photos.sqlite"
    job.db_copy.parent.mkdir(parents=True, exist_ok=True)
    job.db_copy.write_bytes(b"snapshot")
    mtime = live.stat().st_mtime
    _os.utime(job.db_copy, (mtime + 100, mtime + 100))

    called = []
    monkeypatch.setattr("keepers.jobs.copy_db",
                        lambda *a, **k: called.append(a))
    job._copy()
    assert called == []                      # fresh copy: nothing to redo

    (live.parent / "Photos.sqlite-wal").write_bytes(b"dirty")
    job._copy()
    assert len(called) == 1                  # live WAL: the copy matters
    (live.parent / "Photos.sqlite-wal").unlink()


def test_failed_scan_reports_failure_not_partial_done(tmp_path):
    job = ScanJob(tmp_path / "ghost.photoslibrary", tmp_path / "c.sqlite",
                  tmp_path / "a.json")
    state = job.run()
    assert state.phase == PHASE_FAILED
    assert state.errors
    assert not (tmp_path / "a.json").exists()


def test_analysis_keeps_the_previous_file_on_failure(lib, tmp_path):
    data = tmp_path / "appdata"
    data.mkdir()
    marker = data / ANALYSIS_FILENAME
    marker.write_text('{"sentinel": true}')
    job = ScanJob(tmp_path / "ghost.photoslibrary", data / "c.sqlite", marker)
    state = job.run()
    assert state.phase == PHASE_FAILED
    assert json.loads(marker.read_text()) == {"sentinel": True}


def test_cancel_stops_a_scan_that_has_not_started(lib, tmp_path):
    """Closing the library mid-flight must stop the scan, not leave it
    running in the background and resurrecting state.scan."""
    job = _job(lib, tmp_path)
    job.cancel()
    state = job.run()
    # a cancelled scan is over — never 'done' or 'running'
    assert state.phase in (PHASE_FAILED, "cancelled")
    assert not state.running


def test_asset_records_and_thumbnails_land_in_analysis(lib, tmp_path):
    job = _job(lib, tmp_path)
    job.run()
    analysis = json.loads((tmp_path / "appdata" / ANALYSIS_FILENAME)
                          .read_text())
    b0 = analysis["assets"]["B0"]
    assert b0["width"] == 4000 and b0["favorite"] is False
    # the originals are real files on disk, so thumbnails resolve to them
    thumb = Path(analysis["thumbnails"]["B0"])
    assert thumb.name == "B0.JPG" and thumb.is_file()


# ---------------------------------------------------------------------------
# HTTP layer
# ---------------------------------------------------------------------------


@pytest.fixture
def client(lib, tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.library_path = lib
    state.picker = PickerApi(state)

    def make(*a, **kw):                       # production uses the real Hasher
        kw["hasher_factory"] = (lambda cache=None, library=None:
                                FakeHasher(library or Path("."), cache=cache))
        return ScanJob(*a, **kw)
    state.scan_job_factory = make

    app = create_app(state)
    app.testing = True
    return app.test_client(), state, tmp_path


def _start(client):
    res = client[0].post("/api/scan/start")
    assert res.status_code == 200
    return client[1]


def test_scan_start_requires_a_library(tmp_path):
    state = AppState(data_dir=tmp_path / "d")
    app = create_app(state)
    app.testing = True
    res = app.test_client().post("/api/scan/start")
    assert res.status_code == 400
    assert "library" in res.get_json()["error"]


def test_scan_status_reflects_progress(client, tmp_path):
    state = _start(client)
    state.scan_thread.join(timeout=30)
    body = client[0].get("/api/scan").get_json()
    assert body["phase"] == PHASE_DONE, body["message"]
    assert body["running"] is False
    assert body["percent"] == 100.0
    assert body["counts"].get("assets") == 4


def test_scan_start_rejects_concurrent_runs(client, tmp_path):
    state = _start(client)
    state.scan = ScanState(phase="hash")          # force "running"
    res = client[0].post("/api/scan/start")
    assert res.status_code == 409


def test_close_library_clears_scan_state(client, tmp_path):
    """DELETE /api/library must reset the scan so the UI can't keep showing
    the scan page after the library is closed."""
    state = _start(client)
    state.scan_thread.join(timeout=30)
    # a finished scan is visible on the scan page; closing must clear it
    assert state.scan.phase == PHASE_DONE
    res = client[0].delete("/api/library")
    assert res.status_code == 200
    body = client[0].get("/api/scan").get_json()
    assert body["phase"] == "idle"
    assert body["running"] is False
    h = client[0].get("/api/health").get_json()
    assert h["library_state"] == "none"
    assert h["analysis_present"] is False


def test_health_carries_scan_state(client, tmp_path):
    _start(client)
    client[1].scan_thread.join(timeout=30)
    body = client[0].get("/api/health").get_json()
    assert body["scan"]["phase"] == PHASE_DONE


def test_scan_start_threads_the_persisted_settings(client, tmp_path):
    """The settings POSTed are the settings the next scan actually uses (AD3)."""
    c, state, _ = client
    # settings changes happen in the review view, so an analysis exists first
    analysis = state.analysis_path
    analysis.parent.mkdir(parents=True, exist_ok=True)
    analysis.write_text(json.dumps({"assets": {}, "groups": [], "settings": {}}))
    # persist settings through the API first
    res = c.post("/api/settings", json={"tight_seconds": 5,
                                        "loose_seconds": 30,
                                        "phash_max_distance": 2})
    assert res.status_code == 200

    captured = {}

    def make(*a, **kw):
        captured["settings"] = kw.get("settings")
        return ScanJob(*a, **kw)
    state.scan_job_factory = make
    c.post("/api/scan/start")
    assert captured["settings"] is not None
    assert captured["settings"].tight_seconds == 5.0
    assert captured["settings"].loose_seconds == 30.0
    assert captured["settings"].phash_max_distance == 2


def test_thumb_serves_the_asset_file(client, tmp_path):
    _start(client)
    client[1].scan_thread.join(timeout=30)
    res = client[0].get("/api/thumb/B0")
    assert res.status_code == 200
    assert res.data == b"jpg"


def test_thumb_404s_before_any_scan(client):
    res = client[0].get("/api/thumb/NOPE")
    assert res.status_code == 404
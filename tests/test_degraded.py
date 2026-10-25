"""Task 14 — degraded-environment matrix unit tests (isolated mock data only)."""

from __future__ import annotations

import json
from pathlib import Path
from unittest.mock import patch

import pytest

from keepers.deleter import ABORT_VERIFIER_UNAVAILABLE, Committer, PhotosBridge
from keepers.helper import Helper
from keepers.library import is_photos_library, summarise
from keepers.review import ReviewModel
from keepers.server import AppState, create_app
from keepers.verifier import Verifier
from triphotos.hashing import Hasher, NONE, ORIGINAL
from triphotos.plan import DELETE, DeletionPlan, PlanItem
from triphotos.reader import Asset


# ---------------------------------------------------------------------------
# 1. Missing swiftc / build failure
# ---------------------------------------------------------------------------


def test_verifier_handles_missing_swiftc(tmp_path):
    v = Verifier(tmp_path)
    with patch("shutil.which", return_value=None):
        avail = v.availability()
        assert not avail.ok
        assert avail.reason == "swiftc_missing"


def test_committer_blocks_deletion_when_verifier_missing(tmp_path):
    h = Helper(tmp_path)
    v = Verifier(tmp_path)
    b = PhotosBridge(helper=h)
    committer = Committer(bridge=b, verifier=v, data_dir=tmp_path)

    plan = DeletionPlan(items={"A1": PlanItem("A1", DELETE, group_id="g1")})

    fake_lib = tmp_path / "Fake.photoslibrary"
    fake_lib.mkdir()

    with patch.object(v, "availability") as mock_avail:
        mock_avail.return_value.ok = False
        mock_avail.return_value.reason = "no_swiftc"
        mock_avail.return_value.detail = "swiftc not found"
        mock_avail.return_value.as_dict.return_value = {"ok": False, "reason": "no_swiftc"}

        report = committer.commit(plan, library=fake_lib, confirmed=True)
        assert not report.ok
        assert report.aborted_reason == ABORT_VERIFIER_UNAVAILABLE


# ---------------------------------------------------------------------------
# 2. Corrupted or missing library bundle
# ---------------------------------------------------------------------------


def test_is_photos_library_rejects_plain_dir(tmp_path):
    assert not is_photos_library(tmp_path)


def test_is_photos_library_rejects_missing_sqlite(tmp_path):
    bundle = tmp_path / "Bad.photoslibrary"
    bundle.mkdir()
    assert not is_photos_library(bundle)


def test_summarise_handles_non_existent_library(tmp_path):
    summary = summarise(tmp_path / "Ghost.photoslibrary", tmp_path / "ghost.sqlite")
    assert not summary.ok
    assert summary.error is not None
    assert "not a Photos library" in summary.error


# ---------------------------------------------------------------------------
# 3. Missing or corrupted analysis.json
# ---------------------------------------------------------------------------


def test_server_groups_api_handles_missing_analysis(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    app = create_app(state)
    app.testing = True

    client = app.test_client()
    res = client.get("/api/groups")
    assert res.status_code == 200
    data = res.get_json()
    assert data["total"] == 0
    assert "scan" in data["error"]


def test_server_thumb_api_handles_missing_analysis(tmp_path):
    state = AppState(data_dir=tmp_path / "appdata")
    state.data_dir.mkdir(parents=True, exist_ok=True)
    app = create_app(state)
    app.testing = True

    client = app.test_client()
    res = client.get("/api/thumb/A1")
    assert res.status_code == 404


def test_review_model_load_raises_on_corrupt_json(tmp_path):
    corrupt = tmp_path / "analysis.json"
    corrupt.write_text("{corrupt json")
    with pytest.raises(json.JSONDecodeError):
        ReviewModel.load(corrupt)


# ---------------------------------------------------------------------------
# 4. Hasher gracefully handles missing thumbnail files
# ---------------------------------------------------------------------------


def test_hasher_source_for_handles_missing_files(tmp_path):
    library = tmp_path / "Mock.photoslibrary"
    library.mkdir()
    hasher = Hasher(library=library)

    asset = Asset(uuid="A1", filename="A1.JPG", directory="/0/")
    kind, path = hasher.source_for(asset)
    assert kind == NONE
    assert path is None


def test_hasher_source_for_uses_original_if_present(tmp_path):
    library = tmp_path / "Mock.photoslibrary"
    orig_dir = library / "originals" / "0"
    orig_dir.mkdir(parents=True)
    orig_file = orig_dir / "A1.JPG"
    orig_file.write_bytes(b"image bytes")

    hasher = Hasher(library=library)
    asset = Asset(uuid="A1", filename="A1.JPG", directory="/0/")
    kind, path = hasher.source_for(asset)
    assert kind == ORIGINAL
    assert path == orig_file

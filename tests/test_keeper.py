"""Task 6 — keeper suggestion tests."""

from __future__ import annotations

import datetime as _dt

import pytest
from PIL import Image, ImageFilter

from triphotos.keeper import KeeperSelector, ScoreBreakdown, variance_of_laplacian
from triphotos.reader import Asset

BASE = _dt.datetime(2024, 2, 9, 9, 0, 0, tzinfo=_dt.timezone.utc)


def photo(uuid, **kw):
    kw.setdefault("kind", "photo")
    kw.setdefault("width", 4032)
    kw.setdefault("height", 3024)
    kw.setdefault("filename", f"{uuid}.jpg")
    kw.setdefault("date_created", BASE)
    return Asset(uuid=uuid, **kw)


def sharp_image(path, size=(600, 400)):
    from PIL import ImageDraw
    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGB", size, (255, 255, 255))
    d = ImageDraw.Draw(img)
    for i in range(0, size[0], 20):
        d.line([i, 0, i, size[1]], fill=(0, 0, 0), width=2)
    for j in range(0, size[1], 20):
        d.line([0, j, size[0], j], fill=(0, 0, 0), width=2)
    img.save(path)
    return path


def blurry_image(path, size=(600, 400)):
    sharp = sharp_image(path, size)
    with Image.open(sharp) as img:
        img.filter(ImageFilter.GaussianBlur(6)).save(path)
    return path


@pytest.fixture
def selector(tmp_path):
    def resolver(asset):
        return tmp_path / (asset.filename or "")
    return KeeperSelector(resolve_image_path=resolver)


def test_variance_of_laplacian_separates_sharp_from_blurry(tmp_path):
    s = variance_of_laplacian(sharp_image(tmp_path / "s.jpg"))
    b = variance_of_laplacian(blurry_image(tmp_path / "b.jpg"))
    assert s > b * 5, (s, b)
    assert s > 100


def test_sharp_wins_over_blurry(selector, tmp_path):
    sharp_image(tmp_path / "sharp.jpg")
    blurry_image(tmp_path / "blurry.jpg")
    sug = selector.suggest_group("g1", [
        photo("sharp", filename="sharp.jpg"),
        photo("blurry", filename="blurry.jpg"),
    ])
    assert sug.keep == ["sharp"]
    assert sug.delete_suggested == ["blurry"]
    assert "sharpness" not in sug.reasons["sharp"]  # reason text is human-facing
    assert sug.scores["sharp"].sharpness > sug.scores["blurry"].sharpness


def test_favorited_outranks_sharper(selector, tmp_path):
    sharp_image(tmp_path / "sharp.jpg")
    blurry_image(tmp_path / "faved.jpg")
    sug = selector.suggest_group("g1", [
        photo("sharp", filename="sharp.jpg"),
        photo("faved", filename="faved.jpg", favorite=True),
    ])
    assert sug.keep == ["faved"]
    assert sug.delete_suggested == ["sharp"]
    assert "favorited" in sug.reasons["faved"]


def test_hidden_outranks_screenshot_and_resolution(selector):
    sug = selector.suggest_group("g1", [
        photo("hidden", hidden=True),
        photo("shot", kind_subtype=2, filename="Capture d’écran 2024.png"),
    ])
    # hidden is protected and can never be proposed for deletion; the screenshot
    # (not hidden) wins the ranking and stays as keeper, so nothing is suggested
    assert set(sug.keep) == {"hidden", "shot"}
    assert sug.delete_suggested == []
    assert sug.scores["shot"].rank_key > sug.scores["hidden"].rank_key


def test_resolution_outranks_sharpness(selector, tmp_path):
    """>- chain is documented as resolution BEFORE sharpness."""
    sharp_image(tmp_path / "small.jpg", size=(600, 400))
    blurry_image(tmp_path / "big.jpg", size=(1200, 800))
    sug = selector.suggest_group("g1", [
        photo("small", filename="small.jpg", width=600, height=400),
        photo("big", filename="big.jpg", width=1200, height=800),
    ])
    assert sug.keep == ["big"]
    assert sug.scores["small"].sharpness > sug.scores["big"].sharpness


def test_screenshot_loses_to_equivalent_real_photo(selector, tmp_path):
    sharp_image(tmp_path / "a.jpg")
    sharp_image(tmp_path / "b.png")
    sug = selector.suggest_group("g1", [
        photo("shot", filename="b.png", width=1170, height=2532,
              screenshot_detected=True),
        photo("real", filename="a.jpg", width=1170, height=2532),
    ])
    # screenshot loses only when the other axes tie: same pixels, same sharpness
    assert sug.keep == ["real"]


def test_never_proposes_deleting_everything(selector):
    assets = [photo(f"p{i}", width=1000 - i * 10, height=800) for i in range(4)]
    sug = selector.suggest_group("g1", assets)
    assert len(sug.keep) == 1
    assert len(sug.delete_suggested) == 3
    assert set(sug.keep) | set(sug.delete_suggested) == {a.uuid for a in assets}


def test_single_asset_group_proposes_no_deletion(selector):
    sug = selector.suggest_group("g1", [photo("only")])
    assert sug.keep == ["only"]
    assert sug.delete_suggested == []


def test_videos_and_protected_are_never_suggested_for_deletion(selector, tmp_path):
    sharp_image(tmp_path / "p.jpg")
    sug = selector.suggest_group("g1", [
        photo("video", kind="video", filename="clip.MOV", width=1920, height=1080),
        photo("fav", filename="p.jpg", favorite=True),
        photo("edited", filename="p.jpg", edited=True),
        photo("hidden", filename="p.jpg", hidden=True),
        photo("plain1", filename="p.jpg"),
        photo("plain2", filename="p.jpg", width=1000, height=750),
    ])
    # the favorite wins the ranking; protected assets stay, and only the
    # unprotected losers are proposed for deletion
    assert set(sug.keep) == {"video", "fav", "edited", "hidden"}
    assert set(sug.delete_suggested) == {"plain1", "plain2"}
    assert "video" in sug.protected and "fav" in sug.protected
    assert "video — kept by default" in sug.reasons["video"]
    assert "favorited" in sug.reasons["fav"]


def test_all_protected_group_suggests_nothing(selector):
    sug = selector.suggest_group("g1", [
        photo("fav", favorite=True), photo("vid", kind="video"),
    ])
    assert sorted(sug.keep) == ["fav", "vid"]
    assert sug.delete_suggested == []


def test_unreadable_image_does_not_break_ranking(tmp_path):
    sel = KeeperSelector(resolve_image_path=lambda a: tmp_path / "does-not-exist.jpg")
    sug = sel.suggest_group("g1", [
        photo("a", width=1000, height=750),
        photo("b", width=2000, height=1500),
    ])
    assert sug.keep == ["b"]                      # resolution decided it
    assert sug.scores["a"].sharpness is None
    assert sug.scores["b"].sharpness is None


def test_broken_image_file_is_tolerated(tmp_path):
    bad = tmp_path / "bad.jpg"
    bad.write_bytes(b"not an image")
    sel = KeeperSelector(resolve_image_path=lambda a: bad)
    sug = sel.suggest_group("g1", [photo("a"), photo("b")])
    assert sug.keep and sug.delete_suggested


def test_deterministic_and_ordered(selector):
    assets = [photo(f"p{i}", width=1000 - i * 10, height=800) for i in range(5)]
    first = selector.suggest_group("g1", assets)
    second = selector.suggest_group("g1", list(reversed(assets)))
    assert first.keep == second.keep
    assert sorted(first.delete_suggested) == sorted(second.delete_suggested)
    assert first.delete_suggested == sorted(first.delete_suggested,
                                            key=lambda u: [a.uuid for a in assets].index(u))


def test_rank_key_order_is_the_documented_one():
    fav = ScoreBreakdown(uuid="f", favorite=True, pixels=1, sharpness=1.0, file_size=1)
    big = ScoreBreakdown(uuid="b", pixels=10_000_000, sharpness=999.0, file_size=1e9)
    hidden = ScoreBreakdown(uuid="h", hidden=True, pixels=10_000_000, sharpness=999.0)
    assert fav.rank_key > big.rank_key > hidden.rank_key
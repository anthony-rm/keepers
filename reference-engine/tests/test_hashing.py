"""Task 5 — perceptual hashing tests (real images, real imagehash)."""

from __future__ import annotations

import datetime as _dt

import pytest
from PIL import Image, ImageFilter

from triphotos.grouping import hamming_hex
from triphotos.hashing import HashCache, Hasher, hashes_only
from triphotos.reader import Asset

BASE = _dt.datetime(2024, 3, 2, 12, 0, 0, tzinfo=_dt.timezone.utc)


def make_image(path, seed=0, size=(640, 480)):
    """A structured, non-uniform image so phash is meaningful.

    Coarse blocks on purpose: the layout survives downscaling and re-encoding,
    which is exactly what the perceptual hash has to tolerate.
    """
    from PIL import ImageDraw

    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGB", size, (255, 255, 255))
    draw = ImageDraw.Draw(img)
    cols, rows = 4, 3
    bw, bh = size[0] // cols, size[1] // rows
    for r in range(rows):
        for c in range(cols):
            v = ((r * cols + c + seed) % 3) * 100
            draw.rectangle([c * bw, r * bh, (c + 1) * bw, (r + 1) * bh],
                           fill=(v, 255 - v, (v * 2) % 256))
    draw.ellipse([size[0] // 4, size[1] // 4, size[0] // 2, size[1] // 2],
                 fill=((seed * 60) % 256, 30, 220))
    draw.line([0, size[1] - 1, size[0] - 1, 0], fill=(10, 10, 10), width=3)
    img.save(path)
    return path


def photo(uuid, **kw):
    kw.setdefault("kind", "photo")
    kw.setdefault("directory", "0/")
    kw.setdefault("filename", f"{uuid}.jpeg")
    return Asset(uuid=uuid, date_created=BASE, **kw)


@pytest.fixture
def library(tmp_path):
    lib = tmp_path / "Test.photoslibrary"
    (lib / "originals").mkdir(parents=True)
    (lib / "resources").mkdir(parents=True)
    return lib


def test_hash_from_original(library, tmp_path):
    a = photo("AAAAAAAA", filename="orig.jpg")
    make_image(library / "originals" / "0" / "orig.jpg")
    hasher = Hasher(library, cache=HashCache(tmp_path / "cache.json"))
    res = hasher.hash_asset(a)
    assert res.hash_source == "original"
    assert res.ok and len(res.phash) == 16
    assert res.error is None


def test_resized_reencode_matches_original(library, tmp_path):
    """The whole point of a perceptual hash: survive resize + re-encode."""
    original = make_image(library / "originals" / "0" / "orig.jpg", seed=3)
    copy_path = tmp_path / "copy.jpg"
    with Image.open(original) as img:
        img.resize((320, 240)).save(copy_path, quality=60)

    hasher = Hasher(library, cache=HashCache(tmp_path / "c.json"))
    a = photo("BBBBBBBB", filename="orig.jpg")
    res = hasher.hash_asset(a)
    import imagehash
    ref = str(imagehash.phash(Image.open(copy_path).convert("RGB")))
    dist = hamming_hex(res.phash, ref)
    assert dist is not None and dist <= 6, f"phash drifted by {dist}"


def test_thumbnail_fallback_when_original_absent(library, tmp_path):
    uuid = "CCCCCCCC"
    thumb = library / "resources" / "derivatives" / uuid[0] / f"{uuid}_1_105_c.jpeg"
    make_image(thumb, seed=5)
    hasher = Hasher(library, cache=HashCache(tmp_path / "c.json"))
    res = hasher.hash_asset(photo(uuid, filename="missing.jpg"))
    assert res.hash_source == "thumbnail"
    assert res.ok
    assert res.source_path == str(thumb)
    import imagehash
    assert res.phash == str(imagehash.phash(Image.open(thumb).convert("RGB")))


def test_thumbnail_bucket_glob_fallback(library, tmp_path):
    """Unknown derivative naming still resolves, via a bucket scan."""
    uuid = "DDDDDDDD"
    odd = library / "resources" / "derivatives" / uuid[3] / f"{uuid}_weird_name.jpeg"
    make_image(odd, seed=7)
    res = Hasher(library, cache=HashCache(tmp_path / "c.json")).hash_asset(
        photo(uuid, filename="missing.jpg"))
    assert res.hash_source == "thumbnail" and res.ok


def test_no_source_is_explicit(library, tmp_path):
    res = Hasher(library, cache=HashCache(tmp_path / "c.json")).hash_asset(
        photo("EEEEEEEE", filename="gone.heic"))
    assert res.phash is None
    assert res.hash_source == "none"
    assert res.error and "no original" in res.error


def test_empty_original_file_is_not_used(library, tmp_path):
    """iCloud placeholders can exist as 0-byte files — must not be trusted."""
    uuid = "FFFF0000"
    path = library / "originals" / "0" / "empty.jpg"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"")
    res = Hasher(library, cache=HashCache(tmp_path / "c.json")).hash_asset(
        photo(uuid, filename="empty.jpg"))
    assert res.hash_source == "none" and res.phash is None


def test_corrupt_file_reports_error_without_crashing(library, tmp_path):
    path = library / "originals" / "0" / "broken.jpg"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"this is not a jpeg")
    res = Hasher(library, cache=HashCache(tmp_path / "c.json")).hash_asset(
        photo("GGGG0000", filename="broken.jpg"))
    assert res.phash is None
    assert res.hash_source == "original"          # we did try the original
    assert res.error and "Error" in res.error


def test_videos_are_never_hashed(library, tmp_path):
    lib_video = photo("HHHH0000", kind="video", filename="clip.MOV")
    vid_path = library / "originals" / "0" / "clip.MOV"
    vid_path.parent.mkdir(parents=True, exist_ok=True)
    vid_path.write_bytes(b"\x00" * 2048)
    hasher = Hasher(library, cache=HashCache(tmp_path / "c.json"))
    results = hasher.hash_many([
        lib_video,
        _with_original(library, "IIII0000", "img.jpg"),
    ])
    assert hasher.skipped_videos == 1
    assert results["HHHH0000"].phash is None
    assert results["HHHH0000"].hash_source == "none"
    assert set(hashes_only(results)) == {"IIII0000"}


def _with_original(library, uuid, name):
    make_image(library / "originals" / "0" / name, seed=11)
    return photo(uuid, filename=name)


def test_cache_hit_skips_recomputation(library, tmp_path):
    cache_path = tmp_path / "cache.json"
    asset = _with_original(library, "JJJJ0000", "cached.jpg")

    first = Hasher(library, cache=HashCache(cache_path))
    r1 = first.hash_many([asset])
    assert first.computed == 1
    assert cache_path.exists()

    second = Hasher(library, cache=HashCache(cache_path))
    r2 = second.hash_many([asset])
    assert second.computed == 0
    assert second.cache.hits == 1
    assert r1["JJJJ0000"].phash == r2["JJJJ0000"].phash
    assert r2["JJJJ0000"].hash_source == "original"


def test_cache_invalidated_when_source_changes(library, tmp_path):
    cache_path = tmp_path / "cache.json"
    asset = _with_original(library, "KKKK0000", "changing.jpg")
    first = Hasher(library, cache=HashCache(cache_path))
    old = first.hash_many([asset])["KKKK0000"].phash

    # replace the file with a clearly different image
    make_image(library / "originals" / "0" / "changing.jpg", seed=17, size=(800, 600))
    second = Hasher(library, cache=HashCache(cache_path))
    new = second.hash_many([asset])["KKKK0000"].phash
    assert second.computed == 1
    assert new != old


def test_cache_survives_corrupt_json(library, tmp_path):
    cache_path = tmp_path / "cache.json"
    cache_path.write_text("{not json")
    cache = HashCache(cache_path)
    assert cache.entries == {}
    cache.put("u", "f", Hasher(library, cache=cache).hash_asset(photo("u")))
    cache.save()
    assert HashCache(cache_path).entries


def test_progress_callback(library, tmp_path):
    assets = [_with_original(library, f"L{i:07d}", f"p{i}.jpg") for i in range(3)]
    seen = []
    Hasher(library, cache=HashCache(tmp_path / "c.json")).hash_many(
        assets, progress=lambda i, n: seen.append((i, n)))
    assert seen == [(1, 3), (2, 3), (3, 3)]


def test_default_phash_handles_heic(tmp_path):
    """The real-library blind spot: iPhones shoot HEIC by default.

    Without pillow-heif registered, PIL raises UnidentifiedImageError and
    every recent photo silently failed to hash (found on the live library,
    Oct 2026).  A HEIC and the same image as PNG must land in the same
    perceptual-hash neighbourhood.
    """
    pytest.importorskip("pillow_heif")
    import pillow_heif

    from triphotos.hashing import _default_phash

    src = tmp_path / "src.png"
    make_image(src, seed=7, size=(320, 240))
    heic = tmp_path / "same.heic"
    with Image.open(src) as img:
        pillow_heif.from_pillow(img).save(heic)

    h_heic = _default_phash(heic)
    h_png = _default_phash(src)
    assert h_heic and len(h_heic) == 16
    dist = hamming_hex(h_heic, h_png)
    assert dist is not None
    # re-encoding noise of <=2 bits: it's unmistakably the same photo
    assert dist <= 2
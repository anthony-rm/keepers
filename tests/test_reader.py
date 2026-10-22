"""Task 3 — asset reader tests."""

from __future__ import annotations

import datetime as _dt
import time

import pytest

from conftest import apple_ts
from triphotos.reader import AssetReader, SchemaError, SchemaMap, apple_time_to_datetime


def test_modern_layout_core_fields(modern_db):
    pk1 = modern_db.add(
        uuid="AAA-1", date_created=apple_ts("2024-05-01 10:00:00"),
        width=4032, height=3024, latitude=48.85, longitude=2.35,
        favorite=1, hidden=0, trashed_state=0, kind=0, directory="0/",
        filename="IMG_0001.HEIC", original_filename="IMG_0001.HEIC",
        file_size=2_500_000, uniform_type="public.heic",
    )
    modern_db.add_companion(pk1, ZTIMEZONEOFFSET=7200)

    r = modern_db.reader()
    assets = r.read_all()
    assert len(assets) == 1
    a = assets[0]
    assert a.uuid == "AAA-1"
    assert a.kind == "photo"
    assert a.is_photo and not a.is_video
    assert a.favorite is True
    assert a.hidden is False
    assert a.trashed is False
    assert a.width == 4032 and a.height == 3024
    assert a.aspect == pytest.approx(4032 / 3024)
    assert a.latitude == pytest.approx(48.85)
    assert a.has_gps
    assert a.tz_offset == 7200
    assert a.file_size == 2_500_000
    assert a.date_created == _dt.datetime(2024, 5, 1, 10, 0, tzinfo=_dt.timezone.utc)
    assert a.edited is False


def test_kind_classification_and_videos(modern_db):
    modern_db.add(uuid="P", kind=0, filename="a.HEIC", original_filename="a.HEIC")
    modern_db.add(uuid="V", kind=1, filename="b.MOV", original_filename="b.MOV")
    modern_db.add(uuid="T", kind=None, filename="c.mov",
                  uniform_type="com.apple.quicktime-movie")
    r = modern_db.reader()
    by_uuid = {a.uuid: a for a in r.read_all()}
    assert by_uuid["P"].kind == "photo"
    assert by_uuid["V"].is_video
    assert by_uuid["T"].is_video  # inferred from extension / uniform type


def test_trashed_filtering(modern_db):
    modern_db.add(uuid="live", trashed_state=0)
    modern_db.add(uuid="gone", trashed_state=1)
    r = modern_db.reader()
    live = r.read_all()
    assert [a.uuid for a in live] == ["live"]
    everything = r.read_all(include_trashed=True)
    assert {a.uuid for a in everything} == {"live", "gone"}
    assert r.count() == 1
    assert r.count(include_trashed=True) == 2


def test_edited_detection(modern_db):
    modern_db.add(uuid="clean", adjustment_ts=None, adjustments_state=0)
    modern_db.add(uuid="touched", adjustment_ts=apple_ts("2024-06-01 08:00:00"),
                  adjustments_state=0)
    modern_db.add(uuid="stated", adjustment_ts=None, adjustments_state=1)
    by_uuid = {a.uuid: a for a in modern_db.reader().read_all()}
    assert by_uuid["clean"].edited is False
    assert by_uuid["touched"].edited is True
    assert by_uuid["stated"].edited is True


def test_burst_and_screenshot_heuristics(modern_db):
    modern_db.add(uuid="b1", burst_id="BURST-9", burst_selection=1)
    modern_db.add(uuid="b2", burst_id="BURST-9", burst_selection=0)
    modern_db.add(uuid="shot", kind_subtype=2, filename="shot.png",
                  original_filename="Capture d’écran 2025-01-01.png", width=1000, height=400)
    by_uuid = {a.uuid: a for a in modern_db.reader().read_all()}
    assert by_uuid["b1"].burst_id == "BURST-9"
    assert by_uuid["shot"].is_screenshot
    assert not by_uuid["b1"].is_screenshot


def test_ordering_is_by_capture_date(modern_db):
    for i, ts in enumerate(["2024-05-03 09:00:00", "2024-05-01 09:00:00",
                            "2024-05-02 09:00:00"]):
        modern_db.add(uuid=f"u{i}", date_created=apple_ts(ts))
    dates = [a.date_created for a in modern_db.reader().read_all()]
    assert dates == sorted(dates)


def test_catalina_layout(catalina_db):
    pk1 = catalina_db.add(uuid="CAT-1", date_created=apple_ts("2019-08-01 12:00:00"),
                          width=1920, height=1080, latitude=45.0, longitude=1.0,
                          favorite=0, hidden=0, trashed_state=0, kind=0,
                          directory="1/", filename="IMG_9001.JPG",
                          original_filename="IMG_9001.JPG",
                          uniform_type="public.jpeg")
    catalina_db.add_companion(pk1, ZTIMEZONEOFFSET=-18000)
    r = catalina_db.reader()
    assert r.schema.table == "ZGENERICASSET"
    [a] = r.read_all()
    assert a.uuid == "CAT-1" and a.kind == "photo" and a.tz_offset == -18000


def test_minimal_layout_degrades_gracefully(minimal_db):
    minimal_db.add(uuid="M-1", date_created=apple_ts("2022-01-01 00:00:00"),
                   kind=0, filename="plain.jpg")
    minimal_db.add(uuid="M-2", date_created=apple_ts("2022-01-02 00:00:00"),
                   kind=1, filename="clip.mov")
    r = minimal_db.reader()
    assets = r.read_all()
    assert len(assets) == 2
    a = assets[0]
    assert a.width is None and a.height is None and a.pixels == 0
    assert a.latitude is None and not a.has_gps
    assert a.burst_id is None
    assert a.favorite is False
    assert a.trashed is False and a.hidden is False
    # optimistic join: no companion table at all must not break the query
    assert a.tz_offset is None
    assert {x.kind for x in assets} == {"photo", "video"}


def test_no_asset_table_raises(tmp_path):
    import sqlite3
    path = tmp_path / "alien.sqlite"
    con = sqlite3.connect(path)
    con.execute("CREATE TABLE SOMETHING_ELSE (Z_PK INTEGER)")
    con.commit()
    with pytest.raises(SchemaError):
        SchemaMap(con)


def test_original_path_resolution(modern_db, tmp_path):
    modern_db.add(uuid="p1", directory="0/", filename="abc123.HEIC")
    modern_db.add(uuid="nofile", directory=None, filename=None)
    by_uuid = {a.uuid: a for a in modern_db.reader().read_all()}
    lib = tmp_path / "Some.photoslibrary"
    assert by_uuid["p1"].original_path(lib) == lib / "originals" / "0" / "abc123.HEIC"
    assert by_uuid["nofile"].original_path(lib) is None


def test_uses_date_index(modern_db):
    """The ordered read must be index-backed, not a full scan + sort."""
    plan = modern_db.con.execute(
        "EXPLAIN QUERY PLAN SELECT ZUUID FROM ZASSET ORDER BY ZDATECREATED"
    ).fetchall()
    assert any("USING INDEX" in str(row) for row in plan), plan


def test_apple_time_conversion_edge_cases():
    assert apple_time_to_datetime(None) is None
    assert apple_time_to_datetime(0) is None
    assert apple_time_to_datetime("not a number") is None
    assert apple_time_to_datetime(0.0) is None


@pytest.mark.slow
def test_reads_100k_rows_in_seconds(tmp_path):
    import sqlite3
    from conftest import MODERN_COLUMNS, _build

    db = _build(tmp_path, "zasset_modern.sql", "ZASSET", MODERN_COLUMNS)
    rows = []
    base = apple_ts("2015-01-01 00:00:00")
    for i in range(100_000):
        rows.append((i + 1, f"UUID-{i}", base + i, 4032, 3024, 0, i % 7 == 0, 0, 0,
                     0 if i % 50 else 1, f"{i % 40}/", f"file{i}.HEIC", f"file{i}.HEIC"))
    db.con.executemany(
        "INSERT INTO ZASSET (Z_PK, ZUUID, ZDATECREATED, ZWIDTH, ZHEIGHT, ZLATITUDE,"
        " ZFAVORITE, ZHIDDEN, ZTRASHEDSTATE, ZKIND, ZDIRECTORY, ZFILENAME,"
        " ZORIGINALFILENAME) VALUES (" + ",".join("?" * 13) + ")", rows)
    db.con.commit()

    r = db.reader()
    start = time.perf_counter()
    n = 0
    for _ in r.read():
        n += 1
    elapsed = time.perf_counter() - start
    db.close()
    assert n == 100_000
    assert elapsed < 15, f"reading 100k rows took {elapsed:.1f}s"
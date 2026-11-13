"""Shared test helpers: fixture databases modeling real Photos.sqlite layouts."""

from __future__ import annotations

import datetime as _dt
import sqlite3
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

FIXTURES = Path(__file__).parent / "fixtures"

APPLE_EPOCH = _dt.datetime(2001, 1, 1, tzinfo=_dt.timezone.utc)


def apple_ts(text: str, tz: _dt.timezone = _dt.timezone.utc) -> float:
    """'2024-05-01 10:00:00' -> Core Data timestamp (seconds since 2001 UTC)."""
    dt = _dt.datetime.fromisoformat(text).replace(tzinfo=tz)
    return (dt - APPLE_EPOCH).total_seconds()


# logical field -> physical column, per layout
MODERN_COLUMNS = {
    "uuid": "ZUUID",
    "date_created": "ZDATECREATED",
    "width": "ZWIDTH",
    "height": "ZHEIGHT",
    "latitude": "ZLATITUDE",
    "longitude": "ZLONGITUDE",
    "favorite": "ZFAVORITE",
    "hidden": "ZHIDDEN",
    "trashed_state": "ZTRASHEDSTATE",
    "kind": "ZKIND",
    "kind_subtype": "ZKINDSUBTYPE",
    "burst_id": "ZBURSTIDENTIFIER",
    "burst_selection": "ZBURSTSELECTIONTYPE",
    "directory": "ZDIRECTORY",
    "filename": "ZFILENAME",
    "original_filename": "ZORIGINALFILENAME",
    "file_size": "ZORIGINALFILESIZE",
    "uniform_type": "ZUNIFORMTYPEIDENTIFIER",
    "adjustment_ts": "ZADJUSTMENTTIMESTAMP",
    "adjustments_state": "ZADJUSTMENTSSTATE",
}

CATALINA_COLUMNS = {
    k: ("ZGENERICASSET" if False else v)
    for k, v in {
        "uuid": "ZUUID",
        "date_created": "ZDATECREATED",
        "width": "ZWIDTH",
        "height": "ZHEIGHT",
        "latitude": "ZLATITUDE",
        "longitude": "ZLONGITUDE",
        "favorite": "ZFAVORITE",
        "hidden": "ZHIDDEN",
        "trashed_state": "ZTRASHEDSTATE",
        "kind": "ZKIND",
        "directory": "ZDIRECTORY",
        "filename": "ZFILENAME",
        "original_filename": "ZORIGINALFILENAME",
        "uniform_type": "ZUNIFORMTYPEIDENTIFIER",
        "adjustments_state": "ZADJUSTMENTSSTATE",
    }.items()
}


class FixtureDb:
    """A fixture database: raw connection + convenience inserters."""

    def __init__(self, path: Path, con: sqlite3.Connection, table: str,
                 columns: dict):
        self.path = path
        self.con = con
        self.table = table
        self.columns = columns
        self._pk = 0

    # -- inserts ---------------------------------------------------------
    def add(self, **fields):
        """Insert one asset row. Keys are logical field names."""
        self._pk += 1
        cols, values = ["Z_PK"], [self._pk]
        for logical, value in fields.items():
            col = self.columns.get(logical)
            if col is None:
                raise KeyError(f"{logical!r} not available in this fixture layout")
            cols.append(col)
            values.append(value)
        sql = (
            f"INSERT INTO {self.table} ({', '.join(cols)}) "
            f"VALUES ({', '.join('?' * len(cols))})"
        )
        self.con.execute(sql, values)
        self.con.commit()
        return self._pk

    def add_companion(self, fk: int, **fields):
        table = "ZADDITIONALASSETATTRIBUTES" if "ZADDITIONALASSETATTRIBUTES" in self.tables else "ZEXTENDEDATTRIBUTES"
        fk_col = "ZASSET" if table == "ZADDITIONALASSETATTRIBUTES" else "ZGENERICASSET"
        cols = [fk_col] + list(fields)
        sql = (
            f"INSERT INTO {table} ({', '.join(cols)}) "
            f"VALUES ({', '.join('?' * len(cols))})"
        )
        self.con.execute(sql, [fk] + list(fields.values()))
        self.con.commit()

    @property
    def tables(self):
        return [r[0] for r in self.con.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")]

    # -- reader ----------------------------------------------------------
    def reader(self, library: Path = None):
        from triphotos.reader import AssetReader
        self.con.commit()
        return AssetReader(self.path, library_path=library, con=self.con)

    def close(self):
        self.con.close()


def _build(tmp_path: Path, fixture: str, table: str, columns: dict) -> FixtureDb:
    path = tmp_path / f"{Path(fixture).stem}.sqlite"
    con = sqlite3.connect(path)
    con.executescript((FIXTURES / fixture).read_text())
    con.commit()
    return FixtureDb(path, con, table, columns)


@pytest.fixture
def modern_db(tmp_path):
    db = _build(tmp_path, "zasset_modern.sql", "ZASSET", MODERN_COLUMNS)
    yield db
    db.close()


@pytest.fixture
def catalina_db(tmp_path):
    db = _build(tmp_path, "zgenericasset_catalina.sql", "ZGENERICASSET", CATALINA_COLUMNS)
    yield db
    db.close()


@pytest.fixture
def minimal_db(tmp_path):
    db = _build(tmp_path, "zasset_minimal.sql", "ZASSET",
                {"uuid": "ZUUID", "date_created": "ZDATECREATED",
                 "kind": "ZKIND", "filename": "ZFILENAME"})
    yield db
    db.close()
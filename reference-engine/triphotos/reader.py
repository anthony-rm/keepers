"""Task 3 — schema-introspecting asset reader.

Reads normalized :class:`Asset` records out of a *copy* of ``Photos.sqlite``.
Nothing here ever writes to the library bundle.

Design (Decision 1): the physical table name and column set are resolved at
runtime with ``PRAGMA table_info`` instead of being hardcoded per macOS
version.  Every logical field has a candidate list; a field whose candidates
are all absent degrades to ``None`` — never a crash.  ``ZGENERICASSET``
(Catalina-era) and ``ZASSET`` (macOS 11+) are both handled, and the companion
tables used for timezone / edit state are treated as optional joins.
"""

from __future__ import annotations

import datetime as _dt
import sqlite3
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, Iterable, Iterator, List, Optional, Sequence, Tuple

# Core Data timestamps count seconds from 2001-01-01 UTC.
APPLE_EPOCH = _dt.datetime(2001, 1, 1, tzinfo=_dt.timezone.utc)

#: Physical table candidates, most recent first.
TABLE_CANDIDATES: Tuple[str, ...] = ("ZASSET", "ZGENERICASSET")

#: Companion tables that may hold fields the main asset table lacks.
#: ``ZCLOUDRESOURCE`` holds the original file size on libraries where the main
#: asset table does not (macOS 14+ moved it out of ZASSET).
COMPANION_TABLES: Tuple[str, ...] = (
    "ZADDITIONALASSETATTRIBUTES",
    "ZCLOUDRESOURCE",
    "ZEXTENDEDATTRIBUTES",
)

#: logical field -> physical column candidates (in the main asset table).
FIELD_CANDIDATES: Dict[str, Tuple[str, ...]] = {
    "uuid": ("ZUUID",),
    "date_created": ("ZDATECREATED",),
    "date_modified": ("ZMODIFICATIONDATE",),
    "latitude": ("ZLATITUDE",),
    "longitude": ("ZLONGITUDE",),
    "width": ("ZWIDTH",),
    "height": ("ZHEIGHT",),
    "kind": ("ZKIND",),
    "kind_subtype": ("ZKINDSUBTYPE",),
    "favorite": ("ZFAVORITE",),
    "hidden_flag": ("ZHIDDEN",),
    "hidden_settings": ("ZHIDDENSETTINGS",),
    "trashed_state": ("ZTRASHEDSTATE",),
    # modern macOS names these ZAVALANCHEUUID / ZMEDIAGROUPUUID (and the
    # picked-shot flag ZAVECHOICKPICKTYPE); ZBURSTIDENTIFIER is Catalina-era
    "burst_id": ("ZBURSTIDENTIFIER", "ZAVALANCHEUUID", "ZMEDIAGROUPUUID"),
    "burst_selection": ("ZBURSTSELECTIONTYPE", "ZAVALANCHEPICKTYPE"),
    "screenshot": ("ZISDETECTEDSCREENSHOT",),
    "directory": ("ZDIRECTORY",),
    "filename": ("ZFILENAME",),
    "original_filename": ("ZORIGINALFILENAME",),
    "file_size": ("ZORIGINALFILESIZE", "ZFILESIZE"),
    "uniform_type": ("ZUNIFORMTYPEIDENTIFIER",),
    "adjustment_ts": ("ZADJUSTMENTTIMESTAMP",),
    "adjustments_state": ("ZADJUSTMENTSSTATE",),
    # modern libraries flag in-library edits with this boolean
    "has_adjustments": ("ZHASADJUSTMENTS", "ZADJUSTMENTCOUNT"),
    "pk": ("Z_PK",),
}

#: Fields that live in a companion table keyed by the asset FK.
COMPANION_FIELD_CANDIDATES: Dict[str, Tuple[str, ...]] = {
    "tz_offset": ("ZTIMEZONEOFFSET",),
    "adjustment_ts": ("ZADJUSTMENTTIMESTAMP",),
    "original_choice": ("ZORIGINALRESOURCECHOICE",),
    # On macOS 14+ the original size lives in a companion table, not ZASSET.
    # ZADDITIONALASSETATTRIBUTES (first in COMPANION_TABLES) carries
    # ZORIGINALFILESIZE; ZCLOUDRESOURCE carries the cloud resource size.
    "file_size": ("ZORIGINALFILESIZE", "ZFILESIZE"),
}

#: Candidate foreign-key column names on the companion tables.
COMPANION_FK_CANDIDATES: Tuple[str, ...] = ("ZASSET", "ZGENERICASSET")


#: Sidecars that belong to a WAL-mode database.  ``Photos.sqlite`` alone is not
#: a complete snapshot: freshly imported/edited assets live in the -wal file
#: until Photos checkpoints it.
WAL_SIDECARS = ("-wal", "-shm")

VIDEO_EXTENSIONS = (
    ".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv", ".mts", ".m2ts", ".webm",
)
IMAGE_EXTENSIONS = (
    ".jpg", ".jpeg", ".heic", ".heif", ".png", ".tif", ".tiff", ".gif",
    ".bmp", ".webp", ".dng", ".cr2", ".nef", ".arw", ".raf", ".orf", ".rw2",
)


def apple_time_to_datetime(value: Any) -> Optional[_dt.datetime]:
    if value is None:
        return None
    try:
        seconds = float(value)
    except (TypeError, ValueError):
        return None
    if seconds == 0:
        return None
    try:
        return APPLE_EPOCH + _dt.timedelta(seconds=seconds)
    except (OverflowError, OSError):
        return None


def _as_bool(value: Any) -> bool:
    if value is None:
        return False
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    text = str(value).strip().lower()
    return text in ("1", "true", "yes", "y", "t")


@dataclass(frozen=True)
class Asset:
    """A normalized asset row.  Every field beyond ``uuid``/``kind`` may be None."""

    uuid: str
    date_created: Optional[_dt.datetime] = None
    tz_offset: Optional[int] = None
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    width: Optional[int] = None
    height: Optional[int] = None
    kind: str = "photo"          # "photo" | "video" | "other"
    kind_subtype: Optional[int] = None
    favorite: bool = False
    trashed: bool = False
    hidden: bool = False
    burst_id: Optional[str] = None
    burst_selection: Optional[int] = None
    original_filename: Optional[str] = None
    directory: Optional[str] = None
    filename: Optional[str] = None
    file_size: Optional[int] = None
    uniform_type: Optional[str] = None
    edited: bool = False
    #: Photos' own screenshot classification (ZISDETECTEDSCREENSHOT).
    screenshot_detected: bool = False

    # -- derived ---------------------------------------------------------
    @property
    def is_video(self) -> bool:
        return self.kind == "video"

    @property
    def is_photo(self) -> bool:
        return self.kind == "photo"

    @property
    def pixels(self) -> int:
        return (self.width or 0) * (self.height or 0)

    @property
    def aspect(self) -> Optional[float]:
        if not self.width or not self.height:
            return None
        return self.width / self.height

    @property
    def is_screenshot(self) -> bool:
        """Photos' own flag when present, else UTI/filename heuristics.

        Note: ``ZKINDSUBTYPE`` is *not* a screenshot marker — on modern
        libraries value 2 is a different kind (e.g. pano) and value 100 is
        portrait mode, neither of which is a screenshot.  Relying on it
        over-fires by ~7x.
        """
        if self.screenshot_detected:
            return True
        if self.uniform_type and "screenshot" in self.uniform_type.lower():
            return True
        name = (self.original_filename or self.filename or "").lower()
        for prefix in ("screenshot", "screen shot", "capture d'écran",
                       "capture d’écran"):
            if name.startswith(prefix):
                return True
        return False

    @property
    def has_gps(self) -> bool:
        return self.latitude is not None and self.longitude is not None

    def original_path(self, library: Path) -> Optional[Path]:
        """Path of the original resource inside the bundle (may not exist)."""
        if not self.filename:
            return None
        directory = (self.directory or "").lstrip("/")
        return Path(library) / "originals" / directory / self.filename


# ---------------------------------------------------------------------------
# Schema introspection
# ---------------------------------------------------------------------------


class SchemaError(RuntimeError):
    """Raised when no usable asset table can be found."""


class SchemaMap:
    """Resolved physical names for a given ``Photos.sqlite`` copy."""

    def __init__(self, con: sqlite3.Connection):
        self.con = con
        self.tables: List[str] = [
            r[0]
            for r in con.execute(
                "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
            )
        ]
        self.table: Optional[str] = next(
            (t for t in TABLE_CANDIDATES if t in self.tables), None
        )
        if self.table is None:
            raise SchemaError(
                "no asset table found; expected one of "
                f"{TABLE_CANDIDATES} (tables present: {self.tables[:20]})"
            )
        self.columns: List[str] = [
            r[1] for r in con.execute(f"PRAGMA table_info({self.table})")
        ]
        self.column_set = set(self.columns)

        # main-table field resolution
        self.fields: Dict[str, Optional[str]] = {}
        for logical, candidates in FIELD_CANDIDATES.items():
            self.fields[logical] = next(
                (c for c in candidates if c in self.column_set), None
            )

        # companion tables (timezone offset / edit state)
        self.companion: Dict[str, Tuple[str, str, str]] = {}
        for logical, candidates in COMPANION_FIELD_CANDIDATES.items():
            if self.fields.get(logical):
                continue
            for table in COMPANION_TABLES:
                if table not in self.tables:
                    continue
                cols = {r[1] for r in con.execute(f"PRAGMA table_info({table})")}
                column = next((c for c in candidates if c in cols), None)
                fk = next((c for c in COMPANION_FK_CANDIDATES if c in cols), None)
                if column and fk:
                    self.companion[logical] = (table, column, fk)
                    break

        # index inventory, so the reader can report whether it is indexed
        self.indexes: List[str] = [
            r[0]
            for r in con.execute(
                "SELECT name FROM sqlite_master WHERE type='index' AND tbl_name=?",
                (self.table,),
            )
        ]

    # -- helpers ---------------------------------------------------------
    def has(self, logical: str) -> bool:
        return bool(self.fields.get(logical) or self.companion.get(logical))

    def count(self, include_trashed: bool = False) -> int:
        sql = f"SELECT COUNT(*) FROM {self.table}"
        where = self._trashed_where(include_trashed)
        if where:
            sql += " WHERE " + where
        return self.con.execute(sql).fetchone()[0]

    def _trashed_where(self, include_trashed: bool, prefix: str = "") -> str:
        col = self.fields.get("trashed_state")
        if include_trashed or not col:
            return ""
        col = prefix + col
        return f"({col} IS NULL OR {col} = 0)"

    def describe(self) -> Dict[str, Any]:
        return {
            "table": self.table,
            "tables": self.tables,
            "n_columns": len(self.columns),
            "fields": {k: v for k, v in self.fields.items() if v},
            "companion": {k: v[0] + "." + v[1] for k, v in self.companion.items()},
            "missing_fields": [k for k, v in self.fields.items() if not v],
            "indexes": self.indexes,
        }


# ---------------------------------------------------------------------------
# Reader
# ---------------------------------------------------------------------------


class AssetReader:
    """Reads assets from a copied ``Photos.sqlite``."""

    def __init__(self, db_path: Path, library_path: Optional[Path] = None,
                 con: Optional[sqlite3.Connection] = None):
        self.db_path = Path(db_path)
        self.library_path = Path(library_path) if library_path else None
        if con is not None:
            self.con = con
        else:
            # NOT opened with `immutable=1`: Photos keeps freshly imported and
            # edited assets in the SQLite write-ahead log, and immutable mode
            # makes SQLite skip WAL recovery, so those rows would silently
            # vanish from the scan.  This is always a copy owned by Keepers, so
            # opening it read-write is safe; query_only guarantees we change
            # no data while still allowing WAL recovery.
            self.con = sqlite3.connect(str(self.db_path))
            self.con.execute("PRAGMA query_only=ON")
        self.schema = SchemaMap(self.con)

    # -- public API ------------------------------------------------------
    def count(self, include_trashed: bool = False) -> int:
        return self.schema.count(include_trashed=include_trashed)

    def read(self, include_trashed: bool = False,
             order_by_date: bool = True) -> Iterator[Asset]:
        cols: List[str] = []
        select: List[str] = []

        def add(logical: str, alias: Optional[str] = None) -> None:
            alias = alias or logical
            physical = self.schema.fields.get(logical)
            if physical:
                select.append(f"{physical} AS {alias}")
            else:
                select.append(f"NULL AS {alias}")

        for logical in FIELD_CANDIDATES:
            if logical == "pk":
                continue
            add(logical)

        # companion joins (LEFT JOIN keeps assets that lack a companion row)
        joins: List[str] = []
        for i, (logical, (table, column, fk)) in enumerate(
            sorted(self.schema.companion.items())
        ):
            alias = f"c{i}"
            joins.append(
                f"LEFT JOIN {table} {alias} ON {alias}.{fk} = "
                f"a.{self.schema.fields.get('pk') or 'Z_PK'}"
            )
            select.append(f"{alias}.{column} AS {logical}")

        table = self.schema.table
        sql = f"SELECT {', '.join(select)} FROM {table} a " + " ".join(joins)
        where = self.schema._trashed_where(include_trashed, prefix="a.")
        if where:
            sql += " WHERE " + where
        if order_by_date and self.schema.fields.get("date_created"):
            sql += f" ORDER BY a.{self.schema.fields['date_created']}"

        cursor = self.con.execute(sql)
        names = [d[0] for d in cursor.description]
        for row in cursor:
            yield self._row_to_asset(dict(zip(names, row)))

    def read_all(self, **kwargs: Any) -> List[Asset]:
        return list(self.read(**kwargs))

    # -- internals -------------------------------------------------------
    def _row_to_asset(self, row: Dict[str, Any]) -> Asset:
        uuid = row.get("uuid")
        if uuid is None:
            uuid = f"pk-{row.get('pk')}"
        filename = row.get("filename")
        uniform = row.get("uniform_type")
        kind = _classify_kind(
            row.get("kind"), filename or row.get("original_filename"), uniform
        )
        tz = row.get("tz_offset")
        try:
            tz = int(tz) if tz is not None else None
        except (TypeError, ValueError):
            tz = None

        hidden = _as_bool(row.get("hidden_flag")) or _as_bool(row.get("hidden_settings"))

        edited = False
        adj_ts = row.get("adjustment_ts")
        if adj_ts:
            edited = True
        state = row.get("adjustments_state")
        if state not in (None, 0, "0"):
            edited = True
        if _as_bool(row.get("has_adjustments")):
            edited = True

        latitude, longitude = _parse_gps(row.get("latitude"), row.get("longitude"))

        return Asset(
            uuid=str(uuid),
            date_created=apple_time_to_datetime(row.get("date_created")),
            tz_offset=tz,
            latitude=latitude,
            longitude=longitude,
            width=_as_int(row.get("width")),
            height=_as_int(row.get("height")),
            kind=kind,
            kind_subtype=_as_int(row.get("kind_subtype")),
            favorite=_as_bool(row.get("favorite")),
            trashed=_as_bool(row.get("trashed_state")),
            hidden=hidden,
            burst_id=_as_text(row.get("burst_id")),
            burst_selection=_as_int(row.get("burst_selection")),
            original_filename=_as_text(row.get("original_filename")) or _as_text(filename),
            directory=_as_text(row.get("directory")),
            filename=_as_text(filename),
            file_size=_as_int(row.get("file_size")),
            uniform_type=_as_text(uniform),
            edited=edited,
            screenshot_detected=_as_bool(row.get("screenshot")),
        )


def _classify_kind(kind_value: Any, filename: Optional[str],
                   uniform_type: Optional[str] = None) -> str:
    if kind_value is not None:
        try:
            k = int(kind_value)
        except (TypeError, ValueError):
            k = None
        if k == 0:
            return "photo"
        if k == 1:
            return "video"
    # fall back to the file extension / uniform type identifier
    hay = (uniform_type or "").lower()
    if "movie" in hay or "quicktime" in hay or "video" in hay:
        return "video"
    name = (filename or "").lower()
    if name.endswith(VIDEO_EXTENSIONS):
        return "video"
    if name.endswith(IMAGE_EXTENSIONS):
        return "photo"
    return "other" if kind_value is None else "photo"


def _as_float(value: Any) -> Optional[float]:
    try:
        return None if value is None else float(value)
    except (TypeError, ValueError):
        return None


#: Apple stores "no location" as a coordinate sentinel, not NULL: both axes
#: hold -180 (occasionally 0/0).  Treating those as real positions makes every
#: location-less asset share one point and collapses the distance signal, so
#: they are normalised to "no GPS" here.
GPS_SENTINELS = ((-180.0, -180.0), (0.0, 0.0), (-180.0, 0.0), (0.0, -180.0))


def _parse_gps(lat: Any, lon: Any) -> Tuple[Optional[float], Optional[float]]:
    latitude, longitude = _as_float(lat), _as_float(lon)
    if latitude is None or longitude is None:
        return None, None
    pair = (round(latitude, 6), round(longitude, 6))
    if pair in GPS_SENTINELS:
        return None, None
    # out-of-range values are just as meaningless as the sentinel
    if not (-90.0 <= latitude <= 90.0 and -180.0 <= longitude <= 180.0):
        return None, None
    return latitude, longitude


def _as_int(value: Any) -> Optional[int]:
    try:
        return None if value is None else int(value)
    except (TypeError, ValueError):
        return None


def _as_text(value: Any) -> Optional[str]:
    if value is None:
        return None
    text = str(value)
    return text if text else None
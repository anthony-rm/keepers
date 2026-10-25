"""Task 11 — the review model over ``analysis.json``.

Serves the two views the review UI needs: a compact group list (one entry
per candidate group — cover, time, place, confidence, suggested keepers)
and per-group detail with every asset's suggestion and protection state.
Also turns UI selections into a validated :class:`~triphotos.plan.DeletionPlan`
so the UI never talks to the plan model directly.

The 19 MB analysis file is loaded once and held in memory; the UI asks for
groups lazily (offset/limit) so scrolling 1,000+ groups stays cheap, and
thumbnails stream through ``/api/thumb`` — never embedded here.
"""

from __future__ import annotations

import datetime as _dt
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional

from triphotos.grouping import Group
from triphotos.plan import DELETE, KEEP, DeletionPlan, build_plan
from triphotos.reader import Asset

#: protection codes mirrored from the plan model — the UI must agree with
#: what build_plan will refuse, to the bit.
PROTECT_FAVORITE = "favorite"
PROTECT_EDITED = "edited"
PROTECT_HIDDEN = "hidden"
PROTECT_VIDEO = "video"


@dataclass
class ReviewModel:
    """Everything the review UI needs, derived from one analysis.json."""

    analysis: Dict[str, Any]
    groups: List[Dict[str, Any]] = field(default_factory=list)
    by_id: Dict[str, Dict[str, Any]] = field(default_factory=dict)

    # -- construction ----------------------------------------------------
    @classmethod
    def load(cls, analysis_path: Path) -> "ReviewModel":
        data = json.loads(Path(analysis_path).read_text())
        model = cls(analysis=data)
        assets = data.get("assets", {})
        suggestions = data.get("suggestions", {})
        thumbs = data.get("thumbnails", {})
        for g in data.get("groups", []):
            sug = suggestions.get(g["group_id"], {})
            keep = set(sug.get("keep", []))
            suggested_delete = [u for u in g["asset_uuids"] if u not in keep]
            members = [assets.get(u, {}) for u in g["asset_uuids"]]
            protected = {u: _protection(assets.get(u, {}))
                         for u in g["asset_uuids"]}
            protected = {u: p for u, p in protected.items() if p}
            cover = _first_with_thumb(g["asset_uuids"], thumbs)
            place = _place(members)
            model.groups.append({
                "group_id": g["group_id"],
                "kind": g["kind"],
                "confidence": g["confidence"],
                "size": len(g["asset_uuids"]),
                "cover_uuid": cover,
                "time": _time_label(g.get("start"), g.get("end")),
                "place": place,
                "asset_uuids": g["asset_uuids"],
                "suggested_delete": suggested_delete,
                "protected": protected,
            })
        model.by_id = {g["group_id"]: g for g in model.groups}
        return model

    # -- queries ---------------------------------------------------------
    def list_groups(self, offset: int = 0, limit: Optional[int] = None,
                    ) -> Dict[str, Any]:
        """Compact cards for the grid — no per-asset payloads."""
        rows = self.groups[offset: offset + limit] if limit else self.groups[offset:]
        return {
            "total": len(self.groups),
            "offset": offset,
            "groups": [{k: g[k] for k in ("group_id", "kind", "confidence",
                                          "size", "cover_uuid", "time", "place")}
                       for g in rows],
        }

    def detail(self, group_id: str) -> Optional[Dict[str, Any]]:
        """One group with full per-asset rows for the detail view."""
        g = self.by_id.get(group_id)
        if g is None:
            return None
        assets = self.analysis.get("assets", {})
        thumbs = self.analysis.get("thumbnails", {})
        rows = []
        for uuid in g["asset_uuids"]:
            a = assets.get(uuid, {})
            rows.append({
                "uuid": uuid,
                "thumb": thumbs.get(uuid) is not None,
                "suggested": DELETE if uuid in g["suggested_delete"] else KEEP,
                "protected": g["protected"].get(uuid),
                "favorite": bool(a.get("favorite")),
                "edited": bool(a.get("edited")),
                "hidden": bool(a.get("hidden")),
                "video": a.get("kind") == "video",
                "width": a.get("width"),
                "height": a.get("height"),
                "file_size": a.get("file_size"),
                "filename": a.get("filename"),
            })
        out = {k: g[k] for k in ("group_id", "kind", "confidence", "size",
                                 "time", "place")}
        out["assets"] = rows
        return out

    # -- plan ------------------------------------------------------------
    def build_plan(self, selections: Dict[str, str],
                   overrides: Optional[Dict[str, List[str]]] = None
                   ) -> DeletionPlan:
        """Validate UI selections against the reviewed groups."""
        overrides = {u: set(codes) for u, codes in (overrides or {}).items()}
        assets = {u: _asset_from_dict(d)
                  for u, d in self.analysis.get("assets", {}).items()}
        groups = [_group_from_dict(g) for g in self.analysis.get("groups", [])]
        settings = dict(self.analysis.get("settings", {}))
        return build_plan(groups, assets, selections, overrides=overrides,
                          settings=settings)


def _protection(a: Dict[str, Any]) -> Optional[str]:
    """First protection code that applies, matching build_plan's rules."""
    if a.get("favorite"):
        return PROTECT_FAVORITE
    if a.get("edited"):
        return PROTECT_EDITED
    if a.get("hidden"):
        return PROTECT_HIDDEN
    if a.get("kind") == "video":
        return PROTECT_VIDEO
    return None


def _first_with_thumb(uuids: List[str], thumbs: Dict[str, Any]) -> Optional[str]:
    for u in uuids:
        if thumbs.get(u):
            return u
    return None


def _place(members: List[Dict[str, Any]]) -> str:
    for a in members:
        lat, lon = a.get("latitude"), a.get("longitude")
        if lat and lon:                       # 0/0 is Photos' 'no GPS'
            return f"{lat:.2f}, {lon:.2f}"
    return ""


def _time_label(start: Optional[str], end: Optional[str]) -> str:
    if not start:
        return ""
    try:
        s = _dt.datetime.fromisoformat(start)
        label = s.strftime("%Y-%m-%d %H:%M")
        if end:
            e = _dt.datetime.fromisoformat(end)
            if (e - s).total_seconds() >= 60:
                label += "–" + e.strftime("%H:%M")
        return label
    except ValueError:
        return start


# -- rebuild engine objects from analysis.json (plan validation input) ----


def _asset_from_dict(d: Dict[str, Any]) -> Asset:
    date = d.get("date_created")
    return Asset(
        uuid=d["uuid"],
        kind=_kind_from_dict(d.get("kind")),
        date_created=_dt.datetime.fromisoformat(date) if date else None,
        tz_offset=d.get("tz_offset"),
        width=d.get("width"), height=d.get("height"),
        latitude=d.get("latitude"), longitude=d.get("longitude"),
        favorite=bool(d.get("favorite")), hidden=bool(d.get("hidden")),
        edited=bool(d.get("edited")), trashed=bool(d.get("trashed")),
        screenshot_detected=bool(d.get("is_screenshot")),
        filename=d.get("filename") or "",
        original_filename=d.get("original_filename") or "",
        file_size=d.get("file_size"),
        burst_id=d.get("burst_id"), directory=d.get("directory") or "",
    )


_KIND = {"photo": 0, "video": 1, "other": 2}


def _kind_from_dict(value: Any) -> str:
    """analysis.json stores ``kind`` as a word; Asset wants the same word."""
    if isinstance(value, str):
        return value
    return {0: "photo", 1: "video", 2: "other"}.get(int(value or 0), "photo")


def _group_from_dict(g: Dict[str, Any]) -> Group:
    from triphotos.grouping import GroupSignals

    sig = g.get("signals") or {}
    return Group(
        group_id=g["group_id"], group_key=g["group_key"], kind=g["kind"],
        confidence=g["confidence"], asset_uuids=tuple(g["asset_uuids"]),
        start=_dt.datetime.fromisoformat(g["start"]) if g.get("start") else None,
        end=_dt.datetime.fromisoformat(g["end"]) if g.get("end") else None,
        signals=GroupSignals(
            time_span_s=float(sig.get("time_span_s", 0.0)),
            max_gap_s=float(sig.get("max_gap_s", 0.0)),
            gps_close=sig.get("gps_close"),
            gps_max_meters=sig.get("gps_max_meters"),
            same_dimensions=sig.get("same_dimensions"),
            dimension_variants=int(sig.get("dimension_variants", 0)),
            burst_linked=bool(sig.get("burst_linked", False)),
            phash_similar=sig.get("phash_similar"),
            phash_pairs=int(sig.get("phash_pairs", 0)),
        ),
    )
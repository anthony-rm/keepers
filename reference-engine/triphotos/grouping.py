"""Task 4 — time-window grouping with multi-signal confidence scoring.

The time window is the *anchor*: assets are clustered by capture-time gaps
using the user-tunable settings (defaults: tight <= 10 s, loose <= 60 s).
Corroborating signals — GPS proximity, dimension match, burst linkage and
(optionally) perceptual-hash similarity — then decide how confident we are
that a cluster really is "the same thing".

Two disjoint passes keep every asset in at most one group, which is what the
deletion-plan model needs:

1. **tight** clustering: consecutive assets no more than ``tight_seconds``
   apart.  These become the primary groups.
2. **loose** chaining: assets left over as singletons are chained by the
   ``loose_seconds`` window into lower-confidence groups.

Everything is deterministic: the input is sorted by (capture time, uuid)
before clustering and signal evaluation never depends on dict ordering.
"""

from __future__ import annotations

import hashlib
import math
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

from .reader import Asset

EARTH_RADIUS_M = 6_371_000.0


@dataclass(frozen=True)
class GroupingSettings:
    """User-tunable clustering windows (Decision 3)."""

    tight_seconds: float = 10.0
    loose_seconds: float = 60.0
    gps_max_meters: float = 100.0
    phash_max_distance: int = 10
    phash_pair_ratio: float = 0.5

    def __post_init__(self):
        if self.loose_seconds < self.tight_seconds:
            raise ValueError("loose window must be >= tight window")
        if self.tight_seconds < 0:
            raise ValueError("windows must be non-negative")


@dataclass(frozen=True)
class GroupSignals:
    time_span_s: float
    max_gap_s: float
    gps_close: Optional[bool] = None
    gps_max_meters: Optional[float] = None
    same_dimensions: Optional[bool] = None
    dimension_variants: int = 0
    burst_linked: bool = False
    phash_similar: Optional[bool] = None
    phash_pairs: int = 0

    def as_dict(self) -> Dict[str, object]:
        return {
            "time_span_s": round(self.time_span_s, 3),
            "max_gap_s": round(self.max_gap_s, 3),
            "gps_close": self.gps_close,
            "gps_max_meters": None if self.gps_max_meters is None
            else round(self.gps_max_meters, 1),
            "same_dimensions": self.same_dimensions,
            "dimension_variants": self.dimension_variants,
            "burst_linked": self.burst_linked,
            "phash_similar": self.phash_similar,
            "phash_pairs": self.phash_pairs,
        }


@dataclass(frozen=True)
class Group:
    group_id: str
    group_key: str                     # stable across rescans: earliest asset uuid
    kind: str                          # "tight" | "loose"
    confidence: str                    # "high" | "medium" | "low"
    asset_uuids: Tuple[str, ...]
    start: Optional[datetime]
    end: Optional[datetime]
    signals: GroupSignals

    @property
    def size(self) -> int:
        return len(self.asset_uuids)

    def as_dict(self) -> Dict[str, object]:
        return {
            "group_id": self.group_id,
            "group_key": self.group_key,
            "kind": self.kind,
            "confidence": self.confidence,
            "asset_uuids": list(self.asset_uuids),
            "start": self.start.isoformat() if self.start else None,
            "end": self.end.isoformat() if self.end else None,
            "signals": self.signals.as_dict(),
        }


@dataclass
class GroupingResult:
    groups: List[Group] = field(default_factory=list)
    ungrouped_uuids: List[str] = field(default_factory=list)
    undated_uuids: List[str] = field(default_factory=list)
    settings: GroupingSettings = field(default_factory=GroupingSettings)

    @property
    def grouped_asset_count(self) -> int:
        return sum(g.size for g in self.groups)

    def for_asset(self, uuid: str) -> Optional[Group]:
        for g in self.groups:
            if uuid in g.asset_uuids:
                return g
        return None


# ---------------------------------------------------------------------------
# geometry helpers
# ---------------------------------------------------------------------------


def haversine_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * EARTH_RADIUS_M * math.asin(min(1.0, math.sqrt(a)))


def hamming_hex(a: str, b: str) -> Optional[int]:
    """Hamming distance between two hex phashes; None when incomparable."""
    if not a or not b or len(a) != len(b):
        return None
    try:
        return bin(int(a, 16) ^ int(b, 16)).count("1")
    except ValueError:
        return None


# ---------------------------------------------------------------------------
# clustering
# ---------------------------------------------------------------------------


def _sort_key(asset: Asset) -> Tuple[object, str]:
    return (asset.date_created, asset.uuid)


def _cluster(items: Sequence[Asset], window_s: float) -> List[List[Asset]]:
    """Chain items whose consecutive gaps are <= window_s."""
    clusters: List[List[Asset]] = []
    current: List[Asset] = []
    for asset in items:
        if current:
            gap = (asset.date_created - current[-1].date_created).total_seconds()
            if gap <= window_s:
                current.append(asset)
                continue
            clusters.append(current)
            current = []
        current.append(asset)
    if current:
        clusters.append(current)
    return clusters


def _signal_report(assets: Sequence[Asset], settings: GroupingSettings,
                   phashes: Optional[Dict[str, str]]) -> GroupSignals:
    photos = [a for a in assets if a.is_photo]
    gaps = [
        (b.date_created - a.date_created).total_seconds()
        for a, b in zip(assets, assets[1:])
    ]
    span = 0.0
    if len(assets) > 1:
        span = (assets[-1].date_created - assets[0].date_created).total_seconds()

    # -- GPS ------------------------------------------------------------
    gps_close: Optional[bool] = None
    gps_max: Optional[float] = None
    located = [a for a in assets if a.has_gps]
    if len(located) >= 2:
        worst = 0.0
        for i, a in enumerate(located):
            for b in located[i + 1:]:
                worst = max(worst, haversine_m(a.latitude, a.longitude,
                                               b.latitude, b.longitude))
        gps_max = worst
        gps_close = worst <= settings.gps_max_meters

    # -- dimensions (photos only; videos are never compared) -------------
    same_dims: Optional[bool] = None
    variants = 0
    dims = {(a.width, a.height) for a in photos if a.width and a.height}
    if len(dims) >= 2:
        variants = len(dims)
        same_dims = len(dims) == 1
    elif len(dims) == 1:
        variants = 1
        same_dims = True

    # -- burst linkage ---------------------------------------------------
    burst_ids = [a.burst_id for a in assets if a.burst_id]
    burst_linked = any(count >= 2 for count in Counter(burst_ids).values())

    # -- perceptual hash -------------------------------------------------
    phash_similar: Optional[bool] = None
    pairs = 0
    close_pairs = 0
    if phashes:
        hashed = [a for a in photos if phashes.get(a.uuid)]
        for i, a in enumerate(hashed):
            for b in hashed[i + 1:]:
                dist = hamming_hex(phashes[a.uuid], phashes[b.uuid])
                if dist is None:
                    continue
                pairs += 1
                if dist <= settings.phash_max_distance:
                    close_pairs += 1
        if pairs:
            phash_similar = (close_pairs / pairs) >= settings.phash_pair_ratio

    return GroupSignals(
        time_span_s=span,
        max_gap_s=max(gaps) if gaps else 0.0,
        gps_close=gps_close,
        gps_max_meters=gps_max,
        same_dimensions=same_dims,
        dimension_variants=variants,
        burst_linked=burst_linked,
        phash_similar=phash_similar,
        phash_pairs=pairs,
    )


def _confidence(kind: str, signals: GroupSignals) -> str:
    """Tier from the strongest available corroboration within the window."""
    strong = signals.burst_linked or signals.phash_similar is True
    if kind == "tight":
        return "high" if strong else "medium"
    # a loose window only ever reaches medium, and only with a strong signal
    return "medium" if strong else "low"


def _make_group(index: int, kind: str, members: Sequence[Asset],
                settings: GroupingSettings, phashes: Optional[Dict[str, str]]) -> Group:
    signals = _signal_report(members, settings, phashes)
    key_material = "|".join(f"{a.uuid}:{a.date_created}" for a in members)
    return Group(
        group_id=f"g{index:05d}",
        group_key=hashlib.sha1(key_material.encode()).hexdigest()[:12],
        kind=kind,
        confidence=_confidence(kind, signals),
        asset_uuids=tuple(a.uuid for a in members),
        start=members[0].date_created,
        end=members[-1].date_created,
        signals=signals,
    )


def group_assets(assets: Iterable[Asset],
                 settings: Optional[GroupingSettings] = None,
                 phashes: Optional[Dict[str, str]] = None) -> GroupingResult:
    """Cluster ``assets`` into near-duplicate candidate groups.

    Assets without a capture date cannot be time-clustered; they are reported
    separately in :attr:`GroupingResult.undated_uuids`.
    """
    settings = settings or GroupingSettings()
    items = [a for a in assets if a.date_created is not None]
    undated = sorted(a.uuid for a in assets if a.date_created is None)
    items.sort(key=_sort_key)

    tight_clusters = [c for c in _cluster(items, settings.tight_seconds) if len(c) >= 2]
    in_tight = {a.uuid for c in tight_clusters for a in c}

    leftovers = [a for a in items if a.uuid not in in_tight]
    loose_clusters = [c for c in _cluster(leftovers, settings.loose_seconds) if len(c) >= 2]
    in_loose = {a.uuid for c in loose_clusters for a in c}

    groups: List[Group] = []
    for cluster in tight_clusters:
        groups.append(_make_group(len(groups) + 1, "tight", cluster, settings, phashes))
    for cluster in loose_clusters:
        groups.append(_make_group(len(groups) + 1, "loose", cluster, settings, phashes))

    groups.sort(key=lambda g: (g.start, g.group_id))

    ungrouped = sorted(
        a.uuid for a in items if a.uuid not in in_tight and a.uuid not in in_loose
    )
    return GroupingResult(groups=groups, ungrouped_uuids=ungrouped,
                          undated_uuids=undated, settings=settings)
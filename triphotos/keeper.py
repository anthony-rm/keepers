"""Task 6 — keeper suggestion (quality heuristics).

The suggestion is **advisory only** (Decision 5): it pre-checks a keep set in
the UI and the user decides.  Ranking runs **within photos only** — videos are
grouped with photos but are never compared to them, always default to kept and
are never proposed for deletion (Decision 9).

Ordering is deliberately lexicographic rather than a weighted sum, so the
guarantees the product promises hold exactly:

    favorited > not-hidden > not-screenshot > resolution > sharpness > file size

Protected assets (favorite / hidden / edited) are never proposed for deletion,
and no group is ever proposed for full deletion.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional, Sequence, Tuple

from .reader import Asset

#: sharpness is measured on a fixed-size grayscale copy so that a 48 MP image
#: does not automatically out-score a 12 MP one on this axis alone.
SHARPNESS_SIZE = (256, 256)


def variance_of_laplacian(path: Path) -> float:
    """Classic focus measure: variance of the Laplacian of a grayscale image."""
    import numpy as np
    from PIL import Image

    with Image.open(path) as img:
        gray = img.convert("L").resize(SHARPNESS_SIZE)
        arr = np.asarray(gray, dtype="float64")
    if arr.shape[0] < 3 or arr.shape[1] < 3:
        return 0.0
    lap = (
        4.0 * arr[1:-1, 1:-1]
        - arr[:-2, 1:-1] - arr[2:, 1:-1] - arr[1:-1, :-2] - arr[1:-1, 2:]
    )
    return float(lap.var())


@dataclass(frozen=True)
class ScoreBreakdown:
    uuid: str
    favorite: bool = False
    hidden: bool = False
    edited: bool = False
    screenshot: bool = False
    pixels: int = 0
    sharpness: Optional[float] = None
    file_size: Optional[int] = None
    kind: str = "photo"

    @property
    def rank_key(self) -> Tuple:
        """Higher sorts better. Lexicographic to honour the documented order."""
        return (
            1 if self.favorite else 0,
            0 if self.hidden else 1,
            0 if self.screenshot else 1,
            self.pixels,
            self.sharpness if self.sharpness is not None else -1.0,
            self.file_size or 0,
        )

    def as_dict(self) -> Dict[str, object]:
        return {
            "uuid": self.uuid,
            "favorite": self.favorite,
            "hidden": self.hidden,
            "edited": self.edited,
            "screenshot": self.screenshot,
            "pixels": self.pixels,
            "sharpness": None if self.sharpness is None else round(self.sharpness, 2),
            "file_size": self.file_size,
            "kind": self.kind,
        }


@dataclass
class KeeperSuggestion:
    group_id: str
    keep: List[str] = field(default_factory=list)
    delete_suggested: List[str] = field(default_factory=list)
    protected: List[str] = field(default_factory=list)
    reasons: Dict[str, str] = field(default_factory=dict)
    scores: Dict[str, ScoreBreakdown] = field(default_factory=dict)

    def as_dict(self) -> Dict[str, object]:
        return {
            "group_id": self.group_id,
            "keep": self.keep,
            "delete_suggested": self.delete_suggested,
            "protected": self.protected,
            "reasons": self.reasons,
            "scores": {u: s.as_dict() for u, s in self.scores.items()},
        }


def _default_resolver(asset: Asset) -> Optional[Path]:
    return None


class KeeperSelector:
    """Scores assets and proposes a keep set per group."""

    def __init__(self,
                 sharpness_fn: Optional[Callable[[Path], float]] = None,
                 resolve_image_path: Optional[Callable[[Asset], Optional[Path]]] = None,
                 protect_hidden: bool = True):
        self.sharpness_fn = sharpness_fn or variance_of_laplacian
        self.resolve_image_path = resolve_image_path or _default_resolver
        self.protect_hidden = protect_hidden

    # -- scoring ---------------------------------------------------------
    def score(self, asset: Asset) -> ScoreBreakdown:
        sharpness: Optional[float] = None
        if asset.is_photo:
            path = self.resolve_image_path(asset)
            if path is not None and Path(path).exists():
                try:
                    sharpness = float(self.sharpness_fn(Path(path)))
                except Exception:
                    sharpness = None          # unreadable image must not break ranking
        return ScoreBreakdown(
            uuid=asset.uuid,
            favorite=asset.favorite,
            hidden=asset.hidden,
            edited=asset.edited,
            screenshot=asset.is_screenshot,
            pixels=asset.pixels,
            sharpness=sharpness,
            file_size=asset.file_size,
            kind=asset.kind,
        )

    # -- suggestion ------------------------------------------------------
    def suggest_group(self, group_id: str, assets: Sequence[Asset]) -> KeeperSuggestion:
        scores = {a.uuid: self.score(a) for a in assets}
        protected: List[str] = []
        reasons: Dict[str, str] = {}

        for asset in assets:
            if asset.is_video:
                protected.append(asset.uuid)
                reasons[asset.uuid] = (
                    "video — kept by default, never ranked against photos"
                )
            elif not asset.is_photo:
                protected.append(asset.uuid)
                reasons[asset.uuid] = "not a photo — kept by default"
            elif asset.favorite:
                protected.append(asset.uuid)
                reasons[asset.uuid] = "favorited — protected"
            elif asset.edited:
                protected.append(asset.uuid)
                reasons[asset.uuid] = "edited — protected"
            elif asset.hidden and self.protect_hidden:
                protected.append(asset.uuid)
                reasons[asset.uuid] = "hidden — protected"

        protected_set = set(protected)

        # The keeper is the best-ranked photo *overall*, so a favorite always
        # outranks a merely sharper shot and can never be superseded.
        photos = [a for a in assets if a.is_photo]
        winner: Optional[Asset] = None
        if photos:
            winner = max(photos, key=lambda a: (scores[a.uuid].rank_key, a.uuid))
            if winner.uuid in protected_set:
                reasons[winner.uuid] += " · best of group"
            else:
                reasons[winner.uuid] = self._best_reason(winner)

        kept_uuids = {winner.uuid} if winner else set()
        delete: List[str] = []
        for asset in photos:
            if asset.uuid in kept_uuids or asset.uuid in protected_set:
                continue
            delete.append(asset.uuid)
            reasons[asset.uuid] = (
                f"superseded by {winner.uuid}" if winner else "unranked"
            )

        # The winner is always kept and protected assets are never deletable,
        # so no group can ever be proposed for full deletion.
        # Build the delete set ONCE — recomputing it per-asset would make a
        # large group O(n²) (a 100k-member group would take minutes).
        delete_set = set(delete)
        keep = [a.uuid for a in assets if a.uuid not in delete_set]

        # Deterministic ordering: group order preserved, stable by uuid otherwise.
        order = {a.uuid: i for i, a in enumerate(assets)}
        keep.sort(key=lambda u: order.get(u, 0))
        delete.sort(key=lambda u: order.get(u, 0))
        protected.sort(key=lambda u: order.get(u, 0))
        return KeeperSuggestion(group_id=group_id, keep=keep, delete_suggested=delete,
                                protected=protected, reasons=reasons, scores=scores)

    def _best_reason(self, asset: Asset) -> str:
        if asset.is_screenshot:
            return "best of group (screenshot, but nothing better to keep)"
        return "best of group (quality heuristic)"

    def suggest_all(self, groups: Iterable, assets_by_uuid: Dict[str, Asset],
                    ) -> Dict[str, KeeperSuggestion]:
        out: Dict[str, KeeperSuggestion] = {}
        for group in groups:
            assets = [assets_by_uuid[u] for u in group.asset_uuids
                      if u in assets_by_uuid]
            out[group.group_id] = self.suggest_group(group.group_id, assets)
        return out
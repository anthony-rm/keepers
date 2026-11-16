"""Task 7 — deletion plan model.

Turns UI selections into a validated ``plan.json``.  Everything the commit
screen shows is recomputed from the plan itself, never from UI state.

Protection rules (Decision 5/9, hardened in Task 13; the full-group rule was
removed 2026-11-16 by user decision — a duplicate group has no member that
must be spared, and the ``delete_all`` override for it had no UI path):

* a favorite / hidden / edited asset can only be deleted with an explicit
  ``protect`` override,
* a video can only be deleted with an explicit ``video`` override,
* every uuid must exist and belong to a reviewed group,
* at least one asset must survive the whole plan.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Set

from .reader import Asset

KEEP = "keep"
DELETE = "delete"

#: override codes the user can attach to an asset
OVERRIDE_PROTECT = "protect"
OVERRIDE_VIDEO = "video"
# OVERRIDE_DELETE_ALL was the escape hatch of the removed full-group rule
# (2026-11-16). The string stays in KNOWN_OVERRIDES so session files that
# carry the old code decode as a recognized-but-inert override instead of a
# hard parse failure; nothing acts on it.
OVERRIDE_DELETE_ALL = "delete_all"
KNOWN_OVERRIDES = frozenset({OVERRIDE_PROTECT, OVERRIDE_VIDEO, OVERRIDE_DELETE_ALL})

#: violation codes
V_UNKNOWN_UUID = "unknown_uuid"
V_NOT_IN_GROUP = "not_in_group"
# V_DELETE_ALL belonged to the removed full-group rule; kept as a named
# constant for history/decode only — build_plan no longer emits it.
V_DELETE_ALL = "delete_all_in_group"
V_PROTECTED_FAVORITE = "delete_favorite"
V_PROTECTED_EDITED = "delete_edited"
V_PROTECTED_HIDDEN = "delete_hidden"
V_DELETE_VIDEO = "delete_video"
V_LAST_KEEPER = "no_asset_survives"
V_BAD_OVERRIDE = "unknown_override"


@dataclass(frozen=True)
class Violation:
    code: str
    message: str
    uuid: Optional[str] = None
    group_id: Optional[str] = None

    def as_dict(self) -> Dict[str, Optional[str]]:
        return {"code": self.code, "message": self.message,
                "uuid": self.uuid, "group_id": self.group_id}


class PlanRejected(Exception):
    """Raised by :func:`build_plan` when ``strict=True`` and the plan is invalid."""

    def __init__(self, violations: Sequence[Violation]):
        self.violations = list(violations)
        joined = "; ".join(f"{v.code}: {v.message}" for v in self.violations)
        super().__init__(joined or "invalid plan")


@dataclass
class PlanItem:
    uuid: str
    action: str
    group_id: Optional[str] = None
    reason: str = ""
    file_size: Optional[int] = None

    def as_dict(self) -> Dict[str, object]:
        return {"uuid": self.uuid, "action": self.action, "group_id": self.group_id,
                "reason": self.reason, "file_size": self.file_size}


@dataclass
class DeletionPlan:
    items: Dict[str, PlanItem] = field(default_factory=dict)
    violations: List[Violation] = field(default_factory=list)
    overrides: Dict[str, Set[str]] = field(default_factory=dict)
    settings: Dict[str, object] = field(default_factory=dict)

    #: violations that make the plan unexecutable.  They are *not* auto-resolved
    #: by build_plan's revert, so the user must act (uncheck the item, add an
    #: override, or fix the selection) before the plan can run:
    #:  - structural errors (unknown/misgrouped assets, bad actions),
    #:  - deliberate protected-item deletions (favorite / edited / hidden /
    #:    video) chosen without an override.
    #: ``V_DELETE_ALL`` (the removed full-group rule's code) is not listed:
    #: build_plan no longer emits it. Old ``deletion-log.json`` entries that
    #: carry it decode fine — an unlisted code simply never blocks.
    BLOCKING_VIOLATIONS = frozenset({
        V_UNKNOWN_UUID, V_NOT_IN_GROUP, V_BAD_OVERRIDE, V_LAST_KEEPER,
        V_PROTECTED_FAVORITE, V_PROTECTED_EDITED, V_PROTECTED_HIDDEN,
        V_DELETE_VIDEO,
    })

    # -- queries ---------------------------------------------------------
    @property
    def ok(self) -> bool:
        # A plan is executable when no structural error blocks it.  Reverted
        # items (favorites, edited, hidden, videos, full-group reverts) have
        # already been set to KEEP, so they will not be deleted and do not
        # invalidate the plan.  Emptiness is the callers' job to check.
        return not any(v.code in self.BLOCKING_VIOLATIONS for v in self.violations)

    @property
    def delete_uuids(self) -> List[str]:
        return sorted(u for u, i in self.items.items() if i.action == DELETE)

    @property
    def keep_uuids(self) -> List[str]:
        return sorted(u for u, i in self.items.items() if i.action == KEEP)

    @property
    def estimated_bytes(self) -> int:
        return sum(i.file_size or 0 for i in self.items.values()
                   if i.action == DELETE)

    def summary(self) -> Dict[str, object]:
        delete = [i for i in self.items.values() if i.action == DELETE]
        keep = [i for i in self.items.values() if i.action == KEEP]
        by_group: Dict[str, Dict[str, int]] = {}
        for item in self.items.values():
            gid = item.group_id or "-"
            bucket = by_group.setdefault(gid, {"delete": 0, "keep": 0})
            bucket[item.action] = bucket.get(item.action, 0) + 1
        return {
            "delete_count": len(delete),
            "keep_count": len(keep),
            "estimated_bytes": self.estimated_bytes,
            "unknown_size_count": sum(1 for i in delete if not i.file_size),
            "groups_affected": len({i.group_id for i in delete if i.group_id}),
            "by_group": by_group,
            "violations": [v.as_dict() for v in self.violations],
            "overrides": {u: sorted(o) for u, o in self.overrides.items()},
            "settings": dict(self.settings),
        }

    # -- serialization ---------------------------------------------------
    def to_dict(self) -> Dict[str, object]:
        return {
            "items": [i.as_dict() for i in sorted(self.items.values(),
                                                  key=lambda i: i.uuid)],
            "summary": self.summary(),
            "overrides": {u: sorted(o) for u, o in self.overrides.items()},
            "settings": dict(self.settings),
        }

    def save(self, path: Path) -> None:
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(path.suffix + ".tmp")
        tmp.write_text(json.dumps(self.to_dict(), indent=2))
        tmp.replace(path)


# ---------------------------------------------------------------------------
# plan construction
# ---------------------------------------------------------------------------


def build_plan(groups: Iterable,
               assets_by_uuid: Dict[str, Asset],
               selections: Dict[str, str],
               overrides: Optional[Dict[str, Set[str]]] = None,
               reasons: Optional[Dict[str, str]] = None,
               settings: Optional[Dict[str, object]] = None,
               strict: bool = False) -> DeletionPlan:
    """Validate ``selections`` ({uuid: keep|delete}) into a :class:`DeletionPlan`."""
    overrides = {u: set(o) for u, o in (overrides or {}).items()}
    reasons = reasons or {}
    groups = list(groups)
    violations: List[Violation] = []
    items: Dict[str, PlanItem] = {}

    group_of: Dict[str, str] = {}
    group_members: Dict[str, List[str]] = {}
    for group in groups:
        for uuid in group.asset_uuids:
            group_of[uuid] = group.group_id
        group_members[group.group_id] = list(group.asset_uuids)

    for uuid, code in sorted(overrides.items()):
        for c in code:
            if c not in KNOWN_OVERRIDES:
                violations.append(Violation(
                    V_BAD_OVERRIDE, f"override {c!r} is not recognised", uuid=uuid))

    for uuid, action in sorted(selections.items()):
        asset = assets_by_uuid.get(uuid)
        if asset is None:
            violations.append(Violation(V_UNKNOWN_UUID,
                                        f"asset {uuid} does not exist in the library",
                                        uuid=uuid))
            continue
        if action not in (KEEP, DELETE):
            violations.append(Violation(V_BAD_OVERRIDE,
                                        f"action {action!r} must be keep or delete",
                                        uuid=uuid))
            continue
        if uuid not in group_of:
            violations.append(Violation(V_NOT_IN_GROUP,
                                        f"asset {uuid} is not part of any reviewed group",
                                        uuid=uuid))
            continue

        codes = overrides.get(uuid, set())
        if action == DELETE:
            if asset.favorite and OVERRIDE_PROTECT not in codes:
                violations.append(Violation(
                    V_PROTECTED_FAVORITE,
                    f"{uuid} is favorited; an explicit override is required",
                    uuid=uuid, group_id=group_of[uuid]))
                action = KEEP
            elif asset.edited and OVERRIDE_PROTECT not in codes:
                violations.append(Violation(
                    V_PROTECTED_EDITED,
                    f"{uuid} has edits; an explicit override is required",
                    uuid=uuid, group_id=group_of[uuid]))
                action = KEEP
            elif asset.hidden and OVERRIDE_PROTECT not in codes:
                violations.append(Violation(
                    V_PROTECTED_HIDDEN,
                    f"{uuid} is hidden; an explicit override is required",
                    uuid=uuid, group_id=group_of[uuid]))
                action = KEEP
            elif asset.is_video and OVERRIDE_VIDEO not in codes:
                violations.append(Violation(
                    V_DELETE_VIDEO,
                    f"{uuid} is a video; deleting it requires an explicit override",
                    uuid=uuid, group_id=group_of[uuid]))
                action = KEEP

        items[uuid] = PlanItem(uuid=uuid, action=action, group_id=group_of[uuid],
                               reason=reasons.get(uuid, ""), file_size=asset.file_size)

    # any group member not mentioned in the selections stays kept
    for group in groups:
        for uuid in group.asset_uuids:
            if uuid in items:
                continue
            asset = assets_by_uuid.get(uuid)
            items[uuid] = PlanItem(uuid=uuid, action=KEEP, group_id=group.group_id,
                                   reason=reasons.get(uuid, "not selected"),
                                   file_size=asset.file_size if asset else None)

    # -- library-level rule ---------------------------------------------
    # (The former group-level "never delete a group in full" rule was removed
    # 2026-11-16 by user decision: a duplicate group is extra copies the user
    # chose to mark, not a set with an essential member, and its escape
    # hatch — the delete_all override — had no UI path, so the rule could
    # only ever silently spare one photo no one asked to keep.)
    if items and not any(i.action == KEEP for i in items.values()):
        violations.append(Violation(V_LAST_KEEPER,
                                    "the plan would delete every asset; refusing"))

    plan = DeletionPlan(items=items, violations=violations, overrides=overrides,
                        settings=dict(settings or {}))
    if strict and plan.violations:
        raise PlanRejected(plan.violations)
    return plan

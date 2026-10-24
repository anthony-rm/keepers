"""Live PhotoKit state for one asset, plus the helper's JSON-line parser.

Shared by the helper (keepers/helper.py) and the commit flow, so an
unanswered uuid degrades the same way everywhere: to ``verified=False``, which
means "protected", never "safe to delete".
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from typing import Dict, Optional


@dataclass(frozen=True)
class LiveState:
    uuid: str
    exists: bool = False
    favorite: bool = False
    edited: bool = False
    #: False when the helper never answered for this uuid.  Callers must treat
    #: that as protected rather than as permission to delete.
    verified: bool = True

    @property
    def protected(self) -> bool:
        return self.favorite or self.edited

    def protection_reason(self) -> Optional[str]:
        if not self.verified:
            return "unverified"
        if not self.exists:
            return "missing"
        if self.favorite:
            return "favorite"
        if self.edited:
            return "edited"
        return None

    def as_dict(self) -> Dict[str, object]:
        return {"uuid": self.uuid, "exists": self.exists, "favorite": self.favorite,
                "edited": self.edited, "verified": self.verified}


def parse_lines(text: str) -> Dict[str, LiveState]:
    """Parse the helper's JSON-lines output, tolerating junk lines.

    Unknown keys are ignored and a missing field defaults to the safe value
    (unverified/absent), so a helper from a different build can only ever make
    the commit *more* conservative, never less.
    """
    states: Dict[str, LiveState] = {}
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            payload = json.loads(line)
        except ValueError:
            continue
        if not isinstance(payload, dict):
            continue
        uuid = payload.get("uuid")
        if not uuid:
            continue
        states[str(uuid)] = LiveState(
            uuid=str(uuid),
            exists=bool(payload.get("exists")),
            favorite=bool(payload.get("favorite")),
            edited=bool(payload.get("isEdited", payload.get("edited"))),
        )
    return states

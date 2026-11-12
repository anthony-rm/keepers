"""Does the sensitivity picker visibly change grouping on the real library?

Replays the analysis.json assets through the Python engine (identical time
logic to Swift - parity is proven) with each mode's windows. Reference only;
reads the app support file, writes nothing.
"""

from __future__ import annotations

import datetime as dt
import json
import sys
from pathlib import Path

from triphotos.grouping import GroupingSettings, group_assets
from triphotos.reader import Asset

ANALYSIS = Path.home() / "Library/Application Support/Keepers/analysis.json"


def main() -> int:
    d = json.loads(ANALYSIS.read_text())
    assets = []
    for uuid, a in d["assets"].items():
        date = None
        if a["date_created"]:
            date = dt.datetime.fromisoformat(a["date_created"])
        assets.append(Asset(
            uuid=uuid, date_created=date, kind=a.get("kind") or "photo",
            width=a.get("width"), height=a.get("height"),
            latitude=a.get("latitude"), longitude=a.get("longitude"),
            burst_id=a.get("burst_id"),
        ))
    for name, tight, loose, gps in [("Look closer", 4, 20, 100),
                                    ("Normal", 10, 60, 100),
                                    ("Look wider", 30, 240, 100)]:
        r = group_assets(assets, GroupingSettings(tight_seconds=tight,
                                                  loose_seconds=loose,
                                                  gps_max_meters=gps))
        print(f"{name:12} tight={tight:>3}s loose={loose:>3}s -> "
              f"{len(r.groups):5} groups, {r.grouped_asset_count:5} assets grouped")
    return 0


if __name__ == "__main__":
    sys.exit(main())

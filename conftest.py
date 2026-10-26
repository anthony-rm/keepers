"""Root test configuration.

The Hermes runtime exports a ``PYTHONPATH`` pointing at one of its own
dependency venvs (a Python 3.14 site-packages tree under
``~/.hermes/installs/<key>/environments/<gen>/venv/lib/python3.14/site-packages``).
This project runs on Python 3.11, so when that var leaks into a shell every
import of a C extension (Pillow's ``_imaging``, numpy, …) fails with
``ImportError: cannot import name '_imaging' from 'PIL'`` — a 3.14 ``.so``
will never load under a 3.11 interpreter. No ``pip install`` can fix it; the
only remedy is stripping the var, so do it here once, at collection time,
before any third-party module is imported.

Only entries that cannot possibly belong to *this* interpreter are removed:
anything outside the project tree whose path names a different Python minor
version. ``PYTHONPATH=.`` and the project's own ``.venv`` are left alone.
"""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path

_PY_MINOR = re.compile(r"python3\.(\d+)")
_PROJECT_ROOT = Path(__file__).resolve().parent


def _strip_foreign_pythonpath() -> None:
    raw = os.environ.get("PYTHONPATH")
    if not raw:
        return
    kept: list[str] = []
    stripped: list[str] = []
    for entry in raw.split(os.pathsep):
        if not entry:
            continue
        try:
            resolved = Path(entry).resolve()
        except OSError:
            resolved = Path(entry)
        # Keep anything inside this project — the repo root, the local venv,
        # a relative "." entry — and anything that names this interpreter.
        if str(resolved).startswith(str(_PROJECT_ROOT)):
            kept.append(entry)
            continue
        match = _PY_MINOR.search(entry)
        if match and int(match.group(1)) != sys.version_info.minor:
            stripped.append(entry)
            continue
        kept.append(entry)
    if not stripped:
        return

    os.environ["PYTHONPATH"] = os.pathsep.join(kept) if kept else ""
    # PYTHONPATH is folded into sys.path at interpreter startup, so the
    # foreign entries are already resident here. Remove them in place —
    # otherwise the env var is clean but the imports still fail.
    foreign = set()
    for entry in stripped:
        try:
            foreign.add(str(Path(entry).resolve()))
        except OSError:
            foreign.add(entry)
    sys.path[:] = [p for p in sys.path
                   if p not in foreign
                   and not (Path(p).exists() and str(Path(p).resolve()) in foreign)]
    print(
        "[conftest] stripped foreign PYTHONPATH entries (wrong Python minor): "
        + os.pathsep.join(stripped),
        file=sys.stderr,
    )


_strip_foreign_pythonpath()
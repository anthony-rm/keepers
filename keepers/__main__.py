"""``python -m keepers`` — opens the Keepers window (or the API with --headless)."""

from .app import main

if __name__ == "__main__":
    raise SystemExit(main())
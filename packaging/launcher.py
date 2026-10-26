"""Launcher entry point for the frozen Keepers macOS app bundle."""

from __future__ import annotations

import os
import sys
from pathlib import Path


def setup_tls() -> None:
    """Ensure OpenSSL inside frozen PyInstaller bundle uses bundled CA certs."""
    try:
        import certifi
        meipass = getattr(sys, "_MEIPASS", None)
        if meipass:
            bundled = Path(meipass) / "certifi" / "cacert.pem"
            ca = bundled if bundled.exists() else Path(certifi.where())
        else:
            ca = Path(certifi.where())
        os.environ.setdefault("SSL_CERT_FILE", str(ca))
        os.environ.setdefault("SSL_CERT_DIR", str(ca.parent))
    except ImportError:
        pass


def main() -> int:
    setup_tls()
    from keepers.app import main as app_main
    return app_main()


if __name__ == "__main__":
    raise SystemExit(main())

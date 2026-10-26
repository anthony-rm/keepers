"""Keepers PyInstaller Spec for macOS Application Bundle."""

import sys
from pathlib import Path
from PyInstaller.utils.hooks import collect_all

# SPECPATH is /Users/anthonyrm/Projets/tri-photos/packaging
# ROOT should be /Users/anthonyrm/Projets/tri-photos (parent of packaging)
ROOT = Path(SPECPATH).resolve().parent

datas = [
    (str(ROOT / "keepers" / "ui" / "index.html"), "keepers/ui"),
    (str(ROOT / "keepers" / "photokit_helper.swift"), "keepers"),
    (str(ROOT / "keepers" / "verifier.swift"), "keepers"),
    (str(ROOT / "keepers" / "scripts" / "delete_items.applescript"), "keepers/scripts"),
]

# Collect pywebview and certifi assets if needed
pw_datas, pw_binaries, pw_hidden = collect_all("webview")

hiddenimports = pw_hidden + [
    "keepers",
    "keepers.app",
    "keepers.server",
    "keepers.review",
    "keepers.library",
    "keepers.helper",
    "keepers.verifier",
    "keepers.deleter",
    "keepers.jobs",
    "keepers.live_state",
    "triphotos",
    "triphotos.reader",
    "triphotos.grouping",
    "triphotos.keeper",
    "triphotos.plan",
    "triphotos.hashing",
    "triphotos.copy_db",
    "PIL",
    "pillow_heif",
    "imagehash",
    "numpy",
    "certifi",
]

a = Analysis(
    [str(ROOT / "packaging" / "launcher.py")],
    pathex=[str(ROOT)],
    binaries=pw_binaries,
    datas=datas + pw_datas,
    hiddenimports=hiddenimports,
    excludes=["tkinter", "matplotlib", "pytest", "_pytest"],
    noarchive=False,
)

pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="Keepers",
    console=False,
    argv_emulation=False,
)

coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    name="Keepers",
)

app = BUNDLE(
    coll,
    name="Keepers.app",
    bundle_identifier="com.keepers.app",
    info_plist={
        "CFBundleShortVersionString": "0.1.0",
        "CFBundleVersion": "0.1.0",
        "LSMinimumSystemVersion": "12.0",
        "NSHighResolutionCapable": True,
        "NSPhotoLibraryUsageDescription": "Keepers inspects your Photos library to help organize near-duplicates.",
        "NSPhotoLibraryAddUsageDescription": "Keepers moves superseded duplicate photos to Recently Deleted.",
    },
)

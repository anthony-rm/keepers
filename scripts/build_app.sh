#!/usr/bin/env bash
set -euo pipefail

# Build script for Keepers.app + Keepers.dmg
# Cleans build artifacts, runs PyInstaller, signs, creates DMG, and computes SHA256.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

cd "${ROOT_DIR}"

PYTHON="${PYTHON:-.venv/bin/python}"

echo "=== Building Keepers.app ==="
env -u PYTHONPATH "${PYTHON}" -m PyInstaller --noconfirm --clean \
  --distpath dist --workpath build packaging/Keepers.spec

APP_PATH="dist/Keepers.app"

if [ ! -d "${APP_PATH}" ]; then
  echo "Error: ${APP_PATH} was not created!" >&2
  exit 1
fi

echo "=== Ad-hoc signing Keepers.app ==="
codesign --force --deep --sign - "${APP_PATH}"

echo "=== Packaging DMG ==="
DMG_PATH="dist/Keepers.dmg"
DMG_ROOT="dist/dmgroot"

rm -rf "${DMG_ROOT}" "${DMG_PATH}"
mkdir -p "${DMG_ROOT}"

ditto "${APP_PATH}" "${DMG_ROOT}/Keepers.app"
ln -s /Applications "${DMG_ROOT}/Applications"

hdiutil create -quiet -volname "Keepers" -srcfolder "${DMG_ROOT}" -ov -format UDZO "${DMG_PATH}"

echo "=== SHA256 Checksums ==="
shasum -a 256 "${DMG_PATH}" | tee dist/SHA256SUMS.txt
APP_SIZE=$(du -sh "${APP_PATH}" | cut -f1)
DMG_SIZE=$(du -sh "${DMG_PATH}" | cut -f1)
echo "App size:  ${APP_SIZE}"
echo "DMG size:  ${DMG_SIZE}"

echo "=== Build Complete ==="
echo "App bundle: ${APP_PATH}"
echo "DMG file:   ${DMG_PATH}"

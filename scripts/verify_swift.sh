#!/usr/bin/env bash
# Verify Keepers-swift: Checkpoint A's structural rule + build + tests.
#
# The structural rule is the load-bearing part. KeepersCore must stay pure
# Foundation so the ported engine can be tested without a photo library, and
# Photos must appear in exactly one target so no view or engine file can
# silently start reading the library behind the LibraryLoader seam.
#
# Usage: scripts/verify_swift.sh [--quiet]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PKG_DIR="${ROOT_DIR}/keepers-swift"

if [ ! -d "${PKG_DIR}" ]; then
  echo "error: ${PKG_DIR} does not exist" >&2
  exit 1
fi

fail() { echo "FAIL: $*" >&2; exit 1; }

# --- Checkpoint A: module boundaries ---------------------------------------
# Forbidden imports, checked per target directory.
core_forbidden='^(import|@_exported[[:space:]]+import)[[:space:]]+(Photos|AppKit|SwiftUI|PhotosUI)$'
if grep -rEn "${core_forbidden}" "${PKG_DIR}/Sources/KeepersCore" >/dev/null 2>&1; then
  grep -rEn "${core_forbidden}" "${PKG_DIR}/Sources/KeepersCore" >&2
  fail "KeepersCore must not import Photos/AppKit/SwiftUI"
fi

# KeepersPhotoKit owns the Photos dependency. SwiftUI still belongs to the app
# (AppKit is allowed: the NSImage thumbnail overload needs it — evidence §5).
photos_kit_forbidden='^(import|@_exported[[:space:]]+import)[[:space:]]+(SwiftUI|PhotosUI)$'
if grep -rEn "${photos_kit_forbidden}" "${PKG_DIR}/Sources/KeepersPhotoKit" >/dev/null 2>&1; then
  grep -rEn "${photos_kit_forbidden}" "${PKG_DIR}/Sources/KeepersPhotoKit" >&2
  fail "KeepersPhotoKit is a non-UI target; SwiftUI belongs in KeepersApp"
fi

# Photos is allowed in KeepersPhotoKit and nowhere else.
if grep -rEn '^import[[:space:]]+Photos$' "${PKG_DIR}/Sources/KeepersApp" >/dev/null 2>&1; then
  fail "KeepersApp must reach the library through KeepersCore's LibraryLoader"
fi
if grep -rEn '^import[[:space:]]+Photos$' "${PKG_DIR}/Sources/KeepersCore" >/dev/null 2>&1; then
  fail "KeepersCore must not import Photos"
fi

echo "module boundaries: ok"

# --- build + tests ----------------------------------------------------------
cd "${PKG_DIR}"

# swift build emits benign ld warnings about missing CLT framework search
# paths; they are noise, not failures. Anything else gets surfaced.
build_log="$(mktemp -t keepers-swift-build)"
trap 'rm -f "${build_log}"' EXIT

# Any `swift` invocation can hit the macro-plugin resolution flake documented
# below, so the build gets the same bounded retry as the tests.
MAX_BUILD_ATTEMPTS=3
build_attempt=1
while true; do
  if swift build >"${build_log}" 2>&1; then
    break
  fi
  if grep -q 'TestingMacros.*could not be found' "${build_log}" && [ "${build_attempt}" -lt "${MAX_BUILD_ATTEMPTS}" ]; then
    build_attempt=$((build_attempt + 1))
    continue
  fi
  cat "${build_log}" >&2
  fail "swift build failed"
done
grep -v 'ld: warning: search path' "${build_log}" | grep -E 'warning:|error:' && true

echo "build: ok"

run_tests() {
  swift test >"${build_log}" 2>&1
}

# `swift test` (and `swift build`) has a known intermittent failure with this
# CLT: the explicit-module build planning sometimes omits the
# `-load-resolved-plugin …TestingMacros` argument from a compile command, and
# that file dies with "external macro implementation type 'TestingMacros.…'
# could not be found". The same sources pass on an immediate rebuild; it is an
# upstream SwiftPM race (Swift 6.4.2 + CLT only), not a source-level problem.
# Retry up to twice on exactly that signature — never retry a real failure.
MAX_TEST_ATTEMPTS=3
attempt=1
while true; do
  if run_tests; then
    break
  fi
  if grep -q 'TestingMacros.*could not be found' "${build_log}" && [ "${attempt}" -lt "${MAX_TEST_ATTEMPTS}" ]; then
    echo "note: Swift Testing macro-plugin resolution flake (attempt ${attempt}) — retrying"
    attempt=$((attempt + 1))
    continue
  fi
  cat "${build_log}" >&2
  fail "swift test failed"
done

summary="$(grep -E '^✔ Test run with' "${build_log}" | tail -1)"
echo "tests: ok${summary:+ — ${summary#✔ }}"

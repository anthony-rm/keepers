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
PKG_DIR="${ROOT_DIR}"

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

# --- no network code ---------------------------------------------------------
# AGENTS invariant: no accounts, no uploads, no telemetry, no update check.
# URL(string:) / URL(fileURLWithPath:) are local and allowed; these are the
# APIs that would put a photo or a request off the Mac.
network_tokens='URLSession|URLRequest|NWConnection|NWListener|NWPathMonitor|WKWebView|(^|[[:space:]])import[[:space:]]+(Network|WebKit|CFNetwork)([[:space:]]|$)'
if grep -rEn "${network_tokens}" "${PKG_DIR}/Sources" >/dev/null 2>&1; then
  grep -rEn "${network_tokens}" "${PKG_DIR}/Sources" >&2
  fail "network APIs are forbidden in Sources"
fi

echo "no network code: ok"

# --- localization parity ------------------------------------------------------
# SwiftUI falls back to the raw English key when a lookup misses, so a string
# missing from one locale is invisible in English and wrong everywhere else.
# Every *.lproj must define the same keys as the first one, each once, with a
# non-empty value.
keys_dir="$(mktemp -d -t keepers-l10n)"
trap 'rm -rf "${keys_dir}"' EXIT
lproj_count=0
ref_keys=""
while IFS= read -r lproj; do
  loc="$(basename "${lproj}" .lproj)"
  strings="${lproj}/Localizable.strings"
  [ -f "${strings}" ] || fail "missing Localizable.strings in ${loc}.lproj"
  if grep -nE '^"[^"]*"[[:space:]]*=[[:space:]]*"";' "${strings}" >/dev/null 2>&1; then
    grep -nE '^"[^"]*"[[:space:]]*=[[:space:]]*"";' "${strings}" >&2
    fail "empty localization value in ${loc}.lproj"
  fi
  keys_file="${keys_dir}/${loc}.keys"
  sed -n 's/^"\(.*\)"[[:space:]]*=[[:space:]]*"\(.*\)";$/\1/p' "${strings}" | LC_ALL=C sort > "${keys_file}"
  if LC_ALL=C sort "${keys_file}" | uniq -d | grep . >/dev/null 2>&1; then
    LC_ALL=C sort "${keys_file}" | uniq -d >&2
    fail "duplicate localization keys in ${loc}.lproj"
  fi
  lproj_count=$((lproj_count + 1))
  if [ -z "${ref_keys}" ]; then
    ref_keys="${keys_file}"
  elif ! diff -u "${ref_keys}" "${keys_file}" > "${keys_dir}/diff.txt"; then
    cat "${keys_dir}/diff.txt" >&2
    fail "localization keys differ between locales (reference vs ${loc}.lproj)"
  fi
done < <(find "${PKG_DIR}/Sources" -type d -name '*.lproj' | LC_ALL=C sort)

if [ "${lproj_count}" -eq 0 ]; then
  fail "no localization bundles found under Sources"
fi
echo "localization parity: ok (${lproj_count} locales, $(wc -l < "${ref_keys}" | tr -d ' ') keys)"

# --- build + tests ----------------------------------------------------------
cd "${PKG_DIR}"

# swift build emits benign ld warnings about missing CLT framework search
# paths; they are noise, not failures. Anything else gets surfaced.
build_log="$(mktemp -t keepers-swift-build)"
trap 'rm -f "${build_log}"; rm -rf "${keys_dir}"' EXIT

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

counts="$(grep -E '^✔ Test run with' "${build_log}" | awk '{tests += $5; suites += $8} END { if (NR > 0) printf "%d %d", tests, suites }')"
if [ -n "${counts}" ]; then
  read -r test_count suite_count <<< "${counts}"
  echo "tests: ok — Test run with ${test_count} tests in ${suite_count} suites passed"
else
  echo "tests: ok"
fi

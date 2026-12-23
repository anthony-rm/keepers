#!/usr/bin/env bash
# Publish a Lightfast app release: verify, build, zip, hash, tag, GitHub
# release, asset upload, and shared Homebrew tap bump.
#
# Usage: scripts/release.sh <version> [--dry-run]
#   <version>   X.Y.Z, must equal both version strings stamped by build_swift_app.sh
#   --dry-run   verify/build/zip/hash and print the release notes preview;
#               no tag, release or tap changes (existing tags are only warned)
#
# Release notes come from docs/releases/<version>.md (see docs/RELEASING.md).
# GitHub access uses the git credential helper (osxkeychain); the token needs
# repo scope in the owner account or a fine-grained equivalent.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

fail() { echo "FAIL: $*" >&2; exit 1; }

if [ $# -lt 1 ]; then
  echo "usage: scripts/release.sh <version> [--dry-run]" >&2
  exit 2
fi
VERSION="$1"
shift
DRY_RUN=0
for arg in "$@"; do
  case "${arg}" in
    --dry-run) DRY_RUN=1 ;;
    *) echo "unknown argument: ${arg}" >&2; exit 2 ;;
  esac
done
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version must be X.Y.Z (got '${VERSION}')"

TAP_REPO="anthony-rm/homebrew-lightfast"

APP_NAME="$(sed -n 's|^APP_PATH=.*/\([A-Za-z]*\)\.app"$|\1|p' scripts/build_swift_app.sh | head -1)"
[ -n "${APP_NAME}" ] || fail "could not derive APP_PATH from scripts/build_swift_app.sh"
APP_ID="$(printf '%s' "${APP_NAME}" | tr '[:upper:]' '[:lower:]')"

STAMPED_SHORT="$(sed -n '/<key>CFBundleShortVersionString<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;q;}' scripts/build_swift_app.sh)"
STAMPED_BUILD="$(sed -n '/<key>CFBundleVersion<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;q;}' scripts/build_swift_app.sh)"
[ "${STAMPED_SHORT}" = "${VERSION}" ] || fail "build_swift_app.sh stamps CFBundleShortVersionString ${STAMPED_SHORT}, not ${VERSION} — bump it first"
[ "${STAMPED_BUILD}" = "${VERSION}" ] || fail "build_swift_app.sh stamps CFBundleVersion ${STAMPED_BUILD}, not ${VERSION} — bump it first"

NOTES_FILE="docs/releases/${VERSION}.md"
[ -f "${NOTES_FILE}" ] || fail "missing release notes: ${NOTES_FILE} (copy docs/releases/TEMPLATE.md)"

ORIGIN_URL="$(git remote get-url origin)"
REPO_PATH="$(printf '%s' "${ORIGIN_URL}" | sed -E 's#^git@github.com:##; s#^https://github.com/##; s#\.git$##')"
OWNER="${REPO_PATH%%/*}"
REPO="${REPO_PATH##*/}"
REPO_URL="https://github.com/${OWNER}/${REPO}"

if [ "${DRY_RUN}" -eq 0 ]; then
  [ "$(git branch --show-current)" = "main" ] || fail "release from main"
  [ -z "$(git status --porcelain)" ] || { git status --short >&2; fail "working tree is dirty — commit first"; }
  git fetch -q origin main
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "main is not pushed (HEAD != origin/main)"
fi

if git rev-parse -q --verify "refs/tags/v${VERSION}" >/dev/null; then
  [ "${DRY_RUN}" -eq 1 ] || fail "tag v${VERSION} already exists locally"
  echo "dry run: tag v${VERSION} already exists (a real run stops here)"
fi
if [ "${DRY_RUN}" -eq 0 ] && git ls-remote --exit-code --tags origin "refs/tags/v${VERSION}" >/dev/null 2>&1; then
  fail "tag v${VERSION} already exists on origin"
fi

echo "== verify"
./scripts/verify_swift.sh

echo "== build"
./scripts/build_swift_app.sh

APP_DIR="dist/${APP_NAME}.app"
[ -d "${APP_DIR}" ] || fail "missing built app at ${APP_DIR}"
ASSET="${APP_NAME}-${VERSION}.zip"
ZIP="dist/${ASSET}"
rm -f "${ZIP}"
ditto -c -k --sequesterRsrc --keepParent "${APP_DIR}" "${ZIP}"
SHA="$(shasum -a 256 "${ZIP}" | awk '{print $1}')"
SIZE="$(stat -f%z "${ZIP}")"
echo "asset: ${ASSET} (${SIZE} bytes) sha256=${SHA}"

BODY_FILE="dist/${APP_NAME}-${VERSION}.release-notes.md"
python3 - "${NOTES_FILE}" "${BODY_FILE}" "${APP_NAME}" "${VERSION}" "${ASSET}" "${SHA}" "${REPO_URL}" "${APP_ID}" <<'PY'
import re
import sys

notes_path, out_path, app, version, asset, sha, repo_url, app_id = sys.argv[1:]
text = open(notes_path, encoding="utf-8").read().strip()
m = re.search(r"^##\s", text, re.M)
assert m, "release notes need a '## ...' section (for example '## What's new in X.Y.Z')"
intro, rest = text[:m.start()].rstrip(), text[m.start():].strip()
assert intro.startswith("# "), "release notes must start with a '# ' title line"
assert "## What's new in " in rest, "release notes need a \"## What's new in <version>\" section"

download = f"""## Download

- **{asset}** — universal build for Apple Silicon and Intel, macOS 13 Ventura or later.
- SHA-256: `{sha}`

```bash
shasum -a 256 {asset}
```

## Install (unsigned app)

{app} is free and open source and is **not notarized by Apple** (there is no paid Developer ID certificate), so macOS Gatekeeper will warn the first time you open it. Only download {app} from this repository's Releases page.

1. Download `{asset}` and unzip it.
2. Move `{app}.app` to your Applications folder.
3. First launch:
   - **macOS 15 Sequoia or later:** double-click {app}, dismiss the warning, then open **System Settings → Privacy & Security**, scroll to **Security**, click **Open Anyway**, authenticate, and click **Open Anyway** again.
   - **macOS 13–14:** Control-click (or right-click) `{app}.app` → **Open** → **Open**.
   - **Terminal alternative** (works on all macOS versions):

     ```bash
     xattr -dr com.apple.quarantine /Applications/{app}.app
     open /Applications/{app}.app
     ```

     If macOS says {app} "is damaged and can't be opened", that is the quarantine flag — run the `xattr` command above instead of moving it to the Trash. Never disable Gatekeeper globally.
4. Give {app} access to your photo library when macOS asks. {app} reads through PhotoKit; Photos performs every change to your library."""

build = f"""## Build from source

Requires macOS 13+ and the Xcode Command Line Tools (`xcode-select --install`); no Xcode app or Apple Developer account needed.

```bash
git clone {repo_url}.git
cd {app_id}
./scripts/build_swift_app.sh --launch
```

`dist/{app}.app/Contents/MacOS/{app} --demo` runs the flow on a generated in-memory library without touching Photos.

See the [README]({repo_url}#readme) for details, architecture and contributing."""

body = f"{intro}\n\n{download}\n\n{rest}\n\n{build}\n"
open(out_path, "w", encoding="utf-8").write(body)
print(f"release notes: {out_path} ({len(body)} chars)")
PY

if [ "${DRY_RUN}" -eq 1 ]; then
  echo "dry run: skipped tag, GitHub release and tap update"
  echo "--- preview: ${BODY_FILE}"
  head -35 "${BODY_FILE}"
  exit 0
fi

cred="$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill 2>/dev/null)" || fail "no GitHub credentials from git credential helper"
GH_USER="$(printf '%s\n' "${cred}" | sed -n 's/^username=//p' | head -1)"
GH_PASS="$(printf '%s\n' "${cred}" | sed -n 's/^password=//p' | head -1)"
unset cred
[ -n "${GH_USER}" ] && [ -n "${GH_PASS}" ] || fail "could not read GitHub credentials"

TMP_DIR="$(mktemp -d -t lightfast-release)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "== tag"
git tag -a "v${VERSION}" -m "${APP_NAME} ${VERSION}"
git push -q origin "v${VERSION}"
echo "tagged v${VERSION}"

echo "== GitHub release"
python3 - "${VERSION}" "${APP_NAME}" "${BODY_FILE}" > "${TMP_DIR}/release.json" <<'PY'
import json
import sys

version, app, body_path = sys.argv[1:]
print(json.dumps({
    "tag_name": f"v{version}",
    "name": f"{app} {version}",
    "body": open(body_path, encoding="utf-8").read(),
    "draft": False,
    "prerelease": False,
}))
PY
HTTP="$(curl -sS -m 60 -u "${GH_USER}:${GH_PASS}" \
  -H 'Accept: application/vnd.github+json' -H 'Content-Type: application/json' \
  -X POST "https://api.github.com/repos/${OWNER}/${REPO}/releases" \
  -d @"${TMP_DIR}/release.json" -o "${TMP_DIR}/release.response" -w '%{http_code}')"
if [ "${HTTP}" != "201" ]; then
  cat "${TMP_DIR}/release.response" >&2
  fail "GitHub release creation failed (HTTP ${HTTP}); delete tag v${VERSION} before retrying: git push origin :refs/tags/v${VERSION} && git tag -d v${VERSION}"
fi
RELEASE_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "${TMP_DIR}/release.response")"
RELEASE_URL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["html_url"])' "${TMP_DIR}/release.response")"
echo "release: ${RELEASE_URL}"

HTTP="$(curl -sS -m 300 -u "${GH_USER}:${GH_PASS}" \
  -H 'Accept: application/vnd.github+json' -H 'Content-Type: application/zip' \
  -X POST "https://uploads.github.com/repos/${OWNER}/${REPO}/releases/${RELEASE_ID}/assets?name=${ASSET}" \
  --data-binary @"${ZIP}" -o "${TMP_DIR}/upload.response" -w '%{http_code}')"
if [ "${HTTP}" != "201" ]; then
  cat "${TMP_DIR}/upload.response" >&2
  fail "asset upload failed (HTTP ${HTTP}) for release ${RELEASE_URL}"
fi
echo "asset uploaded: ${ASSET}"

echo "== Homebrew tap"
git clone -q "https://github.com/${TAP_REPO}.git" "${TMP_DIR}/tap"
CASK="${TMP_DIR}/tap/Casks/${APP_ID}.rb"
[ -f "${CASK}" ] || fail "missing Casks/${APP_ID}.rb in ${TAP_REPO}"
python3 - "${CASK}" "${VERSION}" "${SHA}" <<'PY'
import re
import sys

path, version, sha = sys.argv[1:]
s = open(path, encoding="utf-8").read()
s, n1 = re.subn(r'version "[^"]+"', f'version "{version}"', s, count=1)
s, n2 = re.subn(r'sha256 "[0-9a-f]+"', f'sha256 "{sha}"', s, count=1)
assert n1 == 1 and n2 == 1, "cask version/sha256 lines not found"
open(path, "w", encoding="utf-8").write(s)
PY
(
  cd "${TMP_DIR}/tap"
  git -c user.name="${GH_USER}" -c user.email="${GH_USER}@users.noreply.github.com" commit -q -am "${APP_ID} ${VERSION}"
  git push -q origin main
)
echo "tap updated: ${TAP_REPO} Casks/${APP_ID}.rb -> ${VERSION}"

echo "released ${APP_NAME} ${VERSION}: ${RELEASE_URL}"

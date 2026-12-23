# Releasing

One release process for the Lightfast apps. Keepers and Shrinkers share it; Glimmers follows the same rules.

## Rules

- **SemVer `X.Y.Z`, tags `vX.Y.Z`.** Each app versions independently.
- **One version source:** `scripts/build_swift_app.sh` stamps both
  `CFBundleVersion` and `CFBundleShortVersionString`. Bump both there; the tag,
  release title, asset name, SHA and Homebrew cask follow it. Never type the
  version anywhere else.
- **Release notes are written before the tag** in `docs/releases/<version>.md`
  (copy `docs/releases/TEMPLATE.md`): a `# <App> <version> — <summary>` title
  line with a short intro, then `## What's new in <version>`.
- **CHANGELOG.md gets a dated entry** for the same version in the release-prep
  commit.
- **Homebrew lives in the shared tap** `anthony-rm/lightfast`
  (`Casks/keepers.rb`, `Casks/shrinkers.rb`). Never hand-bump casks —
  `scripts/release.sh` updates version and SHA-256 from the built asset.
- **Release from clean, pushed `main`** with no existing tag or release.

## Steps

1. Bump both strings in `scripts/build_swift_app.sh` to `X.Y.Z`.
2. Write `docs/releases/X.Y.Z.md` and add the dated `CHANGELOG.md` section.
3. Run `./scripts/verify_swift.sh`, commit and push to `main`; wait for CI.
4. Preview:

   ```bash
   ./scripts/release.sh X.Y.Z --dry-run
   ```

   Builds and hashes the asset and prints the composed release notes; no tags,
   uploads or tap changes.

5. Publish:

   ```bash
   ./scripts/release.sh X.Y.Z
   ```

   Runs verify, builds the universal app, zips and hashes it, creates and pushes
   the annotated tag, creates the GitHub release with the standard Download /
   Install / Build-from-source sections around your notes, uploads the zip, and
   commits the new version + SHA-256 to `Casks/<app>.rb` in the Lightfast tap.

6. Confirm the release page and the tap commit; on a Mac with the tap:
   `brew update && brew upgrade --cask keepers` (or `shrinkers`).

## Requirements

- macOS with the Swift toolchain and Python 3 (system Python is fine).
- Shrinkers release builds need the macOS 27 SDK (same requirement as
  `scripts/build_swift_app.sh`).
- GitHub credentials in the git credential helper (osxkeychain) for the repo
  owner, with `repo` scope. The script reads them with `git credential fill`
  and never prints or stores them.

## If a run fails

- Before the tag is pushed (verify, build, dirty tree, version mismatch): fix
  and run again.
- After the tag is pushed but before the release exists: remove the tag
  (`git push origin :refs/tags/vX.Y.Z && git tag -d vX.Y.Z`) and run again.
- If the release was created but asset upload or the tap bump failed: either
  finish those two steps by hand (asset upload to the release; cask version +
  SHA-256 commit in `anthony-rm/homebrew-lightfast`), or delete the release and
  tag and run the script again.

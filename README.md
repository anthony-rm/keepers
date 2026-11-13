# Keepers

A native macOS app for triaging near-duplicate photos in your Apple Photos
library. Keepers groups photos likely taken of the same thing, shows each
group in a review window, and — only on explicit commit — asks Photos itself
to move the non-kept items to Recently Deleted (30-day recovery). The app
never writes to the library; Photos is the only component that modifies it.

## How it works

1. **Open** — one button requests PhotoKit access and scans immediately. A
   later launch with access already granted goes straight to the scan.
2. **Scan** — assets are enumerated via PhotoKit and clustered by a
   time-window engine (tight then loose passes), with GPS, dimensions, burst
   linkage and Vision feature-print similarity as corroborating signals.
   Optional extra pass: time-free clustering of leftover screenshots.
3. **Review** — a chronological stream of group cards, newest first. Tap a
   photo to mark it for deletion; kept is the default. Fullscreen compare,
   keyboard flow (Space marks, arrows step, Enter finishes a group), Cmd+Z
   undo, ⌥⌘N jumps to the next unfinished group.
4. **Commit** — one button, no confirmation step. Before anything is
   deleted, every marked asset's favorite/edited/hidden state is re-read
   live; anything unanswered or newly protected blocks the whole batch
   (fail-closed, no partial deletes). The commit lands in Recently Deleted
   via `PHAssetChangeRequest.deleteAssets`, and every attempt is appended to
   `DeletionLog.json`.

Protection rules you can rely on: favorites, edited photos, hidden photos
and videos are never deleted without an explicit per-photo unlock; a group
can never be deleted in full; the plan is recomputed from the marks every
time the UI reports anything, so the button never promises a deletion the
plan would refuse.

## Build

Requirements: macOS 13+, Xcode Command Line Tools (no Xcode app, no Apple
Developer account — the app is ad-hoc signed by the build script).

```bash
./scripts/verify_swift.sh               # module boundaries + build + tests
./scripts/build_swift_app.sh            # dist/Keepers.app, ad-hoc signed
./scripts/build_swift_app.sh --launch   # build + smoke-launch
```

The build script *is* the distribution format: it produces a self-contained
`.app`. There is no DMG, no notarization, no Developer ID — permanently, by
decision. To share it, recipients build it themselves from this repo.

## Architecture

Three SwiftPM targets, boundaries enforced by `scripts/verify_swift.sh`:

- **`Sources/KeepersCore`** — pure Foundation. `AssetSnapshot`, the grouping
  engine, the deletion-plan model with its violation codes and revert rules,
  `LiveStateChecker` + `Committer`, `SessionStore` (fingerprint + PhotoKit
  change tokens), and `KeepersFlow` — the whole UI state machine as one
  testable `ObservableObject`. Imports nothing but Foundation, so every part
  is unit-testable without a photo library; the fake-loader suite covers the
  real flow, not a copy of it.
- **`Sources/KeepersPhotoKit`** — the only code that imports Photos: the
  `LibraryLoader`/`LibraryAccess`/`LibraryChangeTokens` adapter, AppKit
  thumbnail store, Vision feature-print comparer, persistent change-token
  gate.
- **`Sources/KeepersApp`** — thin SwiftUI shell: onboarding, scan, review
  stream, fullscreen compare, commit/outcome. Renders what the plan says,
  never what the marks wish.

Data lives in `~/Library/Application Support/Keepers/` (`session.json`,
`DeletionLog.json`).

## Reference engine

`reference-engine/` holds the original Python implementation of the grouping
and deletion-plan logic. It is not an app anymore — the Swift app is the
product — but it is the parity reference: `GoldenGroupingTests` asserts the
Swift engine reproduces its grouping exactly on a real-library fixture.

```bash
cd reference-engine
env -u PYTHONPATH .venv/bin/python -m pytest

# regenerate the golden fixture after running a real scan:
env -u PYTHONPATH .venv/bin/python ../scripts/export_golden_grouping.py
```

The golden fixture (`Tests/Fixtures/golden-grouping.json`) contains real
asset identifiers, dates and GPS coordinates from the author's library — it
is gitignored on purpose; regenerate it locally.

## Repo layout

```
Package.swift, Sources/, Tests/    the app (Swift)
reference-engine/                  Python parity reference + its tests
scripts/                           verify / build / parity-export tooling
docs/                              UX intent, specs, benchmarks
tasks/swift-rewrite/               the rewrite's plan, evidence, task log
```

## Status

Feature-complete for the system photo library. Known limitation: PhotoKit
targets the system library only — triaging a secondary `.photoslibrary` is
out of scope.

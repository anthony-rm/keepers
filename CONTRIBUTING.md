# Contributing to Keepers

Thanks for wanting to help. Keepers is free, open source, and intentionally small.

## Ground rules

1. **Never write to the Photos library directly.** Deletion only ever goes through Photos (`PHAssetChangeRequest.deleteAssets`), and only after a fail-closed live re-check.
2. **Run the verifier before opening a PR:** `./scripts/verify_swift.sh` (module boundaries + build + tests). CI runs the same script.
3. **Module boundaries are real:** `KeepersCore` imports only Foundation; only `KeepersPhotoKit` may import Photos/AppKit. `verify_swift.sh` enforces this.
4. **Keep the UX contract:** the UI shows no technical metadata (counts, dates, places, confidence, bytes), controls are words and rails, kept is the default, and there is no automatic keeper ranking. See `docs/intent/keepers-ux.md`.
5. **Grouping is deterministic:** sort before assigning ids; never let dictionary iteration order change cluster or group ordering.
6. **No tracking, no accounts, no network calls** in the app.

## Development setup

```bash
git clone https://github.com/anthony-rm/keepers.git
cd keepers
./scripts/verify_swift.sh
./scripts/build_swift_app.sh --launch
```

Requirements: macOS 13+, Xcode Command Line Tools. Tests use Swift Testing (not XCTest) because the CLT ships no XCTest.

The app has a built-in demo library so you can work on UI without sharing or touching real photos:

```bash
dist/Keepers.app/Contents/MacOS/Keepers --demo
dist/Keepers.app/Contents/MacOS/Keepers --demo --demo-marked
dist/Keepers.app/Contents/MacOS/Keepers --demo --demo-preview
dist/Keepers.app/Contents/MacOS/Keepers --demo --demo-onboarding
dist/Keepers.app/Contents/MacOS/Keepers --demo --demo-stress   # 400 groups for scroll checks
```

Add `--no-focus --offscreen` to park the demo window for background captures without activating the app. None of these flags read your photo library.

## Where things live

- `Sources/KeepersCore` — pure Foundation: `AssetSnapshot`, grouping engine, plan/violations, `LiveStateChecker` + `Committer`, `SessionStore`, `KeepersFlow` (the whole UI state machine) and `Palette`. Most changes start with a test here (`Tests/KeepersCoreTests`).
- `Sources/KeepersPhotoKit` — the only Photos/AppKit code: library adapter, thumbnail store, Vision `FeaturePrintComparer`, aHash prefilter, change-token observer, library-opener verifier.
- `Sources/KeepersApp` — SwiftUI shell: onboarding, scan, review, preview, sheets, menu commands, `KeyDownBridge`, VoiceOver, `--demo` mode, translations (`Resources/*.lproj`).
- `Sources/KeepersCalibrate` — dev tool, not shipped: measures real feature-print distances over a library so grouping thresholds stay data-driven.

## Pull requests

- One logical change per PR; include a test when behavior changes.
- If UI changes, mention before/after behavior and attach a screenshot or short recording if useful.
- For translations, edit the matching `Sources/KeepersApp/Resources/<lang>.lproj/Localizable.strings` and run `./scripts/build_swift_app.sh` (the build copies `.lproj` folders into the app bundle). Every locale must define exactly the same keys; `verify_swift.sh` fails on drift.
- A new language is one new `<lang>.lproj/Localizable.strings` with the same keys as the existing five (English is the fallback and has no folder).

### VoiceOver and tooltips

SwiftUI localizes string **literals** automatically, but spoken labels, hints and tooltips built in Swift (ternaries, helper functions, `String` variables) are not looked up. Wrap those in `localized(...)` and add the key to every locale — the English key doubles as the base string. After UI changes, check the spoken tree if you can (Accessibility Inspector, or the demo window under VoiceOver): every tile and button should speak the UI's language and only offer actions that apply to that photo.

## Calibrating grouping thresholds

`KeepersCalibrate` groups a real library read-only, measures Vision distances for every pair inside every candidate group, and reports what the review surface would show at each sensitivity stop:

```bash
swift build -c release --product KeepersCalibrate
./.build/release/KeepersCalibrate
./.build/release/KeepersCalibrate --sample /tmp/keepers-samples   # contact sheets of high/medium groups
```

The `--sample` sheets let you eyeball what "Certain matches only" keeps (high) and hides (medium). The tool never deletes anything; it asks for photo access once because it is a separate executable.

## Ideas and bugs

Open an issue with:

- macOS version and whether you're on the built `dist/Keepers.app` or `--demo`.
- Steps to reproduce, expected, actual.
- Screenshots/screen recordings if visual.

## License

By contributing, you agree your contributions are licensed under the MIT License.

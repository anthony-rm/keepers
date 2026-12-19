# Contributing to Keepers

Thanks for wanting to help. Keepers is free, open source, and intentionally small.

## Ground rules

1. **Never write to the Photos library directly.** Deletion only ever goes through Photos (`PHAssetChangeRequest.deleteAssets`), and only after a fail-closed live re-check.
2. **Run the verifier before opening a PR:** `./scripts/verify_swift.sh` (module boundaries + build + tests). CI runs the same script.
3. **Module boundaries are real:** `KeepersCore` imports only Foundation; only `KeepersPhotoKit` may import Photos/AppKit. `verify_swift.sh` enforces this.
4. **Keep the UX contract:** the UI shows no technical metadata (counts, dates, places, confidence, bytes), controls are words and rails, kept is the default, and there is no automatic keeper ranking. See `docs/intent/keepers-ux.md`.
5. **Parity matters:** if you touch grouping, regenerate the golden fixture locally and make the parity test pass. Never commit `Tests/Fixtures/golden-grouping.json` or any real library data.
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
dist/Keepers.app/Contents/MacOS/Keepers --demo --demo-marked
```

`--demo-onboarding`, `--demo-compare`, and `--demo-marked` make repeatable manual checks and screenshots possible.

## Pull requests

- One logical change per PR; include a test when behavior changes.
- If UI changes, mention before/after behavior and attach a screenshot or short recording if useful.
- For translations, edit the matching `Sources/KeepersApp/Resources/<lang>.lproj/Localizable.strings` and run `./scripts/build_swift_app.sh` (the build copies `.lproj` folders into the app bundle).

## Ideas and bugs

Open an issue with:

- macOS version and whether you're on the built `dist/Keepers.app` or `--demo`.
- Steps to reproduce, expected, actual.
- Screenshots/screen recordings if visual.

## License

By contributing, you agree your contributions are licensed under the MIT License.

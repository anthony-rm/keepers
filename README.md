# Keepers

**The photo deduper that would rather refuse than delete the wrong photo.**

Keepers is a free, open-source macOS app for clearing near-duplicate photos out of your Apple Photos library. It gathers the shots that look alike, shows you each group, and lets *you* decide what stays. When you commit, Photos itself moves the marked photos to Recently Deleted — recoverable for 30 days. Keepers never touches the library directly.

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-orange)
![License: MIT](https://img.shields.io/badge/License-MIT-green)
![Tests: 189](https://img.shields.io/badge/tests-189%20passing-brightgreen)

<img src="docs/assets/keepers-review.png" width="860" alt="Keepers review window: groups of look-alike photos, two marked for deletion">

## Why Keepers?

Your library is full of photos that are almost the same: three frames of the same sunset, a Live Photo plus a still, screenshots you saved twice, a photo and its edited cousin. Apple's built-in Duplicates album finds exact copies. Bulk duplicate cleaners ask you to trust a black box with delete access. Neither feels great when it's your memories on the line.

Keepers takes the opposite stance:

- **You decide. Nothing is ever auto-ranked or auto-kept.** Kept is the default; tapping a photo marks it for deletion.
- **Fail-closed commit.** Before a single photo moves, Keepers re-reads every marked asset's favorite / edited / hidden state. Anything unanswered or newly protected blocks the *entire* batch. No partial deletes, ever.
- **Photos does the deleting.** Keepers only asks `PHAssetChangeRequest.deleteAssets` to run inside Photos. Marked photos land in Recently Deleted with 30-day recovery. Keepers never writes to the photo library.
- **Protected by default.** Favorites, edited photos, hidden photos, and videos require an explicit second unlock per photo. A whole group can never be deleted at once.
- **Private by design.** No accounts, no network code, no telemetry, no ads. Your photos never leave your Mac.
- **Free and open source, forever.** MIT licensed. Read every line, build it yourself, fork it, send a pull request.

## A look inside

<table>
<tr>
<td width="50%"><img src="docs/assets/keepers-onboarding.png" alt="Onboarding: a sample group teaches tap-to-mark"></td>
<td width="50%"><img src="docs/assets/keepers-compare.png" alt="Compare window: photos side by side with Flicker, Burst Only, and linking"></td>
</tr>
<tr>
<td align="center"><em>Try the sample group before opening your library</em></td>
<td align="center"><em>Compare up close — flicker between two takes, or scope to the burst</em></td>
</tr>
</table>

*(Screenshots are captured from the built-in demo library using `--demo`; no personal photos are involved.)*

## What it does

**Find the near-duplicates**

- Time-anchored grouping with a Strict ↔ Loose sensitivity slider and optional GPS, dimensions, burst-linkage and Apple Vision feature-print signals.
- Opt-in passes for **screenshots** and **look-alike copies** saved weeks apart, with a fast aHash prefilter so large libraries stay quick.
- **Staged scanning:** time-clustered groups appear first while the deeper passes keep checking in the background.
- Order groups Newest, Oldest, Largest, or Shuffled; finish a group to sink it; “Unfinished only” hides groups where everything is marked.

**Review at your speed**

- Tap to mark for deletion — or use the keyboard: Space, arrows, Return, `⌘K` keep-only-this, `⇧⌘↩` finish, `⌥⌘N` next unfinished, `⌘Z` / `⇧⌘Z` undo/redo, `⌘R` rescan, `⌘=` / `⌘−` resize, `⌘⌫` commit.
- **Compare window:** the whole group or just the burst, with linked zoom/pan, force-press 100% peek, and **Flicker** to cross-fade two takes over each other. Press `1`–`9` to keep only that member.
- **Zoomable stream:** pinch, swipe between groups, hover lift, spring transitions, and Force Touch haptics — all gated by Reduce Motion where it should be.
- **Move History:** every commit is appended to `DeletionLog.json` and readable in-app under File › Move History, including what was left in place and why.

**Commit with a safety net**

- One button (or `⌘⌫`), no scary modal, because the plan is recomputed from your marks every time the UI reports anything. The review stream stays in place and reports the outcome in one quiet status line.
- Live re-check is mandatory at commit time; anything protected now stops the whole batch.
- **Open another library** from File › Open Library… Keepers asks Photos to switch, verifies PhotoKit is serving that library, and refuses to scan or delete if it can't confirm. It will never touch the wrong library.
- Light/dark mode, VoiceOver announcements, accessible labels, trackpad gestures, and six languages: English, Deutsch, Español, Français, 日本語, 简体中文.

## Install

**Requirements:** macOS 13 Ventura or later, and the Xcode Command Line Tools (`xcode-select --install`). No Xcode app needed, no Apple Developer account, no payment.

```bash
git clone https://github.com/anthony-rm/keepers.git
cd keepers
./scripts/build_swift_app.sh --launch
```

That builds `dist/Keepers.app` and opens it. The app is ad-hoc signed by the script — the script *is* the distribution format; there is no DMG, notarization, or Developer ID by design. Share the repo, not the binary.

On first launch, give Keepers access to your photo library when macOS asks. Keepers reads through PhotoKit; Photos performs any deletion. If something feels wrong, marked photos are in **Recently Deleted** in Photos for 30 days.

Want to see it without touching your library?

```bash
dist/Keepers.app/Contents/MacOS/Keepers --demo
```

`--demo` runs a generated in-memory library; `--demo-onboarding`, `--demo-marked`, and `--demo-compare` are available for screenshots and manual checks.

## Build, test, verify

```bash
./scripts/verify_swift.sh               # module boundaries + build + full test suite
./scripts/build_swift_app.sh            # dist/Keepers.app, ad-hoc signed
./scripts/build_swift_app.sh --launch   # build + smoke-launch
```

The test suite runs with Swift Testing on the Command Line Tools (189 tests, 17 suites) and covers grouping, plan rules, the fail-closed committer, session persistence, review-stream behavior, keyboard/compare flows, localization-safe strings, and the Python parity fixture when present. CI runs the same verify script and builds the app on macOS.

## How it's built

Three SwiftPM targets with boundaries enforced by `scripts/verify_swift.sh`:

- **`Sources/KeepersCore`** — pure Foundation. `AssetSnapshot`, the grouping engine, the deletion-plan model with its violation codes and revert rules, `LiveStateChecker` + `Committer`, `SessionStore` (fingerprint + PhotoKit change tokens), localization helper, and `KeepersFlow` — the entire UI state machine as one testable `ObservableObject`. Every rule in this list is unit-tested without a photo library.
- **`Sources/KeepersPhotoKit`** — the only code that imports Photos: the `LibraryLoader` / `LibraryAccess` / `LibraryChangeTokens` adapter, AppKit thumbnail store, Vision `FeaturePrint` comparer, aHash prefilter, persistent change-token observer, and the library-opener verifier (read-only SQLite check of `ZASSET` UUIDs so Keepers can prove PhotoKit switched libraries before anyone deletes anything).
- **`Sources/KeepersApp`** — the SwiftUI shell: onboarding, scan, review stream, fullscreen compare, zoomable photo views, move history, keyboard bridge, VoiceOver/haptics, localized resources, and the `--demo` library.

Data lives in `~/Library/Application Support/Keepers/` (`session.json`, `DeletionLog.json`). Nothing is uploaded anywhere. The reference Python engine lives in `reference-engine/` and keeps the Swift grouping engine honest via a golden parity test; the fixture is gitignored because it contains real library data — regenerate it locally with `scripts/export_golden_grouping.py`.

More reading: [UX intent](docs/intent/keepers-ux.md), [review stream changes](docs/intent/review-stream-changes.md), [specs](docs/specs/keepers-ux-polish.md), [benchmarks](docs/benchmarks.md), [rewrite plan and task log](tasks/swift-rewrite/plan.md).

## Contributing

Keepers is a small, friendly project and contributions are very welcome — code, translations, bug reports, screenshots, docs, or just trying it on your library and telling us what felt awkward.

Good first contributions:

- **Translations:** add or improve a `Sources/KeepersApp/Resources/*.lproj/Localizable.strings` file.
- **Bug reports:** tell us macOS version, what you expected, what happened, and (if possible) the demo-mode reproduction.
- **UX polish:** compare interactions, keyboard flow, accessibility, empty states.
- **Tests:** grouping edge cases, new protection rules, session migration.

Before opening a PR, run `./scripts/verify_swift.sh` and keep module boundaries intact (`KeepersCore` imports only Foundation; only `KeepersPhotoKit` imports Photos/AppKit). Read [CONTRIBUTING.md](CONTRIBUTING.md) for the house rules, then open an issue or a pull request. If you have a big idea, start a discussion/issue first so we can shape it together.

If Keepers saved you some storage — or some stress — a star, a kind word, or a pull request goes a long way. Tell a friend who hoards photos.

## License

[MIT](LICENSE) © 2026 the Keepers authors.

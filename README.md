# Keepers

**The photo deduper that would rather refuse than delete the wrong photo.**

Keepers is a free, open-source macOS app for clearing near-duplicate photos out of your Apple Photos library. It gathers the shots that look alike, shows you each group, and lets *you* decide what stays. When you commit, Photos itself moves the marked photos to Recently Deleted — recoverable for 30 days. Keepers never touches the library directly.

Part of [Lightfast](https://github.com/anthony-rm/lightfast) — Keepers · [Shrinkers](https://github.com/anthony-rm/shrinkers) · Glimmers (soon).

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-orange)
![License: MIT](https://img.shields.io/badge/License-MIT-green)
![Tests: 310](https://img.shields.io/badge/tests-310%20passing-brightgreen)

<img src="docs/assets/keepers-demo.gif" width="860" alt="Keepers demo: review groups of look-alike photos, mark a duplicate for deletion, open the full-window preview">

## Why Keepers?

Your library is full of photos that are almost the same: three frames of the same sunset, a Live Photo plus a still, screenshots you saved twice, a photo and its edited cousin. Apple's built-in Duplicates album finds exact copies. Bulk duplicate cleaners ask you to trust a black box with delete access. Neither feels great when it's your memories on the line.

Keepers takes the opposite stance — local, fail-closed, and under your control.

## Straight answers

- **Does Keepers delete my photos?** No. Keepers asks Photos to move the marked photos to Recently Deleted; they stay recoverable for 30 days. Keepers never writes to the library on its own, and one protected or unverified marked photo stops the whole batch.
- **What does Before You Move show?** File › Before You Move… (or the review-bar button once something is marked) is a read-only summary of the plan: photos moving, groups touched, photos staying, protected photos left in place, groups hidden by Leave Alone, and the space the marked photos occupy when Photos reports it. It never commits; the Move button stays the only action.
- **Why are these photos grouped?** A group's Why button opens a side-by-side inspector with the match kind, confidence in words, the signals behind it, and each photo's capture date, dimensions, reported size and protection words. Clicking a card toggles its mark. Nothing is added to the review stream itself.
- **Does Keepers touch my videos?** No. Videos are left out of Keepers entirely: they are never scanned, compared, or shown. Only still photos are reviewed; Live Photos stay as single still photos.
- **What does Leave Alone do?** In Parameters, protect photos in user albums — either any album you created or specific ones you name — or add quiet date ranges for a hard stretch of life. Groups containing a protected photo drop out of review and the savings estimate; the same rules are re-checked live at commit. Unlike the per-photo unlock for favorites, edited and hidden photos, a Leave Alone rule cannot be overridden.
- **Is “Certain matches only” safe?** It is a view filter. It narrows the stream to high-confidence groups, leaves grouping and marks untouched, and never changes the plan.

## Principles

- **You decide.** Nothing is ever auto-ranked or auto-kept. Kept is the default; tapping a photo marks it for deletion.
- **Fail-closed commit.** Before a single photo moves, Keepers re-reads every marked asset's favorite / edited / hidden state. Anything unanswered or newly protected blocks the *entire* batch. No partial deletes, ever.
- **Photos does the deleting.** Keepers only asks `PHAssetChangeRequest.deleteAssets` to run inside Photos. Marked photos land in Recently Deleted with 30-day recovery. Keepers never writes to the photo library.
- **Protected by default.** Favorites, edited photos, and hidden photos require an explicit second unlock per photo. Group actions never unlock a protected photo on their own, and the whole batch stays fail-closed. A separate **Leave Alone** rule set can protect photos in albums or quiet date ranges; those rules are never overridable per photo.
- **Private by design.** No accounts, no network code, no telemetry, no ads. Your photos never leave your Mac.
- **Free and open source, forever.** MIT licensed. Read every line, build it yourself, fork it, send a pull request.

## A look inside

<img src="docs/assets/keepers-onboarding.png" width="520" alt="Onboarding: a sample group teaches tap-to-mark">
<img src="docs/assets/keepers-preview.png" width="520" alt="Full-window photo preview with a quiet N of M counter">

*(Screenshots are captured from the built-in demo library using `--demo`; no personal photos are involved.)*

## What it does

**Find the near-duplicates**

- Time-anchored time windows with a Strict ↔ Loose sensitivity slider; the slider also sets how alike photos must look to share a group (Closer 0.35 → Wider 0.75 Vision print distance).
- **Still photos only.** Videos are excluded at the source: Keepers never scans, compares, or shows them, so a photo is never matched against a video. Live Photos stay as single still photos.
- **Likeness decides membership:** inside each time window a background Vision pass keeps only photos that resemble every other member (no bridging through half-matches, an unrelated frame between two duplicates does not break the pair). Rapid frames get a little slack, burst-linked photos always stay together, and Live Photos or iCloud-only photos attach only when within a few seconds.
- Span caps keep a continuous stroll (or a long loose window) from chaining into one endless group.
- Opt-in passes for **screenshots** and **look-alike copies** saved weeks apart, with a fast persistent aHash prefilter (hashes cached per photo and derived on a worker pool) so large libraries and sensitivity changes stay quick.
- **Staged scanning:** time-clustered groups appear first while the deeper passes keep checking in the background.
- **Calm progress with a time estimate:** every slow phase names what Keepers is doing — preparing your library, finding similar photos, measuring your photos, updating your matches — and, once measurement progress exists, roughly how long is left.
- **Derived feature prints are cached on disk per photo** (`FeaturePrints.plist`, keyed on the asset's modification date): relaunches, sensitivity changes and album changes reuse them in about a second, and after a library change only new or edited candidate photos are re-derived — unchanged vectors are revalidated, not recomputed. The first scan derives prints over a bounded worker pool (about 30 s for the 11k-asset reference library, down from ~2.5 minutes serially). The look-alike pass's aHash values are cached the same way (`PhotoHashes.plist`), so only new or edited photos are ever hashed again.
- Narrow the review to **one album** (or all albums), keep only **bursts**, finish a group to sink it, and hide finished groups with “Unfinished only” — all in the Parameters window.
- Order groups Newest, Oldest, Largest, or Shuffled in Parameters; the settled order and parameters are remembered across launches (Shuffled is fresh each press).

**Review at your speed**

- Tap to mark for deletion — or use the keyboard like a native macOS photo app: **Space** opens a smooth full-window preview, **← / →** move through photos of the same group, **↑ / ↓** jump to the first photo of another group, **Return** marks or unmarks the shown photo without closing the preview, **Esc** or **Space** closes it. `⌘,` opens Parameters, `⌘K` keep-only-this, `⇧⌘↩` finish, `⌥⌘N` next unfinished, `⌘Z` / `⇧⌘Z` undo/redo, `⌘R` rescan, `⌘=` / `⌘−` resize, `⌘I` opens Before You Move…, `⌘⌫` moves the marked photos.
- **Why and compare inspector:** every group card has a Why button, and the preview toolbar adds Why and Keep Only This. The inspector shows the match kind, confidence in words, the signals behind it, any protected members, and every photo side by side with capture date, dimensions, reported size and protection words. Clicking a card marks or keeps it; the stream itself stays words-only.
- **Parameters window (`⌘,`):** the review bar stays calm — only a Parameters button, a Before You Move… button while something is marked, and the Move button. Grouping (Strict … Loose), More matches (Include screenshots, Include copies), Review (Album, Order, Unfinished only, Bursts only, Certain matches only) and **Leave Alone** (protect photos in albums, or quiet date ranges) live there, plus an optional **Fine-tuning** section for power users: Likeness threshold, Time reach and Burst slack sit behind per-control enable toggles with numeric readouts, and **Reset to Defaults** puts everything back. Nothing in the window deletes anything; the commit button stays the only action that moves photos.
- **Photo preview:** one photo at a time over the review, with a smooth open/close animation, instant switches between photos in a group, and a fade between groups, zoom and pan (pinch, double-click, drag), force-press 100% peek, and a quiet "N of M" position. Click the photo to mark or keep; Return does the same without closing it.
- **Zoomable stream:** pinch, swipe between groups, hover lift, spring transitions, and Force Touch haptics — all gated by Reduce Motion where it should be.
- **Move History:** every commit is appended to `DeletionLog.json` and readable in-app under File › Move History, including what was left in place and why.

**Commit with a safety net**

- One **Move** button (or `⌘⌫`), no scary modal, because the plan is recomputed from your marks every time the UI reports anything. Before you press it, **Before You Move…** gives you the read-only summary; after, the review stream stays in place and reports the outcome in one quiet status line, with a one-click **Open Photos** link to Recently Deleted.
- **Progress panel** (File › Progress…): total photos moved and the space they freed, summed from the append-only deletion log — sizes are read before each photo moves, and photos without a reported size are disclosed rather than guessed.
- Live re-check is mandatory at commit time; anything protected now stops the whole batch.
- **Open another library** from File › Open Library… Keepers asks Photos to switch, verifies PhotoKit is serving that library, and refuses to scan or move photos if it can't confirm. It will never touch the wrong library.
- Light/dark mode, VoiceOver announcements, accessible labels, trackpad gestures, and six languages: English, Deutsch, Español, Français, 日本語, 简体中文.

## Known limitations

- **Ad-hoc signed, not notarized by Apple.** First launch needs System Settings → Privacy & Security → Open Anyway (or the `xattr` command in [Install](#install)).
- **Apple Photos libraries only.** Keepers scans one Apple Photos library and has no folder source; [Shrinkers](https://github.com/anthony-rm/shrinkers) is the folder-friendly one.
- **Still photos only.** Videos are left out entirely: never scanned, compared, or shown. Live Photos are reviewed as single still photos and are never hashed or measured.
- **All-or-nothing commits.** A protected or unverified marked photo stops the whole batch instead of deleting around it — deliberate, but one unexpected favorite blocks the commit until unmarked.
- **Not a photo editor or album manager.** It only marks photos for deletion and asks Photos to move them.
- **macOS 13 Ventura or later.** No iPhone, iPad or Windows version.

## Install

### Download the app (unsigned, ad-hoc signed)

[Download the latest release](https://github.com/anthony-rm/keepers/releases/latest) — a universal build for Apple Silicon and Intel, for macOS 13 Ventura or later.

Keepers is free and open source, and the downloadable build is **not notarized by Apple** (there is no paid Developer ID certificate). macOS Gatekeeper will therefore warn the first time you open it. Only download Keepers from this repository's Releases page.

1. Download `Keepers-<version>.zip` and unzip it.
2. Move `Keepers.app` to your Applications folder.
3. First launch:
   - **macOS 15 Sequoia or later:** double-click Keepers, dismiss the warning, then open **System Settings → Privacy & Security**, scroll to **Security**, click **Open Anyway**, authenticate, and click **Open Anyway** again.
   - **macOS 13–14:** Control-click (or right-click) `Keepers.app` → **Open** → **Open**.
   - **Terminal alternative** (removes or clears the download quarantine flag, works on all versions):

     ```bash
     xattr -dr com.apple.quarantine /Applications/Keepers.app
     open /Applications/Keepers.app
     ```

     If macOS says Keepers "is damaged and can't be opened", this is the quarantine flag talking — run the `xattr` command above, do not move the app to the Trash. Never disable Gatekeeper globally.
   - The release notes include the zip's SHA-256 checksum; verify your download with `shasum -a 256 Keepers-<version>.zip`.
4. On first launch, give Keepers access to your photo library when macOS asks. Keepers reads through PhotoKit; Photos performs any move. If something feels wrong, marked photos are in **Recently Deleted** in Photos for 30 days.

### Homebrew (tap)

```bash
brew tap anthony-rm/lightfast
brew trust --cask anthony-rm/lightfast/keepers
brew install --cask anthony-rm/lightfast/keepers
```

`brew trust` is Homebrew 7's trust step for third-party taps; on older Homebrew that doesn't have the command, skip it. `brew upgrade --cask keepers` (or `brew upgrade`) picks up new releases. The same first-launch Gatekeeper warning applies — the cask prints the Open Anyway step (or the `xattr` alternative) when it finishes installing.

### Build from source

**Requirements:** macOS 13 Ventura or later, and the Xcode Command Line Tools (`xcode-select --install`). No Xcode app needed, no Apple Developer account, no payment.

```bash
git clone https://github.com/anthony-rm/keepers.git
cd keepers
./scripts/build_swift_app.sh --launch
```

That builds a universal `dist/Keepers.app` (Apple Silicon + Intel) and opens it; the script ad-hoc signs it and needs no Apple Developer account.

Want to see it without touching your library?

```bash
dist/Keepers.app/Contents/MacOS/Keepers --demo
```

`--demo` runs a generated in-memory library; `--demo-onboarding`, `--demo-marked`, `--demo-preview`, and `--demo-stress` (400 generated groups for scroll checks) are available for screenshots and manual checks.

## Build, test, verify

```bash
./scripts/verify_swift.sh               # module boundaries + build + full test suite
./scripts/build_swift_app.sh            # dist/Keepers.app, ad-hoc signed
./scripts/build_swift_app.sh --launch   # build + smoke-launch
```

The test suite runs with Swift Testing on the Command Line Tools (310 tests, 36 suites) and covers grouping (time windows, span caps, content-first membership, burst slack, unmeasured attach rules), parameters and power overrides, scan progress and remaining-time text, plan rules, the fail-closed committer, group explanations and the certain-only filter, Before You Move totals and size loading, Leave Alone protections and their live commit re-check, session persistence, review-stream behavior, keyboard/preview flows, album scoping, the progress totals, library-change notice contracts, permission prompt timing, the persistent print cache, localization-safe strings, and optional UI-smoke paths. CI runs the same verify script and builds the app on macOS.

Releases follow [docs/RELEASING.md](docs/RELEASING.md): bump both version strings in `scripts/build_swift_app.sh`, add notes under `docs/releases/`, then run `./scripts/release.sh X.Y.Z` (or `--dry-run` to preview). It tags, publishes the GitHub release, and updates the Lightfast Homebrew tap.

## How it's built

Three SwiftPM targets with boundaries enforced by `scripts/verify_swift.sh`:

- **`Sources/KeepersCore`** — pure Foundation. `AssetSnapshot`, the grouping engine, the deletion-plan model with its violation codes and revert rules, `LiveStateChecker` + `Committer`, `SessionStore` (fingerprint + PhotoKit change tokens), localization helper, and `KeepersFlow` — the entire UI state machine as one testable `ObservableObject`. Every rule in this list is unit-tested without a photo library.
- **`Sources/KeepersPhotoKit`** — the only code that imports Photos: the `LibraryLoader` / `LibraryAccess` / `LibraryChangeTokens` adapter, AppKit thumbnail store, Vision `FeaturePrint` comparer, aHash prefilter, persistent change-token observer, and the library-opener verifier (read-only SQLite check of `ZASSET` UUIDs so Keepers can prove PhotoKit switched libraries before anyone deletes anything).
- **`Sources/KeepersApp`** — the SwiftUI shell: onboarding, scan, review stream, full-window photo preview, zoomable photo views, move history, keyboard bridge, VoiceOver/haptics, localized resources, and the `--demo` library.

Data lives in `~/Library/Application Support/Keepers/` (`session.json`, `DeletionLog.json`). Nothing is uploaded anywhere.

More reading: [UX intent](docs/intent/keepers-ux.md), [review stream changes](docs/intent/review-stream-changes.md), [UX polish spec](docs/specs/keepers-ux-polish.md), [review quality spec](docs/specs/keepers-review-quality.md), [accessibility pass](docs/specs/keepers-accessibility.md), [performance & memory](docs/specs/keepers-performance.md).

## Contributing

Keepers is a small, friendly project and contributions are very welcome — code, translations, bug reports, screenshots, docs, or just trying it on your library and telling us what felt awkward.

Good first contributions:

- **Translations:** add or improve a `Sources/KeepersApp/Resources/*.lproj/Localizable.strings` file.
- **Bug reports:** tell us macOS version, what you expected, what happened, and (if possible) the demo-mode reproduction.
- **UX polish:** preview interactions, keyboard flow, accessibility, empty states.
- **Tests:** grouping edge cases, new protection rules, session migration.

Before opening a PR, run `./scripts/verify_swift.sh` and keep module boundaries intact (`KeepersCore` imports only Foundation; only `KeepersPhotoKit` imports Photos/AppKit). Read [CONTRIBUTING.md](CONTRIBUTING.md) for the house rules, then open an issue or a pull request. If you have a big idea, start a discussion/issue first so we can shape it together.

If Keepers saved you some storage — or some stress — a star, a kind word, or a pull request goes a long way. Tell a friend who hoards photos.

## License

[MIT](LICENSE) © 2026 the Keepers authors.

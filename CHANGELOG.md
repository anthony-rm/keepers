# Changelog

Notable changes to Keepers, newest first. Versions are SemVer; every release also has notes on GitHub Releases.

## [0.10.0] - 2027-01-01

### Added

- "Already seen" is now earned by study, not by scrolling past: a group gets the green ring once its card has rested substantially on screen (at least 60% of the card) for 2 seconds with the app active, or at once after any deliberate interaction (mark/unmark, unlock, keep-only, keep-all, clear marks, preview, Why, Finish). Quick flicks never count; every scroll or layout change resets the dwell clocks, and preview/inspector/Parameters/Before You Move/Move History pause them.
- Seen and finished are separate states. The Finish/Unfinish button and "Unfinished only" follow the explicit finish; a seen-only group still offers Finish, and undoing Finish keeps the seen memory. Explicit Unfinish forgets the seen group.
- Already-seen memory is durable: `session.json` stores per-group snapshots of exact members and each photo's content revision (edited flag, pixel dimensions, capture date). Seen groups survive relaunches, rescans, and unrelated library changes (marks stay fail-closed), are never re-proposed, and return only when a group's membership changes, a member photo changes, or the user un-finishes it. Legacy sessions migrate automatically.

### Changed

- Smooth scrolling through large streams: prefetch waits until the scroll settles (1 group above, 3 below); card geometry is derived from the masonry schedule through AppKit instead of per-card `GeometryReader` preferences; seen-memory flushes and publishes only 300 ms after scrolling stops; PhotoKit loads cancel immediately on drop; image decoding uses a FIFO queue (2 concurrent loads while scrolling, 4 at rest); tiles and cards are `Equatable` snapshots that no longer observe the whole model; the image store evicts in O(1) with a token FIFO; the custom scrollbar ignores sub-pixel wobble. Grouping thresholds and safety rules are unchanged.
- Tests: 320 tests in 36 suites, including dwell/quick-scroll/sliver rules, interaction-to-seen, durable seen memory across library changes and member edits, finish/undo separation, and image-load cancellation.

## [0.9.0] - 2027-01-01

### Changed

- Review state is cached behind revision counters: `visibleGroups`, the hidden/reviewable group sets, the masonry columns and the session fingerprint no longer recompute on every mark tap, and tile focus finds its group through an identifier index.
- Review and preview images live in one bounded store (192 MB / 400 entries), with weak slots seeded from the store and a full release under system memory pressure. PhotoKit measurement frames keep a smaller dedicated cache for the hash pass; stream and preview images are no longer cached twice.
- The full-window preview requests 900 points from PhotoKit instead of 700 × display scale, and prefetches only the shown photo and its neighbours.
- Loading the Vision print cache runs off the main actor; the thumbnail coordinator's generation bookkeeping is bounded and cleaned up on completion/eviction.

### Added

- `DerivedCacheTests` covering cache hits on mark taps and invalidation on filters, ordering, finish/undo, protections and fingerprint reads.

## [0.8.0] - 2027-01-01

### Fixed

- VoiceOver and tooltips are localized again: spoken labels, hints and tooltips composed in Swift (tiles, group card, preview, inspector tiles, onboarding sample, restore banner, empty state, parameter overrides) now use the translation tables, and the Favorite / Edited / Hidden pills are translated on the review tiles and preview.
- Photo tiles no longer announce an “Allow deletion” action unless the photo is protected and not yet unlocked.
- 30 keys missing from all five locales (Finish/Unfinish group labels and tooltips, Stop scanning, group label, commit tooltip, Parameters grouping and order labels, iCloud/retry placeholders, spoken tile sentences) are now translated; each locale has 380 keys.

### Changed

- Contributor docs: CONTRIBUTING maps the targets, lists the demo flags, explains the VoiceOver/tooltip localization rule and the KeepersCalibrate workflow with `--sample`; README links the new accessibility pass spec.

## [0.7.0] - 2027-01-01

### Added

- Photo-palette tint on Keepers' glass chrome: the review's bottom bar, status and blocker pills, progress and commit cards, banners, and the preview's top bar and labels take a restrained 0.18-opacity wash from the photo in view, cross-fading with the backdrop and going instant under Reduce Motion. Photos without a chromatic palette leave the chrome neutral.
- KeepersCalibrate reports the content-pass result per grouping stop by kind and confidence — what the review actually shows and what “Certain matches only” keeps — and `--sample <dir>` writes contact sheets of evenly spaced high- and medium-confidence groups for eyeballing the filter on real photos.

### Changed

- Thresholds re-validated on an 11,036-photo library: the Normal stop resolves to 1,587 groups (3,669 photos), 1,058 of them (2,524 photos) high-confidence, and sampled high-confidence groups were near-duplicates while sampled medium groups were related scenes the filter hides. No threshold changed.

## [0.6.0] - 2027-01-01

### Added

- `--demo-stress`: 400 generated groups (1,600 photos) in demo mode to exercise scrolling and review on a large stream.
- Lightfast design tokens (`DesignSystem.swift`): radii 8/12/16/22/28, spacing, control sizes and the shared spring vocabulary now drive Keepers chrome; existing one-off radii across the app are normalized onto the scale.
- Ambient photo-palette wash behind the review: the focused, previewed or first visible photo's palette (extracted in pure Core from a 32×32 downsample of the cached thumbnail) tints two radial washes capped at 0.16/0.12 opacity, in light and dark mode, with Reduce Motion respected.
- Motion: the review columns rise into place on first paint with a short per-column stagger, the preview opens from a deeper zoom, and the preview backdrop takes the same capped palette wash; every animation is instant under Reduce Motion.
- Demo capture flags `--no-focus` and `--offscreen` park the demo window for background README captures; the English onboarding, review and preview screenshots were recaptured at the new look.
- Tests for the scan engine at scale: a checkpoint-resume test derives prints with an injected vector provider, interrupts the pass after four photos, and proves the next run reuses the saved prints and measures only the rest; a 50,000-photo grouping test proves time windows do not chain across 12,500 generated bursts.

### Fixed

- `verify_swift.sh` reported only the last test target's summary; it now totals every target (310 tests in 36 suites).

## [0.5.2] - 2026-12-31

### Fixed

- Review list jammed after a fast mouse-wheel overscroll past the top or bottom: a free-spinning wheel that never sends its ended phase left the scroll view parked out of bounds with later wheel events barely moving it. Once the overscroll goes quiet out of bounds, the scroll controller snaps it back into its resting range the way a scroll bar drag does; an active elastic bounce keeps resetting the wait and is left alone.

## [0.5.1] - 2026-12-26

### Fixed

- The background measuring pass no longer looks like a stuck app: while it runs the Move button says “Measuring photos…” and the review bar explains “Measuring your photos — Move unlocks when this finishes.” with a Stop control beside it; the floating status card is compact with a centered spinner and readable text, and a settings-triggered regroup gets the same explanation.
- The measuring pass can always finish: an image request PhotoKit never completes now times out or is withdrawn on Stop/cancel, Stop stops deriving between photos and cancels pending requests, and measured feature prints are saved every few seconds so a quit or crash mid-pass resumes on the next launch instead of starting over.

## [0.5.0] - 2026-12-26

### Added

- Why This Group / compare inspector: a group's Why button opens a sheet with the match kind, confidence in words, the signals behind the match, protected members, and every photo side by side with capture date, dimensions, reported size and protection words. Cards toggle their mark in place; the review stream stays words-only.
- Before You Move… (File menu, the review bar while something is marked, or ⌘I): a read-only summary of photos moving, groups touched, photos staying, protected photos left in place, groups left alone, and the space the marked photos occupy when Photos reports it.
- Leave Alone rules in Parameters: protect photos in any album or named albums, and add quiet date ranges. Groups containing a protected photo drop out of review and savings; the rules are re-checked live at commit and cannot be overridden per photo.
- Parameters “Certain matches only” view filter for high-confidence groups.
- Group cards show a Keep All action when any photo in the group is marked; the preview toolbar adds Why and Keep Only This.
- Lightfast suite identity: the About panel credits Lightfast, and Help has a Lightfast menu linking to Keepers, Shrinkers and the suite on GitHub.

### Changed

- The commit button and related copy say “Move N photos” instead of “Delete N photos”; Photos moves them to Recently Deleted, recoverable for 30 days.
- Videos are excluded from Keepers entirely: PhotoKit fetches still photos only, `AssetSnapshot` has no video flag, and review, inspector and protection paths no longer mention videos. Groups that existed only because of a video disappear after the grouping-cache version bump.
- README explains the safety flow, the new inspectors and Leave Alone in plain words.
- New app icon: three stacked photo prints with the kept print forward and a check seal on a blue squircle tile — part of the shared Lightfast icon family with Shrinkers.

### Fixed

- Launch re-scanned the whole library even when nothing had changed: Photos advances its persistent change token every ~15 seconds for its own iCloud bookkeeping rows, and the grouping cache treated any token movement as a full miss. The cache now reads the history at the asset level — bookkeeping-only churn keeps the cache, in-place asset updates are re-read and merged when the grouping fields still match, and only asset inserts/deletes or grouping-field changes force a rescan. Saved marks survive the same churn. Cache decoding and history checks run off the main thread.
- Review stream responsiveness: each photo's thumbnail state is observed only by the tile (or preview) showing it, so a thumbnail arriving no longer re-evaluates every visible tile; thumbnails show PhotoKit's quick first frame at once and swap in the sharp frame when it lands; PHAsset lookups are cached instead of a fetch per request, and each request queues one timer task instead of two.
- Marking a photo no longer re-hashes the whole analysis: the session fingerprint is memoized against its inputs (settings, groups, asset ids) instead of recomputed per mark, and session/cache writes use a single atomic write.
- Launch no longer re-scans because Photos updated a video: an in-place asset update for an asset the analysis does not contain (videos, photos outside the album scope) is ignored by the cache check; only cached photos are re-read and merged. Previously one syncing `.mov` forced the whole staged scan at launch.
- Onboarding no longer looks preselected at launch: the three sample tiles are no longer keyboard-focusable, so under Full Keyboard Access the first one no longer wears the system focus ring like a selection, and the onboarding waits for the access answer before painting its controls so a returning launch no longer shows (and fades out) a focused control on its way to the review.
- The keyboard focus ring no longer outlives its photo: a rescan or commit that drops the focused photo clears focus instead of keeping the cursor on a gone element, and bulk membership swaps (pass merge, rescan, commit) replace cards instantly instead of animating removed cards out with their blue ring still drawn.
- Scroll bar drag: the review stream now hides the native overlay scroller (its thumb was ~10 pt for a full library at the largest tile size) and uses a full-height custom scroll bar with a 44 pt minimum thumb; pressing anywhere in the track jumps there and dragging reaches the exact end.
- Reaching the last photos with full-height scroll bar clearance: the review stream is back to lazy per-card columns (no eager thumbnail chunks), the bottom bar overlays the scroll view instead of shrinking its safe area, and the content gets bottom clearance from the bar's AppKit-measured height (with a safe minimum) so the last cards always scroll clear above the bar.
- The Why This Group inspector lays its photo cards out in a vertical grid instead of a horizontal strip, so long groups can be scrolled to the last photo with a normal mouse wheel or trackpad gesture.

## [0.4.0] - 2026-12-23

### Added

- Parameters window (⌘,): grouping sensitivity, More matches, review scope (album, order, unfinished/bursts only) and optional power-user fine-tuning (likeness threshold, time reach, burst slack) with Reset to Defaults; it deletes nothing.
- Full-window photo preview over the review: click to mark or keep, zoom/pan, 100% peek, instant switches within a group and a fade between groups.
- Native macOS 26 Liquid Glass controls with pre-26 fallbacks; calm scan progress with a remaining-time estimate.
- Persistent aHash cache (`PhotoHashes.plist`) and batched fast-format hashing for fast cold look-alike passes.
- Balanced masonry review columns with stretched lone tiles and pinned column heights.

### Fixed

- Fully marked groups stay visible until commit; “Unfinished only” hides only groups explicitly finished with Finish.
- Preview transitions: no flicker or double exposure; instant within a group, sequential fade between groups.
- Thumbnail flicker during scroll (no more 4× oversized requests) and hover lift no longer twitches while scrolling.
- Lighter solid surfaces for stream cards and history rows keep scrolling smooth.

## [0.3.0] - 2026-12-21

### Added

- **Likeness decides membership:** inside each time window a background Vision pass keeps only photos that resemble every other member; burst-linked photos stay together, and videos, Live Photos or iCloud-only photos attach only within a few seconds.
- **Sensitivity affects likeness:** the Strict ↔ Loose slider also sets the Vision print distance (0.35 → 0.75).
- **Much faster rescans:** Vision feature prints are cached per photo on disk, keyed on modification date; unchanged libraries rescan in about a second, and the first scan derives prints over a bounded worker pool.
- **Calmer library-change notices:** echoes of the app's own commits are absorbed and the saved session token kept in step.
- Also since 0.2.0: album picker, Bursts only filter, Compare Motion and Overlay, File › Progress… totals, Open Photos after a move.
- Review bar fixes: labels stay on one line and controls wrap as whole elements when narrow (minimum width 720).

## [0.2.0] - 2026-12-19

### Added

- First public release: near-duplicate grouping (time windows, GPS, dimensions, burst linkage, Vision feature prints), opt-in screenshot and look-alike passes, and staged results.
- Fail-closed commit: live re-check of every marked asset; any protected or unverified marked photo stops the whole batch.
- Protection rules: favorites, edited photos, hidden photos and videos need an explicit per-photo unlock; a group can never be deleted in full.
- Human-decided review: keyboard flow, undo/redo, zoomable stream, Compare window with Flicker, Burst Only and linked zoom; Move History; Open Library.
- Native and private: SwiftUI, VoiceOver, Reduce Motion, haptics, light/dark mode, six languages; no accounts, telemetry or network code.
- MIT licensed.

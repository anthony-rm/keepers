# Keepers — performance and memory slice (2027-01-01)

Scope: make a mark tap cost the same on a 100k-photo library as on a demo,
stop the app from holding more pictures than one bounded cache allows, and cut
the preview's per-photo memory. No engine or safety behavior changed.

## Core (`KeepersFlow`)

- Derived review state is cached behind revision counters: `visibleGroups`,
  `reviewableGroups` and `ruleHiddenGroupKeys` recompute only when their
  inputs change (groups, assets, rule-protected identifiers, applied reviewed
  keys, finished keys or the display options) and return in O(1) otherwise.
  `visibleGroupsRevision` tells the view when the columns are stale.
- The session fingerprint memo keys on those revisions instead of rebuilding a
  `Set` of every identifier and comparing the group array on every mark tap.
- Tapping a tile finds its group through a lazily built identifier → index
  table instead of scanning every group's members.
- Loading the Vision print cache (`prepareForLibrary`, tens of MB of plist)
  runs on a detached task instead of the main actor; the scan re-checks its
  generation afterwards.
- Every mutation site of those inputs bumps its revision; `DerivedCacheTests`
  pins the invalidation paths (mark tap is a hit, filters/order/finish/undo/
  protections recompute) and the fingerprint memo across marks.

## Images in the app

- `ThumbnailStore` gained `useCache` and keeps a smaller measurement-only
  cache (128 MB) so the hash pass still reuses feature-print frames; the
  review stream and preview pass `useCache: false` and are owned solely by
  `ReviewImagesStore` — one bounded cache instead of two independent ones.
- `ReviewImagesStore` owns the image entries (LRU: 192 MB / 400 entries).
  Slots are weakly held and seeded from the entries, so unmounted tiles leave
  nothing behind while prefetched images stay available for the tile that
  mounts next. Eviction clears the slot and forgets the coordinator delivery.
  A system memory-pressure source (warning/critical) releases every held image
  and lets visible tiles re-request theirs.
- `ThumbnailCoordinator` uses a process-wide request counter instead of a
  per-key dictionary that grew forever; its bookkeeping is dropped when a
  request finishes or an image is evicted.
- Preview asks PhotoKit for 900 points (`DesignSize.previewImage`) instead of
  `700 × displayScale` (which asked for 4× the pixels on a 2× panel), and
  prefetches only the shown photo and its two neighbours instead of every
  member of the group.
- The review body caches its masonry columns and column heights
  (`ReviewLayoutMemo`) for one (visible revision, width, tile size) tuple, so
  a mark tap no longer redistributes every group across columns.

## Verification

- `./scripts/verify_swift.sh` → boundaries, no network, 5 locales / 380 keys,
  build, 314 tests in 36 suites.
- Demo checks on `--demo`, `--demo-stress`, `--demo-preview`: all tiles render,
  taps mark and dim the right tiles, the preview shows the sharp photo, no
  blank tiles after the store rewrite.
- AX press timing on `--demo-stress` (v0.8.0 vs this build) was too noisy to
  claim a delta (29–38 ms vs 33–38 ms, with outliers when the machine is
  busy); the deterministic evidence is the cache-hit tests and the removal of
  per-tap O(library) work above. A live check on the real 11k library is the
  remaining measurement.

## Not in this slice (next)

- Per-tile observation (split `KeepersFlow` publishes so one mark does not
  re-render every mounted tile/card).
- Feature-print store: memory-mapped mmap file, Float16 vectors, append
  instead of rewriting the whole plist every 5 s.

## Scroll pass (fast trackpad scrolling on the review stream)

Problem reported on 0.9.0: fast trackpad scrolling over a large stream still
lags. Per-frame work found in the scroll path and what changed:

- **Prefetch storm.** `prefetchAroundVisible` ran on every scroll frame
  (hover preferences fire per frame) and asked PhotoKit for 2 groups above and
  5 below, all members — during a flick that queued dozens of decodes for
  groups flying past. It now goes through `ReviewPrefetchScheduler`: a burst
  of scroll frames keeps cancelling the pending task, nothing is prefetched
  ahead while `ScrollActivityMonitor` says the scroll is active (mounted tiles
  still load themselves), and once it settles the next 1 above / 3 below
  groups are warmed in one batch.
- **Scroll start/stop re-render burst.** Every card and tile was a
  `@StateObject` subscriber of `ScrollActivityMonitor` (`isScrolling`
  published), so the first and last scroll event re-evaluated ~40 views.
  The monitor is now a plain object; hover states register weakly and are
  cleared directly when a scroll starts (only lifted cards publish).
- **Reviewed-memory bookkeeping per frame.** `noteReviewLayout` now makes one
  pass over the reported bounds (no filtered copies, anchor computed in the
  same loop) and schedules the debounced flush once per call instead of once
  per scrolled-past group.
- **No cancellation of offscreen loads.** A tile that left the lazy stream
  kept its PhotoKit request alive, decoded and installed an image nobody
  showed (and evicted useful ones). `ThumbnailCoordinator` now keeps the
  per-key `ImageLoadCancellation`; `ThumbnailView.onDisappear` cancels the
  pending request (not marked failed; a later mount asks again), and a
  cancelled or superseded result is no longer installed.

### Second pass: no geometry reported from the stream

The scroll pass above still left a `GeometryReader` on every card reporting its
frame into a preference dictionary on each scroll frame. The card frames are
already deterministic from the masonry schedule (`ReviewMasonry.cardHeight` is
exact and tested; fixed 16 pt spacing, 16 pt top padding), so the cards no
longer report anything:

- `ReviewBoundsDriver` derives every card's viewport frame (`top - visibleTop`)
  from the masonry schedule and the AppKit scroll position
  (`ReviewScrollController.documentVisibleTop`, already tracked for the scroll
  bar). The stream has no per-card geometry readers and no bounds preference.
- `ReviewScrollController` gained a small listener list (scroll bar keeps its
  single `onChange`); the driver subscribes and processes the same bounds
  notification that moves the scroll bar. Sub-0.5 pt clip-origin wobble at rest
  is ignored.
- Per column the driver binary-searches the first card in the crossed band and
  walks only the visible cards, so per-frame cost follows what is on screen,
  not library size. It reports visible cards, the band that crossed the top
  since the previous notification (so reviewed-from-scroll marks still land),
  and the nearest card above the viewport (so the top anchor is known).
- The prefetch scheduler coalesces per-frame work into one pending task with
  the latest work closure instead of allocating and cancelling a task per
  frame.

### Third pass: decode budget, instant cancellation, flush only at rest

- **Reviewed-memory flush at scroll rest only.** The scroll-past memory write
  used to fire 300 ms after any pause, mid-gesture as well, and it publishes
  `objectWillChange` and writes the session — a full visible-tree re-render
  right in the middle of the stream moving. `KeepersFlow.noteScrollActivity()`
  (called by the bounds driver on every scroll notification) slides one
  coalesced deadline, so the flush now lands only after the gesture has
  actually stopped; no task is allocated per scroll frame.
- **Instant PhotoKit cancellation, no polling task.** `ImageLoadCancellation`
  can store a withdraw handler: `cancel()` runs it at once (finish state,
  `cancelImageRequest`, resume nil) instead of a detached task polling every
  200 ms per request. Only `timeout` starts that polling watchdog now, and the
  stream requests pass no timeout. So a tile leaving the hierarchy withdraws
  its request synchronously; no per-request watchdog task exists for the
  stream anymore.
- **Decode budget of four.** `ThumbnailCoordinator` queues requests and starts
  at most four PhotoKit loads at a time. A fast flick mounts a screenful at
  once; queued tiles that unmount before getting a slot are withdrawn without
  ever decoding, so the CPU spikes of an entire screenful of decodes are
  spread out and wasted work is skipped. Visible tiles still get the
  opportunistic quick frame as soon as they start.

Verification: 317 tests in 36 suites green (`ImageLoadCancellationTests` pins
handler once/immediate/cleared semantics); demo-stress renders all tiles,
taps mark (AXPress median 19.0 ms, p90 22.9 ms), rest RSS 111.5 MB; preview
display sharp. No release made.

### Fourth pass: tiles skip work they don't need

The model publishes on every mark and on each scroll-past memory flush; every
tile observed the whole model, so one publish re-evaluated the body of every
tile on screen (thumbnail view, overlays, gestures, context menu, accessibility
strings). Tiles no longer observe the model:

- `PhotoTileView` takes plain values computed by its parent (`marked`,
  `reverted`, `protectedLabel`, `awaitingUnlock`, `hasUnlock`, `focused`,
  `live`) plus the model reference for actions, and conforms to `Equatable`
  over those inputs. `GroupCardView` (which observes the model) places each
  tile behind `.equatable()`, so a mark tap re-renders the tapped tile and the
  card, and a scroll-past flush re-renders only the cards' Finish state — all
  other tiles are skipped without running their bodies.
- `GroupCardView` computes its row split once per body instead of once per
  row closure.

Measured on the demo-stress stream (same AX press protocol): median 12.8–13.4
ms per tap, p90 15.1–17.8 ms, down from 17.8–19.0 ms median before this pass.
Visual check: 7 taps mark exactly 7 tiles, focused tile keeps its blue outline,
bottom button reads « Déplacer 7 photos ». 317 tests green. No release made.

### Fifth pass: cards skip too

After the tile pass the cards still observed the whole model, so every publish
rebuilt the body of every visible card (footer buttons, localized helps,
border, four tile wrappers) even when nothing on that card changed.

- The stream extracts each card's display state once per body pass:
  `reviewed` (Finish/Unfinish label, green border), the tile flags
  (`TileDisplayState`), and passes them to `GroupCardView`, now `Equatable`
  over `group`, sizes, `reviewed`, `tiles`, and the stable references, placed
  behind `.equatable()`.
- On a mark, only the card whose tile changed and the tapped tile re-render.
  On a scroll-past flush, visible cards whose `reviewed` flag did not change
  are skipped entirely; only cards whose Finish state changed rebuild.
- The model still publishes once at scroll rest to update Finish state of
  visible cards; with both levels equatable that publish now costs a
  dictionary compare per card, not a view rebuild.

Verification this pass: 317 tests green; demo-stress renders all cards,
thumbnails and footers with the final build. The AX press harness returned a
malformed accessibility tree in this environment for every app (Finder
included), so no new tap timing was taken; tap latency last measured 12.8–13.4
ms median before this pass.

### Seventh pass: adaptive decode budget during scroll

While `ScrollActivityMonitor` reports the stream moving, `ThumbnailCoordinator`
runs at most two concurrent image loads; at rest it returns to four. A flick
drops most offscreen tiles before their decode finishes, so the extra slots
only queued work that was cancelled anyway, while at rest the visible grid
still fills as fast as before.

### Sixth pass: profiled scroll, O(1) image eviction

Profiled a synthetic programmatic scroll (60 Hz steps across the stress demo,
`sample` of the main thread) before this pass: after the equatable work the
remaining main-thread time was SwiftUI attribute-graph layout and compositing
(no Keepers code dominating); in Keepers code the visible costs were
`ReviewImagesStore.install` / `forgetEntry` (each install rescanned the 400-key
order array with string comparisons) and the view creation of newly realized
tiles.

- `ReviewImagesStore` now keeps a token per entry and a FIFO of
  `(key, token)`: install appends in O(1), eviction pops from the front and
  skips stale tokens (superseded or forgotten installs), with a compaction
  guard. No whole-queue scan per installed image anymore.
- Session writes were measured: 16 KB, so the synchronous write at scroll rest
  was left alone rather than trading durability for noise.
- Demo-only findings (the synthetic artwork generator drawing NSGradient
  scenes) are not representative of PhotoKit images and were not acted on.

Verification: 317 tests in 36 suites green; stress demo renders cards,
thumbnails and footers normally; rest RSS 116.7 MB. AX press timing could not
be retaken while the accessibility probe returns malformed trees for every app
in this environment. No release made.

Second-pass verification: 314 tests green; demo-stress renders and marks
correctly; the
derived bounds were checked headlessly by stepping the scroll view through
fractions 0.1–1.0 and back (visible counts 4–6 per viewport, crossed bands
captured on jumps, bounds empty of any card when none visible). Real trackpad
feel still needs the user's hand; no release was made for the scroll passes.

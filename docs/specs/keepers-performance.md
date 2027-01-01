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

Not changed yet: the per-card `GeometryReader` preference reporting its
frame in the scroll space on every frame, and the `visibleGroups` render
whole-card cost while SwiftUI re-evaluates. If scrolling is still not smooth
after this pass, the next step is to derive card bounds from the scroll
controller offset plus the deterministic masonry layout (centimetre-exact
card heights already exist in `ReviewMasonry`) and drop the per-card
GeometryReaders entirely.

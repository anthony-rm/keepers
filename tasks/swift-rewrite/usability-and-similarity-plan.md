# Usability & similarity — plan (2026-11-16)

Goal: make Keepers shippable to a normal Mac user, and make similarity
detection actually earn its place. Three slices, each independently
verifiable; each lands as its own commit.

## Slice 1 — Print source quality + honest calibration

**Defect first.** `FeaturePrintComparer.printObservation` derives every print
from the thumbnail store's *default* 240 px request with `.fast` resizing
(VisionSupport.swift). Vision feature prints on 240 px fast-resized inputs are
materially less discriminative than the same print on a full-resolution
input, and the 2026-11-12 calibration numbers agree: median in-group pair
distance 0.80 is far above the <0.5 range Vision yields for true near-
duplicates. Thresholds tuned on that distribution (0.35/0.55/0.75) are
percentile guesses over a smeared measurement, not separations of real
populations.

1. Give the print path its own request: 768 px, `.exact` resize, `.fit`
   (the print must see the whole frame — reference rule 6). Display tiles and
   compare keep their own sizes; only the print source changes. Cache reuse
   falls out of the existing size-aware rule (a cached larger fit image serves
   smaller fit asks; a small one never serves a larger ask).
2. Extend `KeepersCalibrate` with a second ground-truth label: this library
   has *no burst-linked groups at all* (Task 10 finding), so burst alone
   cannot anchor the same-shot population. Add "edited-adjacent" pairs —
   `hasAdjustments` photos within the tight window of their twin — as the
   pseudo-same-shot population, and report both slices.
3. Run the calibration over the real library (the CLI's authorization grant
   predates this session). Re-derive the five anchor thresholds from the new
   distributions using the Task-10 recipe (closer below p10, normal p10–p25,
   wider ≈ median). Thresholds change only if the measured numbers say so;
   the measurements land in the commit message.

Parity: group keys contain no distance material, so the golden fixture is
untouched. Preset-value changes do move the session fingerprint (analysis
genuinely changed) — every saved session reads "these groups changed" once.
Accepted; recorded here so nobody mistakes it for a bug.

## Slice 2 — The look-alike pass (time-free matching for everything)

**The known miss.** Photos the time anchor can never join: re-imported
copies, saved-from-web duplicates, re-exports of edits. The screenshot pass
already proves time-free print clustering works, but it sees screenshots
only. Generalize it: a third pass, opt-in, over the leftovers the first two
passes did not group (screenshots included when the screenshot pass is off,
excluded when it already claimed them).

Cost control is the whole design: all-pairs Vision over ~6.5k leftovers is
hours of print derivation. The pass therefore runs a cheap prefilter first —
64-bit average hash (aHash) per leftover, all-pairs Hamming on the 64-bit
ints (millions of popcounts, milliseconds), Vision prints only for candidate
pairs. Same-file copies hash near-identically, which is exactly the
population this pass hunts; the screenshot pass keeps its all-pairs Vision
behavior because its target (re-composed screens) is precisely what a hash
prefilter would miss.

- Core: `PairPrefilter` seam (nil = all pairs, so every existing test and the
  small fixtures keep their shape), `lookalikeClusters`, new
  `GroupingSettings.clusterLookalikes` (off by default, in the session
  fingerprint), `Group.Kind.lookalike`.
- PhotoKit: `AHashPrefilter` — 8×8 grayscale average hash over the existing
  `.fit` thumbnail path (the print path's own source size is not needed for
  a 64-bit hash; 240 px is plenty), refusing the main thread like the
  comparer does.
- App: a third checkbox, "Include copies", in the controls cluster.
- UX intent doc amended in the same change (the controls-cluster list grows
  by one checkbox — same 2026 amendment rule as before).

## Slice 3 — Packaging

- App icon: no `CFBundleIconFile` today, so the Dock shows a generic
  executable icon. A script renders the icon with CoreGraphics (no design
  dependencies, reproducible), `iconutil` packs the .icns, the build script
  installs it.
- `CFBundleShortVersionString` 0.1.0 → 0.2.0 (twice-released-as-is is how
  stale versions ship).
- CI: a GitHub Actions workflow running `./scripts/verify_swift.sh` on a
  macOS runner — the 126-test suite currently runs only on this machine.
- Deliberately not done: notarization/Developer ID (a permanent user
  decision — the script remains the distribution format), an update checker
  (no git remote configured to check against).

## Verification

Every slice: `./scripts/verify_swift.sh` green. Slice 1 additionally: real
calibration numbers. Slice 2 additionally: fixture tests designed so the
primary passes cannot claim the pairs first (pairs placed beyond every time
window), and the pass asserts its own kind. Slice 3: built .app carries the
icon and the new version.

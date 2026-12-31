# Keepers — Lightfast look (first slice)

Status: tokens + palette wash landed (DesignSystem.swift, PaletteStore.swift,
Palette.swift); motion/zow polish and refreshed README captures pending.

## Direction

Keepers joins the Lightfast visual language Glimmers defines: generous Liquid
Glass, fluid Keynote-like motion (quick springs, no overshoot), rounded display
type for hero moments only, and surfaces tinted by the photo in view. It may be
more expressive than pure Apple-native apps but stays cleaner than Craft: the
photo is the hero, the chrome is quiet, and invariant 6 still forbids counts,
times, places, confidence badges and byte figures on the review surface.

Decisions (2026-12-31):
- No post-Move result moment with figures; the quiet status line stays.
- Palette tint is on by default and needs no preference toggle.
- Lightfast stays open source with no product ambition.

## Tokens (DesignSystem.swift)

- Radius: 8 (`small`: row highlight, thumbnail), 12 (`medium`: inset media,
  fields), 16 (`card`: cards, tiles, glass panels), 22 (`bar`: floating bars,
  banners, HUD), 28 (`sheet`: reserved for full-window glass sheets).
- Spacing: 4, 6, 8, 12, 16, 20, 24, 28 (`hair/tight/small/medium/large/xl/
  section/modalMargin`).
- Sizes: 30 (`compactButton`), 36 (`overlayButton`), 2 pt
  (`selectionStroke`).
- Motion (`DesignMotion`): `standard` 0.34/0.86, `gentle` 0.44/0.86, `settle`
  0.38/0.86, `quick` 0.32/0.86 springs; `tint` easeInOut 0.35; `fade` 0.22.
  Every use is gated by `accessibilityReduceMotion` at the call site.
- `NativeControls.swift` stays the shared control layer copied with Shrinkers;
  only call sites use tokens. Radii literals 8/10/12/14/16/18/20/22 in
  KeepersApp views were normalized onto the scale (10→12, 14→16, 18/20→22).

## Palette wash

- Core: `PaletteColor`, `PhotoPalette`, `PaletteExtractor.palette(rgba:width:
  height:)` — deterministic 4-bit RGB bucket quantization; ignores near-dark
  (<0.12), near-bright (>0.88) and low-saturation (<0.12) pixels; neutral,
  dark, bright and tiny buffers return nil. Covered by `PaletteTests`.
- App: `PaletteStore` (`@MainActor ObservableObject`) requests the identifier's
  palette from the existing `ThumbnailStore` 96 px fill image, downsamples to
  32×32 RGBA with CoreGraphics, runs the Core extractor, caches hits/misses
  (cap 256) and deduplicates in-flight loads. No palette fields are added to
  `AssetSnapshot`, `Group` or the session/caches.
- Test seam note: the Lock screen `ThumbnailStore.image(for:)` reads the same
  cached thumbnail PhotoKit already delivered; demo mode uses its generated
  artwork provider through the same path.
- View: `AmbientPaletteBackground` draws two radial washes (primary top-leading
  at 0.16, accent bottom-trailing at 0.12) behind the review; nil palette draws
  nothing. It follows the previewed photo, then the focused photo, then the
  first photo of the visible stream, cross-fading with `DesignMotion.tint`.

## Verification

- `./scripts/verify_swift.sh` → module boundaries ok, no network ok,
  localization parity ok (5 locales, 350 keys), build ok, 310 tests in 36
  suites passed.
- Visual check not run from the agent session (the repo does not sanction
  offscreen demo captures and the user's desktop is not taken over); the
  palette/motion result needs a live look by the user.

## Pending (next slice)

- Preview card-to-overlay zoom and a scan-completion reveal (Reduce Motion
  aware).
- Refreshed demo screenshots/GIFs and README hero at the new look.
- Optional: tint glass chrome (not only the backdrop) once judged live.

# Keepers — Lightfast look (first slice)

Status: tokens, palette wash, motion slice and refreshed README captures
landed; optional glass-chrome tint left open pending a live look.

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

## Motion slice

- First paint of the review columns rises 12 pt into place with a 0.06 s
  per-column stagger (`DesignMotion.settle`), once per ReviewView mount;
  Reduce Motion paints instantly.
- The preview overlay opens from a 0.90 scale with the quick spring; the dark
  preview backdrop takes the same photo-palette wash (primary 0.24, accent
  0.18) and cross-fades with `DesignMotion.tint`.
- Onboarding's hero title uses rounded bold display type (Glimmers register).

## README captures

- Demo mode gained `--no-focus` and `--offscreen` so the demo window can be
  parked for background captures without activating the app or touching data.
- `docs/assets/keepers-onboarding.png`, `keepers-review.png` and
  `keepers-preview.png` were recaptured in English from `--demo` windows
  (2292×1812 px) and inspected (palette wash visible, no clipping, inactive
  window so the Move button reads dim).

## Verification

- `./scripts/verify_swift.sh` → module boundaries ok, no network ok,
  localization parity ok (5 locales, 350 keys), build ok, 310 tests in 36
  suites passed.
- `./scripts/build_swift_app.sh` builds the universal ad-hoc bundle (11 MB).
- Demo captures verified with `vision_analyze`; the live glass/motion feel
  still needs the user's own look in an active window.

## Pending (next slice)

- Optional: tint glass chrome (not only the backdrop) once judged live.
- Release 0.6.0 with the Lightfast look once the user approves it live.

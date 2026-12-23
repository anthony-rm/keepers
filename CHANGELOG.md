# Changelog

Notable changes to Keepers, newest first. Versions are SemVer; every release also has notes on GitHub Releases.

## [Unreleased]

### Added

- Parameters window (⌘,): grouping sensitivity, More matches, review scope (album, order, unfinished/bursts only) and power-user fine-tuning with Reset to Defaults; it deletes nothing.
- Photo preview over the review: click to mark or keep, zoom/pan, 100% peek, instant switches within a group and a fade between groups.
- Scan and review polish with native controls.

### Fixed

- Fully marked groups stay visible until commit.
- Preview transitions: sequential fade between photos, fade only between groups, lighter stream cards.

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

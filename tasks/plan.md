# Keepers — UX polish plan

Source: `docs/intent/keepers-ux.md`, spec: `docs/specs/keepers-ux-polish.md`.

This plan covers polishing the existing Keepers app so it reads as a calm
Apple desktop app. It is **new work layered on top of the built app** — it
does not replace the original build plan in `tasks/todo.md`.

Status legend: `[x]` done and verified · `[~]` in progress / partially
blocked · `[ ]` not started.

## Phase 1 — Remove technical metadata from user-visible UI

| # | Task | Depends on | Verify |
|---|------|-----------|--------|
| 1 | Strip metadata from the review screen — no asset count, time, place, confidence, "reviewed", "candidate groups", "originals on disk". Photos only + position counter + keep/delete. | | `tests/test_ui_hopper.py` assertions for absence of each forbidden string |
| 2 | Strip phase chatter from the scan screen — no "copying the database", "reading assets", "grouping near-duplicates", "computing hashes", "ranking the keepers". One line + one progress element. | | same assertions |
| 3 | Strip metadata from the onboarding screen — no hero paragraph, no status pills, no "copying the database" chatter. One button + one line. | | same assertions |
| 4 | Strip metadata from the commit step — no thumbnails, no dry-run, no override toggles, no settings panel. One "Delete N marked photos" button + one quiet line about 30-day recovery. | | same assertions |

## Phase 2 — Interaction model

| # | Task | Depends on | Verify |
|---|------|-----------|--------|
| 5 | Review: default is keep (unmarked). Tapping a photo marks it for deletion; tapping again unmarks. The "Unselect" control clears the current group's marks. | 1 | `tests/test_ui_rework.py` tap/unmark/tap-again/unselect assertions |
| 6 | Scan: when the scan finishes, the scan screen is replaced by the review screen — not stacked underneath it. | 2 | `tests/test_ui_rework.py` scan-done-replaces-progress assertion |
| 7 | Commit: the "Delete N marked photos" button is disabled when no photos are marked; the count is exact. | 4 | `tests/test_ui_rework.py` button-disabled-when-empty assertion |
| 8 | Onboarding: exactly one interactive control — the pick button. No other button, link, or toggle visible. | 3 | `tests/test_ui_hopper.py` single-control assertion |

## Phase 3 — Style: native macOS look

| # | Task | Depends on | Verify |
|---|------|-----------|--------|
| 9 | Palette: replace the warm beige/bronze with a neutral Apple surface palette. | | visual |
| 10 | Layout: replace big stacked white "card" blocks with a photo-forward layout. | 9 | visual |
| 11 | Typography: system-native fonts; the serif headline replaced. | 9 | visual |
| 12 | Chrome: remove the top bar, the menu button, and the settings link from every screen. | | `tests/test_ui_hopper.py` assertions |
| 13 | Motion: calm, restrained — no jarring transitions, no flicker during normal operation. | | `tests/test_ui_rework.py` no-flicker assertions |

## Phase 4 — Verification

| # | Task | Depends on | Verify |
|---|------|-----------|--------|
| 14 | All 221 existing tests still pass; no regressions in polling/flicker/delete-all/scan-complete. | 1-13 | `pytest -q` |
| 15 | Rebuild the app; `dist/Keepers.dmg` regenerated. | | `./scripts/build_app.sh` |
| 16 | Manual eyeball: open → pick → scan → review → commit on a real library. | | human |

## Open questions

- Does the review screen auto-advance to the next group after marking all photos,
  or does the user advance manually?
- Does the "N of M" counter count photos in the current group or groups in the
  queue?
- Should the pick-library button open the native panel or accept a path?
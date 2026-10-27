# Keepers — Task Checklist

Full task details (acceptance criteria, verification, dependencies) live in
[`PLAN.md`](PLAN.md). Task numbering matches.

Status legend: `[x]` done and verified · `[~]` in progress / partially blocked · `[ ]` not started.

## Phase 1 — Remove technical metadata from user-visible UI

- [ ] Task 1: Strip metadata from the review screen — no asset count, time, place, confidence, "reviewed", "candidate groups", "originals on disk". Photos only + position counter + keep/delete.
- [ ] Task 2: Strip phase chatter from the scan screen — no "copying the database", "reading assets", "grouping near-duplicates", "computing hashes", "ranking the keepers". One line + one progress element.
- [ ] Task 3: Strip metadata from the onboarding screen — no hero paragraph, no status pills, no "copying the database" chatter. One button + one line.
- [ ] Task 4: Strip metadata from the commit step — no thumbnails, no dry-run, no override toggles, no settings panel. One "Delete N marked photos" button + one quiet line about 30-day recovery.

## Phase 2 — Interaction model

- [ ] Task 5: Review: default is keep (unmarked). Tapping a photo marks it for deletion; tapping again unmarks. The "Unselect" control clears the current group's marks.
- [ ] Task 6: Scan: when the scan finishes, the scan screen is replaced by the review screen — not stacked underneath it.
- [ ] Task 7: Commit: the "Delete N marked photos" button is disabled when no photos are marked; the count is exact.
- [ ] Task 8: Onboarding: exactly one interactive control — the pick button. No other button, link, or toggle visible.

## Phase 3 — Style: native macOS look

- [ ] Task 9: Palette: replace the warm beige/bronze with a neutral Apple surface palette.
- [ ] Task 10: Layout: replace big stacked white "card" blocks with a photo-forward layout.
- [ ] Task 11: Typography: system-native fonts; the serif headline replaced.
- [ ] Task 12: Chrome: remove the top bar, the menu button, and the settings link from every screen.
- [ ] Task 13: Motion: calm, restrained — no jarring transitions, no flicker during normal operation.

## Phase 4 — Verification

- [ ] Task 14: All 221 existing tests still pass; no regressions in polling/flicker/delete-all/scan-complete.
- [ ] Task 15: Rebuild the app; `dist/Keepers.dmg` regenerated.
- [ ] Task 16: Manual eyeball: open → pick → scan → review → commit on a real library.

## Historical build record

The original build plan (phases 0-4, all tasks completed) is preserved in git
history. See commit `4b7b7fe` and `docs/benchmarks.md`.
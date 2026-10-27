# Keepers — Task Checklist

Full task details (acceptance criteria, verification, dependencies) live in
[`PLAN.md`](PLAN.md). Task numbering matches.

Status legend: `[x]` done and verified · `[~]` in progress / partially blocked · `[ ]` not started.

## Phase 1 — Remove technical metadata from user-visible UI

- [x] Task 1: Strip metadata from the review screen — no asset count, time, place, confidence, "reviewed", "candidate groups", "originals on disk". Photos only + position counter + keep/delete.
      — group header (confidence chip, photo count, time, place, "✓ reviewed")
      removed from `renderGroup`; `confChip()` deleted. The stat strip
      (Assets / Database MB / Originals on disk) and the library path are gone
      from `refresh()`. `#summary`, `plan-bytes`, `plan-delete-num` removed.
      Verified: `tests/test_ux_polish.py` (drives the real API with a populated
      analysis, asserts Athens / timestamps / "High match" never reach the page)
      + `tests/test_ui_hopper.py::test_no_technical_metadata_anywhere`.
- [x] Task 2: Strip phase chatter from the scan screen — no "copying the database", "reading assets", "grouping near-duplicates", "computing hashes", "ranking the keepers". One line + one progress element.
      — `phaseTitle()` deleted; `refreshScan` now always shows
      "Scanning your library" with one bar. The scan page is a single card:
      `#scan-done`, `#scan-meta`, `#scan-enter-review` removed.
- [x] Task 3: Strip metadata from the onboarding screen — no hero paragraph, no status pills, no "copying the database" chatter. One button + one line.
      — hero/kicker/h2/paragraph replaced by one `.setup-line` sentence +
      the pick button + a spinner-only loading indicator ("Opening your
      library…"). No menu, no settings link, no state pill.
- [x] Task 4: Strip metadata from the commit step — no thumbnails, no dry-run, no override toggles, no settings panel. One "Delete N marked photos" button + one quiet line about 30-day recovery.
      — the commit modal (`#commit-modal`, Dry run / Commit / Cancel) is
      deleted; `#gate-modal` remains ONLY for the degraded-environment path
      where the live verifier is unavailable. One button, exact count, one
      quiet "Recently Deleted / 30 days" line. Verified:
      `test_commit_is_one_button_with_no_dry_run`.

## Phase 2 — Interaction model

- [x] Task 5: Review: default is keep (unmarked). Tapping a photo marks it for deletion; tapping again unmarks. The "Unselect" control clears the current group's marks.
      — the always-on keep/delete tag is gone; cells now carry a red
      `.cell-mark` dot that only appears with the `delete` class. Kept photos
      are visually unmarked. `unselAll()` unchanged.
- [x] Task 6: Scan: when the scan finishes, the scan screen is replaced by the review screen — not stacked underneath it.
      — `refreshScan`'s `done` branch hides `#scan-view` and shows
      `#review-view`, then stops polling. No completion card in between.
- [x] Task 7: Commit: the "Delete N marked photos" button is disabled when no photos are marked; the count is exact.
      — `refreshPlanSummary` sets `commitBtn.disabled = !p.ok || n === 0` and
      labels it from the plan's `delete_count`.
- [x] Task 8: Onboarding: exactly one interactive control — the pick button. No other button, link, or toggle visible.
      — verified structurally: `test_onboarding_has_exactly_one_control`
      counts `<button` inside `#setup-view`.

## Phase 3 — Style: native macOS look

- [x] Task 9: Palette: replace the warm beige/bronze with a neutral Apple surface palette.
      — light: `#f5f5f7` canvas, `#1d1d1f` ink, `#0071e3` accent, `#d70015`
      for marked-for-deletion. Dark: `#000` canvas, `#1c1c1e`/`#2c2c2e`
      surfaces, `#0a84ff` accent, `#ff453a` danger (Apple's system colours).
- [x] Task 10: Layout: replace big stacked white "card" blocks with a photo-forward layout.
      — the review screen's library card and the group card are gone; the grid
      renders directly on the canvas. Cells are borderless until marked.
      Dead CSS removed: `.hero`, `.stat-strip`, `.stat`, `.phase-tag`,
      `.planbar .tally`, `#grid`, `.cover*`, `.detail-head*`, `.close-x`,
      `.chip.ghostchip`, `.cell-body`, `.verdict`, `.rm-keep`.
- [x] Task 11: Typography: system-native fonts; the serif headline replaced.
      — `--sans`/`--serif` now lead with `-apple-system`/`BlinkMacSystemFont`;
      every remaining `var(--serif)` headline switched to `var(--sans)`.
- [x] Task 12: Chrome: remove the top bar, the menu button, and the settings link from every screen.
      — `<header>`, `.brand`, `.tagline` and the `#state` pill deleted.
      The actions (`Change library…`, `Close library`, `Tuning`) moved into a
      `⋮` dropdown on the review toolbar. Onboarding and scan screens have no
      chrome at all. Verified: `test_header_bar_is_gone`.
- [x] Task 13: Motion: calm, restrained — no jarring transitions, no flicker during normal operation.
      — cell transition stays at .16s; the scan spinner is a single 20px ring;
      no new animations. The 221-test no-flicker baseline still passes
      (gated polling, `refreshScan`/`refreshReview` visibility unchanged).

## Phase 4 — Verification

- [x] Task 14: All 221 existing tests still pass; no regressions in polling/flicker/delete-all/scan-complete.
      — 238 pass (221 baseline + 5 new hopper assertions + 12 in
      `tests/test_ux_polish.py`, which drives the real API).
      One existing test updated: `test_scan_page_has_a_loading_animation` now
      asserts `#scan-done` is absent, since the completion card was removed by
      design (Task 2/6).
- [x] Task 15: Rebuild the app; `dist/Keepers.dmg` regenerated.
      — 46 MB DMG; the bundled `keepers/ui/index.html` carries the new page
      with zero banned strings, `cell-mark` and `commitNow` present, `scan-done`
      absent.
- [ ] Task 16: Manual eyeball: open → pick → scan → review → commit on a real library.
      — needs a human with Full Disk Access. Everything above is machine-verified;
      this is the one step I cannot do for you.

## Historical build record

The original build plan (phases 0-4, all tasks completed) is preserved in git
history. See commit `4b7b7fe` and `docs/benchmarks.md`.
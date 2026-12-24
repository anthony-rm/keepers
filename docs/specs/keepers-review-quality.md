# Keepers — review quality spec

Source: `docs/intent/keepers-ux.md` (2026-12-25 amendment). Competitor baseline:
DupeCatcher. Scope: close the explanation, review-speed, visible-safety and
protection gap without adopting keeper ranking, Purgatory writes, folder
sources, or a macOS 15 floor.

## Status

Slices 1–6 landed (261 tests, 27 suites, 347 localization keys). Follow-up
2026-12-25: videos are excluded entirely — PhotoKit fetches still photos only,
`AssetSnapshot` has no video flag, and the review, inspector and protection
paths no longer mention videos.

## Slice 1 — Why this group

- **Core:** `Sources/KeepersCore/GroupExplanation.swift` defines
  `GroupExplanation` (`title`, `confidenceLabel`, `reasons`, `protectedLabels`)
  and `explainGroup(_:assetsByIdentifier:)`. Titles map `Group.Kind`
  (`tight`/`loose` → Similar shots, `screenshot` → Duplicate screenshots,
  `lookalike` → Look-alikes). Confidence words: `high` → Strong match,
  `medium` → Likely match, `low` → Loose match. Reasons come from
  `GroupSignals` only: burst, same place (`gpsClose == true`), same dimensions,
  similar look (`imagesSimilar == true`), close in time for timed kinds.
  Protected labels are the unique sorted words Favorite / Edited / Hidden
  across the members.
- **Flow:** `inspectedGroupKey`, `openInspector(for:)`, `closeInspector()`,
  `inspectedGroup`, `inspectedExplanation`; `certainOnly` published filter
  persisted by UIPreferences, joining `hasCustomParameters` and
  `resetParameters`. `visibleGroups` keeps only `.high` confidence groups when
  the filter is on. The filter never changes `groups`, the plan, or marks.
- **UI:** a Why button (info icon) on each group card and in the context menu
  opens the inspector sheet; the Parameters Review section gets the checkbox
  “Certain matches only”.
- **Tests:** `GroupExplanationTests` (kind titles, confidence words, reason
  extraction, protection labels, deterministic order); `ParametersTests`
  (filter hides medium/low groups, leaves groups/plan untouched, resets).
- **Amends invariant 6** only through the user-opened inspector; the stream
  stays words-only.

## Slice 2 — Move wording and visible group actions

- Commit button: “Move 1 photo” / “Move N photos”; tooltip and accessibility
  copy still name Recently Deleted. Status line already says “Moved N photos
  to Recently Deleted.”
- How-it-works and shortcut rows stop telling the user to press Delete; they
  say Move. Sample onboarding copy stays unchanged.
- Group card footer: Preview, Why, Finish, plus Clear Marks whenever the group
  has a mark. Preview toolbar adds Why and Keep Only This. Context menus keep
  Mark All / Clear Marks / Keep Only This.
- No new Core rules; reuse `clearMarks(in:)`, `deleteOthers(keeping:)`,
  `toggleGroupReviewed`.
- **Tests:** `KeepersFlowTests` commit title expectations; existing flow
  tests unaffected because model actions are unchanged.

## Slice 3 — Compare inspector

- **Flow:** `inspectedSizes` loaded on demand from `estimateSizeProvider` for
  the inspected group's members; a changed inspection identifier drops late
  sizes.
- **UI:** `GroupInspectorView` sheet shows the Slice 1 explanation, then every
  member as a selectable card (image, Keeping / Marked for deletion, capture
  date, dimensions, reported size when available, Favorite / Edited / Hidden /
  Live words). Cards wrap in a three-column vertical grid so long groups scroll
  to the last member with the normal wheel. Clicking a card toggles its mark
  through `handleTileTap`. Escape/Done closes.
- **Amends invariant 6** for this sheet only; the review stream still shows no
  metadata.
- **Tests:** `KeepersFlowTests` size load only for inspected members, stale
  result dropped after closing; Core explanation tests cover protection words.

## Slice 4 — Before You Move

- **Core:** `MoveSummary` in `Sources/KeepersCore/MoveSummary.swift`: groups
  moved, photos moving, photos staying, blocked marks, protected photos left
  in place, groups hidden by Leave Alone rules. Built from the plan and group
  assets; no UI state.
- **Flow:** `planSummaryPresented`, `showPlanSummary()`, `dismissPlanSummary()`,
  `markedBytes`, `markedSizedPhotos`, `hasMarkedPhotos`; sizes loaded from
  `estimateSizeProvider` for planned deletions when the sheet opens.
- **UI:** “Before You Move…” sheet with big counts, space when measured, and
  `commitBlockerMessage` when the plan is blocked. Opened from File menu and
  from a review-bar button shown only while a deletion mark exists. No commit
  button lives in the sheet; commit remains the only action.
- **Amends invariant 6** for this sheet only.
- **Tests:** `MoveSummaryTests` (counts, blocking marks, preserved photos,
  hidden groups); `KeepersFlowTests` size loading and sheet toggling.

## Slice 5 — Leave Alone protections

- **Core:** `ReviewProtections` (`protectPhotosInAnyAlbum`, `protectedAlbumIDs`,
  `quietPeriods`) and `QuietPeriod` (inclusive local-day range via injected
  calendar). `isProtected(creationDate:albumIDs:calendar:)` fails closed when a
  rule needs a date or album list that is unknown.
- **Core plan/commit:** `ViolationCode.deleteProtectedByRule` (blocking, never
  overridable), `ProtectionReason.rule`; `buildPlan(... protectedIdentifiers:)`
  reverts and records those marks. `LiveFlags` carries optional `creationDate`
  and `albumIDs`; `LiveStateChecker` re-applies the rules at commit time;
  `Committer` takes `reviewProtections`. PhotoKit fills both fields live;
  Demo fills them from demo albums.
- **Flow:** `protections` published and persisted by UIPreferences; quiet
  periods protect from scan data, albums from `AlbumListing` membership.
  Groups containing any rule-protected member are hidden from
  `visibleGroups`/savings and their marks cleared when the rule is added; the
  plan still blocks any stale mark. Restore skips selections in hidden groups.
  `setProtections` recomputes without a rescan. `resetParameters` clears them.
- **UI:** Parameters “Leave Alone” section: toggle protect photos in any
  user-created album, user-album menu with checkmarks, quiet date From/To with
  Add and per-row Remove. Smart albums are not offered for Leave Alone (they
  contain broad system categories such as Screenshots). Review bar unchanged;
  hidden groups simply disappear.
- **Tests:** `ReviewProtectionsTests` (day inclusivity, calendar, fail-closed
  unknowns); `PlanTests` (blocking + revert, overrides cannot unlock);
  `CommitterTests` (live rule re-check blocks whole batch); `KeepersFlowTests`
  (hidden group, marks cleared, unhide restores groups, restore skips marks,
  reset clears).
- Does not change invariants 1–5 or 7; rule protection is additive and
  fail-closed.

## Slice 6 — README

Update the README story in place: safety-first promise, four-step flow, “Move
to Recently Deleted” wording, what the new inspectors and Leave Alone rules
do, FAQ entries for “Does Keepers delete my photos?” and “What does Leave
Alone do?”, and keep demo screenshots. No standalone website.

## Non-goals

Keeper ranking, automatic sweep/approval, Purgatory album or folder staging,
folder sources, CLIP/OCR search, FITS/astros tools, macOS 15+ models,
post-commit undo.

# Keepers — UX polish spec

Source: `docs/intent/keepers-ux.md`. This spec turns the intent into concrete
screens, interactions, and acceptance criteria. The backend keeps computing
everything it needs; the UI shows only what the user needs to decide.

## Scope

Polish the existing Keepers app so it reads as a calm Apple desktop app:
open, pick a library, a quiet scan, review photos and mark the ones to
delete, then one button commits. No jargon, no stats, no metadata anywhere
the user can see.

## Out of scope

- No separate confirmation modal
- No dry-run
- No per-item override toggles
- No visible settings panel
- No metadata display
- No thumbnails in the commit step
- No keeper ranking
- No new features beyond the UX polish

## Screen 1 — Onboarding

**What the user sees:** a quiet centered card with a short one-line description
of what the app does and a single prominent "Choose photo library…" button.

**What the user can do:** pick a library. Nothing else. No hero paragraph,
no status pills, no "copying the database" chatter, no secondary actions.

**Acceptance criteria:**
- The onboarding screen contains exactly one interactive control: the pick
  button. No other button, link, or toggle is visible on it.
- No asset count, time, place, confidence badge, "candidate groups", or
  "originals on disk" string appears anywhere on the screen.
- The screen has no top bar, no menu button, no settings link.

## Screen 2 — Scanning

**What the user sees:** a single calm loading state — a short line of text
and a gentle progress indicator. No phase-by-phase chatter.

**Acceptance criteria:**
- The scan screen shows one line of text and one progress element. It never
  shows "copying the database", "reading assets", "grouping near-duplicates",
  "computing hashes", or "ranking the keepers".
- The scan screen has no secondary card, no "scan complete" card, no error
  text, no button.
- When the scan finishes, the scan screen is replaced by the review screen —
  not stacked underneath it.

## Screen 3 — Review

**What the user sees:** the group's photos. A minimal "N of M" position
counter. Photos to delete are marked; photos to keep are not marked (default
option). No group label, no date, no confidence badge, no "reviewed" chip,
no metadata.

**Acceptance criteria:**
- The review screen shows only the photos, the position counter, and the
  keep/delete controls. No asset count, time, place, confidence, "reviewed",
  "candidate groups", or "originals on disk" string appears anywhere.
- The default state of every photo is keep (unmarked). Tapping a photo marks
  it for deletion. Tapping again unmarks it.
- The position counter is the only orientation element ("N of M"). It is
  quiet and small — not a headline.
- The "Unselect" control clears the current group's marks.

## Screen 4 — Commit

**What the user sees:** a single "Delete N marked photos" button. Below it,
one quiet line describing the 30-day recovery window.

**Acceptance criteria:**
- The commit button is the only interactive control on the commit step. No
  separate confirmation modal, no dry-run button, no override toggles, no
  settings panel.
- The button label includes the exact count of marked photos.
- The button is disabled when no photos are marked.
- No thumbnails of the marked photos appear anywhere on the commit step.

## Cross-cutting

**No technical metadata anywhere.** The following strings must never appear
in user-visible UI copy: asset count, "candidate groups", time, place,
confidence, "reviewed", "originals on disk", "copying the database",
"reading assets", "grouping near-duplicates", "computing hashes",
"ranking the keepers", "reduced protection", "keeper", "superseded",
"phash", "burst", "tight", "loose".

**Backend keeps computing.** Grouping, protection, and the delete-safety
rules all stay in the backend. The UI is allowed to show only the four
screens above.

## Acceptance criteria (whole app)

- A user can open the app, pick a library, and reach a clean photo
  comparison with no more than a progress counter and keep/delete controls,
  then commit in one action — without ever seeing an asset count, a time, a
  place, a confidence badge, or a settings panel.

## Open questions

- Does the review screen need a way to advance to the next group, or does
  the user mark all photos and the app auto-advances?
- Does the "N of M" counter count photos in the current group or groups in
  the queue?
- Should the pick-library button open the native panel or accept a path?
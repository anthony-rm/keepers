# Keepers — UX intent

Keepers is a calm Apple desktop app for triaging near-duplicates in your own
Photos library. It decides nothing for you: you choose which copies to delete,
and everything lands in Recently Deleted (30-day recovery).

## Outcome

Keepers feels like a native macOS app — open, pick a library, a quiet scan,
review photos and mark the ones to delete, then one button commits. No jargon,
no stats, no metadata anywhere the user can see.

## Why now

The current build works but reads like a generic web dashboard — warm beige,
big stacked white cards, verbose technical copy ("copying the database",
"candidate groups", "originals on disk", "reduced protection"). It does not
match the vision of a refined native app.

## Success

A user can open the app, pick a library, and reach a clean photo comparison
with no more than a progress counter and keep/delete controls, then commit in
one action — without ever seeing an asset count, a time, a place, a
confidence badge, or a settings panel.

## Constraint

The backend keeps computing everything it needs (grouping, protection, the
delete-safety rules). The UI is allowed to show only:

- a quiet onboarding screen
- a single loading state
- the photos
- a minimal "N of M" position
- one commit button
   - one controls cluster in the review bar: how strictly to group similar
     photos (a five-stop slider, "Grouping: Strict … Loose"), three
     checkboxes (screenshots, copies, unfinished only), and a word-labeled
     Order menu (Newest, Oldest, Largest groups, Shuffled)
- a calm empty state when there are no groups to show

The controls cluster is a 2026 amendment: the bar already carried the
sensitivity picker and both toggles, so the rule was describing something the
app no longer was. It stays a *cluster* — sliders and checkboxes, no panel, no
numbers, no values printed beside a control. The 2026-11-16 amendment adds
"Include copies" (the opt-in look-alike pass) to the same cluster under the
same rules. The 2026-12-19 amendment widens the single Shuffle button into an
Order menu of words; no counts or values are printed beside it. The
2026-12-20 amendment adds an Album picker (album titles only, never counts)
and a "Bursts only" checkbox to the same cluster.

## 2026-12-20 amendment — completing the experience

Six additions, all under the same words-only rule for the review surface:

- **Album picker.** Narrow the review to one album (or "All albums"). The
  menu lists album titles, never asset counts. The choice persists across
  launches like the other review-bar controls.
- **Bursts only.** A checkbox in the controls cluster that keeps only groups
  containing a burst. Presentation only; never changes grouping or the plan.
- **Compare Motion.** When the group holds a Live Photo, a word-labeled
  Motion toggle plays the focused Live Photo's motion (looping) so a still
  frame cannot pass for the whole moment.
- **Compare Overlay.** A word-labeled Overlay toggle blends the focused photo
  with the next member half-and-half without animation. Overlay and Flicker
  are mutually exclusive; both compare against the same neighbour.
- **Open Photos.** Right after a commit that moved photos, the quiet status
  line offers "Open Photos", which brings the Photos app forward so Recently
  Deleted (30-day recovery) is one click away.
- **Persisted review-bar state.** The settled Order (Newest, Oldest, Largest
  groups) and the new Album / Bursts only choices survive a relaunch.
  Shuffled is still never persisted: it is a fresh order per press.

One deliberate exception to "no byte figures": **File › Progress…** opens a
progress panel showing the total photos moved and the space they occupied,
summed from the append-only deletion log (sizes are read from each asset's
PhotoKit resources before it moves). The panel is reachable only from the
menu; the review bar, tiles and compare window still show no counts, totals
or byte figures. Photos without a reported size count toward the photo total
and are left out of the space estimate, and the panel says so.

## Out of scope

- No separate confirmation modal (except the one destructive housekeeping
  action, "Forget saved decisions")
- No separate result screen after a commit — the review stream stays in place
  with one quiet status line in the bar
- No dry-run
- No per-item override toggles
- No visible settings panel
- No metadata display outside the menu-reachable Progress panel
- No thumbnails in the commit step
- No keeper ranking

## Review interaction

Photos to delete are marked; photos to keep are not marked (default option).
The default is keep, and tapping a photo marks it for deletion — so the
decision is visible as a selection against a calm kept backdrop, rather than
every photo wearing a binary badge.

## Scan interaction

A single calm, quiet loading state — a short line of text and a gentle
progress indicator. No phase-by-phase chatter ("copying the database",
"reading assets", "grouping near-duplicates", "computing hashes"). Those
phase names are technical jargon the user must never see.

## Commit interaction

A single "Delete N marked photos" button. No separate confirmation step — the
button itself is the action. Cmd+Delete triggers the same commit as the button.
The commit happens in place: the review stream stays mounted and keeps its
scroll position, deleted groups drop out, and one quiet status line above the
bottom bar reports the outcome (or skipped photos / a failed commit), clearing
on the next action. Photos go to Recently Deleted, recoverable in Photos for 30
days.

## Pick-library interaction

A single centered "Choose photo library…" button on a quiet onboarding
screen — no hero text, no explanatory paragraph, no status pills, no
"copying the database" chatter. Just the button and a short one-line
description of what the app does.
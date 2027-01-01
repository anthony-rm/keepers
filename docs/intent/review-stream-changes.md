# Keepers — review stream changes

Confirmed 2026-12-19. Four review-stream changes. No new screens.

## 1. Commit stays in place

"Delete X photos" keeps the review stream mounted: the moving-to-Recently-Deleted
indicator overlays the stream, deleted groups drop out, scroll position is
preserved, and the top visible card is anchored if a card above it disappears
(if that card is gone too, the nearest survivor below takes its place). The
Done screen, "Keep reviewing" and "Start over" are removed. One quiet status
line above the bottom bar reports the outcome, skipped photos, or a failed
commit and clears on the next action.

## 2. Cmd+Delete commits

Triggers the same commit as the button, from the review stream or preview,
accepting both
Cmd+Backspace (keyCode 51) and Cmd+ForwardDelete (keyCode 117). No-op while the
commit button is disabled — protections and the bottom-bar blocker line are
unchanged.

## 3. Shuffle button

A word-labeled "Shuffle" button in the bottom-bar controls cluster. Each press
produces a fresh random order, keeping the focused group in view if one exists
(otherwise the stream returns to the top). Not persisted: relaunch or rescan
returns to newest-first.

## 4. Already-seen memory

A group is marked as seen (the green ring) only when the user has actually
studied it, never from a quick scroll-by:

- time: its card is substantially on screen (at least 60% of the card, or of
  the viewport for a card taller than it) and stays put for 2 s with the app
  active and the stream at rest. Every scroll/layout report resets the clocks,
  and the ticker only runs while nothing moves; preview, inspector, Parameters,
  Before You Move and Move History pause it;
- interaction: marking/unmarking a photo, unlocking a protected one, Keep
  Only, Keep All, clearing marks, opening the preview, opening Why, or Finish
  all mark the group as seen at once.

Seen memory is durable and separate from marks: a snapshot of the group's
exact members and each member's content revision is stored in `session.json`.
It survives relaunches, rescans, unrelated library changes and its own
fail-closed mark clearing; a group is proposed again only when its membership
shares no exact saved snapshot, when a member's content revision changed
(edited, different pixels, different capture date), or when the user
explicitly Unfinishes it.

Finish stays explicit: the Finish/Unfinish button and the "Unfinished only"
filter use the finished state, so a merely seen group still offers Finish.
Order: unseen first, seen at the bottom; Shuffle shuffles within each bucket,
so seen groups still sink. The sink-reorder is applied at stable moments only
— relaunch, Refresh, sensitivity re-cluster, Shuffle pressed, jump to next
unfinished group (Cmd+Opt+N), Finish/Unfinish, and undoing "group finished".
Marking seen never moves cards under the reader. Continuous scrolling never
moves cards. Marking every photo for deletion never hides a group before
commit.

## Constraint

Invariant 6 holds — controls stay words and rails, no counts or metadata (beyond
the existing "N of M" and delete button count).

## Out of scope

No new screens, no confirmation modal, no ranking, no change to
grouping/membership or plan rules, no persistence of shuffle order.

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

## 4. Reviewed memory

A group counts as reviewed when finished explicitly with Finish (the green
ring) or when the user has scrolled past it (the card was visible and its
bottom edge moved above the viewport top). Stored in `session.json` across
relaunches. Order: unreviewed first, reviewed at the bottom; Shuffle shuffles
within each bucket, so reviewed groups still sink. The sink-reorder is applied
at stable moments only — relaunch, Refresh, sensitivity re-cluster, Shuffle
pressed, jump to next unfinished group (Cmd+Opt+N), and undoing
"group finished". Continuous scrolling never moves cards. "Unfinished only"
hides groups finished with Finish; marking every photo for deletion never
hides a group before commit. Scrolled-past memory still sinks cards but
does not hide them.

## Constraint

Invariant 6 holds — controls stay words and rails, no counts or metadata (beyond
the existing "N of M" and delete button count).

## Out of scope

No new screens, no confirmation modal, no ranking, no change to
grouping/membership or plan rules, no persistence of shuffle order.

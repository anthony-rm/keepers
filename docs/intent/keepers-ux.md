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

## 2026-12-21 amendment — Parameters window

The whole controls cluster moved out of the review bar into a **Parameters
window** (standard app Settings slot, `⌘,`, and a single word-labeled
Parameters button in the bar). The review bar now holds only that button and
the commit button — the calm review surface stays free of settings.

The Parameters window follows the Shrinkers pattern: defaults are simple and
safe for average users, while power users can opt into fine-tuning.

- **Grouping:** a five-stop Strict … Loose slider with the current stop named.
- **More matches:** Include screenshots and Include copies.
- **Review:** Album, Order (Newest, Oldest, Largest groups, Shuffled),
  Unfinished only, Bursts only.
- **Fine-tuning (optional, off by default):** Likeness threshold, Time reach,
  and Burst slack sit behind per-control enable toggles with numeric readouts
  (the Shrinkers override-slider pattern). They layer on top of the chosen
  grouping preset, are clamped defensively, and join the session fingerprint
  like any other grouping setting.
- **Reset to Defaults:** puts grouping, passes, overrides, review filters,
  order, and album back to defaults in one click.
- **Safety:** nothing in the window deletes anything; the commit button remains
  the only action that moves photos. The window closes with Done or Esc; while a
  re-cluster or background pass runs, the parameters pause with the same calm
  status line shown over the review.

## 2026-12-20 amendment — completing the experience

Six additions, all under the same words-only rule for the review surface:

- **Album picker.** Narrow the review to one album (or "All albums"). The
  menu lists album titles, never asset counts. The choice persists across
  launches like the other review-bar controls.
- **Bursts only.** A checkbox in the controls cluster that keeps only groups
  containing a burst. Presentation only; never changes grouping or the plan.
- **Photo preview.** Space opens a smooth full-window preview on the focused
  photo; ← / → move through the photos of its group, ↑ / ↓ jump to the first
  photo of the previous / next group, Return marks or unmarks the shown photo
  without closing the preview, and Space or Esc closes it. The old Compare
  window and its Flicker / Overlay / Motion / Burst-only features are removed —
  there is one simple preview, one photo at a time.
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
menu; the review bar, tiles and preview still show no counts, totals
or byte figures (the preview keeps only the sanctioned "N of M" position).
Photos without a reported size count toward the photo total
and are left out of the space estimate, and the panel says so. The panel
also estimates, roughly, the storage that keeping one photo per group of the
current scan would free — a conservative floor from the sizes Photos reported,
with unmeasured photos left out and noted, and the largest measured member of
each group assumed kept. The estimate writes nothing to the library.

## 2026-12-25 amendment — review inspectors, move wording, Leave Alone

The default review surface does not change: photos, the quiet “N of M”
position, and word-only controls. Four explicit, user-opened surfaces carry
detail that invariant 6 otherwise keeps out of the stream:

- **Why This Group / Compare inspector.** A group card’s Why button opens one
  sheet with the plain-words explanation (kind, confidence word, signals, and
  any Favorite / Edited / Hidden / Video members) and every member side by
  side with capture date, dimensions, reported size and protection words.
  Clicking a card toggles its mark. Nothing is shown inline on the stream.
- **Before You Move.** A read-only sheet reachable from the File menu and from
  a review-bar button shown while any deletion mark exists. It reports groups
  affected, photos moving, photos staying, protected photos left in place,
  blocked marks, and the space the marked photos occupy when sizes are
  reported. It has no commit button; the commit button stays the only action
  and there is still no confirmation modal.
- **Parameters filters.** “Certain matches only” narrows the stream to
  high-confidence groups. “Leave Alone” adds user protections: photos in any
  album or named albums, and quiet date ranges. Groups containing a protected
  photo are hidden from review and excluded from savings; a matching mark is
  blocked at commit and re-checked live. No protection ranks a keeper and no
  protection is overridable per photo.
- **Move wording.** The commit button says “Move N photos”; the tooltip,
  shortcut help and How Keepers Works say that Photos moves them to Recently
  Deleted, recoverable for 30 days. “Delete” is reserved for describing what
  Photos does after the user empties Recently Deleted.

## Out of scope

- No separate confirmation modal (except the one destructive housekeeping
  action, "Forget saved decisions")
- No separate result screen after a commit — the review stream stays in place
  with one quiet status line in the bar
- No dry-run
- No per-item override toggles
- No other visible settings panel — the Parameters window holds every grouping
  and review parameter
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
# Review controls plan (grilled & signed 2026-11-16)

Six decisions, confirmed by the user, that this change implements. The UX
intent doc is amended alongside (controls cluster + menu commands allowed;
every "no technical metadata" rule stays).

1. **Close Library** — File menu, no shortcut (Cmd+W stays the window's).
   Semantics = today's "Start over": back to onboarding, cached enumeration
   dropped, session file *kept*. An auto-resume suppression flag is required:
   onboarding's `.task` re-enters `resumeIfPossible()` on appear, which would
   otherwise re-open the library immediately.

2. **Refresh Scan** — File menu, Cmd+R, review only. Drops the cached
   enumeration (genuine re-enumeration; the change token handles staleness)
   and re-clusters. `scan()` closes an open compare sheet first.

3. **Forget saved decisions** — File menu, enabled when `session.json`
   exists; standard confirm alert (one tap). Deletes `session.json` only —
   `DeletionLog.json` is the append-only recovery audit and is never
   deletable from the UI. Clears in-memory marks/overrides/finished groups,
   keeps groups on screen, never rescans.

4. **Sensitivity slider** — 5 discrete stops replacing the 3-way picker.
   Ladder (tight s / loose s / print distance), log-interpolated between the
   Task-10 calibrated anchors:

   | stop | tight | loose | print | rawValue |
   |---|---|---|---|---|
   | 1 | 4 | 20 | 0.35 | `closer` (Look closer) |
   | 2 | 6 | 35 | 0.44 | `slightly-closer` |
   | 3 | 10 | 60 | 0.55 | `normal` (default) |
   | 4 | 17 | 120 | 0.64 | `slightly-wider` |
   | 5 | 30 | 240 | 0.75 | `wider` (Look wider) |

   GPS (100 m) and pair-ratio (0.5) constant. UI label "Grouping" with end
   labels "Strict"/"Loose" (renamed from "Closer"/"Wider" — the old words
   read as *distance to the subject*, which is not what the control does),
   no tick labels, no numbers (invariant 6). Applied on drag end, never
   per-tick. Stop cost is the same ~0.6 s re-cluster as the picker.

   **Persistence bug fixed with it:** `sensitivity` resets to `.normal`
   every launch and the saved session's sensitivity is never read back, so
   any user who moves off normal permanently reads "these groups changed"
   on relaunch. The chosen stop now persists (UserDefaults, app layer) and
   is passed into `KeepersFlow` before the first scan builds its
   fingerprint.

5. **Tile zoom** — no on-screen control. View > Bigger (Cmd+=) / Smaller
   (Cmd−), five steps 96/132/168/216/264 pt, 132 default, disabled at the
   ends, persisted (UserDefaults). Compare ignores zoom. Shrinking reuses the
   cached image; growing re-requests bigger pixels automatically.

6. **Blur fix (root cause, not a slider)** — tiles request PhotoKit pixels
   `aspectFit` into a square but *draw* with fill-cropped squares, so every
   non-square tile is upscaled on its short edge (~75% for 4:3, ~56% for
   16:9); tiles also hardcode displayScale 2. Fix: tile requests switch to
   PhotoKit `.aspectFill` (true center-crop at full requested resolution)
   and read the real `\displayScale`. Compare stays aspectFit. The
   feature-print comparer keeps its own 240 px fit request — golden parity
   and the screenshot pass untouched.

**Scope fence:** engine clustering semantics unchanged (ladder is additive;
anchor raw values preserved so saved sessions decode). No Python changes, no
golden fixture regeneration. `DeletionLog.json` untouchable.

**Verification:** `./scripts/verify_swift.sh` at every slice (boundaries,
build, tests); new tests for the ladder, refresh/close/forget flow methods,
and session-file removal. Hands-on checks owed by the user at the end:
eyeball stream sharpness at every zoom step; live menu/slider behaviour on
the real library via a fresh `build_swift_app.sh` build.

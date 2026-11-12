# Implementation Plan: Keepers — Swift/SwiftUI rewrite

Recreate Keepers as a native macOS app: one SwiftUI process, PhotoKit as the
only library interface, the proven grouping/plan engine ported to a pure
Swift package. Everything the current app guarantees — Photos is the only
writer, deletion lands in Recently Deleted, favorites/edited/hidden/videos
are protected, no automatic keeper ranking, no visible metadata — carries
over unchanged as hard invariants.

Companion files: [`evidence.md`](evidence.md) (probe outputs backing every
API claim), [`todo.md`](todo.md) (the task checklist). The existing
Python-app plans in `../plan.md` and `../todo.md` are untouched; they belong
to the Python app until this rewrite ships.

## What this plan deliberately keeps from the current app

- The safety architecture: read-only, fail-closed, protection rules, plan
  validation as a pure function, deletion log.
- The grouping algorithm (time-window anchor + corroborating signals,
  tight/loose passes, deterministic order).
- The UX contract (`docs/intent/keepers-ux.md`): no metadata, one calm
  loading state, kept-is-unmarked, one commit button, Recently Deleted
  explained once.
- The session-state fingerprint idea (`keepers/progress.py`): decisions keyed
  by settings + group membership, so a rescan doesn't silently strand them.

## What dies in the rewrite (verified unnecessary — see evidence.md)

| Current subsystem | Replaced by | Evidence |
|---|---|---|
| `triphotos/reader.py` schema introspection | `PHAsset` properties | §1 |
| `triphotos/copy_db.py` + Full Disk Access | nothing — PhotoKit needs no FDA | §6 |
| `keepers/hashing.py` derivative-path globbing | `PHImageManager` thumbnails | §5 |
| `keepers/verifier.py` + `verifier.swift` + swiftc-at-runtime | live `PHAsset` state in-process | §1 |
| `keepers/helper.py` + `photokit_helper.swift` + runtime bundle build/signing | in-process `performChanges` | §3 |
| Flask + pywebview + random port + JS bridge | SwiftUI | §7 |
| `analysis.json` (19–65 MB) as the review model | in-memory structs + small persisted session file | — |

## Architecture decisions

1. **Swift Package layout, two targets + one thin app.**
   - `KeepersCore` (pure Foundation; no Photos, no SwiftUI): AssetSnapshot,
     grouping, feature-print comparison abstraction, plan model, session
     fingerprint. Fully unit-testable like `triphotos/` is today.
   - `KeepersPhotoKit` (imports Photos): asset loading (`PHFetchResult` →
     `[AssetSnapshot]`), thumbnails, live state, deletion. Protocol-fronted
     so Core and tests never touch PhotoKit.
   - `KeepersApp` (SwiftUI): views, view models, app lifecycle. Thin.
2. **macOS 13 Ventura minimum.** Everything the plan needs typechecks at
   `-target arm64-apple-macos13.0` (evidence §1–§5). Features gained by
   requiring 13: persistent change tokens (evidence §2). Nothing older
   blocks a lower target if the user wants it.
3. **Deletion is in-process PhotoKit, no helper, no undo registration.**
   `PHPhotoLibrary.performChanges` with `deleteAssets` (evidence §3).
   macOS has no `shouldRegisterUndo` — Recently Deleted (30 days) is the
   safety net, exactly as today, and the copy says so.
4. **Live state is a fetch, not a subprocess.** At commit time, re-fetch each
   marked asset and re-check favorite/hidden/hasAdjustments/exists. The
   "verifier unavailable → typed 'i understand'" gate disappears because the
   in-process fetch can only fail if PhotoKit itself is unavailable, in which
   case the delete can't run either — a single honest error, not a degraded
   mode.
5. **Similarity = Vision feature prints (macOS 13+), not pHash.**
   `VNGenerateImageFeaturePrintRequest` + `computeDistance` (evidence §4)
   replaces the PIL/imagehash pipeline: better at "same thing, different
   angle", no HEIC decode problem, ANE-accelerated. The distance threshold is
   an unverified number until Task 10 calibrates it on the real library.
6. **No settings panel.** Three named sensitivities — Look closer / Normal /
   Look wider — mapping to (tight 4/loose 20), (10/60), (30/240) seconds and
   print-distance thresholds calibrated per mode. Exposing raw numbers was the
   one place the current UI breaks its own no-jargon contract.
7. **UI: chronological scrolling session.** A vertical stream of group cards
   replaces the one-group-at-a-time queue. Tap a photo to mark it (red mark,
   kept photos unmarked — the current app's best idea, kept exactly).
   Fullscreen compare mode (Space/Enter/arrows) survives as the keyboard
   flow. Fixed bottom bar: "N marked — Delete". Chronological order, not
   confidence order (confidence never surfaces in the UI — existing
   invariant). LazyList with `PHImageManager` thumbnails; groups render as
   they come, so a partial analysis is already usable.
8. **Progressive scan.** PhotoKit enumeration is fast; feature prints for
   candidate pairs run on a task group with progress ("Preparing your
   library"). No phase chatter (existing invariant).
9. **Session persistence = fingerprint + JSON in Application Support.**
   Same shape as today's review.json/progress.py, but surviving rescans when
   the fingerprint matches, and surfacing "library changed — review again"
   via persistent change tokens when it doesn't (evidence §2).
10. **System Photos library only, by decision.** PhotoKit targets the
    system library; arbitrary `.photoslibrary` picks are out of scope.
    Multi-library triage, if it ever comes up, is what the Python app stays
    installed for.
11. **Packaging: SwiftPM-built binary + script-assembled .app + ad-hoc
    signing, permanently.** No Apple Developer account, by decision:
    no Developer ID, no notarization, ever. `swift build -c release`
    produces the binary; the bundle script copies it plus Info.plist with
    the photo-library usage strings and ad-hoc `codesign` signs it. The app
    ships the way it runs locally — Gatekeeper is not a factor for a
    self-built binary the user builds with `scripts/build_swift_app.sh`.
    If it's ever shared as a DMG, recipients build it themselves from the
    repo (the build script is the distribution format).
12. **The Python app keeps running during the rewrite.** New code lives in
    `keepers-swift/` at the repo root; nothing under `keepers/` or
    `triphotos/` is touched until the Swift app's commit flow is proven on a
    sacrificial library, then a final task flips the README/AGENTS pointers.

## Porting map (what becomes what)

| Current (Python) | New (Swift) | Note |
|---|---|---|
| `reader.py` `Asset` | `AssetSnapshot` struct | mediaSubtypes replaces screenshot heuristics (evidence §1) |
| `grouping.py` `GroupingSettings/_cluster/_signal_report/group_assets` | `KeepersCore/Grouping.swift` | verbatim port; pHash signal → printDistance signal |
| `hashing.py` | gone (per-pair feature prints, memoized per session) | no cross-session hash cache — prints are cheap and re-derived; revisit if scan proves slow |
| `plan.py` `build_plan` + violations + overrides | `KeepersCore/Plan.swift` | verbatim port incl. the "full-group slip doesn't block other groups" rule |
| `review.py` `ReviewModel` | `SessionStore` + view models | fingerprint + selections + marked groups |
| `progress.py` `analysis_fingerprint` | `SessionFingerprint` | same idea: settings + group membership |
| `deleter.py` `Committer` | `KeepersPhotoKit/Deleter.swift` | guards → live re-check → batched `performChanges` → log |
| `live_state.py` | `LiveState` enum | still fail-closed |
| `deletion-log.json` | `DeletionLog.json` | same accountability, one entry per commit |
| `ui/index.html` | SwiftUI views | UX contract docs/intent/keepers-ux.md applies as-is |

## Feasibility evidence

See [`evidence.md`](evidence.md). Summary: every Photos/Vision API claim
typechecks against the macOS 13 target on this machine (SDK 27.2); two
review-round claims were **corrected by probing**: no undo registration on
macOS (§3) and `import AppKit` is required for the thumbnail overload (§5).
Unverified: feature-print distance thresholds and large-library scan
performance — both are measured by Tasks 3 and 10 before anything depends
on their values.

## Task list

(Numbered tasks with acceptance criteria, verification, and dependencies live
in [`todo.md`](todo.md). Order = dependency order; do not reorder across
phases.)

### Phase 0 — Scaffold (S, M)
- Task 1: SwiftPM workspace scaffold (`keepers-swift/`, three targets,
  `swift test` runs an empty passing suite, CI-style script).
- Task 2: `AssetSnapshot` + `LibraryLoader` protocol; fixture-based snapshot
  tests (the Swift analog of `tests/fixtures/` DBs).

### Checkpoint A — Foundation
`swift build && swift test` green; no PhotoKit dependency outside
`KeepersPhotoKit`.

### Phase 1 — Engine port (M, M, S)
- Task 3: Port `grouping.py` → `Grouping.swift` with the existing Python
  test cases translated as the spec; golden tests against current output on
  the real 13.5k library (run the Python engine once, diff groups).
- Task 4: Port `plan.py` → `Plan.swift` including all violation codes and
  the revert rules; port the test suite semantics.
- Task 5: Port the fingerprint + `SessionStore` (load/save/stale-detect).

### Checkpoint B — Engine parity
Golden-test parity with the Python engine on the real library (group
membership identical for identical settings; plan outcomes identical for
identical selections).

### Phase 2 — PhotoKit layer (M, M)
- Task 6: `PhotoKitLibraryAdapter` — fetch to snapshots, thumbnails (with
  the AppKit import), in-session change observer.
- Task 7: `LiveStateChecker` + `Deleter` — commit-time re-check, batched
  delete, deletion log, guard: never delete a whole group, always the last
  keeper rule.
- Task 8: Bundle script (`scripts/build_swift_app.sh`) — `.app` assembly,
  Info.plist usage strings, ad-hoc signing, launch smoke test.

### Checkpoint C — Real deletion proven
On a sacrificial library (the probe image pattern the Python app already
used): verify → delete → confirm Recently Deleted → restore. This is the
gate that flips "rewrite" from plan to product.

### Phase 3 — UI (M, M, S)
- Task 9: App scaffold + onboarding (authorization request, one button, one
  line — the intent doc's pick screen, minus the picker: PhotoKit works on
  the system library, no `.photoslibrary` selection needed on first cut).
- Task 10: Progressive scan pipeline + feature-print calibration on the real
  library; distance thresholds recorded per sensitivity mode in code.
- Task 11: Review session UI — scrolling group cards, mark-on-tap, bottom
  bar, fullscreen compare mode with keyboard flow.
- Task 12: Commit sheet + outcome card ("N photos moved to Recently
  Deleted — restore for 30 days"), skipped-item reporting in plain words.

### Checkpoint D — End-to-end on the real library
Manual: open → authorize → scan → review → mark → delete → restore from
Recently Deleted. Same bar as the Python app's Task 16 (still unchecked
there).

### Phase 4 — Harden & land (S, S)
- Task 13: Settings persistence + sensitivity control + "library changed,
  review again" via persistent change tokens.
- Task 14: Accessibility & keyboard pass (focus, VoiceOver labels, reduced
  motion), porting the intent of the current `tests/test_accessibility.py`.
- Task 15: README/AGENTS flip + deprecation note for the Python app; keep
  the Python tree runnable in place (it remains the reference engine for
  parity checks).

## Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Feature-print threshold mis-groups (misses or floods) | High | Task 10 calibrates on the real library before the UI depends on it; time-window + burst/GPS signals dominate, prints only corroborate — same hierarchy as today |
| iCloud-optimized assets have no local pixels for prints | Med | `isNetworkAccessAllowed` thumbnails (verified, §5); if offline, that group gets time+burst confidence only — never a crash, never a silent skip |
| PHFetchResult enumeration slow on 100k+ libraries | Med | Task 3 benchmarks on the real library first; enumeration happens once per session; PhotoKit fetches are indexed by creationDate |
| Limited photo access (.limited) changes the asset set | Med | Treat like "library changed": re-fingerprint and surface "review again"; never apply saved decisions onto a different asset set (same rule as the current stale-detection) |
| No Apple Developer account (resolved) | — | Ad-hoc signing permanently; `scripts/build_swift_app.sh` is the distribution format |
| Sandboxed vs non-sandboxed PhotoKit behavior differs | Low | Ship non-sandboxed first (like today); the app reads only via PhotoKit, so no FDA/TCC entanglements either way |
| Undo expectation ("Cmd-Z should undelete") | Low | Copy states the 30-day Recently Deleted path once, quietly — same as the current app; macOS genuinely has no undo registration (§3) |

## Resolved decisions (from the user)

- **No Apple Developer account, permanently.** Ad-hoc signing only; the
  build script is the distribution format. Nothing in the task list
  depends on notarization.
- **System Photos library only.** No `.photoslibrary` picker in the Swift
  app; the Python app remains installed if a non-system library ever needs
  triaging.
- Should the Swift app ever read `Photos.sqlite` opportunistically (e.g.
  for exact byte counts in the commit summary)? Default: no — "N photos"
  is the number the UX contract wants anyway. (Not blocking; revisit only
  if the user asks for a "space freed" figure.)

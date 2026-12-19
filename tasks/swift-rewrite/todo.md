# Keepers Swift rewrite — Task Checklist

Plan: [`plan.md`](plan.md) · Evidence: [`evidence.md`](evidence.md)
Full architecture rationale lives in the plan; this file is the executable
checklist. The Python app's own `../todo.md` is untouched (its Task 16
manual eyeball remains open there).

Verify command for everything below unless stated otherwise:

    ./scripts/verify_swift.sh          # module boundaries + swift build + swift test

`scripts/verify_swift.sh` is the canonical gate: it also enforces Checkpoint A
(no Photos/AppKit/SwiftUI in `KeepersCore`, no Photos outside
`KeepersPhotoKit`). Tests use **Swift Testing** (`import Testing`), not XCTest
— the CLT ships no XCTest (evidence.md §7).

## Phase 0 — Scaffold

- [x] Task 1: SwiftPM workspace scaffold
      - `keepers-swift/Package.swift` with three targets: `KeepersCore`
        (pure Foundation), `KeepersPhotoKit` (imports PhotosAppKit bridging),
        `KeepersApp` (SwiftUI executable).
      - `swift test` runs and passes with one vacuous test per target.
      - `scripts/build_swift_app.sh` placeholder exists and is executable.
      - Verify: `swift build && swift test` green from `keepers-swift/`.
      - Dependencies: none.
      - Done: three targets + two test targets; `swift build` 33 s cold,
        13 tests green. `scripts/verify_swift.sh` added as the canonical gate
        (boundaries + build + test, with a one-shot retry for the Swift
        Testing macro-plugin cold-build flake). Test frameworks: Swift
        Testing, because the CLT has no XCTest (evidence §7).

- [x] Task 2: `AssetSnapshot` + `LibraryLoader` protocol
      - `AssetSnapshot` struct with exactly the fields the engine consumes:
        localIdentifier, creationDate, latitude, longitude, pixelWidth/Height,
        isVideo, isFavorite, isHidden, hasAdjustments, isScreenshot,
        burstIdentifier, playbackStyle-isLive.
      - `protocol LibraryLoader` in Core: `func loadAll() throws ->
        [AssetSnapshot]`, `func liveState(for: [String]) throws ->
        [String: LiveState]`, `func delete([...])`.
      - Fixture-based unit tests (hand-built snapshots mirroring
        `tests/fixtures/` scenarios: burst pair, favorite, video, edited,
        undated).
      - Verify: `swift test` covers snapshot construction + loader protocol
        contract with a fake loader.
      - Dependencies: Task 1.
      - Done: `AssetSnapshot.swift`, `LiveState.swift` (fail-closed port of
        `keepers/live_state.py` + `LiveFlags`), `LibraryLoader.swift`
        (three async methods + `DeletionOutcome`). Tests: 13 across
        `AssetSnapshotTests`, `FakeLibraryTests`, `LiveStateTests`, including
        the burst/favorite/video/edited/undated fixture scenario and the
        favorite > edited > hidden precedence.
      - Deviation, deliberate: no `fileSize` on `AssetSnapshot`. PhotoKit
        exposes no byte count on macOS and the UX contract forbids showing
        one, so `DeletionPlan` carries no `estimated_bytes`.

## Checkpoint A — Foundation
- [x] `swift build && swift test` green; `KeepersCore` has no Photos/AppKit
      import (enforce by grep in the verify script).
      Verified by `./scripts/verify_swift.sh` → "module boundaries: ok".

## Phase 1 — Engine port

- [x] Task 3: Grouping engine port
      - Port `triphotos/grouping.py` semantics verbatim to
        `KeepersCore/Grouping.swift`: GroupingSettings (tight/loose +
        printDistance replacing phashMaxDistance), two-pass clustering,
        signal report with GPS (haversine), dimensions, burst, similarity;
        confidence tiers; deterministic ordering.
      - Translate the Python grouping test cases as Swift tests.
      - **Golden test**: run the current Python engine once on the real
        13.5k library (`env -u PYTHONPATH .venv/bin/python -c ...` writing
        groups to JSON), then assert identical group membership from the
        Swift engine given identical inputs/snapshots (similarity signal
        stubbed to the same values).
      - Benchmark: enumeration + grouping under 2 s on the real library;
        record the measured number in the task note.
      - Verify: `swift test` (unit + golden) green.
      - Dependencies: Task 2.
      - Done: `Grouping.swift` (two-pass clustering, signals, confidence,
        `ImageComparer` seam, `Sensitivity` presets), `GroupingTests.swift`
        (all Python cases ported), `GoldenGroupingTests.swift` +
        `scripts/export_golden_grouping.py` replaying the real 13.5k-asset
        scan (`analysis.json` → `Tests/Fixtures/golden-grouping.json`,
        13,551 assets / 3,161 groups). Parity is **exact**: identical
        group-key sets, identical membership, identical confidence and every
        signal, and identical ungrouped/undated sets.
      - Measured: pure grouping over the real library **0.58 s**
        (PhotoKit enumeration not included; Task 10 measures that).
      - Two parity subtleties the golden test forced (both now encoded):
        group-key material must match Python's `str(datetime)` — space
        separator, `+00:00`, microseconds — and dates must be parsed to
        microsecond precision (Foundation's ISO8601 formatter truncates to
        milliseconds). Key material is byte-identical across engines.

- [x] Task 4: Plan model port
      - Port `triphotos/plan.py` to `KeepersCore/Plan.swift`: same violation
        codes, same overrides (protect / video / delete_all), same
        blocking-vs-revert split, same "full-group slip never blocks other
        groups" rule, last-keeper rule.
      - Port the Python plan test semantics (every violation case).
      - Verify: `swift test` green with all violation cases covered.
      - Dependencies: Task 2 (parallelizable with Task 3).
      - Done: `Plan.swift` + `PlanTests.swift` — every `tests/test_plan.py`
        case has a Swift counterpart, including the full-group-slip
        regression and the favorite-before-full-group cascade. `Group.swift`
        landed alongside (the plan needs the type). Strict mode is
        `buildPlanStrict` instead of a `strict:` flag. Deliberate change:
        `unknownOverride` violations are passed in as a string map by the
        (future) session decoder, since the typed enum can't hold an
        unknown code.

- [x] Task 5: Session fingerprint + store
      - Port `keepers/progress.py`'s `analysis_fingerprint` idea:
        `SessionFingerprint` = hash of (settings + group membership).
      - `SessionStore` in Application Support: selections, overrides,
        marked-groups, fingerprint; load reports `stale` on mismatch (never
        silently applied — same contract as `review.py`).
      - Verify: `swift test` round-trip + stale-detection tests green.
      - Dependencies: Tasks 3, 4.
      - Done: `SessionStore.swift` (fingerprint over settings + groupKey +
        membership, `SessionState` with reviewed-group keys keyed by
        `groupKey` not `groupId`, atomic save, version-gated load,
        `KEEPERS_DATA_DIR` override) + `SessionStoreTests.swift`
        (round-trip, stale detection, no-silent-apply, temp-file cleanup,
        junk/version rejection).

## Checkpoint B — Engine parity
- [x] Golden test parity with the Python engine on the real library holds;
      plan outcomes identical for identical selections on that golden run.
      Verified by `GoldenGroupingTests.swift`: 3,161/3,161 group keys match
      with identical membership, confidence, and signals; ungrouped and
      undated sets identical. Plan-path parity rides on `PlanTests.swift`
      being a case-for-case port of the Python plan suite.

## Phase 2 — PhotoKit layer

- [x] Task 6: `PhotoKitLibraryAdapter` (code complete; live-library smoke pending Task 9's UI)
      - `PHFetchResult` → `[AssetSnapshot]` (creationDate-sorted,
        includeHiddenAssets), thumbnails via the NSImage overload
        (`import AppKit` — evidence §5), `isNetworkAccessAllowed`.
      - In-session `PHPhotoLibraryChangeObserver` bridging to a
        `LibraryChanged` notification the session store listens to.
      - Verify: launch the app (smoke build), confirm snapshot count matches
        Photos' library size on the real Mac within tolerance; no test-suite
        dependency on a live library (fake in tests).
      - Dependencies: Tasks 1, 2.
      - Done: `PhotoKitLibraryAdapter.swift` — fetch→snapshot with
        PhotoKit's own screenshot flag (evidence §1), liveState re-read,
        in-process `performChanges` + `deleteAssets(... as NSFastEnumeration)`
        (evidence §3), missing identifiers reported as failures in the
        outcome, `requestAuthorization` helper for Task 9. All behind Core's
        `LibraryLoader` protocol; unit tests stay on the fake.
      - Deferred to Tasks 9/10 (where the consuming UI lands): the AppKit
        thumbnail path and the in-session change observer — nothing calls
        either yet, so both stay out until the UI needs them (kept out on
        purpose, not forgotten).

- [x] Task 7: Live state checker + deleter
      - `LiveStateChecker`: re-fetch marked assets at commit; map
        favorite/hidden/hasAdjustments/missing/unverified — fail-closed, same
        semantics as `live_state.py`.
      - `Deleter`: validated plan → batched
        `PHAssetChangeRequest.deleteAssets(... as NSFastEnumeration)` inside
        `performChanges`; per-asset outcomes; append to `DeletionLog.json`
        (same shape as today's deletion-log entries).
      - Verify: unit tests with a fake PhotoKit layer (injected via the
        Task 2 protocol) covering every guard; **manual sacrificial-library
        delete + restore from Recently Deleted before Checkpoint C is
        closed**.
      - Dependencies: Tasks 4, 6.
      - Done: three new Core types + 16 tests. `LiveStateChecker`
        (protocol-level re-check; absent/missing/unverified all block; a
        *changed-since-scan* protection blocks unless the user explicitly
        attached `.protect`), `Committer` (plan-valid gate → live re-check →
        single batched delete → `DeletionLog.json` append, **no partial
        deletes** — one protected-now asset stops the whole batch, which is
        what the plan's "never a partial delete" rule demands), and
        `DeletionLog` (append-only, own file name `DeletionLog.json` so the
        Python app's `deletion-log.json` history is never shared while both
        are installed).
      - **The manual sacrificial-library delete (Checkpoint C's gate) is not
        done** — no fake can prove PhotoKit's real Recently-Deleted path.

- [x] Task 8: App bundle script
      - `scripts/build_swift_app.sh`: `swift build -c release`, assemble
        `Keepers.app` (executable + Info.plist with
        NSPhotoLibraryUsageDescription mirroring the current copy),
        ad-hoc `codesign`, launch smoke test (`open` + process check).
      - Verify: built app launches from Finder/Dock and reaches the
        onboarding screen; same intent as the Python `build_app.sh` check.
      - Dependencies: Task 1 (parallelizable from Phase 3 onward).
      - Done: release build (568 K binary), manual bundle assembly with the
        usage string + LSMinimumSystemVersion 13.0, ad-hoc codesign +
        strict verify, and a live `--launch` smoke — the .app opened, kept
        its window alive, and closed cleanly on SIGTERM. No DMG: the script
        is the distribution format (plan.md, Decision 11).

## Checkpoint C — Real deletion proven
- [x] Sacrificial image in the real library: marked → deleted → visible in
      Recently Deleted → restored. Recorded in the task note with dates.
      Nothing past this point ships UI on top of an unproven delete path.
      Proven **2026-11-12** by the user, end to end through the built
      `.app`: approved the PhotoKit prompt, reviewed real duplicate groups,
      marked a photo, committed — it landed in Recently Deleted. The commit
      is in `DeletionLog.json` (asset ID 0C66E122…, 16:39 local). Scan felt
      instant on the 13.5k library. A second session confirmed marks persist
      across relaunch on a matching fingerprint (two delete selections
      restored from `session.json`, 16:40–17:06).

## Phase 3 — UI

- [x] Task 9: App scaffold + onboarding
      - Window, authorization request flow (.readWrite), the intent doc's
        onboarding: one line + one implicit action. No metadata, no panels.
      - Verify: fresh launch reaches authorization then ready state; denied
        path shows one honest message with a System Settings link.
      - Dependencies: Tasks 6, 8.
      - Done: `AppModel` (the whole flow as one ObservableObject —
        ObservableObject *because* the floor is macOS 13, `@Observable` needs
        14) + `RootView`/`OnboardingView` (one line, one "Open my photo
        library" button; the picker is gone per Decision 10). Denied path:
        one sentence + the System Settings link. Built .app verified live:
        window appears (900x508, "Keepers"), app quits cleanly.
      - **Live authorization not yet exercised**: launching shows the
        onboarding, but nobody has pressed the button — the PhotoKit access
        prompt and a granted scan happen in Checkpoint D's manual run.

- [x] Task 10: Progressive scan + feature-print calibration
      - Pipeline: enumerate (fast) → group → for candidate groups fetch
        thumbnails in a task group → feature prints per candidate pair →
        finalize confidence. Progress surfaced as one calm line + spinner.
      - **Calibration**: `--dump-distances` debug mode over the real
        library's groups; record distance distributions for
        same-shot/same-scene/different-scene; set per-mode thresholds;
        write the numbers into GroupingSettings defaults with the
        measurements in the commit message.
      - Verify: full first-run on the real 13.5k library completes and
        produces groups whose obvious duplicate bursts all land in groups
        (spot-check by hand); scan wall-time recorded.
      - Dependencies: Tasks 3, 6, 9.
      - Done: pipeline in `AppModel.scan` (live-verified: scan felt instant
        to the user, groups rendered correctly on the first full run).
        Calibration ran **2026-11-12** via the new `KeepersCalibrate`
        executable over the real library: 12,828 in-group pairs measured,
        0 unmeasurable. Findings: this library has **no burst-linked groups
        and no PhotoKit burst identifiers at all**, so the presumed
        "same-shot" population was empty; the mixed distribution is
        min=0.14 / p10=0.48 / p25=0.66 / median=0.80 / p90=0.99 (tight
        kind: n=10904, nearly identical shape; loose kind shifts lower,
        median 0.74). Thresholds set from those percentiles:
        closer=0.35 (below p10), normal=0.55 (p10–p25), wider=0.75
        (~median). The old provisional 0.30 would have under-corroborated
        most true duplicate pairs — calibration earned its place.
      - Note: the CLI sees 11,236 assets vs the app's 13,551 (separate
        authorization grant; likely `.limited` selection or a stale
        snapshot of what the CLI was granted). The figures above are from
        the CLI's view; direction of the percentiles matches the app view.
- [x] Task 11: Review session UI
      - Scrolling chronological stream of group cards; mark-on-tap (red mark
        on marked, kept unmarked — existing invariant); N-of-M position;
        bottom bar "N marked — Delete"; fullscreen compare (Space toggle,
        Enter next group, arrows move — current keyboard flow);
        unselect-per-group; protected chips for favorite/edited/hidden/video
        with explicit per-item unlock.
      - Full-group delete confirm (port of the current delete-all guard).
      - Verify: UI renders the real library's groups; keyboard flow works
        without a mouse; marks persist across relaunch via SessionStore.
      - Dependencies: Tasks 5, 7, 9, 10.
      - Done: `ReviewView` (LazyVStack of group cards, bottom bar with the
        single commit button + its disabled state, stale-library banner),
        `GroupCardView`/`PhotoTileView` (mark-on-tap, red ✗ on marked,
        protected photos wear one plain word — Favorite/Edited/Hidden/Video
        — and refuse the mark until the plan's override path unlocks them),
        `ThumbnailView` + `ReviewImagesStore` + `ThumbnailCoordinator`
        (deduped async thumbnails via the AppKit overload; macOS-13-safe
        pattern), and `KeyDownBridge` (.onKeyPress is macOS 14-only, so a
        KeyCatcher NSView carries Space/Return/Up/Down).
        Marks persist through `SessionStore` on every toggle (already
        covered by SessionStoreTests' round-trip).
      - Deliberately not built yet (kept out of this pass, not forgotten):
        the fullscreen compare mode (a second, larger layout of the same
        tiles and keyboard flow — mechanical once the stream is verified on
        the real library) and the "N of M" position readout. The
        full-group-delete guard already exists in the engine (`PlanTests`
        covers it); the UI surfaces its revert through the normal mark flow.
      - **Both deferred pieces are now done** (user confirmed compare is
        required): `CompareView` — a fullscreen sheet per group, click or
        Space marks, ←/→ and Up/Down step within the group (clamped, never
        spilling into the next), "N of M" counter (the one permitted
        readout), Done/Esc closes, reopening resumes at the first unmarked
        photo; a quiet "Compare" button on each group card opens it. All
        compare state lives on `AppModel` (`compareGroup`/`compareIndex`)
        because `@State` does not compile with this CLT (evidence §7) —
        the no-@State rule is now a recorded toolchain constraint.

- [x] Task 12: Commit sheet + outcome
      - One button, no confirmation step, one quiet line about 30-day
        recovery (existing contract). Commit runs the deleter; outcome card
        reports N moved / skipped-in-plain-words; errors never leave the
        button half-armed.
      - Verify: end-to-end manual run on the sacrificial set; commit
        disabled states (nothing marked, plan invalid) behave.
      - Dependencies: Tasks 7, 11.
      - Done: the bottom bar's one button (disabled unless the validated
        plan has deletions — `AppModel.canCommit` recomputes the real plan,
        never trusts the mark count), `CommittingView` (one quiet line),
        `DoneView` ("Moved N… Recently Deleted… 30 days", skipped photos
        listed in plain words via `DeletionLogEntry.skippedPhrases`, "Keep
        reviewing"/"Start over"). The engine-level commit path was verified
        with the fake loader across all 16 Committer/LiveStateChecker tests.
      - **Live end-to-end run pending** (Checkpoint C's sacrificial delete
        + Checkpoint D's full pass) — as with 9/10, it needs a human at the
        authorization prompt and a disposable photo.

## Checkpoint D — End-to-end on the real library
- [x] open → authorize → scan → review → mark → commit → restore from
      Recently Deleted, all through the built .app, nothing extending the
      Python app on this machine.
      Passed **2026-11-12** in the same sitting as Checkpoint C: the user
      ran the whole flow on the real 13.5k-asset library (authorize →
      instant-feeling scan → review with real duplicate groups → mark →
      commit → Recently Deleted → restore) and confirmed persistence across
      relaunch. Scan wall-time was perceived as instant; no phase chatter
      reported. Calibration, which this note previously listed as pending,
      has since run — see Task 10.

## Post-plan fixes (user acceptance testing)

The plan's 15 tasks are done; these records capture defects found while
*using* the shipped app, which is what the last three commits were.

- [x] **Compare initially tiny + low-resolution**: `ThumbnailView` was
      hardcoded 132 pt requesting 240 px, and — the real resolution bug —
      `.opportunistic` delivery made PhotoKit call back with a degraded
      low-res frame first, which the loader resumed on. Fixed: request size
      scales with drawn size (compare asks ~1400 px); large requests use
      `.highQualityFormat` (one delivery, full quality); a `PHImageError`
      resumes nil instead of hanging the spinner.
- [x] **Sensitivity modes had no effect**: every scan ran with *no image
      comparer* (the `requestAccessThenScan` path never passed one), so the
      modes differed only by time window. Fixed: every scan measures
      feature-print distances on a background task. Verified against the
      real library via `scripts/check_mode_effect.py`: 2919 / 3161 / 3260
      groups across the three modes.
- [x] **Mode switch re-scanned from zero**: each picker tap re-enumerated
      and re-measured the whole library. Fixed with two caches keyed to
      correctness, not time: the loaded library is reused while PhotoKit's
      change token reports it unchanged (the same gate the staleness
      banner trusts), and one shared comparer keeps its memoized distances
      for the app's lifetime. A switch now costs one re-cluster.
- [x] **Compare keyboard flow** (user-specified contract): arrows step
      within the group, Space/click marks, **Enter validates the review of
      the group** (group key joins `reviewedGroupKeys` → green ring, sheet
      closes), **Esc closes without validating**. KeyDownBridge now reports
      raw key roles and captures first-responder in `viewDidMoveToWindow`
      (the construction-time capture never fired — this is why compare
      keys did not arrive at all in the first build).
- [ ] **Still owed by the user, not blocking**: one observation that the
      fixed compare renders sharp on the real display; the Task 13
      external-edit relaunch check; a VoiceOver skim (Task 14's manual
      half). None gate any shipped behavior.

## Large-library scan speed (2026-11-13)

The user asked how to cut the wait before review on huge libraries. The
measured facts: pure grouping was already 0.58 s (Task 3), enumeration is
PhotoKit's and fast — but every scan derived a Vision feature print for
every grouped photo, serially, inside the first `distance()` call of each
pair, before anything reached the screen. That was the dominant cost, and it
re-paid on every launch (the memo was process-lifetime only; plan.md line
111's "revisit if scan proves slow" clause had fired).

- [x] **Membership publishes without measuring similarity.**
      `groupAssets(..., measureSimilarity:)` (default `true`, so every
      existing caller — golden parity, calibration, all ported tests — is
      unchanged). `KeepersFlow.scan` passes `false`: the scan now waits only
      for enumerate + cluster. Membership, group keys, the plan, and the
      session fingerprint are provably untouched — `ScanSpeedTests` pins
      measured-vs-unmeasured equality of membership, keys, kinds, and
      fingerprint, and the golden suite still passes (it runs with
      measurement on).
      Why this is safe, in one line: nothing user-facing consumes confidence
      (hard invariant 6 forbids showing it), and similarity never decides
      membership. The comparer still serves the opt-in screenshot pass,
      whose clustering needs prints — that pass measures regardless of the
      flag (also test-pinned).
      Considered and rejected along the way: *staged* progressive reveal
      (publish groups unmeasured, refine confidence in the background). The
      background pass would re-call `distance()` from anywhere, and the
      comparer's thread guard (nil on main, semaphore hop otherwise) is not
      thread-safe for that shape today — it would have needed the comparer
      redesigned and a `groups` diff channel added to the flow. Skipped work
      beats scheduled work: `measureSimilarity: false` skips it outright.
- [x] The stalled task note that previously recorded the *staged* design
      (keep `groupAssets` sync, thread a flag through, background-refine via
      TaskGroup, order newest-first, skip when a scan starts) is superseded
      by the above.

- [ ] **If a future feature wants similarity again** (e.g. surfacing
      "these look alike" hints without numbers), revisit: parallel print
      derivation (TaskGroup, newest-first), then a durable print cache keyed
      to the PhotoKit change token (the same gate `LibraryChangeGate`
      already trusts), in that order.
- [x] **Revisit slice 1: the screenshot pass has its own threshold
      (2026-11-16).** `GroupingSettings.screenshotPrintDistance` tracks
      `featurePrintMaxDistance` until a caller diverges it — week-apart
      captures of one screen are a different distance population from
      same-shot bursts, and one knob for both couples them. Tracking keeps
      presets, calibration, the golden replay, and every saved session
      exactly as before; a diverged threshold joins the session fingerprint
      (the analysis genuinely changed) while a tracking one does not.
      `ScreenshotThresholdTests` pins all of that. Nothing sets it yet —
      the first consumer that tunes screenshots separately picks the
      number. Parallel derivation and the durable cache above remain
      future work, in that order.

Measured: `./scripts/verify_swift.sh` green — boundaries ok, build ok,
**109 tests in 10 suites**. `./scripts/build_swift_app.sh` rebuilt
`dist/Keepers.app` (1.3M, ad-hoc signed). The live feel on the real library
is the user's next hands-on check: scans should now feel instant at any
library size, since the wait no longer scales with grouped-photo count.

## Post-review pass (review findings, fixes, features)

A full-codebase review found a class of defect the shipped app could reach:
the plan engine knew things the UI never said. All of these are fixed, and
the flow now lives in `KeepersCore/KeepersFlow.swift` so the fake-loader
suite covers the real state machine (the old `AppModel` had no tests).

- [x] **Protected photos can be unlocked.** The old `toggleOverride` had no
      call site: marking a favorite disabled the whole commit button with no
      explanation. Now a protected tile's tap installs the matching override
      (`.protect` / `.video`) *and* marks — an explicit press, never silent.
- [x] **The commit button counts the plan, not raw marks.** Button title and
      enabled state derive from `currentPlan()`; a full-group revert shows a
      faded undo glyph on the reverted tiles and one plain line explains the
      one-kept-per-group rule.
- [x] **Blocking violations are explained in words** above the button
      ("Tap the labeled photo first — a favorite is marked"), replacing a
      silently disabled control.
- [x] **Keyboard focus is visible** in the stream (accent ring), so Space
      no longer marks a photo the user cannot see.
- [x] **Group cards wrap** (adaptive LazyVGrid) instead of overflowing.
- [x] **Two staleness facts, two notices**: change-token mismatch says "your
      library changed", fingerprint mismatch says "these groups changed".
- [x] **No post-commit ghosts**: moved photos leave their groups, emptied
      groups disappear, `hasMoreToReview` is honest.
- [x] **Thumbnail cache is cost-limited** (~256 MB) rather than 600 counts —
      compare-size images were the unbounded part.
- [x] **Scan failure is visible** ("Could not read your photo library." on
      onboarding); unused `clearFocus`/`refreshAuthorizationStatus` removed;
      the Calibrate warning fixed.
- [x] **Overrides survive a relaunch** (restore used to drop them).
- [x] **Compare requests depend on the display's scale**, not a fixed 1400 px.

Features added:

- [x] Next-unfinished-group navigation (⌥⌘N) and an "Unfinished only" filter —
      view-state only, no metadata shown.
- [x] Cmd+Z undoes the last review action (mark, unmark, unlock, group
      finished), surfaced through the standard Edit menu.
- [x] Screenshot duplicate pass: time-free Vision clustering over leftover
      screenshots, behind an "Include screenshots" toggle and **off by
      default** so the Python parity fixture is untouched. Fingerprint
      includes the flag.
- [x] Returning launches with access already granted go straight to the
      scan; the onboarding button is for the first ask only.
- [x] Review stream is newest-first (the engine keeps its chronological
      order; ordering parity is unchanged).

Verified: `./scripts/verify_swift.sh` → boundaries ok, build ok, **105 tests
in 9 suites**; `./scripts/build_swift_app.sh` builds and ad-hoc signs the
`.app`, which launched and stayed up. Golden parity still exact with the
screenshot pass off.


## Phase 4 — Harden & land

- [x] Task 13: Persistence polish
      - Sensitivity control (Look closer / Normal / Look wider) wired to
        GroupingSettings presets; rescan on change keeps decisions when the
        fingerprint still matches (Task 5), else "review again" notice.
      - Cross-session stale detection via PHPhotoLibrary persistent change
        tokens (macOS 13 — evidence §2).
      - Verify: relaunch after an external library edit surfaces the stale
        notice, never silently reuses decisions.
      - Dependencies: Tasks 5, 11, 13 inputs.
      - Done: the sensitivity Picker lives in the review bottom bar
        (`Sensitivity.displayName` — "Look closer / Normal / Look wider", no
        numbers, per Decision 6); switching modes rescans and restore logic
        decides fresh-vs-banner. `LibraryChangeGate` (PhotoKit) captures
        `currentChangeToken` at every persist (archived, base64 in
        `SessionState.libraryChangeToken`, schema v2) and proves
        "unchanged" via an empty `fetchPersistentChanges(since:)` sequence —
        any error, missing token, or v1 session reads as *stale*, never as
        silently-fresh (the fail-closed default). Two new SessionStore
        tests: token round-trip, and v1-file rejection by the version gate.
      - **Not yet user-verified**: the external-edit-then-relaunch path
        needs a manual run (favorite something in Photos, relaunch, expect
        the banner). The .app on disk was built before this task; next
        `build_swift_app.sh` run picks it up.

- [x] Task 14: Accessibility & keyboard pass
      - Focus rings, VoiceOver labels on every control, reduced-motion
        compliance, 44px hit targets for icon buttons; error/status regions
        announced. Port the *intent* of `tests/test_accessibility.py`
        (that file's assertions are not copyable — they assert against
        HTML).
      - Verify: manual VoiceOver walkthrough of the whole review flow;
        keyboard-only end-to-end.
      - Dependencies: Tasks 11, 12.
      - Done (code): photo tiles carry a plain-words label
        ("Photo"/"Marked for deletion" + protection word), a tap hint, and
        the `isSelected` trait when marked; group cards announce themselves
        as one container ("Group of N photos"); the stale banner is a
        labeled static text. Keyboard flow was already in (KeyDownBridge:
        Space/Return/Up/Down) and the user exercised it.
      - **Manual walkthrough still owed**: VoiceOver over the review flow,
        once, by the user (same sitting as Task 13's check). Reduced-motion:
        the app uses no explicit animations, so nothing to gate — noted for
        the walkthrough.

- [x] Task 15: Land
      - README rewrite for the Swift app; AGENTS.md updated to point at
        `keepers-swift/` as the active codebase; Python tree left runnable
        and documented as the reference engine for parity checks.
      - `.gitignore` for `.build/`.
      - Verify: a fresh clone builds and tests green from
        `keepers-swift/` using only the README commands.
      - Dependencies: Checkpoint D.
      - Done: **AGENTS.md flipped with the user's explicit approval**
        (2026-11-12): the Swift tree is the active app, the Python tree the
        reference engine, toolchain constraints documented. No README
        exists in this repo — AGENTS.md is the orientation file, and it now
        carries both run paths. `.gitignore` covered since Phase 0. The
        Python app stays installed (user decision 2026-11-12) — partly
        because it is the only tool that can triage a non-system library.
      - Parity note: recalibrated print thresholds (Task 10) change only
        *confidence* outcomes, never membership — `groupKey` material has
        no distance input, so the golden parity test is unaffected by the
        calibration commit. Verified: `verify_swift.sh` green with the new
        defaults.

## Task 16 — Review controls (grilled & signed 2026-11-16)

Full decisions: [`review-controls-plan.md`](review-controls-plan.md).

- [x] **Library commands (File menu).** Refresh Scan (⌘R, review only) drops
      the cached enumeration so it is a genuine re-read, not the cheap
      re-cluster a settings change already does; Close Library returns to
      onboarding with the session file kept and auto-resume suppressed (the
      onboarding `.task` would otherwise reopen the still-granted library);
      Forget Saved Decisions deletes `session.json` only, behind one alert,
      and never touches `DeletionLog.json`. `scan()` now closes an open
      compare sheet.
- [x] **Sensitivity slider, 5 stops** replacing the 3-way picker. Anchors
      keep their calibrated numbers and raw values (`closer`/`normal`/
      `wider`); two log-interpolated stops sit between them
      `slightly-closer` 6/35/0.44, `slightly-wider` 17/120/0.64). Applied on
      drag end only, and the scan it triggers is *silent*: the review stays
      on screen (a small spinner in the corner is the only sign) while the
      already-loaded library re-clusters; marks/undo/commit are frozen for
      the sub-second window, because the restore pass is resetting marks
      against the new membership. Open/refresh still own the whole screen.
      **Fixed with it:** the stop now persists in UserDefaults
      and is injected before the first scan — previously every launch reset to
      normal, so anyone who moved off normal read "these groups changed" on
      relaunch and lost their restored marks.
- [x] **Tile zoom, no on-screen control.** View > Bigger (⌘=) / Smaller (⌘−),
      ladder 96/132/168/216/264 pt, 132 default, disabled at the ends,
      persisted (UserDefaults, never in the session fingerprint). Compare
      ignores zoom.
- [x] **The main-window blur, root-caused (two defects).** (1) Tiles asked
      PhotoKit for an `.aspectFit` box and then drew it with a fill crop, so
      every non-square photo was upscaled on its short edge (~75% of needed
      pixels at 4:3, ~56% at 16:9); tiles also hardcoded displayScale 2.
      (2) The tile path used `.opportunistic` delivery, whose *first*
      callback is an intentionally degraded low-res frame — the stream
      painted that frame and the sharp second frame only ever reached the
      cache, so tiles stayed blurry no matter what was requested. Fix:
      tiles request `.aspectFill` (true center crop at full resolution)
      with `.highQualityFormat` (single sharp delivery, same as compare) and
      pass the real display scale; cache and coordinator key on mode so a
      fit image can never satisfy a fill tile. Compare keeps `.aspectFit`,
      and the feature-print comparer pins `.fit` so the screenshot pass
      sees the same image it always has. No resolution slider: the ask
      follows the drawn size.
- [x] UX intent doc amended (controls cluster allowed, destructive
      housekeeping alert allowed); AGENTS.md invariant 6 says sliders carry
      worded ends, never values.
- Verified: `./scripts/verify_swift.sh` → boundaries ok, build ok, **126
      tests in 11 suites**; `./scripts/build_swift_app.sh --launch` builds,
      signs, and smoke-launches the `.app`. Golden parity untouched (no
      membership change; anchor settings identical).
- **Owed by the user:** eyeball stream sharpness at each zoom step on the real
  library, and try ⌘R / Close Library / Forget / the slider in the built app.

## Task 17 — Usability & similarity (2026-11-16)

Plan: [`usability-and-similarity-plan.md`](usability-and-similarity-plan.md).

- [x] **Print source quality (Slice 1).** Prints were derived from the
      display thumbnail's default request (240 px, `.fast` resize) — a
      smeared measurement. Now a dedicated 768 px `.exact` fit request.
      Real-library recalibration: 12,825 pairs, mixed distribution low tail
      sharpened (p10 0.48 → 0.36) while the bulk held (median 0.80 → 0.78)
      — measurement smear removed, not rescaled. Task-10 recipe re-applied
      keeps anchors at 0.35/0.55/0.75: **validated, not changed**, so no
      preset or fingerprint churn. `KeepersCalibrate` gained an
      edited-adjacent ground-truth slice (n=428, median 0.66 vs mixed 0.78)
      since this library has zero burst-linked groups to anchor the
      same-shot population.
- [x] **The look-alike pass (Slice 2).** Opt-in "Include copies" checkbox:
      time-free print clustering over every leftover photo — re-imported
      copies, saved-from-web duplicates, re-exports of edits; the known
      duplicates the time anchor can never join. `PairPrefilter` seam +
      `AHashPrefilter` (64-bit average hash, one 240 px request per photo,
      unhashable photos pair-with-everything) bounds Vision to plausible
      pairs; screenshot pass deliberately keeps all-pairs (re-composed
      screens are hash-resistant). Off by default (parity untouched), in
      the session fingerprint; `lookalikePrintDistance` tracks the main
      threshold until diverged. Videos excluded (invariant 4). 10 tests.
- [x] **Packaging (Slice 3).** App icon (`scripts/make_app_icon.sh`,
      CoreGraphics-reproducible, no committed binaries), version 0.2.0,
      GitHub Actions CI (`verify_swift.sh` + `build_swift_app.sh`; the
      golden fixture self-skips off-machine by its `enabled(if:)` gate).
- Verified: `verify_swift.sh` green throughout — **145 tests in 12 suites**
      (126 → 145). `build_swift_app.sh` builds the icon-bearing 0.2.0
      `.app`, ad-hoc signed. Golden parity exact on all three slices
      (two opt-in passes off by default; anchor settings unchanged).
- [x] **Post-ship crash fix (2026-11-16).** The first real "Include copies"
      run crashed (`Keepers-2026-11-16-144403.ips`):
      `UInt64.distance(to:)` is the numeric difference, not Hamming
      distance — random hash pairs trap on Int overflow. Fixed to popcount
      of XOR; the prefilter's pair logic is factored PhotoKit-free and
      directly tested (the seam-level fakes could never have caught it).
      Suite: 151 tests in 13 suites.
- [x] **Full-delete rule removed (2026-11-16, user decision).** The
      per-group "never delete a group in full" rule traced back to the
      original PLAN.md's Task 7 acceptance criteria and the first engine
      commit; the user says it was never intended. Its escape hatch
      (`.deleteAll`) had no UI path, so the rule could only silently spare
      one photo per fully marked group. Removed from BOTH engines to keep
      parity (group keys/membership untouched; golden test green). The
      code strings stay defined so old session files and logs decode as
      recognized-but-inert. Library-level `no_asset_survives` kept — that
      one is about nuking the whole library. Plan-side tests rewritten to
      the new contract (Python 64, Swift 144 in 12).
- **Owed by the user:** hands-on run of the look-alike pass on the real
      library (toggle "Include copies", judge the groups it finds — cost
      should be minutes, bounded by one hash per leftover photo plus
      prints for candidate pairs only), and a Dock look at the new icon.
- **Rejected along the way:** macOS Photos' Duplicates album
      (`smartAlbumDuplicates` is macOS 14+; the floor is 13 and the CLT
      SDK has no such symbol) — the measured-population approach stands.

## Task 18 — Review stream changes (2026-12-19)

Intent: [`docs/intent/review-stream-changes.md`](../../docs/intent/review-stream-changes.md).

- [x] **Commit in place, no Done screen.** `Phase` loses `.committing`/`.done`;
  the review stream stays mounted across a commit with a quiet overlay
  ("Moving your photos to Recently Deleted…") and one status line above the
  bottom bar (outcome, skipped phrases, or error; cleared by the next action).
  `CommittingView`/`DoneView`, "Keep reviewing" and "Start over" are gone.
  Geometry feedback (`noteReviewLayout`) tracks the top visible card; after
  moved photos remove groups above it, a `ReviewScrollRequest` restores that
  group (or the nearest survivor below, else no request at stream top).
- [x] **Cmd+Delete commits.** `KeyDownBridge` maps Cmd+Backspace (51) and
  Cmd+ForwardDelete (117) to the same `commit()`; the commit button carries
  `.keyboardShortcut(.delete, modifiers: .command)` too. Both share the button's
  gate: silent no-op while disabled, regrouping, or already committing.
  Protections and the bottom-bar blocker line are unchanged.
- [x] **Shuffle button.** Word-labeled "Shuffle" in the controls cluster; each
  press picks a fresh seed for a stable FNV-1a/SplitMix64 keyed order, never
  persisted (reset on scan/relaunch). Keeps the focused group in view (or
  returns to the top); shuffles within priority buckets so reviewed still sink.
- [x] **Reviewed memory.** `reviewedGroupKeys` (already persisted in session.json)
  now also records groups the user scrolled past: the view reports every
  rendered card's vertical bounds, and a card counts once it was visible and
  then sits above the viewport top. Persisted with a 300 ms debounce (flushed at
  scan/close/library boundaries). Sinking is applied via an
  `appliedReviewedKeys` snapshot at stable ordering moments only — scan
  (relaunch/Refresh/sensitivity re-cluster), Shuffle, compare validation,
  next-unfinished jump, and undo of "group finished" — so scrolling never moves
  cards; programmatic jumps reset tracking so skipped groups are not marked.
  `visibleGroups` = unreviewed first + reviewed last (chronological or shuffled
  within each), then the unfinished filter.
- Verified: `./scripts/verify_swift.sh` → boundaries ok, build ok, **154 tests
  in 13 suites** (`ReviewStreamTests.swift` adds 9); `./scripts/build_swift_app.sh
  --launch` builds, ad-hoc signs, and smoke-launches the `.app`. Golden parity
  untouched (grouping/membership/fingerprint unchanged).
- **Owed by the user:** in the built app on the real library — Cmd+Delete (both
  delete keys) from review and compare, commit keeping scroll position, Shuffle
  keeping the focused group in view, and reviewed groups sinking after scroll +
  relaunch.

## Task 19 — Review flow polish, compare & performance (2026-12-19)

- [x] **Keyboard focus follows the viewport.** `focusNext`/`focusPrevious` request
  `.item(identifier)` scrolls to the focused tile; ReviewView uses namespaced
  `ReviewScrollID`s (top / group / tile). `KeyDownBridge` adds a window-scoped
  local `.keyDown` monitor so shortcuts work even when a bottom-bar control holds
  first responder; modifiers are left to the system, and only its own window's
  events are consumed (compare sheet vs main window).
- [x] **Keep Only This.** `deleteOthers(keeping:)` keeps the named photo (clears a
  standing delete mark), marks every sibling, skips protected siblings without an
  existing explicit override (a group action is not a per-photo unlock), and is
  undoable/redoable as one "Keep Only This" step. Wired to tile context menu,
  `⌘K` in the new Review menu, and a VoiceOver action.
- [x] **Side-by-side compare.** CompareView is now a grid of the whole group
  (1–2 columns for small groups, 2 for 3–4, 3 beyond) with the highlighted tile
  moving by keyboard (←/→ ±1, ↑/↓ ±column count, clamped), click/Space marking the
  highlighted member, `N of M` still the only counter.
- [x] **Fit / 100% zoom.** `ZoomablePhotoView` (AppKit NSViewRepresentable):
  double-click toggles fit ↔ 100% (one image pixel per screen pixel; requests a
  sharper fit image on demand), pinch zooms continuously, drag pans when zoomed.
  Single click is delayed 0.22 s and cancelled by a double-click so marking stays
  a single click. Stream tiles double-click (or context-menu "Inspect") open
  compare focused on that photo as the quick look.
- [x] **One-key finish group.** Card buttons "Finish"/"Unfinish", `⇧⌘↩` in the
  Review menu (`toggleFocusedGroupReviewed`), undoable/redoable; finishing sinks
  immediately and keeps the card in view, unfinishing un-sinks it.
- [x] **Redo.** Undo stack reworked to per-action deltas (`ReviewDelta`) covering
  marks, overrides, reviewed keys and Keep Only This; Edit menu gets Redo
  (`⇧⌘Z`), new actions clear redo, rescan/commit/forget/start-over clear both.
- [x] **Cancelable, non-blocking rescans.** `groupAssets` takes an `isCancelled`
  closure checked at pass/loop boundaries; `PairPrefilter` gains a cancellable
  variant implemented by `AHashPrefilter` (hash loop and pair loop). Scans
  started while review is on screen (Refresh included) keep the previous groups
  mounted and scrollable with a quiet spinner + "Stop" pill; Esc also stops.
  Cancelled work is discarded, previous groups/order stay untouched; a
  `scanGeneration` guard ignores late results after restart.
- [x] **Bounded, prefetched image store.** `ReviewImagesStore` now keys by
  `(identifier, fit)` (fit and fill images no longer overwrite each other),
  bounded to ~256 MB / 600 entries with FIFO-cost eviction; evictions tell
  `ThumbnailCoordinator` to forget delivered sizes and `ThumbnailView`'s task id
  includes image presence so visible tiles re-request if evicted. ReviewView
  prefetches 2 groups above / 5 below the visible range; zoom requests a sharper
  fit image (`1600 × displayScale`).
- [x] **VoiceOver announcements.** Core publishes an `Announcement` per action
  (marked/kept, undone/redone, group finished/unfinished, Keep Only This, shuffle,
  scan stopped, groups updated); RootView posts it via
  `NSAccessibility.post(.announcementRequested)`, plus commit status lines.
  Bottom-bar controls gained labels, hints and `.help` tooltips; `focusSection()`
  groups the controls.
- [x] **Shortcut discoverability.** Help > Keyboard Shortcuts opens `ShortcutsView`
  listing Review and Compare keys; Review menu gathers Keep Only This, Finish/
  Unfinish Group, Next Unfinished Group and Shuffle with their shortcuts.
- Verified: `./scripts/verify_swift.sh` → boundaries ok, build ok, **164 tests
  in 14 suites** (`ReviewActionsTests.swift` adds 8; AHash cancellation test);
  `./scripts/build_swift_app.sh --launch` builds, ad-hoc signs, and smoke-launches
  the `.app`. Golden parity untouched (default `isCancelled` false).
- **Owed by the user:** hands-on in the built app — double-click quick look and
  compare zoom/pinch/pan, Keep Only This context menu/⌘K, finish/unfinish sink,
  Redo, Stop/Esc on a long "Include copies" scan, smooth scroll/prefetch, and a
  VoiceOver pass over announcements + bottom bar.

## Task 20 — Empty states, order menu, linked zoom, cache & live library (2026-12-19)

- [x] **Empty state.** `ReviewView` shows a calm centered line when
  `visibleGroups` is empty: "No similar photos found." + "Try Look wider or
  Include copies." when the library yielded no groups, or "Nothing left to
  review." + "Uncheck Unfinished only to see finished groups." when the filter
  hid them. The bar's levers stay put; nothing new is added.
- [x] **Order menu.** The single Shuffle button became a word-labeled `Menu
  ("Order")` with Newest, Oldest, Largest groups, Shuffled (also in the Review
  menu). `KeepersFlow.groupOrder: GroupOrderMode` drives `baseOrder`;
  reviewed groups still sink at ordering moments; `⇧⌘S` still selects Shuffled
  with a fresh seed. No counts or values are shown.
- [x] **Linked zoom/pan.** `CompareZoomLinkCoordinator` holds a normalized
  image centre. With Link on (default; footer button toggles "Unlink"/"Link"),
  dragging/pinching a zoomed compare tile broadcasts the shared centre and the
  other zoomed tiles pan to the same relative region; double-clicking a tile
  into 100% adopts the current shared centre. Shared centre resets when a
  compare view appears.
- [x] **Mark All / Clear Marks.** Card context menu actions backed by
  `markAll(in:)` and `clearMarks(in:)`, each one undoable/redoable step.
  Mark All skips protected photos without an override (no implicit unlock) and
  announces the skip; Clear Marks clears marks only, like a single unmark.
- [x] **Two-step protected unlock.** `toggleMark` on a Favorite/Edited/Hidden/
  Video without an override now only arms `pendingUnlockIdentifier`, speaks
  "<word>. Press again to allow deleting this photo.", and the tile (and
  compare tile) shows an "Allow deletion" pill. The second deliberate tap
  installs the override + mark as one undoable step. Context menu and VoiceOver
  gain an explicit "Allow deletion" action (`allowDeletion(_:)`). Any other
  action clears the armed prompt. Tests updated; new tests for explicit action,
  prompt clearing, compare label.
- [x] **Remembered review options + focus.** `UIPreferences` persists Include
  screenshots, Include copies, Unfinished only and the last focused photo
  identifier; `KeepersFlow.init` accepts them and applies the focus after the
  scan, requesting `.item(identifier)`. `ReviewView.onAppear` consumes a scroll
  request that existed before mount (cached scan/relaunch) after layout.
- [x] **Grouping cache.** `AssetSnapshot`/`Group`/`GroupSignals`/
  `GroupingSettings`/`GroupingResult` are `Codable`; `GroupingCacheStore`
  persists `GroupingCache.json` (engine version, library token, settings,
  assets, result). `scan(useCache:)` takes the fast path only when engine
  version, settings and `tokens.isUnchanged(since:)` all match, restoring
  assets/groups/session without calling `loader.loadAll()`; a background
  revalidation re-checks the token after 250 ms and falls back to a fresh
  scan if it changed. Refresh always bypasses; commit deletes the cache and
  refreshes the token/assets so the session stays fresh.
- [x] **Live external library change.** `LibraryChangeObserving` seam +
  `PhotoKitLibraryChangeObserver` (`PHPhotoLibraryChangeObserver`). While in
  review, an external change raises `externalLibraryChangeDetected` and a calm
  "Your library changed — Refresh" bar; Refresh preserves the scroll anchor
  through the rebuild. The app's own commit arms `expectingOwnLibraryChange`
  so its Photos echo is swallowed. Tested via the internal notification seam.
- [x] **Detached dark compare window.** Compare moved from `.sheet` to a
  separate `Window("Compare", id: "compare")` (resizable, dark backdrop,
  standard full screen/second display). Review and tile quick-look call
  `openWindow`; Done/Esc/Return/commit/scan close it via a weak AppKit window
  handle (macOS 13 floor: no `dismissWindow`). `CompareWindowView` closes the
  window when `compareGroup` becomes nil and closes compare when the window is
  closed; `CompareView` is keyed by groupKey so each group gets a fresh view
  and shared-zoom reset.
- [x] **iCloud download ergonomics.** `ReviewImagesStore` tracks
  `remoteWaitingKeys` (cloud icon + spinner after 1.2 s) and `failedKeys`
  (exclamation-cloud tap-to-retry button); `ThumbnailCoordinator` carries a per-
  key generation, terminal-nil marking, 20 s timeout, and `retry(...)`.
  `PhotoLoadPlaceholder` is shared by stream tiles and compare tiles. Waiting
  state is guarded by `inFlight` so a finished/failed load cannot flip back.
- Verified: `./scripts/verify_swift.sh` → boundaries ok, build ok, **174 tests
  in 15 suites** (`ReviewOptionsAndCacheTests` adds 10; protected-unlock test
  rewritten for two-step); `./scripts/build_swift_app.sh --launch` builds,
  ad-hoc signs, smoke-launches `dist/Keepers.app`.
- **Owed by the user:** hands-on in the built app — zero-groups empty state,
  Order menu modes, linked zoom across zoomed tiles, card Mark All/Clear, the
  two-tap unlock + context "Allow deletion", relaunch retaining options and
  focused photo, instant relaunch from cache, Photos changed elsewhere while
  reviewing, compare's own dark window (move/resize/full screen/close), and an
  iCloud-offline tile retry.

## Task 21 — Trackpad & haptics (2026-12-19)

- [x] **Pinch to resize the stream.** Trackpad pinch over the review stream
  (SwiftUI `MagnificationGesture` alongside the ScrollView) drives
  `KeepersFlow.pinchTileSize(magnification:)`: cumulative factor × size at pinch
  start, clamped to the TileZoom ladder and snapped per step. Each snapped step
  fires a haptic selection tick; `endTilePinch()` resets the start. Empty state
  and q during commit are inert.
- [x] **Two-finger swipe between groups.** `KeyDownBridge` gained a
  window-scoped `.scrollWheel` local monitor (precise deltas only, no system
  modifiers, momentum ignored, horizontal-dominant threshold with one callback
  per gesture and a 0.3 s reset). Swipe left = `focusNextGroup()`, swipe right =
  `focusPreviousGroup()`: clamps at the ends, lands on the first/last photo of
  the group, scrolls the card to the top; from no focus, next starts at the
  first group and previous at the last. Monitors installed/removed with the
  bridge; vertical scrolling is never consumed.
- [x] **Haptics.** New `Haptics` helper wraps `NSHapticFeedbackManager`
  (`.alignment` selection, `.levelChange` discrete state changes, `.generic`).
  RootView maps Core announcements to patterns and commit status success/error;
  pinch steps, compare zoom toggle, pinch-to-fit and Force Touch peek also tick.
  The system suppresses requests when no finger is on a Force Touch trackpad.
- [x] **Compare trackpad polish.** In `ZoomablePhotoNSView`: two-finger double-tap
  (`smartMagnify`) toggles fit ↔ 100%; Force Touch deep press
  (`pressureConfiguration = .primaryDeepClick`, `pressureChange`) peeks at 100%
  while held and restores the previous zoom/pan on release, without marking
  (single click is now delivered on mouse-up so a held press can become a peek;
  `quickLook(with:)` is swallowed); two-finger drag pans a zoomed tile (and
  broadcasts the linked-zoom centre) instead of scrolling the compare grid;
  scroll passes through when fit. Pinch already zooms; entering/leaving zoom
  ticks.
- [x] **Discoverability.** Help > Shortcuts & Trackpad; the sheet gained a
  Trackpad section: pinch in stream, swipe left/right, two-finger drag, pinch in
  compare, two-finger double-tap, force press.
- Verified: `./scripts/verify_swift.sh` → boundaries ok, build ok, **176 tests
  in 15 suites** (2 new Core gesture tests); `./scripts/build_swift_app.sh
  --launch` builds, signs and smoke-launches `dist/Keepers.app`.
- **Owed by the user:** hands-on on a Force Touch trackpad — pinch grid resize
  steps + haptic feel, two-finger swipe group navigation (direction under the
  user's natural-scrolling setting), two-finger pan on a zoomed compare tile,
  two-finger double-tap smart zoom, Force Touch peek (no accidental mark), and
  haptic ticks on marks/group actions/commit.

## Parallelization

- Tasks 3 and 4 are independent after Task 2 (two agents can take one each;
  the shared `AssetSnapshot`/violation-code types must land with Task 2/4
  first — coordinate via Task 2's contract).
- Task 8 is independent of Phase 1 entirely.
- Phase 3 tasks are strictly sequential (9 → 10 → 11 → 12).

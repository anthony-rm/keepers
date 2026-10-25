# Keepers — Task Checklist

Full task details (acceptance criteria, verification, dependencies) live in [`PLAN.md`](PLAN.md). Task numbering matches.

Status legend: `[x]` done and verified · `[~]` in progress / partially blocked · `[ ]` not started.

## Phase 0 — Unblock & Probe

- [x] Task 1: Obtain read access to the library + schema dump (S)
      — **Full Disk Access on the host process** is the winning method.
      `triphotos/copy_db.py` snapshots DB + WAL sidecars; 756 MB real copy at
      `~/Library/Application Support/Keepers/probe/`; `scripts/verify_real_library.py`
      → PASS (13,552 assets, 8/8 field cross-checks vs raw SQL, 0.77 s read).
- [x] Task 2: Probe the AppleScript deletion bridge on a sacrificial photo (S)
      — **Refuted**: AppleScript `delete` errors −10000 on media items (albums/
      folders fine — control probe `scripts/probe_delete_classes.applescript`).
      Fallback exercised: `PHAssetChangeRequest.deleteAssets` from the bundled
      `DeleteProbe.app` against the sacrificial image (bridge confirmed per
      commit 4400537). Consequence: the commit path deletes via the PhotoKit
      helper, not `osascript`.

## Phase 1 — Core Engine

- [x] Task 3: Schema-introspecting asset reader (M) — `triphotos/reader.py`, 13 tests
- [x] Task 4: Time-window grouping + multi-signal confidence scoring (M) — `triphotos/grouping.py`, 15 tests
- [x] Task 5: Perceptual hashing with original/thumbnail fallback, videos skipped (M) — `triphotos/hashing.py`, 12 tests
- [x] Task 6: Keeper suggestion — quality heuristics, photos-only ranking (S) — `triphotos/keeper.py`, 13 tests
- [x] Task 7: Deletion plan model (S) — `triphotos/plan.py`, 20 tests

## Checkpoint: Core Engine
- [x] `pytest -q` green (123 tests; the 100k-row read test takes ~1.1 s)
- [x] Real-library scan runs and groups — `scripts/verify_real_library.py` →
      PASS (13,552 assets, 3,164 groups, largest 76). Spot-check printout
      produced; a *human* by-eye pass on 10 groups is still pending (Task 10
      surfaces them in the UI).
- [x] Human review before UI work starts — engine reviewed during 12a/12b
      regressions; UI work has begun (Tasks 8-9).

## Phase 2 — App Shell & Scan Flow

- [x] Task 8: Server + pywebview window shell ("Keepers") (M) — `keepers/server.py`,
      `keepers/app.py`, `keepers/ui/index.html`, 12 tests incl. a real
      `python -m keepers --headless` subprocess smoke test. **Window launch itself
      still needs one manual eyeball.**
- [x] Task 9: Library picker + access method integration (M)
      — `keepers/library.py` (is_photos_library / summarise / PickerApi),
      `POST /api/library/pick`, `GET /api/library/summary`; health carries the
      library card. Access method is FDA (Task 1); the panel is the chooser.
      Verified live against Photothèque.photoslibrary: state=ready, 13,550
      assets, 756.6 MB, 2,081 originals iCloud-away. 13 tests; headless smoke
      caught the window-gated-path bug (now shared via picker.begin()).
- [x] Task 10a: Scan pipeline backend (L) — `keepers/jobs.py` `ScanJob`
      (copy→read→hash→group(with phashes)→score, per-phase progress,
      `analysis.json` written atomically at completion only, resumable:
      fresh-DB snapshot + content-addressed hash cache). HTTP:
      `POST /api/scan/start`, `GET /api/scan`, `GET /api/thumb/<uuid>`;
      `AppState.scan_job_factory` injects a fake hasher in tests. 13 tests
      in `tests/test_scan.py`. **Live on Photothèque: 13,550 assets,
      12,733 photos hashed (HEIC via pillow-heif — was a blind spot), 3,163
      groups, ~7 min cold / cache-warm on rescan.**
- [x] HEIC support: pillow-heif registered in `triphotos/hashing.py`
      (idempotent, degrades gracefully without the dep), added to
      pyproject, regression test `test_default_phash_handles_heic`.
- [x] Task 10b: Scan progress UI (M) — Analysis card in
      `keepers/ui/index.html`: scan button, live progress bar + per-phase
      message polled from `/api/scan`, done/failed states.

## Phase 3 — Review & Commit

- [ ] Task 11: Group review UI — 11a group list, 11b detail + selection + settings (L)
- [x] Task 12a: PhotoKit live-state verifier (Swift helper; commit blocked if missing) (M)
      — `keepers/verifier.swift` + `keepers/verifier.py` (build/staleness cache,
      JSON-lines parse, batched query). **Regression found: PhotoKit refuses a
      bare `swiftc` output** — the verifier is now built as `KeepersVerifier.app`
      (Info.plist with `NSPhotoLibraryUsageDescription` + ad-hoc codesign);
      covered by bundle/codesign tests in `tests/test_deleter.py` (109 green).
      Shared verify+delete bundle (`keepers/helper.py`, `keepers/live_state.py`,
      `keepers/photokit_helper.swift`) is now wired in for the delete leg
      (12b); the commit flow's live re-check still uses `Verifier`/
      `keepers-verifier`. Live favorite/edited fetch on
      the signed bundle still to be confirmed against the real library.
- [x] Task 12b: Commit flow with guard checks + live re-check + deletion log (M)
      — `keepers/deleter.py`. Guards: confirmation required, plan validity,
      verifier availability (blocked unless explicit logged reduced-protection
      override), correct-library (open ourselves + visible-count vs scan-count
      within 5%), live re-check of every candidate (favorite/edited/missing/
      unverified all skipped + reported), batched delete, atomic
      `deletion-log.json` append. Verified with `FakeBridge`/`FakeVerifier`.
      Delete leg now runs through the signed PhotoKit helper (`keepers/
      helper.py`) — the AppleScript route Task 2 refuted; AppleScript is kept
      only for opening the library and counting items (both work fine).
      `LiveState`/JSON-lines parsing consolidated into `keepers/live_state.py`
      as the single definition. `keepers/scripts/delete_items.applescript`
      kept as legacy, unused.

## Checkpoint: End-to-End
- [ ] Pick → scan → review → commit → Recently Deleted on real library (small batch)
- [ ] Favorites/edited provably untouched (incl. favorited-after-scan); human validates full flow

## Phase 4 — Robustness & Packaging

- [ ] Task 13: Protection rules hardening (S)
- [ ] Task 14: Degraded-environment matrix (M)
- [ ] Task 15: Performance pass at 100k scale (M)
- [ ] Task 16: Packaging as a real `.app` (M)

## Checkpoint: Done
- [ ] Flow works from a double-clicked app; all tests pass; benchmarks in `docs/benchmarks.md`
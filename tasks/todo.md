# Keepers — Task Checklist

Full task details (acceptance criteria, verification, dependencies) live in [`PLAN.md`](PLAN.md). Task numbering matches.

Status legend: `[x]` done and verified · `[~]` in progress / partially blocked · `[ ]` not started.

## Phase 0 — Unblock & Probe

- [~] Task 1: Obtain read access to the library + schema dump (S)
      — direct copy still `Operation not permitted` (TCC). Probe tooling written
      (`scripts/probe_schema.py`, `scripts/probe_picker.js`); needs a **user
      action**: either grant Full Disk Access to `/Applications/Hermes.app`, or
      run the interactive picker probe and report what it says.
- [~] Task 2: Probe the AppleScript deletion bridge on a sacrificial photo (S)
      — Photos Automation access is **already granted** (`get version` → 12.0, no
      prompt) and the library reports 11,235 items. `scripts/probe_delete.applescript`
      is ready; running it needs the user's go-ahead because it deletes a real
      photo (restorable from Recently Deleted).

## Phase 1 — Core Engine

- [x] Task 3: Schema-introspecting asset reader (M) — `triphotos/reader.py`, 13 tests
- [x] Task 4: Time-window grouping + multi-signal confidence scoring (M) — `triphotos/grouping.py`, 15 tests
- [x] Task 5: Perceptual hashing with original/thumbnail fallback, videos skipped (M) — `triphotos/hashing.py`, 12 tests
- [x] Task 6: Keeper suggestion — quality heuristics, photos-only ranking (S) — `triphotos/keeper.py`, 13 tests
- [x] Task 7: Deletion plan model (S) — `triphotos/plan.py`, 20 tests

## Checkpoint: Core Engine
- [x] `pytest -q` green (106 tests, ~2 s; the 100k-row read test takes ~1.1 s)
- [ ] Real-library scan spot-checked (10 groups by eye) — blocked on Task 1
- [ ] Human review before UI work starts

## Phase 2 — App Shell & Scan Flow

- [x] Task 8: Server + pywebview window shell ("Keepers") (M) — `keepers/server.py`,
      `keepers/app.py`, `keepers/ui/index.html`, 12 tests incl. a real
      `python -m keepers --headless` subprocess smoke test. **Window launch itself
      still needs one manual eyeball.**
- [ ] Task 9: Library picker + access method integration (M)
- [ ] Task 10: Scan pipeline with live progress — 10a backend, 10b UI (L)

## Phase 3 — Review & Commit

- [ ] Task 11: Group review UI — 11a group list, 11b detail + selection + settings (L)
- [x] Task 12a: PhotoKit live-state verifier (Swift helper; commit blocked if missing) (M)
      — `keepers/verifier.swift` (compiles clean, 69 KB) + `keepers/verifier.py`
      (build/staleness cache, JSON-lines parse, batched query). A bare CLI binary
      correctly reports "Photos access denied" — the GUI app gets the TCC prompt
      instead. Full test coverage in `tests/test_deleter.py` via stub `swiftc`.
- [x] Task 12b: Commit flow with guard checks + live re-check + deletion log (M)
      — `keepers/deleter.py` + `keepers/scripts/delete_items.applescript` (JSON-lines
      per-uuid outcomes). Guards: confirmation required, plan validity, verifier
      availability (blocked unless explicit logged reduced-protection override),
      correct-library (open ourselves + visible-count vs scan-count within 5%),
      live re-check of every candidate (favorite/edited/missing/unverified all
      skipped + reported), batched AppleScript delete, atomic `deletion-log.json`
      append. Verified with `FakeBridge`/`FakeVerifier` — no real library needed.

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
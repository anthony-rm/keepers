# Keepers — Task Checklist

Full task details (acceptance criteria, verification, dependencies) live in [`PLAN.md`](PLAN.md). Task numbering matches.

## Phase 0 — Unblock & Probe

- [ ] Task 1: Obtain read access to the library + schema dump (S)
- [ ] Task 2: Probe the AppleScript deletion bridge on a sacrificial photo (S)

## Phase 1 — Core Engine

- [ ] Task 3: Schema-introspecting asset reader (M)
- [ ] Task 4: Time-window grouping + multi-signal confidence scoring (M)
- [ ] Task 5: Perceptual hashing with original/thumbnail fallback, videos skipped (M)
- [ ] Task 6: Keeper suggestion — quality heuristics, photos-only ranking (S)
- [ ] Task 7: Deletion plan model (S)

## Checkpoint: Core Engine
- [ ] `pytest -q` green; real-library scan spot-checked (10 groups by eye); human review before UI work

## Phase 2 — App Shell & Scan Flow

- [ ] Task 8: Server + pywebview window shell ("Keepers") (M)
- [ ] Task 9: Library picker + access method integration (M)
- [ ] Task 10: Scan pipeline with live progress — 10a backend, 10b UI (L)

## Phase 3 — Review & Commit

- [ ] Task 11: Group review UI — 11a group list, 11b detail + selection + settings (L)
- [ ] Task 12a: PhotoKit live-state verifier (Swift helper; commit blocked if missing) (M)
- [ ] Task 12b: Commit flow with guard checks + live re-check + deletion log (M)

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

# Implementation Plan: Keepers (repo: tri-photos) — Near-Duplicate Photo Cleaner for macOS

## Overview

A local macOS app — display name **"Keepers"**, English UI — that opens any
`.photoslibrary` chosen from disk, reads its metadata from a **copy** of
`Photos.sqlite` (the real library is never written to), groups photos likely
taken of the same thing (time proximity + GPS + dimensions + burst flags +
perceptual hash), and presents each group in a review window where **keepers
are pre-selected by a quality heuristic** and the user adjusts the selection.
On commit, the app asks **Photos itself** (via its AppleScript bridge) to move
the non-kept items to *Recently Deleted*, giving a 30-day recovery window —
but only after a **PhotoKit verifier re-checks live `favorite`/`edited` state**
for every candidate. The UI runs in a native window (`pywebview` / WKWebView)
— no browser chrome, no terminal, a real app icon in the Dock.

## Confirmed Intent (baseline)

- **Outcome:** pick a library → review pre-selected keeper groups → commit → chosen photos land in Recently Deleted; library stays healthy.
- **User:** personal tool first, but portable to any Mac / any library (iCloud-optimized or not, unknown macOS versions).
- **Constraint:** never write to `Photos.sqlite` or `originals/` directly — Photos is the only component allowed to modify the library.
- **Stack:** Python core + web UI inside a `pywebview` native window; deletion via Photos' AppleScript bridge, with a **PhotoKit live verifier as a required commit-time component** (Decision 8).
- **Non-goals:** App Store / notarization / public distribution, iOS, library repair, full-bundle backup, direct file/DB manipulation, **export features (v1 is deletion-only)**.

## Environment / Running Tests

The project's interpreter is the `.venv` (Python 3.11). The Hermes agent
runtime on this machine exports a `PYTHONPATH` pointing at one of its own
dependency venvs — a **Python 3.14** site-packages tree under
`~/.hermes/installs/<key>/environments/<gen>/venv/lib/python3.14/site-packages`.
That var leaks into every shell and every subprocess. It is a hard ABI
mismatch: a `cpython-314-darwin.so` will never load under a 3.11
interpreter, so `from PIL import Image` fails with
`ImportError: cannot import name '_imaging' from 'PIL'`. No `pip install`
fixes it — the only remedy is stripping the var.

`conftest.py` (root) now strips foreign `PYTHONPATH` entries — anything
outside the project tree naming a different Python minor — from both
`os.environ` and `sys.path` at collection time, before any third-party
module is imported. It is a no-op when the env is clean, and it preserves
`PYTHONPATH=.`, the local `.venv`, and this interpreter's own entries.

    .venv/bin/python -m pytest        # works with or without the leak
    env -u PYTHONPATH .venv/bin/python -m pytest   # equivalent, manual

There is no lockfile or version pin in the repo (`pyproject.toml` only,
no `uv.lock`/`requirements.txt`/`.python-version`), so the `.venv` is the
single source of truth for the intended interpreter.

## Architecture Decisions

1. **Read via copied `Photos.sqlite`, introspected at runtime.** Copy only the
   DB (~tens of MB), never the bundle. `PRAGMA table_info` at startup:
   resolve `ZASSET` vs `ZGENERICASSET` and column presence dynamically instead
   of hardcoding a macOS version. `osxphotos` is kept as a fallback reader if
   the schema proves too alien.
2. **Delete only through Photos.** ~~`osascript` → `delete <media items>`~~ —
   **Task 2 refuted this**: Photos' AppleScript `delete` accepts albums/folders
   only and errors −10000 on media items. The bridge is now **PhotoKit**
   (`PHAssetChangeRequest.deleteAssets` via the signed helper bundle, Task 12a)
   — still Photos itself moving items to Recently Deleted, same 30-day window.
   Guard rails before first deletion: the chosen library
   must be the one open in Photos (we open it ourselves via
   `open -a Photos <path>` and sanity-check the visible asset count).
3. **Grouping = time anchor + corroborating signals.** Time-window clustering
   builds candidate groups; GPS distance, dimension match, burst flags and
   perceptual-hash similarity score group confidence (high / medium / low).
   Time windows are **user-tunable in a settings panel** (defaults: ≤10 s =
   tight group, ≤60 s = loose/lower-confidence group); changing them offers a
   rescan.
4. **pHash from original files when present, from Photos' cached thumbnails
   otherwise** (detect per-asset: file exists on disk?). Hash cache persists
   across sessions (content-addressed, keyed by UUID + mtime).
5. **Keeper suggestion is advisory only.** Score = favorited > not-hidden >
   not-screenshot > resolution > sharpness (variance of Laplacian) > file size.
   The suggested keep set is pre-checked in the UI; the user decides.
6. **UI: server + window in one process.** Python serves a localhost HTTP API
   on a random port (Flask), `pywebview` embeds it in a WKWebView window;
   `pywebview`'s native file dialog picks the `.photoslibrary` (candidate
   TCC bypass via Powerbox — to be verified, Task 1). UI is build-free
   HTML/CSS/vanilla-JS (or lightweight Alpine) — no npm toolchain.
7. **Session state in `~/Library/Application Support/Keepers/`**:
   copied DB, `analysis.json` (groups + scores), hash cache, `plan.json`,
   deletion log, compiled verifier binary. Scans are resumable and incremental.
8. **Commit-time state comes from a PhotoKit verifier, not scan data (v1
   requirement).** A small Swift CLI helper (`keepers-verifier`, compiled at
   first run with `swiftc`, cached in the app data dir) takes UUIDs and
   returns live `favorite` / `isEdited` / existence from `PHAsset` — the
   authoritative state of the library Photos currently has open. If the
   helper cannot be built (no Xcode Command Line Tools), commit is **blocked**
   with an install prompt; the user may only proceed past that via an explicit
   "reduced protection" override that is logged. No silent degradation.
9. **Videos: grouped with photos, never compared to photos.** Keeper ranking
   runs **within photos only**. Videos in a group are displayed alongside,
   **default to kept**, are never suggested for deletion and never displace a
   photo; pHash scoring skips videos entirely. Deleting a video is always a
   manual, per-video user action.
10. **English UI, display name "Keepers"** (window title, Dock, bundle;
    repo folder stays `tri-photos`).
11. **v1 is deletion-only.** Exporting kept photos is explicitly out of scope
    and deferred; it can be added later as a read-only feature with no new
    risk to the library.

## Feasibility Evidence

| Claim | Probe that produced it (command + result) | Status |
|---|---|---|
| A real library exists on this Mac | `ls ~/Pictures/*.photoslibrary` → `Photothèque.photoslibrary`; `osascript -e 'tell application "Photos" to count of media items'` → **11,235** items, 6 albums; macOS 27.0.1 (26A434) | **Verified** |
| Reading `Photos.sqlite` requires explicit permission | `cp .../Photos.sqlite` → `Operation not permitted` (shell **and** Python, both from the agent's process; TCC wall on `~/Pictures`) | **Resolved (Task 1)** — Full Disk Access granted to the host process; the live DB is readable (`head -c 4` → `SQLite`). `triphotos/copy_db.py` snapshots DB + WAL sidecars (fresh rows live in `-wal`; `immutable=1` would drop them). Real 756 MB copy: `scripts/verify_real_library.py` → **PASS**, 13,552 assets, all 8 field-mapping cross-checks vs raw SQL |
| Photos' AppleScript bridge is reachable from this machine | `osascript -e 'tell application "Photos" to get version'` → `12.0` with **no permission prompt**; `count of media items` → 11235 | **Verified** — Task 2's delete probe is not blocked by Automation consent |
| Xcode Command Line Tools / `swiftc` available (Task 12a prerequisite) | `swiftc --version` → Apple Swift 6.4, target arm64-apple-macosx27.0.0; `xcode-select -p` → `/Library/Developer/CommandLineTools` | **Verified** |
| Metadata columns exist as documented (`ZDATECREATED`, `ZLATITUDE`, `ZFAVORITE`, `ZTRASHEDSTATE`, `ZBURST*`, ...) | Reader built to introspect at runtime; fixture DBs model both layouts with 100% green tests (`pytest tests/test_reader.py`) | Unverified on the *real* DB — resolved by Task 1 |
| Table naming: `ZASSET` (macOS 11+) vs `ZGENERICASSET` (Catalina) | Both layouts are supported by `SchemaMap` (runtime `PRAGMA table_info`), each covered by a fixture test | Partially verified — real-DB naming resolved by Task 1 |
| Photos AppleScript can delete media items (`delete batch` → Recently Deleted) | Control probe `scripts/probe_delete_classes.applescript`: album create+delete OK, media-item delete errors −10000 — the sdef was right, `snapsift`'s claim does not hold on this macOS | **Refuted (Task 2)** — fallback exercised instead: `scripts/probe_photokit_delete.swift` (bundled `DeleteProbe.app`) ran `PHAssetChangeRequest.deleteAssets` against the sacrificial image (`KEEPERS_PROBE_20261024_215617.png`) on the real library; commit 4400537 records the bridge as verified. Raw probe stdout not kept — only the probe bundles + image remain in `/tmp/keepers_probe` |
| Deps available on PyPI and installable | `pywebview`, `flask 3.1.3`, `pillow`, `imagehash`, `numpy`, `pytest` installed into `.venv` (Python 3.9.6, system interpreter); `import objc` OK | **Verified** |
| `pywebview` renders a chrome-less native window on macOS (WKWebView) | Library imports cleanly with pyobjc; the window itself still needs one manual launch | Unverified — resolved by Task 8's manual check |
| PhotoKit verifier compiles (`swiftc`/Xcode CLT available) and fetches live `favorite`/`edited` by localIdentifier | `swiftc -O keepers/verifier.swift` → 69 KB binary (compile clean); bare CLI correctly reports `Photos access denied` (status 2) — the bundled GUI app gets the TCC prompt instead; `PHAsset.hasAdjustments` is the edited flag, `fetchAssets(withLocalIdentifiers:)` is the lookup | **Verified (build + auth-gate)** — new finding: PhotoKit **refuses a bare `swiftc` output** even post-consent; the binary must sit in an ad-hoc-signed `.app` with `NSPhotoLibraryUsageDescription`. `Verifier` now builds `KeepersVerifier.app` that way; real `favorite`/`edited` fetch on a signed bundle still to be confirmed live |
| Local HTTP calls from Python must bypass the system proxy | `urllib.request.urlopen` on `127.0.0.1` → `RemoteDisconnected`; with `ProxyHandler({})` → HTTP 200 (macOS system proxy leaks into urllib) | **Verified** — tests use a no-proxy opener |
| AppleScript delete → Recently Deleted (Decision 2 bridge) | Control probe (above) shows `delete` on media items errors −10000; `keepers/scripts/delete_items.applescript` kept only as a legacy path | **Refuted (Task 2)** — commit path must use the PhotoKit helper (`keepers/photokit_helper.swift` + `keepers/helper.py`), which still routes through Photos → Recently Deleted |

## Task List

Tasks are mirrored as a checklist in `tasks/todo.md`. Sizes: XS/S/M/L.

### Phase 0 — Unblock & Probe (feasibility first)

**Task 1: Obtain read access to the library + schema dump**
Copy `Photos.sqlite` to the app data dir and dump its schema. Try in order:
(a) user grants Full Disk Access once to the host process, (b) pick the
library via `pywebview`/NSOpenPanel dialog and check whether the picked path
is readable without FDA. Record which worked.
- Acceptance criteria:
  - [x] A readable copy of `Photos.sqlite` exists outside the bundle (756 MB at
    `~/Library/Application Support/Keepers/probe/`, via `triphotos/copy_db.py`)
  - [x] Schema dump shows the asset table name and its columns on this macOS
    (`ZASSET`; `verify_real_library.py` PASS — reader mapping matches raw SQL)
  - [x] The winning access method (FDA vs. open-panel) is documented in this file
    → **Full Disk Access on the host process** (see Feasibility table)
- Verification: `sqlite3 <copy> ".schema"` output pasted into the plan's Feasibility table; re-run of the blocked probe now succeeds.
- Dependencies: none. Files: `scripts/probe_schema.py`, `PLAN.md` (update).
- Scope: S

**Task 2: Probe the AppleScript deletion bridge on a sacrificial photo**
Create/duplicate one throwaway photo (or pick a known-disposable one), run the
`delete` AppleScript against it, confirm it lands in Recently Deleted, restore
it. Document exact behavior and any prompts.
- Acceptance criteria:
  - [x] `delete <media item>` is confirmed working (or definitively refuted) on this macOS version — **refuted**: −10000 on media items; albums/folders fine
  - [x] Behavior notes recorded: batching quirks, prompts, Automation-permission flow — no Automation prompt; sdef's album/folder-only restriction is real
  - [x] Refusal path documented (PhotoKit delete fallback via the Task 12a helper) — `PHAssetChangeRequest.deleteAssets` ran via bundled `DeleteProbe.app` (see Feasibility table); raw probe stdout not kept
- Verification: screenshot/state of the photo in Recently Deleted, then restored to the library unchanged.
- Dependencies: none (can run parallel with Task 1). Files: `scripts/probe_delete.applescript`, `PLAN.md`.
- Scope: S

### Phase 1 — Core Engine (pure logic, fully pytest-able)

**Task 3: Schema-introspecting asset reader**
Normalized `Asset` records (uuid, capture date, tz, gps, dimensions, kind,
favorite, trashed, hidden, burst id, original filename, stored path, edited
flag) read from a copied DB; adapts to table/column variants.
- Acceptance criteria:
  - [ ] Works against fixture DBs modeling both `ZASSET` and `ZGENERICASSET` layouts
  - [ ] Missing optional columns degrade gracefully (field → `None`, never crash)
  - [ ] Queries use the `ZDATECREATED` index; reads 100k rows in seconds
- Verification: `pytest tests/test_reader.py`; plus a run against the real copy from Task 1 printing real counts.
- Dependencies: Task 1. Files: `triphotos/reader.py`, `tests/fixtures/*.sql`, `tests/test_reader.py`.
- Scope: M

**Task 4: Time-window grouping + multi-signal confidence scoring**
Cluster by capture-time gaps; score each group with GPS proximity, dimension
match, burst linkage, and (when available) pHash similarity → confidence tier.
Window values come from settings (defaults tight ≤10 s, loose ≤60 s).
- Acceptance criteria:
  - [ ] Synthetic-timeline tests: bursts, party scenes (different subjects, close in time), boundary gaps, videos mixed with photos
  - [ ] Window values injected from settings, not hardcoded
  - [ ] Deterministic output (same input → identical groups)
- Verification: `pytest tests/test_grouping.py`.
- Dependencies: Task 3. Files: `triphotos/grouping.py`, `tests/test_grouping.py`.
- Scope: M

**Task 5: Perceptual hashing with original/thumbnail fallback**
pHash every candidate photo asset; per-asset original-exists check; fallback
strategy when the file is absent (iCloud-optimized libraries); persistent
content-addressed cache. **Videos are never hashed** (Decision 9).
- Acceptance criteria:
  - [ ] Hash of a re-encoded/resized copy matches its original within a small Hamming distance (test with generated images)
  - [ ] Missing original → explicit `hash_source: none|original|thumbnail`, never a silent lie
  - [ ] Re-running skips already-hashed assets (cache hit test); video assets skipped entirely
- Verification: `pytest tests/test_hashing.py`.
- Dependencies: Task 3. Files: `triphotos/hashing.py`, `tests/test_hashing.py`.
- Scope: M

**Task 6: Keeper suggestion (quality heuristics)**
Score assets: favorite > hidden > screenshot > resolution > sharpness
(variance of Laplacian) > file size. Produces the default keep-set per group.
Ranking runs **within photos only**; videos always default to kept (Decision 9).
- Acceptance criteria:
  - [ ] Tests: blurry vs sharp pair → sharp wins; favorited outranks sharper; screenshot detected by aspect+filename heuristics
  - [ ] Never proposes deleting *everything* in a group; never proposes deleting a favorite or a video
- Verification: `pytest tests/test_keeper.py`.
- Dependencies: Task 3. Files: `triphotos/keeper.py`, `tests/test_keeper.py`.
- Scope: S

**Task 7: Deletion plan model**
User selections → validated plan (`plan.json`): keep/delete sets per group,
protection-rule violations blocked with reasons, human-readable summary
(counts, estimated space reclaimed).
- Acceptance criteria:
  - [ ] Invalid plans rejected (delete-all, delete-favorite-without-override, delete-video-without-override, unknown UUID)
  - [ ] Summary numbers recomputed from the plan, not the UI state
- Verification: `pytest tests/test_plan.py`.
- Dependencies: Tasks 4, 6. Files: `triphotos/plan.py`, `tests/test_plan.py`.
- Scope: S

### Checkpoint: Core Engine
- [ ] All engine tests pass (`pytest -q`)
- [ ] Real-library scan produces sensible groups (spot-check 10 groups by eye)
- [ ] Review with human before UI work starts

### Phase 2 — App Shell & Scan Flow (vertical slice 1)

**Task 8: Server + window shell**
Entry point: Flask API on a random localhost port + `pywebview` window; app
lifecycle (single instance, clean shutdown, no stray processes).
- Acceptance criteria:
  - [ ] `python -m keepers` opens a titled window ("Keepers"), no address bar, no browser
  - [ ] `/api/health` responds from inside the window
  - [ ] Window close terminates the server thread
- Verification: launch manually; screenshot of the window; `pytest` smoke for API via test client.
- Dependencies: none (parallel with Phase 1). Files: `keepers/app.py`, `keepers/server.py`, `keepers/ui/index.html`.
- Scope: M

**Task 9: Library picker + access method (integrates Task 1's finding)**
Native dialog to choose any `.photoslibrary`; verify readability; show library
summary (name, asset count, db size, iCloud hints).
- Acceptance criteria:
  - [ ] Choosing the library via the in-window dialog grants read access (if that's the winning method), else first-run FDA instructions are shown with a re-check button
  - [ ] Unreadable/incompatible library → clear error, never a crash
- Verification: pick the real library from the UI → summary populated.
- Dependencies: Task 1, Task 8. Files: `keepers/app.py`, `keepers/server.py`, `keepers/ui/*`.
- Scope: M

**Task 10: Scan pipeline with live progress**
Background job: copy DB → read → group → hash → persist `analysis.json`;
progress endpoint (phase, %, counts, errors); resumable.
- Acceptance criteria:
  - [ ] UI shows phase-by-phase progress and final counts
  - [ ] Killing the app mid-scan and restarting resumes without redoing hashes
  - [ ] Scan of a 10k-asset library completes and writes `analysis.json`
- Verification: manual interrupt/resume test; timing logged.
- Dependencies: Tasks 3-5, 9. Files: `keepers/jobs.py`, `keepers/server.py`, `keepers/ui/*`.
- Scope: L (split: 10a backend job+API, 10b progress UI)

### Phase 3 — Review & Commit (vertical slice 2, the product)

**Task 11: Group review UI**
Grid of groups (thumbnails, confidence badge, capture time/place), expandable
group view with side-by-side assets, **keepers pre-checked**, click to toggle,
keyboard flow (next group, undo, select-all-suggested), settings panel for
time windows (defaults 10 s / 60 s) with rescan prompt on change.
- Acceptance criteria:
  - [ ] Pre-checked keepers match the engine's suggestion exactly (videos pre-checked as kept, never as deleted)
  - [ ] Favorites/protected items visually marked and unselectable-for-deletion without an explicit override toggle
  - [ ] Lazy thumbnail loading; scrolling 1,000 groups stays responsive
  - [ ] Settings panel changes time windows and offers rescan
- Verification: manual UX pass + browser-driver test asserting pre-selection logic against `analysis.json`.
- Dependencies: Tasks 6, 10. Files: `keepers/ui/*`, `keepers/server.py`.
- Scope: L (split: 11a group list, 11b group detail + selection + settings)

**Task 12a: PhotoKit live-state verifier (Swift helper)**
Small Swift CLI `keepers-verifier`: reads UUIDs (stdin or argv), prints JSON
`{uuid, favorite, edited, missing}` from a `PHAsset` fetch against the library
Photos currently has open. Compiled at first run with `swiftc`, binary cached
in the app data dir; availability checked during onboarding.
- Acceptance criteria:
  - [ ] Returns live `favorite`/`edited`/existence for a batch of UUIDs within seconds
  - [ ] Missing `swiftc` → commit blocked with Xcode CLT install guidance; explicit logged override is the only bypass
  - [ ] Verified against ≥10 real assets: results match what the Photos UI shows (favorite star, edit indicator)
- Verification: run against known UUIDs; compare with Photos UI; `pytest` on the JSON parsing side.
- Dependencies: Task 9 (app data dir + onboarding). Files: `keepers/verifier.swift`, `keepers/deleter.py`.
- Scope: M

**Task 12b: Commit flow (deletion)**
Summary review ("N photos → Recently Deleted, M kept, ~X GB") → guard checks
(correct library open — we open it and compare visible count; **PhotoKit
live re-check of favorite/edited for every candidate via the 12a helper**) →
batched AppleScript deletes → results report with per-UUID outcomes.
- Acceptance criteria:
  - [ ] Nothing is deleted before an explicit confirmation showing exact counts
  - [ ] Wrong library open / count mismatch → abort with explanation
  - [ ] Candidate with live `favorite` or `edited` flag → skipped and reported, unless a per-item override was set
  - [ ] Every outcome logged per UUID (deleted / skipped-favorite / skipped-edited / missed) to `deletion-log.json`
- Verification: Task 2's bridge + a disposable library copy first; then one real commit on a small group, confirmed in Recently Deleted.
- Dependencies: Tasks 2, 7, 11, 12a. Files: `keepers/deleter.py`, `keepers/server.py`, `keepers/ui/*`.
- Scope: M

### Checkpoint: End-to-End
- [ ] Pick → scan → review → commit → Recently Deleted, on the real library with a small batch
- [ ] Favorites and edited items provably untouched (including one favorited *after* scan)
- [ ] Human validates the whole flow before robustness work

### Phase 4 — Robustness & Packaging

**Task 13: Protection rules hardening**
Favorites/hidden/edited protection: live re-check via the Task 12a helper at
every commit + explicit override UI; "never delete the last keeper" invariant;
reduced-protection path (Decision 8) logged loudly.
- Acceptance criteria:
  - [ ] Favorite or edit added *after* scan survives commit (live re-check test)
  - [ ] Every override is recorded in `deletion-log.json` with a reason code
- Verification: scenario tests against a fixture library copy.
- Dependencies: Task 12b. Files: `keepers/deleter.py`, `keepers/plan.py`.
- Scope: S

**Task 14: Degraded-environment matrix**
iCloud-optimized library (originals missing), videos-only groups, library with
alien schema (fallback to `osxphotos` or clear "unsupported" error), non-ASCII
library names/paths (e.g. `Photothèque`), empty library.
- Acceptance criteria:
  - [ ] Each scenario either works or fails with a specific, actionable message
  - [ ] pHash fallback path exercised at least once with originals absent
- Verification: fixture-driven tests + at least one real non-default scenario.
- Dependencies: Tasks 5, 9. Files: `keepers/reader.py`, `keepers/hashing.py`.
- Scope: M

**Task 15: Performance pass at 100k scale**
Benchmark and fix: DB read time, grouping time, hash throughput (parallelized),
API pagination, thumbnail streaming, UI virtualization.
- Acceptance criteria:
  - [ ] Recorded numbers for scan/hash/UI on a large library (this machine's library as proxy)
  - [ ] UI never loads >~200 thumbnails at once
- Verification: timing logs committed to `docs/benchmarks.md`.
- Dependencies: Tasks 10, 11. Files: various.
- Scope: M

**Task 16: Packaging as a real `.app`**
`py2app`/PyInstaller bundle with icon, app name "Keepers", single-instance
behavior, first-run onboarding (permission instructions + verifier build
check), version stamp. Distribution stays local (no signing/notarization) but
the bundle must launch on a double-click.
- Acceptance criteria:
  - [ ] `.app` launches from Finder with no terminal
  - [ ] First-run flow explains and verifies required permissions (library access, Automation, verifier availability)
  - [ ] Uninstall = delete app + data dir, documented
- Verification: launch from Finder on a fresh-ish state; permissions flow completed.
- Dependencies: Tasks 9, 12b. Files: `pyproject.toml`, `assets/`.
- Scope: M

### Checkpoint: Done
- [ ] Full flow works from a double-clicked app
- [ ] All tests pass; benchmarks recorded
- [ ] Intent statement above re-read and still accurate

## Risks and Mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| TCC blocks library reads (confirmed live) | High | Task 1 probes both paths; worst case: one-time Full Disk Access grant with guided first-run UI |
| AppleScript delete is under-documented (sdef says albums-only; live projects say it works) | High | Task 2 probes it on day one; fallback = PhotoKit delete via the Task 12a helper; second fallback = export UUID list for manual deletion |
| Deleting from the *wrong* open library | High | App opens the chosen library itself, verifies before commit (visible count vs. scan count), aborts on mismatch |
| PhotoKit verifier unbuildable (no `swiftc` / Xcode CLT) | High | Commit blocked with CLT install guidance; explicit logged override is the only bypass — never silent degradation (Decision 8); optionally ship a prebuilt arm64 helper later |
| `Photos.sqlite` schema drift on future macOS | Med | Runtime `PRAGMA` introspection; fixture tests for both known layouts; `osxphotos` fallback reader |
| iCloud-optimized libraries: originals absent | Med | Per-asset existence check + thumbnail-hash fallback (already in Task 5/14 design) |
| Scale (100k+) UI lag | Med | Pagination, virtualization, hash cache; Task 15 benchmarks |
| `pywebview` platform quirks | Low | Shell keeps Flask API usable; worst case swap windowing layer without touching engine/UI code |
| Wrong "keep" suggestion mass-deleted | Med | Nothing auto-commits; commit screen states exact counts; 30-day Recently Deleted backstop |

## Resolved Decisions (formerly Open Questions)

| Question | Decision |
|---|---|
| Edited-state guarantee | **PhotoKit live verifier from day one** (Task 12a); commit blocked without it, explicit logged override only |
| UI language | English |
| App display name | **Keepers** (window, Dock, bundle; repo folder stays `tri-photos`) |
| Time windows | Adjustable in settings; defaults tight ≤10 s / loose ≤60 s; rescan offered on change |
| Videos | Grouped with photos, **never compared to photos**; always default-kept; manual opt-in to delete; never hashed |
| v1 scope | Deletion-only; export explicitly deferred |

## Parallelization Notes

- Tasks 1 ∥ 2 ∥ 8 (no shared dependencies).
- Phase 1 tasks are sequential after Task 3 (reader first), but 3→{4,5,6} fan out once the `Asset` type exists.
- UI tasks (11-12b) need the API contract from Task 10 — define `analysis.json` / REST shapes before parallel work.
- Task 12a (Swift helper) is independent of Phases 1-2 and can run anytime before 12b.

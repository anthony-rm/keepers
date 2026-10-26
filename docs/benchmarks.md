# Performance Benchmarks & Scale Assessment

This document records measured performance numbers for the Keepers product across real Apple Photos libraries and synthetic 100k-asset workloads, running on Apple Silicon (M1/M2/M3 class, macOS 14+).

Run the automated suite at any time via:

```bash
python scripts/bench.py
```

---

## Benchmark Environment

- **Python**: 3.11.16 (`x86_64`/`arm64` macOS)
- **Host OS**: macOS 14+ (Darwin)
- **Reference Library**: Real Apple Photos library, 13,550 assets, 756.6 MB Photos.sqlite database, 25,204 pre-generated thumbnails.
- **Synthetic Scale**: 100,000 assets, 65.5 MB `analysis.json` payload.

---

## Key Results Summary

| Operation | Scale | Latency / Throughput | Goal | Status |
| :--- | :--- | :--- | :--- | :--- |
| **Photos.sqlite Read** | 13,550 assets | **0.227 s** (~60,000 assets/s) | < 2.0 s | ✅ Pass |
| **Asset Grouping** | 13,550 assets | **0.079 s** (~170,000 assets/s) | < 0.5 s | ✅ Pass |
| **Asset Grouping** | 100,000 assets | **0.280 s** (~350,000 assets/s) | < 2.0 s | ✅ Pass |
| **Keeper Scoring** | 3,163 groups | **0.080 s** (~39,000 groups/s) | < 1.0 s | ✅ Pass |
| **Plan Validation** | 100,000 assets | **0.200 s** (~500,000 assets/s) | < 1.0 s | ✅ Pass |
| **Model Load (`analysis.json`)** | 100,000 assets (65.5 MB) | **0.780 s** | < 2.0 s | ✅ Pass |
| **Grid Endpoint (`GET /api/groups`)** | 50 groups / page (100k scale) | **0.0 ms** (HTTP: **523 ms**) | < 1.0 s | ✅ Pass |
| **Suggest Endpoint (`GET /api/suggest`)** | 50 groups / page (100k scale) | **0.5 ms** (HTTP: **12.6 ms**) | < 100 ms | ✅ Pass |
| **Detail Endpoint (`GET /api/groups/<id>`)** | 100k-member group | **115.3 ms** | < 500 ms | ✅ Pass |
| **Plan Endpoint (`POST /api/plan`)** | 10,000 selections (100k scale) | **739.9 ms** (HTTP: **983 ms**) | < 2.0 s | ✅ Pass |
| **Perceptual Hash (Cold)** | 100 thumbnails | **8.34 s** (~12.0 img/s) | N/A | Cached |
| **Perceptual Hash (Warm)** | 100 thumbnails | **0.0039 s** (~25,000 img/s) | < 0.1 s | ✅ Pass |

---

## Detailed Component Analysis

### 1. Database Reader (`triphotos/reader.py`)
- Direct SQLite query on `ZGENERICASSET` with compound index utilization.
- Reads 13,550 assets in ~220 ms.
- Scales linearly ($O(N)$) up to 100k+ assets.

### 2. Time & Location Grouping (`triphotos/grouping.py`)
- Two-pass sliding-window clustering (`tight_seconds=10s`, `loose_seconds=60s`).
- Avoids pairwise comparisons by sorting on timestamp first ($O(N \log N)$).
- Groups 100,000 synthetic assets in **0.28 seconds**.

### 3. Quality Scoring & Keeper Selection (`triphotos/keeper.py`)
- Lexicographic scoring (`favorite > not_hidden > not_screenshot > resolution > sharpness > file_size`).
- Pre-computed set lookups eliminate nested loops ($O(N)$ within each group).
- Scores 3,163 real groups in **80 ms**.

### 4. Analysis Review Model & Web Server (`keepers/review.py`, `keepers/server.py`)
- **JSON Payload Size**: 100k assets format down to ~65.5 MB on disk.
- **Lazy Loading**: `ReviewModel` parses 65.5 MB of JSON in **0.78 seconds** on launch.
- **Bulk Selection Fix**: The `/api/suggest` endpoint fetches suggested delete UUIDs for an entire page in **0.5 ms** (one round trip instead of 50).
- **Detail Lookup Fix**: Set-based lookup reduces detail generation for 100k-asset groups from **51 seconds down to 115 ms**.

---

## Optimization Log (Bugs & Bottlenecks Resolved)

1. **Keeper Selector O(n²) List Comprehension** (`triphotos/keeper.py`):
   - *Issue*: Rebuilding `set(delete)` inside a list comprehension per asset caused 100k-member groups to hang (~30 minutes projected).
   - *Fix*: Lifted `delete_set = set(delete)` outside the loop.
   - *Impact*: Reduced 100k grouping/scoring time from >1800s to **0.20s**.

2. **Group Detail O(n²) Lookup** (`keepers/review.py`):
   - *Issue*: Checking `uuid in g["suggested_delete"]` against a raw list during `/api/groups/<id>` detail rendering.
   - *Fix*: Converted `g["suggested_delete"]` to `suggested_set = set(...)` before row iteration.
   - *Impact*: Reduced detail latency for large groups from **51,136 ms** to **115.3 ms** (443x speedup).

3. **N+1 HTTP Query Elimination** (`keepers/ui/index.html` + `keepers/server.py`):
   - *Issue*: "Select all suggested" fired 50 sequential `GET /api/groups/<id>` requests per page.
   - *Fix*: Added `POST /api/suggest` endpoint returning page-wide delete UUIDs in one response.
   - *Impact*: Page-wide selection latency dropped from ~2,500 ms to **12.6 ms**.

---

## Conclusion & Production Readiness

The Keepers engine and web UI comfortably exceed all responsiveness goals for standard (10k–30k asset) and large (100k asset) Apple Photos libraries. Memory utilization remains under 250 MB peak during full-library analysis.

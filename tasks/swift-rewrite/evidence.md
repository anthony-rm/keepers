# Evidence — Swift/SwiftUI rewrite feasibility probes

Host: macOS 27.0.1, SDK 27.2 (`xcrun --show-sdk-version`), Swift 6.4.2
(`swiftc --version`: swiftlang-6.4.2.1.9), Xcode CLT at
`/Library/Developer/CommandLineTools`. All probes are **compile-only**
typechecks: no PhotoKit call executed, no authorization needed. Probe sources
under `/tmp/keepers_swift_probe/probe*.swift` (re-create any of them and
re-run the same commands to reproduce).

Unless noted, every command is:

    swiftc -typecheck -swift-version 5 -target arm64-apple-macos13.0 <file>

i.e. verified **against a macOS 13 deployment target**, not just the current
OS.

---

## 1. PHAsset read surface — VERIFIED (macOS 13)

probe3.swift typechecks clean:

    import Photos
    func p(_ a: PHAsset) {
        let _: PHAssetMediaSubtype = a.mediaSubtypes
        let _: Bool = a.representsBurst
        let _: String? = a.burstIdentifier   // header: API_AVAILABLE(macos(10.15))
        let _: Bool = a.hasAdjustments       // header: API_AVAILABLE(macos(12))
        let _: Bool = a.isHidden
        let _: Bool = a.isFavorite
        let _: CLLocation? = a.location
        let _: Date? = a.creationDate
    }

Subtype markers the grouping engine needs (PhotosTypes.h):

    PHAssetMediaSubtypePhotoPanorama      (1UL << 0)
    PHAssetMediaSubtypePhotoScreenshot    (1UL << 2)  API_AVAILABLE(ios 9)      // macOS: unguarded → 10.13+
    PHAssetMediaSubtypePhotoLive          (1UL << 3)
    PHAssetMediaSubtypePhotoDepthEffect   (1UL << 4)  macos(10.12.2)

Also present on macOS 13: `pixelWidth/Height`, `mediaType`,
`playbackStyle` (10.15+), `localIdentifier`,
`modificationDate`.

**NOT available on macOS** (iOS-only — do not base any feature on them):

- `PHAsset.photoCount`
- `PHAsset.fileName`
- `PHAsset.uniformTypeIdentifier`       (macOS 26 has `contentType`; skip)
- `PHAsset.adjustmentDate`             (use `hasAdjustments` only)
- `PHAsset.isSyncStatusHidden`

Filenames/watermark-like signals are therefore gone; the engine does not
need them (screenshot detection now uses `mediaSubtypes.contains(.photoScreenshot)`,
which is Apple's own flag — strictly better than the Python heuristics).

## 2. Fetch + change observation — VERIFIED (macOS 13)

probe5b.swift typechecks clean:

    let opts = PHFetchOptions()
    opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
    opts.includeHiddenAssets = true
    let r: PHFetchResult<PHAsset> = PHAsset.fetchAssets(with: opts)
    r.enumerateObjects { a, idx, stop in ... }

- `PHPhotoLibraryChangeObserver.photoLibraryDidChange(_:)` — available
  macOS 10.13+ (**live in-session invalidation**: verified in probe2.swift class `Obs`).
- `PHPhotoLibrary.fetchPersistentChangesSinceToken` /
  `currentChangeToken` — **macOS 13+** (PHPhotoLibrary.h:166-168) for
  cross-session change detection (the "analysis is stale" signal).

## 3. Deletion — VERIFIED, with one API correction

probe5b.swift typechecks clean on macOS 13:

    try await PHPhotoLibrary.shared().performChanges {
        PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
    }

Two corrections to what the review round claimed:

- The Swift array must be cast: `assets as NSFastEnumeration` (bare
  `[PHAsset]` fails: *"argument type '[PHAsset]' does not conform to
  expected type 'NSFastEnumeration'"*).
- **`PHPhotoLibraryPerformChangesOptions` with `.userAllowed(shouldRegisterUndo:)`
  does NOT exist on macOS** — no such symbol in Photos headers; the undo
  registration API is iOS-only. → No Cmd-Z for deletes; Recently Deleted
  (30 days) is the sole recovery path, same as the current app. The plan drops
  the undo-registration claim.

Swift concurrency: `performChanges` is `NS_SWIFT_ASYNC_THROWS_ON_FALSE`
(PHPhotoLibrary.h:142), so the async/await form above is the canonical bridge.

## 4. Vision feature prints — VERIFIED (macOS 13)

probe5b.swift typechecks clean:

    let req = VNGenerateImageFeaturePrintRequest()
    try VNImageRequestHandler(cgImage: img).perform([req])
    let o1 = req.results?.first as! VNFeaturePrintObservation
    var d: Float = 0
    try o1.computeDistance(&d, to: o2)     // pair distance, returns Float

`usesCPUOnly` settable (probe2, section 4). Requests run on the Neural
Engine when available. No live distance-quality measurement was made —
**the threshold value is unverified** and must be calibrated in Task 10
against the real library (a `--dump-distances` CLI mode on a sacrificial
library).

## 5. Thumbnails — VERIFIED, with one import requirement

The macOS overload of the thumbnail request **compiles only with
`import AppKit`** — without it the selector is not visible in Swift
(the only visible `requestImage` returns the macabi `UIImage` variant):

    import Photos
    import AppKit
    let id = m.requestImage(for: a, targetSize: .zero, contentMode: .aspectFit,
                            options: o) { (ns: NSImage?, info: [AnyHashable: Any]?) in }

(probe10.swift — clean typecheck on macOS 13. probe7/probe9 without the
AppKit import fail with "no member 'requestImage'".)

`PHAssetResource` + `PHAssetResourceManager.requestData` (original bytes,
`isNetworkAccessAllowed` for iCloud-optimized libraries) — verified available
in probe7. `PHImageRequestOptions.isNetworkAccessAllowed`, `.deliveryMode`,
`.progressHandler` all present (probe7).

## 6. Library access model — VERIFIED

`PHPhotoLibrary.authorizationStatus(for: .readWrite)` compiles on macOS 13
(probe4 section 6). No Full Disk Access needed for the PhotoKit path.

## 7. Toolchain — VERIFIED, with one test-framework correction

- `swift build` / `swift test` (Swift Package Manager) work with the CLT —
  this is how the Python project's helper builds today. Verified by Task 1:
  `swift build` produces all three targets in ~33 s cold, on
  `-target arm64-apple-macos13.0`.
- **`import XCTest` does NOT resolve with the CLT alone.** The framework
  directory holds `Testing.framework` (Swift Testing) but no `XCTest`, so
  `error: unable to resolve module dependency: 'XCTest'` is what a fresh test
  target hits. Use Swift Testing (`import Testing`, `@Test`, `#expect`)
  throughout. Repro: add `import XCTest` to any test target and run
  `swift test`.
- Consequence of the same install: `Testing.framework` is built for macOS 14,
  so linking it warns *"building for macOS-13.0, but linking with dylib
  …Testing… which was built for newer version 14.0"*. The *test* targets
  therefore execute on a 14+ host while every shipping target stays at
  macOS 13 — the plan's deployment floor is unaffected (nothing shipped links
  Testing).
- Cold-build flake: the explicit-module build intermittently *omits* the
  `-load-resolved-plugin …libTestingMacros` argument from a compile command,
  which then dies with `external macro implementation type 'TestingMacros.…'
  could not be found`. Observed on both `swift build` and `swift test`,
  ~30 % of incremental builds; always passes on an immediate retry, and the
  plugin dylib is present and untouched. Upstream SwiftPM/explicit-modules
  race (Swift 6.4.2 + CLT only), not a source problem.
  `scripts/verify_swift.sh` retries both build and test steps (max 3 attempts)
  on exactly that signature and fails normally on anything else.
- **SwiftUI's `@State` does not compile with this CLT at all.** In SDK 27's
  SwiftUICore interface, `@State` is declared as a macro
  (`#externalMacro(module: "SwiftUIMacros", type: "StateMacro")`), and the
  plugin dylib that implements it ships with full Xcode — it is absent from
  the CLT (verified: `libSwiftUIMacros` exists nowhere on this machine).
  Any `@State` therefore fails with
  *"external macro implementation type 'SwiftUIMacros.StateMacro' could not
  be found"*, deterministically, not as a flake. `@StateObject` and
  `@Published` are property wrappers, not macros, and compile fine.
  Architectural consequence, already applied: **no `@State` exists anywhere
  in the app target** — all view-local mutable state rides `AppModel`
  (`compareGroup`, `compareIndex`) or the injected stores. Record this in
  any new view before it costs you an hour.

- `xcodebuild` exists on PATH, but only the CLT is installed
  (`xcode-select -p` → `/Library/Developer/CommandLineTools`). **Unverified**:
  whether full Xcode is needed for anything in this plan. It is not needed
  for `swift build`; an `.app` bundle is assembled by a shell script the same
  way `scripts/build_app.sh` does it for PyInstaller today. Notarization
  requires a Developer ID + `notarytool` (Apple Developer account) —
  **resolved by the user: no account, permanently.** Ad-hoc signing
  (current status of the Python app) is the end state of record.

## 8. Performance claims — UNVERIFIED at runtime (compile-verified only)

- PhotoKit enumeration of a large library in ~seconds — plausible but not
  measured; Task 3 includes a benchmark on the real 13.5k-asset library.
- Feature print throughput (~10-30 ms/pair on ANE) — not measured; Task 10
  measures and calibrates.

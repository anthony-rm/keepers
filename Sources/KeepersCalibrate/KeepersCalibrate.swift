import Foundation
import KeepersCore
import KeepersPhotoKit

/// Calibration tool.
///
/// Groups the library exactly the way the app does (time-window anchor,
/// similarity never affects membership), computes the real Vision
/// feature-print distance for every photo pair inside every group, and
/// prints the distribution — so the per-mode thresholds land on measurements
/// instead of provisional defaults.
///
/// Read-only: it never deletes. It is a separate *executable* because the
/// main app's authorization identity differs from a CLI's — macOS asks for
/// photo access once when this runs.
///
/// Threading note: the whole measurement runs inside a background Task, off
/// the main actor — `FeaturePrintComparer` refuses to block the main thread,
/// and a CLI's `main` is main-thread by default.
@main
struct KeepersCalibrate {
    static func main() async {
        // Hop off the main thread for the entire measurement: the comparer
        // deliberately returns nil ("uncomparable") when called on main,
        // which would silently produce an empty report.
        try? await Task.sleep(nanoseconds: 1)   // let the run loop settle
        await Task.detached(priority: .utility) {
            await Self.measure()
        }.value
    }

    static func measure() async {
        let granted = await PhotoKitLibraryAdapter.requestAuthorization()
        guard granted else {
            print("Photo access was not granted; nothing to measure.")
            return
        }

        let loader = PhotoKitLibraryAdapter()
        let configuredWorkers = Int(ProcessInfo.processInfo.environment["KEEPERS_PRINT_WORKERS"] ?? "") ?? 0
        let comparer = FeaturePrintComparer(cacheURL: FeaturePrintCacheStore.defaultURL(),
                                            workers: configuredWorkers)
        let libraryToken = loader.captureToken()

        print("Loading the library…")
        guard let assets = try? await loader.loadAll() else {
            print("Could not read the library.")
            return
        }
        print("Loaded \(assets.count) assets.")
        comparer.prepareForLibrary(changeToken: libraryToken)

        // Cluster at Normal. The report shows per-kind and per-confidence
        // slices, which is what threshold-setting needs: burst-linked tight
        // pairs are the presumptive same-shot population, loose low pairs the
        // presumptive different-scene one.
        let settings = GroupingSettings.Sensitivity.normal.settings
        let result = groupAssets(assets, settings: settings)
        print("Grouped into \(result.groups.count) candidate groups "
              + "(\(result.groupedAssetCount) grouped assets).")

        let photoIds = Set(assets.filter(\.isPhoto).map(\.localIdentifier))
        let assetsById = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
        // Batch-derive the prints once up front: measuring the loops below
        // pair-by-pair would fetch ~6.7k frames serially. The same prints are
        // reused by the content-pass re-runs at the end.
        let measureIds = Set(result.groups.flatMap(\.assetIdentifiers)).sorted().filter { id in
            guard let a = assetsById[id] else { return false }
            return a.isPhoto && !a.isLive
        }
        comparer.prefetch(measureIds)

        func pairs(of photos: [String]) -> [(String, String)] {
            guard photos.count >= 2 else { return [] }
            var out: [(String, String)] = []
            for i in 0..<photos.count {
                for j in (i + 1)..<photos.count {
                    out.append((photos[i], photos[j]))
                }
            }
            return out
        }

        var byKind: [Group.Kind: [Float]] = [:]
        var byConfidence: [Group.Confidence: [Float]] = [:]
        var sameShot: [Float] = []
        var mixed: [Float] = []
        var editedAdjacent: [Float] = []
        var failures = 0
        var measured = 0

        // A library may have no burst-linked groups, leaving the same-shot
        // population empty. Edited photos within one tight window of their
        // twin stand in: an edit is a deliberate same-thing relationship, the
        // closest thing to a same-shot label the library itself exposes.
        let editedIds = Set(assets.filter(\.hasAdjustments).map(\.localIdentifier))
        var nextGap: [String: Double] = [:]
        var prevGap: [String: Double] = [:]
        let dated = assets.filter { $0.creationDate != nil && !$0.isVideo }
        for (a, b) in zip(dated, dated.dropFirst()) {
            let gap = b.creationDate!.timeIntervalSince(a.creationDate!)
            nextGap[a.localIdentifier] = min(nextGap[a.localIdentifier] ?? .infinity, gap)
            prevGap[b.localIdentifier] = min(prevGap[b.localIdentifier] ?? .infinity, gap)
        }
        let tightWindow = settings.tightSeconds

        for group in result.groups {
            let photos = group.assetIdentifiers.filter { photoIds.contains($0) }
            for (a, b) in pairs(of: photos) {
                guard let d = comparer.distance(between: a, and: b) else {
                    failures += 1
                    continue
                }
                measured += 1
                byKind[group.kind, default: []].append(d)
                byConfidence[group.confidence, default: []].append(d)
                if group.signals.burstLinked {
                    sameShot.append(d)
                } else {
                    mixed.append(d)
                }
                if editedIds.contains(a) || editedIds.contains(b) {
                    let gaps = [nextGap[a] ?? .infinity, prevGap[a] ?? .infinity,
                                nextGap[b] ?? .infinity, prevGap[b] ?? .infinity]
                    if gaps.min()! <= tightWindow {
                        editedAdjacent.append(d)
                    }
                }
            }
        }

        // Adjacent-pair distances inside the time candidates: the rough shape
        // of the distribution the content pass thresholds sit in.
        // A likeness cutoff should leave same-shot edges (burst-linked
        // groups) below it and different-subject edges above it.
        var adjacentBurst: [Float] = []
        var adjacentMixed: [Float] = []
        for group in result.groups where group.kind == .tight || group.kind == .loose {
            let members = group.assetIdentifiers.compactMap { assetsById[$0] }
            for (a, b) in zip(members, members.dropFirst()) {
                guard a.isPhoto, b.isPhoto, !a.isLive, !b.isLive else { continue }
                guard let d = comparer.distance(between: a.localIdentifier, and: b.localIdentifier) else {
                    failures += 1
                    continue
                }
                if group.signals.burstLinked {
                    adjacentBurst.append(d)
                } else {
                    adjacentMixed.append(d)
                }
            }
        }

        print("Measured \(measured) in-group pairs (\(failures) unmeasurable).")

        func report(_ title: String, _ values: [Float]) {
            guard !values.isEmpty else {
                print("\(title): no pairs")
                return
            }
            let sorted = values.sorted()
            func pct(_ p: Double) -> Float {
                let idx = Int(Double(sorted.count - 1) * p)
                return sorted[min(sorted.count - 1, idx)]
            }
            func f(_ x: Float) -> String { String(format: "%.4f", x) }
            print("\(title): n=\(sorted.count)  min=\(f(sorted[0]))  "
                + "p10=\(f(pct(0.10)))  p25=\(f(pct(0.25)))  "
                + "median=\(f(pct(0.5)))  p75=\(f(pct(0.75)))  "
                + "p90=\(f(pct(0.90)))  max=\(f(sorted[sorted.count - 1]))")
        }

        print()
        report("burst-linked groups (presumed same shot)", sameShot)
        report("edited-adjacent pairs (pseudo same shot)", editedAdjacent)
        report("non-burst groups (mixed population)", mixed)
        report("adjacent pairs in burst-linked groups", adjacentBurst)
        report("adjacent pairs in non-burst groups", adjacentMixed)
        let thresholds: [Float] = [0.50, 0.55, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85, 0.90, 0.95, 1.00]
        print()
        print("split cutoff   burst-linked over cutoff      non-burst over cutoff")
        for threshold in thresholds {
            let burstOver = adjacentBurst.filter { $0 > threshold }.count
            let mixedOver = adjacentMixed.filter { $0 > threshold }.count
            let burstPercent = adjacentBurst.isEmpty ? 0
                : Double(burstOver) / Double(adjacentBurst.count) * 100
            let mixedPercent = adjacentMixed.isEmpty ? 0
                : Double(mixedOver) / Double(adjacentMixed.count) * 100
            print(String(format: "  %.2f         %5d/%-5d (%5.1f%%)      %5d/%-5d (%5.1f%%)",
                         threshold, burstOver, adjacentBurst.count, burstPercent,
                         mixedOver, adjacentMixed.count, mixedPercent))
        }
        print()
        for kind in [Group.Kind.tight, .loose] {
            report("kind=\(kind.rawValue)", byKind[kind] ?? [])
        }
        for confidence in Group.Confidence.allCases {
            report("confidence=\(confidence.rawValue)", byConfidence[confidence] ?? [])
        }
        print()

        // End-to-end look at the content pass at each slider stop: the
        // comparer has already memoized the prints this needs, so the re-runs
        // take seconds. Candidates are the time-only chain result; resolved
        // is what the review actually shows at that stop's likeness threshold.
        for stop in GroupingSettings.Sensitivity.allCases {
            let stopSettings = stop.settings
            let candidates = groupAssetsTimePasses(assets, settings: stopSettings,
                                                   measureSimilarity: false)
            let resolved = groupAssetsResolveTimeGroupsByContent(
                candidates, assets: assets, settings: stopSettings, comparer: comparer)
            print("Content pass at \(stop.rawValue) "
                  + "(likeness <= \(String(format: "%.2f", stopSettings.featurePrintMaxDistance))): "
                  + "\(candidates.groups.count) candidates -> \(resolved.groups.count) groups; "
                  + "grouped assets \(candidates.groupedAssetCount) -> \(resolved.groupedAssetCount); "
                  + "\(resolved.ungroupedIdentifiers.count) ungrouped")
        }
        print()
    }
}

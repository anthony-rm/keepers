import Foundation
import KeepersCore
import KeepersPhotoKit

/// Task 10's calibration tool.
///
/// Groups the library exactly the way the app does (time-window anchor,
/// similarity never affects membership), computes the real Vision
/// feature-print distance for every photo pair inside every group, and
/// prints the distribution — so the per-mode thresholds land on measurements
/// instead of the plan's provisional numbers.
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
        let comparer = FeaturePrintComparer()

        print("Loading the library…")
        guard let assets = try? await loader.loadAll() else {
            print("Could not read the library.")
            return
        }
        print("Loaded \(assets.count) assets.")

        // Cluster at Normal. The report shows per-kind and per-confidence
        // slices, which is what threshold-setting needs: burst-linked tight
        // pairs are the presumptive same-shot population, loose low pairs the
        // presumptive different-scene one.
        let settings = GroupingSettings.Sensitivity.normal.settings
        let result = groupAssets(assets, settings: settings)
        print("Grouped into \(result.groups.count) candidate groups "
              + "(\(result.groupedAssetCount) grouped assets).")

        let photoIds = Set(assets.filter(\.isPhoto).map(\.localIdentifier))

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

        // This library has no burst-linked groups (Task 10), so bursts alone
        // leave the same-shot population empty. Edited photos within one
        // tight window of their twin stand in: an edit is a deliberate
        // same-thing relationship, the closest thing to a same-shot label
        // the library itself exposes.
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
        print()
        for kind in [Group.Kind.tight, .loose] {
            report("kind=\(kind.rawValue)", byKind[kind] ?? [])
        }
        for confidence in Group.Confidence.allCases {
            report("confidence=\(confidence.rawValue)", byConfidence[confidence] ?? [])
        }
    }
}

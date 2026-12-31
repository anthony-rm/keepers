import AppKit
import Foundation
import KeepersCore
import KeepersPhotoKit

/// Calibration tool.
///
/// Groups the library exactly the way the app does (time-window anchor,
/// similarity never affects membership), computes the real Vision
/// feature-print distance for every photo pair inside every group, and
/// prints the distribution — so the per-mode thresholds land on measurements
/// instead of provisional defaults. Per-stop counts also show what the review
/// surface gets after the content pass (kind and confidence, i.e. what
/// "Certain matches only" keeps).
///
/// `--sample <dir>` additionally writes contact sheets of evenly spaced high-
/// and medium-confidence groups at Normal, for eyeballing the filter's
/// precision on real photos. It reads the library and writes PNGs only.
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

        let photoIds = Set(assets.map(\.localIdentifier))
        let assetsById = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
        // Batch-derive the prints once up front: measuring the loops below
        // pair-by-pair would fetch ~6.7k frames serially. The same prints are
        // reused by the content-pass re-runs at the end.
        let measureIds = Set(result.groups.flatMap(\.assetIdentifiers)).sorted().filter { id in
            guard let a = assetsById[id] else { return false }
            return !a.isLive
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
        let dated = assets.filter { $0.creationDate != nil }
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
                guard !a.isLive, !b.isLive else { continue }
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
        print("(confidence above is the time-pass tier before the content pass rescores groups)")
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

            // What the review actually shows at this stop: the content pass
            // rescores every surviving group, which is where "Certain matches
            // only" (high) comes from.
            let kinds: [Group.Kind] = [.tight, .loose, .screenshot, .lookalike]
            let kindSummary = kinds.map { kind in
                "\(kind.rawValue)=\(resolved.groups.filter { $0.kind == kind }.count)"
            }.joined(separator: " ")
            let confidenceSummary = Group.Confidence.allCases.map { confidence in
                let groups = resolved.groups.filter { $0.confidence == confidence }
                let photos = groups.reduce(0) { $0 + $1.assetIdentifiers.count }
                return "\(confidence.rawValue)=\(groups.count) groups (\(photos) photos)"
            }.joined(separator: " ")
            print("  by kind: \(kindSummary); by confidence: \(confidenceSummary)")
        }
        if let sampleDir = sampleDirectoryArgument() {
            let normal = GroupingSettings.Sensitivity.normal.settings
            let candidates = groupAssetsTimePasses(assets, settings: normal, measureSimilarity: false)
            let resolved = groupAssetsResolveTimeGroupsByContent(
                candidates, assets: assets, settings: normal, comparer: comparer)
            await writeSampleSheets(into: sampleDir, groups: resolved.groups)
        }
        print()
    }

    /// `--sample <dir>`: also write contact sheets of evenly spaced high- and
    /// medium-confidence groups at Normal, for eyeballing what "Certain matches
    /// only" lets through on this library. Reads the library, writes PNGs only.
    static func sampleDirectoryArgument() -> URL? {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--sample"), flag + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[flag + 1], isDirectory: true)
    }

    @MainActor
    static func writeSampleSheets(into dir: URL, groups: [Group]) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let perConfidence = 12
        let rowsPerSheet = 6
        let tile: CGFloat = 200, pad: CGFloat = 8, caption: CGFloat = 24
        let columns = 5

        for confidence in [Group.Confidence.high, .medium] {
            let pool = groups
                .filter { $0.confidence == confidence && $0.assetIdentifiers.count >= 2 }
                .sorted { $0.groupKey < $1.groupKey }
            guard !pool.isEmpty else { continue }
            let picks: [Group]
            if pool.count <= perConfidence {
                picks = pool
            } else {
                picks = (0..<perConfidence).map { index in
                    pool[index * (pool.count - 1) / (perConfidence - 1)]
                }
            }
            for sheetIndex in 0..<(picks.count + rowsPerSheet - 1) / rowsPerSheet {
                let chunk = Array(picks[sheetIndex * rowsPerSheet..<min(picks.count, sheetIndex * rowsPerSheet + rowsPerSheet)])
                let width = Int(CGFloat(columns) * tile + CGFloat(columns + 1) * pad)
                let rowHeight = Int(tile + caption + pad)
                let height = Int(CGFloat(chunk.count) * CGFloat(rowHeight) + pad)

                // Load every thumbnail first: drawing must not await.
                var loaded: [[(NSImage, Int)]] = []
                for group in chunk {
                    var row: [(NSImage, Int)] = []
                    for (index, id) in group.assetIdentifiers.prefix(columns).enumerated() {
                        if let image = await ThumbnailStore.image(
                            for: id, pixelSize: tile, fit: .fill, timeout: 20) {
                            row.append((image, index))
                        }
                    }
                    loaded.append(row)
                }

                guard let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { continue }
                let graphics = NSGraphicsContext(cgContext: context, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                NSColor.windowBackgroundColor.setFill()
                NSRect(x: 0, y: 0, width: width, height: height).fill()

                for (rowIndex, group) in chunk.enumerated() {
                    let members = group.assetIdentifiers
                    let label = "\(group.confidence.rawValue) \(group.kind.rawValue)  \(members.count) photos"
                        + (members.count > columns ? "  (+\(members.count - columns) more)" : "")
                    let rowTop = CGFloat(height) - pad - CGFloat(rowIndex) * CGFloat(rowHeight)
                    let captionRect = NSRect(x: pad, y: rowTop - caption, width: CGFloat(width) - 2 * pad, height: caption)
                    (label as NSString).draw(in: captionRect, withAttributes: [
                        .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                        .foregroundColor: NSColor.labelColor,
                    ])
                    for (image, column) in loaded[rowIndex] {
                        let rect = NSRect(x: pad + CGFloat(column) * (tile + pad),
                                          y: rowTop - caption - pad - tile,
                                          width: tile, height: tile)
                        image.draw(in: rect)
                        let badge = "\(column + 1)" as NSString
                        badge.draw(in: NSRect(x: rect.minX + 6, y: rect.minY + 6, width: 60, height: 18),
                                   withAttributes: [
                                       .font: NSFont.systemFont(ofSize: 13, weight: .bold),
                                       .foregroundColor: NSColor.white,
                                       .backgroundColor: NSColor.black.withAlphaComponent(0.55),
                                   ])
                    }
                }
                NSGraphicsContext.restoreGraphicsState()

                guard let cgImage = context.makeImage() else { continue }
                let rep = NSBitmapImageRep(cgImage: cgImage)
                guard let png = rep.representation(using: .png, properties: [:]) else { continue }
                let name = String(format: "normal-%@-%d.png", confidence.rawValue, sheetIndex + 1)
                let url = dir.appendingPathComponent(name)
                try? png.write(to: url)
                print("Sample sheet: \(url.path)")
            }
        }
        print("(sample sheets are high/medium groups at Normal, evenly spaced in groupKey order)")
    }
}

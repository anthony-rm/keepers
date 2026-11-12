import Foundation
import Testing
@testable import KeepersCore

/// Golden parity with the Python engine (todo.md Task 3, Checkpoint B).
///
/// `Tests/Fixtures/golden-grouping.json` is written by
/// `scripts/export_golden_grouping.py` from a real scan of the 13.5k-asset
/// library. The replay asserts the Swift port produces the *same group
/// membership* for the same inputs — the parity claim the checkpoint asks for.
///
/// The similarity signal is replayed faithfully rather than stubbed to a
/// verdict: the fixture carries the real Hamming distance of every photo pair
/// the Python engine compared, and the comparer runs with
/// `featurePrintMaxDistance` set to that engine's `phash_max_distance`. Same
/// pairs, same threshold, same ratio rule — so a mismatch here means the port's
/// logic diverged, not that the two similarity scales differ.

private struct GoldenFixture: Decodable {
    struct Settings: Decodable {
        var tightSeconds: Double
        var looseSeconds: Double
        var gpsMaxMeters: Double
        var featurePrintMaxDistance: Float
        var featurePrintPairRatio: Double
    }
    struct GoldenAsset: Decodable {
        var identifier: String
        var creationDate: String?
        var latitude: Double?
        var longitude: Double?
        var pixelWidth: Int
        var pixelHeight: Int
        var isVideo: Bool
        var isFavorite: Bool
        var isHidden: Bool
        var hasAdjustments: Bool
        var isScreenshot: Bool
        var burstIdentifier: String?
    }
    struct Signals: Decodable {
        var timeSpanSeconds: Double
        var maxGapSeconds: Double
        var gpsClose: Bool?
        var gpsMaxMeters: Double?
        var sameDimensions: Bool?
        var dimensionVariants: Int
        var burstLinked: Bool
        var imagesSimilar: Bool?
        var comparedPairs: Int
    }
    struct GoldenGroup: Decodable {
        var groupId: String
        var groupKey: String
        var kind: String
        var confidence: String
        var assetIdentifiers: [String]
        var signals: Signals
    }

    var settings: Settings
    var assets: [GoldenAsset]
    var groups: [GoldenGroup]
    var ungroupedIdentifiers: [String]
    var undatedIdentifiers: [String]
    /// "first|second" (identifiers sorted) -> Hamming distance.
    var pairDistances: [String: Float]
}

private struct TableComparer: ImageComparer {
    var table: [String: Float]
    func distance(between first: String, and second: String) -> Float? {
        table[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
    }
}

private func loadFixture() throws -> GoldenFixture {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // KeepersCoreTests
        .deletingLastPathComponent()   // Tests
        .appendingPathComponent("Fixtures/golden-grouping.json")
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw GoldenError.missingFixture(url.path)
    }
    return try JSONDecoder().decode(GoldenFixture.self, from: Data(contentsOf: url))
}

private enum GoldenError: Error { case missingFixture(String) }

/// Parse Python's `datetime.isoformat()` exactly, microseconds included.
///
/// `ISO8601DateFormatter` rounds fractional seconds to milliseconds, and this
/// library's capture dates carry microseconds (`…:16.773614+00:00`). Truncating
/// them changes the group-key material and would make the parity test fail for a
/// reason that has nothing to do with the grouping logic. `Date` itself has
/// ample precision (double seconds), so an exact parse round-trips.
private func parseDate(_ text: String) -> Date? {
    // 2022-04-11T18:23:16.773614+00:00  /  2022-04-11T18:23:16+00:00
    // Hand-parsed: Foundation's ISO8601DateFormatter stops at milliseconds and
    // the Swift regex literal syntax needs a compiler flag this package does not
    // set. The grammar here is fixed by `datetime.isoformat()`.
    var rest = Substring(text)
    func take(_ count: Int) -> Int? {
        guard rest.count >= count else { return nil }
        let slice = rest.prefix(count)
        guard let value = Int(slice) else { return nil }
        rest = rest.dropFirst(count)
        return value
    }
    func expect(_ character: Character) -> Bool {
        guard rest.first == character else { return false }
        rest = rest.dropFirst()
        return true
    }

    guard let year = take(4), expect("-"), let month = take(2), expect("-"),
          let day = take(2), expect("T") || expect(" "),
          let hour = take(2), expect(":"), let minute = take(2), expect(":"),
          let second = take(2)
    else { return nil }

    var fraction = 0.0
    if expect(".") {
        var digits = ""
        while let c = rest.first, c.isNumber {
            digits.append(c)
            rest = rest.dropFirst()
        }
        let padded = digits.count >= 6
            ? String(digits.prefix(6))
            : digits + String(repeating: "0", count: max(0, 6 - digits.count))
        fraction = (Double(padded) ?? 0) / 1_000_000
    }

    var offset = 0
    if rest == "Z" {
        rest = rest.dropFirst()
    } else {
        guard let signCharacter = rest.first, signCharacter == "+" || signCharacter == "-" else {
            return nil
        }
        rest = rest.dropFirst()
        guard let hours = take(2), expect(":"), let minutes = take(2) else { return nil }
        offset = (signCharacter == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
    }
    guard rest.isEmpty else { return nil }

    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.second = second
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    guard let base = calendar.date(from: components) else { return nil }

    // A `+02:00` timestamp is 2 h ahead of UTC, so its absolute instant is that
    // much earlier.
    return base.addingTimeInterval(fraction).addingTimeInterval(-Double(offset))
}

@Suite(.enabled(if: FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/golden-grouping.json").path
), "no golden fixture; run scripts/export_golden_grouping.py"))
struct GoldenGroupingParityTests {

    @Test func swiftGroupingReproducesThePythonEnginesGroups() throws {
        let fixture = try loadFixture()

        let assets = try fixture.assets.map { a -> AssetSnapshot in
            var snapshot = AssetSnapshot(
                localIdentifier: a.identifier,
                pixelWidth: a.pixelWidth,
                pixelHeight: a.pixelHeight,
                isVideo: a.isVideo,
                isFavorite: a.isFavorite,
                isHidden: a.isHidden,
                hasAdjustments: a.hasAdjustments,
                isScreenshot: a.isScreenshot,
                burstIdentifier: a.burstIdentifier
            )
            if let text = a.creationDate {
                guard let date = parseDate(text) else {
                    throw GoldenError.missingFixture("unparseable date \(text)")
                }
                snapshot.creationDate = date
            }
            snapshot.latitude = a.latitude
            snapshot.longitude = a.longitude
            return snapshot
        }

        let settings = GroupingSettings(
            tightSeconds: fixture.settings.tightSeconds,
            looseSeconds: fixture.settings.looseSeconds,
            gpsMaxMeters: fixture.settings.gpsMaxMeters,
            featurePrintMaxDistance: fixture.settings.featurePrintMaxDistance,
            featurePrintPairRatio: fixture.settings.featurePrintPairRatio
        )

        let result = groupAssets(
            assets,
            settings: settings,
            comparer: TableComparer(table: fixture.pairDistances)
        )

        // 1. Same number of groups.
        #expect(result.groups.count == fixture.groups.count,
                "group count: swift \(result.groups.count) vs python \(fixture.groups.count)")

        // 2. Same membership, compared as sets keyed by groupKey — groupId is a
        //    display-order artifact, groupKey is identity (the whole reason it
        //    exists). This is the parity assertion that matters.
        let swiftByKey = Dictionary(
            grouping: result.groups, by: \.groupKey
        ).mapValues { $0.map { $0.assetIdentifiers }.first! }
        let pythonByKey = Dictionary(
            grouping: fixture.groups, by: \.groupKey
        ).mapValues { $0.map { $0.assetIdentifiers }.first! }

        let swiftKeys = Set(swiftByKey.keys)
        let pythonKeys = Set(pythonByKey.keys)
        var keyDiffExamples: [String] = []
        for key in swiftKeys.symmetricDifference(pythonKeys).prefix(3) {
            if let g = result.groups.first(where: { $0.groupKey == key }) {
                let when = g.start.map { String(describing: $0) } ?? "nil"
                keyDiffExamples.append("\(key) swift-only \(g.kind.rawValue) \(g.assetIdentifiers.first ?? "?") @ \(when)")
            } else {
                keyDiffExamples.append("\(key) python-only")
            }
        }
        #expect(swiftKeys == pythonKeys, "group keys differ: \(keyDiffExamples)")

        var mismatched: [String] = []
        for (key, pythonMembers) in pythonByKey {
            guard let swiftMembers = swiftByKey[key] else { continue }
            if swiftMembers != pythonMembers { mismatched.append(key) }
        }
        #expect(mismatched.isEmpty, "\(mismatched.count) groups have different membership")

        // 3. Same ungrouped / undated sets.
        #expect(result.ungroupedIdentifiers == fixture.ungroupedIdentifiers.sorted())
        #expect(result.undatedIdentifiers == fixture.undatedIdentifiers.sorted())
    }

    @Test func confidenceAndSignalsMatchPerGroup() throws {
        let fixture = try loadFixture()
        let assets = fixture.assets.map { a -> AssetSnapshot in
            var snapshot = AssetSnapshot(
                localIdentifier: a.identifier,
                pixelWidth: a.pixelWidth,
                pixelHeight: a.pixelHeight,
                isVideo: a.isVideo,
                isFavorite: a.isFavorite,
                isHidden: a.isHidden,
                hasAdjustments: a.hasAdjustments,
                isScreenshot: a.isScreenshot,
                burstIdentifier: a.burstIdentifier
            )
            if let text = a.creationDate { snapshot.creationDate = parseDate(text) }
            snapshot.latitude = a.latitude
            snapshot.longitude = a.longitude
            return snapshot
        }
        let settings = GroupingSettings(
            tightSeconds: fixture.settings.tightSeconds,
            looseSeconds: fixture.settings.looseSeconds,
            gpsMaxMeters: fixture.settings.gpsMaxMeters,
            featurePrintMaxDistance: fixture.settings.featurePrintMaxDistance,
            featurePrintPairRatio: fixture.settings.featurePrintPairRatio
        )
        let result = groupAssets(assets, settings: settings,
                                 comparer: TableComparer(table: fixture.pairDistances))
        let swiftByKey = Dictionary(grouping: result.groups, by: \.groupKey)
            .mapValues { $0[0] }

        var confidenceMismatches = 0
        var signalMismatches = 0
        var examples: [String] = []

        for python in fixture.groups {
            guard let swift = swiftByKey[python.groupKey] else { continue }
            if swift.confidence.rawValue != python.confidence {
                confidenceMismatches += 1
                if examples.count < 5 {
                    examples.append("\(python.groupKey): swift \(swift.confidence.rawValue) vs python \(python.confidence)")
                }
            }
            let s = swift.signals, p = python.signals
            let signalsAgree =
                s.burstLinked == p.burstLinked
                && s.dimensionVariants == p.dimensionVariants
                && s.sameDimensions == p.sameDimensions
                && s.gpsClose == p.gpsClose
                && s.comparedPairs == p.comparedPairs
                && s.imagesSimilar == p.imagesSimilar
                && abs(s.timeSpanSeconds - p.timeSpanSeconds) < 0.01
                && abs(s.maxGapSeconds - p.maxGapSeconds) < 0.01
            if !signalsAgree {
                signalMismatches += 1
                if examples.count < 5 {
                    examples.append("signals \(python.groupKey): swift \(s) vs python \(p)")
                }
            }
        }

        #expect(confidenceMismatches == 0, "\(confidenceMismatches) confidence mismatches: \(examples)")
        #expect(signalMismatches == 0, "\(signalMismatches) signal mismatches: \(examples)")
    }

    @Test func groupingTheRealLibraryIsFast() throws {
        let fixture = try loadFixture()
        let assets = fixture.assets.map { a -> AssetSnapshot in
            var snapshot = AssetSnapshot(
                localIdentifier: a.identifier,
                pixelWidth: a.pixelWidth,
                pixelHeight: a.pixelHeight,
                isVideo: a.isVideo,
                burstIdentifier: a.burstIdentifier
            )
            if let text = a.creationDate { snapshot.creationDate = parseDate(text) }
            return snapshot
        }
        let settings = GroupingSettings(
            tightSeconds: fixture.settings.tightSeconds,
            looseSeconds: fixture.settings.looseSeconds,
            gpsMaxMeters: fixture.settings.gpsMaxMeters,
            featurePrintMaxDistance: fixture.settings.featurePrintMaxDistance,
            featurePrintPairRatio: fixture.settings.featurePrintPairRatio
        )
        let comparer = TableComparer(table: fixture.pairDistances)

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = groupAssets(assets, settings: settings, comparer: comparer)
        }
        // Task 3's acceptance threshold: enumeration + grouping under 2 s. The
        // real enumeration is PhotoKit's (Task 6); this is the pure-engine cost.
        #expect(elapsed < .seconds(2), "grouping took \(elapsed)")
    }
}

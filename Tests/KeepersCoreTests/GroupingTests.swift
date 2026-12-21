import Foundation
import Testing
@testable import KeepersCore

/// Grouping engine behavior: time windows, corroborating signals, group keys
/// and confidence. Distances come from a stubbed `ImageComparer`.

private func settings(
    tight: Double = 10, loose: Double = 60, gps: Double = 100,
    printMax: Float = 10, pairRatio: Double = 0.5
) -> GroupingSettings {
    GroupingSettings(tightSeconds: tight, looseSeconds: loose, gpsMaxMeters: gps,
                     featurePrintMaxDistance: printMax, featurePrintPairRatio: pairRatio)
}

/// Comparer backed by a plain table of distances.
private struct StubComparer: ImageComparer {
    var distances: [String: Float]

    init(_ pairs: [String: [String: Float]]) {
        var table: [String: Float] = [:]
        for (a, others) in pairs {
            for (b, d) in others {
                let key = a < b ? "\(a)\u{1}\(b)" : "\(b)\u{1}\(a)"
                table[key] = d
            }
        }
        self.distances = table
    }

    func distance(between first: String, and second: String) -> Float? {
        let key = first < second ? "\(first)\u{1}\(second)" : "\(second)\u{1}\(first)"
        return distances[key]
    }
}

// MARK: - window mechanics

@Test func tightChainFormsOneGroup() {
    let assets = [photo("a", at: 0), photo("b", at: 3), photo("c", at: 7)]
    let res = groupAssets(assets, settings: settings(tight: 10, loose: 60))
    #expect(res.groups.count == 1)
    let g = res.groups[0]
    #expect(g.kind == .tight)
    #expect(g.assetIdentifiers == ["a", "b", "c"])
    #expect(g.size == 3)
    #expect(abs(g.signals.maxGapSeconds - 4.0) < 1e-9)
    #expect(abs(g.signals.timeSpanSeconds - 7.0) < 1e-9)
    #expect(res.ungroupedIdentifiers.isEmpty)
}

@Test func boundaryGapIsInclusiveThenExclusive() {
    let assets = [photo("a", at: 0), photo("b", at: 10), photo("c", at: 30)]
    let res = groupAssets(assets, settings: settings(tight: 10, loose: 60))
    #expect(res.groups.map(\.assetIdentifiers) == [["a", "b"]])
    #expect(res.ungroupedIdentifiers == ["c"])

    let res2 = groupAssets(assets, settings: settings(tight: 9.9, loose: 60))
    // both tight pairs break up; all three leftovers chain inside the loose window
    #expect(res2.groups.map(\.kind) == [.loose])
    #expect(res2.groups[0].assetIdentifiers == ["a", "b", "c"])
    #expect(res2.groups[0].confidence == .low)
}

@Test func windowsComeFromSettingsNotConstants() {
    let assets = [photo("a", at: 0), photo("b", at: 20), photo("c", at: 40)]
    #expect(groupAssets(assets, settings: settings(tight: 10, loose: 15)).groups.isEmpty)

    let wide = groupAssets(assets, settings: settings(tight: 25, loose: 60))
    #expect(wide.groups.count == 1)
    #expect(wide.groups[0].size == 3)
    #expect(wide.groups[0].kind == .tight)

    let huge = groupAssets(assets, settings: settings(tight: 1, loose: 600))
    #expect(huge.groups[0].size == 3)
}

@Test func settingsValidationRejectsInvertedAndNegativeWindows() {
    #expect(settings(tight: 60, loose: 10).validationError != nil)
    #expect(settings(tight: -1, loose: 60).validationError != nil)
    #expect(settings(tight: 10, loose: 60).isValid)
}

@Test func singletonsAndUndatedAreNotGroups() {
    let assets = [photo("solo", at: 0), AssetSnapshot(localIdentifier: "nodate"),
                  photo("pair1", at: 500), photo("pair2", at: 503)]
    let res = groupAssets(assets, settings: settings(tight: 10, loose: 60))
    #expect(res.groups.map(\.assetIdentifiers) == [["pair1", "pair2"]])
    #expect(res.ungroupedIdentifiers == ["solo"])
    #expect(res.undatedIdentifiers == ["nodate"])
}

@Test func noAssetBelongsToTwoGroups() {
    let assets = (0..<60).map { photo("u\($0)", at: Double($0) * 3) }
    let res = groupAssets(assets, settings: settings(tight: 10, loose: 30))
    let seen = res.groups.flatMap(\.assetIdentifiers)
    #expect(seen.count == Set(seen).count)
    #expect(Set(seen).union(res.ungroupedIdentifiers) == Set(assets.map(\.localIdentifier)))
}

// MARK: - signals

@Test func burstLinkedGroupIsHighConfidence() {
    let assets = (0..<4).map { photo("b\($0)", at: Double($0) * 2) { $0.burstIdentifier = "BURST-7" } }
    let groups = groupAssets(assets).groups
    #expect(groups.count == 1)
    #expect(groups[0].signals.burstLinked)
    #expect(groups[0].confidence == .high)
}

@Test func sameTimeDifferentSubjectsAreLowConfidence() {
    let assets = [
        photo("p1", at: 0) { $0.latitude = 48.8566; $0.longitude = 2.3522 },
        photo("p2", at: 30) { $0.pixelWidth = 1920; $0.pixelHeight = 1080
                              $0.latitude = 48.8700; $0.longitude = 2.3600 },
        photo("p3", at: 58) { $0.pixelWidth = 3024; $0.pixelHeight = 4032
                              $0.latitude = 48.8800; $0.longitude = 2.4000 },
    ]
    let groups = groupAssets(assets, settings: settings(tight: 10, loose: 60)).groups
    #expect(groups.count == 1)
    #expect(groups[0].kind == .loose)
    #expect(groups[0].confidence == .low)
    #expect(groups[0].signals.gpsClose == false)
    #expect(groups[0].signals.sameDimensions == false)
    #expect(groups[0].signals.dimensionVariants == 3)
    #expect(groups[0].signals.burstLinked == false)
}

@Test func gpsProximitySignal() {
    let near = [photo("n1", at: 0) { $0.latitude = 48.8566; $0.longitude = 2.3522 },
                photo("n2", at: 4) { $0.latitude = 48.85660; $0.longitude = 2.35230 }]
    let groups = groupAssets(near, settings: settings(gps: 100)).groups
    #expect(groups[0].signals.gpsClose == true)
    #expect(groups[0].signals.gpsMaxMeters! < 20)

    let far = near + [photo("n3", at: 8) { $0.latitude = 48.9000; $0.longitude = 2.4000 }]
    let g2 = groupAssets(far, settings: settings(gps: 100)).groups
    #expect(g2[0].signals.gpsClose == false)
    #expect(g2[0].confidence == .medium)   // still a tight window

    let noGPS = [photo("x", at: 0), photo("y", at: 3)]
    #expect(groupAssets(noGPS).groups[0].signals.gpsClose == nil)
}

@Test func imageSimilarityDrivesConfidenceAndDissimilarPhotosSplitApart() {
    let assets = [photo("a", at: 0), photo("b", at: 5), photo("c", at: 9)]
    let same = StubComparer(["a": ["b": 1, "c": 0], "b": ["c": 1]])
    let groups = groupAssets(assets, settings: settings(printMax: 4), comparer: same).groups
    #expect(groups.count == 1)
    #expect(groups[0].signals.imagesSimilar == true)
    #expect(groups[0].signals.comparedPairs == 3)
    #expect(groups[0].confidence == .high)

    // With a real comparer, likeness decides membership: photos that do not
    // look alike inside the time window no longer become a group at all.
    let different = StubComparer(["a": ["b": 40, "c": 32], "b": ["c": 36]])
    let split = groupAssets(assets, settings: settings(printMax: 4), comparer: different)
    #expect(split.groups.isEmpty)
    #expect(split.ungroupedIdentifiers == ["a", "b", "c"])
}

@Test func anUncomparablePairDoesNotLowerConfidence() {
    // The iCloud-optimized case: no pixels means no distance, not "different".
    let assets = [photo("a", at: 0), photo("b", at: 5)]
    let partial = StubComparer(["a": ["b": 1]])   // only the pair resolves
    let groups = groupAssets(assets, settings: settings(printMax: 4), comparer: partial).groups
    #expect(groups[0].signals.imagesSimilar == true)
    #expect(groups[0].signals.comparedPairs == 1)

    let none = groupAssets(assets).groups
    #expect(none[0].signals.imagesSimilar == nil)
    #expect(none[0].signals.comparedPairs == 0)
    #expect(none[0].confidence == .medium)
}

@Test func videosAreGroupedButNeverCompared() {
    let assets = [
        photo("p1", at: 0),
        AssetSnapshot(localIdentifier: "v1", creationDate: fixtureDate(3),
                      pixelWidth: 1920, pixelHeight: 1080, isVideo: true),
        photo("p2", at: 6),
    ]
    let groups = groupAssets(assets).groups
    #expect(Set(groups[0].assetIdentifiers) == ["p1", "v1", "p2"])
    // the 1920x1080 video must not count as a dimension variant
    #expect(groups[0].signals.dimensionVariants == 1)
    #expect(groups[0].signals.sameDimensions == true)

    // and a video's similarity must never influence the photo comparison
    let withVideo = StubComparer(["p1": ["p2": 0, "v1": 99], "p2": ["v1": 99]])
    let g2 = groupAssets(assets, settings: settings(printMax: 2), comparer: withVideo).groups
    #expect(g2[0].signals.comparedPairs == 1)
    #expect(g2[0].signals.imagesSimilar == true)
}

@Test func haversineMatchesKnownDistances() {
    #expect(Geo.haversineMeters(lat1: 48.8566, lon1: 2.3522,
                               lat2: 48.8566, lon2: 2.3522) < 1e-6)
    // Paris -> Lyon is ~392 km
    let parisLyon = Geo.haversineMeters(lat1: 48.8566, lon1: 2.3522,
                                        lat2: 45.7640, lon2: 4.8357)
    #expect(parisLyon > 380_000 && parisLyon < 400_000)
}

// MARK: - determinism

@Test func outputIsDeterministicUnderInputPermutation() {
    let assets = (0..<12).map { i in
        photo("u\(i)", at: Double(i) * 4) { if i < 3 { $0.burstIdentifier = "B" } }
    }
    let reference = groupAssets(assets).groups
    var generator = SeededGenerator(seed: 42)
    for _ in 0..<5 {
        let shuffled = assets.shuffled(using: &generator)
        let again = groupAssets(shuffled).groups
        #expect(again.map(\.groupId) == reference.map(\.groupId))
        #expect(again.map(\.groupKey) == reference.map(\.groupKey))
        #expect(again.map(\.assetIdentifiers) == reference.map(\.assetIdentifiers))
        #expect(again.map(\.confidence) == reference.map(\.confidence))
    }
}

/// Deterministic shuffler: Swift's `SystemRandomNumberGenerator` is not seedable,
/// and a flaky determinism test is worse than none.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

@Test func groupsAreOrderedChronologically() {
    let assets = [photo("late", at: 300), photo("late2", at: 302),
                  photo("early", at: 0), photo("early2", at: 3)]
    let groups = groupAssets(assets).groups
    #expect(groups.map(\.assetIdentifiers) == [["early", "early2"], ["late", "late2"]])
    #expect(groups[0].start! < groups[1].start!)
}

@Test func groupLookupFindsTheOwningGroup() {
    let res = groupAssets([photo("a", at: 0), photo("b", at: 2), photo("solo", at: 999)])
    #expect(res.group(for: "a")?.groupId == res.group(for: "b")?.groupId)
    #expect(res.group(for: "solo") == nil)
    #expect(res.groupedAssetCount == 2)
}

@Test func groupKeyIsStableAcrossRescansAndIdsAreNot() {
    // Same membership twice -> identical keys, which is what the session
    // fingerprint depends on.
    let run1 = groupAssets([photo("a", at: 0), photo("b", at: 2)]).groups
    let run2 = groupAssets([photo("a", at: 0), photo("b", at: 2)]).groups
    #expect(run1[0].groupKey == run2[0].groupKey)
    #expect(run1[0].groupId == run2[0].groupId)

    // A second of drift in a member's capture time is different identity.
    let shifted = groupAssets([photo("a", at: 0), photo("b", at: 3)]).groups
    #expect(shifted[0].groupKey != run1[0].groupKey)

    // Both keys stay 12 hex chars.
    #expect(run1[0].groupKey.count == 12)
    #expect(run1[0].groupKey.allSatisfy { $0.isHexDigit })
}

@Test func sensitivityPresetsWidenMonotonically() {
    let closer = GroupingSettings.Sensitivity.closer.settings
    let normal = GroupingSettings.Sensitivity.normal.settings
    let wider = GroupingSettings.Sensitivity.wider.settings
    #expect(closer.tightSeconds < normal.tightSeconds)
    #expect(normal.tightSeconds < wider.tightSeconds)
    #expect(closer.featurePrintMaxDistance < normal.featurePrintMaxDistance)
    #expect(normal.featurePrintMaxDistance < wider.featurePrintMaxDistance)
    #expect(closer.isValid && normal.isValid && wider.isValid)
}

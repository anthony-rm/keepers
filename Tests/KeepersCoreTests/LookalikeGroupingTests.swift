import Foundation
import Testing
@testable import KeepersCore

/// The look-alike pass: the screenshot pass generalized to every leftover
/// photo, behind an opt-in flag and (in the app) a hash prefilter.
///
/// Fixture discipline (the recorded pitfall): every pair here sits beyond
/// every time window — days or weeks apart — so the tight/loose passes
/// cannot claim it first and the assertions would fail on a time group we
/// never meant to form. A fixture bug presents exactly like an engine bug.

private struct TableComparer: ImageComparer {
    var table: [String: Float]
    func distance(between first: String, and second: String) -> Float? {
        table[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
    }
}

/// Counts how many pairs the comparer actually measured — the prefilter's
/// whole job is to shrink this.
private actor MeasuringTable {
    struct Counter: ImageComparer {
        let table: [String: Float]
        let measured: MeasuringTable
        func distance(between first: String, and second: String) -> Float? {
            Task { await measured.add(first, second) }
            return table[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
        }
    }
    private var count = 0
    func add(_ a: String, _ b: String) { count += 1 }
    var callCount: Int { count }
}

private let day = 86_400.0

@Test func lookalikePassFindsDuplicatesWeeksApart() {
    // A re-imported copy: same picture, capture times a month apart. No time
    // window can join them; only the print can.
    let assets = [photo("copy-1", at: 0), photo("copy-2", at: 30 * day)]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterLookalikes = true
    let comparer = TableComparer(table: ["copy-1|copy-2": 0.1])

    let on = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(on.groups.count == 1)
    #expect(on.groups[0].kind == .lookalike)
    #expect(on.groups[0].assetIdentifiers == ["copy-1", "copy-2"])
    // Membership came from a measured-close pair, which is itself the
    // corroboration — the same reading the screenshot pass gets.
    #expect(on.groups[0].confidence == .high)
    #expect(on.ungroupedIdentifiers.isEmpty)

    // Off (the parity-compatible default): nothing groups.
    var off = settings
    off.clusterLookalikes = false
    let offResult = groupAssets(assets, settings: off, comparer: comparer)
    #expect(offResult.groups.isEmpty)
    #expect(offResult.ungroupedIdentifiers == ["copy-1", "copy-2"])
}

@Test func lookalikePassLeavesTimeGroupsAlone() {
    // A tight pair: the time engine owns it. The look-alike pass runs on
    // leftovers only and must never reshape it.
    let assets = [photo("p1", at: 0), photo("p2", at: 3)]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterLookalikes = true
    let comparer = TableComparer(table: ["p1|p2": 0.1])
    let result = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(result.groups.count == 1)
    #expect(result.groups[0].kind == .tight)
}

@Test func lookalikePassDefersToTheScreenshotPass() {
    // Screenshots that the screenshot pass can claim. With the screenshot
    // pass on, they belong to it; the look-alike pass must not double-claim.
    let assets = [
        photo("s1", at: 0) { $0.isScreenshot = true },
        photo("s2", at: 30 * day) { $0.isScreenshot = true },
    ]
    var both = GroupingSettings.Sensitivity.normal.settings
    both.clusterScreenshots = true
    both.clusterLookalikes = true
    let comparer = TableComparer(table: ["s1|s2": 0.1])

    let result = groupAssets(assets, settings: both, comparer: comparer)
    #expect(result.groups.count == 1)
    #expect(result.groups[0].kind == .screenshot)
}

@Test func lookalikePassTakesScreenshotsWhenThatPassIsOff() {
    // The same pair, screenshot pass off: the look-alike pass claims them.
    let assets = [
        photo("s1", at: 0) { $0.isScreenshot = true },
        photo("s2", at: 30 * day) { $0.isScreenshot = true },
    ]
    var onlyLookalike = GroupingSettings.Sensitivity.normal.settings
    onlyLookalike.clusterLookalikes = true
    let comparer = TableComparer(table: ["s1|s2": 0.1])

    let result = groupAssets(assets, settings: onlyLookalike, comparer: comparer)
    #expect(result.groups.count == 1)
    #expect(result.groups[0].kind == .lookalike)
}

@Test func lookalikePassNeverGroupsVideos() {
    // Hard invariant 4: videos are never auto-grouped into deletion
    // candidates by a similarity pass. Two identical videos stay ungrouped.
    let assets = [
        photo("v1", at: 0) { $0.isVideo = true },
        photo("v2", at: 30 * day) { $0.isVideo = true },
    ]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterLookalikes = true
    let comparer = TableComparer(table: ["v1|v2": 0.05])
    let result = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(result.groups.isEmpty)
}

@Test func lookalikePassIsTransitive() {
    // 1~2 and 2~3 close, 1~3 far: union-find yields one group of three.
    let assets = [
        photo("a1", at: 0),
        photo("a2", at: 10 * day),
        photo("a3", at: 20 * day),
    ]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterLookalikes = true
    let comparer = TableComparer(table: [
        "a1|a2": 0.2,
        "a2|a3": 0.2,
        "a1|a3": 0.9,
    ])
    let result = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(result.groups.count == 1)
    #expect(result.groups[0].size == 3)
}

@Test func prefilterShrinksTheMeasuredPairSet() async {
    // The prefilter's contract: only its candidate pairs reach the comparer.
    // Four far-apart photos, of which two hash (pretend) close together.
    let assets = [
        photo("p1", at: 0),
        photo("p2", at: 10 * day),
        photo("p3", at: 20 * day),
        photo("p4", at: 30 * day),
    ]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterLookalikes = true

    final class CountingComparer: ImageComparer, @unchecked Sendable {
        let table: [String: Float]
        private let lock = NSLock()
        private var _keys: [String] = []
        init(table: [String: Float]) { self.table = table }
        func distance(between first: String, and second: String) -> Float? {
            let key = first < second ? "\(first)|\(second)" : "\(second)|\(first)"
            lock.lock(); _keys.append(key); lock.unlock()
            return table[key]
        }
        var measuredKeys: Set<String> { lock.lock(); defer { lock.unlock() }; return Set(_keys) }
    }

    // Only p1-p2 is plausible; the other five pairs must never be measured.
    struct NarrowPrefilter: PairPrefilter {
        func candidatePairs(for identifiers: [String]) -> [(Int, Int)] {
            guard let i1 = identifiers.firstIndex(of: "p1"),
                  let i2 = identifiers.firstIndex(of: "p2") else { return [] }
            return [(min(i1, i2), max(i1, i2))]
        }
    }

    let comparer = CountingComparer(table: [
        "p1|p2": 0.1, "p1|p3": 0.9, "p1|p4": 0.9,
        "p2|p3": 0.9, "p2|p4": 0.9, "p3|p4": 0.9,
    ])
    let result = groupAssets(assets, settings: settings, comparer: comparer,
                             prefilter: NarrowPrefilter())
    // The prefilter's contract is which pairs reach the comparer, not how
    // many calls it takes: the group's own signal report re-measures its
    // single member pair. No other pair may ever be measured.
    #expect(comparer.measuredKeys == ["p1|p2"])
    #expect(result.groups.count == 1)
    #expect(result.groups[0].kind == .lookalike)
    #expect(result.groups[0].assetIdentifiers == ["p1", "p2"])
}

@Test func lookalikeSettingChangesTheFingerprint() {
    var off = GroupingSettings.Sensitivity.normal.settings
    var on = off
    on.clusterLookalikes = true
    let a = SessionFingerprint(settings: off, groups: [], assetIdentifiers: [])
    let b = SessionFingerprint(settings: on, groups: [], assetIdentifiers: [])
    #expect(a.value != b.value, "toggling look-alikes must not reuse a fingerprint")
}

@Test func lookalikeThresholdTracksMainUntilDiverged() {
    // Same tracking rule the screenshot threshold follows: a tracking knob
    // fingerprints exactly as before the field existed; a diverged one joins.
    var tracking = GroupingSettings(featurePrintMaxDistance: 0.55)
    #expect(tracking.lookalikePrintDistance == 0.55)
    #expect(tracking.lookalikePrintTracksMain)

    tracking.lookalikePrintDistance = 0.40
    #expect(tracking.lookalikePrintDistance == 0.40)
    #expect(!tracking.lookalikePrintTracksMain)

    var diverged = GroupingSettings(featurePrintMaxDistance: 0.55)
    diverged.lookalikePrintDistance = 0.40
    let plain = GroupingSettings(featurePrintMaxDistance: 0.55)
    let a = SessionFingerprint(settings: plain, groups: [], assetIdentifiers: [])
    let b = SessionFingerprint(settings: diverged, groups: [], assetIdentifiers: [])
    #expect(a.value != b.value)
}

@Test func aHashablePairSurivesPrefilterSemanticsInCore() {
    // Core never touches hashing — the prefilter seam is the boundary — but
    // the AllPairsPrefilter default must reproduce the un-prefiltered shape.
    let assets = [photo("x1", at: 0), photo("x2", at: 40 * day)]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterLookalikes = true
    let comparer = TableComparer(table: ["x1|x2": 0.1])
    let withAllPairs = groupAssets(assets, settings: settings, comparer: comparer,
                                   prefilter: AllPairsPrefilter())
    #expect(withAllPairs.groups.count == 1)
    #expect(withAllPairs.groups[0].kind == .lookalike)
}

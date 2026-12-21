import Foundation
import Testing
@testable import KeepersCore

/// The scan-time contract the user actually feels: the time-candidate prefix
/// lands without waiting on similarity measurement; the content pass then
/// measures only the pairs membership needs, in the background.

private final class CountingComparer: ImageComparer, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func distance(between first: String, and second: String) -> Float? {
        lock.lock()
        calls += 1
        let n = calls
        lock.unlock()
        return n > 1_000_000 ? nil : 0.1
    }

    var callCount: Int {
        lock.lock(); defer { lock.unlock() }
        return calls
    }
}

@MainActor
struct ScanSpeedTests {

    /// The whole point: similarity is never part of membership, so skipping
    /// the comparer must reproduce the exact same groups.
    @Test func membershipIsIdenticalWithoutSimilarityMeasurement() {
        let assets = [photo("a", at: 0), photo("b", at: 3), photo("c", at: 9),
                      photo("d", at: 300), photo("e", at: 303)]
        let settings = GroupingSettings(tightSeconds: 10, looseSeconds: 60)

        let measured = groupAssets(assets, settings: settings,
                                   comparer: CountingComparer())
        let unmeasured = groupAssets(assets, settings: settings,
                                     comparer: CountingComparer(),
                                     measureSimilarity: false)

        let measuredMembers = measured.groups.map { $0.assetIdentifiers }
        let unmeasuredMembers = unmeasured.groups.map { $0.assetIdentifiers }
        #expect(measuredMembers == unmeasuredMembers)
        #expect(measured.ungroupedIdentifiers == unmeasured.ungroupedIdentifiers)
        #expect(measured.groups.map { $0.groupKey } == unmeasured.groups.map { $0.groupKey })
        #expect(measured.groups.map { $0.kind } == unmeasured.groups.map { $0.kind })
    }

    /// The screenshot pass still measures: its clustering is built on prints.
    @Test func screenshotPassMeasuresEvenWhenTimeClustersDoNot() {
        func shot(_ id: String, _ offset: Double) -> AssetSnapshot {
            photo(id, at: offset) { $0.isScreenshot = true }
        }
        let assets = [shot("s1", 0), shot("s2", 100_000)]
        let settings = GroupingSettings(tightSeconds: 10, looseSeconds: 60,
                                        clusterScreenshots: true)
        let comparer = CountingComparer()

        let result = groupAssets(assets, settings: settings, comparer: comparer,
                                 measureSimilarity: false)

        #expect(comparer.callCount > 0)
        #expect(result.groups.count == 1)
        #expect(result.groups[0].kind == Group.Kind.screenshot)
        #expect(result.groups[0].assetIdentifiers == ["s1", "s2"])
    }

    /// The fingerprint hashes settings + membership, never confidence or
    /// signals — otherwise marks saved by a measuring scan would read as
    /// stale in the unmeasured app and the session would be dropped.
    @Test func fingerprintIsUnchangedBySimilarityMeasurement() {
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let settings = GroupingSettings(tightSeconds: 10, looseSeconds: 60)

        let measured = groupAssets(assets, settings: settings,
                                   comparer: CountingComparer())
        let unmeasured = groupAssets(assets, settings: settings,
                                     comparer: CountingComparer(),
                                     measureSimilarity: false)

        let ids = assets.map { $0.localIdentifier }
        let measuredFP = SessionFingerprint(settings: settings,
                                            groups: measured.groups,
                                            assetIdentifiers: ids)
        let unmeasuredFP = SessionFingerprint(settings: settings,
                                              groups: unmeasured.groups,
                                              assetIdentifiers: ids)
        #expect(measuredFP.value == unmeasuredFP.value)
    }

    /// Scan-path behavior: the time prefix publishes unmeasured candidates;
    /// the content pass that resolves them measures the pairs membership
    /// needs, so the settled group carries real signals.
    @Test func scanWithoutMeasurementPublishesGroupsAndSignals() {
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let settings = GroupingSettings.Sensitivity.normal.settings

        let candidates = groupAssetsTimePasses(assets, settings: settings,
                                               comparer: CountingComparer(),
                                               measureSimilarity: false)
        #expect(candidates.groups.count == 1)
        #expect(candidates.groups[0].signals.imagesSimilar == nil)
        #expect(candidates.groups[0].signals.comparedPairs == 0)

        let measured = groupAssets(assets, settings: settings,
                                   comparer: CountingComparer(),
                                   measureSimilarity: false)
        #expect(measured.groups.count == 1)
        #expect(measured.groups[0].assetIdentifiers == ["a", "b"])
        #expect(measured.groups[0].signals.burstLinked == false)
        #expect(measured.groups[0].signals.imagesSimilar == true)
        #expect(measured.groups[0].signals.comparedPairs == 1)
        #expect(abs(measured.groups[0].signals.maxGapSeconds - 3.0) < 1e-9)
    }
}

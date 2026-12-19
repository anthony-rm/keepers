import Foundation
import Testing
@testable import KeepersCore

/// Two-stage grouping contract: the time pass publishes first and the opt-in
/// time-free passes complete the same result a one-shot `groupAssets` run
/// produces. Also pins Live Photos out of the hashing/print passes.

private struct DistanceTable: ImageComparer {
    var table: [String: Float]
    func distance(between first: String, and second: String) -> Float? {
        table[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
    }
}

private final class AlwaysCloseComparer: ImageComparer, @unchecked Sendable {
    private let lock = NSLock()
    private var _compared: [String] = []
    var compared: [String] { lock.lock(); defer { lock.unlock() }; return _compared }

    func distance(between first: String, and second: String) -> Float? {
        lock.lock()
        _compared.append(first)
        _compared.append(second)
        lock.unlock()
        return 0.1
    }
}

private final class RecordingPrefilter: PairPrefilter, @unchecked Sendable {
    private let lock = NSLock()
    private var _seen: [String] = []
    var seen: [String] { lock.lock(); defer { lock.unlock() }; return _seen }

    func candidatePairs(for identifiers: [String]) -> [(Int, Int)] {
        lock.lock()
        _seen.append(contentsOf: identifiers)
        lock.unlock()
        return AllPairsPrefilter().candidatePairs(for: identifiers)
    }
}

private func stagedFixture() -> [AssetSnapshot] {
    [
        // Time-clustered tight pair.
        photo("time-a", at: 0), photo("time-b", at: 3),
        // Screenshots left over from time clustering, close by print only.
        photo("shot-a", at: 5_000) { $0.isScreenshot = true },
        photo("shot-b", at: 9_000) { $0.isScreenshot = true },
        // Look-alike leftovers (web copies) far apart in time.
        photo("web-a", at: 20_000),
        photo("web-b", at: 40_000),
        // Undated asset stays undated.
        AssetSnapshot(localIdentifier: "undated"),
    ]
}

private let stagedTable = DistanceTable(table: [
    "shot-a|shot-b": 0.10,
    "web-a|web-b": 0.10,
])

private func composed(_ assets: [AssetSnapshot], settings: GroupingSettings,
                      comparer: ImageComparer = stagedTable,
                      prefilter: PairPrefilter? = nil) -> GroupingResult {
    let time = groupAssetsTimePasses(assets, settings: settings, comparer: comparer,
                                     measureSimilarity: false)
    return groupAssetsAddTimeFreePasses(time, assets: assets, settings: settings,
                                        comparer: comparer, prefilter: prefilter)
}

struct StagedGroupingTests {

    @Test func timePassIsTheUnmeasuredPrefixOfTheFullRun() {
        let assets = stagedFixture()
        let full = GroupingSettings(clusterScreenshots: true, clusterLookalikes: true)
        let time = groupAssetsTimePasses(assets, settings: full, comparer: stagedTable,
                                         measureSimilarity: false)
        #expect(time.groups.count == 1)
        #expect(time.groups.allSatisfy { $0.kind == .tight || $0.kind == .loose })
        #expect(time.groups[0].signals.comparedPairs == 0)
        #expect(time.groups[0].signals.imagesSimilar == nil)

        let finished = groupAssetsAddTimeFreePasses(time, assets: assets, settings: full,
                                                    comparer: stagedTable)
        #expect(finished.groups.contains { $0.kind == .screenshot })
        #expect(finished.groups.contains { $0.kind == .lookalike })
    }

    @Test func stagedCompositionEqualsOneShotForEveryPassCombination() {
        let assets = stagedFixture()
        for screenshots in [false, true] {
            for lookalikes in [false, true] {
                let settings = GroupingSettings(clusterScreenshots: screenshots,
                                                clusterLookalikes: lookalikes)
                let oneShot = groupAssets(assets, settings: settings,
                                          comparer: stagedTable,
                                          measureSimilarity: false)
                let staged = composed(assets, settings: settings)
                #expect(staged.groups == oneShot.groups)
                #expect(staged.ungroupedIdentifiers == oneShot.ungroupedIdentifiers)
                #expect(staged.undatedIdentifiers == oneShot.undatedIdentifiers)
            }
        }
    }

    @Test func stagedCompositionAlsoMatchesWithAPrefilter() {
        let assets = stagedFixture()
        let settings = GroupingSettings(clusterScreenshots: true,
                                        clusterLookalikes: true)
        let oneShot = groupAssets(assets, settings: settings, comparer: stagedTable,
                                  prefilter: AllPairsPrefilter(), measureSimilarity: false)
        let staged = composed(assets, settings: settings, prefilter: AllPairsPrefilter())
        #expect(staged.groups == oneShot.groups)
        #expect(staged.ungroupedIdentifiers == oneShot.ungroupedIdentifiers)
    }

    @Test func cancellingTheAddPassesReturnsAnEmptyResult() {
        let assets = stagedFixture()
        let settings = GroupingSettings(clusterScreenshots: true,
                                        clusterLookalikes: true)
        let time = groupAssetsTimePasses(assets, settings: settings)
        let cancelled = groupAssetsAddTimeFreePasses(
            time, assets: assets, settings: settings, comparer: stagedTable,
            isCancelled: { true })
        #expect(cancelled.groups.isEmpty)
    }

    @Test func livePhotosAreGroupedByTimeButNeverHashedOrPrinted() {
        let comparer = AlwaysCloseComparer()
        let prefilter = RecordingPrefilter()
        let assets = [
            photo("live-a", at: 0) { $0.isLive = true },
            photo("live-b", at: 2) { $0.isLive = true },
            photo("live-shot-1", at: 5_000) { $0.isLive = true; $0.isScreenshot = true },
            photo("live-shot-2", at: 8_000) { $0.isLive = true; $0.isScreenshot = true },
            photo("web-a", at: 20_000),
            photo("web-b", at: 40_000),
        ]
        let settings = GroupingSettings(clusterScreenshots: true,
                                        clusterLookalikes: true)
        let result = groupAssets(assets, settings: settings, comparer: comparer,
                                 prefilter: prefilter, measureSimilarity: false)

        let liveGroup = result.groups.first { $0.assetIdentifiers == ["live-a", "live-b"] }
        #expect(liveGroup != nil)
        #expect(liveGroup?.signals.comparedPairs == 0)
        #expect(liveGroup?.signals.imagesSimilar == nil)

        // The far-apart Live Photos are neither joined by the screenshot pass
        // nor considered by the look-alike prefilter.
        #expect(!result.groups.contains { $0.assetIdentifiers.contains("live-shot-1") })
        #expect(!result.groups.contains { $0.assetIdentifiers.contains("live-shot-2") })
        #expect(!comparer.compared.contains("live-a"))
        #expect(!comparer.compared.contains("live-shot-1"))
        #expect(prefilter.seen.sorted() == ["web-a", "web-b"])
        // The only print comparison was the non-live look-alike pair.
        #expect(result.groups.contains { $0.kind == .lookalike
            && $0.assetIdentifiers == ["web-a", "web-b"] })
    }
}

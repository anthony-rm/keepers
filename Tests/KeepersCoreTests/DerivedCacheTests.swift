import Foundation
import Testing
@testable import KeepersCore

/// The derived review caches: `visibleGroups`, the hidden/reviewable group
/// sets, the asset→group index and the session fingerprint memo. Each must
/// still recompute after every mutation it depends on, while costing nothing
/// on a mark tap or a repeated read.

private struct CacheAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct CacheTokens: LibraryChangeTokens {
    func captureToken() -> String? { "cache-token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class CacheLibrary: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        var states: [String: LiveState] = [:]
        for asset in assets where identifiers.contains(asset.localIdentifier) {
            states[asset.localIdentifier] = .verified(LiveFlags())
        }
        return states
    }
    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        DeletionOutcome(deleted: identifiers)
    }
}

@MainActor
private func makeCacheFlow(assets: [AssetSnapshot],
                           store: SessionStore) async -> KeepersFlow {
    let loader = CacheLibrary(assets: assets)
    let flow = KeepersFlow(
        access: CacheAccess(),
        tokens: CacheTokens(),
        loader: loader,
        store: store
    )
    await flow.requestAccessThenScan()
    return flow
}

private func threeTimeGroups() -> [AssetSnapshot] {
    var assets: [AssetSnapshot] = []
    for (index, prefix) in ["a", "b", "c"].enumerated() {
        let offset = Double(index) * 1000
        assets.append(photo("\(prefix)-1", at: offset))
        assets.append(photo("\(prefix)-2", at: offset + 3))
    }
    return assets
}

private func temporaryStore() -> (SessionStore, DeletionLog) {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-cache-\(UUID().uuidString)", isDirectory: true)
    return (SessionStore(fileURL: directory.appendingPathComponent("session.json")),
            DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json")))
}

@MainActor
@Test func visibleGroupsIsMemoizedAndInvalidatesOnEveryInput() async throws {
    let (store, _) = temporaryStore()
    let flow = await makeCacheFlow(assets: threeTimeGroups(), store: store)
    #expect(flow.visibleGroups.count == 3)
    let firstRevision = flow.visibleGroupsRevision
    let firstKeys = flow.visibleGroups.map(\.groupKey)

    // Repeated reads and mark taps are cache hits: neither changes the inputs.
    #expect(flow.visibleGroups.map(\.groupKey) == firstKeys)
    #expect(flow.visibleGroupsRevision == firstRevision)
    flow.toggleMark("a-1")
    #expect(flow.visibleGroups.map(\.groupKey) == firstKeys)
    #expect(flow.visibleGroupsRevision == firstRevision)

    // Presentation filters recompute.
    flow.showOnlyUnfinished = true
    let firstGroup = try #require(flow.visibleGroups.first)
    flow.toggleGroupReviewed(firstGroup)
    #expect(flow.visibleGroupsRevision > firstRevision)
    #expect(!flow.visibleGroups.contains { $0.groupKey == firstGroup.groupKey })
    #expect(flow.visibleGroups.count == 2)
    flow.showOnlyUnfinished = false
    #expect(flow.visibleGroups.count == 3)

    // Order changes recompute (and the finished group is sunk at the moment).
    flow.setGroupOrder(.oldest)
    #expect(flow.visibleGroups.last?.groupKey == firstGroup.groupKey)

    // Certain-only filter recomputes: with no comparer the tight groups are
    // medium confidence, so the high-confidence filter empties the stream.
    flow.certainOnly = true
    #expect(flow.visibleGroups.isEmpty)
    flow.certainOnly = false
    #expect(flow.visibleGroups.count == 3)

    // Leave Alone protections hide groups and recompute on removal.
    let quiet = QuietPeriod(start: fixtureDate(-10), end: fixtureDate(100_000))
    await flow.setProtections(ReviewProtections(quietPeriods: [quiet]))
    #expect(!flow.ruleHiddenGroupKeys.isEmpty)
    #expect(flow.visibleGroups.isEmpty)
    await flow.setProtections(.none)
    #expect(flow.visibleGroups.count == 3)
}

@MainActor
@Test func undoOfFinishedGroupRefreshesVisibleGroups() async throws {
    let (store, _) = temporaryStore()
    let flow = await makeCacheFlow(assets: threeTimeGroups(), store: store)
    flow.showOnlyUnfinished = true
    let group = try #require(flow.visibleGroups.first)
    flow.toggleGroupReviewed(group)
    #expect(flow.visibleGroups.count == 2)
    #expect(flow.canUndo)
    flow.undoLast()
    #expect(flow.visibleGroups.count == 3)
    #expect(flow.visibleGroups.contains { $0.groupKey == group.groupKey })
}

@MainActor
@Test func tileTapFindsItsGroupThroughTheIndex() async throws {
    let (store, _) = temporaryStore()
    let flow = await makeCacheFlow(assets: threeTimeGroups(), store: store)
    let expected = try #require(flow.groups.first { $0.assetIdentifiers.contains("b-2") })
    flow.handleTileTap("b-2")
    #expect(flow.focusedGroupKey == expected.groupKey)
    #expect(flow.focusedIdentifier == "b-2")
    #expect(flow.isMarked("b-2"))
    // A second tap on another group reuses the index (groups did not change).
    flow.handleTileTap("c-1")
    #expect(flow.focusedIdentifier == "c-1")
    #expect(flow.isMarked("c-1"))
}

@MainActor
@Test func fingerprintMemoHoldsAcrossMarksAndMovesWithGroups() async throws {
    let (store, _) = temporaryStore()
    let flow = await makeCacheFlow(assets: threeTimeGroups(), store: store)
    let before = try store.load().fingerprint
    flow.toggleMark("a-1")
    flow.toggleMark("b-2")
    #expect(try store.load().fingerprint == before)
}

import Foundation
import Testing
@testable import KeepersCore

private struct EstimateAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct EstimateTokens: LibraryChangeTokens {
    func captureToken() -> String? { "token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class EstimateLibrary: LibraryLoader, @unchecked Sendable {
    private let assets: [AssetSnapshot]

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

private final class RecordingSizes: AssetSizeProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let table: [String: Int64]
    private var _requested: [String] = []

    init(_ table: [String: Int64]) { self.table = table }

    var requested: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _requested
    }

    func sizes(for identifiers: [String]) async -> [String: Int64] {
        lock.lock()
        _requested = identifiers
        lock.unlock()
        return table.filter { identifiers.contains($0.key) }
    }
}

private func estimateGroup(_ id: String, _ identifiers: [String]) -> Group {
    Group(
        groupId: id, groupKey: "key-\(id)", kind: .tight, confidence: .high,
        assetIdentifiers: identifiers, start: nil, end: nil, signals: GroupSignals()
    )
}

struct PotentialSavingsTests {

    @Test func keepsLargestMeasuredPerGroupAndSumsTheRest() {
        let groups = [
            estimateGroup("g1", ["a1", "a2", "a3"]),
            estimateGroup("g2", ["b1", "b2"]),
            estimateGroup("g3", ["c1", "c2"]),
        ]
        let sizes: [String: Int64] = [
            "a1": 5_000, "a2": 3_000, "a3": 2_000,
            "b1": 1_000, "b2": 4_000,
            "c1": 7_000,
        ]
        let estimate = PotentialSavings(groups: groups, sizes: sizes)
        #expect(estimate.bytesSavable == 6_000)
        #expect(estimate.measuredPhotos == 6)
        #expect(estimate.unmeasuredPhotos == 1)
        #expect(estimate.groupsCounted == 3)
        #expect(estimate.hasEstimate)
    }

    @Test func unknownSizesAreNeverGuessed() {
        let groups = [
            estimateGroup("unknown", ["x1", "x2"]),
            estimateGroup("partial", ["y1", "y2"]),
        ]
        let estimate = PotentialSavings(groups: groups, sizes: ["y1": 1_000])
        #expect(estimate.bytesSavable == 0)
        #expect(estimate.measuredPhotos == 1)
        #expect(estimate.unmeasuredPhotos == 3)
        #expect(estimate.groupsCounted == 1)
        #expect(!estimate.hasEstimate)
    }

    @Test func groupsWithoutTwoMembersAreIgnored() {
        let groups = [estimateGroup("solo", ["only"])]
        let estimate = PotentialSavings(groups: groups, sizes: ["only": 9_000])
        #expect(estimate == .empty)
    }

    @MainActor
    @Test func flowMeasuresScannedGroupsOnceAndPublishesTheEstimate() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-savings-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
        let assets = [
            photo("a1", at: 0), photo("a2", at: 3),
            photo("b1", at: 20_000), photo("b2", at: 20_003),
        ]
        let sizes = RecordingSizes([
            "a1": 6_000_000, "a2": 4_000_000, "b1": 2_000_000,
        ])
        let flow = KeepersFlow(
            access: EstimateAccess(), tokens: EstimateTokens(),
            loader: EstimateLibrary(assets: assets), store: store,
            historyLog: log, estimateSizeProvider: sizes
        )
        await flow.requestAccessThenScan()
        #expect(flow.groups.count == 2)

        await flow.loadPotentialSavings()
        #expect(sizes.requested.sorted() == ["a1", "a2", "b1", "b2"])
        #expect(flow.potentialSavings.bytesSavable == 4_000_000)
        #expect(flow.potentialSavings.measuredPhotos == 3)
        #expect(flow.potentialSavings.unmeasuredPhotos == 1)
        #expect(flow.potentialSavings.hasEstimate)
        #expect(!flow.isEstimatingSavings)
    }

    @MainActor
    @Test func flowWithoutSizeProviderLeavesTheEstimateEmpty() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-savings-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
        let flow = KeepersFlow(
            access: EstimateAccess(), tokens: EstimateTokens(),
            loader: EstimateLibrary(assets: [photo("a1", at: 0), photo("a2", at: 3)]),
            store: store, historyLog: log
        )
        await flow.requestAccessThenScan()
        await flow.loadPotentialSavings()
        #expect(flow.potentialSavings == .empty)
        #expect(!flow.isEstimatingSavings)
    }
}

import Foundation
import Testing
@testable import KeepersCore

/// Before You Move: read-only plan arithmetic and size loading.

private struct SummaryAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct SummaryTokens: LibraryChangeTokens {
    func captureToken() -> String? { "summary-token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class SummaryLibrary: LibraryLoader, @unchecked Sendable {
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

private struct SummarySizes: AssetSizeProviding {
    var values: [String: Int64]
    func sizes(for identifiers: [String]) async -> [String: Int64] {
        values.filter { identifiers.contains($0.key) }
    }
}

@MainActor
private func makeSummaryFlow(assets: [AssetSnapshot],
                             sizes: AssetSizeProviding? = nil) -> KeepersFlow {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-summary-\(UUID().uuidString)", isDirectory: true)
    let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
    let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    let loader = SummaryLibrary(assets: assets)
    return KeepersFlow(
        access: SummaryAccess(), tokens: SummaryTokens(), loader: loader,
        store: store, historyLog: log, estimateSizeProvider: sizes,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: log, sensitivity: sensitivity)
        }
    )
}

private func summaryGroup(_ id: String, members: [String]) -> Group {
    Group(groupId: id, groupKey: id, kind: .tight, confidence: .medium,
          assetIdentifiers: members, start: nil, end: nil, signals: GroupSignals())
}

struct MoveSummaryTests {

    @Test func countsMovingStayingAndProtectedPhotos() {
        let favorite = AssetSnapshot(localIdentifier: "fav", isFavorite: true)
        let edited = AssetSnapshot(localIdentifier: "edit", hasAdjustments: true)
        let assets = [
            "a": edited, "b": AssetSnapshot(localIdentifier: "b"),
            "fav": favorite, "d": AssetSnapshot(localIdentifier: "d"),
        ]
        let groups = [
            summaryGroup("g1", members: ["a", "b"]),
            summaryGroup("g2", members: ["fav", "d"]),
        ]
        let plan = buildPlan(
            groups: groups, assetsByIdentifier: assets,
            selections: ["a": .delete, "d": .delete],
            overrides: ["a": [.protect]]
        )
        let summary = MoveSummary(groups: groups, assetsByIdentifier: assets,
                                  plan: plan, leftAloneGroups: 2)
        #expect(summary.photosMoving == 2)
        #expect(summary.photosStaying == 2)
        #expect(summary.groupsAffected == 2)
        #expect(summary.protectedStaying == 1)
        #expect(summary.blockedPhotos == 0)
        #expect(summary.leftAloneGroups == 2)
        #expect(!summary.isBlocked)
    }

    @Test func blockedMarksAreCountedWithoutCountingAsMoving() {
        let assets = [
            "fav": AssetSnapshot(localIdentifier: "fav", isFavorite: true),
            "b": AssetSnapshot(localIdentifier: "b"),
        ]
        let groups = [summaryGroup("g1", members: ["fav", "b"])]
        let plan = buildPlan(groups: groups, assetsByIdentifier: assets,
                             selections: ["fav": .delete])
        let summary = MoveSummary(groups: groups, assetsByIdentifier: assets, plan: plan)
        #expect(summary.photosMoving == 0)
        #expect(summary.blockedPhotos == 1)
        #expect(summary.protectedStaying == 1)
        #expect(summary.isBlocked)
    }

    @MainActor
    @Test func summaryPresentedAndLoadsSizesForPlannedPhotosOnly() async {
        let assets = [photo("a-a", at: 0), photo("a-b", at: 3),
                      photo("b-a", at: 1000), photo("b-b", at: 1003)]
        let sizes = SummarySizes(values: [
            "a-a": 1_500_000, "a-b": 3_000_000, "b-a": 700_000,
        ])
        let flow = makeSummaryFlow(assets: assets, sizes: sizes)
        await flow.requestAccessThenScan()
        #expect(!flow.hasMarkedPhotos)
        flow.showPlanSummary()
        #expect(flow.planSummaryPresented)
        flow.dismissPlanSummary()
        #expect(!flow.planSummaryPresented)

        flow.handleTileTap("a-a")
        flow.handleTileTap("b-a")
        #expect(flow.hasMarkedPhotos)
        let summary = flow.moveSummary
        #expect(summary.photosMoving == 2)
        #expect(summary.groupsAffected == 2)
        #expect(summary.photosStaying == 2)
        flow.showPlanSummary()
        await flow.loadPlanSummarySizes()
        #expect(flow.markedBytes == 2_200_000)
        #expect(flow.markedSizedPhotos == 2)

        flow.dismissPlanSummary()
        flow.handleTileTap("b-a")
        flow.showPlanSummary()
        await flow.loadPlanSummarySizes()
        #expect(flow.markedBytes == 1_500_000)
        #expect(flow.markedSizedPhotos == 1)
    }
}

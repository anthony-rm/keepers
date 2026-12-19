import Foundation
import Testing
@testable import KeepersCore

/// Core contracts for the 2026-12 feature pass: staged publishing, keep-only
/// by number, flicker, burst-only compare, library switching, move history.

private struct FeatureAccess: LibraryAccess {
    var status: LibraryAccessStatus = .granted
    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { status }
}

private struct FeatureTokens: LibraryChangeTokens {
    var token: String? = "token"
    var unchanged = true
    func captureToken() -> String? { token }
    func isUnchanged(since token: String?) -> Bool { unchanged }
}

private final class MutableLibrary: LibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var _assets: [AssetSnapshot]
    private var _liveStates: [String: LiveState] = [:]
    private(set) var deleteCalls: [[String]] = []

    init(assets: [AssetSnapshot]) { _assets = assets }

    var assets: [AssetSnapshot] {
        get { lock.lock(); defer { lock.unlock() }; return _assets }
        set { lock.lock(); _assets = newValue; lock.unlock() }
    }

    func loadAll() async throws -> [AssetSnapshot] { assets }

    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        lock.lock()
        defer { lock.unlock() }
        return _liveStates.filter { identifiers.contains($0.key) }
    }

    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        lock.lock()
        deleteCalls.append(identifiers)
        lock.unlock()
        return DeletionOutcome(deleted: identifiers)
    }
}

private final class FeatureHome {
    let directory: URL
    let store: SessionStore
    let log: DeletionLog

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-features-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

private final class FakeOpener: ExternalLibraryOpening, @unchecked Sendable {
    var outcome: ExternalLibraryOpenOutcome = .switched
    var onOpen: (@Sendable () -> Void)?

    func open(_ url: URL) async -> ExternalLibraryOpenOutcome {
        onOpen?()
        return outcome
    }
}

private struct TableComparer: ImageComparer {
    var table: [String: Float]
    func distance(between first: String, and second: String) -> Float? {
        table[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
    }
}

/// Blocks only on the web-a/web-b lookup so the test can inspect the review
/// while the time-free pass is still running.
private final class GatedComparer: ImageComparer, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var waited = false

    func distance(between first: String, and second: String) -> Float? {
        let key = first < second ? "\(first)|\(second)" : "\(second)|\(first)"
        guard key == "web-a|web-b" else { return nil }
        lock.lock()
        let firstWait = !waited
        waited = true
        lock.unlock()
        if firstWait {
            entered.signal()
            release.wait()
        }
        return 0.1
    }
}

@MainActor
private func featureFlow(
    assets: [AssetSnapshot],
    home: FeatureHome = FeatureHome(),
    library: MutableLibrary? = nil,
    comparer: ImageComparer = NoImageComparer(),
    lookalikes: Bool = false,
    opener: ExternalLibraryOpening = UnavailableLibraryOpener()
) -> (KeepersFlow, MutableLibrary, FeatureHome) {
    let library = library ?? MutableLibrary(assets: assets)
    let flow = KeepersFlow(
        access: FeatureAccess(),
        tokens: FeatureTokens(),
        loader: library,
        store: home.store,
        comparer: comparer,
        preferredLookalikes: lookalikes,
        libraryOpener: opener,
        historyLog: home.log,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: home.log, sensitivity: sensitivity)
        }
    )
    return (flow, library, home)
}

private func trio() -> [AssetSnapshot] {
    [photo("a", at: 0), photo("b", at: 3), photo("c", at: 6)]
}

private func stagedAssets() -> [AssetSnapshot] {
    [
        photo("a", at: 0), photo("b", at: 3),
        photo("web-a", at: 5_000), photo("web-b", at: 9_000),
    ]
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

@MainActor
struct FlowFeatureTests {

    @Test func numberKeyKeepsOnlyTheChosenCompareMember() async {
        let (flow, _, _) = featureFlow(assets: trio())
        await flow.requestAccessThenScan()
        flow.openCompare(flow.groups[0])
        flow.keepOnlyCompareMember(at: 1)
        #expect(flow.isMarked("a"))
        #expect(!flow.isMarked("b"))
        #expect(flow.isMarked("c"))
        #expect(flow.currentPlan().ok)
        #expect(flow.canCommit)
    }

    @Test func burstOnlyCompareScopesKeepOnlyToTheBurst() async {
        let assets = [
            photo("a", at: 0) { $0.burstIdentifier = "B1" },
            photo("b", at: 3) { $0.burstIdentifier = "B1" },
            photo("c", at: 6),
        ]
        let (flow, _, _) = featureFlow(assets: assets)
        await flow.requestAccessThenScan()
        flow.openCompare(flow.groups[0])
        #expect(flow.compareHasBurstCluster)
        #expect(flow.compareMembers.count == 3)

        flow.toggleCompareBurstOnly()
        #expect(flow.compareShowsBurstOnly)
        #expect(flow.compareMembers == ["a", "b"])
        flow.keepOnlyCompareMember(at: 0)
        #expect(!flow.isMarked("a"))
        #expect(flow.isMarked("b"))
        #expect(!flow.isMarked("c"), "photos outside the visible burst must not be marked")

        flow.toggleCompareBurstOnly()
        #expect(flow.compareMembers.count == 3)
    }

    @Test func flickerReferenceFollowsFocusAndWraps() async {
        let (flow, _, _) = featureFlow(assets: trio())
        await flow.requestAccessThenScan()
        flow.openCompare(flow.groups[0])
        flow.toggleCompareFlicker()
        #expect(flow.compareFlickerEnabled)
        #expect(flow.compareFlickerReference == "b")

        flow.moveCompareFocus(by: 1)
        #expect(flow.compareFlickerReference == "c")
        flow.moveCompareFocus(by: 1)
        #expect(flow.compareFlickerReference == "a")

        flow.toggleCompareFlicker()
        #expect(!flow.compareFlickerEnabled)
        #expect(flow.compareFlickerReference == nil)
    }

    @Test func stagedScanPublishesTimeGroupsBeforePassesFinishAndBlocksCommit() async {
        let comparer = GatedComparer()
        let (flow, library, _) = featureFlow(
            assets: stagedAssets(), comparer: comparer, lookalikes: true
        )
        let scan = Task { await flow.requestAccessThenScan() }

        let reachedReview = await waitUntil { flow.phase == .review }
        #expect(reachedReview)
        let pending = await waitUntil { flow.passesPending }
        #expect(pending)
        #expect(flow.groups.count == 1, "only the time cluster is published yet")
        #expect(comparer.entered.wait(timeout: .now() + 2) == .success)

        // Review is already interactive while the print pass blocks.
        flow.handleTileTap("a")
        #expect(flow.isMarked("a"))
        #expect(!flow.canCommit, "commit waits for the pass merge")
        await flow.commit()
        #expect(library.deleteCalls.isEmpty)

        comparer.release.signal()
        await scan.value
        #expect(!flow.passesPending)
        #expect(flow.groups.count == 2, "the look-alike group joins after the pass")
        #expect(flow.groups.contains { $0.kind == .lookalike })
        #expect(flow.isMarked("a"), "a mark made during the pass survives the merge")
        #expect(flow.canCommit)
    }

    @Test func savedMarksAreRestoredAfterPassMergeAndFreshMarksWin() async throws {
        let home = FeatureHome()
        let assets = stagedAssets()
        let table = TableComparer(table: ["web-a|web-b": 0.10])
        var settings = GroupingSettings.Sensitivity.normal.settings
        settings.clusterLookalikes = true
        let full = groupAssets(assets, settings: settings, comparer: table,
                               measureSimilarity: false)
        let fingerprint = SessionFingerprint(
            settings: settings, groups: full.groups,
            assetIdentifiers: assets.map(\.localIdentifier)
        )
        let timeGroup = try #require(full.groups.first { $0.kind == .tight })
        try home.store.save(SessionState(
            fingerprint: fingerprint.value,
            sensitivity: "normal",
            selections: [SavedSelection(identifier: "a", action: .delete)],
            reviewedGroupKeys: [timeGroup.groupKey],
            libraryChangeToken: "token"
        ))

        let gated = GatedComparer()
        let (flow, _, _) = featureFlow(
            assets: assets, home: home, comparer: gated, lookalikes: true
        )
        let scan = Task { await flow.requestAccessThenScan() }
        let pending = await waitUntil { flow.passesPending }
        #expect(pending)
        #expect(comparerWait(gated) == .success)
        #expect(flow.marks.isEmpty, "saved marks wait for the final membership")

        flow.handleTileTap("b")
        #expect(flow.isMarked("b"))
        gated.release.signal()
        await scan.value

        #expect(flow.isMarked("a"), "saved mark restored after the merge")
        #expect(flow.isMarked("b"), "a mark made during the pass wins and survives")
        #expect(flow.reviewedGroupKeys.contains(timeGroup.groupKey))
        #expect(flow.restoreNotice == nil)
    }

    @Test func openLibrarySwitchesAndSuppressesStaleBanner() async {
        let old = [photo("old-a", at: 0), photo("old-b", at: 3)]
        let new = [photo("new-a", at: 1_000), photo("new-b", at: 1_003)]
        let opener = FakeOpener()
        let (flow, library, _) = featureFlow(assets: old, opener: opener)
        await flow.requestAccessThenScan()
        flow.handleTileTap("old-a")   // writes a session for the old library

        opener.onOpen = { library.assets = new }
        opener.outcome = .switched
        await flow.openLibrary(at: URL(fileURLWithPath: "/tmp/Other.photoslibrary"))

        #expect(flow.phase == .review)
        #expect(flow.groups.contains { $0.assetIdentifiers.contains("new-a") })
        #expect(!flow.groups.contains { $0.assetIdentifiers.contains("old-a") })
        #expect(!flow.isMarked("old-a"))
        #expect(flow.restoreNotice == nil, "an explicit switch is not a mid-review change")
        #expect(flow.openingLibraryName == nil)
        #expect(flow.libraryOpenError == nil)
    }

    @Test func openLibraryRefusalKeepsTheCurrentGroups() async {
        let (flow, _, _) = featureFlow(assets: trio())
        await flow.requestAccessThenScan()
        let before = flow.groups

        let opener = FakeOpener()
        opener.outcome = .unreadable("That folder is not a Photos library.")
        let (flow2, _, _) = featureFlow(assets: trio(), opener: opener)
        await flow2.requestAccessThenScan()
        let before2 = flow2.groups
        await flow2.openLibrary(at: URL(fileURLWithPath: "/tmp/Nope.photoslibrary"))
        #expect(flow2.groups == before2)
        #expect(flow2.libraryOpenError == "That folder is not a Photos library.")

        opener.outcome = .notSwitched
        await flow2.openLibrary(at: URL(fileURLWithPath: "/tmp/Other.photoslibrary"))
        #expect(flow2.groups == before2)
        #expect(flow2.libraryOpenError?.contains("Other") == true)
        #expect(flow.libraryOpenError == nil)
        #expect(before.count == 1)
        flow.dismissLibraryOpenError()
        flow2.dismissLibraryOpenError()
        #expect(flow2.libraryOpenError == nil)
    }

    @Test func moveHistoryLoadsEntriesNewestFirst() throws {
        let home = FeatureHome()
        try home.log.append(DeletionLogEntry(
            committedAt: Date(timeIntervalSince1970: 1_000), deleted: ["a"]))
        try home.log.append(DeletionLogEntry(
            committedAt: Date(timeIntervalSince1970: 3_000), deleted: ["b", "c"],
            skipped: ["d": "favorite"]))
        let (flow, _, _) = featureFlow(assets: trio(), home: home)
        flow.showHistory()
        #expect(flow.historyPresented)
        #expect(flow.historyEntries.count == 2)
        #expect(flow.historyEntries[0].deleted == ["b", "c"])
        #expect(flow.historyEntries[1].deleted == ["a"])
        #expect(flow.historyEntries[0].skippedPhrases["d"] == "marked as a favorite")
        flow.dismissHistory()
        #expect(!flow.historyPresented)
    }
}

private func comparerWait(_ comparer: GatedComparer) -> DispatchTimeoutResult {
    comparer.entered.wait(timeout: .now() + 2)
}

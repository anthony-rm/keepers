import Foundation
import Testing
@testable import KeepersCore

/// The review-controls plan's Core additions: the 5-stop sensitivity ladder,
/// the three flow commands (refresh / close / forget), and their guards.
/// State-machine edges, covered before UI rides on them.

private struct FakeAccess: LibraryAccess {
    var status: LibraryAccessStatus = .granted
    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct FakeTokens: LibraryChangeTokens {
    var token: String? = "token"
    var unchanged: Bool = true
    func captureToken() -> String? { token }
    func isUnchanged(since token: String?) -> Bool { unchanged }
}

/// Same fake as LibraryLoaderTests, plus the load counter Refresh Scan is
/// defined by: cheap settings changes never enumerate, refresh always does.
/// A `final class` + lock (not an actor): the test body reads the counter
/// synchronously from the main actor, and `@MainActor` tests cannot hop.
private final class CountingLibrary: LibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var _assets: [AssetSnapshot]
    private var _loadAllCount = 0
    init(assets: [AssetSnapshot]) { self._assets = assets }

    var assets: [AssetSnapshot] {
        get { lock.lock(); defer { lock.unlock() }; return _assets }
        set { lock.lock(); defer { lock.unlock() }; _assets = newValue }
    }
    var loadAllCount: Int {
        lock.lock(); defer { lock.unlock() }; return _loadAllCount
    }

    func loadAll() async throws -> [AssetSnapshot] {
        lock.lock(); defer { lock.unlock() }
        _loadAllCount += 1
        return _assets
    }
    func liveState(for identifiers: [String]) async throws -> [String: LiveState] { [:] }
    func delete(_ identifiers: [String]) async throws -> DeletionOutcome { DeletionOutcome() }
}

private func pair(id: String, at offset: Double) -> [AssetSnapshot] {
    [photo("\(id)-a", at: offset), photo("\(id)-b", at: offset + 3)]
}

@MainActor
private func makeFlow(assets: [AssetSnapshot],
                       home: TestHome? = nil) -> (KeepersFlow, CountingLibrary, TestHome) {
    let own = home ?? TestHome()
    let loader = CountingLibrary(assets: assets)
    let flow = KeepersFlow(
        access: FakeAccess(),
        tokens: FakeTokens(),
        loader: loader,
        store: own.store,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: own.log, sensitivity: sensitivity)
        }
    )
    return (flow, loader, own)
}

@MainActor
private final class TestHome {
    let store: SessionStore
    let log: DeletionLog
    init() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-controls-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

// MARK: - Ladder

@Test func sensitivityLadderWidensMonotonically() {
    let stops = GroupingSettings.Sensitivity.allCases
    #expect(stops.count == 5)
    for pair in zip(stops, stops.dropFirst()) {
        #expect(pair.0.settings.tightSeconds < pair.1.settings.tightSeconds)
        #expect(pair.0.settings.looseSeconds < pair.1.settings.looseSeconds)
        #expect(pair.0.settings.featurePrintMaxDistance
                < pair.1.settings.featurePrintMaxDistance)
    }
}

@Test func anchorStopsKeepTheirRawValues() {
    // Sessions and the deletion log store these strings; the anchors must
    // decode exactly as they did before the ladder existed.
    #expect(GroupingSettings.Sensitivity.closer.rawValue == "closer")
    #expect(GroupingSettings.Sensitivity.normal.rawValue == "normal")
    #expect(GroupingSettings.Sensitivity.wider.rawValue == "wider")
}

@Test func sliderIndexRoundTripsThroughEveryStop() {
    for (index, stop) in GroupingSettings.Sensitivity.allCases.enumerated() {
        #expect(stop.sliderIndex == index)
        #expect(GroupingSettings.Sensitivity.atSliderIndex(index) == stop)
    }
    #expect(GroupingSettings.Sensitivity.atSliderIndex(-1) == .closer)
    #expect(GroupingSettings.Sensitivity.atSliderIndex(99) == .wider)
}

// MARK: - Flow commands

@MainActor
struct ReviewControlTests {

    @Test func refreshForcesGenuineReEnumeration() async {
        let (flow, loader, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        #expect(loader.loadAllCount == 1)

        // The cheap path (a settings change) must NOT enumerate again.
        await flow.changeSensitivity(to: .closer)
        #expect(loader.loadAllCount == 1, "a settings change must not re-enumerate")

        // Refresh Scan must.
        await flow.changeSensitivity(to: .normal) // back to normal
        loader.assets = pair(id: "x", at: 0) + pair(id: "y", at: 500)
        await flow.refreshScan()
        #expect(loader.loadAllCount == 2)
        #expect(flow.groups.count == 2)
    }

    @Test func refreshRequiresReviewPhase() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.refreshScan()   // no scan yet: silently a no-op
        #expect(flow.phase == .onboarding)
    }

    @Test func scanClosesAnOpenCompareSheet() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        flow.openCompare(flow.groups[0])
        #expect(flow.compareGroup != nil)
        await flow.refreshScan()
        #expect(flow.compareGroup == nil, "no stale-group sheet may survive a scan")
    }

    @Test func settingsChangeKeepsTheReviewOnScreen() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        #expect(flow.phase == .review)

        await flow.changeSensitivity(to: .wider)
        #expect(flow.phase == .review, "a re-cluster must not yank the screen away")
        #expect(!flow.reclusterPending)
        #expect(flow.groups.count == 1)

        await flow.toggleScreenshots()
        #expect(flow.phase == .review)
    }

    @Test func refreshStillOwnsTheScreen() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        await flow.refreshScan()
        // Refresh is a real re-read; it may show the scanning state.
        #expect(flow.phase == .review)
        #expect(!flow.reclusterPending)
    }

    @Test func marksAreFrozenWhileReclusterIsPending() async throws {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-b")
        #expect(flow.isMarked("x-b"))

        // Simulate the pending window: the UI still shows review, marks and
        // commit must refuse until membership settles.
        flow.setReclusterPendingForTests(true)
        flow.handleTileTap("x-b")   // would be an unmark
        #expect(flow.isMarked("x-b"), "no mark mutation while membership is swapping")
        flow.toggleMark("x-a")
        #expect(!flow.isMarked("x-a"))
        flow.undoLast()
        #expect(flow.isMarked("x-b"), "undo must not run against changing groups")
        await flow.commit()
        #expect(flow.phase != .done(CommitOutcome(movedCount: 0, skipped: [:], error: nil)),
                "commit must wait out a pending regroup")

        flow.setReclusterPendingForTests(false)
        #expect(flow.canCommit)
    }

    @Test func sliderCommitWithoutChangeDoesNotRescan() async {
        let (flow, loader, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        #expect(loader.loadAllCount == 1)
        // Dropped on the same stop it was already on: no work, no enumeration.
        await flow.commitSensitivityDrag()
        #expect(loader.loadAllCount == 1)
        #expect(flow.phase == .review)
    }

    @Test func closeLibraryReturnsToOnboardingAndStaysThere() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        #expect(flow.phase == .review)

        flow.closeLibrary()
        #expect(flow.phase == .onboarding)
        #expect(flow.groups.isEmpty)

        // The trap: onboarding's task re-runs resumeIfPossible, which would
        // instantly reopen the still-granted library.
        await flow.resumeIfPossible()
        #expect(flow.phase == .onboarding, "Close Library must suppress auto-resume")
    }

    @Test func explicitOpenUnSuppressesResume() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        flow.closeLibrary()
        // The user's own reopen (the onboarding button) is explicit consent.
        await flow.requestAccessThenScan()
        #expect(flow.phase == .review)
    }

    @Test func suppressionIsPerRunNotPersisted() async {
        // Close Library suppresses auto-resume for *this* run only: a fresh
        // flow (a relaunch) has no memory of it and resumes as usual. Closing
        // is per-session, like closing a document.
        let home = TestHome()
        let (first, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await first.requestAccessThenScan()
        first.closeLibrary()
        await first.resumeIfPossible()
        #expect(first.phase == .onboarding)

        let (relaunched, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await relaunched.resumeIfPossible()
        #expect(relaunched.phase == .review)
    }

    @Test func forgetRemovesSessionInMemoryAndOnDisk() async throws {
        let home = TestHome()
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-b")
        flow.markGroupReviewed(flow.groups[0])
        #expect(flow.hasSavedSession)

        try flow.discardSavedDecisions()

        #expect(!flow.hasSavedSession)
        #expect(!FileManager.default.fileExists(atPath: home.store.fileURL.path))
        #expect(!flow.isMarked("x-b"))
        #expect(flow.reviewedGroupKeys.isEmpty)
        #expect(flow.groups.count == 1, "forgetting keeps the current scan on screen")
        #expect(flow.restoreNotice == nil)
        #expect(flow.phase == .review, "forgetting never rescans")
    }

    @Test func forgetLeavesTheDeletionLogAlone() async throws {
        let home = TestHome()
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-b")
        try flow.discardSavedDecisions()
        #expect(try home.log.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.store.fileURL.path))
    }

    @Test func forgetTwiceThrowsThroughAsTheFileIsGone() async throws {
        let home = TestHome()
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-b")
        try flow.discardSavedDecisions()
        #expect(throws: Error.self) { try flow.discardSavedDecisions() }
        #expect(!flow.hasSavedSession)
    }

    @Test func preferredSensitivityIsHonouredAtInit() async {
        let home = TestHome()
        let loader = CountingLibrary(assets: pair(id: "x", at: 0))
        let flow = KeepersFlow(access: FakeAccess(), tokens: FakeTokens(),
                               loader: loader, store: home.store,
                               preferredSensitivity: .wider)
        #expect(flow.sensitivity == .wider)
    }

    @Test func sessionFileSurvivesCloseLibrary() async throws {
        let home = TestHome()
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-b")
        flow.closeLibrary()
        #expect(FileManager.default.fileExists(atPath: home.store.fileURL.path),
                "Close Library must keep the session file — marks are recoverable")
        #expect(flow.hasSavedSession)
    }
}

@MainActor
private extension KeepersFlow {
    var markedCountForTests: Int {
        marks.values.filter { $0 == .delete }.count
    }
}

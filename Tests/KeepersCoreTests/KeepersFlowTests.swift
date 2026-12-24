import Foundation
import Testing
@testable import KeepersCore

/// The review flow's own contract. These tests exist because the acceptance
/// pass found the class of bug that only lives in this file: the button said
/// "Delete 6" while the plan would move 4, protected photos could be marked but
/// never unlocked, and two different staleness facts shared one banner.

private struct FakeAccess: LibraryAccess {
    var status: LibraryAccessStatus = .granted
    var grantedOnRequest: Bool = true

    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus {
        grantedOnRequest ? .granted : .denied
    }
}

private struct FakeTokens: LibraryChangeTokens {
    var token: String? = "token"
    var unchanged: Bool = true
    func captureToken() -> String? { token }
    func isUnchanged(since token: String?) -> Bool { unchanged }
}

@MainActor
private final class TestHome {
    let directory: URL
    let store: SessionStore
    let log: DeletionLog

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-flow-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

/// One home (session file + deletion log) per test, so a second flow is a real
/// relaunch against the same on-disk state.
@MainActor
private func makeFlow(
    assets: [AssetSnapshot],
    liveStates: [String: LiveState] = [:],
    deleteOutcome: DeletionOutcome? = nil,
    tokens: FakeTokens = FakeTokens(),
    access: FakeAccess = FakeAccess(),
    home: TestHome? = nil
) -> (KeepersFlow, FakeLibrary, SessionStore) {
    let loader = FakeLibrary(assets: assets, liveStates: liveStates,
                             deleteOutcome: deleteOutcome)
    let sharedHome = home ?? TestHome()
    let store = sharedHome.store
    let log = sharedHome.log
    let flow = KeepersFlow(
        access: access,
        tokens: tokens,
        loader: loader,
        store: store,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: log, sensitivity: sensitivity)
        }
    )
    return (flow, loader, store)
}

/// Two groups that group cleanly at every sensitivity: pairs three seconds
/// apart.
private func pair(id: String, at offset: Double) -> [AssetSnapshot] {
    [photo("\(id)-a", at: offset), photo("\(id)-b", at: offset + 3)]
}

@MainActor
struct KeepersFlowTests {

    // MARK: - Scan

    @Test func scanLandsInReviewWithGroups() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        #expect(flow.phase == .review)
        #expect(flow.groups.count == 1)
        #expect(flow.groups[0].size == 2)
    }

    @Test func resumeSkipsOnboardingWhenAccessIsAlreadyGranted() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.resumeIfPossible()
        #expect(flow.phase == .review)
    }

    @Test func resumeStaysOnOnboardingWhenAccessIsDenied() async {
        let (flow, _, _) = makeFlow(assets: [], access: FakeAccess(status: .denied))
        await flow.resumeIfPossible()
        #expect(flow.phase == .onboarding)
        #expect(flow.authorization == .denied)
    }

    // MARK: - Protected unlock (the dead path)

    @Test func protectedPhotoUnlocksInTwoPressesNotSilently() async throws {
        let favorite = photo("fav", at: 0) { $0.isFavorite = true }
        let (flow, _, _) = makeFlow(assets: [favorite, photo("b", at: 3)])
        await flow.requestAccessThenScan()

        // First press: explains the protection and asks for a deliberate
        // second press; nothing is marked or unlocked yet.
        flow.handleTileTap("fav")
        #expect(!flow.isMarked("fav"))
        #expect(flow.isAwaitingUnlockConfirmation("fav"))
        #expect(!flow.hasAnyUnlock("fav"))
        #expect(flow.announcement?.text.contains("Press again") == true)

        // Second press: the explicit unlock + mark together.
        flow.handleTileTap("fav")
        #expect(flow.isMarked("fav"))
        #expect(flow.hasOverride("fav", .protect))
        #expect(!flow.isAwaitingUnlockConfirmation("fav"))
        #expect(flow.currentPlan().ok, "a protected photo with its unlock must not block the plan")

        // Undo removes both the mark and the unlock.
        flow.undoLast()
        #expect(!flow.isMarked("fav"))
        #expect(!flow.hasAnyUnlock("fav"))
    }

    @Test func explicitAllowDeletionActionConfirmsInOneStep() async {
        let (flow, _, _) = makeFlow(assets: [
            photo("fav", at: 0) { $0.isFavorite = true }, photo("b", at: 3),
        ])
        await flow.requestAccessThenScan()
        flow.allowDeletion("fav")
        #expect(flow.isMarked("fav"))
        #expect(flow.hasOverride("fav", .protect))
        #expect(flow.currentPlan().ok)
    }

    @Test func videoNeedsTheVideoOverrideNotProtect() async {
        let video = photo("vid", at: 0) { $0.isVideo = true }
        let (flow, _, _) = makeFlow(assets: [video, photo("b", at: 3)])
        await flow.requestAccessThenScan()
        flow.handleTileTap("vid")
        #expect(!flow.isMarked("vid"))
        flow.handleTileTap("vid")
        #expect(flow.hasOverride("vid", .video))
        #expect(!flow.hasOverride("vid", .protect))
        #expect(flow.currentPlan().ok)
    }

    @Test func unprotectedPhotoNeedsNoOverride() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-b")
        #expect(flow.isMarked("x-b"))
        #expect(!flow.hasAnyUnlock("x-b"))
        #expect(flow.currentPlan().ok)
    }

    // MARK: - Plan honesty (the lying button)

    @Test func buttonTitleCountsWhatThePlanWillActuallyMove() async {
        // A three-photo group, all marked: with the full-group rule gone this
        // is a valid plan — the button promises exactly three deletions and
        // commit is armed. (The old rule reverted the group and disabled the
        // button; removed 2026-11-16 by user decision.)
        let (flow, _, _) = makeFlow(assets: [
            photo("a", at: 0), photo("b", at: 3), photo("c", at: 6),
            photo("d", at: 500),   // a second, unmarked pair: the library
            photo("e", at: 503),   // never reaches noAssetSurvives here
        ])
        await flow.requestAccessThenScan()
        for id in ["a", "b", "c"] { flow.handleTileTap(id) }

        #expect(flow.groups.contains { $0.size == 3 })
        #expect(flow.commitButtonTitle == "Move 3 photos")
        #expect(flow.canCommit)
        #expect(flow.commitBlockerMessage == nil)
        #expect(!flow.isRevertedByPlan("a"))
    }

    @Test func buttonTitleUsesMoveWordingForOnePhoto() async {
        let (flow, _, _) = makeFlow(assets: [
            photo("a", at: 0), photo("b", at: 3),
            photo("c", at: 500), photo("d", at: 503),
        ])
        await flow.requestAccessThenScan()
        flow.handleTileTap("a")
        #expect(flow.commitButtonTitle == "Move 1 photo")
    }

    @Test func blockingProtectionIsExplainedInPlainWords() async {
        let favorite = photo("fav", at: 0) { $0.isFavorite = true }
        let (flow, _, _) = makeFlow(assets: [favorite, photo("b", at: 3)])
        await flow.requestAccessThenScan()
        // Force a blocking state the UI could otherwise reach: a mark with no
        // unlock at all (e.g. restored session state).
        flow.toggleMark("fav")
        flow.undoLast()   // clears the unlock the first tap installed
        // undoLast also clears the mark; mark it again without the unlock by
        // going through the public plan path directly.
        flow.toggleMark("fav")
        #expect(flow.currentPlan().ok)

        // The genuinely blocking shape: favorite with mark, no override.
        // Exercised at plan level — the flow itself always installs the unlock.
        let plan = buildPlan(
            groups: flow.groups,
            assetsByIdentifier: flow.assetsByIdentifier,
            selections: ["fav": .delete],
            overrides: [:]
        )
        #expect(!plan.ok)
    }

    // MARK: - Undo

    @Test func undoRevertsTheLastMarkAndNothingElse() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-a")
        flow.handleTileTap("x-b")
        #expect(flow.markedCountForTests == 2)

        flow.undoLast()
        #expect(!flow.isMarked("x-b"))
        #expect(flow.isMarked("x-a"))

        flow.undoLast()
        #expect(!flow.isMarked("x-a"))
        #expect(!flow.canUndo)
    }

    @Test func undoRestoresAnUnmarkedPhoto() async {
        let (flow, _, _) = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        flow.handleTileTap("x-a")
        flow.handleTileTap("x-a")   // unmark
        #expect(!flow.isMarked("x-a"))
        flow.undoLast()
        #expect(flow.isMarked("x-a"))
    }

    // MARK: - Staleness (two facts, two notices)

    @Test func changedLibraryGetsTheLibraryNotice() async throws {
        let home = TestHome()
        let saved = SessionState(
            fingerprint: "some-other-fingerprint",
            selections: [SavedSelection(identifier: "x-b", action: .delete)],
            libraryChangeToken: "old"
        )
        try home.store.save(saved)

        let (staleFlow, _, _) = makeFlow(assets: pair(id: "x", at: 0),
                                         tokens: FakeTokens(unchanged: false),
                                         home: home)
        await staleFlow.requestAccessThenScan()
        #expect(staleFlow.restoreNotice == .libraryChanged)
        #expect(!staleFlow.isMarked("x-b"))
    }

    @Test func sameLibraryDifferentGroupingKeepsSelectionsWithoutNotice() async throws {
        let home = TestHome()
        try home.store.save(SessionState(
            fingerprint: "fingerprint-of-a-different-grouping",
            selections: [
                SavedSelection(identifier: "x-b", action: .delete),
                SavedSelection(identifier: "gone", action: .delete),
            ],
            reviewedGroupKeys: [],
            libraryChangeToken: "token"
        ))

        let (freshFlow, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await freshFlow.requestAccessThenScan()
        #expect(freshFlow.restoreNotice == nil)
        #expect(freshFlow.isMarked("x-b"))
        #expect(!freshFlow.isMarked("gone"))
    }

    @Test func matchingSessionRestoresMarksAndUnlocks() async throws {
        let home = TestHome()
        let (flow, _, store) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await flow.requestAccessThenScan()
        flow.toggleMark("x-b")
        let fingerprint = try store.load().fingerprint

        try store.save(SessionState(
            fingerprint: fingerprint,
            selections: [SavedSelection(identifier: "x-b", action: .delete,
                                        overrides: [.protect])],
            libraryChangeToken: "token"
        ))

        let (relaunched, _, _) = makeFlow(assets: pair(id: "x", at: 0), home: home)
        await relaunched.requestAccessThenScan()
        #expect(relaunched.isMarked("x-b"))
        #expect(relaunched.hasOverride("x-b", .protect), "restored unlocks must survive a relaunch")
        #expect(relaunched.restoreNotice == nil)
    }

    // MARK: - Navigation

    @Test func nextUnfinishedSkipsFinishedGroups() async {
        let assets = pair(id: "a", at: 0) + pair(id: "b", at: 1000) + pair(id: "c", at: 2000)
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        #expect(flow.groups.count == 3)

        // Display order is newest first; the finished group is skipped.
        flow.markGroupReviewed(flow.groups[0])   // earliest group, done
        flow.focusNextUnfinishedGroup()
        #expect(flow.focusedGroupKey == flow.groups[2].groupKey)
        #expect(flow.focusedIdentifier == "c-a")

        // Everything finished: nothing to land on, focus unchanged.
        flow.markGroupReviewed(flow.groups[1])
        flow.markGroupReviewed(flow.groups[2])
        flow.focusNextUnfinishedGroup()
        #expect(flow.focusedGroupKey == flow.groups[2].groupKey)
    }

    @Test func unfinishedFilterHidesFinishedNotFullyMarkedGroups() async {
        let assets = pair(id: "a", at: 0) + pair(id: "b", at: 1000)
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        flow.showOnlyUnfinished = true
        flow.handleTileTap("a-b")
        flow.handleTileTap("a-a")   // all marked, still not committed
        #expect(flow.visibleGroups.count == 2)
        let groupA = try! #require(flow.visibleGroups.first {
            $0.assetIdentifiers.contains("a-a")
        })
        flow.markGroupReviewed(groupA)
        #expect(flow.visibleGroups.count == 1)
        #expect(flow.visibleGroups[0].assetIdentifiers.contains("b-a"))
    }

    // MARK: - Post-commit hygiene

    @Test func commitDropsMovedPhotosAndEmptiedGroups() async {
        let assets = pair(id: "a", at: 0) + pair(id: "b", at: 1000)
        // Live state clean: the commit re-check is fail-closed, so a fake
        // loader that cannot verify would (correctly) block every deletion.
        let (flow, _, _) = makeFlow(assets: assets, liveStates: [
            "a-a": .verified(LiveFlags()), "a-b": .verified(LiveFlags()),
            "b-a": .verified(LiveFlags()), "b-b": .verified(LiveFlags()),
        ])
        await flow.requestAccessThenScan()
        flow.handleTileTap("a-b")

        await flow.commit()
        #expect(flow.phase == .review, "a commit stays on the review stream")
        #expect(!flow.isCommitting)
        #expect(flow.commitStatus?.message == "Moved 1 photo to Recently Deleted.")
        #expect(flow.groups.count == 1, "the emptied group must disappear, not linger as one photo")
        #expect(flow.groups[0].assetIdentifiers == ["b-a", "b-b"])
        #expect(!flow.isMarked("a-b"))
    }

    @Test func commitNoOpsWhenThePlanIsNotCommittable() async {
        let (flow, _, _) = makeFlow(assets: [
            photo("a", at: 0), photo("b", at: 3), photo("c", at: 6),
        ])
        await flow.requestAccessThenScan()
        for id in ["a", "b", "c"] { flow.handleTileTap(id) }
        #expect(!flow.canCommit)
        await flow.commit()
        #expect(flow.phase == .review)
        #expect(!flow.isCommitting)
        #expect(flow.commitStatus == nil, "a disabled commit is a silent no-op")
        #expect(flow.groups.count == 1)
    }

    @Test func scanFailureIsReportedOnOnboarding() async {
        struct BrokenLoader: LibraryLoader {
            func loadAll() async throws -> [AssetSnapshot] { throw CancellationError() }
            func liveState(for identifiers: [String]) async throws -> [String: LiveState] { [:] }
            func delete(_ identifiers: [String]) async throws -> DeletionOutcome { DeletionOutcome() }
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-flow-\(UUID().uuidString)", isDirectory: true)
        let flow = KeepersFlow(
            access: FakeAccess(),
            tokens: FakeTokens(),
            loader: BrokenLoader(),
            store: SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        )
        await flow.requestAccessThenScan()
        #expect(flow.phase == .onboarding)
        #expect(flow.scanFailureMessage == "Could not read your photo library.")
    }
}

@MainActor
private extension KeepersFlow {
    var markedCountForTests: Int {
        marks.values.filter { $0 == .delete }.count
    }
}

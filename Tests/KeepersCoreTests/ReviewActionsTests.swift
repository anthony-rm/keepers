import Foundation
import Testing
@testable import KeepersCore

/// The follow-up review actions: keyboard focus follow, "Keep Only This",
/// finish/unfinish from the stream, redo, compare grid focus, and grouping
/// cancellation.

private struct FakeAccess: LibraryAccess {
    var status: LibraryAccessStatus = .granted
    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct FakeTokens: LibraryChangeTokens {
    var token: String? = "token"
    func captureToken() -> String? { token }
    func isUnchanged(since token: String?) -> Bool { true }
}

@MainActor
private final class TestHome {
    let store: SessionStore
    let log: DeletionLog
    init() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-actions-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

@MainActor
private func makeFlow(assets: [AssetSnapshot]) -> KeepersFlow {
    let home = TestHome()
    let loader = FakeLibrary(assets: assets)
    return KeepersFlow(
        access: FakeAccess(),
        tokens: FakeTokens(),
        loader: loader,
        store: home.store,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: home.log, sensitivity: sensitivity)
        }
    )
}

private func pair(id: String, at offset: Double) -> [AssetSnapshot] {
    [photo("\(id)-a", at: offset), photo("\(id)-b", at: offset + 3)]
}

private func threeGroups() -> [AssetSnapshot] {
    pair(id: "a", at: 0) + pair(id: "b", at: 1000) + pair(id: "c", at: 2000)
}

@MainActor
struct ReviewActionsTests {

    // MARK: - Keyboard focus follow

    @Test func focusStepsRequestScrollingTheFocusedTileIntoView() async {
        let flow = makeFlow(assets: threeGroups())
        await flow.requestAccessThenScan()

        flow.focusNext()
        let first = flow.focusedIdentifier
        #expect(first == "c-a")
        #expect(flow.scrollRequest?.target == .item("c-a"))
        flow.clearScrollRequest(flow.scrollRequest!.id)
        #expect(flow.scrollRequest == nil)

        flow.focusNext()
        #expect(flow.focusedIdentifier == "c-b")
        #expect(flow.scrollRequest?.target == .item("c-b"))
        flow.clearScrollRequest(flow.scrollRequest!.id)

        flow.focusPrevious()
        #expect(flow.focusedIdentifier == "c-a")
        #expect(flow.scrollRequest?.target == .item("c-a"))
    }

    // MARK: - Keep Only This

    @Test func keepOnlyMarksUnprotectedSiblingsAndLeavesProtectedOnesUnmarked() async {
        let assets = [
            photo("keeper", at: 0),
            photo("plain", at: 3),
            photo("fav", at: 6) { $0.isFavorite = true },
        ]
        let flow = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        flow.deleteOthers(keeping: "keeper")

        #expect(!flow.isMarked("keeper"))
        #expect(flow.isMarked("plain"))
        #expect(!flow.isMarked("fav"), "a group action is not a per-photo unlock")
        #expect(!flow.hasOverride("fav", .protect))
        #expect(flow.announcement?.text.contains("protected photos") == true)
        #expect(flow.undoActionTitle == "Keep Only This")

        flow.undoLast()
        #expect(!flow.isMarked("plain"))
        #expect(flow.canRedo)
        flow.redo()
        #expect(flow.isMarked("plain"))
    }

    @Test func keepOnlyUnmarksTheKeeperWhenItWasMarkedAndUndoesWholesale() async {
        let flow = makeFlow(assets: [
            photo("a", at: 0), photo("b", at: 3), photo("c", at: 6),
        ])
        await flow.requestAccessThenScan()
        flow.handleTileTap("a")
        flow.handleTileTap("b")
        #expect(flow.isMarked("a"))
        #expect(flow.isMarked("b"))

        flow.deleteOthers(keeping: "a")
        #expect(!flow.isMarked("a"), "the keeper is kept")
        #expect(flow.isMarked("b"))
        #expect(flow.isMarked("c"))

        flow.undoLast()
        #expect(flow.isMarked("a"))
        #expect(flow.isMarked("b"))
        #expect(!flow.isMarked("c"))

        flow.redo()
        #expect(!flow.isMarked("a"))
        #expect(flow.isMarked("b"))
        #expect(flow.isMarked("c"))
    }

    @Test func keepOnlyFocusedPhotoUsesTheFocusedTile() async {
        let flow = makeFlow(assets: [
            photo("a", at: 0), photo("b", at: 3), photo("c", at: 6),
        ])
        await flow.requestAccessThenScan()
        flow.focusNext()   // focuses a
        #expect(flow.focusedIdentifier == "a")
        #expect(flow.canKeepOnlyFocused)
        flow.keepOnlyFocusedPhoto()
        #expect(!flow.isMarked("a"))
        #expect(flow.isMarked("b"))
        #expect(flow.isMarked("c"))
    }

    // MARK: - Redo

    @Test func redoRestoresMarksOverridesAndClearsOnNewAction() async {
        let flow = makeFlow(assets: [
            photo("a", at: 0), photo("b", at: 3),
            photo("fav", at: 1000) { $0.isFavorite = true },
            photo("fav2", at: 1003) { $0.isFavorite = true },
        ])
        await flow.requestAccessThenScan()

        flow.toggleMark("a")
        #expect(flow.isMarked("a"))
        flow.undoLast()
        #expect(!flow.isMarked("a"))
        #expect(flow.redoActionTitle == "Mark")
        flow.redo()
        #expect(flow.isMarked("a"))
        #expect(!flow.canRedo)

        // Protected unlock also survives undo/redo as a unit (two taps).
        flow.toggleMark("fav")
        #expect(!flow.isMarked("fav"))
        #expect(flow.isAwaitingUnlockConfirmation("fav"))
        flow.toggleMark("fav")
        #expect(flow.isMarked("fav"))
        #expect(flow.hasOverride("fav", .protect))
        flow.undoLast()
        #expect(!flow.isMarked("fav"))
        #expect(!flow.hasAnyUnlock("fav"))
        flow.redo()
        #expect(flow.isMarked("fav"))
        #expect(flow.hasOverride("fav", .protect))

        // A new action clears redo.
        flow.undoLast()
        #expect(flow.canRedo)
        flow.toggleMark("a")
        #expect(!flow.canRedo)
    }

    @Test func announcementNamesEachAction() async {
        let flow = makeFlow(assets: pair(id: "x", at: 0))
        await flow.requestAccessThenScan()
        flow.toggleMark("x-b")
        #expect(flow.announcement?.text == "Marked for deletion")
        flow.undoLast()
        #expect(flow.announcement?.text == "Undid mark")
        flow.redo()
        #expect(flow.announcement?.text == "Redid mark")
        flow.toggleMark("x-b")
        #expect(flow.announcement?.text == "Kept")
        flow.shuffleGroups()
        #expect(flow.announcement?.text == "Group order shuffled")
    }

    // MARK: - Finish / unfinish group from the stream

    @Test func toggleGroupReviewedSinksRestoresWithUndoRedoAndReorders() async {
        let flow = makeFlow(assets: threeGroups())
        await flow.requestAccessThenScan()
        let before = flow.visibleGroups
        let top = before[0]
        let topKey = top.groupKey

        flow.handleTileTap(before[0].assetIdentifiers[1])
        // handleTileTap focuses the clicked tile and marks it; clear the mark
        // so the ordering assertions stay only about reviewed memory.
        flow.handleTileTap(before[0].assetIdentifiers[1])
        #expect(flow.focusedGroupIsReviewed == false)

        flow.toggleFocusedGroupReviewed()
        #expect(flow.reviewedGroupKeys.contains(topKey))
        #expect(flow.visibleGroups.last?.groupKey == topKey)
        #expect(flow.scrollRequest?.target == .group(topKey))
        #expect(flow.announcement?.text == "Group finished")
        #expect(flow.focusedGroupIsReviewed)
        #expect(flow.undoActionTitle == "Finish group")

        flow.undoLast()
        #expect(!flow.reviewedGroupKeys.contains(topKey))
        #expect(flow.visibleGroups.map(\.groupKey) == before.map(\.groupKey))
        #expect(flow.redoActionTitle == "Finish group")
        #expect(flow.announcement?.text == "Undid finish group")

        flow.redo()
        #expect(flow.reviewedGroupKeys.contains(topKey))
        #expect(flow.visibleGroups.last?.groupKey == topKey)
        #expect(flow.announcement?.text == "Redid finish group")

        // Toggle off again: the card returns to its unreviewed position.
        flow.toggleGroupReviewed(top)
        #expect(!flow.reviewedGroupKeys.contains(topKey))
        #expect(flow.visibleGroups.map(\.groupKey) == before.map(\.groupKey))
        #expect(flow.announcement?.text == "Group unfinished")
    }

    // MARK: - Compare grid focus

    @Test func compareQuickLookFocusesTheTappedTileAndGridNavigationClamps() async {
        let flow = makeFlow(assets: [
            photo("a", at: 0), photo("b", at: 3), photo("c", at: 6), photo("d", at: 9),
        ])
        await flow.requestAccessThenScan()
        #expect(flow.groups.first?.size == 4)
        let ids = flow.groups[0].assetIdentifiers
        let third = ids[2]

        flow.openCompare(focusing: third)
        #expect(flow.compareGroup != nil)
        #expect(flow.compareIndex == 2)
        #expect(flow.compareIdentifier == third)

        flow.moveCompareFocus(by: 1)
        #expect(flow.compareIndex == 3)
        flow.moveCompareFocus(by: 10)
        #expect(flow.compareIndex == 3, "clamped at the group end")
        flow.moveCompareFocus(by: -10)
        #expect(flow.compareIndex == 0)

        flow.compareTap(ids[1])
        #expect(flow.compareIndex == 1)
        #expect(flow.isMarked(ids[1]))
        flow.compareTap(ids[1])
        #expect(!flow.isMarked(ids[1]))
        flow.closeCompare()
        #expect(flow.compareGroup == nil)
    }

    // MARK: - Scan cancellation

    @Test func groupingStopsWhenCancelledUpFront() {
        let result = groupAssets(threeGroups(), isCancelled: { true })
        #expect(result.groups.isEmpty)
    }

    @Test func groupingDiscardsPartialResultWhenCancelledMidRun() {
        let cancellation = ScanCancellation()
        let comparer = CancellingComparer(cancellation: cancellation)
        let result = groupAssets(threeGroups(), comparer: comparer,
                                 measureSimilarity: true,
                                 isCancelled: { cancellation.isCancelled })
        #expect(cancellation.isCancelled)
        #expect(result.groups.isEmpty, "a cancelled scan never returns partial groups")
    }
}

private struct CancellingComparer: ImageComparer {
    let cancellation: ScanCancellation
    func distance(between first: String, and second: String) -> Float? {
        cancellation.cancel()
        return 0.1
    }
}

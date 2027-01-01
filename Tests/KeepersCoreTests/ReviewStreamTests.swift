import Foundation
import Testing
@testable import KeepersCore

/// The review-stream changes: commit in place with a status line and a
/// scroll anchor, Cmd+Delete's shared gate, Shuffle, and the reviewed memory
/// (sunk at stable ordering moments only, persisted across relaunches).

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

@MainActor
private final class TestHome {
    let store: SessionStore
    let log: DeletionLog
    init() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-stream-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

/// A pair three seconds apart groups cleanly at every sensitivity.
private func pair(id: String, at offset: Double) -> [AssetSnapshot] {
    [photo("\(id)-a", at: offset), photo("\(id)-b", at: offset + 3)]
}

private func verifiedStates(for assets: [AssetSnapshot]) -> [String: LiveState] {
    Dictionary(uniqueKeysWithValues: assets.map {
        ($0.localIdentifier, LiveState.verified(LiveFlags()))
    })
}

@MainActor
private func makeFlow(
    assets: [AssetSnapshot],
    home: TestHome? = nil,
    tokens: FakeTokens = FakeTokens()
) -> (KeepersFlow, FakeLibrary, TestHome) {
    let sharedHome = home ?? TestHome()
    let loader = FakeLibrary(assets: assets, liveStates: verifiedStates(for: assets))
    let flow = KeepersFlow(
        access: FakeAccess(),
        tokens: tokens,
        loader: loader,
        store: sharedHome.store,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: sharedHome.log, sensitivity: sensitivity)
        }
    )
    return (flow, loader, sharedHome)
}

@MainActor
private func threeGroups() -> [AssetSnapshot] {
    pair(id: "a", at: 0) + pair(id: "b", at: 1000) + pair(id: "c", at: 2000)
}

private func key(for prefix: String, in groups: [Group]) -> String {
    guard let group = groups.first(where: {
        $0.assetIdentifiers.contains { $0.hasPrefix(prefix) }
    }) else { return "" }
    return group.groupKey
}

// MARK: - Commit in place

@MainActor
struct ReviewStreamTests {

    @Test func commitStaysInReviewWithAQuietStatusLine() async {
        let assets = pair(id: "a", at: 0) + pair(id: "b", at: 1000)
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        flow.handleTileTap("a-b")

        await flow.commit()
        #expect(flow.phase == .review, "no final screen: the stream stays mounted")
        #expect(!flow.isCommitting)
        #expect(flow.commitStatus?.message == "Moved 1 photo to Recently Deleted.")
        #expect(flow.commitStatus?.isError == false)
        #expect(flow.groups.count == 1)
        #expect(!flow.isMarked("a-b"))

        // The next action clears the line.
        flow.handleTileTap("b-b")
        #expect(flow.commitStatus == nil)
    }

    @Test func commitStatusPhrasesSkippedPhotosAndErrors() {
        let partial = CommitStatus(outcome: CommitOutcome(
            movedCount: 1, moved: ["a"],
            skipped: ["fav": "favorite", "ed": "edited"],
            error: "some photos could not be moved"
        ))
        #expect(partial.message == "Moved 1 photo to Recently Deleted.")
        #expect(partial.detail == "Not moved: marked as a favorite, recently edited")
        #expect(partial.line == "Moved 1 photo to Recently Deleted. Not moved: marked as a favorite, recently edited")
        #expect(!partial.isError)

        let blocked = CommitStatus(outcome: CommitOutcome(
            movedCount: 0, skipped: [:], error: "some photos are protected now"
        ))
        #expect(blocked.message == "some photos are protected now")
        #expect(blocked.isError)
        #expect(blocked.line == "some photos are protected now")

        let plural = CommitStatus(outcome: CommitOutcome(movedCount: 2))
        #expect(plural.message == "Moved 2 photos to Recently Deleted.")
    }

    @Test func scrolledAnchorSurvivesCommitAndRemovingTheAnchoredGroupLandsOnTheNextSurvivor() async {
        let assets = threeGroups()
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        // Display order is newest first: c, b, a.
        let before = flow.visibleGroups
        let keyC = before[0].groupKey
        let keyB = before[1].groupKey
        let keyA = before[2].groupKey

        // Scrolled into the stream: c is above the viewport, b is the top
        // visible card, a sits below it.
        flow.noteReviewLayout([
            keyC: ReviewCardBounds(minY: -400, maxY: -100),
            keyB: ReviewCardBounds(minY: 5, maxY: 300),
            keyA: ReviewCardBounds(minY: 316, maxY: 600),
        ], viewportHeight: 700)
        #expect(flow.scrollRequest == nil)

        // Commit deletes all of b; the anchor (b) is gone, so the viewport
        // must land on the next survivor below it (a), not jump to the top.
        flow.handleTileTap("b-a")
        flow.handleTileTap("b-b")
        await flow.commit()
        #expect(flow.scrollRequest?.target == .group(keyA))
        #expect(flow.visibleGroups.map(\.groupKey) == [keyC, keyA])
    }

    @Test func survivingAnchorStaysAnchoredAndTopOfStreamRequestsNoScroll() async {
        let assets = threeGroups()
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        let before = flow.visibleGroups
        let keyC = before[0].groupKey
        let keyB = before[1].groupKey
        let keyA = before[2].groupKey

        flow.noteReviewLayout([
            keyC: ReviewCardBounds(minY: -400, maxY: -100),
            keyB: ReviewCardBounds(minY: 5, maxY: 300),
            keyA: ReviewCardBounds(minY: 316, maxY: 600),
        ], viewportHeight: 700)
        // Delete the photo below the anchor's group (a drops out as a lone
        // survivor): the anchored group b stays put and is asked back into view.
        flow.handleTileTap("a-a")
        await flow.commit()
        #expect(flow.scrollRequest?.target == .group(keyB))
        #expect(flow.visibleGroups.map(\.groupKey) == [keyC, keyB])

        // At the very top of the stream there is no anchor to restore.
        let (topFlow, _, _) = makeFlow(assets: threeGroups())
        await topFlow.requestAccessThenScan()
        let topKeys = topFlow.visibleGroups
        topFlow.noteReviewLayout([
            topKeys[0].groupKey: ReviewCardBounds(minY: 16, maxY: 300),
            topKeys[1].groupKey: ReviewCardBounds(minY: 316, maxY: 600),
        ], viewportHeight: 700)
        topFlow.handleTileTap("c-a")
        topFlow.handleTileTap("c-b")
        await topFlow.commit()
        #expect(topFlow.scrollRequest == nil)
        #expect(topFlow.visibleGroups.map(\.groupKey) == [topKeys[1].groupKey, topKeys[2].groupKey])
    }

    // MARK: - Shuffle

    @Test func shuffleProducesAFreshOrderAndResetsOnRescan() async {
        let assets = pair(id: "a", at: 0) + pair(id: "b", at: 1000)
            + pair(id: "c", at: 2000) + pair(id: "d", at: 3000)
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        let chronologicalNewestFirst = flow.visibleGroups.map(\.groupKey)
        #expect(flow.shuffleSeed == nil)
        #expect(chronologicalNewestFirst.count == 4)

        flow.shuffleGroups()
        #expect(flow.shuffleSeed != nil)
        let shuffled = flow.visibleGroups.map(\.groupKey)
        #expect(shuffled != chronologicalNewestFirst)
        #expect(Set(shuffled) == Set(chronologicalNewestFirst))
        #expect(flow.scrollRequest?.target == .top, "with no focus, Shuffle returns to the top")

        flow.shuffleGroups()
        let reshuffled = flow.visibleGroups.map(\.groupKey)
        #expect(reshuffled != shuffled, "each press is a fresh random order")
        #expect(Set(reshuffled) == Set(chronologicalNewestFirst))

        // A rescan returns to newest-first.
        await flow.changeSensitivity(to: .closer)
        #expect(flow.shuffleSeed == nil)
        #expect(flow.visibleGroups.map(\.groupKey) == chronologicalNewestFirst)
    }

    @Test func shuffleKeepsFocusedGroupInViewAndSinksReviewed() async {
        let assets = pair(id: "a", at: 0) + pair(id: "b", at: 1000) + pair(id: "c", at: 2000)
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        let before = flow.visibleGroups
        let keyC = before[0].groupKey
        // Focus a photo in c so the stream has a focused group.
        flow.focusRight()
        #expect(flow.focusedGroupKey == keyC)

        flow.markGroupReviewed(before[0])   // c is reviewed
        flow.shuffleGroups()
        #expect(flow.scrollRequest?.target == .group(keyC), "the focused group stays in view")
        #expect(flow.visibleGroups.last?.groupKey == keyC,
                "reviewed groups still sink after a shuffle")
        #expect(Set(flow.visibleGroups.map(\.groupKey)) == Set(before.map(\.groupKey)))
    }

    // MARK: - Reviewed memory

    @Test func restingVisibleCardBecomesReviewedWithoutMovingUntilAStableMoment() async {
        let assets = threeGroups()
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        let keys = flow.visibleGroups.map(\.groupKey)
        let keyC = keys[0], keyB = keys[1], keyA = keys[2]

        // At the top: c is substantially visible, b is only a sliver.
        flow.noteReviewLayout([
            keyC: ReviewCardBounds(minY: 16, maxY: 300),
            keyB: ReviewCardBounds(minY: 420, maxY: 720),
        ], viewportHeight: 500)
        #expect(flow.reviewedGroupKeys.isEmpty)

        // Resting on the screen less than the dwell threshold marks nothing.
        flow.tickReviewDwell(seconds: 1.0)
        #expect(flow.reviewedGroupKeys.isEmpty)

        // The sliver does not count; only c crosses the threshold.
        flow.tickReviewDwell(seconds: 1.0)
        #expect(flow.reviewedGroupKeys == [keyC])
        #expect(flow.visibleGroups.map(\.groupKey) == [keyC, keyB, keyA],
                "marking seen never reorders cards under the reader")

        // A programmatic jump is not scrolling past: nothing new is recorded.
        flow.focusNextUnfinishedGroup()
        #expect(flow.reviewedGroupKeys == [keyC])
        #expect(flow.visibleGroups.map(\.groupKey) == [keyB, keyA, keyC],
                "the stable moment sinks seen memory")
        #expect(flow.focusedGroupKey == keyB)
        #expect(flow.scrollRequest?.target == .group(keyB))
    }

    @Test func quickScrollPastAndSliversDoNotMarkGroupsSeen() async {
        let assets = threeGroups()
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        let keys = flow.visibleGroups.map(\.groupKey)
        let keyC = keys[0], keyB = keys[1], keyA = keys[2]

        // A fast flick: c and b merely pass through the viewport.
        flow.noteReviewLayout([
            keyC: ReviewCardBounds(minY: 16, maxY: 300),
            keyB: ReviewCardBounds(minY: 316, maxY: 600),
        ], viewportHeight: 500)
        flow.noteReviewLayout([
            keyC: ReviewCardBounds(minY: -400, maxY: -100),
            keyB: ReviewCardBounds(minY: 16, maxY: 300),
            keyA: ReviewCardBounds(minY: 316, maxY: 600),
        ], viewportHeight: 500)
        flow.noteReviewLayout([
            keyC: ReviewCardBounds(minY: -700, maxY: -400),
            keyB: ReviewCardBounds(minY: -380, maxY: -100),
            keyA: ReviewCardBounds(minY: 16, maxY: 300),
        ], viewportHeight: 500)
        #expect(flow.reviewedGroupKeys.isEmpty)

        // Only the card that stayed put gets the dwell clock.
        flow.tickReviewDwell(seconds: 1.9)
        #expect(flow.reviewedGroupKeys.isEmpty)
        flow.tickReviewDwell(seconds: 0.2)
        #expect(flow.reviewedGroupKeys == [keyA])

        // A partial sliver never accumulates; moving resets an in-progress dwell.
        let home = TestHome()
        let (sliver, _, _) = makeFlow(assets: assets, home: home)
        await sliver.requestAccessThenScan()
        sliver.noteReviewLayout([
            keyA: ReviewCardBounds(minY: 420, maxY: 720),
        ], viewportHeight: 500)
        sliver.tickReviewDwell(seconds: 3.0)
        #expect(sliver.reviewedGroupKeys.isEmpty)
        sliver.noteReviewLayout([
            keyA: ReviewCardBounds(minY: 16, maxY: 300),
        ], viewportHeight: 500)
        sliver.tickReviewDwell(seconds: 1.2)
        sliver.noteReviewLayout([
            keyA: ReviewCardBounds(minY: 16, maxY: 300),
        ], viewportHeight: 500)   // any movement resets the clock
        sliver.tickReviewDwell(seconds: 1.2)
        #expect(sliver.reviewedGroupKeys.isEmpty)
        sliver.tickReviewDwell(seconds: 0.9)
        #expect(sliver.reviewedGroupKeys == [keyA])
    }

    @Test func engagingWithAGroupMarksItSeenAndFinishStaysExplicit() async {
        let (flow, _, _) = makeFlow(assets: threeGroups())
        await flow.requestAccessThenScan()
        let before = flow.visibleGroups
        let top = before[0]
        let topKey = top.groupKey

        flow.handleTileTap(before[0].assetIdentifiers[0])
        #expect(flow.reviewedGroupKeys.contains(topKey), "touching a group's photo is study")
        #expect(flow.isGroupReviewed(top))
        #expect(!flow.isGroupFinished(top), "seen and explicitly finished are separate")
        #expect(flow.focusedGroupIsFinished == false)

        // Finish is still available on a seen group; undo keeps the seen memory
        // and only reverts the finish.
        flow.toggleFocusedGroupReviewed()
        #expect(flow.isGroupFinished(top))
        #expect(flow.visibleGroups.last?.groupKey == topKey)
        #expect(flow.announcement?.text == "Group finished")
        flow.undoLast()
        #expect(!flow.isGroupFinished(top))
        #expect(flow.reviewedGroupKeys.contains(topKey))
        #expect(flow.visibleGroups.last?.groupKey == topKey,
                "the seen memory still applies at the stable moment")
        flow.redo()
        #expect(flow.isGroupFinished(top))
        #expect(flow.visibleGroups.last?.groupKey == topKey)

        // Explicit Unfinish forgets the group so it can be proposed again.
        flow.toggleGroupReviewed(top)
        #expect(!flow.reviewedGroupKeys.contains(topKey))
        #expect(!flow.finishedGroupKeys.contains(topKey))
        #expect(flow.visibleGroups.map(\.groupKey) == before.map(\.groupKey))
    }

    @Test func seenGroupsSurviveLibraryChangeUnlessAMemberChanged() async {
        let assets = threeGroups()
        let home = TestHome()
        let (flow, _, _) = makeFlow(assets: assets, home: home)
        await flow.requestAccessThenScan()
        let keys = flow.visibleGroups.map(\.groupKey)
        let keyB = keys[1]
        let groupB = flow.visibleGroups[1]

        flow.handleTileTap("b-a")
        flow.markGroupReviewed(groupB)
        #expect(flow.reviewedGroupKeys.contains(keyB))
        #expect(flow.finishedGroupKeys.contains(keyB))
        flow.closeLibrary()

        // An unrelated library change drops the marks (fail-closed) but the
        // studied group stays remembered, sunk, and still finished.
        let (second, _, _) = makeFlow(assets: assets, home: home,
                                      tokens: FakeTokens(unchanged: false))
        await second.resumeIfPossible()
        #expect(second.restoreNotice == .libraryChanged)
        #expect(second.marks.isEmpty)
        #expect(second.reviewedGroupKeys.contains(keyB))
        #expect(second.finishedGroupKeys.contains(keyB))
        #expect(second.visibleGroups.last?.groupKey == keyB)
        second.showOnlyUnfinished = true
        #expect(!second.visibleGroups.contains { $0.groupKey == keyB })
        second.closeLibrary()

        // One member of the group was edited: the group is proposed again.
        var edited = assets
        for i in edited.indices where edited[i].localIdentifier == "b-a" {
            edited[i].hasAdjustments = true
        }
        let (third, _, _) = makeFlow(assets: edited, home: home,
                                     tokens: FakeTokens(unchanged: false))
        await third.resumeIfPossible()
        #expect(!third.reviewedGroupKeys.contains(keyB))
        #expect(!third.finishedGroupKeys.contains(keyB))
        #expect(third.visibleGroups.contains { $0.groupKey == keyB })
    }

    @Test func reviewedMemorySurvivesRelaunch() async {
        let assets = threeGroups()
        let home = TestHome()
        let (flow, _, _) = makeFlow(assets: assets, home: home)
        await flow.requestAccessThenScan()
        let keys = flow.visibleGroups.map(\.groupKey)
        let keyC = keys[0], keyB = keys[1], keyA = keys[2]

        // Rest on c for the dwell threshold.
        flow.noteReviewLayout([
            keyC: ReviewCardBounds(minY: 16, maxY: 300),
            keyB: ReviewCardBounds(minY: 420, maxY: 720),
        ], viewportHeight: 500)
        flow.tickReviewDwell(seconds: 2.0)
        #expect(flow.reviewedGroupKeys == [keyC])
        flow.flushReviewedMemory()
        flow.closeLibrary()

        // Relaunch against the same session file: the seen group is still
        // remembered and sinks below the unreviewed ones.
        let (relaunched, _, _) = makeFlow(assets: assets, home: home)
        await relaunched.resumeIfPossible()
        #expect(relaunched.phase == .review)
        #expect(relaunched.reviewedGroupKeys.contains(keyC))
        #expect(relaunched.visibleGroups.map(\.groupKey) == [keyB, keyA, keyC])
        #expect(relaunched.shuffleSeed == nil)
    }

    @Test func unfinishedFilterKeepsFullyMarkedGroupsUntilFinished() async {
        let assets = pair(id: "a", at: 0) + pair(id: "b", at: 1000)
        let (flow, _, _) = makeFlow(assets: assets)
        await flow.requestAccessThenScan()
        flow.showOnlyUnfinished = true
        flow.handleTileTap("a-a")
        flow.handleTileTap("a-b")
        // All marked but not committed: the group stays in the stream.
        #expect(flow.visibleGroups.count == 2)
        let groupA = try! #require(flow.visibleGroups.first {
            $0.assetIdentifiers.contains("a-a")
        })
        flow.markGroupReviewed(groupA)
        #expect(flow.visibleGroups.count == 1)
        #expect(flow.visibleGroups[0].assetIdentifiers.contains("b-a"))
        flow.unmarkGroupReviewed(groupA.groupKey)
        #expect(flow.visibleGroups.count == 2)
    }
}

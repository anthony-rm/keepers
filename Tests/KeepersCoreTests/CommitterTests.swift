import Foundation
import Testing
@testable import KeepersCore

/// Task 7's contract: commit-time live re-check, fail-closed on every path,
/// deletion log accountability. All through the fake loader — the real
/// PhotoKit path is a thin adapter over the same protocol.

// MARK: - LiveStateChecker

struct LiveStateCheckerTests {
    private func plan(deleting identifiers: [String],
                     overrides: [String: Set<OverrideCode>] = [:]) -> DeletionPlan {
        var items: [String: PlanItem] = [:]
        for identifier in identifiers {
            items[identifier] = PlanItem(identifier: identifier, action: .delete, groupId: "g00001")
        }
        return DeletionPlan(items: items, overrides: overrides)
    }

    @Test func cleanAssetsAreAllowedThrough() async throws {
        let loader = FakeLibrary(liveStates: [
            "a": .verified(LiveFlags()),
            "b": .verified(LiveFlags(isFavorite: false)),
        ])
        let (allowed, failures) = try await LiveStateChecker()
            .check(plan: plan(deleting: ["a", "b"]), using: loader)
        #expect(allowed == ["a", "b"])
        #expect(failures.isEmpty)
    }

    @Test func assetsThatBecameProtectedSinceTheScanBlockTheCommit() async throws {
        let loader = FakeLibrary(liveStates: [
            "a": .verified(LiveFlags()),
            "fav": .verified(LiveFlags(isFavorite: true)),   // favorited after the scan
            "edit": .verified(LiveFlags(hasAdjustments: true)),
        ])
        let (allowed, failures) = try await LiveStateChecker()
            .check(plan: plan(deleting: ["a", "fav", "edit"]), using: loader)
        #expect(allowed == ["a"])
        #expect(failures.count == 2)
        #expect(failures.contains { $0.identifier == "fav" && $0.reason == .favorite })
        #expect(failures.contains { $0.identifier == "edit" && $0.reason == .edited })
    }

    @Test func missingAndUnverifiedAreProtectedNeverPermission() async throws {
        // "missing": fetch answered for it, but it is gone.
        // "ghost": never answered at all — absent from the map.
        let loader = FakeLibrary(liveStates: ["missing": .missing])
        let (allowed, failures) = try await LiveStateChecker()
            .check(plan: plan(deleting: ["missing", "ghost"]), using: loader)
        #expect(allowed.isEmpty)
        #expect(failures.map(\.identifier).sorted() == ["ghost", "missing"])
        #expect(failures.allSatisfy { $0.reason == .missing || $0.reason == .unverified })
        #expect(failures.contains { $0.reason == .unverified })
    }

    @Test func anEmptyAnswerMeansEveryAssetIsUnverified() async throws {
        let loader = FakeLibrary()   // answers nothing
        let (allowed, failures) = try await LiveStateChecker()
            .check(plan: plan(deleting: ["a", "b"]), using: loader)
        #expect(allowed.isEmpty)
        #expect(failures.count == 2)
        #expect(failures.allSatisfy { $0.reason == .unverified })
    }

    @Test func nothingToDeleteIsTriviallyClean() async throws {
        let loader = FakeLibrary()
        let (allowed, failures) = try await LiveStateChecker()
            .check(plan: DeletionPlan(), using: loader)
        #expect(allowed.isEmpty && failures.isEmpty)
    }
}

// MARK: - Committer

struct CommitterTests {
    private func makeScene(
        marked: [String],
        liveStates: [String: LiveState],
        deleteOutcome: DeletionOutcome? = nil
    ) -> (FakeLibrary, DeletionPlan, DeletionLog) {
        let loader = FakeLibrary(
            assets: [], liveStates: liveStates, deleteOutcome: deleteOutcome
        )
        var items: [String: PlanItem] = [:]
        for identifier in marked {
            items[identifier] = PlanItem(identifier: identifier, action: .delete, groupId: "g00001")
        }
        let plan = DeletionPlan(items: items)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-committer-\(UUID().uuidString)", isDirectory: true)
        return (loader, plan, DeletionLog(fileURL: dir.appendingPathComponent("log.json")))
    }

    @Test func validPlanMovesWhatTheLiveCheckAllows() async throws {
        let (loader, plan, log) = makeScene(
            marked: ["a", "b"],
            liveStates: ["a": .verified(LiveFlags()), "b": .verified(LiveFlags())]
        )
        let committer = Committer(loader: loader, log: log)
        let outcome = try await committer.commit(plan: plan)

        #expect(outcome.movedCount == 2)
        #expect(outcome.skipped.isEmpty)
        #expect(outcome.error == nil)
        let j = try JSONEncoder(); _ = j
        let entries = try log.entries()
        #expect(entries.count == 1)
        #expect(entries[0].deleted.sorted() == ["a", "b"])
        #expect(entries[0].skipped.isEmpty)
    }

    @Test func aProtectedNowAssetStopsTheWholeCommit() async throws {
        // The user favorited one of the marked photos *after* the scan: the
        // commit refuses wholesale. No partial delete of the safe ones —
        // that behaviour is the whole point of hard invariant 3.
        let (loader, plan, log) = makeScene(
            marked: ["a", "fav"],
            liveStates: [
                "a": .verified(LiveFlags()),
                "fav": .verified(LiveFlags(isFavorite: true)),
            ]
        )
        let committer = Committer(loader: loader, log: log)

        let outcome = try await committer.commit(plan: plan)

        #expect(outcome.movedCount == 0)
        #expect(outcome.skipped == ["fav": "favorite"])
        #expect(outcome.error != nil)
        let loaderCopy = loader
        let deletes = await loaderCopy.deleteCalls
        #expect(deletes.isEmpty)   // the batch never ran
        let entries = try log.entries()
        #expect(entries.count == 1)
        #expect(entries[0].deleted.isEmpty)
        #expect(entries[0].skipped == ["fav": "favorite"])
    }

    @Test func anUnverifiedAnswerStopsTheCommitToo() async throws {
        let (loader, plan, log) = makeScene(marked: ["a"], liveStates: [:])
        let outcome = try await Committer(loader: loader, log: log).commit(plan: plan)
        #expect(outcome.movedCount == 0)
        #expect(outcome.skipped == ["a": "unverified"])
        #expect(try log.entries()[0].skipped == ["a": "unverified"])
    }

    @Test func invalidOrEmptyPlansNeverReachTheLibrary() async throws {
        let (loader, _, log) = makeScene(marked: [], liveStates: [:])
        let committer = Committer(loader: loader, log: log)

        let empty = try await committer.commit(plan: DeletionPlan())
        #expect(empty.movedCount == 0 && empty.error != nil)

        let blocking = DeletionPlan(
            items: ["a": PlanItem(identifier: "a", action: .delete)],
            violations: [Violation(code: .unknownIdentifier,
                                  message: "nope", identifier: "a")]
        )
        let refused = try await committer.commit(plan: blocking)
        #expect(refused.movedCount == 0)

        let copy = loader
        #expect(await copy.deleteCalls.isEmpty)
    }

    @Test func aFailedBatchReportsEveryAssetNotSome() async throws {
        let (loader, plan, log) = makeScene(
            marked: ["a", "b"],
            liveStates: ["a": .verified(LiveFlags()), "b": .verified(LiveFlags())],
            deleteOutcome: DeletionOutcome.nothingDeleted(["a", "b"], reason: "library busy")
        )
        let outcome = try await Committer(loader: loader, log: log).commit(plan: plan)
        #expect(outcome.movedCount == 0)
        #expect(outcome.skipped.count == 2)
        #expect(try log.entries()[0].deleted.isEmpty)
    }

    @Test func assetsDeletedInThePastAreReportedNotSilentlyDropped() async throws {
        // liveState answered for a only because b vanished between the scan
        // and commit: the outcome must account for b.
        let (loader, plan, log) = makeScene(
            marked: ["a", "b"],
            liveStates: [
                "a": .verified(LiveFlags()),
                "b": .missing,
            ]
        )
        let outcome = try await Committer(loader: loader, log: log).commit(plan: plan)
        #expect(outcome.movedCount == 0)   // b's failure stops the batch
        #expect(outcome.skipped == ["b": "missing"])
    }

    @Test func theOutcomeCardSpeaksInPhrasesNotCodes() throws {
        let entry = DeletionLogEntry(
            deleted: ["a"],
            skipped: ["b": "favorite", "c": "missing", "d": "unverified"]
        )
        let phrases = entry.skippedPhrases
        #expect(phrases["b"] == "marked as a favorite")
        #expect(phrases["c"] == "no longer in your library")
        #expect(phrases["d"] == "could not be checked")
    }

    @Test func logAppendsNeverRewriteHistory() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-log-\(UUID().uuidString)", isDirectory: true)
        let log = DeletionLog(fileURL: dir.appendingPathComponent("log.json"))
        defer { try? FileManager.default.removeItem(at: dir) }

        try log.append(DeletionLogEntry(deleted: ["a"]))
        try log.append(DeletionLogEntry(deleted: ["b"], skipped: ["c": "favorite"]))
        let entries = try log.entries()
        #expect(entries.count == 2)
        #expect(entries[0].deleted == ["a"])
        #expect(entries[1].deleted == ["b"])
    }

    @Test func anEmptyLogDirectoryReadsAsZeroEntries() throws {
        let log = DeletionLog(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("no-such-dir-\(UUID().uuidString)/log.json"))
        #expect(try log.entries().isEmpty)
    }

    @Test func protectOverrideHonorsAnExplicitUnlockAtCommitTime() async throws {
        // The plan builder already gates overrides; the checker re-checks state
        // that changed after the plan was built. An explicit protect override
        // means the user knowingly unlocked this asset, so it may pass.
        let loader = FakeLibrary(liveStates: [
            "fav": .verified(LiveFlags(isFavorite: true)),
        ])
        let plan = DeletionPlan(
            items: ["fav": PlanItem(identifier: "fav", action: .delete, groupId: "g1")],
            overrides: ["fav": [.protect]]
        )
        let (allowed, failures) = try await LiveStateChecker()
            .check(plan: plan, using: loader)
        #expect(allowed == ["fav"])
        #expect(failures.isEmpty)
    }
}

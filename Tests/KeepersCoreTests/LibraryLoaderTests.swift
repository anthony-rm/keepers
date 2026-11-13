import Foundation
import Testing
@testable import KeepersCore

/// In-memory `LibraryLoader`, the Swift analogue of the injectable fakes the
/// Python suite uses (`AppState.scan_job_factory` and friends).
actor FakeLibrary: LibraryLoader {
    var assets: [AssetSnapshot]
    var liveStates: [String: LiveState]
    var deleteOutcome: DeletionOutcome?
    private(set) var deleteCalls: [[String]] = []
    private(set) var liveStateCalls: [[String]] = []

    init(assets: [AssetSnapshot] = [],
         liveStates: [String: LiveState] = [:],
         deleteOutcome: DeletionOutcome? = nil) {
        self.assets = assets
        self.liveStates = liveStates
        self.deleteOutcome = deleteOutcome
    }

    func loadAll() async throws -> [AssetSnapshot] { assets }

    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        liveStateCalls.append(identifiers)
        // Answering for a subset is legal and must stay safe for the rest.
        return liveStates.filter { identifiers.contains($0.key) }
    }

    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        deleteCalls.append(identifiers)
        return deleteOutcome ?? DeletionOutcome(deleted: identifiers)
    }
}

struct FakeLibraryTests {
    @Test func loaderReturnsTheAssetsItWasGiven() async throws {
        let loader = FakeLibrary(assets: [photo("a"), photo("b", at: 1)])
        let loaded = try await loader.loadAll()
        #expect(loaded.map(\.localIdentifier) == ["a", "b"])
    }

    @Test func missingLiveStateIsSimplyAbsentFromTheMap() async throws {
        let loader = FakeLibrary(liveStates: [
            "a": .verified(LiveFlags(isFavorite: true)),
            "b": .missing,
        ])
        let states = try await loader.liveState(for: ["a", "b", "never-seen"])
        #expect(states["a"]?.isProtected == true)
        #expect(states["b"]?.protectionReason == .missing)
        #expect(states["never-seen"] == nil)
    }

    @Test func deleteReportsWhatMoved() async throws {
        let loader = FakeLibrary()
        let outcome = try await loader.delete(["a", "b"])
        #expect(outcome.deleted == ["a", "b"])
        #expect(outcome.failed.isEmpty)
    }
}

struct LiveStateTests {
    @Test func unverifiedAndMissingAreProtected() {
        #expect(LiveState.unverified.isProtected)
        #expect(LiveState.unverified.protectionReason == .unverified)
        #expect(LiveState.missing.isProtected)
        #expect(LiveState.missing.protectionReason == .missing)
        #expect(!LiveState.unverified.isVerified)
    }

    @Test func verifiedFlagsFollowThePlanPrecedence() {
        let clean = LiveState.verified(LiveFlags())
        #expect(clean.isVerified)
        #expect(!clean.isProtected)
        #expect(clean.protectionReason == nil)

        #expect(LiveState.verified(LiveFlags(isFavorite: true)).protectionReason == .favorite)
        #expect(LiveState.verified(LiveFlags(hasAdjustments: true)).protectionReason == .edited)
        #expect(LiveState.verified(LiveFlags(isHidden: true)).protectionReason == .hidden)
        // favorite outranks edited outranks hidden, matching plan.py's cascade
        let all = LiveState.verified(LiveFlags(isFavorite: true, isHidden: true, hasAdjustments: true))
        #expect(all.protectionReason == .favorite)
    }

    @Test func batchFailureMarksEveryIdentifier() {
        let outcome = DeletionOutcome.nothingDeleted(["a", "b"], reason: "library busy")
        #expect(outcome.deleted.isEmpty)
        #expect(Set(outcome.failed.keys) == ["a", "b"])
        #expect(outcome.failed["a"] == "library busy")
    }
}

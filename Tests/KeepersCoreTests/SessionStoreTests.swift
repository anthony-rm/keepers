import Foundation
import Testing
@testable import KeepersCore

/// Session fingerprint and store contract: round-trip, stale detection, never
/// apply onto a different analysis.

private func tempStore() throws -> (SessionStore, URL) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-session-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (SessionStore(fileURL: dir.appendingPathComponent("session.json")), dir)
}

private func sampleAnalysis() -> (GroupingSettings, [Group], [String]) {
    let assets = [photo("a", at: 0), photo("b", at: 3), photo("solo", at: 999)]
    let result = groupAssets(assets)
    return (result.settings, result.groups, assets.map(\.localIdentifier))
}

struct SessionFingerprintTests {
    @Test func identicalAnalysisGivesIdenticalFingerprint() {
        let (settings, groups, assets) = sampleAnalysis()
        let first = SessionFingerprint(settings: settings, groups: groups, assetIdentifiers: assets)
        let second = SessionFingerprint(settings: settings, groups: groups, assetIdentifiers: assets)
        #expect(first == second)
        #expect(first.value.count == 64)   // SHA-256 hex
    }

    @Test func addingAPhotoChangesTheFingerprint() {
        let (settings, groups, assets) = sampleAnalysis()
        let base = SessionFingerprint(settings: settings, groups: groups, assetIdentifiers: assets)
        let grown = SessionFingerprint(settings: settings, groups: groups,
                                       assetIdentifiers: assets + ["new-photo"])
        #expect(base != grown)
    }

    @Test func changingSettingsChangesTheFingerprint() {
        let (_, groups, assets) = sampleAnalysis()
        let normal = SessionFingerprint(settings: .init(tightSeconds: 10, looseSeconds: 60),
                                        groups: groups, assetIdentifiers: assets)
        let wider = SessionFingerprint(settings: .init(tightSeconds: 30, looseSeconds: 240),
                                       groups: groups, assetIdentifiers: assets)
        #expect(normal != wider)
    }

    @Test func membershipOrderDoesNotAffectTheFingerprint() {
        let settings = GroupingSettings()
        let g1 = Group(groupId: "g00001", groupKey: "k1", kind: .tight, confidence: .high,
                       assetIdentifiers: ["a", "b"], start: fixtureBase, end: fixtureBase,
                       signals: GroupSignals())
        let g1Reversed = Group(groupId: "g00009", groupKey: "k1", kind: .tight,
                               confidence: .high, assetIdentifiers: ["b", "a"],
                               start: fixtureBase, end: fixtureBase, signals: GroupSignals())
        let first = SessionFingerprint(settings: settings, groups: [g1], assetIdentifiers: ["a", "b"])
        let second = SessionFingerprint(settings: settings, groups: [g1Reversed],
                                        assetIdentifiers: ["b", "a"])
        #expect(first == second)
    }
}

struct SessionStoreTests {
    @Test func roundTripPreservesDecisions() throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = SessionState(
            fingerprint: "abc123",
            sensitivity: "wider",
            selections: [
                SavedSelection(identifier: "a", action: .delete, overrides: [.protect],
                               reason: "superseded"),
                SavedSelection(identifier: "b", action: .keep),
            ],
            reviewedGroupKeys: ["k1", "k2"],
            finishedGroupKeys: ["k2"]
        )
        try store.save(state)
        let restored = try store.load()

        #expect(restored.fingerprint == "abc123")
        #expect(restored.sensitivity == "wider")
        #expect(restored.selections.count == 2)
        #expect(restored.selections[0].action == .delete)
        #expect(restored.selections[0].overrides == [.protect])
        #expect(restored.selections[0].reason == "superseded")
        #expect(restored.reviewedGroupKeys == ["k1", "k2"])
        #expect(restored.finishedGroupKeys == ["k2"])
        #expect(restored.version == SessionState.currentVersion)
    }

    @Test func saveLeavesNoTemporaryFileBehind() throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try store.save(SessionState(fingerprint: "x"))
        let leftovers = try FileManager.default
            .contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }

    @Test func missingFileIsAnErrorNotAnEmptySession() throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: SessionStoreError.self) { _ = try store.load() }
    }

    @Test func junkFileIsRejected() throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("not json".utf8).write(to: store.fileURL)
        #expect(throws: SessionStoreError.self) { _ = try store.load() }
    }

    @Test func futureVersionIsRejectedRatherThanMisread() throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try store.save(SessionState(version: 99, fingerprint: "x"))
        do {
            _ = try store.load()
            Issue.record("expected wrongVersion")
        } catch let error as SessionStoreError {
            if case .wrongVersion(_, let found) = error {
                #expect(found == 99)
            } else {
                Issue.record("expected wrongVersion, got \(error)")
            }
        }
    }

    @Test func freshnessIsFreshOnlyOnAnIdenticalAnalysis() throws {
        let (settings, groups, assets) = sampleAnalysis()
        let current = SessionFingerprint(settings: settings, groups: groups, assetIdentifiers: assets)
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let matching = SessionState(fingerprint: current.value)
        #expect(store.freshness(of: matching, against: current) == .fresh)

        let fromAnotherScan = SessionState(fingerprint: "deadbeef")
        guard case .stale(let saved, let now) = store.freshness(of: fromAnotherScan, against: current) else {
            Issue.record("expected stale")
            return
        }
        #expect(saved == "deadbeef")
        #expect(now == current.value)
    }

    @Test func decisionsAreNotAppliedWhenTheLibraryChanged() throws {
        // The load-path contract: a stale session is *reported*, and the caller
        // decides. Nothing in the store auto-applies selections.
        let (settings, groups, assets) = sampleAnalysis()
        let current = SessionFingerprint(settings: settings, groups: groups, assetIdentifiers: assets)
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        try store.save(SessionState(
            fingerprint: "some-other-library",
            selections: [SavedSelection(identifier: "ghost", action: .delete)]
        ))
        let restored = try store.load()
        guard case .stale = store.freshness(of: restored, against: current) else {
            Issue.record("a different library must read as stale")
            return
        }
        // And if the caller ignores it, buildPlan rejects the unknown identifier
        // rather than deleting something it never saw.
        let plan = buildPlan(groups: groups,
                             assetsByIdentifier: Dictionary(uniqueKeysWithValues:
                                assets.map { ($0, AssetSnapshot(localIdentifier: $0)) }),
                             selections: Dictionary(uniqueKeysWithValues:
                                restored.selections.map { ($0.identifier, $0.action) }))
        #expect(!plan.ok)
        #expect(plan.violationsByCode.contains(.unknownIdentifier))
    }

    @Test func defaultStoreHonoursTheDataDirectoryOverride() {
        let store = SessionStore.defaultStore(environment: ["KEEPERS_DATA_DIR": "/tmp/keepers-test"])
        #expect(store.fileURL.path == "/tmp/keepers-test/session.json")
    }

    @Test func roundTripCarriesTheChangeToken() throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try store.save(SessionState(fingerprint: "abc", libraryChangeToken: "tok3n=="))
        let restored = try store.load()
        #expect(restored.libraryChangeToken == "tok3n==")
    }

    @Test func aSessionWithoutATokenDecodesAsNilNotAnError() throws {
        // A v1 session (pre-token) is unreadable-as-v2 by the version gate, but
        // the decode itself must tolerate the field's absence for anything
        // that reads v1 files directly.
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let v1 = """
        {"fingerprint":"x","reviewedGroupKeys":[],"savedAt":"2026-01-01T00:00:00Z",
         "selections":[],"sensitivity":"normal","version":1}
        """
        try Data(v1.utf8).write(to: store.fileURL)
        do {
            _ = try store.load()
            Issue.record("v1 must be rejected by the version gate")
        } catch let error as SessionStoreError {
            if case .wrongVersion(_, let found) = error {
                #expect(found == 1)
            } else {
                Issue.record("expected wrongVersion, got \(error)")
            }
        }
    }
}

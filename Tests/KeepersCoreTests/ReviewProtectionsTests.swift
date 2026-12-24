import Foundation
import Testing
@testable import KeepersCore

/// Leave Alone protections: quiet date periods, album rules, plan blocking,
/// live commit re-check, and hiding groups from review.

private struct ProtectionAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct ProtectionTokens: LibraryChangeTokens {
    func captureToken() -> String? { "protection-token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private struct ProtectionAlbums: AlbumListing {
    var list: [PhotoAlbum]
    var members: [String: Set<String>]
    func albums() async -> [PhotoAlbum] { list }
    func assetIdentifiers(in albumID: String) async -> Set<String> { members[albumID] ?? [] }
}

private final class ProtectionLibrary: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        var states: [String: LiveState] = [:]
        for asset in assets where identifiers.contains(asset.localIdentifier) {
            states[asset.localIdentifier] = .verified(LiveFlags(
                creationDate: asset.creationDate, albumIDs: []
            ))
        }
        return states
    }
    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        DeletionOutcome(deleted: identifiers)
    }
}

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

@MainActor
private func makeProtectionFlow(
    assets: [AssetSnapshot],
    albums: ProtectionAlbums = ProtectionAlbums(list: [], members: [:]),
    preferredProtections: ReviewProtections = .none,
    home: (store: SessionStore, log: DeletionLog)? = nil
) -> KeepersFlow {
    let store: SessionStore
    let log: DeletionLog
    if let home {
        store = home.store
        log = home.log
    } else {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-protections-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
    let loader = ProtectionLibrary(assets: assets)
    return KeepersFlow(
        access: ProtectionAccess(), tokens: ProtectionTokens(), loader: loader,
        store: store,
        preferredProtections: preferredProtections,
        historyLog: log,
        albumLister: albums,
        ruleCalendar: utcCalendar(),
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: log, sensitivity: sensitivity)
        }
    )
}

private func quietDay(_ offsetSeconds: Double) -> ReviewProtections {
    ReviewProtections(quietPeriods: [
        QuietPeriod(start: fixtureDate(offsetSeconds),
                    end: fixtureDate(offsetSeconds + 3600))
    ])
}

struct ReviewProtectionsTests {

    @Test func quietPeriodCoversWholeLocalDaysInclusively() {
        let calendar = utcCalendar()
        let epoch = Date(timeIntervalSince1970: 0)
        let period = QuietPeriod(start: epoch, end: epoch)
        #expect(period.contains(epoch, calendar: calendar))
        #expect(period.contains(epoch.addingTimeInterval(23 * 3600), calendar: calendar))
        #expect(!period.contains(epoch.addingTimeInterval(24 * 3600), calendar: calendar))
        #expect(!period.contains(epoch.addingTimeInterval(-1), calendar: calendar))

        var shifted = calendar
        shifted.timeZone = TimeZone(secondsFromGMT: 12 * 3600)!
        #expect(!period.contains(epoch.addingTimeInterval(23 * 3600), calendar: shifted),
                "day boundaries follow the injected calendar")
    }

    @Test func albumRulesAndUnknownValuesFailClosed() {
        let none = ReviewProtections()
        #expect(!none.isProtected(creationDate: fixtureDate(0), albumIDs: nil))

        let named = ReviewProtections(protectedAlbumIDs: ["weekend"])
        #expect(named.isProtectedByAlbums(["weekend"]))
        #expect(!named.isProtectedByAlbums(["other"]))
        #expect(named.isProtectedByAlbums(nil))

        let any = ReviewProtections(protectPhotosInAnyAlbum: true)
        #expect(any.isProtectedByAlbums(["anything"]))
        #expect(!any.isProtectedByAlbums([]))
        #expect(any.isProtectedByAlbums(nil))

        let quiet = quietDay(0)
        #expect(quiet.isProtectedByQuietPeriod(fixtureDate(3600)))
        #expect(quiet.isProtectedByQuietPeriod(nil), "no date cannot be proven outside")
    }

    @Test func protectionsSurviveCodableRoundTrip() throws {
        let protections = ReviewProtections(
            protectPhotosInAnyAlbum: true,
            protectedAlbumIDs: ["a", "b"],
            quietPeriods: [QuietPeriod(start: fixtureDate(0), end: fixtureDate(86_400))]
        )
        let data = try JSONEncoder().encode(protections)
        let decoded = try JSONDecoder().decode(ReviewProtections.self, from: data)
        #expect(decoded == protections)
        #expect(decoded.isActive)
    }

    @Test func planBlocksRuleProtectedMarksAndOverridesCannotUnlockThem() {
        let assets = ["a": AssetSnapshot(localIdentifier: "a"),
                      "b": AssetSnapshot(localIdentifier: "b")]
        let groups = [Group(groupId: "g1", groupKey: "g1", kind: .tight,
                            confidence: .medium, assetIdentifiers: ["a", "b"],
                            start: nil, end: nil, signals: GroupSignals())]
        let plan = buildPlan(
            groups: groups, assetsByIdentifier: assets,
            selections: ["a": .delete],
            overrides: ["a": [.protect]],
            protectedIdentifiers: ["a"]
        )
        #expect(!plan.ok)
        #expect(plan.items["a"]?.action == .keep)
        #expect(plan.violations.contains { $0.code == .deleteProtectedByRule && $0.identifier == "a" })
        #expect(plan.violations.contains { $0.code == .deleteProtectedByRule } )
        #expect(plan.deleteIdentifiers.isEmpty)
    }

    @Test func commitRecheckBlocksTheWholeBatchWhenARuleCoversAMarkedPhoto() async throws {
        let loader = FakeLibrary(liveStates: [
            "a": .verified(LiveFlags(creationDate: fixtureDate(0), albumIDs: [])),
            "b": .verified(LiveFlags(creationDate: fixtureDate(86_400), albumIDs: [])),
        ])
        let plan = DeletionPlan(items: [
            "a": PlanItem(identifier: "a", action: .delete, groupId: "g1"),
            "b": PlanItem(identifier: "b", action: .delete, groupId: "g1"),
        ])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-rule-commit-\(UUID().uuidString)", isDirectory: true)
        let log = DeletionLog(fileURL: directory.appendingPathComponent("log.json"))
        var committer = Committer(loader: loader, log: log)
        committer.protections = quietDay(0)
        committer.ruleCalendar = utcCalendar()

        let outcome = try await committer.commit(plan: plan)
        #expect(outcome.movedCount == 0)
        #expect(outcome.skipped == ["a": "rule"])
        #expect(outcome.error != nil)
        let deletes = await loader.deleteCalls
        #expect(deletes.isEmpty)
        #expect(try log.entries()[0].skipped == ["a": "rule"])
    }

    @Test func commitRecheckFailsClosedWhenAnAlbumRuleNeedsLiveMembership() async throws {
        let loader = FakeLibrary(liveStates: [
            "a": .verified(LiveFlags(creationDate: fixtureDate(0), albumIDs: nil)),
        ])
        let plan = DeletionPlan(items: [
            "a": PlanItem(identifier: "a", action: .delete, groupId: "g1"),
        ])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-rule-unknown-\(UUID().uuidString)", isDirectory: true)
        let log = DeletionLog(fileURL: directory.appendingPathComponent("log.json"))
        var committer = Committer(loader: loader, log: log)
        committer.protections = ReviewProtections(protectedAlbumIDs: ["weekend"])

        let outcome = try await committer.commit(plan: plan)
        #expect(outcome.movedCount == 0)
        #expect(outcome.skipped == ["a": "rule"])
    }

    @MainActor
    @Test func quietPeriodHidesGroupClearsItsMarksAndUnhideRestoresIt() async {
        let assets = [photo("a-a", at: 0), photo("a-b", at: 3),
                      photo("b-a", at: 86_400), photo("b-b", at: 86_403)]
        let flow = makeProtectionFlow(assets: assets)
        await flow.requestAccessThenScan()
        #expect(flow.visibleGroups.count == 2)
        flow.handleTileTap("a-a")
        #expect(flow.isMarked("a-a"))

        await flow.setProtections(quietDay(0))
        #expect(flow.visibleGroups.count == 1)
        #expect(flow.visibleGroups[0].assetIdentifiers.contains("b-a"))
        #expect(!flow.isMarked("a-a"))
        #expect(!flow.hasMarkedPhotos)
        #expect(flow.groups.count == 2)
        #expect(flow.ruleProtectedIdentifiers == ["a-a", "a-b"])
        #expect(flow.moveSummary.leftAloneGroups == 1)
        #expect(flow.hasCustomParameters)

        await flow.setProtections(.none)
        #expect(flow.visibleGroups.count == 2)
        #expect(flow.ruleProtectedIdentifiers.isEmpty)
        #expect(!flow.hasCustomParameters)
    }

    @MainActor
    @Test func albumRuleHidesAnyGroupTouchingTheSelectedAlbum() async {
        let assets = [photo("a-a", at: 0), photo("a-b", at: 3),
                      photo("b-a", at: 86_400), photo("b-b", at: 86_403)]
        let albums = ProtectionAlbums(
            list: [PhotoAlbum(id: "weekend", title: "Weekend"),
                   PhotoAlbum(id: "other", title: "Other")],
            members: ["weekend": ["b-a"], "other": []]
        )
        let flow = makeProtectionFlow(assets: assets, albums: albums)
        await flow.requestAccessThenScan()
        flow.handleTileTap("b-a")
        #expect(flow.isMarked("b-a"))

        await flow.setProtections(ReviewProtections(protectedAlbumIDs: ["weekend"]))
        #expect(flow.visibleGroups.map(\.assetIdentifiers).flatMap { $0 } == ["a-a", "a-b"])
        #expect(!flow.isMarked("b-a"))
        #expect(flow.ruleProtectedIdentifiers == ["b-a"])

        await flow.setProtections(ReviewProtections(protectPhotosInAnyAlbum: true))
        #expect(flow.visibleGroups.map(\.assetIdentifiers).flatMap { $0 } == ["a-a", "a-b"])
    }

    @MainActor
    @Test func restoreSkipsMarksThatAreNowInHiddenGroups() async {
        let assets = [photo("a-a", at: 0), photo("a-b", at: 3),
                      photo("b-a", at: 86_400), photo("b-b", at: 86_403)]
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-protections-restore-\(UUID().uuidString)",
                                    isDirectory: true)
        let home = (
            store: SessionStore(fileURL: directory.appendingPathComponent("session.json")),
            log: DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
        )
        let first = makeProtectionFlow(assets: assets, home: home)
        await first.requestAccessThenScan()
        first.handleTileTap("a-a")
        #expect(first.isMarked("a-a"))

        let second = makeProtectionFlow(assets: assets,
                                        preferredProtections: quietDay(0),
                                        home: home)
        await second.requestAccessThenScan()
        #expect(second.visibleGroups.count == 1)
        #expect(!second.isMarked("a-a"))
        #expect(!second.hasMarkedPhotos)
    }

    @MainActor
    @Test func resetParametersClearsLeaveAloneRules() async {
        let assets = [photo("a-a", at: 0), photo("a-b", at: 3)]
        let flow = makeProtectionFlow(assets: assets)
        await flow.requestAccessThenScan()
        await flow.setProtections(quietDay(86_400))
        #expect(flow.protections.isActive)
        #expect(flow.hasCustomParameters)
        await flow.resetParameters()
        #expect(!flow.protections.isActive)
        #expect(flow.ruleProtectedIdentifiers.isEmpty)
        #expect(!flow.hasCustomParameters)
    }
}

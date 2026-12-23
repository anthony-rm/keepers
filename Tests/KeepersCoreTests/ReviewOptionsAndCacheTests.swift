import Foundation
import Testing
@testable import KeepersCore

/// Order menu, group bulk actions, two-step protected unlock, persisted review
/// options/focus, the grouping cache and the external-change observer.

private struct FakeAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private final class SwitchableTokens: LibraryChangeTokens, @unchecked Sendable {
    private let lock = NSLock()
    private var tokenValue: String? = "token-1"
    private var unchanged = true

    func setUnchanged(_ value: Bool) {
        lock.lock(); unchanged = value; lock.unlock()
    }

    /// Simulates a real library change: the current token moves on, so any
    /// older token no longer proves unchanged.
    func advanceTo(_ token: String) {
        lock.lock(); tokenValue = token; lock.unlock()
    }

    func captureToken() -> String? {
        lock.lock(); defer { lock.unlock() }
        return tokenValue
    }

    func isUnchanged(since token: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard unchanged, let token, let current = tokenValue else { return false }
        return token == current
    }
}

private final class CountingLoader: LibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private let assets: [AssetSnapshot]
    private var count = 0

    init(assets: [AssetSnapshot]) { self.assets = assets }

    var loadAllCount: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    func loadAll() async throws -> [AssetSnapshot] {
        lock.lock(); count += 1; lock.unlock()
        return assets
    }

    func liveState(for identifiers: [String]) async throws -> [String: LiveState] { [:] }
    func delete(_ identifiers: [String]) async throws -> DeletionOutcome { DeletionOutcome() }
}

@MainActor
private final class TestHome {
    let store: SessionStore
    let cache: GroupingCacheStore
    let log: DeletionLog

    init() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-options-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        cache = GroupingCacheStore(fileURL: directory.appendingPathComponent("GroupingCache.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

@MainActor
private func makeFlow(
    assets: [AssetSnapshot],
    home: TestHome,
    loader: CountingLoader? = nil,
    tokens: SwitchableTokens = SwitchableTokens(),
    cache: GroupingCacheStore? = nil,
    preferredSensitivity: GroupingSettings.Sensitivity = .normal,
    preferredScreenshots: Bool = false,
    preferredLookalikes: Bool = false,
    preferredOnlyUnfinished: Bool = false,
    preferredFocusedIdentifier: String? = nil,
    changeObserver: LibraryChangeObserving? = nil
) -> KeepersFlow {
    let library = loader ?? CountingLoader(assets: assets)
    return KeepersFlow(
        access: FakeAccess(),
        tokens: tokens,
        loader: library,
        store: home.store,
        prefilter: nil,
        preferredSensitivity: preferredSensitivity,
        preferredScreenshots: preferredScreenshots,
        preferredLookalikes: preferredLookalikes,
        preferredOnlyUnfinished: preferredOnlyUnfinished,
        preferredFocusedIdentifier: preferredFocusedIdentifier,
        cache: cache,
        changeObserver: changeObserver,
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
struct ReviewOptionsAndCacheTests {

    // MARK: - Order menu

    @Test func orderMenuOrdersByAgeAndSizeAndShuffles() async {
        let home = TestHome()
        // Group sizes: a = 2, b = 3, c = 2.
        let assets = pair(id: "a", at: 0)
            + [photo("b-a", at: 1000), photo("b-b", at: 1003), photo("b-c", at: 1006)]
            + pair(id: "c", at: 2000)
        let flow = makeFlow(assets: assets, home: home)
        await flow.requestAccessThenScan()
        let keyA = flow.groups.first { $0.assetIdentifiers.contains("a-a") }!.groupKey
        let keyB = flow.groups.first { $0.assetIdentifiers.contains("b-a") }!.groupKey
        let keyC = flow.groups.first { $0.assetIdentifiers.contains("c-a") }!.groupKey

        #expect(flow.groupOrder == .newest)
        #expect(flow.visibleGroups.map(\.groupKey) == [keyC, keyB, keyA])

        flow.setGroupOrder(.oldest)
        #expect(flow.groupOrder == .oldest)
        #expect(flow.visibleGroups.map(\.groupKey) == [keyA, keyB, keyC])
        #expect(flow.announcement?.text == "Oldest first")

        flow.setGroupOrder(.largest)
        #expect(flow.visibleGroups.map(\.groupKey) == [keyB, keyA, keyC])
        #expect(flow.announcement?.text == "Largest groups first")

        flow.setGroupOrder(.shuffled)
        #expect(flow.groupOrder == .shuffled)
        #expect(flow.shuffleSeed != nil)
        #expect(flow.announcement?.text == "Group order shuffled")

        flow.setGroupOrder(.newest)
        #expect(flow.shuffleSeed == nil)
        #expect(flow.visibleGroups.map(\.groupKey) == [keyC, keyB, keyA])
        #expect(flow.announcement?.text == "Newest first")
    }

    // MARK: - Group bulk actions

    @Test func markAllSkipsProtectedAndClearMarksBothUndo() async {
        let home = TestHome()
        let assets = [
            photo("a", at: 0),
            photo("b", at: 3),
            photo("fav", at: 6) { $0.isFavorite = true },
        ]
        let flow = makeFlow(assets: assets, home: home)
        await flow.requestAccessThenScan()
        let group = flow.visibleGroups[0]

        flow.markAll(in: group)
        #expect(flow.isMarked("a"))
        #expect(flow.isMarked("b"))
        #expect(!flow.isMarked("fav"))
        #expect(!flow.hasAnyUnlock("fav"))
        #expect(flow.announcement?.text.contains("protected") == true)
        #expect(flow.undoActionTitle == "Mark All in Group")

        flow.undoLast()
        #expect(!flow.isMarked("a"))
        #expect(!flow.isMarked("b"))
        flow.redo()
        #expect(flow.isMarked("a"))
        #expect(flow.isMarked("b"))

        flow.clearMarks(in: group)
        #expect(!flow.isMarked("a"))
        #expect(!flow.isMarked("b"))
        #expect(flow.announcement?.text == "Marks cleared in this group")
        #expect(flow.undoActionTitle == "Clear Marks in Group")

        flow.undoLast()
        #expect(flow.isMarked("a"))
        #expect(flow.isMarked("b"))
    }

    // MARK: - Protected two-step prompt

    @Test func protectedPromptIsClearedByAnotherAction() async {
        let home = TestHome()
        let assets = [
            photo("fav", at: 0) { $0.isFavorite = true },
            photo("b", at: 3),
        ]
        let flow = makeFlow(assets: assets, home: home)
        await flow.requestAccessThenScan()

        flow.toggleMark("fav")
        #expect(flow.pendingUnlockIdentifier == "fav")
        #expect(!flow.isMarked("fav"))

        flow.toggleMark("b")
        #expect(flow.pendingUnlockIdentifier == nil)
        #expect(flow.isMarked("b"))

        // The prompt must be asked again; the next tap is not a confirmation.
        flow.toggleMark("fav")
        #expect(flow.pendingUnlockIdentifier == "fav")
        #expect(!flow.isMarked("fav"))
        #expect(!flow.hasAnyUnlock("fav"))
    }

    // MARK: - Persisted review options and focus

    @Test func preferredReviewOptionsAndFocusAreAppliedAtInitAndAfterScan() async {
        let home = TestHome()
        let flow = makeFlow(
            assets: threeGroups(), home: home,
            preferredScreenshots: true,
            preferredLookalikes: true,
            preferredOnlyUnfinished: true,
            preferredFocusedIdentifier: "b-b"
        )
        #expect(flow.screenshotsEnabled)
        #expect(flow.lookalikesEnabled)
        #expect(flow.showOnlyUnfinished)

        await flow.resumeIfPossible()
        #expect(flow.phase == .review)
        #expect(flow.focusedIdentifier == "b-b")
        #expect(flow.scrollRequest?.target == .item("b-b"))
    }

    @Test func missingPreferredFocusIsIgnoredCleanly() async {
        let home = TestHome()
        let flow = makeFlow(assets: threeGroups(), home: home,
                            preferredFocusedIdentifier: "gone")
        await flow.resumeIfPossible()
        #expect(flow.phase == .review)
        #expect(flow.focusedIdentifier == nil)
        #expect(flow.scrollRequest == nil)
    }

    // MARK: - Grouping cache

    @Test func cacheReopensReviewWithoutEnumeratingUntilRefresh() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(loader.loadAllCount == 1)
        #expect((try? home.cache.load())?.libraryChangeToken == "token-1")
        first.toggleMark("a-a")
        first.closeLibrary()

        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 1, "cache hit must not re-enumerate")
        #expect(second.phase == .review)
        #expect(second.groups.count == 3)
        #expect(second.isMarked("a-a"), "restored decisions come from the session")

        await second.refreshScan()
        #expect(loader.loadAllCount == 2, "Refresh always re-enumerates")
        #expect(second.phase == .review)
    }

    @Test func cacheIsIgnoredWhenTokenOrSettingsDiffer() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(loader.loadAllCount == 1)

        // Token changed: cache is not trusted, a fresh enumeration runs.
        tokens.setUnchanged(false)
        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 2)
        #expect(second.phase == .review)

        // Settings differ from the cached run: cache miss.
        tokens.setUnchanged(true)
        let third = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache,
                             preferredSensitivity: .wider)
        await third.resumeIfPossible()
        #expect(loader.loadAllCount == 3)
        #expect(third.sensitivity == .wider)
    }

    // MARK: - Trackpad gestures (Core helpers)

    @Test func pinchScalesTilesAlongTheZoomLadder() async {
        let home = TestHome()
        let flow = makeFlow(assets: threeGroups(), home: home)
        await flow.requestAccessThenScan()
        #expect(flow.tilePointSize == 132)

        #expect(!flow.pinchTileSize(magnification: 1.0))
        #expect(flow.pinchTileSize(magnification: 1.4))
        #expect(flow.tilePointSize == 168)
        #expect(!flow.pinchTileSize(magnification: 1.41), "same snapped step")
        #expect(flow.pinchTileSize(magnification: 2.0))
        #expect(flow.tilePointSize == 264)
        #expect(!flow.pinchTileSize(magnification: 4.0), "clamped at the top step")

        flow.endTilePinch()
        #expect(flow.pinchTileSize(magnification: 0.5))
        #expect(flow.tilePointSize == 132)
        flow.endTilePinch()
        #expect(flow.pinchTileSize(magnification: 0.1))
        #expect(flow.tilePointSize == 96, "clamped at the bottom step")
    }

    @Test func swipeStepsBetweenGroupsAndFocusesEdgeTiles() async {
        let home = TestHome()
        let flow = makeFlow(assets: threeGroups(), home: home)
        await flow.requestAccessThenScan()
        let ordered = flow.visibleGroups
        let firstKey = ordered[0].groupKey
        let secondKey = ordered[1].groupKey

        flow.focusNextGroup()
        #expect(flow.focusedGroupKey == firstKey)
        #expect(flow.focusedIdentifier == ordered[0].assetIdentifiers.first)
        #expect(flow.scrollRequest?.target == .group(firstKey))

        flow.focusNextGroup()
        #expect(flow.focusedGroupKey == secondKey)
        flow.focusPreviousGroup()
        #expect(flow.focusedGroupKey == firstKey)
        #expect(flow.focusedIdentifier == ordered[0].assetIdentifiers.first)
        flow.focusPreviousGroup()
        #expect(flow.focusedGroupKey == firstKey, "clamped at the first group")

        let secondHome = TestHome()
        let fresh = makeFlow(assets: threeGroups(), home: secondHome)
        await fresh.requestAccessThenScan()
        let freshOrdered = fresh.visibleGroups
        fresh.focusPreviousGroup()
        #expect(fresh.focusedGroupKey == freshOrdered.last?.groupKey,
                "swiping back from no focus lands on the last group")
        #expect(fresh.focusedIdentifier == freshOrdered.last?.assetIdentifiers.first)
    }

    // MARK: - External library change

    @Test func externalChangeRaisesBannerAndDismissClearsIt() async {
        let home = TestHome()
        let tokens = SwitchableTokens()
        let flow = makeFlow(assets: threeGroups(), home: home, tokens: tokens, cache: home.cache)
        await flow.resumeIfPossible()
        #expect(!flow.externalLibraryChangeDetected)

        // A notification while the library is still the state the review was
        // built from (an echo of our own commit, a coalesced update) is not a
        // warning.
        flow.handleLibraryChangeNotification()
        #expect(!flow.externalLibraryChangeDetected)

        // Once the library really moved past the loaded token, the bar shows.
        tokens.advanceTo("token-2")
        flow.handleLibraryChangeNotification()
        #expect(flow.externalLibraryChangeDetected)
        #expect(flow.announcement?.text == "Your library changed")

        flow.dismissExternalLibraryChange()
        #expect(!flow.externalLibraryChangeDetected)
    }

    @Test func externalChangeBeforeReviewIsIgnored() async {
        let home = TestHome()
        let flow = makeFlow(assets: threeGroups(), home: home)
        flow.handleLibraryChangeNotification()
        #expect(!flow.externalLibraryChangeDetected)
        #expect(flow.announcement == nil)
    }
}

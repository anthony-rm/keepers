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
    private var change = LibraryChangeSinceToken.none
    private var reportTokenValue: String?

    func setUnchanged(_ value: Bool) {
        lock.lock(); unchanged = value; lock.unlock()
    }

    func setChange(_ kind: LibraryChangeSinceToken, reportToken: String? = nil) {
        lock.lock(); change = kind; reportTokenValue = reportToken; lock.unlock()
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

    func changes(since token: String?) -> LibraryChangeSinceToken {
        lock.lock(); defer { lock.unlock() }
        guard unchanged, let token, let current = tokenValue, token == current else {
            return .unknown
        }
        return change
    }

    func changeReport(since token: String?) -> LibraryChangeReport {
        lock.lock(); defer { lock.unlock() }
        guard unchanged, let token, let current = tokenValue, token == current else {
            return LibraryChangeReport(kind: .unknown)
        }
        return LibraryChangeReport(kind: change, token: reportTokenValue)
    }
}

private final class CountingLoader: LibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var assets: [AssetSnapshot]
    private var count = 0
    /// Fresh snapshots served for `snapshots(for:)`; empty means "cannot read".
    var snapshotProvider: (([String]) -> [AssetSnapshot])?

    init(assets: [AssetSnapshot]) { self.assets = assets }

    var loadAllCount: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    func replaceAssets(with newAssets: [AssetSnapshot]) {
        lock.lock(); assets = newAssets; lock.unlock()
    }

    func loadAll() async throws -> [AssetSnapshot] {
        lock.lock(); count += 1; let snapshot = assets; lock.unlock()
        return snapshot
    }

    func snapshots(for identifiers: [String]) async throws -> [AssetSnapshot] {
        snapshotProvider?(identifiers) ?? []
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

    /// Photos advances its change token for its own bookkeeping rows (iCloud
    /// resource updates every few seconds); that must not force a rescan.
    @Test func nonAssetHistoryChurnStillHitsTheGroupingCache() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(loader.loadAllCount == 1)

        tokens.setChange(.nonAsset)
        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 1, "Photos' own rows must not force a rescan")
        #expect(second.phase == .review)
        #expect(second.groups.count == 3)
    }

    /// An in-place asset update whose grouping fields are unchanged keeps the
    /// cache; changed protection flags are merged into the cached snapshots.
    @Test func groupingNeutralAssetUpdateKeepsCacheAndRefreshesFlags() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(loader.loadAllCount == 1)

        var favorited = photo("a-a", at: 0)
        favorited.isFavorite = true
        loader.snapshotProvider = { _ in [favorited] }
        tokens.setChange(.assetUpdates(["a-a"]))

        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 1, "same grouping fields must keep the cache")
        #expect(second.assetsByIdentifier["a-a"]?.isFavorite == true,
                "the refreshed snapshot replaces the cached one")
        #expect(second.phase == .review)
    }

    /// An update to a grouping field (here the capture date) invalidates the
    /// cached grouping.
    @Test func groupingFieldUpdateForcesAFullRescan() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(loader.loadAllCount == 1)

        loader.snapshotProvider = { _ in [photo("a-a", at: 500)] }
        tokens.setChange(.assetUpdates(["a-a"]))
        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 2)
    }

    /// An inserted/deleted asset, or an asset the loader cannot read back,
    /// falls back to a full scan.
    @Test func assetSetChangeAndUnreadableUpdateForceAFullScan() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(loader.loadAllCount == 1)

        // Update reported, but the loader cannot produce the snapshot: stale.
        loader.snapshotProvider = nil
        tokens.setChange(.assetUpdates(["a-a"]))
        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 2)

        tokens.setChange(.assetSet)
        let third = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await third.resumeIfPossible()
        #expect(loader.loadAllCount == 3)
    }

    /// Photos reports in-place updates for assets the analysis never contained
    /// (videos, photos outside the album scope). Those must not invalidate the
    /// cache — and must not be fetched from the loader either.
    @Test func updatesToAssetsOutsideTheAnalysisKeepTheCache() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(loader.loadAllCount == 1)

        final class Capture: @unchecked Sendable { var ids: [String] = [] }
        let requested = Capture()
        loader.snapshotProvider = { identifiers in
            requested.ids = identifiers
            return [photo("b-b", at: 1003)]
        }
        tokens.setChange(.assetUpdates(["video-1", "b-b"]), reportToken: "token-2")

        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 1, "a video update is not an analysis change")
        #expect(requested.ids == ["b-b"], "only assets the cache describes are re-read")
        #expect(second.phase == .review)
    }

    /// A rescan that no longer groups the focused photo drops the focus
    /// cursor instead of pointing at an element that is gone.
    @Test func rescanDropsFocusWhenTheFocusedPhotoIsNoLongerGrouped() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let flow = makeFlow(assets: threeGroups(), home: home, loader: loader,
                            tokens: tokens, cache: home.cache)
        await flow.resumeIfPossible()
        flow.handleTileTap("a-a")
        #expect(flow.focusedIdentifier == "a-a")

        loader.replaceAssets(with: pair(id: "z", at: 5000))
        tokens.advanceTo("token-2")
        await flow.refreshScan()
        #expect(flow.focusedIdentifier == nil)
        #expect(flow.focusedGroupKey == nil)
        #expect(flow.groups.count == 1)
    }

    /// Saved marks survive Photos' bookkeeping churn; an update to a marked
    /// photo still reads as "your library changed" and clears them.
    @Test func savedMarksSurviveNonAssetChurnButNotMarkedPhotoUpdates() async {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        first.toggleMark("a-a")
        first.closeLibrary()

        tokens.setChange(.nonAsset)
        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(second.isMarked("a-a"))
        #expect(second.restoreNotice == nil)
        #expect(loader.loadAllCount == 1)

        loader.snapshotProvider = { _ in [photo("a-a", at: 0)] }
        tokens.setChange(.assetUpdates(["a-a"]))
        let third = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await third.resumeIfPossible()
        #expect(!third.isMarked("a-a"), "an updated marked photo is not trusted")
        #expect(third.restoreNotice == .libraryChanged)

        // An update to some other photo leaves the mark's photo untouched.
        tokens.setChange(.assetUpdates(["b-b"]))
        loader.snapshotProvider = { _ in [photo("b-b", at: 1003)] }
        let fourth = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await fourth.resumeIfPossible()
        #expect(fourth.restoreNotice == nil)
    }

    /// The in-app change banner ignores Photos' own bookkeeping rows and only
    /// raises for asset-level movement.
    @Test func bannerIgnoresNonAssetChurn() async {
        let home = TestHome()
        let tokens = SwitchableTokens()
        let flow = makeFlow(assets: threeGroups(), home: home, tokens: tokens,
                            cache: home.cache)
        await flow.resumeIfPossible()

        tokens.setChange(.nonAsset)
        flow.handleLibraryChangeNotification()
        #expect(!flow.externalLibraryChangeDetected)

        tokens.setChange(.assetSet)
        flow.handleLibraryChangeNotification()
        #expect(flow.externalLibraryChangeDetected)
    }

    /// An accepted cache stores the history baseline of the state it just
    /// validated, so the next check only reads history newer than that.
    @Test func acceptedCacheStoresTheValidatedHistoryBaseline() async throws {
        let home = TestHome()
        let loader = CountingLoader(assets: threeGroups())
        let tokens = SwitchableTokens()
        let first = makeFlow(assets: threeGroups(), home: home, loader: loader,
                             tokens: tokens, cache: home.cache)
        await first.resumeIfPossible()
        #expect(try home.cache.load().libraryChangeToken == "token-1")

        tokens.setChange(.nonAsset, reportToken: "token-2")
        let second = makeFlow(assets: threeGroups(), home: home, loader: loader,
                              tokens: tokens, cache: home.cache)
        await second.resumeIfPossible()
        #expect(loader.loadAllCount == 1)

        var stored: String?
        for _ in 0..<100 {
            stored = try home.cache.load().libraryChangeToken
            if stored == "token-2" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(stored == "token-2", "the renewed baseline is written back")
    }

    // MARK: - Trackpad gestures (Core helpers)

    /// The session fingerprint is memoized between writes; it must still
    /// follow the analysis when settings or membership move.
    @Test func memoizedFingerprintFollowsTheAnalysis() async throws {
        let home = TestHome()
        let tokens = SwitchableTokens()
        let assets = threeGroups()
        let ids = assets.map(\.localIdentifier)
        let flow = makeFlow(assets: assets, home: home, tokens: tokens, cache: home.cache)
        await flow.resumeIfPossible()
        flow.toggleMark("a-a")
        let firstCache = try home.cache.load()
        let firstExpected = SessionFingerprint(settings: firstCache.settings,
                                               groups: firstCache.result.groups,
                                               assetIdentifiers: ids)
        #expect(try home.store.load().fingerprint == firstExpected.value)

        let wider = makeFlow(assets: assets, home: home, tokens: tokens, cache: home.cache,
                             preferredSensitivity: .wider)
        await wider.resumeIfPossible()
        wider.toggleMark("a-a")
        let second = try home.store.load()
        #expect(second.fingerprint != firstExpected.value)
        let secondCache = try home.cache.load()
        let secondExpected = SessionFingerprint(settings: secondCache.settings,
                                                groups: secondCache.result.groups,
                                                assetIdentifiers: ids)
        #expect(second.fingerprint == secondExpected.value)
    }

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

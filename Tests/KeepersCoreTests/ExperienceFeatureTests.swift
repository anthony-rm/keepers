import Foundation
import Testing
@testable import KeepersCore

/// Contracts for the 2026-12-20 experience pass: album scoping, bursts-only
/// filter, compare Motion/Overlay, persisted order, Open Photos offer, and
/// deletion sizes feeding the progress panel.

private struct ExperienceAccess: LibraryAccess {
    var status: LibraryAccessStatus = .granted
    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { status }
}

private struct ExperienceTokens: LibraryChangeTokens {
    var token: String? = "token"
    var unchanged = true
    func captureToken() -> String? { token }
    func isUnchanged(since token: String?) -> Bool { unchanged }
}

private final class ExperienceLibrary: LibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var assets: [AssetSnapshot]

    init(assets: [AssetSnapshot]) { self.assets = assets }

    func loadAll() async throws -> [AssetSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return assets
    }

    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        lock.lock()
        defer { lock.unlock() }
        var states: [String: LiveState] = [:]
        for asset in assets where identifiers.contains(asset.localIdentifier) {
            states[asset.localIdentifier] = .verified(LiveFlags(
                isFavorite: asset.isFavorite,
                isHidden: asset.isHidden,
                hasAdjustments: asset.hasAdjustments
            ))
        }
        return states
    }

    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        lock.lock()
        defer { lock.unlock() }
        let present = Set(assets.map(\.localIdentifier))
        let deleted = identifiers.filter { present.contains($0) }
        let gone = Set(deleted)
        assets.removeAll { gone.contains($0.localIdentifier) }
        return DeletionOutcome(deleted: deleted)
    }
}

private struct FakeAlbums: AlbumListing {
    var list: [PhotoAlbum]
    var members: [String: Set<String>]
    func albums() async -> [PhotoAlbum] { list }
    func assetIdentifiers(in albumID: String) async -> Set<String> {
        members[albumID] ?? []
    }
}

private struct FixedSizes: AssetSizeProviding {
    var table: [String: Int64]
    func sizes(for identifiers: [String]) async -> [String: Int64] {
        table.filter { identifiers.contains($0.key) }
    }
}

private final class ExperienceHome {
    let directory: URL
    let store: SessionStore
    let log: DeletionLog

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-experience-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

@MainActor
private func experienceFlow(
    assets: [AssetSnapshot],
    albums: FakeAlbums? = nil,
    preferredAlbumID: String? = nil,
    preferredGroupOrder: GroupOrderMode = .newest,
    cache: GroupingCacheStore? = nil,
    sizes: FixedSizes? = nil,
    home: ExperienceHome = ExperienceHome()
) -> (KeepersFlow, ExperienceHome) {
    let library = ExperienceLibrary(assets: assets)
    let flow = KeepersFlow(
        access: ExperienceAccess(),
        tokens: ExperienceTokens(),
        loader: library,
        store: home.store,
        cache: cache,
        historyLog: home.log,
        albumLister: albums,
        preferredAlbumID: preferredAlbumID,
        preferredGroupOrder: preferredGroupOrder,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: home.log, sensitivity: sensitivity,
                      sizeProvider: sizes)
        }
    )
    return (flow, home)
}

/// Two well-separated pairs: `a1/a2` (in the trip album) and `b1/b2`.
private func albumAssets() -> [AssetSnapshot] {
    [photo("a1", at: 0), photo("a2", at: 3),
     photo("b1", at: 20_000), photo("b2", at: 20_003)]
}

private let tripAlbums = FakeAlbums(
    list: [PhotoAlbum(id: "trip", title: "Trip")],
    members: ["trip": ["a1", "a2"]]
)

@MainActor
struct ExperienceFeatureTests {

    // MARK: - Album scoping

    @Test func albumNarrowsTheReviewToItsMembers() async {
        let (flow, _) = experienceFlow(assets: albumAssets(), albums: tripAlbums,
                                       preferredAlbumID: "trip")
        await flow.requestAccessThenScan()
        #expect(flow.albums.map(\.title) == ["Trip"])
        #expect(flow.selectedAlbumID == "trip")
        #expect(flow.selectedAlbumTitle == "Trip")
        #expect(flow.groups.count == 1)
        #expect(flow.groups[0].assetIdentifiers.sorted() == ["a1", "a2"])
        #expect(flow.assetsByIdentifier["b1"] == nil)
    }

    @Test func switchingAlbumReclustersAndWideningRestoresTheWholeLibrary() async {
        let (flow, _) = experienceFlow(assets: albumAssets(), albums: tripAlbums)
        await flow.requestAccessThenScan()
        #expect(flow.groups.count == 2)

        await flow.setAlbum("trip")
        #expect(flow.selectedAlbumID == "trip")
        #expect(flow.groups.count == 1)

        await flow.setAlbum(nil)
        #expect(flow.selectedAlbumID == nil)
        #expect(flow.selectedAlbumTitle == nil)
        #expect(flow.groups.count == 2)
    }

    @Test func albumScopeIsPartOfTheCacheKey() async {
        let cache = GroupingCacheStore(fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keepers-album-cache-\(UUID().uuidString).json"))
        defer { cache.delete() }
        let (flow, _) = experienceFlow(assets: albumAssets(), albums: tripAlbums, cache: cache)
        await flow.requestAccessThenScan()
        #expect(flow.groups.count == 2)

        await flow.setAlbum("trip")
        #expect(flow.groups.count == 1, "the all-library cache must not satisfy an album scan")

        await flow.setAlbum(nil)
        #expect(flow.groups.count == 2)
    }

    @Test func vanishedPreferredAlbumFallsBackToTheWholeLibrary() async {
        let (flow, _) = experienceFlow(assets: albumAssets(), albums: tripAlbums,
                                       preferredAlbumID: "gone")
        await flow.requestAccessThenScan()
        #expect(flow.selectedAlbumID == nil)
        #expect(flow.groups.count == 2)
    }

    // MARK: - Bursts-only filter

    @Test func burstsOnlyShowsGroupsThatContainABurst() async {
        let assets = [
            photo("a1", at: 0), photo("a2", at: 3),
            photo("burst-1", at: 20_000) { $0.burstIdentifier = "B1" },
            photo("burst-2", at: 20_003) { $0.burstIdentifier = "B1" },
        ]
        let (flow, _) = experienceFlow(assets: assets)
        await flow.requestAccessThenScan()
        #expect(flow.visibleGroups.count == 2)

        flow.showBurstsOnly = true
        #expect(flow.visibleGroups.count == 1)
        #expect(flow.visibleGroups[0].assetIdentifiers.sorted() == ["burst-1", "burst-2"])

        flow.showBurstsOnly = false
        #expect(flow.visibleGroups.count == 2)
    }

    // MARK: - Compare Motion & Overlay

    @Test func motionOnlyOffersItselfWhenTheGroupHasALivePhoto() async {
        let assets = [
            photo("still", at: 0),
            photo("live", at: 3) { $0.isLive = true },
        ]
        let (flow, _) = experienceFlow(assets: assets)
        await flow.requestAccessThenScan()
        flow.openCompare(flow.groups[0])
        #expect(flow.compareHasLivePhoto)

        flow.toggleCompareMotion()
        #expect(flow.compareMotionEnabled)
        flow.toggleCompareMotion()
        #expect(!flow.compareMotionEnabled)

        flow.closeCompare()
        let plain = [photo("x", at: 0), photo("y", at: 3)]
        let (plainFlow, _) = experienceFlow(assets: plain)
        await plainFlow.requestAccessThenScan()
        plainFlow.openCompare(plainFlow.groups[0])
        #expect(!plainFlow.compareHasLivePhoto)
        plainFlow.toggleCompareMotion()
        #expect(!plainFlow.compareMotionEnabled)
    }

    @Test func overlayAndFlickerAreMutuallyExclusiveAndShareTheReference() async {
        let (flow, _) = experienceFlow(
            assets: [photo("a", at: 0), photo("b", at: 3), photo("c", at: 6)]
        )
        await flow.requestAccessThenScan()
        flow.openCompare(flow.groups[0])

        flow.toggleCompareFlicker()
        #expect(flow.compareFlickerEnabled)
        #expect(!flow.compareOverlayEnabled)

        flow.toggleCompareOverlay()
        #expect(flow.compareOverlayEnabled)
        #expect(!flow.compareFlickerEnabled)
        #expect(flow.compareOverlayReference == "b")
        #expect(flow.compareFlickerReference == nil)

        flow.moveCompareFocus(by: 1)
        #expect(flow.compareOverlayReference == "c")

        flow.toggleCompareFlicker()
        #expect(flow.compareFlickerEnabled)
        #expect(!flow.compareOverlayEnabled)
        #expect(flow.compareOverlayReference == nil)

        flow.closeCompare()
        #expect(!flow.compareFlickerEnabled && !flow.compareOverlayEnabled)
    }

    // MARK: - Persisted order

    @Test func preferredOrderSurvivesScanAndRescan() async {
        let assets = albumAssets()
        let (flow, _) = experienceFlow(assets: assets, preferredGroupOrder: .oldest)
        await flow.requestAccessThenScan()
        #expect(flow.groupOrder == .oldest)
        #expect(flow.visibleGroups.first?.assetIdentifiers.sorted() == ["a1", "a2"])

        flow.setGroupOrder(.shuffled)
        await flow.refreshScan()
        #expect(flow.groupOrder == .oldest)
    }

    // MARK: - Open Photos offer

    @Test func commitStatusOffersPhotosOnlyWhenPhotosMoved() {
        let moved = CommitStatus(outcome: CommitOutcome(movedCount: 2, moved: ["a", "b"]))
        #expect(moved.offersOpenInPhotos)
        #expect(moved.movedCount == 2)

        let refused = CommitStatus(outcome: CommitOutcome(
            movedCount: 0, skipped: ["a": "favorite"], error: "some photos are protected now"
        ))
        #expect(!refused.offersOpenInPhotos)
        #expect(refused.movedCount == 0)
    }

    // MARK: - Sizes in the log and the progress totals

    @Test func commitRecordsSizesOnlyForWhatMoved() async throws {
        let home = ExperienceHome()
        let library = ExperienceLibrary(assets: [photo("a", at: 0), photo("b", at: 3)])
        let plan = DeletionPlan(items: [
            "a": PlanItem(identifier: "a", action: .delete, groupId: "g00001"),
            "b": PlanItem(identifier: "b", action: .delete, groupId: "g00001"),
        ])
        let committer = Committer(
            loader: library, log: home.log, sensitivity: "normal",
            sizeProvider: FixedSizes(table: ["a": 1_500_000, "b": 2_250_000])
        )
        let outcome = try await committer.commit(plan: plan)
        #expect(outcome.movedCount == 2)
        let entry = try #require(home.log.entries().first)
        #expect(entry.sizes == ["a": 1_500_000, "b": 2_250_000])
    }

    @Test func deletionStatsSumOldAndNewEntries() throws {
        let day: TimeInterval = 86_400
        let newer = DeletionLogEntry(
            committedAt: Date(timeIntervalSince1970: 2_000_000),
            deleted: ["a", "b"], sensitivity: "normal",
            sizes: ["a": 1_000_000, "b": 2_500_000]
        )
        let legacy = DeletionLogEntry(
            committedAt: Date(timeIntervalSince1970: 2_000_000 - day),
            deleted: ["c"], sensitivity: "normal"
        )
        let refused = DeletionLogEntry(
            committedAt: Date(timeIntervalSince1970: 2_000_000 + day),
            deleted: [], skipped: ["d": "favorite"], sensitivity: "normal"
        )
        let stats = DeletionStats(entries: [refused, newer, legacy])
        #expect(stats.photosMoved == 3)
        #expect(stats.sizedPhotos == 2)
        #expect(stats.bytesFreed == 3_500_000)
        #expect(stats.commits == 3)
        #expect(stats.skippedPhotos == 1)
        #expect(stats.lastMovedAt == newer.committedAt)
        #expect(stats.hasMovedPhotos && stats.hasSizeData)
    }

    @Test func legacyLogEntriesWithoutSizesStillDecode() throws {
        let json = """
        [{"committedAt":"2025-01-02T03:04:05Z","deleted":["a"],"skipped":{},"sensitivity":"normal"}]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = try decoder.decode([DeletionLogEntry].self, from: Data(json.utf8))
        #expect(entries.count == 1)
        #expect(entries[0].sizes == nil)
        #expect(DeletionStats(entries: entries).photosMoved == 1)
        #expect(DeletionStats(entries: entries).hasSizeData == false)
    }

    @Test func commitUpdatesProgressTotalsAndTheSheetToggles() async {
        let home = ExperienceHome()
        let (flow, _) = experienceFlow(
            assets: [photo("a", at: 0), photo("b", at: 3)],
            sizes: FixedSizes(table: ["b": 3_000_000]),
            home: home
        )
        await flow.requestAccessThenScan()
        flow.handleTileTap("b")
        await flow.commit()

        #expect(flow.stats.photosMoved == 1)
        #expect(flow.stats.bytesFreed == 3_000_000)
        #expect(flow.commitStatus?.offersOpenInPhotos == true)

        flow.showStats()
        #expect(flow.statsPresented)
        flow.dismissStats()
        #expect(!flow.statsPresented)
    }
}

import Foundation
import KeepersCore
import Photos

/// The only code in the app that talks to PhotoKit.
///
/// Implements Core's `LibraryLoader` seam: `KeepersCore` (and therefore the
/// whole engine and its tests) never import Photos. Field mapping uses
/// `mediaSubtypes.photoScreenshot` for screenshots; filenames and byte counts
/// are not exposed on macOS at all.
///
/// Authorization is not handled here beyond a helper: the app layer requests
/// `.readWrite` access once at onboarding, and every method in this class
/// assumes it was granted. Reading without authorization yields an empty
/// fetch, never a crash.
public final class PhotoKitLibraryAdapter: LibraryLoader, LibraryAccess, LibraryChangeTokens,
                                           AlbumListing, @unchecked Sendable {
    public init() {}

    // MARK: - LibraryAccess (the flow's authorization seam)

    public func currentStatus() async -> LibraryAccessStatus {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    public func requestAccess() async -> LibraryAccessStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        switch status {
        case .authorized, .limited: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    // MARK: - LibraryChangeTokens (the flow's staleness seam)

    public func captureToken() -> String? { LibraryChangeGate.captureToken() }
    public func isUnchanged(since token: String?) -> Bool {
        LibraryChangeGate.isUnchanged(since: token)
    }
    public func changes(since token: String?) -> LibraryChangeSinceToken {
        LibraryChangeGate.changes(since: token)
    }
    public func changeReport(since token: String?) -> LibraryChangeReport {
        LibraryChangeGate.changeReport(since: token)
    }

    // MARK: - LibraryLoader

    /// Every still photo in the system Photos library, unordered. Videos are
    /// not loaded at all: Keepers never compares a video with a photo. Hidden
    /// assets are included: hiding is not deletion, and a hidden duplicate
    /// still needs triage.
    public func loadAll() async throws -> [AssetSnapshot] {
        let fetch = PHAsset.fetchAssets(with: Self.fetchOptions())
        var snapshots: [AssetSnapshot] = []
        snapshots.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image else { return }
            snapshots.append(Self.snapshot(for: asset))
        }
        return snapshots
    }

    /// Snapshots for a handful of known assets, used to refresh a cached scan
    /// after Photos reports in-place asset updates. Chunked so one oversized
    /// change batch cannot turn into one oversized fetch.
    public func snapshots(for identifiers: [String]) async throws -> [AssetSnapshot] {
        guard !identifiers.isEmpty else { return [] }
        var result: [AssetSnapshot] = []
        var start = 0
        let chunkSize = 500
        while start < identifiers.count {
            let end = min(start + chunkSize, identifiers.count)
            let fetch = PHAsset.fetchAssets(
                withLocalIdentifiers: Array(identifiers[start..<end]),
                options: Self.fetchOptions()
            )
            fetch.enumerateObjects { asset, _, _ in
                guard asset.mediaType == .image else { return }
                result.append(Self.snapshot(for: asset))
            }
            start = end
        }
        return result
    }

    /// Live flags for the given identifiers, re-read at commit time.
    ///
    /// Identifiers no longer present in the library are absent from the result;
    /// every caller treats absence as `.unverified`, which is the fail-closed
    /// reading.
    public func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        guard !identifiers.isEmpty else { return [:] }
        let fetch = PHAsset.fetchAssets(
            withLocalIdentifiers: identifiers,
            options: Self.fetchOptions()
        )
        var states: [String: LiveState] = [:]
        fetch.enumerateObjects { asset, _, _ in
            states[asset.localIdentifier] = .verified(LiveFlags(
                isFavorite: asset.isFavorite,
                isHidden: asset.isHidden,
                hasAdjustments: asset.hasAdjustments,
                creationDate: asset.creationDate,
                albumIDs: Self.userAlbumIDs(for: asset)
            ))
        }
        return states
    }

    /// User-album membership for Leave Alone rules, read live at commit time.
    private static func userAlbumIDs(for asset: PHAsset) -> Set<String> {
        let collections = PHAssetCollection.fetchAssetCollectionsContaining(
            asset, with: .album, options: nil
        )
        var ids = Set<String>()
        collections.enumerateObjects { collection, _, _ in
            ids.insert(collection.localIdentifier)
        }
        return ids
    }

    /// Move the given assets to Recently Deleted via PhotoKit.
    ///
    /// PhotoKit is the only writer of the library (hard invariant 2):
    /// `performChanges` + `deleteAssets` lands in Recently Deleted with
    /// 30-day recovery, in-process, so a batch that cannot run fails whole:
    /// nothing moves.
    public func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        guard !identifiers.isEmpty else { return DeletionOutcome() }

        var assets: [PHAsset] = []
        assets.reserveCapacity(identifiers.count)
        let fetch = PHAsset.fetchAssets(
            withLocalIdentifiers: identifiers,
            options: Self.fetchOptions()
        )
        fetch.enumerateObjects { asset, _, _ in assets.append(asset) }

        // Identifiers that vanished between the scan and now are reported as
        // failures, not silently dropped from the outcome.
        let fetchedIds = Set(assets.map(\.localIdentifier))
        var failed: [String: String] = [:]
        for identifier in identifiers where !fetchedIds.contains(identifier) {
            failed[identifier] = "missing"
        }
        guard !assets.isEmpty else {
            return DeletionOutcome(deleted: [], failed: failed)
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
            }
        } catch {
            // All-or-nothing: on throw, PhotoKit moved nothing.
            for identifier in identifiers {
                failed[identifier] = "library error: \(error.localizedDescription)"
            }
            return DeletionOutcome(deleted: [], failed: failed)
        }
        return DeletionOutcome(deleted: Array(fetchedIds), failed: failed)
    }

    // MARK: - Authorization

    /// The system prompt, once, at onboarding. Returns the granted status —
    /// `.limited` counts as granted: a limited selection is a working library
    /// view, and the change-token/fingerprint gates already treat a changed
    /// asset set as stale (plan risk row).
    @discardableResult
    public static func requestAuthorization() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    // MARK: - AlbumListing (review scoping)

    /// Non-empty user albums and smart albums, by title. The all-photos smart
    /// album is the unscoped library, so it is never offered as a scope.
    public func albums() async -> [PhotoAlbum] {
        var list: [PhotoAlbum] = []
        let userAlbums = PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .any, options: nil
        )
        userAlbums.enumerateObjects { collection, _, _ in
            guard let title = collection.localizedTitle, !title.isEmpty else { return }
            guard PHAsset.fetchAssets(in: collection, options: Self.fetchOptions()).count > 0 else { return }
            list.append(PhotoAlbum(id: collection.localIdentifier, title: title))
        }
        let smartAlbums = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum, subtype: .any, options: nil
        )
        smartAlbums.enumerateObjects { collection, _, _ in
            guard collection.assetCollectionSubtype != .smartAlbumUserLibrary,
                  let title = collection.localizedTitle, !title.isEmpty else { return }
            guard PHAsset.fetchAssets(in: collection, options: Self.fetchOptions()).count > 0 else { return }
            list.append(PhotoAlbum(id: collection.localIdentifier, title: title,
                                   isUserAlbum: false))
        }
        return list.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    public func assetIdentifiers(in albumID: String) async -> Set<String> {
        let collections = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [albumID], options: nil
        )
        guard let collection = collections.firstObject else { return [] }
        let assets = PHAsset.fetchAssets(in: collection, options: Self.fetchOptions())
        var identifiers = Set<String>()
        identifiers.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            identifiers.insert(asset.localIdentifier)
        }
        return identifiers
    }

    // MARK: - Mapping

    private static func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.includeHiddenAssets = true
        // Still photos only. Every fetch (library, album counts, membership,
        // live state, deletion) shares this options object, so a video cannot
        // enter through any seam.
        options.predicate = NSPredicate(format: "mediaType == %d",
                                        PHAssetMediaType.image.rawValue)
        return options
    }

    /// `PHAsset` → `AssetSnapshot`. One place to look when a field question
    /// comes up.
    private static func snapshot(for asset: PHAsset) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: asset.localIdentifier,
            creationDate: asset.creationDate,
            latitude: asset.location?.coordinate.latitude,
            longitude: asset.location?.coordinate.longitude,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            hasAdjustments: asset.hasAdjustments,
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            burstIdentifier: asset.burstIdentifier,
            isLive: asset.mediaSubtypes.contains(.photoLive)
        )
    }
}

import Foundation
import KeepersCore
import Photos

/// The only code in the app that talks to PhotoKit.
///
/// Implements Core's `LibraryLoader` seam: `KeepersCore` (and therefore the
/// whole engine and its tests) never import Photos. Field mapping follows
/// evidence.md §1 — notably `isScreenshot` from PhotoKit's own
/// `mediaSubtypes.photoScreenshot` flag, which replaces the Python reader's
/// UTI/filename heuristics, and filenames/byte counts are not exposed on macOS
/// at all.
///
/// Authorization is not handled here beyond a helper: the app layer requests
/// `.readWrite` access once at onboarding (Task 9), and every method in this
/// class assumes it was granted. Reading without authorization yields an
/// empty fetch, never a crash — same fail-quiet shape as the Python app.
public final class PhotoKitLibraryAdapter: LibraryLoader, LibraryAccess, LibraryChangeTokens,
                                           @unchecked Sendable {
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

    // MARK: - LibraryLoader

    /// Every asset in the system Photos library, unordered. Hidden assets are
    /// included: hiding is not deletion, and a hidden duplicate still needs
    /// triage (same inclusion rule as the Python reader's query).
    public func loadAll() async throws -> [AssetSnapshot] {
        let fetch = PHAsset.fetchAssets(with: Self.fetchOptions())
        var snapshots: [AssetSnapshot] = []
        snapshots.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in
            snapshots.append(Self.snapshot(for: asset))
        }
        return snapshots
    }

    /// Live flags for the given identifiers, re-read at commit time.
    ///
    /// Identifiers no longer present in the library are absent from the result;
    /// every caller treats absence as `.unverified`, which is the fail-closed
    /// reading (plan.md, Decision 4).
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
                hasAdjustments: asset.hasAdjustments
            ))
        }
        return states
    }

    /// Move the given assets to Recently Deleted via PhotoKit.
    ///
    /// PhotoKit is the only writer of the library (hard invariant 2):
    /// `performChanges` + `deleteAssets` lands in Recently Deleted with
    /// 30-day recovery, exactly like the Python helper — but in-process, so
    /// there is no helper to build or fail (evidence.md §3). A batch that
    /// cannot run fails whole: nothing moves.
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

    // MARK: - Mapping

    private static func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.includeHiddenAssets = true
        return options
    }

    /// `PHAsset` → `AssetSnapshot`. One place to look when a field question
    /// comes up; every mapping cites evidence.md.
    private static func snapshot(for asset: PHAsset) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: asset.localIdentifier,
            creationDate: asset.creationDate,
            latitude: asset.location?.coordinate.latitude,
            longitude: asset.location?.coordinate.longitude,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            isVideo: asset.mediaType == .video,
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            hasAdjustments: asset.hasAdjustments,
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            burstIdentifier: asset.burstIdentifier,
            isLive: asset.mediaSubtypes.contains(.photoLive)
        )
    }
}

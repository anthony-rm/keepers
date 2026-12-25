import Foundation

/// The one seam between the pure engine and the photo library.
///
/// `KeepersPhotoKit` provides the real implementation; tests provide a fake.
/// Nothing in `KeepersCore` may import Photos or AppKit (Checkpoint A), so
/// every library interaction the engine needs is a method here.
///
/// All three calls are `async` because the real implementation wraps
/// `PHPhotoLibrary.performChanges` and `PHImageManager` requests. A fake
/// loader satisfies them synchronously.
public protocol LibraryLoader: Sendable {
    /// Every asset in the library, unordered. Hidden assets are included —
    /// hiding is not deletion, and a hidden duplicate still needs triage.
    func loadAll() async throws -> [AssetSnapshot]

    /// Current snapshots for specific assets, for refreshing a cached scan
    /// after Photos reports in-place asset updates. Identifiers that no longer
    /// exist are simply absent from the result.
    func snapshots(for identifiers: [String]) async throws -> [AssetSnapshot]

    /// Live state for the given identifiers, keyed by identifier.
    ///
    /// An identifier with no entry in the result is treated as `.unverified`
    /// by every caller — the map may be incomplete and that is always safe.
    func liveState(for identifiers: [String]) async throws -> [String: LiveState]

    /// Ask the library to delete the given assets. The library decides where
    /// they go (Recently Deleted); this layer never touches files.
    func delete(_ identifiers: [String]) async throws -> DeletionOutcome
}

/// What a delete attempt actually did.
///
/// The commit flow reports these in plain words and never assumes a batch
/// succeeded wholesale: PhotoKit's `performChanges` can fail for the whole
/// batch, in which case nothing moved and every identifier is unsucceeded.
public struct DeletionOutcome: Hashable, Sendable {
    public var deleted: [String]
    public var failed: [String: String]

    public init(deleted: [String] = [], failed: [String: String] = [:]) {
        self.deleted = deleted
        self.failed = failed
    }

    /// A full-batch failure: nothing moved.
    public static func nothingDeleted(_ identifiers: [String], reason: String) -> DeletionOutcome {
        DeletionOutcome(deleted: [], failed: Dictionary(
            uniqueKeysWithValues: identifiers.map { ($0, reason) }
        ))
    }
}

extension LibraryLoader {
    /// Loaders that cannot read by identifier (test fakes) report nothing;
    /// callers treat the missing snapshots as "cannot prove unchanged".
    public func snapshots(for identifiers: [String]) async throws -> [AssetSnapshot] {
        []
    }
}

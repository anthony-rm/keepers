import AppKit
import Foundation
import KeepersCore
import KeepersPhotoKit

/// `--demo` mode: an in-memory library with generated artwork, so the app can
/// be run end to end (and screenshotted for the README) without touching the
/// user's real photo library. Deletion only ever mutates this in-memory list.
@MainActor
enum DemoMode {
    static var isActive = false
    static var onboardingOnly = false
    static var autoOpenPreview = false
    static var stress = false
    static var presetMarks: [String] = []
    static var didApplyScene = false
    /// Capture helpers: park the demo window off-screen and never activate it.
    static var noFocus = false
    static var offscreen = false

    static func configure(from arguments: [String]) {
        let demo = arguments.contains("--demo")
            || arguments.contains("--demo-onboarding")
            || arguments.contains("--demo-preview")
            || arguments.contains("--demo-marked")
            || arguments.contains("--demo-stress")
        isActive = demo
        onboardingOnly = arguments.contains("--demo-onboarding")
        autoOpenPreview = arguments.contains("--demo-preview")
        stress = arguments.contains("--demo-stress")
        noFocus = arguments.contains("--no-focus")
        offscreen = arguments.contains("--offscreen")
        presetMarks = arguments.contains("--demo-marked")
            ? ["demo-burst-2", "demo-sunset-2"] : []
        didApplyScene = false
    }
}

/// In-memory loader for demo mode. One decision unit per asset; deletes only
/// touch the demo array, never Photos or disk.
final class DemoLibraryAdapter: LibraryLoader, LibraryAccess, LibraryChangeTokens,
                               AlbumListing, @unchecked Sendable {
    private let lock = NSLock()
    private var assets: [AssetSnapshot]
    private let status: LibraryAccessStatus

    init(status: LibraryAccessStatus = .granted, stress: Bool = false) {
        self.status = status
        self.assets = stress ? DemoLibraryAdapter.makeStressAssets() : DemoLibraryAdapter.makeAssets()
    }

    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { status }
    func captureToken() -> String? { "demo-token" }
    func isUnchanged(since token: String?) -> Bool { token == "demo-token" }

    func albums() async -> [PhotoAlbum] {
        [
            PhotoAlbum(id: "demo-album-weekend", title: "Weekend"),
            PhotoAlbum(id: "demo-album-burst", title: "Burst"),
        ]
    }

    func assetIdentifiers(in albumID: String) async -> Set<String> {
        switch albumID {
        case "demo-album-weekend":
            return Set((1...4).map { "demo-lake-\($0)" } + (1...3).map { "demo-sunset-\($0)" })
        case "demo-album-burst":
            return ["demo-burst-1", "demo-burst-2"]
        default:
            return []
        }
    }

    func loadAll() async throws -> [AssetSnapshot] {
        lock.withLock { assets }
    }

    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        lock.withLock {
            var states: [String: LiveState] = [:]
            for asset in assets where identifiers.contains(asset.localIdentifier) {
                states[asset.localIdentifier] = .verified(LiveFlags(
                    isFavorite: asset.isFavorite,
                    isHidden: asset.isHidden,
                    hasAdjustments: asset.hasAdjustments,
                    creationDate: asset.creationDate,
                    albumIDs: Self.demoAlbumIDs(for: asset.localIdentifier)
                ))
            }
            return states
        }
    }

    private static func demoAlbumIDs(for identifier: String) -> Set<String> {
        if identifier.hasPrefix("demo-lake-") || identifier.hasPrefix("demo-sunset-") {
            return ["demo-album-weekend"]
        }
        if identifier.hasPrefix("demo-burst-") {
            return ["demo-album-burst"]
        }
        return []
    }

    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        lock.withLock {
            let existing = Set(assets.map(\.localIdentifier))
            let deleted = identifiers.filter { existing.contains($0) }
            let gone = Set(deleted)
            assets.removeAll { gone.contains($0.localIdentifier) }
            return DeletionOutcome(deleted: deleted, failed: [:])
        }
    }

    /// `--demo-stress`: 400 generated groups (1,600 photos) so scroll and
    /// review performance can be exercised on a large stream.
    private static func makeStressAssets() -> [AssetSnapshot] {
        let base = Date(timeIntervalSince1970: 1_735_689_600)
        var result: [AssetSnapshot] = []
        result.reserveCapacity(400 * 4)
        for group in 0..<400 {
            let start = base.addingTimeInterval(Double(group) * 3_600)
            for frame in 0..<4 {
                result.append(AssetSnapshot(
                    localIdentifier: "demo-stress-\(group)-\(frame)",
                    creationDate: start.addingTimeInterval(Double(frame)),
                    pixelWidth: 4032, pixelHeight: 3024
                ))
            }
        }
        return result
    }

    private static func makeAssets() -> [AssetSnapshot] {
        let base = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01
        var result: [AssetSnapshot] = []

        // Lake group: four frames, one edited.
        for index in 1...4 {
            var asset = AssetSnapshot(
                localIdentifier: "demo-lake-\(index)",
                creationDate: base.addingTimeInterval(Double(index) * 1.4),
                latitude: 46.2044, longitude: 6.1432,
                pixelWidth: 4032, pixelHeight: 3024
            )
            if index == 2 { asset.hasAdjustments = true }
            result.append(asset)
        }
        // Sunset group: three frames, one Live Photo.
        for index in 1...3 {
            var asset = AssetSnapshot(
                localIdentifier: "demo-sunset-\(index)",
                creationDate: base.addingTimeInterval(86_400 + Double(index) * 1.2),
                latitude: 43.7102, longitude: 7.2620,
                pixelWidth: 4032, pixelHeight: 3024
            )
            if index == 3 { asset.isLive = true }
            result.append(asset)
        }
        // Burst group: two burst-linked frames (Bursts only filter).
        for index in 1...2 {
            var asset = AssetSnapshot(
                localIdentifier: "demo-burst-\(index)",
                creationDate: base.addingTimeInterval(172_800 + Double(index) * 0.9),
                latitude: 48.8566, longitude: 2.3522,
                pixelWidth: 4032, pixelHeight: 3024
            )
            asset.burstIdentifier = "DEMO-BURST-1"
            result.append(asset)
        }
        // Portrait group: a favorite still and a near-identical still.
        var favorite = AssetSnapshot(
            localIdentifier: "demo-portrait-1",
            creationDate: base.addingTimeInterval(259_200),
            pixelWidth: 3024, pixelHeight: 4032
        )
        favorite.isFavorite = true
        result.append(favorite)
        result.append(AssetSnapshot(
            localIdentifier: "demo-portrait-2",
            creationDate: base.addingTimeInterval(259_202),
            pixelWidth: 3024, pixelHeight: 4032
        ))
        // Far-away look-alike pair (visible when Include copies is on).
        result.append(AssetSnapshot(
            localIdentifier: "demo-copy-1",
            creationDate: base.addingTimeInterval(500_000),
            pixelWidth: 2048, pixelHeight: 1536
        ))
        result.append(AssetSnapshot(
            localIdentifier: "demo-copy-2",
            creationDate: base.addingTimeInterval(700_000),
            pixelWidth: 2048, pixelHeight: 1536
        ))
        return result
    }
}

/// Deterministic demo sizes so the progress panel shows plausible numbers
/// without ever touching a real library.
struct DemoAssetSizes: AssetSizeProviding {
    func sizes(for identifiers: [String]) async -> [String: Int64] {
        var result: [String: Int64] = [:]
        for identifier in identifiers {
            var hash: UInt64 = 0xcbf29ce484222325
            for byte in identifier.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100000001b3
            }
            result[identifier] = 2_400_000 + Int64(hash % 2_600_000)
        }
        return result
    }
}

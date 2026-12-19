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
    static var autoOpenCompare = false
    static var presetMarks: [String] = []
    static var didApplyScene = false

    static func configure(from arguments: [String]) {
        let demo = arguments.contains("--demo")
            || arguments.contains("--demo-onboarding")
            || arguments.contains("--demo-compare")
            || arguments.contains("--demo-marked")
        isActive = demo
        onboardingOnly = arguments.contains("--demo-onboarding")
        autoOpenCompare = arguments.contains("--demo-compare")
        presetMarks = arguments.contains("--demo-marked")
            ? ["demo-burst-2", "demo-sunset-2"] : []
        didApplyScene = false
    }
}

/// In-memory loader for demo mode. One decision unit per asset; deletes only
/// touch the demo array, never Photos or disk.
final class DemoLibraryAdapter: LibraryLoader, LibraryAccess, LibraryChangeTokens,
                               @unchecked Sendable {
    private let lock = NSLock()
    private var assets: [AssetSnapshot]
    private let status: LibraryAccessStatus

    init(status: LibraryAccessStatus = .granted) {
        self.status = status
        self.assets = DemoLibraryAdapter.makeAssets()
    }

    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { status }
    func captureToken() -> String? { "demo-token" }
    func isUnchanged(since token: String?) -> Bool { token == "demo-token" }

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
                    hasAdjustments: asset.hasAdjustments
                ))
            }
            return states
        }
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
        // Burst group: two burst-linked frames (Burst Only in compare).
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
        // Portrait group: a favorite still and a video.
        var favorite = AssetSnapshot(
            localIdentifier: "demo-portrait-1",
            creationDate: base.addingTimeInterval(259_200),
            pixelWidth: 3024, pixelHeight: 4032
        )
        favorite.isFavorite = true
        result.append(favorite)
        var video = AssetSnapshot(
            localIdentifier: "demo-portrait-2",
            creationDate: base.addingTimeInterval(259_201.5),
            pixelWidth: 1920, pixelHeight: 1080,
            isVideo: true
        )
        video.isHidden = false
        result.append(video)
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

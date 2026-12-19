import AppKit
import Foundation
import KeepersCore
import Photos

/// File > Open Library…'s real implementation.
///
/// Photos owns the library: Keepers asks Photos to open the chosen bundle and
/// waits until PhotoKit actually serves that library's identifiers before
/// telling the flow it may scan. Two fail-closed checks make a wrong-library
/// delete impossible:
///  - the chosen item must be a readable `.photoslibrary` (ZASSET UUIDs read
///    read-only from its database);
///  - PhotoKit's current library must share those identifiers before anything
///    else happens. If Photos does not switch (or this macOS only serves the
///    system library) the outcome is `.notSwitched` and the current review is
///    untouched.
public final class PhotoKitLibraryOpener: ExternalLibraryOpening, @unchecked Sendable {
    private let pollAttempts: Int
    private let pollIntervalNanoseconds: UInt64

    public init(pollAttempts: Int = 40, pollIntervalNanoseconds: UInt64 = 500_000_000) {
        self.pollAttempts = pollAttempts
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
    }

    public func open(_ url: URL) async -> ExternalLibraryOpenOutcome {
        let libraryURL = url.standardizedFileURL
        guard PhotosLibraryReader.isPhotosLibrary(libraryURL) else {
            return .unreadable(localized("That isn't a Photos library. Choose a .photoslibrary bundle."))
        }
        let expected: Set<String>
        do {
            expected = try await Task.detached(priority: .userInitiated) {
                try PhotosLibraryReader.liveAssetUUIDs(in: libraryURL)
            }.value
        } catch {
            return .unreadable(localized("Keepers couldn't read that Photos library."))
        }

        // Already the library PhotoKit serves (e.g. re-picking the current
        // one): no need to disturb Photos at all.
        if Self.matches(fetched: Self.fetchAllIdentifiers(), expected: expected) {
            return .switched
        }

        let didOpen = await MainActor.run { NSWorkspace.shared.open(libraryURL) }
        guard didOpen else {
            return .unreadable(localized("macOS couldn't open that library in Photos."))
        }

        var interval = pollIntervalNanoseconds
        for attempt in 0..<pollAttempts {
            try? await Task.sleep(nanoseconds: interval)
            if attempt == 0 { interval = pollIntervalNanoseconds }
            if Task.isCancelled { return .notSwitched }
            if Self.matches(fetched: Self.fetchAllIdentifiers(), expected: expected) {
                return .switched
            }
        }
        return .notSwitched
    }

    static func fetchAllIdentifiers() -> Set<String> {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        let result = PHAsset.fetchAssets(with: options)
        var identifiers = Set<String>()
        identifiers.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            identifiers.insert(asset.localIdentifier)
        }
        return identifiers
    }

    /// PhotoKit identifiers are `UUID/L0/001`; Photos.sqlite stores the bare
    /// UUID. The overlap must explain nearly all of what PhotoKit returns and a
    /// healthy share of the chosen library (PhotoKit can omit burst extras,
    /// hence the looser reverse threshold).
    static func matches(fetched: Set<String>, expected: Set<String>) -> Bool {
        let fetchedUUIDs = Set(fetched.map { identifier -> String in
            let head = identifier.split(separator: "/", maxSplits: 1).first.map(String.init)
            return (head ?? identifier).uppercased()
        })
        if fetchedUUIDs.isEmpty { return expected.isEmpty }
        guard !expected.isEmpty else { return false }
        let overlap = Double(fetchedUUIDs.intersection(expected).count)
        let fetchedCoverage = overlap / Double(fetchedUUIDs.count)
        let expectedCoverage = overlap / Double(expected.count)
        return fetchedCoverage >= 0.9 && expectedCoverage >= 0.5
    }
}

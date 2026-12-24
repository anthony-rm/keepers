import Foundation
import KeepersCore

/// Sizes for the potential-savings estimate. Unedited assets answer in one
/// read-only Photos.sqlite pass instead of a PhotoKit resource round trip per
/// asset; edited assets and anything the database cannot answer fall back to
/// `PhotoKitAssetSizes`, so the estimate never blocks on a slow per-asset walk
/// when the fast path works and never invents a zero when it does not.
public struct PhotoKitEstimateSizes: AssetSizeProviding, @unchecked Sendable {
    public init() {}

    public func sizes(for identifiers: [String]) async -> [String: Int64] {
        guard !identifiers.isEmpty else { return [:] }
        let facts = PhotosDatabaseSizeReader.facts(forIdentifiers: identifiers)
        var result: [String: Int64] = [:]
        var missing: [String] = []
        for identifier in identifiers {
            if let size = facts[PhotosDatabaseSizeReader.bareUUID(identifier)]?.byteSize {
                result[identifier] = size
            } else {
                missing.append(identifier)
            }
        }
        if !missing.isEmpty {
            let fallback = await PhotoKitAssetSizes().sizes(for: missing)
            result.merge(fallback) { _, new in new }
        }
        return result
    }
}

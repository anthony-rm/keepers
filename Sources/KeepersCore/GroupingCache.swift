import Foundation

/// One saved grouping run, keyed by the library token, settings and engine
/// version. An unchanged library reopens straight into review; any mismatch
/// means the cache is ignored and a fresh scan runs.
public struct GroupingCacheEntry: Codable, Sendable {
    public var engineVersion: String
    public var libraryChangeToken: String
    public var settings: GroupingSettings
    public var assets: [AssetSnapshot]
    public var result: GroupingResult
    public var savedAt: Date
    /// The album the result was scoped to; nil means the whole library.
    /// Optional so caches written before album scoping still decode.
    public var albumID: String?

    public init(engineVersion: String, libraryChangeToken: String,
                settings: GroupingSettings, assets: [AssetSnapshot],
                result: GroupingResult, savedAt: Date = Date(),
                albumID: String? = nil) {
        self.engineVersion = engineVersion
        self.libraryChangeToken = libraryChangeToken
        self.settings = settings
        self.assets = assets
        self.result = result
        self.savedAt = savedAt
        self.albumID = albumID
    }
}

/// Persist the last grouping result under Application Support next to the
/// session (`GroupingCache.json`, honouring `KEEPERS_DATA_DIR`).
public struct GroupingCacheStore: Sendable {
    public var fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> GroupingCacheStore {
        let base: URL
        if let override = environment["KEEPERS_DATA_DIR"], !override.isEmpty {
            base = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let support = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            )[0]
            base = support.appendingPathComponent("Keepers", isDirectory: true)
        }
        return GroupingCacheStore(fileURL: base.appendingPathComponent("GroupingCache.json"))
    }

    public func load() throws -> GroupingCacheEntry {
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(GroupingCacheEntry.self, from: data)
    }

    public func save(_ entry: GroupingCacheEntry) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        // Compact JSON (the file can hold a whole library's snapshots); dates
        // keep full precision so restored snapshots stay faithful.
        let encoder = JSONEncoder()
        let data = try encoder.encode(entry)
        let tmp = fileURL.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tmp)
    }

    public func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

import Foundation
import SQLite3

struct PhotoDatabaseSizeFacts: Equatable {
    let byteSize: Int64
}

/// Read-only shortcut for the potential-savings estimate: the file footprint
/// of unedited assets is already in Photos.sqlite. One indexed table scan
/// replaces a ~1.7 ms PhotoKit resource round trip per asset; edited assets
/// (and anything the database cannot answer) still go through PhotoKit so
/// rendered versions and sidecars stay exact.
///
/// Rules are deliberately narrow and verified against PhotoKit on the
/// reference library (all 10,356 unedited assets matched exactly):
/// - only local, non-trashed, version-0 resources of the user-facing kinds:
///   original photo/video, Live Photo paired video, and the 367–699 B sidecar
///   (subtypes 9/22);
/// - assets with adjustments are skipped (PhotoKit handles them);
/// - any schema mismatch, missing library or unreadable database returns
///   nothing, so the caller silently falls back to PhotoKit.
enum PhotosDatabaseSizeReader {
    private static let sql = """
        SELECT z.ZUUID, z.ZADJUSTMENTSSTATE,
               COALESCE(SUM(CASE WHEN i.ZLOCALAVAILABILITY = 1
                                 AND (i.ZTRASHEDSTATE IS NULL OR i.ZTRASHEDSTATE = 0)
                                 AND i.ZVERSION = 0
                                 AND ((i.ZRESOURCETYPE = 0 AND i.ZDATASTORESUBTYPE = 1)
                                   OR (i.ZRESOURCETYPE = 1 AND i.ZDATASTORESUBTYPE = 1)
                                   OR (i.ZRESOURCETYPE = 3 AND i.ZDATASTORESUBTYPE = 18)
                                   OR (i.ZRESOURCETYPE = 5 AND i.ZDATASTORESUBTYPE IN (9, 22)))
                            THEN i.ZDATALENGTH ELSE 0 END), 0)
        FROM ZASSET z
        LEFT JOIN ZINTERNALRESOURCE i ON i.ZASSET = z.Z_PK
        GROUP BY z.Z_PK
        """

    static func bareUUID(_ identifier: String) -> String {
        let first = identifier.split(separator: "/", maxSplits: 1).first.map(String.init) ?? identifier
        return first.uppercased()
    }

    /// Facts for the requested identifiers from the library database that
    /// best matches this Photos collection. Returns an empty map when nothing
    /// usable is found.
    static func facts(forIdentifiers identifiers: [String]) -> [String: PhotoDatabaseSizeFacts] {
        let wanted = Set(identifiers.map(bareUUID).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return [:] }
        var best: (score: Int, facts: [String: PhotoDatabaseSizeFacts])?
        for library in candidateLibraries() {
            let databaseURL = library.appendingPathComponent("database/Photos.sqlite")
            guard FileManager.default.fileExists(atPath: databaseURL.path),
                  let facts = readFacts(fromDatabaseAt: databaseURL, wanted: wanted),
                  !facts.isEmpty else { continue }
            if facts.count > (best?.score ?? 0) {
                best = (facts.count, facts)
            }
            if facts.count == wanted.count { break }
        }
        guard let best, best.score * 2 >= wanted.count else { return [:] }
        return best.facts
    }

    static func candidateLibraries() -> [URL] {
        let fileManager = FileManager.default
        guard let pictures = fileManager.urls(for: .picturesDirectory, in: .userDomainMask).first else {
            return []
        }
        let entries = (try? fileManager.contentsOfDirectory(
            at: pictures,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return entries
            .filter { $0.pathExtension.lowercased() == "photoslibrary" }
            .sorted { $0.path < $1.path }
    }

    static func readFacts(
        fromDatabaseAt databaseURL: URL,
        wanted: Set<String>
    ) -> [String: PhotoDatabaseSizeFacts]? {
        var handle: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let database = handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 2_000)

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let query = statement else {
            return nil
        }
        defer { sqlite3_finalize(query) }

        var result: [String: PhotoDatabaseSizeFacts] = [:]
        while true {
            let step = sqlite3_step(query)
            if step == SQLITE_ROW {
                guard let uuidText = sqlite3_column_text(query, 0) else { continue }
                let uuid = String(cString: uuidText).uppercased()
                guard wanted.contains(uuid) else { continue }
                guard sqlite3_column_int(query, 1) == 0 else { continue }
                let bytes = sqlite3_column_int64(query, 2)
                guard bytes > 0 else { continue }
                result[uuid] = PhotoDatabaseSizeFacts(byteSize: bytes)
            } else if step == SQLITE_DONE {
                break
            } else {
                return nil
            }
        }
        return result
    }
}

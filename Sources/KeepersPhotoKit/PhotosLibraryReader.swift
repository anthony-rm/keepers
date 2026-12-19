import Foundation
import SQLite3

/// The tiny read-only slice of Photos.sqlite the library switcher needs:
/// which UUIDs belong to the chosen `.photoslibrary`.
///
/// This is deliberately *not* the grouping reader ported to SQLite — the
/// engine still reads everything through PhotoKit. It exists only to prove,
/// after asking Photos to open a library, that PhotoKit is now showing that
/// library and not another one. One table scan, no writes, no copies.
public enum PhotosLibraryReaderError: Error, Equatable, Sendable {
    case notALibrary
    case unreadable(String)
    case unsupportedSchema
}

public enum PhotosLibraryReader {

    /// A Photos library is a `.photoslibrary` bundle with a database inside.
    public static func isPhotosLibrary(_ url: URL) -> Bool {
        let library = url.standardizedFileURL
        guard library.pathExtension.lowercased() == "photoslibrary" else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: library.path, isDirectory: &isDirectory
        ), isDirectory.boolValue else { return false }
        return FileManager.default.fileExists(
            atPath: databaseURL(for: library).path
        )
    }

    static func databaseURL(for library: URL) -> URL {
        library.appendingPathComponent("database/Photos.sqlite")
    }

    /// Non-trashed asset UUIDs, uppercased. Tolerates the two asset table
    /// names Photos has used (Catalina's ZGENERICASSET, modern ZASSET) and a
    /// missing trashed column; anything else is `unsupportedSchema`.
    public static func liveAssetUUIDs(in library: URL) throws -> Set<String> {
        let libraryURL = library.standardizedFileURL
        guard isPhotosLibrary(libraryURL) else { throw PhotosLibraryReaderError.notALibrary }
        let path = databaseURL(for: libraryURL).path
        var handle: OpaquePointer?
        let openResult = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let handle { sqlite3_close(handle) }
            throw PhotosLibraryReaderError.unreadable(message)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)

        let table = try assetTable(in: db)
        let columns = try columnNames(in: db, table: table)
        guard columns.contains("ZUUID") else { throw PhotosLibraryReaderError.unsupportedSchema }
        let whereClause = columns.contains("ZTRASHEDSTATE")
            ? " WHERE ZTRASHEDSTATE IS NULL OR ZTRASHEDSTATE = 0" : ""
        let sql = "SELECT ZUUID FROM \(table)\(whereClause)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let query = statement else {
            throw PhotosLibraryReaderError.unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(query) }

        var result = Set<String>()
        while true {
            let step = sqlite3_step(query)
            if step == SQLITE_ROW {
                if let text = sqlite3_column_text(query, 0) {
                    let uuid = String(cString: text).uppercased()
                    if !uuid.isEmpty { result.insert(uuid) }
                }
            } else if step == SQLITE_DONE {
                break
            } else {
                throw PhotosLibraryReaderError.unreadable(String(cString: sqlite3_errmsg(db)))
            }
        }
        return result
    }

    private static func assetTable(in db: OpaquePointer) throws -> String {
        var statement: OpaquePointer?
        let sql = "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('ZASSET', 'ZGENERICASSET')"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw PhotosLibraryReaderError.unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) {
                names.append(String(cString: text))
            }
        }
        if names.contains("ZASSET") { return "ZASSET" }
        if names.contains("ZGENERICASSET") { return "ZGENERICASSET" }
        throw PhotosLibraryReaderError.unsupportedSchema
    }

    private static func columnNames(in db: OpaquePointer, table: String) throws -> Set<String> {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK else {
            throw PhotosLibraryReaderError.unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        var columns = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 1) {
                columns.insert(String(cString: text).uppercased())
            }
        }
        return columns
    }
}

import Foundation
import Testing
@testable import KeepersPhotoKit

private func makeLibrary(_ name: String = "Lib.photoslibrary") throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-reader-\(UUID().uuidString)", isDirectory: true)
    let library = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(
        at: library.appendingPathComponent("database", isDirectory: true),
        withIntermediateDirectories: true
    )
    return library
}

private func runSQLite(_ database: URL, _ sql: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [database.path, sql]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}

struct PhotosLibraryReaderTests {

    @Test func readsLiveUUIDsUppercasedAndSkipsTrashed() throws {
        let library = try makeLibrary()
        let database = library.appendingPathComponent("database/Photos.sqlite")
        try runSQLite(database, """
            CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZUUID VARCHAR, ZTRASHEDSTATE INTEGER);
            INSERT INTO ZASSET VALUES (1, 'abc-123', 0);
            INSERT INTO ZASSET VALUES (2, 'DEF-456', NULL);
            INSERT INTO ZASSET VALUES (3, 'trash-789', 1);
            INSERT INTO ZASSET VALUES (4, '', 0);
            """)
        #expect(PhotosLibraryReader.isPhotosLibrary(library))
        let ids = try PhotosLibraryReader.liveAssetUUIDs(in: library)
        #expect(ids == ["ABC-123", "DEF-456"])
    }

    @Test func rejectsForeignFoldersAndMissingDatabases() throws {
        let library = try makeLibrary()
        #expect(!PhotosLibraryReader.isPhotosLibrary(library))

        let file = library.appendingPathComponent("note.photoslibrary")
        try Data("not a bundle".utf8).write(to: file)
        #expect(!PhotosLibraryReader.isPhotosLibrary(file))
        #expect(throws: PhotosLibraryReaderError.notALibrary) {
            try PhotosLibraryReader.liveAssetUUIDs(in: file)
        }
    }

    @Test func reportsUnsupportedSchema() throws {
        let library = try makeLibrary()
        let database = library.appendingPathComponent("database/Photos.sqlite")
        try runSQLite(database, "CREATE TABLE SOMETHINGELSE (Z_PK INTEGER PRIMARY KEY);")
        #expect(throws: PhotosLibraryReaderError.unsupportedSchema) {
            try PhotosLibraryReader.liveAssetUUIDs(in: library)
        }
    }

    @Test func matcherAcceptsSlashSuffixesAndRejectsDifferentLibraries() {
        let expected: Set<String> = ["AAA", "BBB", "CCC", "DDD"]
        #expect(PhotoKitLibraryOpener.matches(
            fetched: ["AAA/L0/001", "BBB/L0/001", "CCC/L0/001", "DDD/L0/001"],
            expected: expected
        ))
        // PhotoKit may omit a burst extra or two: coverage stays high.
        #expect(PhotoKitLibraryOpener.matches(
            fetched: ["AAA/L0/001", "BBB/L0/001", "CCC/L0/001"],
            expected: expected
        ))
        // A different library shares nothing.
        #expect(!PhotoKitLibraryOpener.matches(
            fetched: ["XXX/L0/001", "YYY/L0/001"],
            expected: expected
        ))
        #expect(PhotoKitLibraryOpener.matches(fetched: [], expected: []))
        #expect(!PhotoKitLibraryOpener.matches(fetched: ["AAA/L0/001"], expected: []))
    }
}

import Foundation
import Testing
@testable import KeepersPhotoKit

private func makeSizeDatabase(_ sql: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-sizes-\(UUID().uuidString).sqlite")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [url.path, sql]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return url
}

struct PhotosDatabaseSizeReaderTests {

    private let schema = """
        CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZUUID TEXT, ZUNIFORMTYPEIDENTIFIER TEXT, ZADJUSTMENTSSTATE INTEGER DEFAULT 0);
        CREATE TABLE ZINTERNALRESOURCE (Z_PK INTEGER PRIMARY KEY, ZASSET INTEGER, ZDATALENGTH INTEGER, ZVERSION INTEGER, ZLOCALAVAILABILITY INTEGER, ZTRASHEDSTATE INTEGER, ZRESOURCETYPE INTEGER, ZDATASTORESUBTYPE INTEGER);
        """

    @Test func readsUneditedResourceFootprintsAndSkipsOtherRows() throws {
        let sql = schema + """
            INSERT INTO ZASSET VALUES (1, 'AAA-1', 'public.jpeg', 0);
            INSERT INTO ZINTERNALRESOURCE VALUES (1, 1, 1000, 0, 1, 0, 0, 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (2, 1, 50000, 0, 1, 0, 0, 4);
            INSERT INTO ZINTERNALRESOURCE VALUES (3, 1, 500, 3, 1, 0, 0, 0);
            INSERT INTO ZASSET VALUES (2, 'BBB-2', 'public.heic', 0);
            INSERT INTO ZINTERNALRESOURCE VALUES (4, 2, 2000, 0, 1, 0, 0, 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (5, 2, 3000, 0, 1, 0, 3, 18);
            INSERT INTO ZINTERNALRESOURCE VALUES (6, 2, 9999, 1, 1, 0, 3, 18);
            INSERT INTO ZASSET VALUES (3, 'CCC-3', 'public.jpeg', 0);
            INSERT INTO ZINTERNALRESOURCE VALUES (7, 3, 4000, 0, 1, 0, 0, 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (8, 3, 367, 0, 1, 0, 5, 9);
            INSERT INTO ZASSET VALUES (4, 'DDD-4', 'com.apple.quicktime-movie', 0);
            INSERT INTO ZINTERNALRESOURCE VALUES (9, 4, 5000, 0, 1, 0, 1, 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (10, 4, 699, 0, 1, 0, 5, 22);
            INSERT INTO ZASSET VALUES (5, 'EEE-5', 'public.jpeg', 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (11, 5, 1000, 0, 1, 0, 0, 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (12, 5, 800, 2, 1, 0, 0, 2);
            INSERT INTO ZASSET VALUES (6, 'FFF-6', 'public.jpeg', 0);
            INSERT INTO ZINTERNALRESOURCE VALUES (13, 6, 700, 0, 1, 0, 0, 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (14, 6, 9000, 0, 1, 1, 0, 1);
            INSERT INTO ZINTERNALRESOURCE VALUES (15, 7, 123, 0, 0, 0, 0, 1);
            """
        let url = try makeSizeDatabase(sql)
        defer { try? FileManager.default.removeItem(at: url) }

        let wanted: Set<String> = ["AAA-1", "BBB-2", "CCC-3", "DDD-4", "EEE-5", "FFF-6", "MISSING"]
        let facts = try #require(
            PhotosDatabaseSizeReader.readFacts(fromDatabaseAt: url, wanted: wanted)
        )
        #expect(facts["AAA-1"]?.byteSize == 1000)
        #expect(facts["BBB-2"]?.byteSize == 5000)
        #expect(facts["CCC-3"]?.byteSize == 4367)
        #expect(facts["DDD-4"]?.byteSize == 5699)
        #expect(facts["FFF-6"]?.byteSize == 700)
        #expect(facts["EEE-5"] == nil)
        #expect(facts["MISSING"] == nil)
    }

    @Test func unreadableSchemaFallsBackToNil() throws {
        let url = try makeSizeDatabase("CREATE TABLE SOMETHING_ELSE (Z_PK INTEGER PRIMARY KEY);")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(PhotosDatabaseSizeReader.readFacts(fromDatabaseAt: url, wanted: ["AAA-1"]) == nil)
        #expect(PhotosDatabaseSizeReader.readFacts(
            fromDatabaseAt: url.appendingPathComponent("missing.sqlite"), wanted: ["AAA-1"]
        ) == nil)
    }

    @Test func bareUUIDStripsLibrarySuffixAndNormalizesCase() {
        #expect(PhotosDatabaseSizeReader.bareUUID("aaa-1/L0/001") == "AAA-1")
        #expect(PhotosDatabaseSizeReader.bareUUID("AAA-1") == "AAA-1")
        #expect(PhotosDatabaseSizeReader.bareUUID("") == "")
    }

    @Test func estimateSizesReturnsNothingForNoIdentifiers() async {
        #expect(await PhotoKitEstimateSizes().sizes(for: []).isEmpty)
    }
}

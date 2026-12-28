import Foundation
import Testing
@testable import KeepersPhotoKit

/// Contracts for the persistent Vision print cache: token-matched loads are
/// trusted, a changed library token revalidates each requested photo by its
/// modification stamp (unchanged reused, edited dropped, new derived), and
/// stale files/versions are ignored.
///
/// Runs on the main actor so print derivation degrades to nil instead of
/// asking PhotoKit for fake identifiers, and so the parallel suite does not
/// park cooperative-pool threads behind a sync PhotoKit wait.
@MainActor
struct FeaturePrintCacheTests {

    private struct EntryFixture: Encodable {
        var modified: Double?
        var vector: Data
    }

    private struct CacheFixture: Encodable {
        var version: String
        var libraryChangeToken: String
        var prints: [String: EntryFixture]
    }

    private func vectorData(_ values: [Float]) -> Data {
        var padded = values
        if padded.count < 768 { padded += [Float](repeating: 0, count: 768 - padded.count) }
        return padded.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private func writeCache(_ prints: [String: (modified: Double?, vector: [Float])],
                            token: String, to url: URL) throws {
        var entries: [String: EntryFixture] = [:]
        for (identifier, entry) in prints {
            entries[identifier] = EntryFixture(modified: entry.modified,
                                               vector: vectorData(entry.vector))
        }
        let fixture = CacheFixture(version: FeaturePrintCacheStore.version,
                                   libraryChangeToken: token, prints: entries)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(fixture).write(to: url)
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-prints-\(UUID().uuidString).plist")
    }

    @Test func defaultURLHonoursTheDataDirOverride() {
        let url = FeaturePrintCacheStore.defaultURL(environment: ["KEEPERS_DATA_DIR": "/tmp/keepers-x"])
        #expect(url.path == "/tmp/keepers-x/FeaturePrints.plist")
    }

    @Test func tokenMatchedCacheIsTrustedWithoutStampQueries() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache([
            "a": (10.0, [3]),
            "b": (10.0, [0]),
            "c": (10.0, [0, 4]),
        ], token: "tok-1", to: url)

        final class Counter: @unchecked Sendable {
            var calls = 0
        }
        let counter = Counter()
        let comparer = FeaturePrintComparer(cacheURL: url) { _ in
            counter.calls += 1
            return [:]
        }
        comparer.prepareForLibrary(changeToken: "tok-1")
        comparer.prefetch(["a", "b", "c"])
        #expect(counter.calls == 0, "a matching token trusts the file outright")
        #expect(comparer.distance(between: "a", and: "b") == 3.0)
        #expect(comparer.distance(between: "b", and: "c") == 4.0)
        #expect(comparer.distance(between: "a", and: "c") ?? 0 == 5.0)
    }

    @Test func unchangedPhotosReuseCachedVectorsAfterALibraryChange() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache([
            "a": (1.0, [3]),
            "b": (1.0, [0]),
            "c": (1.0, [0, 4]),
        ], token: "tok-1", to: url)

        final class Queried: @unchecked Sendable {
            var ids: [String] = []
        }
        let queried = Queried()
        let comparer = FeaturePrintComparer(cacheURL: url) { identifiers in
            queried.ids.append(contentsOf: identifiers)
            // a and c unchanged; b was edited (new stamp).
            return ["a": 1.0, "b": 2.0, "c": 1.0]
        }
        comparer.prepareForLibrary(changeToken: "tok-2")
        comparer.prefetch(["a", "b", "c"])

        #expect(queried.ids == ["a", "b", "c"], "only the requested photos are validated")
        #expect(comparer.distance(between: "a", and: "c") ?? 0 == 5.0,
                "unchanged photos keep their cached vectors and answer distances")
        #expect(comparer.distance(between: "b", and: "b") == nil,
                "the edited photo is never served from its stale vector")

        // The refreshed file is labeled with the new token and contains only
        // the validated entries — the edited photo must not have been written.
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let root = try #require(plist as? [String: Any])
        #expect(root["libraryChangeToken"] as? String == "tok-2")
        let prints = try #require(root["prints"] as? [String: Any])
        #expect(Set(prints.keys) == ["a", "c"])
    }

    @Test func refreshedCacheLoadsTrustedOnTheNextLaunch() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache([
            "a": (1.0, [3]),
            "c": (1.0, [0, 4]),
        ], token: "tok-1", to: url)

        let first = FeaturePrintComparer(cacheURL: url) { _ in
            ["a": 1.0, "c": 1.0]
        }
        first.prepareForLibrary(changeToken: "tok-2")
        first.prefetch(["a", "c"])

        final class Counter: @unchecked Sendable {
            var calls = 0
        }
        let counter = Counter()
        let second = FeaturePrintComparer(cacheURL: url) { _ in
            counter.calls += 1
            return [:]
        }
        second.prepareForLibrary(changeToken: "tok-2")
        #expect(counter.calls == 0, "the refreshed file matches the active token")
        #expect(second.distance(between: "a", and: "c") ?? 0 == 5.0)
    }

    @Test func aNewPhotoIsNotInventedFromTheOldCache() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache(["a": (1.0, [3])], token: "tok-1", to: url)

        let comparer = FeaturePrintComparer(cacheURL: url) { _ in
            ["a": 1.0, "new": 1.0]
        }
        comparer.prepareForLibrary(changeToken: "tok-2")
        // "new" has no cached vector; on the main thread derivation degrades
        // to nil, so it stays unknown rather than borrowing another photo's
        // vector.
        comparer.prefetch(["a", "new"])
        #expect(comparer.distance(between: "new", and: "a") == nil)
        #expect(comparer.distance(between: "a", and: "a") == 0.0,
                "the cached photo is still usable")
    }

    @Test func anotherLibraryTokenDoesNotTrustEntriesBeforeValidation() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache(["a": (3.0, [3]), "b": (3.0, [0])], token: "tok-1", to: url)

        let comparer = FeaturePrintComparer(cacheURL: url) { _ in [:] }
        comparer.prepareForLibrary(changeToken: "tok-2")
        // No prefetch: pending entries must not answer a distance call.
        #expect(comparer.distance(between: "a", and: "b") == nil)
    }

    @Test func olderCacheVersionIsIgnored() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var entries: [String: EntryFixture] = [:]
        entries["a"] = EntryFixture(modified: 1.0, vector: vectorData([3]))
        entries["b"] = EntryFixture(modified: 1.0, vector: vectorData([0]))
        let fixture = CacheFixture(version: "vision-featureprint-768-v1",
                                   libraryChangeToken: "tok-1", prints: entries)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(fixture).write(to: url)

        let comparer = FeaturePrintComparer(cacheURL: url) { _ in [:] }
        comparer.prepareForLibrary(changeToken: "tok-1")
        #expect(comparer.distance(between: "a", and: "b") == nil)
    }

    @Test func entriesWithoutAModificationStampAreNotReusedAcrossTokens() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache(["a": (nil, [3]), "b": (nil, [0])], token: "tok-1", to: url)

        let comparer = FeaturePrintComparer(cacheURL: url) { _ in
            ["a": 1.0, "b": 1.0]
        }
        comparer.prepareForLibrary(changeToken: "tok-2")
        comparer.prefetch(["a", "b"])
        #expect(comparer.distance(between: "a", and: "b") == nil)
    }

    @Test func cancelledPrefetchNeitherStampsNorDerives() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }

        final class Counter: @unchecked Sendable {
            var calls = 0
        }
        let counter = Counter()
        let comparer = FeaturePrintComparer(cacheURL: url) { _ in
            counter.calls += 1
            return ["a": 1.0, "b": 1.0]
        }
        comparer.prepareForLibrary(changeToken: "tok-2")
        comparer.prefetch(["a", "b"], isCancelled: { true })
        #expect(counter.calls == 0, "a stopped scan does no further work")
        #expect(comparer.distance(between: "a", and: "b") == nil)
    }
}

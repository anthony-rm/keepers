import Foundation
import KeepersCore
import Testing
@testable import KeepersPhotoKit

/// Contracts for the look-alike hash cache: token-matched files are trusted
/// outright, a changed library revalidates per photo by `modificationDate`,
/// edited/missing photos are re-derived (or dropped), derived hashes persist,
/// and derivation reports batch progress.
struct AHashPrefilterCacheTests {

    private static let nearA: UInt64 = 0
    private static let nearB: UInt64 = 0x3F
    private static let far: UInt64 = 0xFFFF_FFFF_FFFF_FFC0
    /// Far from `nearA`, within 6 bits of `far`.
    private static let editedNearC: UInt64 = 0xFFFF_FFFF_FFFF_FFFC

    private struct EntryFixture: Encodable {
        var modified: Double?
        var hash: Int64
    }

    private struct CacheFixture: Encodable {
        var version: String
        var libraryChangeToken: String
        var hashes: [String: EntryFixture]
    }

    private func writeCache(_ hashes: [String: (modified: Double?, hash: UInt64)],
                            token: String, to url: URL) throws {
        var entries: [String: EntryFixture] = [:]
        for (identifier, entry) in hashes {
            entries[identifier] = EntryFixture(modified: entry.modified,
                                               hash: Int64(bitPattern: entry.hash))
        }
        let fixture = CacheFixture(version: PhotoHashCacheStore.version,
                                   libraryChangeToken: token, hashes: entries)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(fixture).write(to: url)
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-hashes-\(UUID().uuidString).plist")
    }

    @Test func defaultURLHonoursTheDataDirOverride() {
        let url = PhotoHashCacheStore.defaultURL(
            environment: ["KEEPERS_DATA_DIR": "/tmp/keepers-x"])
        #expect(url.path == "/tmp/keepers-x/PhotoHashes.plist")
    }

    @Test func tokenMatchedCacheIsTrustedWithoutStampOrHashWork() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache([
            "a": (10.0, Self.nearA),
            "b": (10.0, Self.nearB),
            "c": (10.0, Self.far),
        ], token: "tok-1", to: url)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let stampCalls = Counter()
        let hashCalls = Counter()
        let prefilter = AHashPrefilter(
            cacheURL: url, workers: 1,
            hashProvider: { _ in hashCalls.bump(); return nil },
            stampProvider: { _ in stampCalls.bump(); return [:] }
        )
        prefilter.prepareForLibrary(changeToken: "tok-1")
        let pairs = prefilter.candidatePairs(for: ["a", "b", "c"])

        #expect(pairs.map { "\($0.0)-\($0.1)" } == ["0-1"])
        #expect(stampCalls.count == 0, "a matching token trusts the file outright")
        #expect(hashCalls.count == 0)
    }

    @Test func changedTokenValidatesStampsAndRehashesOnlyEditedPhotos() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache([
            "a": (1.0, Self.nearA),
            "b": (1.0, Self.nearB),
            "c": (1.0, Self.far),
        ], token: "tok-1", to: url)

        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [String] = []
            private var queriedStamps: [String] = []
            func recordHash(_ id: String) { lock.lock(); stored.append(id); lock.unlock() }
            func recordStamps(_ ids: [String]) { lock.lock(); queriedStamps.append(contentsOf: ids); lock.unlock() }
            var hashed: [String] { lock.lock(); defer { lock.unlock() }; return stored }
            var stamped: [String] { lock.lock(); defer { lock.unlock() }; return queriedStamps }
        }
        let recorder = Recorder()
        let prefilter = AHashPrefilter(
            cacheURL: url, workers: 1,
            hashProvider: { identifier in
                recorder.recordHash(identifier)
                return identifier == "b" ? Self.editedNearC : nil
            },
            stampProvider: { identifiers in
                recorder.recordStamps(identifiers)
                // a and c unchanged; b was edited (new stamp).
                return ["a": 1.0, "b": 2.0, "c": 1.0]
            }
        )
        prefilter.prepareForLibrary(changeToken: "tok-2")
        let pairs = prefilter.candidatePairs(for: ["a", "b", "c"])

        #expect(recorder.stamped == ["a", "b", "c"],
                "only the requested photos are validated")
        #expect(recorder.hashed == ["b"], "unchanged photos keep their cached hashes")
        #expect(pairs.map { "\($0.0)-\($0.1)" } == ["1-2"],
                "the edited photo is measured from its fresh hash, never the stale one")

        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let root = try #require(plist as? [String: Any])
        #expect(root["libraryChangeToken"] as? String == "tok-2")
        let hashes = try #require(root["hashes"] as? [String: Any])
        #expect(Set(hashes.keys) == ["a", "b", "c"])
        let bEntry = try #require(hashes["b"] as? [String: Any])
        #expect((bEntry["hash"] as? NSNumber)?.int64Value
                == Int64(bitPattern: Self.editedNearC))
        #expect((bEntry["modified"] as? NSNumber)?.doubleValue == 2.0)
    }

    @Test func deletedPhotosDropOutAndUnhashableOnesStayUncached() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCache([
            "a": (1.0, Self.nearA),
            "b": (1.0, Self.nearB),
            "c": (1.0, Self.far),
        ], token: "tok-1", to: url)

        final class HashCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var _ids: [String] = []
            func hit(_ id: String) { lock.lock(); _ids.append(id); lock.unlock() }
            var ids: [String] { lock.lock(); defer { lock.unlock() }; return _ids }
        }
        let hashCounter = HashCounter()
        let prefilter = AHashPrefilter(
            cacheURL: url, workers: 1,
            hashProvider: { identifier in
                hashCounter.hit(identifier)
                return nil   // asset gone from the library: nothing to hash
            },
            stampProvider: { _ in
                // b is gone; a and c unchanged.
                ["a": 1.0, "c": 1.0]
            }
        )
        prefilter.prepareForLibrary(changeToken: "tok-2")
        let pairs = prefilter.candidatePairs(for: ["a", "b", "c"])

        // The unhashable b pairs fail-open with everything around it.
        #expect(pairs.map { "\($0.0)-\($0.1)" } == ["0-1", "1-2"])
        #expect(hashCounter.ids == ["b"])

        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let root = try #require(plist as? [String: Any])
        let hashes = try #require(root["hashes"] as? [String: Any])
        #expect(Set(hashes.keys) == ["a", "c"],
                "the stale/deleted entry is never written under the new token")

        // A second call retries the unhashable photo rather than caching nil.
        _ = prefilter.candidatePairs(for: ["a", "b", "c"])
        #expect(hashCounter.ids == ["b", "b"])
    }

    @Test func derivedHashesPersistAndReloadTrustedOnTheNextLaunch() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }

        final class HashCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var _ids: [String] = []
            func hit(_ id: String) { lock.lock(); _ids.append(id); lock.unlock() }
            var ids: [String] { lock.lock(); defer { lock.unlock() }; return _ids }
        }
        let firstHashes = HashCounter()
        let first = AHashPrefilter(
            cacheURL: url, workers: 1,
            hashProvider: { identifier in
                firstHashes.hit(identifier)
                switch identifier {
                case "a": return Self.nearA
                case "b": return Self.nearB
                default: return Self.far
                }
            },
            stampProvider: { identifiers in
                Dictionary(uniqueKeysWithValues: identifiers.map { ($0, 1.0) })
            }
        )
        first.prepareForLibrary(changeToken: "tok-1")
        let firstPairs = first.candidatePairs(for: ["a", "b", "c"])
        #expect(firstPairs.map { "\($0.0)-\($0.1)" } == ["0-1"])
        #expect(firstHashes.ids.sorted() == ["a", "b", "c"])

        final class CallCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let reloadStamps = CallCounter()
        let reloadHashes = CallCounter()
        let second = AHashPrefilter(
            cacheURL: url, workers: 1,
            hashProvider: { _ in reloadHashes.bump(); return nil },
            stampProvider: { _ in reloadStamps.bump(); return [:] }
        )
        second.prepareForLibrary(changeToken: "tok-1")
        let secondPairs = second.candidatePairs(for: ["a", "b", "c"])
        #expect(secondPairs.map { "\($0.0)-\($0.1)" } == ["0-1"])
        #expect(reloadStamps.count == 0)
        #expect(reloadHashes.count == 0)
    }

    @Test func derivationReportsBatchProgress() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }

        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var _events: [ComparerProgress] = []
            func append(_ progress: ComparerProgress) { lock.lock(); _events.append(progress); lock.unlock() }
            var events: [ComparerProgress] { lock.lock(); defer { lock.unlock() }; return _events }
        }
        let recorder = Recorder()
        let prefilter = AHashPrefilter(
            cacheURL: url, workers: 1,
            hashProvider: { _ in Self.nearA },
            stampProvider: { identifiers in
                Dictionary(uniqueKeysWithValues: identifiers.map { ($0, 1.0) })
            }
        )
        prefilter.setProgressHandler { recorder.append($0) }
        prefilter.prepareForLibrary(changeToken: "tok-1")
        _ = prefilter.candidatePairs(for: ["a", "b", "c", "d"])

        let events = recorder.events
        #expect(events.first == ComparerProgress(completed: 0, total: 4))
        #expect(events.last == ComparerProgress(completed: 4, total: 4))
        #expect(events.allSatisfy { $0.total == 4 })
        #expect(events.map(\.completed) == events.map(\.completed).sorted())
    }
}

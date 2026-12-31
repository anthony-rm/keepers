import Foundation
import Testing
@testable import KeepersPhotoKit

/// A print derivation interrupted mid-pass must keep what it saved and resume
/// from the checkpoint: the next run reuses the stored vectors and asks only
/// for the photos that were never measured.
private func resumeVector(for identifier: String) -> [Float]? {
    guard identifier.hasPrefix("p"), let index = Int(identifier.dropFirst()) else { return nil }
    var values = [Float](repeating: 0, count: 768)
    values[0] = Float(index)
    return values
}

@MainActor
struct FeaturePrintResumeTests {

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        private var cancelled = false

        func record(_ identifier: String) {
            lock.lock()
            stored.append(identifier)
            lock.unlock()
        }

        var identifiers: [String] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-resume-\(UUID().uuidString).plist")
    }

    private func cachedPrints(at url: URL) throws -> (token: String, ids: Set<String>) {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let root = try #require(plist as? [String: Any])
        let token = try #require(root["libraryChangeToken"] as? String)
        let prints = try #require(root["prints"] as? [String: Any])
        return (token, Set(prints.keys))
    }

    @Test func interruptedPassResumesOnlyTheUnmeasuredPhotos() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let identifiers = (1...10).map { "p\($0)" }
        let stamps = Dictionary(uniqueKeysWithValues: identifiers.map { ($0, 1.0) })

        let first = Recorder()
        let comparer = FeaturePrintComparer(
            cacheURL: url, workers: 1,
            vectorProvider: { identifier in
                first.record(identifier)
                if first.identifiers.count >= 4 { first.cancel() }
                return resumeVector(for: identifier)
            },
            stampProvider: { _ in stamps }
        )
        comparer.prepareForLibrary(changeToken: "tok-1")
        comparer.prefetch(identifiers, isCancelled: { first.isCancelled })

        #expect(first.identifiers.count == 4, "Stop takes effect between photos")
        let saved = try cachedPrints(at: url)
        #expect(saved.token == "tok-1")
        #expect(saved.ids == Set(first.identifiers), "the checkpoint holds exactly what was derived")

        let second = Recorder()
        let resumed = FeaturePrintComparer(
            cacheURL: url, workers: 1,
            vectorProvider: { identifier in
                second.record(identifier)
                return resumeVector(for: identifier)
            },
            stampProvider: { _ in stamps }
        )
        resumed.prepareForLibrary(changeToken: "tok-1")
        resumed.prefetch(identifiers)

        let measured = Set(first.identifiers)
        let remaining = Set(identifiers).subtracting(measured)
        #expect(Set(second.identifiers) == remaining,
                "the next run derives only the photos missing from the checkpoint")
        #expect(resumed.distance(between: "p1", and: "p2") == 1.0)
        #expect(resumed.distance(between: "p5", and: "p10") ?? 0 == 5.0)
        #expect(try cachedPrints(at: url).ids == Set(identifiers))
    }

    @Test func resumedCheckpointSurvivesALibraryTokenChangeByStamp() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let identifiers = (1...6).map { "p\($0)" }
        let stamps = Dictionary(uniqueKeysWithValues: identifiers.map { ($0, 7.0) })

        let first = Recorder()
        let comparer = FeaturePrintComparer(
            cacheURL: url, workers: 1,
            vectorProvider: { identifier in
                first.record(identifier)
                if first.identifiers.count >= 2 { first.cancel() }
                return resumeVector(for: identifier)
            },
            stampProvider: { _ in stamps }
        )
        comparer.prepareForLibrary(changeToken: "tok-1")
        comparer.prefetch(identifiers, isCancelled: { first.isCancelled })
        #expect(first.identifiers.count == 2)

        // Photos advanced its token while the scan was interrupted: the saved
        // prints are revalidated by their modification stamp, not re-derived.
        let second = Recorder()
        let resumed = FeaturePrintComparer(
            cacheURL: url, workers: 1,
            vectorProvider: { identifier in
                second.record(identifier)
                return resumeVector(for: identifier)
            },
            stampProvider: { _ in stamps }
        )
        resumed.prepareForLibrary(changeToken: "tok-2")
        resumed.prefetch(identifiers)
        #expect(Set(second.identifiers) == Set(identifiers).subtracting(first.identifiers))
        #expect(resumed.distance(between: "p1", and: "p6") ?? 0 == 5.0)
        let saved = try cachedPrints(at: url)
        #expect(saved.token == "tok-2")
        #expect(saved.ids == Set(identifiers))
    }
}

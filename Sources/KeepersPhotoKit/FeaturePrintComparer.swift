import AppKit
import Foundation
import KeepersCore
import Photos
import Vision

/// Persistent store for derived Vision feature prints.
///
/// Print derivation waits mostly on PhotoKit image delivery: ~2–3 minutes for
/// the 6.7k photos in the reference 11k-asset library. The vectors themselves
/// are tiny (768 Float32 = 3 KB) and deterministic for a given frame, so the
/// cache stores one entry per photo — vector plus the asset's
/// `modificationDate` — rather than one opaque library-wide blob.
///
/// A library change advances the persistent change token, but the cache then
/// validates each requested photo against its current `modificationDate`:
/// unchanged photos keep their vector, new or edited photos are re-derived,
/// deleted photos fall out. On the reference library adding a handful of
/// photos costs a handful of print derivations instead of all 6.7k.
public enum FeaturePrintCacheStore {
    /// Bump when the frame source or print request changes; older files are
    /// ignored rather than mixed with new measurements.
    public static let version = "vision-featureprint-768-v2-incremental"

    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let base = GroupingCacheStore.defaultStore(environment: environment)
            .fileURL.deletingLastPathComponent()
        return base.appendingPathComponent("FeaturePrints.plist")
    }
}

private struct FeaturePrintCacheEntry: Codable {
    /// The asset's `modificationDate` (seconds since 1970) when the vector was
    /// derived; nil means the stamp could not be read and the entry is only
    /// trusted while the file's library token matches.
    var modified: Double?
    var vector: Data
}

private struct FeaturePrintCacheFile: Codable {
    var version: String
    var libraryChangeToken: String
    var prints: [String: FeaturePrintCacheEntry]
}

/// The Vision feature-print comparer behind `ImageComparer`.
///
/// Prints are 768-float vectors (the `VNGenerateImageFeaturePrintRequest`
/// observation data), stored as vectors rather than observations so they can
/// be written to disk and compared with a plain Euclidean distance — pinned
/// equal to `VNFeaturePrintObservation.computeDistance` by the 2026-12-21
/// probe (0.3781979 vs 0.37819788).
///
/// Distances are memoized per identifier pair — the grouping run asks only
/// for in-group pairs, so a session-sized table is bounded by the group
/// sizes, not the library size. Derived vectors are cached on disk when a
/// `cacheURL` is supplied, and survive library changes for unchanged photos.
public final class FeaturePrintComparer: ImageComparer, @unchecked Sendable {
    typealias StampProvider = @Sendable ([String]) -> [String: Double]
    /// Test seam: derive a print without touching PhotoKit or Vision.
    typealias VectorProvider = @Sendable (String) -> [Float]?

    private struct PendingEntry {
        let vector: [Float]
        let stamp: Double?
    }

    private var distances: [String: Float] = [:]
    /// Vectors trusted for the active library snapshot.
    private var vectors: [String: [Float]] = [:]
    /// The modification stamp each trusted vector was derived/validated from.
    private var stamps: [String: Double] = [:]
    /// Vectors from an earlier snapshot waiting for stamp validation.
    private var pending: [String: PendingEntry] = [:]
    private var activeToken: String?
    private var prepared = false
    private var progressHandler: (@Sendable (ComparerProgress) -> Void)?
    private var lastProgressReport = Date.distantPast
    private let cacheURL: URL?
    private let workers: Int
    private let stampProvider: StampProvider
    private let vectorProvider: VectorProvider?
    private let lock = NSLock()
    private let saveGate = NSLock()
    /// Serializes cache writes so an older checkpoint never lands last.
    private let saveLock = NSLock()
    private var lastIncrementalSave = Date.distantPast

    /// Automatic worker count: leave two cores for the UI and the rest of
    /// the system, capped at six. Measured cold on the 8-core reference Mac:
    /// 1 worker 153 s, 2 → 53 s, 3 → 39 s, 4 → 31 s, 6 → 30 s.
    public static var defaultWorkers: Int {
        max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    public convenience init(cacheURL: URL? = nil, workers: Int = 0) {
        self.init(cacheURL: cacheURL,
                  workers: workers > 0 ? workers : FeaturePrintComparer.defaultWorkers,
                  vectorProvider: nil,
                  stampProvider: FeaturePrintComparer.libraryStamps)
    }

    init(cacheURL: URL?, workers: Int = 0,
         vectorProvider: VectorProvider? = nil,
         stampProvider: @escaping StampProvider) {
        self.cacheURL = cacheURL
        self.workers = max(1, workers > 0 ? workers : FeaturePrintComparer.defaultWorkers)
        self.vectorProvider = vectorProvider
        self.stampProvider = stampProvider
    }

    /// Install the batch-progress callback used to show "Measuring your
    /// photos — about 30 seconds left" while prints are derived off-main.
    public func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?) {
        lock.lock()
        progressHandler = handler
        lastProgressReport = .distantPast
        lock.unlock()
    }

    // MARK: - ImageComparer

    /// Switch to a library snapshot. A new token clears pair distances and
    /// demotes the current vectors to *pending*: they are reused only after
    /// `prefetch` confirms the photo's `modificationDate` is unchanged. When
    /// the cache file already belongs to this token (the common relaunch),
    /// its entries load straight into the trusted set.
    public func prepareForLibrary(changeToken: String?) {
        lock.lock()
        if prepared && activeToken == changeToken {
            lock.unlock()
            return
        }
        let wasPrepared = prepared
        activeToken = changeToken
        prepared = true
        distances.removeAll(keepingCapacity: true)
        if wasPrepared {
            for (identifier, vector) in vectors {
                pending[identifier] = PendingEntry(vector: vector, stamp: stamps[identifier])
            }
        } else {
            pending.removeAll(keepingCapacity: true)
        }
        vectors.removeAll(keepingCapacity: true)
        stamps.removeAll(keepingCapacity: true)
        lock.unlock()

        guard let changeToken, let cacheURL,
              let data = try? Data(contentsOf: cacheURL),
              let file = try? PropertyListDecoder().decode(FeaturePrintCacheFile.self, from: data),
              file.version == FeaturePrintCacheStore.version
        else { return }

        var decoded: [(String, [Float], Double?)] = []
        decoded.reserveCapacity(file.prints.count)
        for (identifier, entry) in file.prints {
            guard let vector = Self.vector(from: entry.vector) else { continue }
            decoded.append((identifier, vector, entry.modified))
        }

        lock.lock()
        guard activeToken == changeToken else { lock.unlock(); return }
        if file.libraryChangeToken == changeToken {
            for (identifier, vector, stamp) in decoded where vectors[identifier] == nil {
                vectors[identifier] = vector
                if let stamp { stamps[identifier] = stamp }
            }
            pending.removeAll(keepingCapacity: true)
        } else {
            // The library moved on since the file was written: every entry is
            // a candidate for reuse, not a trusted measurement. Entries
            // without a stamp cannot be validated and are discarded.
            for (identifier, vector, stamp) in decoded {
                guard let stamp, pending[identifier] == nil else { continue }
                pending[identifier] = PendingEntry(vector: vector, stamp: stamp)
            }
            pending = pending.filter { $0.value.stamp != nil }
        }
        lock.unlock()
    }

    /// Revalidate pending vectors against the library's current
    /// `modificationDate` stamps, then derive only what is still missing.
    ///
    /// Only the requested identifiers are checked: unchanged photos keep
    /// their cached vectors, edited or deleted ones are dropped, new ones are
    /// derived. Safe to call on the main thread — stamp reads are quick and
    /// derivation itself refuses to block the main thread (it degrades to
    /// uncomparable there; the real grouping pass runs off-main).
    public func prefetch(_ identifiers: [String]) {
        prefetch(identifiers, isCancelled: { false })
    }

    /// Derive only what is missing, stopping between photos when the scan is
    /// cancelled. Measured photos are persisted progressively so a pass cut
    /// short (Stop, quit, crash) resumes instead of starting over.
    public func prefetch(_ identifiers: [String], isCancelled: @Sendable () -> Bool) {
        // Derivation waits for every worker before returning, so the check
        // may safely be handed to the worker queues for the duration of this
        // call.
        withoutActuallyEscaping(isCancelled) { cancellable in
            performPrefetch(identifiers, isCancelled: cancellable)
        }
    }

    private func performPrefetch(_ identifiers: [String],
                                 isCancelled: @escaping @Sendable () -> Bool) {
        guard !identifiers.isEmpty, !isCancelled() else { return }
        lock.lock()
        var seen = Set<String>()
        var pendingIds: [String] = []
        var missingIds: [String] = []
        for identifier in identifiers where seen.insert(identifier).inserted {
            if vectors[identifier] == nil {
                if pending[identifier] != nil {
                    pendingIds.append(identifier)
                } else {
                    missingIds.append(identifier)
                }
            }
        }
        lock.unlock()
        guard !pendingIds.isEmpty || !missingIds.isEmpty else { return }

        let current = stampProvider(pendingIds + missingIds)

        var promoted = 0
        var toDerive: [String] = []
        lock.lock()
        for identifier in pendingIds {
            guard let entry = pending.removeValue(forKey: identifier) else { continue }
            if let stamp = entry.stamp, let now = current[identifier],
               abs(now - stamp) < 0.001 {
                if vectors[identifier] == nil {
                    vectors[identifier] = entry.vector
                    stamps[identifier] = now
                    promoted += 1
                }
            } else {
                toDerive.append(identifier)
            }
        }
        lock.unlock()
        toDerive.append(contentsOf: missingIds)

        var derived = 0
        if !toDerive.isEmpty, !isCancelled() {
            let batchTotal = toDerive.count
            reportProgress(completed: 0, total: batchTotal, force: true)
            derived = deriveAll(toDerive, stamps: current,
                                isCancelled: isCancelled) { [weak self] done in
                self?.reportProgress(completed: done, total: batchTotal)
                self?.maybeSaveCache()
            }
            reportProgress(completed: derived, total: batchTotal, force: true)
        }

        if promoted > 0 || derived > 0 {
            saveCache()
        }
    }

    public func distance(between first: String, and second: String) -> Float? {
        let key = first < second ? "\(first)|\(second)" : "\(second)|\(first)"
        lock.lock()
        if let known = distances[key] {
            lock.unlock()
            return known
        }
        lock.unlock()

        guard let a = vector(for: first), let b = vector(for: second) else { return nil }
        guard a.count == b.count else { return nil }   // uncomparable, not "different"
        var sum: Float = 0
        for index in 0..<a.count {
            let diff = a[index] - b[index]
            sum += diff * diff
        }
        let d = sum.squareRoot()
        lock.lock()
        distances[key] = d
        lock.unlock()
        return d
    }

    // MARK: - Derivation

    /// Throttled progress report to the flow (at most ~10 Hz, always the
    /// first and last tick of a batch). The handler runs outside the lock so
    /// it can hop to the main actor without stalling derivation workers.
    private func reportProgress(completed: Int, total: Int, force: Bool = false) {
        guard total > 0 else { return }
        lock.lock()
        let handler = progressHandler
        let now = Date()
        let due = force || completed == 0 || completed >= total
            || now.timeIntervalSince(lastProgressReport) >= 0.1
        if due { lastProgressReport = now }
        lock.unlock()
        guard due, let handler else { return }
        handler(ComparerProgress(completed: min(completed, total), total: total))
    }

    /// Derive every missing vector, optionally spread over `workers` utility
    /// queues. Concurrency is bounded and optional: PhotoKit image delivery
    /// dominates, and more workers only help while the request pipeline is
    /// not saturated. On the main thread (tests, defensive callers) it stays
    /// strictly serial and derivation degrades to nil.
    private func deriveAll(_ identifiers: [String], stamps: [String: Double],
                           isCancelled: @escaping @Sendable () -> Bool = { false },
                           onProgress: @escaping @Sendable (Int) -> Void) -> Int {
        guard !identifiers.isEmpty else { return 0 }
        let workerCount = Thread.isMainThread ? 1 : min(max(1, workers), identifiers.count)
        if workerCount == 1 {
            var count = 0
            for identifier in identifiers {
                if isCancelled() { break }
                let stored = autoreleasepool {
                    storeDerived(identifier, stamp: stamps[identifier],
                                 isCancelled: isCancelled)
                }
                if stored {
                    count += 1
                    onProgress(count)
                }
            }
            return count
        }
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() -> Int {
                lock.lock(); value += 1; let now = value; lock.unlock()
                return now
            }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let counter = Counter()
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .utility)
        for worker in 0..<workerCount {
            group.enter()
            queue.async { [weak self] in
                guard let self else { group.leave(); return }
                var index = worker
                while index < identifiers.count {
                    if isCancelled() { break }
                    let identifier = identifiers[index]
                    // One pool per photo: this block runs for the whole batch,
                    // and the frames are IOSurface-backed. Without a drain
                    // they pile up to the per-process limit (16,384) and Core
                    // Image crashes inside Vision.
                    let stored = autoreleasepool {
                        self.storeDerived(identifier, stamp: stamps[identifier],
                                          isCancelled: isCancelled)
                    }
                    if stored {
                        onProgress(counter.increment())
                    }
                    index += workerCount
                }
                group.leave()
            }
        }
        group.wait()
        return counter.count
    }

    /// Derive one vector and store it under the active snapshot. Only stamps
    /// when the asset exists and reports a date; an unstamped vector is
    /// trusted for this snapshot only.
    private func storeDerived(_ identifier: String, stamp: Double?,
                              isCancelled: @escaping @Sendable () -> Bool = { false }) -> Bool {
        guard let vector = deriveVector(identifier, isCancelled: isCancelled) else { return false }
        lock.lock()
        if vectors[identifier] == nil {
            vectors[identifier] = vector
            if let stamp { stamps[identifier] = stamp }
        }
        lock.unlock()
        return true
    }

    /// Feature prints are derived from a 768 px, exactly-resized frame — not
    /// the 240 px `.fast` default a display thumbnail uses. The print is the
    /// measurement; feeding it a small, cheaply-resized thumbnail measurably
    /// smears the distances (the 2026-11-12 calibration's median in-group
    /// distance of 0.80 is the smear, not the population), and thresholds
    /// tuned on smeared measurements are guesses. Whole frame (`.fit`): the
    /// print must see the full composition, never a display crop.
    private static let printPixelSize: CGFloat = 768

    /// Vector for one photo, from the trusted set or derived on demand.
    private func vector(for identifier: String) -> [Float]? {
        lock.lock()
        if let known = vectors[identifier] {
            lock.unlock()
            return known
        }
        lock.unlock()

        guard let vector = deriveVector(identifier) else { return nil }
        lock.lock()
        if vectors[identifier] == nil { vectors[identifier] = vector }
        let stored = vectors[identifier]
        lock.unlock()
        return stored
    }

    /// Prints tolerate a slow iCloud download; they must not wait forever on
    /// one that never arrives.
    private static let printRequestTimeout: TimeInterval = 90

    /// Fetch and print one photo. Derived from a full-resolution-enough frame
    /// — no original-file IO, but a real measurement source rather than the
    /// review's leftover thumbnail.
    private func deriveVector(_ identifier: String,
                              isCancelled: @escaping @Sendable () -> Bool = { false }) -> [Float]? {
        if let vectorProvider { return vectorProvider(identifier) }
        guard let nsImage = blockingPrintFrame(identifier, isCancelled: isCancelled),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        do {
            let request = VNGenerateImageFeaturePrintRequest()
            try VNImageRequestHandler(cgImage: cgImage).perform([request])
            guard let observation = request.results?.first as? VNFeaturePrintObservation
            else { return nil }
            guard let data = Self.floatData(of: observation) else { return nil }
            return Self.vector(from: data)
        } catch {
            return nil
        }
    }

    /// The observation's raw bytes as little-endian Float32 data; nil if the
    /// element type is not what the cache format stores.
    private static func floatData(of observation: VNFeaturePrintObservation) -> Data? {
        guard observation.elementType == .float else { return nil }
        let data = observation.data as Data
        guard data.count == observation.elementCount * MemoryLayout<Float>.size else { return nil }
        return data
    }

    private static func vector(from data: Data) -> [Float]? {
        guard data.count % MemoryLayout<Float>.size == 0 else { return nil }
        let vector: [Float] = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard !vector.isEmpty, vector.count == 768 else { return nil }
        return vector
    }

    private static func data(from vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Current `modificationDate` stamps for the requested assets, read in
    /// chunks through PhotoKit fetches. Missing identifiers mean the asset is
    /// gone or has no modification date.
    private static let libraryStamps: StampProvider = { PhotoAssetStamps.fetch($0) }

    // MARK: - Persistence

    /// A slow first pass must not lose its work: a cache write at most every
    /// few seconds means a quit or crash mid-pass still keeps what was
    /// measured, and the next launch resumes from there.
    private func maybeSaveCache() {
        saveGate.lock()
        let due = Date().timeIntervalSince(lastIncrementalSave) >= 5
        if due { lastIncrementalSave = Date() }
        saveGate.unlock()
        if due { saveCache() }
    }

    /// Write the trusted set for the active token: validated old vectors plus
    /// whatever was derived this pass. Pending (unvalidated) entries are not
    /// written, so a stale vector can never enter a file labeled with the new
    /// token. No token means no file — an unkeyed snapshot is not persisted.
    private func saveCache() {
        guard let cacheURL else { return }
        saveLock.lock()
        defer { saveLock.unlock() }
        lock.lock()
        guard let token = activeToken, !vectors.isEmpty else {
            lock.unlock()
            return
        }
        var entries: [String: FeaturePrintCacheEntry] = [:]
        entries.reserveCapacity(vectors.count)
        for (identifier, vector) in vectors {
            entries[identifier] = FeaturePrintCacheEntry(
                modified: stamps[identifier], vector: Self.data(from: vector))
        }
        lock.unlock()

        let file = FeaturePrintCacheFile(
            version: FeaturePrintCacheStore.version,
            libraryChangeToken: token,
            prints: entries)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let encoded = try? encoder.encode(file) else { return }
        do {
            try FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoded.write(to: cacheURL, options: .atomic)
        } catch {
            // A cache that cannot be written only costs re-derivation later.
        }
    }

    /// The comparer's synchronous contract vs. an async thumbnail store.
    /// `withCheckedContinuation` would require this whole method async, which
    /// the `ImageComparer` protocol does not allow — so the call hops to a
    /// utility queue and blocks there. Callers run off-main (the grouping run
    /// is a background task), and the main thread never waits on this.
    private func blockingPrintFrame(_ identifier: String,
                                    isCancelled: @Sendable () -> Bool) -> NSImage? {
        // Never block the main thread: a missing print degrades to
        // "uncomparable", which is the fail-safe direction.
        if Thread.isMainThread { return nil }

        let semaphore = DispatchSemaphore(value: 0)
        let cancellation = ImageLoadCancellation()
        // A class box avoids the captured-var mutation warning; only this
        // stack writes it, on one queue, so no race exists in practice.
        final class Box: @unchecked Sendable {
            var image: NSImage?
        }
        let box = Box()
        DispatchQueue.global(qos: .utility).async {
            let group = DispatchGroup()
            group.enter()
            Task {
                // .aspectFit pinned: the feature print must see the
                // whole frame, not the tiles' center crop — the screenshot
                // pass's clustering depends on it.
                box.image = await ThumbnailStore.image(
                    for: identifier, pixelSize: Self.printPixelSize,
                    fit: .fit, resize: .exact,
                    timeout: Self.printRequestTimeout,
                    cancellation: cancellation)
                group.leave()
            }
            group.wait()
            semaphore.signal()
        }
        // Poll instead of waiting unbounded so Stop withdraws the pending
        // request (and returns this worker) within a fraction of a second.
        while semaphore.wait(timeout: .now() + 0.2) == .timedOut {
            if isCancelled() {
                cancellation.cancel()
                return nil
            }
        }
        return box.image
    }
}

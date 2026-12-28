import AppKit
import CoreGraphics
import Foundation
import KeepersCore
import Photos

/// Persistent cache of the look-alike prefilter's 8×8 average hashes.
///
/// Hashing every leftover photo is one PhotoKit thumbnail request per photo,
/// which dominated every look-alike pass (and every sensitivity change that
/// re-ran it) when it was re-derived from scratch. A 64-bit hash is
/// deterministic for a given frame, so it is stored per photo next to the
/// Vision prints — keyed by `modificationDate` so a library change validates
/// only what it must and an edited photo is re-hashed.
public enum PhotoHashCacheStore {
    public static let version = "ahash-64-v1-cached"

    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let base = GroupingCacheStore.defaultStore(environment: environment)
            .fileURL.deletingLastPathComponent()
        return base.appendingPathComponent("PhotoHashes.plist")
    }
}

private struct PhotoHashCacheEntry: Codable {
    var modified: Double?
    /// `UInt64(bitPattern:)` so plist numbers never have to carry a value
    /// above `Int64.max`.
    var hash: Int64
}

private struct PhotoHashCacheFile: Codable {
    var version: String
    var libraryChangeToken: String
    var hashes: [String: PhotoHashCacheEntry]
}

/// The look-alike pass's prefilter: a 64-bit average hash (aHash) per photo.
///
/// Same-file copies render nearly identical 8×8 grayscale thumbnails, so
/// their hashes differ in a handful of bits; unrelated photos differ in
/// roughly half. All-pairs Hamming distance over UInt64s is millions of
/// popcounts — milliseconds at library scale — so the pass can afford to
/// hand only plausible pairs to the Vision comparer. Re-composed screens
/// (re-cropped, re-rendered UI) are hash-resistant: that population stays
/// with the screenshot pass, which deliberately has no prefilter.
///
/// Hashes are persisted per photo (keyed on `modificationDate`) and missing
/// ones are derived on a bounded worker pool, so a relaunch or a sensitivity
/// change re-pairs from memory in milliseconds instead of re-requesting a
/// thumbnail for every leftover photo one by one.
public final class AHashPrefilter: PairPrefilter, @unchecked Sendable {
    typealias HashProvider = @Sendable (String) -> UInt64?
    typealias StampProvider = @Sendable ([String]) -> [String: Double]

    private struct PendingEntry {
        let hash: UInt64
        let stamp: Double?
    }

    /// Pairs within this Hamming distance are candidates. 6 of 64 bits is
    /// deliberately loose — the prefilter only bounds the Vision work; the
    /// print distance makes the real decision. False positives cost one
    /// measurement; false negatives would be missed duplicates, so the
    /// margin leans wide.
    private let maxHamming: Int
    private let cacheURL: URL?
    private let workers: Int
    private let hashProvider: HashProvider
    private let stampProvider: StampProvider
    private let assetPreloader: (@Sendable ([String]) -> Void)?
    private let refusesMainThread: Bool
    private let lock = NSLock()
    private var hashes: [String: UInt64] = [:]
    private var stamps: [String: Double] = [:]
    private var pending: [String: PendingEntry] = [:]
    private var activeToken: String?
    private var prepared = false
    private var progressHandler: (@Sendable (ComparerProgress) -> Void)?
    private var lastProgressReport = Date.distantPast

    /// Automatic worker count, matching `FeaturePrintComparer.defaultWorkers`:
    /// leave two cores for the UI and the system, capped at six.
    public static var defaultWorkers: Int {
        max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    public convenience init(maxHamming: Int = 6) {
        self.init(maxHamming: maxHamming,
                  cacheURL: PhotoHashCacheStore.defaultURL(),
                  workers: 0,
                  hashProvider: { PhotoHashFrameLoader.shared.hash(of: $0) },
                  stampProvider: { PhotoAssetStamps.fetch($0) },
                  assetPreloader: { PhotoHashFrameLoader.shared.preload($0) },
                  refusesMainThread: true)
    }

    init(maxHamming: Int = 6, cacheURL: URL?, workers: Int = 0,
         hashProvider: @escaping HashProvider,
         stampProvider: @escaping StampProvider,
         assetPreloader: (@Sendable ([String]) -> Void)? = nil,
         refusesMainThread: Bool = false) {
        self.maxHamming = maxHamming
        self.cacheURL = cacheURL
        self.workers = max(1, workers > 0 ? workers : AHashPrefilter.defaultWorkers)
        self.hashProvider = hashProvider
        self.stampProvider = stampProvider
        self.assetPreloader = assetPreloader
        self.refusesMainThread = refusesMainThread
    }

    public func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?) {
        lock.lock()
        progressHandler = handler
        lastProgressReport = .distantPast
        lock.unlock()
    }

    // MARK: - Library snapshot cache

    /// Switch to a library snapshot. A new token demotes the current hashes to
    /// *pending*: they are reused only after `modificationDate` confirms the
    /// photo is unchanged. A cache file already written under this token is
    /// trusted outright.
    public func prepareForLibrary(changeToken: String?) {
        lock.lock()
        if prepared && activeToken == changeToken {
            lock.unlock()
            return
        }
        let wasPrepared = prepared
        activeToken = changeToken
        prepared = true
        if wasPrepared {
            for (identifier, hash) in hashes {
                pending[identifier] = PendingEntry(hash: hash, stamp: stamps[identifier])
            }
        } else {
            pending.removeAll(keepingCapacity: true)
        }
        hashes.removeAll(keepingCapacity: true)
        stamps.removeAll(keepingCapacity: true)
        lock.unlock()

        guard let changeToken, let cacheURL,
              let data = try? Data(contentsOf: cacheURL),
              let file = try? PropertyListDecoder().decode(PhotoHashCacheFile.self, from: data),
              file.version == PhotoHashCacheStore.version
        else { return }

        var decoded: [(String, UInt64, Double?)] = []
        decoded.reserveCapacity(file.hashes.count)
        for (identifier, entry) in file.hashes {
            decoded.append((identifier, UInt64(bitPattern: entry.hash), entry.modified))
        }

        lock.lock()
        guard activeToken == changeToken else { lock.unlock(); return }
        if file.libraryChangeToken == changeToken {
            for (identifier, hash, stamp) in decoded where hashes[identifier] == nil {
                hashes[identifier] = hash
                if let stamp { stamps[identifier] = stamp }
            }
            pending.removeAll(keepingCapacity: true)
        } else {
            for (identifier, hash, stamp) in decoded {
                guard let stamp, pending[identifier] == nil else { continue }
                pending[identifier] = PendingEntry(hash: hash, stamp: stamp)
            }
        }
        lock.unlock()
    }

    // MARK: - PairPrefilter

    public func candidatePairs(for identifiers: [String]) -> [(Int, Int)] {
        candidatePairs(for: identifiers, isCancelled: { false })
    }

    public func candidatePairs(for identifiers: [String],
                               isCancelled: @Sendable () -> Bool) -> [(Int, Int)] {
        guard identifiers.count >= 2 else { return [] }
        if refusesMainThread && Thread.isMainThread { return [] }

        return withoutActuallyEscaping(isCancelled) { escapable in
            candidatePairsImpl(for: identifiers, isCancelled: escapable)
        }
    }

    private func candidatePairsImpl(for identifiers: [String],
                                    isCancelled: @escaping @Sendable () -> Bool) -> [(Int, Int)] {
        resolveHashes(for: identifiers, isCancelled: isCancelled)
        if isCancelled() { return [] }

        lock.lock()
        let resolved = hashes
        lock.unlock()
        let ordered: [UInt64?] = identifiers.map { resolved[$0] }
        return Self.pairs(hashes: ordered, maxHamming: maxHamming, isCancelled: isCancelled)
    }

    /// Make sure every requested identifier has a trusted hash. Pending entries
    /// are validated against their `modificationDate`; everything else is
    /// derived on the worker pool.
    private func resolveHashes(for identifiers: [String],
                               isCancelled: @escaping @Sendable () -> Bool) {
        lock.lock()
        var seen = Set<String>()
        var pendingIds: [String] = []
        var missingIds: [String] = []
        for identifier in identifiers where seen.insert(identifier).inserted {
            if hashes[identifier] != nil { continue }
            if pending[identifier] != nil {
                pendingIds.append(identifier)
            } else {
                missingIds.append(identifier)
            }
        }
        lock.unlock()
        guard !pendingIds.isEmpty || !missingIds.isEmpty else { return }

        let current = stampProvider(pendingIds + missingIds)
        if isCancelled() { return }

        var promoted = 0
        var toDerive: [String] = []
        lock.lock()
        for identifier in pendingIds {
            guard let entry = pending.removeValue(forKey: identifier) else { continue }
            if let stamp = entry.stamp, let now = current[identifier],
               abs(now - stamp) < 0.001 {
                if hashes[identifier] == nil {
                    hashes[identifier] = entry.hash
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
            let total = toDerive.count
            assetPreloader?(toDerive)
            reportProgress(completed: 0, total: total, force: true)
            derived = deriveHashes(toDerive, stamps: current, isCancelled: isCancelled) {
                [weak self] done in
                self?.reportProgress(completed: done, total: total)
            }
            reportProgress(completed: total, total: total, force: true)
        }
        if promoted > 0 || derived > 0 {
            saveCache()
        }
    }

    // MARK: - Derivation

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

    private func deriveHashes(_ identifiers: [String], stamps current: [String: Double],
                              isCancelled: @escaping @Sendable () -> Bool,
                              onProgress: @escaping @Sendable (Int) -> Void) -> Int {
        guard !identifiers.isEmpty else { return 0 }
        let provider = hashProvider
        let workerCount = min(max(1, workers), identifiers.count)
        if workerCount == 1 {
            var count = 0
            for identifier in identifiers {
                if isCancelled() { break }
                if let hash = autoreleasepool(invoking: { provider(identifier) }) {
                    store(hash: hash, for: identifier, stamp: current[identifier])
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
                defer { group.leave() }
                guard let self else { return }
                var index = worker
                while index < identifiers.count {
                    if isCancelled() { return }
                    let identifier = identifiers[index]
                    // One pool per photo: this block runs for the whole batch,
                    // and the frames are IOSurface-backed. Without a drain
                    // they pile up to the per-process limit (16,384) and Core
                    // Image crashes inside Vision.
                    if let hash = autoreleasepool(invoking: { provider(identifier) }) {
                        self.store(hash: hash, for: identifier, stamp: current[identifier])
                        onProgress(counter.increment())
                    }
                    index += workerCount
                }
            }
        }
        group.wait()
        return counter.count
    }

    private func store(hash: UInt64, for identifier: String, stamp: Double?) {
        lock.lock()
        if hashes[identifier] == nil {
            hashes[identifier] = hash
            if let stamp { stamps[identifier] = stamp }
        }
        lock.unlock()
    }

    private func saveCache() {
        guard let cacheURL else { return }
        lock.lock()
        guard let token = activeToken, !hashes.isEmpty else {
            lock.unlock()
            return
        }
        var entries: [String: PhotoHashCacheEntry] = [:]
        entries.reserveCapacity(hashes.count)
        for (identifier, hash) in hashes {
            entries[identifier] = PhotoHashCacheEntry(
                modified: stamps[identifier], hash: Int64(bitPattern: hash))
        }
        lock.unlock()

        let file = PhotoHashCacheFile(
            version: PhotoHashCacheStore.version,
            libraryChangeToken: token,
            hashes: entries)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let encoded = try? encoder.encode(file) else { return }
        do {
            try FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoded.write(to: cacheURL, options: .atomic)
        } catch {
            // A hash cache that cannot be written only costs re-hashing later.
        }
    }

    // MARK: - Pair computation & hashing

    /// The pair computation, isolated from PhotoKit so tests can prove it
    /// without a library — the seam-level tests never reach this logic.
    ///
    /// The comparison is the Hamming distance — popcount of XOR — never the
    /// numeric difference. `UInt64.distance(to:)` is the signed numeric gap:
    /// for random hashes ~half of all pairs differ by more than `Int.max`,
    /// and Swift traps ("Distance is not representable in Int" — the 0.2.0
    /// crash). Semantically it is wrong too: one flipped high bit is a huge
    /// numeric distance for an otherwise identical photo.
    static func pairs(hashes: [UInt64?], maxHamming: Int,
                      isCancelled: @Sendable () -> Bool = { false }) -> [(Int, Int)] {
        // Unhashable photos (iCloud-offline, corrupted) would be silently
        // dropped from every pair — an invisible hole in the pass. Pairing
        // them with everything is the fail-open direction for *candidates*:
        // the Vision comparer's nil contract still decides, fail-closed.
        guard hashes.count >= 2 else { return [] }
        var pairs: [(Int, Int)] = []
        for i in 0..<(hashes.count - 1) {
            if i & 31 == 0, isCancelled() { return [] }
            guard let hi = hashes[i] else { continue }
            for j in (i + 1)..<hashes.count {
                if let hj = hashes[j],
                   (hi ^ hj).nonzeroBitCount <= maxHamming {
                    pairs.append((i, j))
                }
            }
        }
        for i in 0..<hashes.count where hashes[i] == nil {
            for j in 0..<hashes.count where j != i {
                pairs.append((min(i, j), max(i, j)))
            }
        }
        return pairs.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    }

    /// 8×8 average hash: mean luminance per 8×8 block, each bit set when the
    /// block is brighter than the image mean.
    static func hash(of cgImage: CGImage) -> UInt64? {
        let size = 8
        guard let context = CGContext(
            data: nil,
            width: size, height: size,
            bitsPerComponent: 8, bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let data = context.data else { return nil }
        let buffer = data.bindMemory(to: UInt8.self, capacity: size * size)
        var sum = 0
        for i in 0..<(size * size) { sum += Int(buffer[i]) }
        let mean = sum / (size * size)
        var hash: UInt64 = 0
        for i in 0..<(size * size) where Int(buffer[i]) > mean {
            hash |= (1 << UInt64(i))
        }
        return hash
    }
}

/// Fetches the tiny frames the aHash needs.
///
/// Two things made the first look-alike pass crawl: a separate
/// `PHAsset.fetchAssets(withLocalIdentifiers:)` per photo (9k queries), and a
/// full-quality 240 px thumbnail request when the hash only needs an 8×8
/// luminance average. Assets are resolved in batched chunks up front and the
/// frame is requested at 128 px with `.fastFormat` delivery; a fit frame the
/// print comparer already cached is reused without touching PhotoKit.
final class PhotoHashFrameLoader: @unchecked Sendable {
    static let shared = PhotoHashFrameLoader()

    private let lock = NSLock()
    private var assets: [String: PHAsset] = [:]

    func preload(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        var fetched: [String: PHAsset] = [:]
        fetched.reserveCapacity(identifiers.count)
        var start = 0
        let chunkSize = 500
        while start < identifiers.count {
            let end = min(start + chunkSize, identifiers.count)
            let slice = Array(identifiers[start..<end])
            let result = PHAsset.fetchAssets(withLocalIdentifiers: slice, options: nil)
            result.enumerateObjects { asset, _, _ in
                fetched[asset.localIdentifier] = asset
            }
            start = end
        }
        lock.lock()
        assets = fetched
        lock.unlock()
    }

    func hash(of identifier: String) -> UInt64? {
        if Thread.isMainThread { return nil }
        if let cached = ThumbnailStore.cachedFitImage(for: identifier),
           let cg = cached.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return AHashPrefilter.hash(of: cg)
        }
        guard let asset = asset(for: identifier),
              let image = fastFrame(for: asset),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        return AHashPrefilter.hash(of: cg)
    }

    private func asset(for identifier: String) -> PHAsset? {
        lock.lock()
        if let existing = assets[identifier] {
            lock.unlock()
            return existing
        }
        lock.unlock()
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard fetch.count > 0 else { return nil }
        let asset = fetch.object(at: 0)
        lock.lock()
        assets[identifier] = asset
        lock.unlock()
        return asset
    }

    private func fastFrame(for asset: PHAsset) -> NSImage? {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var image: NSImage?
            private var done = false
            func finish(_ image: NSImage?) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                guard !done else { return false }
                done = true
                self.image = image
                return true
            }
            var result: NSImage? {
                lock.lock(); defer { lock.unlock() }; return image
            }
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 128, height: 128),
            contentMode: .aspectFill,
            options: options
        ) { image, info in
            let terminal = image != nil
                || info?[PHImageErrorKey] != nil
                || info?[PHImageCancelledKey] != nil
            if terminal, box.finish(image) {
                semaphore.signal()
            }
        }
        semaphore.wait()
        return box.result
    }
}

import AppKit
import CoreGraphics
import Foundation
import KeepersCore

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
/// The hash is deliberately blind to the library's scale problem it solves:
/// one hash per leftover photo is one 240 px `.fit` request each, the same
/// work the review tiles already pay for.
public struct AHashPrefilter: PairPrefilter, @unchecked Sendable {
    /// Pairs within this Hamming distance are candidates. 6 of 64 bits is
    /// deliberately loose — the prefilter only bounds the Vision work; the
    /// print distance makes the real decision. False positives cost one
    /// measurement; false negatives would be missed duplicates, so the
    /// margin leans wide.
    private let maxHamming: Int

    public init(maxHamming: Int = 6) {
        self.maxHamming = maxHamming
    }

    public func candidatePairs(for identifiers: [String]) -> [(Int, Int)] {
        candidatePairs(for: identifiers, isCancelled: { false })
    }

    public func candidatePairs(for identifiers: [String],
                               isCancelled: @Sendable () -> Bool) -> [(Int, Int)] {
        guard identifiers.count >= 2 else { return [] }
        if Thread.isMainThread { return [] }   // same fail-safe as the comparer

        var hashes: [UInt64?] = []
        hashes.reserveCapacity(identifiers.count)
        for identifier in identifiers {
            if isCancelled() { return [] }
            hashes.append(Self.hash(of: identifier))
        }
        return Self.pairs(hashes: hashes, maxHamming: maxHamming, isCancelled: isCancelled)
    }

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
    private static func hash(of identifier: String) -> UInt64? {
        guard let image = blockingThumbnail(identifier),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        return hash(of: cg)
    }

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

private func blockingThumbnail(_ identifier: String) -> NSImage? {
    if Thread.isMainThread { return nil }
    let semaphore = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable {
        var image: NSImage?
    }
    let box = Box()
    DispatchQueue.global(qos: .utility).async {
        let group = DispatchGroup()
        group.enter()
        Task {
            // .fit: the hash must see the whole frame, not a tile crop.
            box.image = await ThumbnailStore.image(for: identifier, fit: .fit)
            group.leave()
        }
        group.wait()
        semaphore.signal()
    }
    semaphore.wait()
    return box.image
}

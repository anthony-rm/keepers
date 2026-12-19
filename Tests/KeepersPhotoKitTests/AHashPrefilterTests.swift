import CoreGraphics
import Foundation
import Testing
@testable import KeepersPhotoKit

/// AHashPrefilter's pair computation — the ONLY coverage of the real
/// prefilter logic. The Core seam tests (LookalikeGroupingTests) exercise
/// the PairPrefilter *protocol* with fakes; nothing there can catch a bug
/// in this code, which is exactly how the 0.2.0 crash ("Distance is not
/// representable in Int") shipped.

private func expectPairs(_ pairs: [(Int, Int)], _ expected: [(Int, Int)]) {
    #expect(pairs.count == expected.count, "got \(pairs), expected \(expected)")
    for (got, want) in zip(pairs, expected) {
        #expect(got.0 == want.0 && got.1 == want.1, "got \(pairs), expected \(expected)")
    }
}

struct AHashPrefilterTests {

    /// The 0.2.0 crash: two hashes whose numeric difference exceeds Int.max.
    /// `UInt64.distance(to:)` traps on this input; the fixed code computes
    /// Hamming distance instead.
    @Test func hashPairingSurvivesNumericOverflowInputs() {
        // 0x0000...01 and 0x8000...01 differ only in the top bit: numeric
        // difference ~9.2e18 > Int.max — the exact trap shape.
        let a: UInt64 = 0x0000_0000_0000_0001
        let b: UInt64 = 0x8000_0000_0000_0001
        expectPairs(AHashPrefilter.pairs(hashes: [a, b], maxHamming: 6), [(0, 1)])
    }

    @Test func identicalHashesPairAndFarHashesDoNot() {
        let same: UInt64 = 0b1010_1010
        let opposite: UInt64 = ~same
        expectPairs(
            AHashPrefilter.pairs(hashes: [same, same, opposite], maxHamming: 6),
            [(0, 1)]
        )
    }

    @Test func oneBitDifferencesAreWithinTheDefaultThreshold() {
        var base: UInt64 = 0xDEAD_BEEF_DEAD_BEEF
        for bit in 0..<64 {
            let variant = base ^ (1 << UInt64(bit))
            expectPairs(AHashPrefilter.pairs(hashes: [base, variant], maxHamming: 6),
                        [(0, 1)])
            base = variant
        }
    }

    @Test func unhashablePhotosPairWithEverything() {
        // A nil hash (iCloud-offline, corrupted) must not vanish from the
        // pass: every other photo is handed to the comparer for it.
        let a: UInt64 = 0b1010
        let b: UInt64 = ~0b1010
        expectPairs(AHashPrefilter.pairs(hashes: [a, nil, b], maxHamming: 6),
                    [(0, 1), (1, 2)])
    }

    @Test func cancellationStopsPairing() {
        let many = (0..<200).map { _ in UInt64(0b1010) }
        #expect(AHashPrefilter.pairs(hashes: many, maxHamming: 6,
                                     isCancelled: { true }).isEmpty)
    }

    @Test func fewerThanTwoItemsMeansNoPairs() {
        expectPairs(AHashPrefilter.pairs(hashes: [], maxHamming: 6), [])
        expectPairs(AHashPrefilter.pairs(hashes: [0x1], maxHamming: 6), [])
        expectPairs(AHashPrefilter.pairs(hashes: [nil], maxHamming: 6), [])
    }

    /// The hash itself. A flat image has no pixel strictly above its own
    /// mean, so flat bright and flat dark both hash to 0 — that IS the aHash
    /// contract (global gradients can't leak into the bits). What must hold:
    /// identical renders hash identically, and a half-filled image (top row
    /// bright, bottom row dark) inverts to the opposite fill pattern with
    /// hashes far apart.
    @Test func hashIsStableAndSeparatesComplements() throws {
        let size = 64
        func makeCG(topBrightHalf: Bool) throws -> CGImage {
            guard let ctx = CGContext(
                data: nil, width: size, height: size,
                bitsPerComponent: 8, bytesPerRow: size,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { throw CocoaError(.fileReadUnknown) }
            let bright = CGColor(gray: 220.0 / 255.0, alpha: 1)
            let dark = CGColor(gray: 20.0 / 255.0, alpha: 1)
            let half = CGFloat(size) / 2
            let sizeF = CGFloat(size)
            ctx.setFillColor(topBrightHalf ? bright : dark)
            ctx.fill(CGRect(x: 0, y: half, width: sizeF, height: half))
            ctx.setFillColor(topBrightHalf ? dark : bright)
            ctx.fill(CGRect(x: 0, y: 0, width: sizeF, height: half))
            return ctx.makeImage()!
        }
        let a = try AHashPrefilter.hash(of: makeCG(topBrightHalf: true))
        let aAgain = try AHashPrefilter.hash(of: makeCG(topBrightHalf: true))
        #expect(a == aAgain, "identical renders must hash identically")
        let b = try AHashPrefilter.hash(of: makeCG(topBrightHalf: false))
        #expect((a! ^ b!).nonzeroBitCount >= 32,
                "complementary compositions differ in at least half the bits")
    }
}

import Foundation
import Testing
@testable import KeepersCore

/// A 50,000-photo library has no test subject in this project, so the
/// grouping engine's scale is exercised on a generated library: 12,500
/// four-frame bursts spaced an hour apart. Every burst must come out as one
/// tight group and nothing may chain across the gaps.
private func scalePhoto(_ identifier: String, at offset: TimeInterval) -> AssetSnapshot {
    AssetSnapshot(localIdentifier: identifier,
                  creationDate: Date(timeIntervalSince1970: 1_700_000_000 + offset),
                  pixelWidth: 4032, pixelHeight: 3024)
}

private struct ScaleRNG: RandomNumberGenerator {
    var state: UInt64 = 0x5EED_CAFE
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

private func scaleLibrary(groupCount: Int, framesPerGroup: Int) -> [AssetSnapshot] {
    var assets: [AssetSnapshot] = []
    assets.reserveCapacity(groupCount * framesPerGroup)
    for group in 0..<groupCount {
        let start = Double(group) * 3600
        for frame in 0..<framesPerGroup {
            assets.append(scalePhoto("g\(group)-f\(frame)", at: start + Double(frame)))
        }
    }
    // Shuffled input: grouping must sort before assigning ids.
    var rng = ScaleRNG()
    return assets.shuffled(using: &rng)
}

struct GroupingScaleTests {
    @Test func fiftyThousandPhotosGroupWithoutChaining() {
        let assets = scaleLibrary(groupCount: 12_500, framesPerGroup: 4)
        #expect(assets.count == 50_000)
        let clock = ContinuousClock()
        let result = clock.measure {
            let grouped = groupAssets(assets, settings: GroupingSettings())
            #expect(grouped.groups.count == 12_500)
            #expect(grouped.ungroupedIdentifiers.isEmpty)
            #expect(grouped.groups.allSatisfy { $0.kind == .tight && $0.size == 4 })
        }
        #expect(result < .seconds(30), "50k grouping took \(result)")
    }
}

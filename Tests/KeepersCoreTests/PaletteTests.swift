import Foundation
import Testing
@testable import KeepersCore

struct PaletteTests {
    private func pixels(_ colors: [(UInt8, UInt8, UInt8)], count: Int? = nil) -> [UInt8] {
        var bytes: [UInt8] = []
        for index in 0..<(count ?? colors.count) {
            let color = colors[index % colors.count]
            bytes.append(contentsOf: [color.0, color.1, color.2, 255])
        }
        return bytes
    }

    @Test func solidRedYieldsRedPrimaryAndAccent() throws {
        let palette = try #require(PaletteExtractor.palette(
            rgba: pixels([(255, 0, 0)], count: 4), width: 2, height: 2
        ))
        #expect(abs(palette.primary.r - 1) < 1e-9)
        #expect(palette.primary.g == 0)
        #expect(palette.accent == palette.primary)
        #expect(palette.isVivid)
    }

    @Test func weightedBucketWinsAndAccentIsDistinct() throws {
        let colors: [(UInt8, UInt8, UInt8)] = [(200, 40, 40), (200, 40, 40), (200, 40, 40), (40, 60, 200)]
        var bytes: [UInt8] = []
        for (index, color) in colors.enumerated() {
            bytes.append(contentsOf: [color.0, color.1, color.2, UInt8(255 - index)])
        }
        let palette = try #require(PaletteExtractor.palette(rgba: bytes, width: 2, height: 2))
        #expect(palette.primary.r > palette.primary.b)
        #expect(palette.accent.b > palette.accent.r)
        #expect(palette.accent != palette.primary)
    }

    @Test func extractionIsRepeatable() throws {
        let bytes = pixels([(230, 20, 20), (230, 20, 20), (20, 230, 20), (20, 20, 230)])
        let first = try #require(PaletteExtractor.palette(rgba: bytes, width: 2, height: 2))
        let second = try #require(PaletteExtractor.palette(rgba: bytes, width: 2, height: 2))
        #expect(first == second)
        #expect(first.primary.r > first.primary.g)
        #expect(first.accent.saturation >= first.primary.saturation - 1e-9)
    }

    @Test func neutralDarkBrightAndTinyBuffersReturnNil() {
        #expect(PaletteExtractor.palette(rgba: pixels([(128, 128, 128)], count: 4), width: 2, height: 2) == nil)
        #expect(PaletteExtractor.palette(rgba: pixels([(0, 0, 0)], count: 4), width: 2, height: 2) == nil)
        #expect(PaletteExtractor.palette(rgba: pixels([(255, 255, 255)], count: 4), width: 2, height: 2) == nil)
        #expect(PaletteExtractor.palette(rgba: pixels([(10, 10, 10), (250, 250, 250)], count: 4), width: 2, height: 2) == nil)
        #expect(PaletteExtractor.palette(rgba: pixels([(255, 0, 0)], count: 1), width: 1, height: 1) == nil)
        #expect(PaletteExtractor.palette(rgba: [], width: 0, height: 0) == nil)
        #expect(PaletteExtractor.palette(rgba: pixels([(255, 0, 0)], count: 3), width: 2, height: 2) == nil)
    }
}

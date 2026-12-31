import Foundation

/// A colour from a photo's palette, components clamped to 0...1.
public struct PaletteColor: Codable, Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = max(0, min(1, r))
        self.g = max(0, min(1, g))
        self.b = max(0, min(1, b))
    }

    public var saturation: Double {
        let high = max(r, g, b)
        let low = min(r, g, b)
        return high > 0 ? (high - low) / high : 0
    }

    public var luminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

public struct PhotoPalette: Codable, Equatable, Sendable {
    public let primary: PaletteColor
    public let accent: PaletteColor
    public let isVivid: Bool

    public init(primary: PaletteColor, accent: PaletteColor, isVivid: Bool? = nil) {
        self.primary = primary
        self.accent = accent
        self.isVivid = isVivid ?? (primary.saturation >= 0.35 || accent.saturation >= 0.35)
    }
}

/// Pure, deterministic palette extraction from raw RGBA bytes. Near-dark,
/// near-bright and unsaturated pixels are ignored so neutral photos never tint
/// the interface. Quantizes to 4-bit RGB buckets; ties break by bucket key.
public enum PaletteExtractor {
    private struct Bucket {
        var count: Int
        var red: Double
        var green: Double
        var blue: Double

        var color: PaletteColor {
            let divisor = Double(max(1, count))
            return PaletteColor(r: red / divisor, g: green / divisor, b: blue / divisor)
        }
    }

    public static func palette(rgba: [UInt8], width: Int, height: Int) -> PhotoPalette? {
        guard width > 0, height > 0 else { return nil }
        let pixelCount = width * height
        guard pixelCount >= 4, rgba.count == pixelCount * 4 else { return nil }

        var buckets: [Int: Bucket] = [:]
        var offset = 0
        for _ in 0..<pixelCount {
            let r8 = Int(rgba[offset])
            let g8 = Int(rgba[offset + 1])
            let b8 = Int(rgba[offset + 2])
            offset += 4
            let r = Double(r8) / 255
            let g = Double(g8) / 255
            let b = Double(b8) / 255
            let high = max(r, g, b)
            let low = min(r, g, b)
            guard high >= 0.12, low <= 0.88 else { continue }
            let saturation = high > 0 ? (high - low) / high : 0
            guard saturation >= 0.12 else { continue }
            let key = (r8 >> 4) << 8 | (g8 >> 4) << 4 | (b8 >> 4)
            var bucket = buckets[key] ?? Bucket(count: 0, red: 0, green: 0, blue: 0)
            bucket.count += 1
            bucket.red += r
            bucket.green += g
            bucket.blue += b
            buckets[key] = bucket
        }
        guard !buckets.isEmpty else { return nil }

        let ordered = buckets.sorted { a, b in
            if a.value.count != b.value.count { return a.value.count > b.value.count }
            return a.key < b.key
        }
        guard let primary = ordered.first else { return nil }
        let accent = ordered.dropFirst().max { a, b in
            let satA = a.value.color.saturation
            let satB = b.value.color.saturation
            if satA != satB { return satA < satB }
            if a.value.count != b.value.count { return a.value.count < b.value.count }
            return a.key > b.key
        } ?? primary
        return PhotoPalette(primary: primary.value.color, accent: accent.value.color)
    }
}

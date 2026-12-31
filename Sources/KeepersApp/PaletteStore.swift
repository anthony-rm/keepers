import AppKit
import KeepersCore
import KeepersPhotoKit
import SwiftUI

/// Ambient wash tinted by the photo currently in view: the lead photo of the
/// review (focus, preview, or the first visible group). Palette extraction is
/// pure Core work on a 32×32 downsample of the existing thumbnail cache, so it
/// costs no extra PhotoKit full-frame work and never adds text or metadata to
/// the surface.
@MainActor
final class PaletteStore: ObservableObject {
    @Published private(set) var palette: PhotoPalette?

    private var requested: String?
    private var cache: [String: PhotoPalette] = [:]
    private var misses = Set<String>()
    private var inFlight = Set<String>()
    private let cacheLimit = 256

    func request(_ identifier: String?) {
        guard identifier != requested else { return }
        requested = identifier
        guard let identifier else {
            palette = nil
            return
        }
        if let cached = cache[identifier] {
            palette = cached
            return
        }
        if misses.contains(identifier) {
            palette = nil
            return
        }
        palette = nil
        guard inFlight.insert(identifier).inserted else { return }
        Task { @MainActor [weak self] in
            defer { self?.inFlight.remove(identifier) }
            let image = await ThumbnailStore.image(for: identifier, pixelSize: 96, fit: .fill)
            guard let self else { return }
            guard let image, let extracted = Self.palette(from: image) else {
                self.misses.insert(identifier)
                return
            }
            if self.cache.count >= self.cacheLimit { self.cache.removeAll(keepingCapacity: true) }
            self.cache[identifier] = extracted
            if self.requested == identifier { self.palette = extracted }
        }
    }

    private static func palette(from image: NSImage) -> PhotoPalette? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = 32
        let height = 32
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        return bytes.withUnsafeMutableBytes { buffer -> PhotoPalette? in
            guard let base = buffer.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            let snapshot = Array(buffer)
            return PaletteExtractor.palette(rgba: snapshot, width: width, height: height)
        }
    }
}

/// Two restrained radial washes in the photo's palette, capped so foreground
/// text and cards keep their contrast in light and dark mode.
struct AmbientPaletteBackground: View {
    let palette: PhotoPalette?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let palette {
                RadialGradient(colors: [Color(palette.primary).opacity(0.16), .clear],
                               center: .topLeading, startRadius: 24, endRadius: 900)
                RadialGradient(colors: [Color(palette.accent).opacity(0.12), .clear],
                               center: .bottomTrailing, startRadius: 24, endRadius: 800)
            }
        }
        .animation(reduceMotion ? nil : DesignMotion.tint, value: palette)
        .allowsHitTesting(false)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension PhotoPalette {
    /// Restrained glass-chrome tint: the same 0.18 cap the Lightfast suite uses,
    /// so white or label text over the glass keeps its contrast.
    var chromeTint: Color { Color(primary).opacity(0.18) }
}

extension Color {
    init(_ color: PaletteColor) {
        self.init(.sRGB, red: color.r, green: color.g, blue: color.b, opacity: 1)
    }
}

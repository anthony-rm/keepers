import KeepersPhotoKit
import SwiftUI

/// One photo's image, macOS 13 buildable, sized for its context.
///
/// No `@State` anywhere in this view: the CLT does not ship SwiftUI's State
/// macro plugin (evidence.md §7), so all mutable state lives in the injected
/// `ReviewImagesStore` / `ThumbnailCoordinator`.
///
/// `pointSize` drives both the drawn frame and the *pixel* count of the
/// thumbnail request: tiles ask for 240 px, fullscreen compare asks for
/// ~1400 px, so compare shows real pixels instead of an upscaled tile.
struct ThumbnailView: View {
    let identifier: String
    /// identifier → loaded image, owned by `ReviewImagesStore` (injected).
    @ObservedObject var store: ReviewImagesStore
    /// Drawn frame: 132 pt for review tiles; compare passes its own.
    var pointSize: CGFloat = 132
    /// Fill (square tiles, cropped) or fit (compare, whole photo visible).
    var fit: Bool = false
    /// Let the image take all offered space beyond `pointSize` (compare).
    var expands: Bool = false
    /// The display's scale, for pixel-count math. Compare passes the real
    /// `\.displayScale`; tiles keep the default (their 2× rule already covers
    /// the common scales).
    var displayScale: CGFloat = 2

    var body: some View {
        ZStack {
            if let image = store.image(for: identifier) {
                if fit {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: pointSize, height: pointSize)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            } else {
                RoundedRectangle(cornerRadius: fit ? 0 : 8)
                    .fill(Color.gray.opacity(0.15))
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: expands ? .infinity : pointSize,
               maxHeight: expands ? .infinity : pointSize,
               alignment: .center)
        .frame(width: expands ? nil : pointSize,
               height: expands ? nil : pointSize,
               alignment: .center)
        // `.task(id:)` re-runs whenever the identifier changes — `.onAppear`
        // would not: SwiftUI reuses this view when compare steps to the next
        // photo (new identifier, same view identity), so an onAppear-driven
        // request fired only for the FIRST photo of a group and the rest
        // rendered at tile resolution (the exact bug reported).
        .task(id: identifier) {
            ThumbnailCoordinator.shared.request(identifier, pixelSize: pixelRequest)
        }
    }

    /// Pixels to request. Compare asks for screen-class pixels — longest
    /// plausible edge (a window can be tall) × the display's scale.
    private var pixelRequest: CGFloat {
        guard expands else { return max(240, pointSize * 2) }
        return 700 * max(1, displayScale)
    }
}

/// The app's shared image dictionary — one object, observed by every view it
/// feeds. A write invalidates observers, which is exactly the granularity
/// this app needs (few, small views).
@MainActor
final class ReviewImagesStore: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]

    func image(for identifier: String) -> NSImage? {
        images[identifier]
    }

    func install(_ image: NSImage, for identifier: String) {
        images[identifier] = image
    }
}

/// Process-wide thumbnail load deduplication. Many tiles can appear asking for
/// the same asset while the LazyVStack settles; this runs each request once.
/// Requests are *size-aware*: the largest pixel size requested for an
/// identifier wins, and a bigger request replaces a smaller cached image —
/// that is what makes fullscreen compare sharp over an already-shown tile.
@MainActor
final class ThumbnailCoordinator {
    static let shared = ThumbnailCoordinator()

    private var inFlight: [String: CGFloat] = [:]
    /// The pixel size already delivered per identifier.
    private var delivered: [String: CGFloat] = [:]
    /// Set by RootView; without it, completed loads are simply not delivered.
    weak var destination: ReviewImagesStore?

    func request(_ identifier: String, pixelSize: CGFloat) {
        if let have = delivered[identifier], have >= pixelSize {
            return   // the store already holds an image at least this large
        }
        if let flying = inFlight[identifier], flying >= pixelSize {
            return   // a request at least this large is already running
        }
        inFlight[identifier] = max(pixelSize, inFlight[identifier] ?? 0)
        let requested = inFlight[identifier]!
        Task {
            let image = await ThumbnailStore.image(for: identifier, pixelSize: requested)
            if let image {
                delivered[identifier] = requested
                destination?.install(image, for: identifier)
            }
            inFlight[identifier] = nil
        }
    }
}

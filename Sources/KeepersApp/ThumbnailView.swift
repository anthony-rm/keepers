import KeepersPhotoKit
import SwiftUI

/// One photo's image, macOS 13 buildable, sized for its context.
///
/// No `@State` anywhere in this view: the CLT does not ship SwiftUI's State
/// macro plugin (evidence.md §7), so all mutable state lives in the injected
/// `ReviewImagesStore` / `ThumbnailCoordinator`.
///
/// `pointSize` drives both the drawn frame and the *pixel* count of the
/// thumbnail request, so growing the tiles (View > Bigger) automatically asks
/// PhotoKit for more pixels — there is no separate resolution control, and
/// there should not be: any lower ask would only degrade the drawn size.
struct ThumbnailView: View {
    let identifier: String
    /// identifier → loaded image, owned by `ReviewImagesStore` (injected).
    @ObservedObject var store: ReviewImagesStore
    /// Drawn frame: the review's current tile size; compare passes its own.
    var pointSize: CGFloat = 132
    /// Fill (square tiles, cropped) or fit (compare, whole photo visible).
    var fit: Bool = false
    /// Let the image take all offered space beyond `pointSize` (compare).
    var expands: Bool = false
    /// The display's scale, for pixel-count math. Every caller passes the real
    /// `\.displayScale`: a hardcoded 2 under-requests on a 3× panel (blurry)
    /// and over-requests on a 1× one.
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
        //
        // The pixel ask is part of the identity too: growing the tiles must
        // re-request bigger pixels for photos already on screen.
        .task(id: requestKey) {
            ThumbnailCoordinator.shared.request(
                identifier,
                pixelSize: pixelRequest,
                fit: fit ? .fit : .fill
            )
        }
    }

    /// Identity for the load task: the photo *and* the pixel ask it needs.
    private var requestKey: String {
        "\(identifier)|\(Int(pixelRequest))|\(fit ? "fit" : "fill")"
    }

    /// Pixels to request: the drawn size at the display's scale, never below
    /// the tile floor. Compare asks for screen-class pixels — longest
    /// plausible edge (a window can be tall) × the display's scale.
    private var pixelRequest: CGFloat {
        guard expands else { return max(240, pointSize * max(1, displayScale)) }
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
/// They are also *mode-aware*: a fit box and a fill crop are different images
/// and never satisfy each other's request.
@MainActor
final class ThumbnailCoordinator {
    static let shared = ThumbnailCoordinator()

    private struct Key: Hashable {
        let identifier: String
        let fill: Bool
    }

    private var inFlight: [Key: CGFloat] = [:]
    /// The pixel size already delivered per key.
    private var delivered: [Key: CGFloat] = [:]
    /// Set by RootView; without it, completed loads are simply not delivered.
    weak var destination: ReviewImagesStore?

    func request(_ identifier: String, pixelSize: CGFloat,
                 fit: ThumbnailFit = .fill) {
        let key = Key(identifier: identifier, fill: fit == .fill)
        if let have = delivered[key], have >= pixelSize {
            return   // the store already holds an image at least this large
        }
        if let flying = inFlight[key], flying >= pixelSize {
            return   // a request at least this large is already running
        }
        inFlight[key] = max(pixelSize, inFlight[key] ?? 0)
        let requested = inFlight[key]!
        Task {
            let image = await ThumbnailStore.image(for: identifier,
                                                   pixelSize: requested,
                                                   fit: fit)
            if let image {
                delivered[key] = requested
                destination?.install(image, for: identifier)
            }
            inFlight[key] = nil
        }
    }
}

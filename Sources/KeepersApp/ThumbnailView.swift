import KeepersPhotoKit
import SwiftUI

/// One photo's image, macOS 13 buildable, sized for its context.
///
/// No `@State` anywhere in this view: the CLT does not ship SwiftUI's State
/// macro plugin, so all mutable state lives in the injected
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
    /// Drawn frame: the review's current tile size; preview passes its own.
    var pointSize: CGFloat = 132
    /// Drawn width when a tile spans more than a square (the lone last photo
    /// of an odd group); the height stays `pointSize`.
    var width: CGFloat? = nil
    /// Fill (square tiles, cropped) or fit (preview, whole photo visible).
    var fit: Bool = false
    /// Let the image take all offered space beyond `pointSize` (preview).
    var expands: Bool = false
    /// The display's scale, for pixel-count math. Every caller passes the real
    /// `\.displayScale`: a hardcoded 2 under-requests on a 3× panel (blurry)
    /// and over-requests on a 1× one.
    var displayScale: CGFloat = 2

    var body: some View {
        let image = store.image(for: identifier, fit: fit)
        let drawnWidth = width ?? pointSize
        return ZStack {
            if let image {
                if fit {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: drawnWidth, height: pointSize)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            } else {
                RoundedRectangle(cornerRadius: fit ? 0 : 8)
                    .fill(Color.gray.opacity(0.15))
                PhotoLoadPlaceholder(store: store, identifier: identifier,
                                     fit: fit, pixelSize: pixelRequest)
            }
        }
        .frame(maxWidth: expands ? .infinity : drawnWidth,
               maxHeight: expands ? .infinity : pointSize,
               alignment: .center)
        .frame(width: expands ? nil : drawnWidth,
               height: expands ? nil : pointSize,
               alignment: .center)
        // `.task(id:)` re-runs whenever the identifier, pixel ask, or image
        // presence changes: the model's bounded cache can evict a visible
        // image during a long scroll, and the tile must ask again rather than
        // stay a gray placeholder forever.
        .task(id: requestKey(imagePresent: image != nil)) {
            ThumbnailCoordinator.shared.request(
                identifier,
                pixelSize: pixelRequest,
                fit: fit ? .fit : .fill
            )
        }
    }

    /// Identity for the load task: the photo, the pixel ask, its fit mode, and
    /// whether the store currently holds an image for it.
    private func requestKey(imagePresent: Bool) -> String {
        "\(identifier)|\(Int(pixelRequest))|\(fit ? "fit" : "fill")|\(imagePresent)"
    }

    /// Pixels to request: the drawn size at the display's scale, never below
    /// the tile floor. Preview asks for screen-class pixels — longest
    /// plausible edge (a window can be tall) × the display's scale.
    private var pixelRequest: CGFloat {
        let scale = max(1, displayScale)
        let drawnWidth = width ?? pointSize
        guard expands else {
            // PHImageManager's targetSize is in points and already returns
            // pixels scaled for the display. Multiplying by displayScale here
            // asked for 4× the pixels (1056×1408 for a 264 pt tile, 2160×2880
            // for a stretched odd tile), which filled the bounded image store
            // and evicted visible tiles while scrolling.
            let desiredPixels = max(240, max(pointSize, drawnWidth) * scale)
            return desiredPixels / scale
        }
        return 700 * scale
    }
}

/// The three placeholder states a tile can be in: no image yet (spinner),
/// taking a while — likely downloading from iCloud (cloud + spinner), or
/// failed / unreadable (tap to retry). Local loads normally finish in well
/// under a second; the coordinator flips the waiting state after a short
/// delay and the failed state at the timeout.
struct PhotoLoadPlaceholder: View {
    @ObservedObject var store: ReviewImagesStore
    let identifier: String
    let fit: Bool
    let pixelSize: CGFloat

    var body: some View {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        if store.failedKeys.contains(key) {
            Button {
                ThumbnailCoordinator.shared.retry(identifier, pixelSize: pixelSize,
                                                  fit: fit ? .fit : .fill)
            } label: {
                Image(systemName: "exclamationmark.icloud")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Could not load photo — click to retry")
            .accessibilityLabel("Retry loading photo")
        } else if store.remoteWaitingKeys.contains(key) {
            VStack(spacing: 4) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.title3)
                ProgressView().controlSize(.small)
            }
            .foregroundStyle(.secondary)
            .help("Downloading from iCloud…")
            .accessibilityLabel("Downloading from iCloud")
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

/// Store key: a fit box and a fill crop are different images and must never
/// overwrite each other (the preview's fit image used to displace a stream tile's
/// fill crop under the same identifier).
struct ReviewImageKey: Hashable {
    let identifier: String
    let fit: Bool
}

/// The app's shared image dictionary — one object, observed by every view it
/// feeds. Bounded in cost (~256 MB) and count so a long scroll, prefetch and
/// preview cannot grow memory without limit; evicted images are forgotten by
/// the coordinator so a still-visible tile can ask again.
@MainActor
final class ReviewImagesStore: ObservableObject {
    @Published private(set) var images: [ReviewImageKey: NSImage] = [:]
    /// Keys that have been waiting long enough to look like an iCloud fetch.
    @Published private(set) var remoteWaitingKeys: Set<ReviewImageKey> = []
    /// Keys whose load failed or timed out; the tile offers tap-to-retry.
    @Published private(set) var failedKeys: Set<ReviewImageKey> = []

    func markRemoteWaiting(_ identifier: String, fit: Bool) {
        remoteWaitingKeys.insert(ReviewImageKey(identifier: identifier, fit: fit))
    }

    func markFailed(_ identifier: String, fit: Bool) {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        remoteWaitingKeys.remove(key)
        failedKeys.insert(key)
    }

    func clearLoadState(_ identifier: String, fit: Bool) {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        remoteWaitingKeys.remove(key)
        failedKeys.remove(key)
    }

    private var order: [ReviewImageKey] = []
    private var costs: [ReviewImageKey: Int] = [:]
    private var totalCost = 0
    private let costLimit = 256 * 1024 * 1024
    private let countLimit = 600

    func image(for identifier: String, fit: Bool) -> NSImage? {
        images[ReviewImageKey(identifier: identifier, fit: fit)]
    }

    func install(_ image: NSImage, for identifier: String, fit: Bool) {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        if images[key] != nil {
            remove(key, forgetCoordinator: false)
        }
        let cost = Self.cost(of: image)
        remoteWaitingKeys.remove(key)
        failedKeys.remove(key)
        images[key] = image
        order.append(key)
        costs[key] = cost
        totalCost += cost
        while (totalCost > costLimit || order.count > countLimit), !order.isEmpty {
            let oldest = order.removeFirst()
            remove(oldest, forgetCoordinator: true)
        }
    }

    private func remove(_ key: ReviewImageKey, forgetCoordinator: Bool) {
        if images.removeValue(forKey: key) != nil {
            totalCost -= costs.removeValue(forKey: key) ?? 0
            order.removeAll { $0 == key }
            if forgetCoordinator {
                ThumbnailCoordinator.shared.forget(identifier: key.identifier, fit: key.fit)
            }
        }
    }

    private static func cost(of image: NSImage) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
        }
        return max(1, Int(image.size.width * image.size.height * 4))
    }
}

/// Process-wide thumbnail load deduplication. Many tiles can appear asking for
/// the same asset while the LazyVStack settles; this runs each request once.
/// Requests are *size-aware*: the largest pixel size requested for an
/// identifier wins, and a bigger request replaces a smaller cached image —
/// that is what makes the fullscreen preview sharp over an already-shown tile.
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
    /// Generation per key so a timing task from an older request cannot mark
    /// the current one waiting or failed.
    private var generations: [Key: Int] = [:]
    /// Set by RootView; without it, completed loads are simply not delivered.
    weak var destination: ReviewImagesStore?

    private let remoteWaitingDelay: UInt64 = 1_200_000_000
    private let loadTimeout: UInt64 = 20_000_000_000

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
        let generation = (generations[key] ?? 0) + 1
        generations[key] = generation
        destination?.clearLoadState(identifier, fit: fit == .fit)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.remoteWaitingDelay ?? 0)
            guard let self, self.generations[key] == generation,
                  self.delivered[key] == nil, self.inFlight[key] != nil else { return }
            self.destination?.markRemoteWaiting(identifier, fit: fit == .fit)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.loadTimeout ?? 0)
            guard let self, self.generations[key] == generation,
                  self.delivered[key] == nil else { return }
            self.inFlight[key] = nil
            self.destination?.markFailed(identifier, fit: fit == .fit)
        }

        Task {
            let image = await ThumbnailStore.image(for: identifier,
                                                   pixelSize: requested,
                                                   fit: fit)
            if let image {
                delivered[key] = requested
                destination?.install(image, for: identifier, fit: fit == .fit)
            } else if generations[key] == generation {
                // A terminal failure from PhotoKit: say so instead of parking
                // the spinner forever.
                destination?.markFailed(identifier, fit: fit == .fit)
            }
            if generations[key] == generation {
                inFlight[key] = nil
            }
        }
    }

    /// Tap-to-retry after a failure or timeout: drop what we knew and ask
    /// again; a late-arriving original image still lands through `install`.
    func retry(_ identifier: String, pixelSize: CGFloat, fit: ThumbnailFit = .fill) {
        let key = Key(identifier: identifier, fill: fit == .fill)
        delivered.removeValue(forKey: key)
        inFlight.removeValue(forKey: key)
        generations[key] = (generations[key] ?? 0) + 1
        destination?.clearLoadState(identifier, fit: fit == .fit)
        request(identifier, pixelSize: pixelSize, fit: fit)
    }

    /// The bounded store evicted this image; forget the delivery so a visible
    /// tile's next request actually reloads it.
    func forget(identifier: String, fit: Bool) {
        delivered.removeValue(forKey: Key(identifier: identifier, fill: !fit))
    }
}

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
@MainActor
struct ThumbnailView: View {
    let identifier: String
    /// identifier → loaded image, owned by `ReviewImagesStore`.
    let store: ReviewImagesStore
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
    /// This photo's own observable load state. A tile re-renders when its
    /// image arrives, never when another tile's does.
    @ObservedObject private var slot: ReviewImageSlot

    init(identifier: String, store: ReviewImagesStore, pointSize: CGFloat = 132,
         width: CGFloat? = nil, fit: Bool = false, expands: Bool = false,
         displayScale: CGFloat = 2) {
        self.identifier = identifier
        self.store = store
        self.pointSize = pointSize
        self.width = width
        self.fit = fit
        self.expands = expands
        self.displayScale = displayScale
        _slot = ObservedObject(wrappedValue: store.slot(for: identifier, fit: fit))
    }

    var body: some View {
        let image = slot.image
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
                        .clipShape(RoundedRectangle(cornerRadius: DesignRadius.small))
                }
            } else {
                RoundedRectangle(cornerRadius: fit ? 0 : DesignRadius.small)
                    .fill(Color.gray.opacity(0.15))
                PhotoLoadPlaceholder(slot: slot, identifier: identifier,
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
@MainActor
struct PhotoLoadPlaceholder: View {
    @ObservedObject var slot: ReviewImageSlot
    let identifier: String
    let fit: Bool
    let pixelSize: CGFloat

    var body: some View {
        if slot.phase == .failed {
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
        } else if slot.phase == .remoteWaiting {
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

/// One photo's observable load state for one presentation (the stream's fill
/// crop and the preview's fit box are separate slots). Views observe only the
/// slot they draw, so a thumbnail arriving republishes its own tile and the
/// placeholder beside it — not every realized tile on screen. Publishing the
/// whole image dictionary from one object made each arrival re-evaluate every
/// visible tile: quadratic work per screenful while images stream in.
@MainActor
final class ReviewImageSlot: ObservableObject {
    enum Phase: Equatable {
        case loading
        case remoteWaiting
        case failed
    }

    @Published private(set) var image: NSImage?
    @Published private(set) var phase: Phase = .loading

    func show(_ image: NSImage) {
        self.image = image
        if phase != .loading { phase = .loading }
    }

    func evict() {
        guard image != nil else { return }
        image = nil
    }

    func markLoading() {
        if phase != .loading { phase = .loading }
    }

    func markRemoteWaiting() {
        guard image == nil, phase != .remoteWaiting else { return }
        phase = .remoteWaiting
    }

    func markFailed() {
        guard phase != .failed else { return }
        phase = .failed
    }
}

/// The app's shared image store — deliberately *not* an ObservableObject: each
/// photo's observable state lives in its `ReviewImageSlot` (above), so a load
/// only invalidates the tile that shows that photo. Bounded in cost (~256 MB)
/// and count so a long scroll, prefetch and preview cannot grow memory without
/// limit; an evicted image is forgotten by the coordinator so a still-visible
/// tile can ask again.
@MainActor
final class ReviewImagesStore {
    private var slots: [ReviewImageKey: ReviewImageSlot] = [:]
    private var order: [ReviewImageKey] = []
    private var costs: [ReviewImageKey: Int] = [:]
    private var totalCost = 0
    private let costLimit = 256 * 1024 * 1024
    private let countLimit = 600

    /// The slot observed by the view that draws this photo in this mode.
    /// Slots outlive their images (an evicted photo keeps its slot so the
    /// tile observing it hears about the reload), so this returns the same
    /// object for the same key every time.
    func slot(for identifier: String, fit: Bool) -> ReviewImageSlot {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        if let existing = slots[key] { return existing }
        let slot = ReviewImageSlot()
        slots[key] = slot
        return slot
    }

    func markRemoteWaiting(_ identifier: String, fit: Bool) {
        slot(for: identifier, fit: fit).markRemoteWaiting()
    }

    func markFailed(_ identifier: String, fit: Bool) {
        slot(for: identifier, fit: fit).markFailed()
    }

    func clearLoadState(_ identifier: String, fit: Bool) {
        slot(for: identifier, fit: fit).markLoading()
    }

    func install(_ image: NSImage, for identifier: String, fit: Bool) {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        forget(key, coordinator: false)
        let slot = slot(for: identifier, fit: fit)
        let cost = Self.cost(of: image)
        slot.show(image)
        order.append(key)
        costs[key] = cost
        totalCost += cost
        while (totalCost > costLimit || order.count > countLimit), !order.isEmpty {
            let oldest = order.removeFirst()
            forget(oldest, coordinator: true)
        }
    }

    /// The quick low-resolution frame PhotoKit hands over first while the
    /// sharp one is still decoding. Fills an empty slot only, so a late
    /// degraded callback can never downgrade an image already shown.
    func installFirstFrame(_ image: NSImage, for identifier: String, fit: Bool) {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        guard slots[key]?.image == nil else { return }
        install(image, for: identifier, fit: fit)
    }

    private func forget(_ key: ReviewImageKey, coordinator: Bool) {
        guard let cost = costs.removeValue(forKey: key) else { return }
        totalCost -= cost
        order.removeAll { $0 == key }
        if coordinator {
            slots[key]?.evict()
            ThumbnailCoordinator.shared.forget(identifier: key.identifier, fit: key.fit)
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

        // One timer task covers both stages: after the short delay a silent
        // local load is flagged as an iCloud fetch; the rest of the timeout
        // window ends in failure. One sleeping task per request instead of two
        // halves what a screenful of tiles queues on the main actor.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.remoteWaitingDelay ?? 0)
            guard let self, self.generations[key] == generation,
                  self.delivered[key] == nil, self.inFlight[key] != nil else { return }
            self.destination?.markRemoteWaiting(identifier, fit: fit == .fit)
            try? await Task.sleep(nanoseconds: self.loadTimeout - self.remoteWaitingDelay)
            guard self.generations[key] == generation,
                  self.delivered[key] == nil else { return }
            self.inFlight[key] = nil
            self.destination?.markFailed(identifier, fit: fit == .fit)
        }

        let coordinator = self
        Task {
            // First frame: opportunistic delivery hands over a quick
            // low-resolution image while the sharp one decodes. It is shown at
            // once (never counted as delivered), and the final frame replaces
            // it through the same slot.
            let image = await ThumbnailStore.image(for: identifier,
                                                   pixelSize: requested,
                                                   fit: fit) { firstFrame in
                Task { @MainActor in
                    guard coordinator.generations[key] == generation,
                          coordinator.delivered[key] == nil else { return }
                    coordinator.destination?.installFirstFrame(firstFrame, for: identifier,
                                                               fit: fit == .fit)
                }
            }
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

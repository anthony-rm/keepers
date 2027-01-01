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
        .onDisappear {
            ThumbnailCoordinator.shared.cancel(identifier: identifier, fit: fit)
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
        return DesignSize.previewImage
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

    /// A remounted tile reads the still-cached image straight from the store,
    /// so it never flashes a placeholder for a picture already in memory.
    init(image: NSImage? = nil) {
        self.image = image
    }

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
/// only invalidates the tile that shows that photo.
///
/// The store owns the images: an LRU bounded in cost and count, so a long
/// scroll, prefetch and preview cannot grow memory without limit. Slots are
/// held weakly — a target the store fetched for an unmounted tile (prefetch)
/// lives in the entry map, and the slot that appears when the tile mounts is
/// seeded from it. On eviction the slot is cleared and the coordinator forgets
/// the delivery, so a visible tile re-requests and an offscreen one stays
/// empty. A system memory-pressure warning releases everything held.
@MainActor
final class ReviewImagesStore {
    private struct Entry {
        let image: NSImage
        let cost: Int
        /// Identity of this entry in `order`; a superseding install appends a
        /// new item, and popping an item whose token no longer matches the
        /// entry just skips a stale slot instead of rescanning the queue.
        let token: Int
    }
    private struct OrderItem {
        let key: ReviewImageKey
        let token: Int
    }
    private struct WeakSlot {
        weak var value: ReviewImageSlot?
    }

    private var slots: [ReviewImageKey: WeakSlot] = [:]
    private var entries: [ReviewImageKey: Entry] = [:]
    /// FIFO of install order. Removing an entry leaves its item as a stale
    /// token, popped and skipped by the next trim: eviction never scans the
    /// whole queue per install, which showed up in scroll profiles.
    private var order: [OrderItem] = []
    private var nextToken = 0
    private var totalCost = 0
    private var installCount = 0
    /// Cost is the real constraint; the default 264 px tile costs ~0.3 MB, so
    /// the count cap reaches ~150 MB only with larger tiles. Bigger tiles hit
    /// the cost cap first, which is the point.
    private let costLimit = 192 * 1024 * 1024
    private let countLimit = 400
    private var pressureSource: DispatchSourceMemoryPressure?

    init() {
        // macOS warns before it swaps: release every held image and let the
        // visible tiles reload theirs through their load task.
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.releaseAllImages() }
        }
        source.resume()
        pressureSource = source
    }

    /// The slot observed by the view that draws this photo in this mode.
    /// Slots are weakly held so unmounted tiles do not leave thousands of
    /// observable objects behind; a live one keeps its identity so its tile
    /// keeps observing the same object.
    func slot(for identifier: String, fit: Bool) -> ReviewImageSlot {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        if let existing = slots[key]?.value { return existing }
        let slot = ReviewImageSlot(image: entries[key]?.image)
        slots[key] = WeakSlot(value: slot)
        return slot
    }

    func markRemoteWaiting(_ identifier: String, fit: Bool) {
        slots[ReviewImageKey(identifier: identifier, fit: fit)]?.value?.markRemoteWaiting()
    }

    func markFailed(_ identifier: String, fit: Bool) {
        slots[ReviewImageKey(identifier: identifier, fit: fit)]?.value?.markFailed()
    }

    func clearLoadState(_ identifier: String, fit: Bool) {
        slots[ReviewImageKey(identifier: identifier, fit: fit)]?.value?.markLoading()
    }

    func install(_ image: NSImage, for identifier: String, fit: Bool) {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        let cost = Self.cost(of: image)
        if let previous = entries.removeValue(forKey: key) {
            totalCost -= previous.cost
        }
        nextToken &+= 1
        entries[key] = Entry(image: image, cost: cost, token: nextToken)
        order.append(OrderItem(key: key, token: nextToken))
        totalCost += cost
        slots[key]?.value?.show(image)
        trim()
        installCount += 1
        if installCount % 64 == 0 { pruneDeadSlots() }
    }

    /// Evicts oldest entries until both limits hold. Stale queue items
    /// (superseded or forgotten installs) are skipped in O(1) each.
    private func trim() {
        while (totalCost > costLimit || entries.count > countLimit), !order.isEmpty {
            let item = order.removeFirst()
            guard let entry = entries[item.key], entry.token == item.token else { continue }
            entries.removeValue(forKey: item.key)
            totalCost -= entry.cost
            slots[item.key]?.value?.evict()
            ThumbnailCoordinator.shared.forget(identifier: item.key.identifier, fit: item.key.fit)
        }
        if order.count > max(64, entries.count * 3) {
            order = entries.map { OrderItem(key: $0.key, token: $0.value.token) }
                .sorted { $0.token < $1.token }
        }
    }

    /// The quick low-resolution frame PhotoKit hands over first while the
    /// sharp one is still decoding. Fills an empty slot only, so a late
    /// degraded callback can never downgrade an image already shown.
    func installFirstFrame(_ image: NSImage, for identifier: String, fit: Bool) {
        let key = ReviewImageKey(identifier: identifier, fit: fit)
        guard entries[key] == nil, slots[key]?.value?.image == nil else { return }
        install(image, for: identifier, fit: fit)
    }

    /// Under memory pressure: drop every held image and forget the deliveries
    /// so any visible tile's task re-requests a fresh frame.
    func releaseAllImages() {
        for key in entries.keys {
            slots[key]?.value?.evict()
            ThumbnailCoordinator.shared.forget(identifier: key.identifier, fit: key.fit)
        }
        entries.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
        totalCost = 0
        pruneDeadSlots()
    }

    private func pruneDeadSlots() {
        slots = slots.filter { $0.value.value != nil }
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
    /// The newest request id per key, so a timer or first-frame callback from
    /// an older request cannot mark the current one waiting or failed. One
    /// process-wide counter instead of a per-key integer: dropping a key on
    /// eviction cannot hand the same id to a later request.
    private var latestGeneration: [Key: Int] = [:]
    private var generationCounter = 0
    /// The cancellation object of the pending PhotoKit request per key, so a
    /// tile that leaves the stream can withdraw its request.
    private var cancellations: [Key: ImageLoadCancellation] = [:]
    /// Requests wait for one of a few decode slots. A fast flick mounts a
    /// screenful at a time; without a limit every one starts a PhotoKit decode
    /// on the same frame, and the ones that leave the screen before finishing
    /// are pure wasted CPU. Queued requests are simply withdrawn if their tile
    /// unmounts first.
    private struct Waiting {
        let key: Key
        let generation: Int
        let cancellation: ImageLoadCancellation
        let fit: ThumbnailFit
    }
    private var waiting: [Waiting] = []
    private var activeLoads = 0
    /// While the stream is scrolling only two loads run at once (a flick is
    /// going to drop most tiles before their image is seen); at rest four so
    /// the screen fills quickly.
    private var maxConcurrentLoads: Int {
        ScrollActivityMonitor.shared.isScrolling ? 2 : 4
    }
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
        // A larger ask supersedes a smaller pending one for the same key.
        if let old = cancellations.removeValue(forKey: key) {
            old.cancel()
        }
        waiting.removeAll { $0.key == key }
        inFlight[key] = max(pixelSize, inFlight[key] ?? 0)
        generationCounter &+= 1
        let generation = generationCounter
        latestGeneration[key] = generation
        let cancellation = ImageLoadCancellation()
        cancellations[key] = cancellation
        destination?.clearLoadState(identifier, fit: fit == .fit)
        waiting.append(Waiting(key: key, generation: generation,
                               cancellation: cancellation, fit: fit))
        drain()
    }

    private func drain() {
        while activeLoads < maxConcurrentLoads, !waiting.isEmpty {
            let next = waiting.removeFirst()
            guard latestGeneration[next.key] == next.generation,
                  let current = cancellations[next.key],
                  current === next.cancellation,
                  let requested = inFlight[next.key] else { continue }
            start(next, requested: requested)
        }
    }

    private func start(_ pending: Waiting, requested: CGFloat) {
        let key = pending.key
        let generation = pending.generation
        let cancellation = pending.cancellation
        let identifier = key.identifier
        let fit = pending.fit
        guard !cancellation.isCancelled else {
            drain()
            return
        }
        activeLoads += 1

        // One timer task covers both stages: after the short delay a silent
        // local load is flagged as an iCloud fetch; the rest of the timeout
        // window ends in failure. Only started loads own one.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.remoteWaitingDelay ?? 0)
            guard let self, self.latestGeneration[key] == generation,
                  self.delivered[key] == nil, self.inFlight[key] != nil else { return }
            self.destination?.markRemoteWaiting(identifier, fit: fit == .fit)
            try? await Task.sleep(nanoseconds: self.loadTimeout - self.remoteWaitingDelay)
            guard self.latestGeneration[key] == generation,
                  self.delivered[key] == nil else { return }
            self.inFlight[key] = nil
            if self.latestGeneration[key] == generation { self.latestGeneration.removeValue(forKey: key) }
            self.destination?.markFailed(identifier, fit: fit == .fit)
        }

        let coordinator = self
        Task { @MainActor in
            // First frame: opportunistic delivery hands over a quick
            // low-resolution image while the sharp one decodes. It is shown at
            // once (never counted as delivered), and the final frame replaces
            // it through the same slot.
            // The store owns the image: no second copy in ThumbnailStore's
            // measurement-frame cache.
            let image = await ThumbnailStore.image(for: identifier,
                                                   pixelSize: requested,
                                                   fit: fit,
                                                   useCache: false,
                                                   cancellation: cancellation) { firstFrame in
                Task { @MainActor in
                    guard coordinator.latestGeneration[key] == generation,
                          coordinator.delivered[key] == nil else { return }
                    coordinator.destination?.installFirstFrame(firstFrame, for: identifier,
                                                               fit: fit == .fit)
                }
            }
            if let stored = cancellations[key], stored === cancellation {
                cancellations.removeValue(forKey: key)
            }
            if latestGeneration[key] == generation {
                if let image {
                    delivered[key] = requested
                    destination?.install(image, for: identifier, fit: fit == .fit)
                } else {
                    // A terminal failure from PhotoKit: say so instead of
                    // parking the spinner forever.
                    destination?.markFailed(identifier, fit: fit == .fit)
                }
                inFlight[key] = nil
                latestGeneration.removeValue(forKey: key)
            }
            activeLoads -= 1
            drain()
        }
    }

    /// Tap-to-retry after a failure or timeout: drop what we knew and ask
    /// again; a late-arriving original image still lands through `install`.
    func retry(_ identifier: String, pixelSize: CGFloat, fit: ThumbnailFit = .fill) {
        let key = Key(identifier: identifier, fill: fit == .fill)
        cancellations.removeValue(forKey: key)?.cancel()
        waiting.removeAll { $0.key == key }
        delivered.removeValue(forKey: key)
        inFlight.removeValue(forKey: key)
        latestGeneration.removeValue(forKey: key)
        destination?.clearLoadState(identifier, fit: fit == .fit)
        request(identifier, pixelSize: pixelSize, fit: fit)
    }

    /// A tile left the hierarchy (the lazy stream scrolled it away, the
    /// preview closed): withdraw its pending request instead of decoding an
    /// image nobody is showing. Nothing is marked failed; a later mount asks
    /// again. `fit` is the stream/fit flag the caller passed to `request`.
    func cancel(identifier: String, fit: Bool) {
        let key = Key(identifier: identifier, fill: !fit)
        guard let pending = cancellations.removeValue(forKey: key) else { return }
        pending.cancel()
        waiting.removeAll { $0.key == key }
        inFlight.removeValue(forKey: key)
        latestGeneration.removeValue(forKey: key)
    }

    /// The bounded store evicted this image; forget the delivery so a visible
    /// tile's next request actually reloads it.
    func forget(identifier: String, fit: Bool) {
        let key = Key(identifier: identifier, fill: !fit)
        cancellations.removeValue(forKey: key)?.cancel()
        waiting.removeAll { $0.key == key }
        inFlight.removeValue(forKey: key)
        delivered.removeValue(forKey: key)
        latestGeneration.removeValue(forKey: key)
    }
}

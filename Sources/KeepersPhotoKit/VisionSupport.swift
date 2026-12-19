import AppKit
import Foundation
import KeepersCore
import Photos
import Vision

/// How a thumbnail is fitted into the square the caller asked for.
///
/// A neutral twin of PhotoKit's `PHImageContentMode`, because `KeepersApp`
/// must not import Photos (module boundary) yet must tell the store how it is
/// going to draw the image.
public enum ThumbnailFit: Sendable {
    /// Whole photo inside the square (compare mode draws `.fit`).
    case fit
    /// Center-crop filling the square (review tiles draw `.fill`).
    case fill

    var contentMode: PHImageContentMode {
        self == .fit ? .aspectFit : .aspectFill
    }
}

/// Thumbnail loading for the review stream.
///
/// `PHImageManager` + the AppKit overload (evidence.md §5: the NSImage variant
/// is only visible with `import AppKit`). `isNetworkAccessAllowed` covers
/// iCloud-optimized assets; when nothing arrives the tile renders a plain
/// frame — never a crash, never a hold (the plan's privacy risk row).
public enum ThumbnailStore {
    private static let manager = PHImageManager.default()
    /// Count is not the constraint that matters: a compare-mode image is
    /// ~1400 px on the long edge and costs tens of megabytes, so 600 of them
    /// could be gigabytes. Cost-limited instead (~256 MB), with each entry
    /// charged its real pixel footprint.
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

    /// `pixelSize` is the longest edge in pixels the caller wants.
    ///
    /// `contentMode` must match how the caller *draws* the image. Review tiles
    /// crop to a square (`aspectRatio(fill)`), so they request `.aspectFill`:
    /// PhotoKit then returns a true center-crop at the full requested
    /// resolution. Requesting `.aspectFit` for a fill-drawn square hands back
    /// a fit box (264×198 for a 4:3 photo) that the square then upscales on
    /// its short edge. Compare draws `.aspectRatio(fit)`, so it keeps
    /// `.aspectFit`.
    ///
    /// Delivery is **one frame, at full requested quality** — never
    /// `.opportunistic`. The opportunistic mode delivers a degraded low-res
    /// frame first and the sharp frame only in a second callback; a caller
    /// that displays the first delivery (which is the whole point of showing
    /// *anything* fast) paints the degraded frame and the sharp replacement
    /// lands where the UI never re-reads it. That was the stream's permanent
    /// blur: tiles rendered the intentionally low-quality preview forever.
    /// `LazyVStack` keeps the request count bounded to what is on screen, so
    /// the instant-fill of the degraded frame buys nothing worth the blur.
    public static func image(
        for identifier: String,
        pixelSize: CGFloat = 240,
        contentMode: PHImageContentMode = .aspectFill
    ) async -> NSImage? {
        await image(for: identifier, pixelSize: pixelSize,
                    fit: contentMode == .aspectFill ? .fill : .fit)
    }

    private static let demoLock = NSLock()
    private static var demoProvider: ((String, CGFloat, ThumbnailFit) -> NSImage?)?

    /// Demo mode (`--demo` launch flag) swaps in generated artwork so the app
    /// can be exercised and screenshotted without touching a real library.
    public static func installDemoImageProvider(
        _ provider: ((String, CGFloat, ThumbnailFit) -> NSImage?)?
    ) {
        demoLock.lock()
        demoProvider = provider
        demoLock.unlock()
    }

    private static func currentDemoProvider() -> ((String, CGFloat, ThumbnailFit) -> NSImage?)? {
        demoLock.lock()
        defer { demoLock.unlock() }
        return demoProvider
    }

    public static func image(
        for identifier: String,
        pixelSize: CGFloat = 240,
        fit: ThumbnailFit,
        resize: PHImageRequestOptionsResizeMode = .fast
    ) async -> NSImage? {
        let contentMode = fit.contentMode
        let size = CGSize(width: pixelSize, height: pixelSize)
        // Mode is part of the key: a fit image is not a fill image. Serving a
        // 240×180 fit box to a square fill tile would upscale on the short
        // edge — exactly the blur this request mode exists to fix.
        let cacheKey = "\(identifier)|\(contentMode == .aspectFill ? "fill" : "fit")" as NSString
        if let cached = cache.object(forKey: cacheKey),
           max(cached.size.width, cached.size.height) >= pixelSize * 0.9 {
            return cached
        }
        if let provider = currentDemoProvider(),
           let demoImage = provider(identifier, pixelSize, fit) {
            cache.setObject(demoImage, forKey: cacheKey, cost: Self.cost(of: demoImage))
            return demoImage
        }
        guard let asset = fetchAsset(identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.resizeMode = resize
            options.deliveryMode = .highQualityFormat
            var resumed = false
            manager.requestImage(
                for: asset, targetSize: size, contentMode: contentMode,
                options: options
            ) { image, info in
                guard !resumed else { return }
                if let image {
                    resumed = true
                    cache.setObject(image, forKey: cacheKey, cost: Self.cost(of: image))
                    continuation.resume(returning: image)
                } else if let info, info[PHImageErrorKey] != nil {
                    // A terminal failure: nothing is coming. Resume with nil
                    // (the tile renders its quiet gray frame) rather than
                    // parking the spinner forever.
                    resumed = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func fetchAsset(_ identifier: String) -> PHAsset? {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard fetch.count > 0 else { return nil }
        return fetch.object(at: 0)
    }

    /// Bitmap bytes, the number `totalCostLimit` assumes entries carry.
    private static func cost(of image: NSImage) -> Int {
        guard let rep = image.representations.first else { return 0 }
        return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
    }
}

/// The Vision feature-print comparer behind `ImageComparer` (plan.md,
/// Decision 5). Distances are memoized per identifier pair — the grouping run
/// asks only for in-group pairs, so a session-sized table is bounded by the
/// group sizes, not the library size.
public final class FeaturePrintComparer: ImageComparer, @unchecked Sendable {
    private var distances: [String: Float] = [:]
    private var prints: [String: VNFeaturePrintObservation] = [:]
    private let lock = NSLock()

    public init() {}

    public func distance(between first: String, and second: String) -> Float? {
        let key = first < second ? "\(first)|\(second)" : "\(second)|\(first)"
        lock.lock()
        if let known = distances[key] {
            lock.unlock()
            return known
        }
        lock.unlock()

        guard let a = printObservation(first), let b = printObservation(second) else { return nil }
        var d: Float = 0
        do {
            try a.computeDistance(&d, to: b)
        } catch {
            return nil   // uncomparable, not "different" — the nil contract
        }
        lock.lock()
        distances[key] = d
        lock.unlock()
        return d
    }

    /// Feature prints are derived from a 768 px, exactly-resized frame — not
    /// the 240 px `.fast` default a display thumbnail uses. The print is the
    /// measurement; feeding it a small, cheaply-resized thumbnail measurably
    /// smears the distances (the 2026-11-12 calibration's median in-group
    /// distance of 0.80 is the smear, not the population), and thresholds
    /// tuned on smeared measurements are guesses. Whole frame (`.fit`): the
    /// print must see the full composition, never a display crop.
    private static let printPixelSize: CGFloat = 768

    /// Fetch (or derive) the feature print for one photo. Printed from a
    /// full-resolution-enough frame — no original-file IO, but a real
    /// measurement source rather than the review's leftover thumbnail.
    private func printObservation(_ identifier: String) -> VNFeaturePrintObservation? {
        lock.lock()
        if let known = prints[identifier] {
            lock.unlock()
            return known
        }
        lock.unlock()

        guard let nsImage = blockingPrintFrame(identifier),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        do {
            let request = VNGenerateImageFeaturePrintRequest()
            try VNImageRequestHandler(cgImage: cgImage).perform([request])
            guard let observation = request.results?.first as? VNFeaturePrintObservation
            else { return nil }
            lock.lock()
            prints[identifier] = observation
            lock.unlock()
            return observation
        } catch {
            return nil
        }
    }

    /// The comparer's synchronous contract vs. an async thumbnail store.
    /// `withCheckedContinuation` would require this whole method async, which
    /// the `ImageComparer` protocol does not allow — so the call hops to a
    /// utility queue and blocks there. Callers run off-main (the grouping run
    /// is a background task), and the main thread never waits on this.
    private func blockingPrintFrame(_ identifier: String) -> NSImage? {
        // Never block the main thread: a missing print degrades to
        // "uncomparable", which is the fail-safe direction.
        if Thread.isMainThread { return nil }

        let semaphore = DispatchSemaphore(value: 0)
        // A class box avoids the captured-var mutation warning; only this
        // stack writes it, on one queue, so no race exists in practice.
        final class Box: @unchecked Sendable {
            var image: NSImage?
        }
        let box = Box()
        DispatchQueue.global(qos: .utility).async {
            let group = DispatchGroup()
            group.enter()
            Task {
                // .aspectFit pinned: the feature print must see the
                // whole frame, not the tiles' center crop — the screenshot
                // pass's clustering depends on it.
                box.image = await ThumbnailStore.image(
                    for: identifier, pixelSize: Self.printPixelSize,
                    fit: .fit, resize: .exact)
                group.leave()
            }
            group.wait()
            semaphore.signal()
        }
        semaphore.wait()
        return box.image
    }
}

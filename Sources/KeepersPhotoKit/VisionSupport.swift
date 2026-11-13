import AppKit
import Foundation
import KeepersCore
import Photos
import Vision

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

    /// `pixelSize` is the longest edge in pixels the caller wants: tiles ask
    /// ~240, compare asks ~1400.
    ///
    /// Delivery mode depends on the ask — this is the low-resolution bug's
    /// root: with `.opportunistic`, PhotoKit fires the handler twice
    /// (a *degraded* low-res frame first, the real one second), and a caller
    /// that takes the first delivery shows a blurry photo. Small tile
    /// requests keep `.opportunistic` (the degraded frame fills the stream
    /// instantly and the sharp one lands in the cache behind it); large
    /// compare requests use `.highQualityFormat`, which delivers **once**,
    /// at full quality — compare never renders a degraded frame.
    public static func image(for identifier: String, pixelSize: CGFloat = 240) async -> NSImage? {
        let size = CGSize(width: pixelSize, height: pixelSize)
        if let cached = cache.object(forKey: identifier as NSString),
           cached.size.width >= pixelSize * 0.9 {
            return cached
        }
        guard let asset = fetchAsset(identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.resizeMode = .fast
            // Large (compare) requests: .highQualityFormat delivers exactly
            // once, at full quality — a single resume is all that happens.
            // Small (tile) requests: .opportunistic may deliver a degraded
            // frame first; resume on the first delivery so the stream fills
            // instantly, and cache the full frame when the second arrives.
            let largeRequest = pixelSize > 600
            options.deliveryMode = largeRequest ? .highQualityFormat : .opportunistic
            var resumed = false
            manager.requestImage(
                for: asset, targetSize: size, contentMode: .aspectFit,
                options: options
            ) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                // Always bank a full frame when it shows up (second callback
                // in the opportunistic flow; the only callback in the
                // high-quality flow).
                if let image, !degraded {
                    cache.setObject(image, forKey: identifier as NSString, cost: Self.cost(of: image))
                }
                guard !resumed else { return }
                if let image {
                    resumed = true
                    continuation.resume(returning: image)
                    // (also reached for a degraded first frame: the sharp
                    // replacement is already cached above)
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

    /// Fetch (or derive) the feature print for one photo's thumbnail. Printed
    /// from the image the review already shows — no original-file IO.
    private func printObservation(_ identifier: String) -> VNFeaturePrintObservation? {
        lock.lock()
        if let known = prints[identifier] {
            lock.unlock()
            return known
        }
        lock.unlock()

        guard let nsImage = blockingThumbnail(identifier),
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
    private func blockingThumbnail(_ identifier: String) -> NSImage? {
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
                box.image = await ThumbnailStore.image(for: identifier)
                group.leave()
            }
            group.wait()
            semaphore.signal()
        }
        semaphore.wait()
        return box.image
    }
}

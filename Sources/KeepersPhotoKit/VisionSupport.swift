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
    /// Whole photo inside the square (preview draws `.fit`).
    case fit
    /// Center-crop filling the square (review tiles draw `.fill`).
    case fill

    var contentMode: PHImageContentMode {
        self == .fit ? .aspectFit : .aspectFill
    }
}

/// Thumbnail loading for the review stream.
///
/// `PHImageManager` + the AppKit overload (the `NSImage` variant needs
/// `import AppKit`). `isNetworkAccessAllowed` covers iCloud-optimized assets;
/// when nothing arrives the tile renders a plain frame — never a crash, never
/// a hold.
public enum ThumbnailStore {
    private static let manager = PHImageManager.default()
    /// Count is not the constraint that matters: a preview image is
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
    /// its short edge. Preview draws `.aspectRatio(fit)`, so it keeps
    /// `.aspectFit`.
    ///
    /// Delivery is one frame at full requested quality unless the caller
    /// supplies `onFirstFrame`: then PhotoKit's opportunistic mode sends a
    /// quick low-resolution frame first (handed to `onFirstFrame`, never
    /// cached) and the sharp frame second (cached and returned). The stream's
    /// tiles use it to show something immediately while the sharp frame
    /// decodes; `onFirstFrame` is what makes that safe — the earlier permanent
    /// blur came from showing the first frame and never re-reading the second.
    /// Feature prints and hashing pass no callback and stay single-shot high
    /// quality, so measurements never see a degraded frame.
    public static func image(
        for identifier: String,
        pixelSize: CGFloat = 240,
        fit: ThumbnailFit,
        resize: PHImageRequestOptionsResizeMode = .fast,
        onFirstFrame: (@Sendable (NSImage) -> Void)? = nil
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
            options.deliveryMode = onFirstFrame == nil ? .highQualityFormat : .opportunistic
            var resumed = false
            manager.requestImage(
                for: asset, targetSize: size, contentMode: contentMode,
                options: options
            ) { image, info in
                guard !resumed else { return }
                let degraded = (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue ?? false
                if degraded {
                    if let image, let onFirstFrame { onFirstFrame(image) }
                    return
                }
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

    /// One PhotoKit fetch per thumbnail request was a round trip per tile;
    /// the asset object is only used to ask for pixels, so a bounded cache of
    /// recently requested assets is safe (a stale entry after a library change
    /// simply answers nil, and the tile offers retry).
    private static let assets: NSCache<NSString, PHAsset> = {
        let cache = NSCache<NSString, PHAsset>()
        cache.countLimit = 512
        return cache
    }()

    private static func fetchAsset(_ identifier: String) -> PHAsset? {
        if let cached = assets.object(forKey: identifier as NSString) { return cached }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard fetch.count > 0 else { return nil }
        let asset = fetch.object(at: 0)
        assets.setObject(asset, forKey: identifier as NSString)
        return asset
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

    /// Bitmap bytes, the number `totalCostLimit` assumes entries carry.
    private static func cost(of image: NSImage) -> Int {
        guard let rep = image.representations.first else { return 0 }
        return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
    }

    /// A fit frame already cached for this photo (e.g. by feature-print
    /// derivation), so the perceptual hash can reuse it without a request.
    static func cachedFitImage(for identifier: String) -> NSImage? {
        let cacheKey = "\(identifier)|fit" as NSString
        return cache.object(forKey: cacheKey)
    }
}

/// Current `modificationDate` stamps for the requested assets, read in
/// chunks through PhotoKit fetches. Missing identifiers mean the asset is
/// gone or has no modification date.
enum PhotoAssetStamps {
    static func fetch(_ identifiers: [String]) -> [String: Double] {
        var result: [String: Double] = [:]
        result.reserveCapacity(identifiers.count)
        var start = 0
        let chunkSize = 500
        while start < identifiers.count {
            let end = min(start + chunkSize, identifiers.count)
            let slice = Array(identifiers[start..<end])
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: slice, options: nil)
            fetch.enumerateObjects { asset, _, _ in
                guard let modified = asset.modificationDate else { return }
                result[asset.localIdentifier] = modified.timeIntervalSince1970
            }
            start = end
        }
        return result
    }
}



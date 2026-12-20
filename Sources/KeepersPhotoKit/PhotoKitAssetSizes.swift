import Foundation
import KeepersCore
import Photos

/// Best-effort byte sizes read through PhotoKit's asset resources.
///
/// PhotoKit exposes no public byte count on macOS; each `PHAssetResource`
/// answers its own `fileSize` through KVC. Every resource that moves with the
/// asset is summed — an edited photo keeps its original and its rendered
/// version, and a Live Photo carries its paired video. Assets PhotoKit cannot
/// size are absent from the result; the progress panel counts only the photos
/// whose size was reported.
public struct PhotoKitAssetSizes: AssetSizeProviding, @unchecked Sendable {
    public init() {}

    public func sizes(for identifiers: [String]) async -> [String: Int64] {
        guard !identifiers.isEmpty else { return [:] }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var result: [String: Int64] = [:]
        fetch.enumerateObjects { asset, _, _ in
            let total = PHAssetResource.assetResources(for: asset)
                .reduce(Int64(0)) { sum, resource in
                    let size = resource.value(forKey: "fileSize") as? Int64 ?? 0
                    return sum + max(0, size)
                }
            if total > 0 { result[asset.localIdentifier] = total }
        }
        return result
    }
}

/// Loads the Live Photo (still + motion) for compare's Motion view.
///
/// Lives in the PhotoKit target because `PHLivePhoto` is a Photos type; the
/// app layer only hands the result to `PHLivePhotoView`.
public enum LivePhotoMotionLoader {
    public static func request(identifier: String, targetPixelSize: CGFloat,
                               completion: @escaping @Sendable (PHLivePhoto?) -> Void) {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = fetch.firstObject else {
            completion(nil)
            return
        }
        let options = PHLivePhotoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let size = CGSize(width: targetPixelSize, height: targetPixelSize)
        PHImageManager.default().requestLivePhoto(
            for: asset,
            targetSize: size,
            contentMode: .aspectFit,
            options: options
        ) { livePhoto, _ in
            completion(livePhoto)
        }
    }
}

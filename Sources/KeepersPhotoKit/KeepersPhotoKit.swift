import Foundation
import Photos

/// Placeholder for the PhotoKit adapter. Task 6 lands the fetch → snapshot
/// mapping, thumbnails and the change observer; this file exists so the
/// target compiles and the Photos dependency stays inside this module.
public enum KeepersPhotoKit {
    /// True when PhotoKit is usable at all. Kept here (not in Core) so no
    /// other target needs to import Photos.
    public static var isAvailable: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) != .notDetermined }
}

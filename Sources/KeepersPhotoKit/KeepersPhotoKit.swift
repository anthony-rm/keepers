import Foundation
import Photos

/// PhotoKit availability helper; the real adapter lives in
/// `PhotoKitLibraryAdapter`.
public enum KeepersPhotoKit {
    /// True when PhotoKit is usable at all. Kept here (not in Core) so no
    /// other target needs to import Photos.
    public static var isAvailable: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) != .notDetermined }
}

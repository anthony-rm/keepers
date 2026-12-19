import Foundation
import KeepersCore
import Photos

/// The PhotoKit implementation of `LibraryChangeObserving`: Photos tells the
/// app whenever its contents change, so the review can surface a quiet
/// "Your library changed" bar instead of quietly acting on stale groups.
public final class PhotoKitLibraryChangeObserver: NSObject, PHPhotoLibraryChangeObserver,
    LibraryChangeObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    private var registered = false

    public override init() {
        super.init()
    }

    public func startObserving(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        self.handler = handler
        let shouldRegister = !registered
        registered = true
        lock.unlock()
        if shouldRegister {
            PHPhotoLibrary.shared().register(self)
        }
    }

    public func stopObserving() {
        lock.lock()
        handler = nil
        let wasRegistered = registered
        registered = false
        lock.unlock()
        if wasRegistered {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
        }
    }

    public func photoLibraryDidChange(_ changeInstance: PHChange) {
        lock.lock()
        let handler = self.handler
        lock.unlock()
        handler?()
    }
}

import Foundation

/// Photo-library access, as the flow needs it — never as PhotoKit itself.
///
/// The app asks once at onboarding and, on later launches, only *reads* the
/// current answer (`currentStatus`) so a granted user lands in a scan instead
/// of being asked to grant again. `KeepersPhotoKit` implements this; tests
/// fake it, which is what keeps `KeepersFlow` testable without a library.
public enum LibraryAccessStatus: Sendable, Equatable {
    case notDetermined
    case granted
    case denied
}

public protocol LibraryAccess: Sendable {
    /// The current answer, without prompting.
    func currentStatus() async -> LibraryAccessStatus
    /// The system prompt, once. Returns the answer.
    func requestAccess() async -> LibraryAccessStatus
}

/// The "has anything changed in the library?" question, kept behind a seam for
/// the same reason: the real answer needs PhotoKit's persistent change tokens,
/// and the flow's restore logic must be testable with a fake.
///
/// `nil` from `captureToken()` means "cannot prove anything" and must read as
/// stale — the fail-closed default.
public protocol LibraryChangeTokens: Sendable {
    func captureToken() -> String?
    func isUnchanged(since token: String?) -> Bool
}

/// Live "Photos changed while the review is open" signal, kept behind a seam
/// so tests can simulate an external change. Implemented in `KeepersPhotoKit`
/// with `PHPhotoLibraryChangeObserver`; the handler may arrive on any thread.
public protocol LibraryChangeObserving: Sendable {
    func startObserving(_ handler: @escaping @Sendable () -> Void)
    func stopObserving()
}

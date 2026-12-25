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
    /// What moved since `token`, at the asset level. Photos writes history for
    /// its own bookkeeping (iCloud resource rows, analysis fields) every few
    /// seconds on a synced library; `isUnchanged` reads any of that as a
    /// change, which made every relaunch re-enumerate and re-group the whole
    /// library. Callers that only care about asset data use this instead.
    func changes(since token: String?) -> LibraryChangeSinceToken
    /// The `changes(since:)` classification plus the token of the newest
    /// change examined. Callers that accepted cached data store that token as
    /// the new baseline, so the next check only reads what happened after it.
    func changeReport(since token: String?) -> LibraryChangeReport
}

/// Asset-level reading of the persistent history since a stored token.
public enum LibraryChangeSinceToken: Sendable, Equatable {
    /// No persistent change at all.
    case none
    /// History moved, but no asset row changed (album or Photos-internal rows).
    case nonAsset
    /// An asset was inserted or deleted, or one update could not be read.
    case assetSet
    /// Assets were updated in place: same set, new field values. The caller
    /// decides whether the changes touch anything it depends on.
    case assetUpdates(Set<String>)
    /// The token is missing, unreadable, or PhotoKit could not report.
    case unknown
}

public struct LibraryChangeReport: Sendable, Equatable {
    public var kind: LibraryChangeSinceToken
    /// The library state the classification describes (the newest change's
    /// token), serialized like `captureToken()`. Nil when there was no change
    /// to read or the history was unreadable.
    public var token: String?

    public init(kind: LibraryChangeSinceToken, token: String? = nil) {
        self.kind = kind
        self.token = token
    }
}

extension LibraryChangeTokens {
    /// Fakes with only a boolean answer: unchanged stays unchanged; anything
    /// else is unreadable (stale), never silently fresh.
    public func changes(since token: String?) -> LibraryChangeSinceToken {
        isUnchanged(since: token) ? .none : .unknown
    }

    public func changeReport(since token: String?) -> LibraryChangeReport {
        LibraryChangeReport(kind: changes(since: token))
    }
}

/// Live "Photos changed while the review is open" signal, kept behind a seam
/// so tests can simulate an external change. Implemented in `KeepersPhotoKit`
/// with `PHPhotoLibraryChangeObserver`; the handler may arrive on any thread.
public protocol LibraryChangeObserving: Sendable {
    func startObserving(_ handler: @escaping @Sendable () -> Void)
    func stopObserving()
}

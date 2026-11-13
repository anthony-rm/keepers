import Foundation
import KeepersCore
import Photos

/// Cross-session "the library changed" detection (macOS 13, evidence §2).
///
/// Two layers of staleness exist and both matter:
///  - *fingerprint* mismatch (SessionStore) catches "this analysis is not the
///    one I decided against" — grouping settings or group membership moved;
///  - *change token* mismatch catches edits that grouping output cannot see
///    (a favorite toggled, an asset hidden) *without* needing a rescan first.
///
/// The consumer's contract is deliberately blunt: `nil` means "PhotoKit could
/// not give me a token" and must be treated as *stale* — never silently as
/// unchanged (the fail-closed default everywhere else in this app).
public enum LibraryChangeGate {
    /// The token for the library's state right now, as an opaque string.
    /// Persist it in the session; compare later with `isUnchanged`.
    public static func captureToken() -> String? {
        // The token is only meaningful after PhotoKit is authorized. A nil
        // return means "cannot prove unchanged".
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
                || PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
        else { return nil }
        guard let data = try? NSKeyedArchiver.archivedData(
            withRootObject: PHPhotoLibrary.shared().currentChangeToken,
            requiringSecureCoding: true
        ) else { return nil }
        return data.base64EncodedString()
    }

    /// True only when the stored token still describes the current library.
    /// `stored == nil` means the previous session could not capture a token;
    /// claiming "unchanged" then would be a silent trust of nothing, so it
    /// returns false (stale).
    public static func isUnchanged(since storedToken: String?) -> Bool {
        guard let stored = storedToken,
              let storedData = Data(base64Encoded: stored),
              let storedTokenObject = try? NSKeyedUnarchiver.unarchivedObject(
                  ofClass: PHPersistentChangeToken.self, from: storedData
              )
        else { return false }

        // An empty sequence of changes since the stored token is the positive
        // proof of "unchanged". Any error reads as stale — never a silent
        guard let result = try? PHPhotoLibrary.shared()
            .fetchPersistentChanges(since: storedTokenObject)
        else {
            // The token predates anything PhotoKit remembers (very old
            // session, or Photos rebuilt its history). Treat as changed:
            // the fingerprint check still exists as the second gate.
            return false
        }
        for _ in result { return false }   // any change at all => changed
        return true
    }
}

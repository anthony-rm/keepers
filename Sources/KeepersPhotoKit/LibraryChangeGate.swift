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

    /// Asset-level classification of the persistent history since `storedToken`.
    ///
    /// Photos writes history rows for its own bookkeeping (iCloud resource and
    /// CloudMaster rows every few seconds on a synced library) and those
    /// advance the change token without touching a single asset. Only asset
    /// inserts, deletes and in-place updates matter to a scan, so everything
    /// else reads as `.nonAsset` here. A token that cannot be read, history
    /// that cannot be fetched, or details that cannot be decoded all fail
    /// closed as asset-level change.
    public static func changes(since storedToken: String?) -> LibraryChangeSinceToken {
        changeReport(since: storedToken).kind
    }

    /// `changes(since:)` plus the serialized token of the newest change read —
    /// the exact state the classification describes, so a caller that trusts
    /// its cached data can store it as the next baseline.
    public static func changeReport(since storedToken: String?) -> LibraryChangeReport {
        guard let storedToken,
              let storedData = Data(base64Encoded: storedToken),
              let token = try? NSKeyedUnarchiver.unarchivedObject(
                  ofClass: PHPersistentChangeToken.self, from: storedData
              )
        else { return LibraryChangeReport(kind: .unknown) }
        guard let result = try? PHPhotoLibrary.shared().fetchPersistentChanges(since: token) else {
            return LibraryChangeReport(kind: .unknown)
        }
        var latest: PHPersistentChangeToken?
        var updated = Set<String>()
        for change in result {
            latest = change.changeToken
            let details: PHPersistentObjectChangeDetails?
            do {
                details = try change.changeDetails(for: .asset)
            } catch {
                return LibraryChangeReport(kind: .assetSet,
                                           token: latest.flatMap(encode))
            }
            guard let details else { continue }
            if !details.insertedLocalIdentifiers.isEmpty
                || !details.deletedLocalIdentifiers.isEmpty {
                return LibraryChangeReport(kind: .assetSet,
                                           token: latest.flatMap(encode))
            }
            updated.formUnion(details.updatedLocalIdentifiers)
        }
        guard let latest else { return LibraryChangeReport(kind: .none) }
        let kind: LibraryChangeSinceToken = updated.isEmpty ? .nonAsset : .assetUpdates(updated)
        return LibraryChangeReport(kind: kind, token: encode(latest))
    }

    private static func encode(_ token: PHPersistentChangeToken) -> String? {
        try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
            .base64EncodedString()
    }
}

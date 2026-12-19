import Foundation

/// What asking Photos to switch to another `.photoslibrary` did.
///
/// Opening a secondary library is not something Keepers may do itself: the
/// library is Photos' to open, and PhotoKit only ever shows the library Photos
/// currently serves. So the opener asks Photos to open the chosen bundle and
/// proves, fail-closed, that PhotoKit is now showing *that* library before the
/// flow touches any state. `notSwitched` is the honest refusal: nothing was
/// scanned, nothing will be deleted from the wrong library.
public enum ExternalLibraryOpenOutcome: Equatable, Sendable {
    /// PhotoKit now serves the chosen library; a fresh scan is safe.
    case switched
    /// Photos did not switch (or PhotoKit kept showing another library).
    case notSwitched
    /// The chosen item is not a readable Photos library.
    case unreadable(String)
}

/// The seam between the flow and Photos' library switcher.
///
/// `KeepersPhotoKit` implements the real one (NSWorkspace + PhotoKit identity
/// check); tests fake it, so `KeepersCore` stays Foundation-only.
public protocol ExternalLibraryOpening: Sendable {
    func open(_ url: URL) async -> ExternalLibraryOpenOutcome
}

/// Default for tests and builds without a Photos layer: refuse honestly.
public struct UnavailableLibraryOpener: ExternalLibraryOpening {
    public init() {}
    public func open(_ url: URL) async -> ExternalLibraryOpenOutcome {
        .unreadable("Opening another library is not available in this build.")
    }
}

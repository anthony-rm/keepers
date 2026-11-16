import Foundation

/// The zoom ladder for the review stream (review-controls plan, decision 5).
///
/// 132 pt — the size the stream shipped with — is the default. The ladder
/// extends further up (264) than down (96) on purpose: the reported pain was
/// previews too small to judge, never too large.
/// A ladder rather than an unbounded slider because "no further to zoom" needs
/// a defined edge, and because each step is a distinct thumbnail pixel request.
///
/// Lives in Core (pure arithmetic, no SwiftUI) so the ladder is unit-testable
/// without an app run.
public enum TileZoom {
    public static let steps: [Double] = [96, 132, 168, 216, 264]
    public static let defaultSize: Double = 132

    /// Nearest ladder step to an arbitrary size (restored values are trusted
    /// only after this snap).
    public static func snapped(_ size: Double) -> Double {
        steps.min { abs($0 - size) < abs($1 - size) } ?? defaultSize
    }

    public static func index(of size: Double) -> Int {
        steps.firstIndex(of: snapped(size)) ?? 1
    }

    /// The next size up, or nil at the top of the ladder.
    public static func bigger(than size: Double) -> Double? {
        let next = index(of: size) + 1
        return steps.indices.contains(next) ? steps[next] : nil
    }

    /// The next size down, or nil at the bottom of the ladder.
    public static func smaller(than size: Double) -> Double? {
        let previous = index(of: size) - 1
        return steps.indices.contains(previous) ? steps[previous] : nil
    }
}

import SwiftUI

/// Shared visual scale for Keepers chrome, adapted from the Lightfast tokens
/// Glimmers uses. Keep radii, spacing, control sizes and motion on this scale
/// instead of introducing one-off values.
enum DesignRadius {
    /// Row highlights, thumbnail corners, compact chips.
    static let small: CGFloat = 8
    /// Inset media, fields and compact panels.
    static let medium: CGFloat = 12
    /// Cards, photo tiles, glass panels.
    static let card: CGFloat = 16
    /// Floating bars, banners and HUD surfaces.
    static let bar: CGFloat = 22
    /// Full-window glass sheets.
    static let sheet: CGFloat = 28
}

enum DesignSpacing {
    static let hair: CGFloat = 4
    static let tight: CGFloat = 6
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let large: CGFloat = 16
    static let xl: CGFloat = 20
    static let section: CGFloat = 24
    static let modalMargin: CGFloat = 28
}

enum DesignSize {
    static let compactButton: CGFloat = 30
    static let overlayButton: CGFloat = 36
    static let selectionStroke: CGFloat = 2
    /// Longest edge the full-window preview asks from PhotoKit, in points.
    /// PhotoKit's target size is in points and already scales for the display,
    /// so multiplying by `displayScale` here asked for 4× the pixels (2800 px
    /// on a 2× panel) and kept a whole group of them in memory.
    static let previewImage: CGFloat = 900
}

/// Keynote-like springs: quick responses, never bouncy past the edges.
/// Callers gate every use with the accessibility Reduce Motion environment.
enum DesignMotion {
    static let standard = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let gentle = Animation.spring(response: 0.44, dampingFraction: 0.86)
    static let settle = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let quick = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let tint = Animation.easeInOut(duration: 0.35)
    static let fade = Animation.easeInOut(duration: 0.22)
}

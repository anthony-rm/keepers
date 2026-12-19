import AppKit

/// Trackpad haptics through NSHapticFeedbackManager. The system only plays a
/// pattern when a Force Touch trackpad is in use and a finger is resting on
/// it, so requesting a tap unconditionally is safe.
enum Haptics {
    /// Light selection tick: marks, keeps, snap detents, zoom toggles.
    static func selection() {
        perform(.alignment)
    }

    /// A firmer tick for discrete state changes: group finish, ordering,
    /// force-peek.
    static func levelChange() {
        perform(.levelChange)
    }

    static func generic() {
        perform(.generic)
    }

    private static func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Map Core's spoken announcement to a suitable pattern; one place so the
    /// app never needs to know which UI path caused an action.
    static func forAnnouncement(_ text: String) {
        let lower = text.lowercased()
        if lower.hasPrefix("undid") || lower.hasPrefix("redid")
            || text == "Marked for deletion" || text == "Kept"
            || text.hasPrefix("Zoom linked") || text.hasPrefix("Zoom unlinked") {
            selection()
        } else if lower.contains("group") || lower.contains("order")
                    || lower.contains("first") || lower.contains("marks cleared")
                    || lower.contains("all photos") {
            levelChange()
        } else {
            generic()
        }
    }
}

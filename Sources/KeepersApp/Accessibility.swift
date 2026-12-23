import AppKit
import KeepersCore
import SwiftUI

/// Spoken feedback for state changes VoiceOver otherwise cannot see:
/// mark/keep, finish/unfinish, shuffle, undo/redo, scan stopped.
enum AccessibilityAnnouncer {
    static func announce(_ message: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }
}

/// Help > Keyboard Shortcuts: a calm, plain list of the keyboard flow.
struct ShortcutsView: View {
    let onClose: () -> Void

    private struct Row {
        let keys: String
        let action: String
    }

    private let reviewRows: [Row] = [
        Row(keys: "Space", action: "Preview the focused photo"),
        Row(keys: "← / →", action: "Previous / next photo in the group"),
        Row(keys: "↑ / ↓", action: "First photo of the previous / next group"),
        Row(keys: "Return", action: "Mark or unmark the focused photo"),
        Row(keys: "Esc", action: "Close the preview or stop scanning"),
        Row(keys: "Double-click", action: "Preview a photo"),
        Row(keys: "⌘K", action: "Keep only the focused photo"),
        Row(keys: "⌘,", action: "Open the Parameters window"),
        Row(keys: "⇧⌘↩", action: "Finish or unfinish the focused group"),
        Row(keys: "⌥⌘N", action: "Next unfinished group"),
        Row(keys: "⇧⌘S", action: "Shuffle group order"),
        Row(keys: "⌘Z", action: "Undo"),
        Row(keys: "⇧⌘Z", action: "Redo"),
        Row(keys: "⌘R", action: "Refresh scan"),
        Row(keys: "⌘=", action: "Bigger photos"),
        Row(keys: "⌘−", action: "Smaller photos"),
        Row(keys: "⌘⌫", action: "Delete marked photos"),
    ]

    private let previewRows: [Row] = [
        Row(keys: "← / →", action: "Previous / next photo in the group"),
        Row(keys: "↑ / ↓", action: "First photo of the previous / next group"),
        Row(keys: "Return", action: "Mark or unmark the shown photo"),
        Row(keys: "Space / Esc", action: "Close the preview"),
        Row(keys: "Double-click", action: "Zoom to 100% / back to fit"),
        Row(keys: "Pinch", action: "Zoom"),
        Row(keys: "Drag", action: "Pan while zoomed"),
        Row(keys: "⌘⌫", action: "Delete marked photos"),
    ]

    private let trackpadRows: [Row] = [
        Row(keys: "Pinch in the stream", action: "Resize photos"),
        Row(keys: "Swipe left / right", action: "First photo of the next / previous group"),
        Row(keys: "Two-finger drag in preview", action: "Pan a zoomed photo"),
        Row(keys: "Pinch in preview", action: "Zoom"),
        Row(keys: "Two-finger double-tap", action: "Toggle 100% in preview"),
        Row(keys: "Force press", action: "Peek at 100% while pressed"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Shortcuts & Trackpad")
                .font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section("Review", rows: reviewRows)
                    section("Preview", rows: previewRows)
                    section("Trackpad", rows: trackpadRows)
                }
            }
            HStack {
                Spacer()
                Button("Done") { onClose() }
                    .nativeButton()
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(minWidth: 500, minHeight: 640)
        .accessibilityElement(children: .contain)
    }

    private func section(_ title: String, rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(localized(title))
                .font(.headline)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(localized(row.action))
                        .font(.callout)
                    Spacer()
                    Text(row.keys)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(localized("%@, %@", localized(row.action), row.keys))
            }
        }
    }
}

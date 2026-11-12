import AppKit
import SwiftUI

/// macOS 13 keyboard bridge for the review screen.
///
/// `.onKeyPress` needs macOS 14; the app floor is 13 (plan.md, Decision 2).
/// An `NSView` in the responder chain is the 13-compatible route: Space marks
/// the focused photo, Return/Down advance, Up steps back. Button
/// key-equivalents keep precedence where the responder chain gives it to them.
struct KeyDownBridge: NSViewRepresentable {
    var onSpace: () -> Void
    var onAdvance: () -> Void
    var onBack: () -> Void

    func makeNSView(context: Context) -> KeyCatcher {
        let view = KeyCatcher()
        view.onSpace = onSpace
        view.onAdvance = onAdvance
        view.onBack = onBack
        // Take focus as soon as it is in the window so keystrokes arrive
        // without a click.
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ view: KeyCatcher, context: Context) {
        view.onSpace = onSpace
        view.onAdvance = onAdvance
        view.onBack = onBack
    }

    final class KeyCatcher: NSView {
        var onSpace: () -> Void = {}
        var onAdvance: () -> Void = {}
        var onBack: () -> Void = {}

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }

        override func keyDown(with event: NSEvent) {
            // Space arrives as a plain character, not a SpecialKey.
            if event.charactersIgnoringModifiers == " " {
                onSpace()
                return
            }
            switch event.specialKey {
            case .carriageReturn, .downArrow:
                onAdvance()
            case .upArrow:
                onBack()
            default:
                super.keyDown(with: event)
            }
        }
    }
}

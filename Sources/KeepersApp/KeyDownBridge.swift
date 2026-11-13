import AppKit
import SwiftUI

/// macOS 13 keyboard bridge (`.onKeyPress` needs macOS 14).
///
/// An `NSView` in the responder chain. Focus capture happens in
/// `viewDidMoveToWindow`, not `makeNSView`: at construction the view may not
/// be in a window yet (sheets especially), and a 0-size background view must
/// still become first responder for keystrokes to arrive without a click.
///
/// The bridge reports raw key roles; each screen maps them to its own flow:
/// review (Space marks, Return/Down advance, Up back), compare (Space marks,
/// Left/Right/Up/Down step, Return validates the group, Esc closes).
struct KeyDownBridge: NSViewRepresentable {
    var onSpace: (() -> Void)? = nil
    var onLeft: (() -> Void)? = nil
    var onRight: (() -> Void)? = nil
    var onUp: (() -> Void)? = nil
    var onDown: (() -> Void)? = nil
    var onReturn: (() -> Void)? = nil
    var onEscape: (() -> Void)? = nil

    func makeNSView(context: Context) -> KeyCatcher {
        let view = KeyCatcher()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: KeyCatcher, context: Context) {
        apply(to: view)
    }

    private func apply(to view: KeyCatcher) {
        view.onSpace = onSpace
        view.onLeft = onLeft
        view.onRight = onRight
        view.onUp = onUp
        view.onDown = onDown
        view.onReturn = onReturn
        view.onEscape = onEscape
    }

    final class KeyCatcher: NSView {
        var onSpace: (() -> Void)?
        var onLeft: (() -> Void)?
        var onRight: (() -> Void)?
        var onUp: (() -> Void)?
        var onDown: (() -> Void)?
        var onReturn: (() -> Void)?
        var onEscape: (() -> Void)?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // Sheets become key only after presentation; capturing on this
            // run-loop turn (not construction) is what makes Esc/arrows work
            // in compare mode without a click.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.window?.makeFirstResponder(self)
            }
        }

        override func keyDown(with event: NSEvent) {
            // Space and Esc arrive as characters, not SpecialKeys on AppKit.
            if event.charactersIgnoringModifiers == " " {
                onSpace?()
                return
            }
            if event.charactersIgnoringModifiers == "\u{1B}" {
                onEscape?()
                return
            }
            switch event.specialKey {
            case .leftArrow:
                onLeft?()
            case .rightArrow:
                onRight?()
            case .upArrow:
                onUp?()
            case .downArrow:
                onDown?()
            case .carriageReturn, .newline:
                onReturn?()
            default:
                super.keyDown(with: event)
            }
        }
    }
}

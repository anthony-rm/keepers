import AppKit
import SwiftUI

/// macOS 13 keyboard bridge (`.onKeyPress` needs macOS 14).
///
/// An `NSView` in the responder chain plus a window-scoped local key monitor:
/// the monitor makes the shortcuts work even when a bottom-bar control holds
/// first responder, and it only claims events for its own window so the compare
/// sheet and the review stream never fight over keys.
///
/// The bridge reports raw key roles; each screen maps them to its own flow:
/// review (Space marks, Return/Down advance, Up back, Esc stops a rescan),
/// compare (Space marks, arrows/Return move and finish, Esc closes, Cmd+Delete
/// commits from either).
struct KeyDownBridge: NSViewRepresentable {
    var onSpace: (() -> Void)? = nil
    var onLeft: (() -> Void)? = nil
    var onRight: (() -> Void)? = nil
    var onUp: (() -> Void)? = nil
    var onDown: (() -> Void)? = nil
    var onReturn: (() -> Void)? = nil
    var onEscape: (() -> Void)? = nil
    var onCommandDelete: (() -> Void)? = nil
    var onSwipeLeft: (() -> Void)? = nil
    var onSwipeRight: (() -> Void)? = nil
    var onDigit: ((Int) -> Void)? = nil
    var onCharacter: ((String) -> Void)? = nil

    func makeNSView(context: Context) -> KeyCatcher {
        let view = KeyCatcher()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: KeyCatcher, context: Context) {
        apply(to: view)
    }

    static func dismantleNSView(_ nsView: KeyCatcher, coordinator: ()) {
        nsView.tearDown()
    }

    private func apply(to view: KeyCatcher) {
        view.onSpace = onSpace
        view.onLeft = onLeft
        view.onRight = onRight
        view.onUp = onUp
        view.onDown = onDown
        view.onReturn = onReturn
        view.onEscape = onEscape
        view.onCommandDelete = onCommandDelete
        view.onSwipeLeft = onSwipeLeft
        view.onSwipeRight = onSwipeRight
        view.onDigit = onDigit
        view.onCharacter = onCharacter
        view.updateMonitorsIfNeeded()
    }

    final class KeyCatcher: NSView {
        var onSpace: (() -> Void)?
        var onLeft: (() -> Void)?
        var onRight: (() -> Void)?
        var onUp: (() -> Void)?
        var onDown: (() -> Void)?
        var onReturn: (() -> Void)?
        var onEscape: (() -> Void)?
        var onCommandDelete: (() -> Void)?
        var onSwipeLeft: (() -> Void)?
        var onSwipeRight: (() -> Void)?
        var onDigit: ((Int) -> Void)?
        var onCharacter: ((String) -> Void)?

        private var monitor: Any?
        private var scrollMonitor: Any?
        private var swipeAccumX: CGFloat = 0
        private var swipeAccumY: CGFloat = 0
        private var swipeFired = false
        private var swipeReset: DispatchWorkItem?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else {
                tearDown()
                return
            }
            installMonitorIfNeeded()
            installScrollMonitorIfNeeded()
            // Sheets become key only after presentation; capturing on this
            // run-loop turn (not construction) is what makes Esc/arrows work
            // in compare mode without a click.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.window?.makeFirstResponder(self)
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            swipeReset?.cancel()
        }

        func tearDown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let scrollMonitor {
                NSEvent.removeMonitor(scrollMonitor)
                self.scrollMonitor = nil
            }
            swipeReset?.cancel()
            swipeReset = nil
        }

        func updateMonitorsIfNeeded() {
            guard window != nil else { return }
            installMonitorIfNeeded()
            installScrollMonitorIfNeeded()
        }

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                return self.handle(event) ? nil : event
            }
        }

        private func installScrollMonitorIfNeeded() {
            guard scrollMonitor == nil else { return }
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                return self.handleScroll(event) ? nil : event
            }
        }

        /// Two-finger horizontal swipe on a trackpad: accumulated movement in
        /// one gesture, one callback per swipe (momentum is ignored), and
        /// vertical scrolling is left untouched for the stream.
        private func handleScroll(_ event: NSEvent) -> Bool {
            guard onSwipeLeft != nil || onSwipeRight != nil else { return false }
            guard event.hasPreciseScrollingDeltas else { return false }
            guard event.modifierFlags
                .intersection([.command, .option, .control, .shift]).isEmpty else { return false }
            // Momentum after the fingers lift must not fire a second swipe.
            guard event.momentumPhase.isEmpty else { return false }
            if event.phase == .began || event.phase == .mayBegin {
                swipeAccumX = 0
                swipeAccumY = 0
                swipeFired = false
            }
            swipeAccumX += event.scrollingDeltaX
            swipeAccumY += event.scrollingDeltaY
            scheduleSwipeReset()
            guard !swipeFired,
                  abs(swipeAccumX) > 70,
                  abs(swipeAccumX) > abs(swipeAccumY) * 1.6 else { return false }
            swipeFired = true
            // With natural scrolling, fingers moving left give a negative
            // horizontal delta: left swipe = next, right swipe = previous.
            if swipeAccumX < 0 {
                onSwipeLeft?()
            } else {
                onSwipeRight?()
            }
            return true
        }

        private func scheduleSwipeReset() {
            swipeReset?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.swipeAccumX = 0
                self?.swipeAccumY = 0
                self?.swipeFired = false
            }
            swipeReset = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }

        override func keyDown(with event: NSEvent) {
            if handle(event) { return }
            super.keyDown(with: event)
        }

        /// Returns true when the key was consumed by this bridge.
        private func handle(_ event: NSEvent) -> Bool {
            // Cmd+Delete commits, from either the main keyboard's delete key
            // (Backspace, keyCode 51) or forward delete (Fn+Delete, 117).
            let commandFlags = event.modifierFlags
                .intersection([.command, .option, .control, .shift])
            if commandFlags == .command, event.keyCode == 51 || event.keyCode == 117 {
                onCommandDelete?()
                return true
            }
            // Leave system shortcuts (Cmd/Option/Control combinations) alone.
            let hasSystemModifier = !event.modifierFlags
                .intersection([.command, .option, .control]).isEmpty
            guard !hasSystemModifier else { return false }

            // Space and Esc arrive as characters, not SpecialKeys on AppKit.
            if event.charactersIgnoringModifiers == " " {
                onSpace?()
                return true
            }
            if event.charactersIgnoringModifiers == "\u{1B}" {
                onEscape?()
                return true
            }
            // Digits 1–9 (compare: Keep Only This member N) and single plain
            // letters (compare: F toggles flicker). Only claimed when the
            // screen wiring a callback wants them, so review keys stay free.
            if let chars = event.charactersIgnoringModifiers, chars.count == 1,
               let digit = Int(chars), (1...9).contains(digit), let onDigit {
                onDigit(digit)
                return true
            }
            if let chars = event.charactersIgnoringModifiers?.lowercased(),
               chars.count == 1, chars.first!.isLetter, let onCharacter {
                onCharacter(chars)
                return true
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
                return false
            }
            return true
        }
    }
}

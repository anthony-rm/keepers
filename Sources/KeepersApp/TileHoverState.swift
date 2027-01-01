import Combine
import Foundation
import QuartzCore

/// Tiny per-tile hover state. `@State` does not compile with this CLT's
/// SwiftUI macros, so hover lives in an ObservableObject instead.
@MainActor
final class TileHoverState: ObservableObject {
    @Published var isHovering = false

    init() {
        ScrollActivityMonitor.shared.register(self)
    }

    /// Assignable only when the value changes: onHover fires repeatedly as
    /// cards pass under a stationary pointer while scrolling.
    func setHovering(_ hovering: Bool) {
        let next = hovering && !ScrollActivityMonitor.shared.isScrolling
        guard next != isHovering else { return }
        isHovering = next
    }

    /// Called by the monitor when a scroll gesture starts, so a lifted card
    /// drops back even if the pointer never moves.
    func clearForScroll() {
        guard isHovering else { return }
        isHovering = false
    }
}

/// True while a scroll gesture is active (and briefly after the last wheel
/// event). Deliberately not an ObservableObject: cards and tiles no longer
/// subscribe to it, so starting or stopping a scroll re-renders nothing.
/// Hover states register weakly and are cleared once, only when lifted.
@MainActor
final class ScrollActivityMonitor {
    static let shared = ScrollActivityMonitor()

    private(set) var isScrolling = false
    private var lastEvent: CFTimeInterval = 0
    private var idleTimer: Timer?
    private var hoverStates: [WeakHover] = []

    private struct WeakHover {
        weak var value: TileHoverState?
    }

    func register(_ state: TileHoverState) {
        hoverStates.removeAll { $0.value == nil }
        if !hoverStates.contains(where: { $0.value === state }) {
            hoverStates.append(WeakHover(value: state))
        }
    }

    func noteScroll() {
        lastEvent = CACurrentMediaTime()
        if !isScrolling {
            isScrolling = true
            for entry in hoverStates { entry.value?.clearForScroll() }
        }
        guard idleTimer == nil else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func tick() {
        guard CACurrentMediaTime() - lastEvent > 0.16 else { return }
        idleTimer?.invalidate()
        idleTimer = nil
        if isScrolling { isScrolling = false }
    }
}

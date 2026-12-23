import Combine
import Foundation
import QuartzCore

/// Tiny per-tile hover state. `@State` does not compile with this CLT's
/// SwiftUI macros, so hover lives in an ObservableObject instead.
@MainActor
final class TileHoverState: ObservableObject {
    @Published var isHovering = false

    /// Assignable only when the value changes: onHover fires repeatedly as
    /// cards pass under a stationary pointer while scrolling.
    func setHovering(_ hovering: Bool, whileScrolling: Bool) {
        let next = hovering && !whileScrolling
        guard next != isHovering else { return }
        isHovering = next
    }
}

/// True while a scroll gesture is active (and briefly after the last wheel
/// event). Publishing only at start/stop lets hover lift stay calm without
/// adding per-event SwiftUI work.
@MainActor
final class ScrollActivityMonitor: ObservableObject {
    static let shared = ScrollActivityMonitor()

    @Published private(set) var isScrolling = false
    private var lastEvent: CFTimeInterval = 0
    private var idleTimer: Timer?

    func noteScroll() {
        lastEvent = CACurrentMediaTime()
        if !isScrolling { isScrolling = true }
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

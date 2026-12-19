import Combine
import Foundation

/// Tiny per-tile hover state. `@State` does not compile with this CLT's
/// SwiftUI macros, so hover lives in an ObservableObject instead.
@MainActor
final class TileHoverState: ObservableObject {
    @Published var isHovering = false
}

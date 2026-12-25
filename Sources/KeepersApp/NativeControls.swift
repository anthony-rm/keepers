import AppKit
import SwiftUI

/// Native macOS 26+ Liquid Glass controls, with the pre-26 bordered styles as
/// fallback so the macOS 13 floor keeps working. Shared with Shrinkers so both
/// apps draw the same chrome, buttons and surfaces.

extension View {
    /// Primary action: tinted glass on macOS 26.1+, glass prominent on 26.0,
    /// bordered prominent before.
    func nativeProminentButton(tint: Color? = nil) -> some View {
        modifier(NativeProminentButtonModifier(tint: tint))
    }

    /// Secondary action: glass on macOS 26+, bordered before.
    func nativeButton() -> some View {
        modifier(NativeButtonModifier())
    }

    /// Text/icon action that lives inside a glass bottom bar without nesting
    /// another glass surface.
    func nativeBarButton() -> some View {
        modifier(NativeBarButtonModifier())
    }

    /// Icon-only action: glass circle on macOS 26+, bordered circle from 14+.
    func nativeIconButton() -> some View {
        modifier(NativeIconButtonModifier())
    }
}

private struct NativeBarButtonModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderless)
            .font(.callout.weight(.medium))
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.55))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
    }
}

extension View {
    /// The largest native control size available on the running system.
    func nativeProminentControlSize() -> some View {
        modifier(NativeProminentControlSizeModifier())
    }

    /// One consistent rounded shape for sibling action buttons.
    func nativeActionButtonShape() -> some View {
        modifier(NativeActionButtonShapeModifier())
    }

    /// Smooth numeric roll when a figure changes (macOS 14+).
    @ViewBuilder func nativeNumericTextTransition() -> some View {
        if #available(macOS 14.0, *) {
            self.contentTransition(.numericText())
        } else {
            self
        }
    }

    /// Symbol swap animation for selection indicators (macOS 14+).
    @ViewBuilder func nativeSymbolReplaceTransition() -> some View {
        if #available(macOS 14.0, *) {
            self.contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }
}

private struct NativeProminentControlSizeModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.controlSize(.extraLarge)
        } else {
            content.controlSize(.large)
        }
    }
}

private struct NativeActionButtonShapeModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonBorderShape(.capsule)
        } else if #available(macOS 14.0, *) {
            content.buttonBorderShape(.roundedRectangle(radius: 12))
        } else {
            content
        }
    }
}

private struct NativeProminentButtonModifier: ViewModifier {
    let tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.1, *) {
            // `.glassProminent` drops the capsule border shape in app windows;
            // the tinted glass style keeps it.
            content.buttonStyle(.glass(.regular.tint(tint ?? .accentColor))).buttonBorderShape(.capsule)
        } else if #available(macOS 26.0, *) {
            content.buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else if #available(macOS 14.0, *) {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius: 12)).tint(tint)
        } else {
            content.buttonStyle(.borderedProminent).tint(tint)
        }
        #else
        if #available(macOS 14.0, *) {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius: 12)).tint(tint)
        } else {
            content.buttonStyle(.borderedProminent).tint(tint)
        }
        #endif
    }
}

private struct NativeButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.capsule)
        } else if #available(macOS 14.0, *) {
            content.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 12))
        } else {
            content.buttonStyle(.bordered)
        }
        #else
        if #available(macOS 14.0, *) {
            content.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 12))
        } else {
            content.buttonStyle(.bordered)
        }
        #endif
    }
}

private struct NativeIconButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.circle)
        } else if #available(macOS 14.0, *) {
            content.buttonStyle(.bordered).buttonBorderShape(.circle)
        } else {
            content.buttonStyle(.bordered)
        }
        #else
        if #available(macOS 14.0, *) {
            content.buttonStyle(.bordered).buttonBorderShape(.circle)
        } else {
            content.buttonStyle(.bordered)
        }
        #endif
    }
}

extension View {
    /// Rounded content panel: Liquid Glass on macOS 26+, regular material before.
    func nativeGlassCard(cornerRadius: CGFloat = 16, interactive: Bool = false) -> some View {
        modifier(NativeGlassCardModifier(cornerRadius: cornerRadius, interactive: interactive))
    }

    /// Lightweight card for scrolling lists. Glass (and even material) makes
    /// every card recompute a backdrop as it moves; a solid control-background
    /// fill with a hairline and soft shadow reads the same at list density and
    /// keeps scrolling at display rate.
    func nativeScrollCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(NativeScrollCardModifier(cornerRadius: cornerRadius))
    }

    /// Floating bottom action bar: Liquid Glass capsule-panel on macOS 26+,
    /// material + hairline border + soft shadow before.
    func nativeGlassBar(cornerRadius: CGFloat = 22) -> some View {
        modifier(NativeGlassBarModifier(cornerRadius: cornerRadius))
    }

    /// Capsule chip/overlay surface: Liquid Glass on macOS 26+, material before.
    func nativeGlassPill(interactive: Bool = false) -> some View {
        modifier(NativeGlassPillModifier(interactive: interactive))
    }
}

private struct NativeGlassBarModifier: ViewModifier {
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
                .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
        }
        #else
        content
            .background(.regularMaterial, in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
        #endif
    }
}

private struct NativeGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
        }
        #else
        content
            .background(.regularMaterial, in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
        #endif
    }
}

private struct NativeScrollCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.09), radius: 5, y: 2)
    }
}

private struct NativeGlassPillModifier: ViewModifier {
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
        #else
        content.background(.regularMaterial, in: Capsule())
        #endif
    }
}

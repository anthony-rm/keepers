import AppKit
import KeepersCore
import KeepersPhotoKit
import PhotosUI
import SwiftUI

/// Side-by-side compare for one group.
///
/// Every member is shown together in a grid so duplicates can be judged in one
/// glance; the highlighted tile moves with the keyboard (←/→/↑/↓), Space or a
/// click marks it, double-click or pinch zooms to 100% with drag panning,
/// Return finishes the group, Esc or Done closes. The only chrome is the
/// "N of M" position — the one counter the UX contract allows.
///
/// All mutable state lives on `KeepersFlow`, not `@State`: the CLT does not ship
/// SwiftUI's State macro plugin, so `@State` does not compile on this machine.
struct CompareView: View {
    @ObservedObject var model: KeepersFlow
    @ObservedObject var images: ReviewImagesStore
    let group: KeepersCore.Group
    let onClose: () -> Void

    /// Sharpness scales with the display, not a fixed pixel count.
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var members: [String] { model.compareMembers }

    private var columnCount: Int {
        let count = members.count
        if count <= 2 { return max(1, count) }
        if count <= 4 { return 2 }
        return 3
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: max(1, columnCount))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(members, id: \.self) { identifier in
                            ComparePhotoCell(model: model, images: images,
                                             identifier: identifier,
                                             displayScale: displayScale)
                        }
                    }
                    .padding(20)
                    .animation(reduceMotion ? nil
                               : .spring(response: 0.34, dampingFraction: 0.82),
                               value: model.compareShowsBurstOnly)
                }
                .onChange(of: model.compareIndex) { _ in
                    if let identifier = model.compareIdentifier {
                        proxy.scrollTo(identifier, anchor: .center)
                    }
                }
            }
            footer
        }
        .frame(minWidth: 760, minHeight: 640)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08))
        .preferredColorScheme(.dark)
        .onAppear {
            CompareZoomLinkCoordinator.shared.normalizedCenter = CGPoint(x: 0.5, y: 0.5)
        }
        .onDisappear { model.closeCompare() }
        .background(
            KeyDownBridge(
                onSpace: { model.toggleFocusedMark() },
                onLeft: { model.moveCompareFocus(by: -1) },
                onRight: { model.moveCompareFocus(by: 1) },
                onUp: { model.moveCompareFocus(by: -columnCount) },
                onDown: { model.moveCompareFocus(by: columnCount) },
                onReturn: { model.validateCompareGroup(onClose: onClose) },
                onEscape: { model.closeCompare() },
                onCommandDelete: { Task { await model.commit() } },
                onDigit: { digit in model.keepOnlyCompareMember(at: digit - 1) },
                onCharacter: { character in
                    switch character {
                    case "f": model.toggleCompareFlicker()
                    case "o": model.toggleCompareOverlay()
                    case "m": model.toggleCompareMotion()
                    default: break
                    }
                }
            )
            .frame(width: 0, height: 0)
        )
        .onExitCommand { model.closeCompare() }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            // "N of M": the one counter the UX contract permits.
            Text(localized("%d of %d", min(model.compareIndex + 1, max(1, members.count)),
                           members.count))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            if model.compareHasBurstCluster {
                Button(model.compareShowsBurstOnly ? "Whole Group" : "Burst Only") {
                    model.toggleCompareBurstOnly()
                }
                .buttonStyle(.borderless)
                .help(model.compareShowsBurstOnly
                      ? "Show every photo in the group again"
                      : "Compare just the photos from one burst side by side")
                .accessibilityLabel(model.compareShowsBurstOnly
                                     ? "Show whole group" : "Burst only")
            }
            if model.compareHasLivePhoto {
                Button(model.compareMotionEnabled ? "Stop Motion" : "Motion") {
                    model.toggleCompareMotion()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(model.compareMotionEnabled ? Color.accentColor : Color.primary)
                .help(model.compareMotionEnabled
                      ? "Stop playing Live Photo motion (M)"
                      : "Play the focused Live Photo's motion (M)")
                .accessibilityLabel(model.compareMotionEnabled
                                     ? "Stop motion" : "Play Live Photo motion")
            }
            Button(model.compareOverlayEnabled ? "Stop Overlay" : "Overlay") {
                model.toggleCompareOverlay()
            }
            .buttonStyle(.borderless)
            .disabled(members.count < 2)
            .foregroundStyle(model.compareOverlayEnabled ? Color.accentColor : Color.primary)
            .help(model.compareOverlayEnabled
                  ? "Stop blending with the next photo (O)"
                  : "Blend with the next photo to spot differences (O)")
            .accessibilityLabel(model.compareOverlayEnabled
                                 ? "Stop overlay" : "Overlay with next photo")
            Button(model.compareFlickerEnabled ? "Stop Flicker" : "Flicker") {
                model.toggleCompareFlicker()
            }
            .buttonStyle(.borderless)
            .disabled(members.count < 2)
            .foregroundStyle(model.compareFlickerEnabled ? Color.accentColor : Color.primary)
            .help(model.compareFlickerEnabled
                  ? "Stop cross-fading with the next photo (F)"
                  : "Cross-fade with the next photo to spot differences (F)")
            .accessibilityLabel(model.compareFlickerEnabled
                                 ? "Stop flicker" : "Flicker with next photo")
            Button(model.compareLinkZoom ? "Unlink" : "Link") {
                model.toggleCompareZoomLink()
            }
            .buttonStyle(.borderless)
            .help(model.compareLinkZoom
                  ? "Stop zoomed tiles moving together"
                  : "Move zoomed tiles to the same region")
            .accessibilityLabel(model.compareLinkZoom
                                 ? "Unlink zoomed tiles" : "Link zoomed tiles")
            Button("Done") { onClose() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .padding(.top, 12)
        .background(.ultraThinMaterial)
    }
}

private struct ComparePhotoCell: View {
    @ObservedObject var model: KeepersFlow
    @ObservedObject var images: ReviewImagesStore
    let identifier: String
    let displayScale: CGFloat
    @StateObject private var hover = TileHoverState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let marked = model.isMarked(identifier)
        let reverted = model.isRevertedByPlan(identifier)
        let focused = model.compareIdentifier == identifier
        let image = images.image(for: identifier, fit: true)
        let overlayReference = focused ? model.compareOverlayReference : nil
        let blendIdentifier = focused ? (model.compareFlickerReference ?? overlayReference) : nil
        let blendImage = blendIdentifier.flatMap { images.image(for: $0, fit: true) }
        let showsMotion = focused && model.compareMotionEnabled
            && model.assetsByIdentifier[identifier]?.isLive == true
        let pixels = 700 * max(1, displayScale)
        let protected = model.assetsByIdentifier[identifier]
            .flatMap(PhotoTileView.protectedLabel)
        let awaitingUnlock = model.isAwaitingUnlockConfirmation(identifier)

        Rectangle()
            .fill(Color.primary.opacity(0.04))
            .aspectRatio(1, contentMode: .fit)
            .overlay(
                ZoomablePhotoView(
                    identifier: identifier,
                    image: image,
                    displayScale: displayScale,
                    linkEnabled: model.compareLinkZoom,
                    blendImage: blendImage,
                    blendStatic: overlayReference != nil,
                    onSingleClick: { model.compareTap(identifier) }
                )
                .saturation(marked && !reverted ? 0.2 : 1)
                .opacity(reverted ? 0.58 : (marked ? 0.78 : 1))
                .animation(reduceMotion ? nil
                           : .spring(response: 0.3, dampingFraction: 0.72),
                           value: marked)
            )
            .overlay {
                if showsMotion {
                    LivePhotoMotionView(identifier: identifier, pixelSize: pixels)
                }
            }
            .overlay {
                if image == nil {
                    PhotoLoadPlaceholder(store: images, identifier: identifier,
                                         fit: true, pixelSize: pixels)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if marked {
                    Image(systemName: reverted
                          ? "arrow.uturn.backward.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(reverted ? Color.secondary : Color.red)
                        .padding(10)
                        .transition(.scale(scale: 0.55).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !marked, let label = protected, !model.hasAnyUnlock(identifier) {
                    Text(awaitingUnlock ? "Allow deletion" : label)
                        .font(.caption2.weight(awaitingUnlock ? .semibold : .regular))
                        .foregroundStyle(awaitingUnlock ? Color.red : Color.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.thinMaterial, in: Capsule())
                        .padding(10)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if model.assetsByIdentifier[identifier]?.isLive == true {
                    Text("Live")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.thinMaterial, in: Capsule())
                        .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(borderColor(marked: marked, reverted: reverted, focused: focused),
                            lineWidth: focused ? 3 : 2)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
            )
            .scaleEffect(hover.isHovering && !reduceMotion && !marked ? 1.015 : 1)
            .shadow(color: .black.opacity(hover.isHovering ? 0.32 : 0),
                    radius: hover.isHovering ? 12 : 0, y: hover.isHovering ? 5 : 0)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.24, dampingFraction: 0.78),
                       value: hover.isHovering)
            .onHover { hover.isHovering = $0 }
            .id(identifier)
            .task(id: "\(identifier)|\(blendIdentifier ?? "")|\(Int(pixels))|\(image == nil)") {
                ThumbnailCoordinator.shared.request(identifier, pixelSize: pixels, fit: .fit)
                if let blendIdentifier {
                    ThumbnailCoordinator.shared.request(blendIdentifier, pixelSize: pixels, fit: .fit)
                }
            }
            .help("Click to mark or keep · double-click to zoom to 100% · F flickers · O overlays")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityLabel(marked: marked, protected: protected)))
            .accessibilityHint(Text("Marks this photo for deletion; double-click to zoom; press F to flicker"))
            .accessibilityAddTraits(marked ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction { model.compareTap(identifier) }
    }

    private func accessibilityLabel(marked: Bool, protected: String?) -> String {
        var parts = [marked ? "Marked for deletion" : "Photo"]
        if let protected { parts.append(protected) }
        if model.assetsByIdentifier[identifier]?.isLive == true {
            parts.append("Live Photo — kept or deleted as one item")
        }
        return parts.joined(separator: ", ")
    }

    private func borderColor(marked: Bool, reverted: Bool, focused: Bool) -> Color {
        if focused { return .accentColor }
        if marked { return reverted ? .secondary : .red }
        return .clear
    }
}

enum CompareWindowID {
    static let id = "compare"
}

/// Weak handle to the compare window so closing via Done/Esc/Return (which
/// mutate the model, not the window) can close it. `dismissWindow` is macOS 14
/// and the floor is 13, so this goes through AppKit.
enum CompareWindowHandle {
    static weak var window: NSWindow?

    static func close() {
        guard let window, window.isVisible else { return }
        window.performClose(nil)
    }
}

struct CompareWindowView: View {
    @ObservedObject var model: KeepersFlow
    @ObservedObject var images: ReviewImagesStore

    var body: some View {
        SwiftUI.Group {
            if let group = model.compareGroup {
                CompareView(model: model, images: images, group: group,
                            onClose: { model.closeCompare() })
                    .id(group.groupKey)
            } else {
                Color.clear.frame(minWidth: 480, minHeight: 320)
            }
        }
        .background(CompareWindowAccessor().frame(width: 0, height: 0))
        .onChange(of: model.compareGroup == nil) { isNil in
            if isNil { CompareWindowHandle.close() }
        }
        .onDisappear { model.closeCompare() }
    }
}

private struct CompareWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> CompareWindowBinderView {
        CompareWindowBinderView()
    }

    func updateNSView(_ view: CompareWindowBinderView, context: Context) {}
}

final class CompareWindowBinderView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            CompareWindowHandle.window = window
            if DemoMode.isActive {
                window.setFrameAutosaveName("KeepersDemoCompareWindow")
                DispatchQueue.main.async {
                    window.setContentSize(NSSize(width: 1000, height: 780))
                    window.center()
                }
            }
        }
    }
}

/// Plays a Live Photo's motion over a compare cell while Motion is on. The
/// PHLivePhoto is requested through KeepersPhotoKit; this view only presents
/// it and loops the playback until the toggle is turned off.
private struct LivePhotoMotionView: NSViewRepresentable {
    let identifier: String
    let pixelSize: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = PassthroughLivePhotoView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.delegate = context.coordinator
        context.coordinator.load(identifier: identifier, pixelSize: pixelSize, into: view)
        return view
    }

    func updateNSView(_ view: PHLivePhotoView, context: Context) {
        context.coordinator.load(identifier: identifier, pixelSize: pixelSize, into: view)
    }

    /// Asks the completion on the main thread; the loader callback arrives on
    /// an arbitrary queue.
    final class Coordinator: NSObject, PHLivePhotoViewDelegate, @unchecked Sendable {
        private var loadedKey: String?
        private weak var view: PHLivePhotoView?

        func load(identifier: String, pixelSize: CGFloat, into view: PHLivePhotoView) {
            self.view = view
            let key = "\(identifier)|\(Int(pixelSize))"
            guard loadedKey != key else { return }
            loadedKey = key
            LivePhotoMotionLoader.request(identifier: identifier,
                                          targetPixelSize: pixelSize) { [weak self] livePhoto in
                DispatchQueue.main.async {
                    guard let self, self.loadedKey == key else { return }
                    self.view?.livePhoto = livePhoto
                    if livePhoto != nil {
                        self.view?.startPlayback(with: .full)
                    }
                }
            }
        }

        func livePhotoView(_ livePhotoView: PHLivePhotoView,
                           didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.view?.startPlayback(with: .full)
            }
        }
    }
}

/// Clicks belong to the zoomable photo underneath: the motion overlay must
/// never swallow a mark or a double-click zoom.
private final class PassthroughLivePhotoView: PHLivePhotoView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

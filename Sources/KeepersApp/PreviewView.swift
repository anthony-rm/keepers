import AppKit
import KeepersCore
import KeepersPhotoKit
import SwiftUI

/// Full-window preview, one photo at a time — Space opens it over the focused
/// photo and closes it again. Left/Right step through the same group, Up/Down
/// jump to the first photo of another group, Return marks the shown photo for
/// deletion without closing, and Esc closes. All mutable state lives on
/// `KeepersFlow`, not `@State` (the CLT has no SwiftUI State macro plugin).
struct PhotoPreviewOverlay: View {
    @ObservedObject var model: KeepersFlow
    var images: ReviewImagesStore
    var palette: PhotoPalette? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var fade = PreviewFadeState()

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07)
                .ignoresSafeArea()
            if let palette {
                RadialGradient(colors: [Color(palette.primary).opacity(0.24), .clear],
                               center: .top, startRadius: 30, endRadius: 950)
                    .ignoresSafeArea()
                RadialGradient(colors: [Color(palette.accent).opacity(0.18), .clear],
                               center: .bottomTrailing, startRadius: 30, endRadius: 850)
                    .ignoresSafeArea()
            }
            VStack(spacing: 0) {
                topBar
                ZStack {
                    if let identifier = model.previewIdentifier {
                        previewLayers(for: identifier)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : DesignMotion.tint, value: palette)
        .accessibilityElement(children: .contain)
        .onAppear {
            fade.shownIdentifier = model.previewIdentifier
            fade.fadeTarget = nil
            fade.incomingOpacity = 1
            fade.outgoingOpacity = 1
        }
        .onChange(of: model.previewIdentifier) { identifier in
            transition(to: identifier)
        }
        .task(id: prefetchIdentifiers) {
            for member in prefetchIdentifiers {
                ThumbnailCoordinator.shared.request(member, pixelSize: DesignSize.previewImage, fit: .fit)
            }
        }
    }

    /// The shown photo and its immediate neighbours. Prefetching every member
    /// of a long group kept a preview-sized decode for all of them in memory
    /// (a 20-photo group cost hundreds of MB); the next photo loads as the
    /// user steps to it.
    private var prefetchIdentifiers: [String] {
        guard let current = model.previewIdentifier,
              let index = model.previewMembers.firstIndex(of: current) else { return [] }
        var identifiers = [current]
        if index > 0 { identifiers.append(model.previewMembers[index - 1]) }
        if index + 1 < model.previewMembers.count {
            identifiers.append(model.previewMembers[index + 1])
        }
        return identifiers
    }

    @ViewBuilder
    private func previewLayers(for identifier: String) -> some View {
        let previous = fade.shownIdentifier
        let crossGroup = previous.map {
            $0 != identifier && !model.previewMembers.contains($0)
        } ?? false
        let active = fade.fadeTarget == identifier
        if crossGroup, let previous {
            preview(for: previous)
                .opacity(active ? fade.outgoingOpacity : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        preview(for: identifier)
            .opacity(crossGroup ? (active ? fade.incomingOpacity : 0) : 1)
    }

    private func transition(to identifier: String?) {
        guard identifier != fade.shownIdentifier else { return }
        let previous = fade.shownIdentifier
        fade.generation += 1
        let generation = fade.generation
        guard let identifier else {
            fade.shownIdentifier = nil
            fade.fadeTarget = nil
            fade.outgoingOpacity = 1
            fade.incomingOpacity = 1
            return
        }
        // Same-group steps swap immediately; only a jump to another group
        // fades: old photo to the dark backdrop, then the new one in.
        let sameGroup = previous.map { model.previewMembers.contains($0) } ?? false
        guard !reduceMotion, let previous, previous != identifier, !sameGroup else {
            fade.shownIdentifier = identifier
            fade.fadeTarget = nil
            fade.outgoingOpacity = 1
            fade.incomingOpacity = 1
            return
        }
        fade.fadeTarget = identifier
        fade.outgoingOpacity = 1
        fade.incomingOpacity = 0
        withAnimation(.easeIn(duration: 0.10)) {
            fade.outgoingOpacity = 0
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard fade.generation == generation else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                fade.incomingOpacity = 1
            }
            try? await Task.sleep(nanoseconds: 170_000_000)
            guard fade.generation == generation else { return }
            fade.shownIdentifier = identifier
            fade.fadeTarget = nil
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                // "N of M": the one counter the UX contract permits.
                Text(localized("%d of %d",
                               min(model.previewPosition + 1, max(1, model.previewMembers.count)),
                               model.previewMembers.count))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Divider().frame(height: 20)
                if let identifier = model.previewIdentifier,
                   let group = model.visibleGroups.first(where: {
                       $0.assetIdentifiers.contains(identifier)
                   }) {
                    Button("Why") { model.openInspector(for: group) }
                        .nativeBarButton()
                        .help("Why these photos are grouped")
                        .accessibilityLabel("Why this group")
                    Button("Keep Only This") { model.deleteOthers(keeping: identifier) }
                        .nativeBarButton()
                        .help("Keep only the shown photo and unmark the rest of its group")
                        .accessibilityLabel("Keep only this photo")
                    Divider().frame(height: 20)
                }
                Button("Close") { model.closePreview() }
                    .nativeBarButton()
                    .help("Close preview (Space or Esc)")
                    .accessibilityLabel("Close the preview")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: DesignRadius.bar, tint: palette?.chromeTint)
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity)
    }

    private func preview(for identifier: String) -> some View {
        let marked = model.isMarked(identifier)
        let reverted = model.isRevertedByPlan(identifier)
        let asset = model.assetsByIdentifier[identifier]
        let protectedLabel = asset.flatMap(PhotoTileView.protectedLabel)
        let awaitingUnlock = model.isAwaitingUnlockConfirmation(identifier)

        return ZStack {
            PreviewImageLayer(identifier: identifier, images: images,
                              displayScale: displayScale,
                              onSingleClick: { model.handleTileTap(identifier) })
            .saturation(marked && !reverted ? 0.2 : 1)
            .opacity(reverted ? 0.58 : (marked ? 0.78 : 1))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: marked)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: DesignRadius.small))
        .overlay(alignment: .topTrailing) {
            if marked {
                Image(systemName: reverted
                      ? "arrow.uturn.backward.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(reverted ? Color.secondary : Color.red)
                    .padding(12)
                    .transition(.scale(scale: 0.55).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !marked, let label = protectedLabel, !model.hasAnyUnlock(identifier) {
                Text(awaitingUnlock ? localized("Allow deletion") : localized(label))
                    .font(.caption2.weight(awaitingUnlock ? .semibold : .regular))
                    .foregroundStyle(awaitingUnlock ? Color.red : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .nativeGlassPill(tint: palette?.chromeTint)
                    .padding(12)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if asset?.isLive == true {
                Text("Live")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .nativeGlassPill(tint: palette?.chromeTint)
                    .padding(12)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .help("Click to mark or keep · double-click to zoom to 100%")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel(for: identifier, marked: marked, protected: protectedLabel)))
        .accessibilityHint(Text("Left and Right move within the group, Up and Down move between groups, Return marks for deletion, Space or Escape closes"))
        .accessibilityAddTraits(marked ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            model.handleTileTap(identifier)
        }
    }

    private func accessibilityLabel(for identifier: String, marked: Bool,
                                    protected: String?) -> String {
        var parts = [marked ? localized("Marked for deletion") : localized("Photo")]
        if let protected { parts.append(localized(protected)) }
        if model.assetsByIdentifier[identifier]?.isLive == true {
            parts.append(localized("Live Photo, kept or deleted as one item"))
        }
        return parts.joined(separator: ", ")
    }
}

/// The photo area of one preview: observes only that photo's slot, so a
/// streaming thumbnail elsewhere on screen cannot re-render the overlay.
@MainActor
private struct PreviewImageLayer: View {
    let identifier: String
    let images: ReviewImagesStore
    let displayScale: CGFloat
    let onSingleClick: () -> Void
    @ObservedObject private var slot: ReviewImageSlot

    init(identifier: String, images: ReviewImagesStore, displayScale: CGFloat,
         onSingleClick: @escaping () -> Void) {
        self.identifier = identifier
        self.images = images
        self.displayScale = displayScale
        self.onSingleClick = onSingleClick
        _slot = ObservedObject(wrappedValue: images.slot(for: identifier, fit: true))
    }

    var body: some View {
        let image = slot.image
        let pixels = DesignSize.previewImage
        ZStack {
            Rectangle()
                .fill(Color.white.opacity(0.03))
                .aspectRatio(3 / 2, contentMode: .fit)
            ZoomablePhotoView(identifier: identifier, image: image,
                              displayScale: displayScale,
                              onSingleClick: onSingleClick)
            if image == nil {
                PhotoLoadPlaceholder(slot: slot, identifier: identifier,
                                     fit: true, pixelSize: pixels)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(identifier)|\(Int(pixels))|\(image == nil)") {
            ThumbnailCoordinator.shared.request(identifier, pixelSize: pixels, fit: .fit)
        }
    }
}

/// Drives the preview's group-switch fade without `@State` (the CLT cannot
/// expand SwiftUI's State macro): same-group steps swap instantly; a jump to
/// another group fades the old photo out and the new one in.
@MainActor
private final class PreviewFadeState: ObservableObject {
    @Published var shownIdentifier: String?
    @Published var fadeTarget: String?
    @Published var outgoingOpacity: Double = 1
    @Published var incomingOpacity: Double = 1
    var generation = 0
}

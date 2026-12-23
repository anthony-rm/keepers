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
    @ObservedObject var images: ReviewImagesStore
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var fade = PreviewFadeState()

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                ZStack {
                    if let outgoing = fade.outgoingIdentifier {
                        preview(for: outgoing)
                            .opacity(fade.outgoingOpacity)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    if let identifier = model.previewIdentifier {
                        // While the model has already moved to the next photo
                        // but the fade state has not caught up, keep the
                        // incoming photo hidden so it cannot flash for a frame.
                        let visible = (fade.currentIdentifier ?? identifier) == identifier
                            ? fade.incomingOpacity : 0
                        preview(for: identifier)
                            .opacity(visible)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .onAppear {
            fade.currentIdentifier = model.previewIdentifier
            fade.outgoingIdentifier = nil
            fade.incomingOpacity = 1
        }
        .onChange(of: model.previewIdentifier) { identifier in
            transition(to: identifier)
        }
        .task(id: model.previewMembers) {
            let pixels = 700 * max(1, displayScale)
            for member in model.previewMembers {
                ThumbnailCoordinator.shared.request(member, pixelSize: pixels, fit: .fit)
            }
        }
    }

    private func transition(to identifier: String?) {
        guard identifier != fade.currentIdentifier else { return }
        let previous = fade.currentIdentifier
        fade.generation += 1
        let generation = fade.generation
        guard let identifier else {
            fade.currentIdentifier = nil
            fade.outgoingIdentifier = nil
            fade.incomingOpacity = 1
            return
        }
        guard !reduceMotion, let previous, previous != identifier else {
            fade.currentIdentifier = identifier
            fade.outgoingIdentifier = nil
            fade.outgoingOpacity = 1
            fade.incomingOpacity = 1
            return
        }
        // Fade the old photo to the dark backdrop, then fade the next one in.
        // A cross-dissolve ghosts two different photos over each other.
        fade.outgoingIdentifier = previous
        fade.outgoingOpacity = 1
        fade.incomingOpacity = 0
        fade.currentIdentifier = identifier
        withAnimation(.easeIn(duration: 0.10)) {
            fade.outgoingOpacity = 0
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard fade.generation == generation else { return }
            fade.outgoingIdentifier = nil
            withAnimation(.easeOut(duration: 0.16)) {
                fade.incomingOpacity = 1
            }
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
                Button("Close") { model.closePreview() }
                    .nativeBarButton()
                    .help("Close preview (Space or Esc)")
                    .accessibilityLabel("Close the preview")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: 22)
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity)
    }

    private func preview(for identifier: String) -> some View {
        let image = images.image(for: identifier, fit: true)
        let marked = model.isMarked(identifier)
        let reverted = model.isRevertedByPlan(identifier)
        let asset = model.assetsByIdentifier[identifier]
        let protectedLabel = asset.flatMap(PhotoTileView.protectedLabel)
        let awaitingUnlock = model.isAwaitingUnlockConfirmation(identifier)
        let pixels = 700 * max(1, displayScale)

        return ZStack {
            Rectangle()
                .fill(Color.white.opacity(0.03))
                .aspectRatio(3 / 2, contentMode: .fit)
            ZoomablePhotoView(
                identifier: identifier,
                image: image,
                displayScale: displayScale,
                onSingleClick: { model.handleTileTap(identifier) }
            )
            .saturation(marked && !reverted ? 0.2 : 1)
            .opacity(reverted ? 0.58 : (marked ? 0.78 : 1))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: marked)
            if image == nil {
                PhotoLoadPlaceholder(store: images, identifier: identifier,
                                     fit: true, pixelSize: pixels)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8))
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
                Text(awaitingUnlock ? "Allow deletion" : label)
                    .font(.caption2.weight(awaitingUnlock ? .semibold : .regular))
                    .foregroundStyle(awaitingUnlock ? Color.red : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .nativeGlassPill()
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
                    .nativeGlassPill()
                    .padding(12)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .task(id: "\(identifier)|\(Int(pixels))|\(image == nil)") {
            ThumbnailCoordinator.shared.request(identifier, pixelSize: pixels, fit: .fit)
        }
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
        var parts = [marked ? "Marked for deletion" : "Photo"]
        if let protected { parts.append(protected) }
        if model.assetsByIdentifier[identifier]?.isLive == true {
            parts.append("Live Photo — kept or deleted as one item")
        }
        return parts.joined(separator: ", ")
    }
}

/// Drives the preview's sequential fade without `@State` (the CLT cannot
/// expand SwiftUI's State macro): old photo fades out, then the next fades in.
@MainActor
private final class PreviewFadeState: ObservableObject {
    @Published var currentIdentifier: String?
    @Published var outgoingIdentifier: String?
    @Published var outgoingOpacity: Double = 1
    @Published var incomingOpacity: Double = 1
    var generation = 0
}

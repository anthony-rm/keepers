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

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                ZStack {
                    if let identifier = model.previewIdentifier {
                        preview(for: identifier)
                            .id(identifier)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18),
                           value: model.previewIdentifier)
            }
        }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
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
        .accessibilityLabel(Text(accessibilityLabel(marked: marked, protected: protectedLabel)))
        .accessibilityHint(Text("Left and Right move within the group, Up and Down move between groups, Return marks for deletion, Space or Escape closes"))
        .accessibilityAddTraits(marked ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            model.handleTileTap(identifier)
        }
    }

    private func accessibilityLabel(marked: Bool, protected: String?) -> String {
        var parts = [marked ? "Marked for deletion" : "Photo"]
        if let protected { parts.append(protected) }
        if let identifier = model.previewIdentifier,
           model.assetsByIdentifier[identifier]?.isLive == true {
            parts.append("Live Photo — kept or deleted as one item")
        }
        return parts.joined(separator: ", ")
    }
}

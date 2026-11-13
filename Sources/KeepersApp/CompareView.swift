import KeepersCore
import SwiftUI

/// Fullscreen compare for one group (Task 11's deferred piece; the user
/// confirmed it is required).
///
/// One photo fills the sheet; Space or click marks the shown photo; ←/→ (and
/// Up/Down via the review screen's key bridge) step through the group; Done or
/// Esc closes. The only chrome is the "N of M" position — the one counter the
/// UX contract allows — and the same red-mark language as the stream.
///
/// All mutable state lives on `KeepersFlow`, not `@State`: the CLT does not ship
/// SwiftUI's State macro plugin, so `@State` does not compile on this machine.
struct CompareView: View {
    @ObservedObject var model: KeepersFlow
    @ObservedObject var images: ReviewImagesStore
    let group: KeepersCore.Group
    let onClose: () -> Void

    /// Fullscreen sharpness scales with the display, not a fixed 1400: a 5K
    /// panel needs roughly twice the pixels a 1x panel does.
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 0) {
            photoArea
            footer
        }
        .frame(minWidth: 640, minHeight: 640)
        .background(.background)
        .onDisappear { model.closeCompare() }
    }

    private var identifier: String {
        model.compareIdentifier ?? group.assetIdentifiers.first ?? ""
    }

    private var photoArea: some View {
        let marked = model.isMarked(identifier)
        return Button {
            model.handleTileTap(identifier)
        } label: {
            ZStack(alignment: .topTrailing) {
                // Fullscreen: fit (whole photo visible), expanded, and
                // ~1400 px requested so the photo is sharp, not an upscaled
                // review tile.
                ThumbnailView(identifier: identifier, store: images,
                              pointSize: 600, fit: true, expands: true,
                              displayScale: displayScale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if marked {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.red)
                        .padding(20)
                }
            }
        }
        .buttonStyle(.plain)
        .padding(24)
        // VoiceOver parity with the stream tile (Task 14 rules).
        .accessibilityLabel(Text(marked ? "Marked for deletion" : "Photo"))
        .accessibilityHint(Text("Marks this photo for deletion"))
        .accessibilityAddTraits(marked ? [.isSelected] : [])
        .focusable()
        // macOS 13 keyboard: .onKeyPress is 14+, so key events ride the same
        // KeyDownBridge pattern as ReviewView. This bridge defers to the
        // model's compare-mode movement, which clamps within the group.
        .background(
            KeyDownBridge(
                onSpace: { model.handleTileTap(identifier) },
                onLeft: { model.retreatWithinFocusedGroup() },
                onRight: { model.advanceWithinFocusedGroup() },
                onUp: { model.retreatWithinFocusedGroup() },
                onDown: { model.advanceWithinFocusedGroup() },
                onReturn: { model.validateCompareGroup(onClose: onClose) },
                onEscape: { model.closeCompare() }
            )
            .frame(width: 0, height: 0)
        )
    }

    private var footer: some View {
        HStack {
            // "N of M": the one counter the UX contract permits.
            Text("\(model.compareIndex + 1) of \(group.assetIdentifiers.count)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("Done") { onClose() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }
}

import KeepersCore
import SwiftUI

/// User-opened inspector behind the card's Why button. The stream stays
/// words-only; this sheet is where the grouping evidence and photo details
/// are allowed to appear.
struct GroupInspectorView: View {
    @ObservedObject var model: KeepersFlow
    var images: ReviewImagesStore
    let group: KeepersCore.Group
    @Environment(\.displayScale) private var displayScale

    private var explanation: GroupExplanation {
        model.inspectedExplanation
            ?? explainGroup(group, assetsByIdentifier: model.assetsByIdentifier)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            whySection
            photoSection
        }
        .padding(24)
        .frame(minWidth: 680, minHeight: 460)
        .accessibilityElement(children: .contain)
        .onExitCommand { model.closeInspector() }
        .task(id: group.groupKey) { await model.loadInspectorSizes() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Why This Group")
                .font(.title3.weight(.semibold))
            Spacer()
            Button("Done") { model.closeInspector() }
                .nativeButton()
                .keyboardShortcut(.cancelAction)
        }
    }

    private var whySection: some View {
        let explanation = explanation
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(explanation.title)
                    .font(.headline)
                Text(explanation.confidenceLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .nativeGlassPill()
            }
            ForEach(explanation.reasons, id: \.self) { reason in
                Text("• \(reason)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let protected = explanation.protectedSummary {
                Text(protected)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var photoSection: some View {
        ScrollView(.vertical) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 190, maximum: 190),
                                   spacing: 14, alignment: .top)],
                alignment: .leading,
                spacing: 16
            ) {
                ForEach(group.assetIdentifiers, id: \.self) { identifier in
                    photoCard(identifier)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func photoCard(_ identifier: String) -> some View {
        let asset = model.assetsByIdentifier[identifier]
        let marked = model.isMarked(identifier)
        let reverted = model.isRevertedByPlan(identifier)
        let info = Self.infoLines(for: asset, size: model.inspectedSizes[identifier])
        let words = Self.wordLabels(for: asset)

        return VStack(alignment: .leading, spacing: 7) {
            Button {
                model.handleTileTap(identifier)
            } label: {
                ThumbnailView(identifier: identifier, store: images,
                              pointSize: 190, fit: true, displayScale: displayScale)
                    .saturation(marked && !reverted ? 0.2 : 1)
                    .opacity(reverted ? 0.58 : (marked ? 0.78 : 1))
                    .clipShape(RoundedRectangle(cornerRadius: DesignRadius.medium))
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignRadius.medium)
                            .stroke(marked ? (reverted ? Color.secondary : Color.red)
                                           : Color.primary.opacity(0.08),
                                    lineWidth: marked ? 2 : 1)
                    )
                    .overlay(alignment: .bottomLeading) {
                        Text(localized(marked ? "Marked for deletion" : "Keeping"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(marked && !reverted ? Color.red : Color.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .nativeGlassPill()
                            .padding(8)
                    }
            }
            .buttonStyle(.plain)
            .frame(width: 190, height: 190)
            .help(marked ? localized("Click to keep this photo")
                         : localized("Click to mark this photo for deletion"))
            .accessibilityLabel(localized(marked ? "Marked for deletion" : "Keeping"))
            .accessibilityHint("Toggles whether this photo moves to Recently Deleted")

            ForEach(info, id: \.self) { line in
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            if !words.isEmpty {
                Text(words.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 190, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private static func infoLines(for asset: AssetSnapshot?, size: Int64?) -> [String] {
        guard let asset else { return [] }
        var lines: [String] = []
        if let date = asset.creationDate {
            lines.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        if asset.pixelWidth > 0, asset.pixelHeight > 0 {
            let dimensions = "\(asset.pixelWidth) × \(asset.pixelHeight)"
            if let size, size > 0 {
                let bytes = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                lines.append("\(dimensions) · \(bytes)")
            } else {
                lines.append(dimensions)
            }
        } else if let size, size > 0 {
            lines.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return lines
    }

    private static func wordLabels(for asset: AssetSnapshot?) -> [String] {
        guard let asset else { return [] }
        var labels: [String] = []
        if asset.isFavorite { labels.append(localized("Favorite")) }
        if asset.hasAdjustments { labels.append(localized("Edited")) }
        if asset.isHidden { labels.append(localized("Hidden")) }
        if asset.isLive { labels.append(localized("Live")) }
        return labels
    }
}

import KeepersCore
import SwiftUI

/// User-opened inspector behind the card's Why button. The stream stays
/// words-only; this sheet is where the grouping evidence and photo details
/// are allowed to appear.
struct GroupInspectorView: View {
    @ObservedObject var model: KeepersFlow
    var images: ReviewImagesStore
    let group: KeepersCore.Group

    private var explanation: GroupExplanation {
        model.inspectedExplanation
            ?? explainGroup(group, assetsByIdentifier: model.assetsByIdentifier)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            whySection
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(minWidth: 520, minHeight: 300)
        .accessibilityElement(children: .contain)
        .onExitCommand { model.closeInspector() }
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
}

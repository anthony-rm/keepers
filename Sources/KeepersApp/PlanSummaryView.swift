import KeepersCore
import SwiftUI

/// Read-only plan summary: opened from File > Before You Move… or the review
/// bar while a deletion mark exists. It never commits; the Move button stays
/// the only action.
struct PlanSummaryView: View {
    @ObservedObject var model: KeepersFlow

    private var summary: MoveSummary { model.moveSummary }

    var body: some View {
        let summary = summary
        VStack(alignment: .leading, spacing: 18) {
            Text("Before You Move")
                .font(.title2.weight(.semibold))

            HStack(alignment: .top, spacing: 44) {
                stat("\(summary.photosMoving)", localized("Photos moving"))
                stat("\(summary.groupsAffected)", localized("Groups"))
                stat(spaceText(summary), localized("Space"))
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nativeGlassCard(cornerRadius: DesignRadius.card)

            VStack(alignment: .leading, spacing: 9) {
                row(localized("Photos staying"), "\(summary.photosStaying)")
                row(localized("Protected, left in place"), "\(summary.protectedStaying)")
                if summary.leftAloneGroups > 0 {
                    row(localized("Groups left alone"), "\(summary.leftAloneGroups)")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nativeScrollCard(cornerRadius: DesignRadius.medium)

            if summary.isBlocked {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Needs your attention")
                        .font(.callout.weight(.medium))
                    Text(model.commitBlockerMessage ?? localized("Some photos cannot be deleted."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if model.markedSizedPhotos > 0 && model.markedSizedPhotos < summary.photosMoving {
                Text("Space is estimated.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Text("Marked photos move to Recently Deleted in Photos for 30 days.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Done") { model.dismissPlanSummary() }
                    .nativeButton()
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(minWidth: 540)
        .accessibilityElement(children: .contain)
        .onExitCommand { model.dismissPlanSummary() }
        .task { await model.loadPlanSummarySizes() }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.callout.weight(.medium))
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func spaceText(_ summary: MoveSummary) -> String {
        guard model.markedSizedPhotos > 0 else { return "—" }
        let bytes = ByteCountFormatter.string(fromByteCount: model.markedBytes,
                                              countStyle: .file)
        return localized("~ %@", bytes)
    }
}

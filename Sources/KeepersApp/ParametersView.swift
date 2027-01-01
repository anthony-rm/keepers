import KeepersCore
import SwiftUI

/// The Parameters window (⌘,): grouping, opt-in passes, review filters, and
/// optional power-user overrides. Defaults work well for most people; the
/// fine-tuning rows stay off until switched on, and Reset puts everything
/// back. Nothing here deletes anything — the commit button stays the only
/// action that moves photos.
struct ParametersView: View {
    @ObservedObject var model: KeepersFlow
    @StateObject private var quietDraft = QuietPeriodDraft()

    private var controlsDisabled: Bool {
        model.isCommitting || model.reclusterPending || model.passesPending
    }

    private var statusTitle: String {
        if model.isCommitting {
            return localized("Moving your photos to Recently Deleted…")
        }
        return model.scanLabel.isEmpty
            ? localized("Updating your matches")
            : model.scanLabel
    }

    private var statusDetail: String {
        model.isCommitting ? "" : model.scanDetail
    }

    private var draftStop: GroupingSettings.Sensitivity {
        .atSliderIndex(Int(model.sensitivityDragIndex.rounded()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Parameters")
                .font(.title3.weight(.semibold))

            if model.isCommitting || model.scanInProgress {
                HStack(alignment: .top, spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(statusTitle)
                            .font(.caption)
                        if !statusDetail.isEmpty {
                            Text(statusDetail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .nativeGlassCard(cornerRadius: DesignRadius.medium)
                .transition(.opacity)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    groupingSection
                    moreMatchesSection
                    reviewSection
                    leaveAloneSection
                    fineTuningSection
                }
                .padding(.vertical, 2)
            }
            .disabled(controlsDisabled)

            HStack {
                Button("Reset to Defaults") {
                    Task { await model.resetParameters() }
                }
                .nativeButton()
                .disabled(!model.hasCustomParameters || controlsDisabled)
                Spacer()
                Button("Done") {
                    model.parametersPresented = false
                }
                .nativeProminentButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 540, height: 520)
        .onExitCommand { model.parametersPresented = false }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Grouping

    private var groupingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Grouping")
                .font(.headline)
            HStack(spacing: 10) {
                Text("Strict")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Slider(
                    value: $model.sensitivityDragIndex,
                    in: 0...Double(GroupingSettings.Sensitivity.allCases.count - 1),
                    step: 1,
                    onEditingChanged: { editing in
                        guard !editing else { return }
                        Task { await model.commitSensitivityDrag() }
                    }
                )
                .accessibilityLabel("Grouping")
                .accessibilityHint("Drag between Strict and Loose")
                Text("Loose")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Text(stopTitle(draftStop))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func stopTitle(_ stop: GroupingSettings.Sensitivity) -> String {
        switch stop {
        case .closer: return localized("Closer")
        case .slightlyCloser: return localized("Slightly closer")
        case .normal: return localized("Normal")
        case .slightlyWider: return localized("Slightly wider")
        case .wider: return localized("Wider")
        }
    }

    // MARK: - More matches

    private var moreMatchesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("More matches")
                .font(.headline)
            Toggle("Include screenshots", isOn: Binding(
                get: { model.screenshotsEnabled },
                set: { _ in Task { await model.toggleScreenshots() } }
            ))
            .toggleStyle(.checkbox)
            .help("Also group screenshots taken on different days")
            Toggle("Include copies", isOn: Binding(
                get: { model.lookalikesEnabled },
                set: { _ in Task { await model.toggleLookalikes() } }
            ))
            .toggleStyle(.checkbox)
            .help("Also group re-imported copies and look-alikes")
        }
    }

    // MARK: - Review

    private var reviewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Review")
                .font(.headline)
            if !model.albums.isEmpty {
                settingsRow("Album") {
                    Picker("Album", selection: Binding(
                        get: { model.selectedAlbumID ?? "" },
                        set: { selected in
                            Task { await model.setAlbum(selected.isEmpty ? nil : selected) }
                        }
                    )) {
                        Text("All albums").tag("")
                        ForEach(model.albums) { album in
                            Text(album.title).tag(album.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .help("Review only the photos in one album")
                    .accessibilityLabel("Album")
                    .accessibilityValue(model.selectedAlbumTitle ?? "All albums")
                }
            }
            settingsRow("Order") {
                Picker("Order", selection: Binding(
                    get: { model.groupOrder },
                    set: { model.setGroupOrder($0) }
                )) {
                    Text("Newest").tag(GroupOrderMode.newest)
                    Text("Oldest").tag(GroupOrderMode.oldest)
                    Text("Largest groups").tag(GroupOrderMode.largest)
                    Text("Shuffled").tag(GroupOrderMode.shuffled)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .help("Choose the order of groups (⇧⌘S shuffles)")
                .accessibilityLabel("Group order")
                .accessibilityHint("Newest, Oldest, Largest groups, or Shuffled")
            }
            Toggle("Unfinished only", isOn: $model.showOnlyUnfinished)
                .toggleStyle(.checkbox)
                .help("Hide groups finished with Finish.")
            Toggle("Bursts only", isOn: $model.showBurstsOnly)
                .toggleStyle(.checkbox)
                .help("Show only groups with a burst.")
            Toggle("Certain matches only", isOn: $model.certainOnly)
                .toggleStyle(.checkbox)
                .help("Show only groups that looked clearly alike.")
        }
    }

    // MARK: - Leave Alone

    private var leaveAloneSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Leave Alone")
                .font(.headline)
                .help("Groups with a protected photo are left out of review.")
            if !model.albums.filter(\.isUserAlbum).isEmpty {
                Toggle("Protect photos in albums", isOn: Binding(
                    get: { model.protections.protectPhotosInAnyAlbum },
                    set: { on in
                        var next = model.protections
                        next.protectPhotosInAnyAlbum = on
                        Task { await model.setProtections(next) }
                    }
                ))
                .toggleStyle(.checkbox)
                .help("Leave out every group that includes a photo in any album.")
                if !model.protections.protectPhotosInAnyAlbum {
                    Menu {
                        ForEach(model.albums.filter(\.isUserAlbum)) { album in
                            Button {
                                toggleProtectedAlbum(album)
                            } label: {
                                HStack {
                                    Text(album.title)
                                    if model.protections.protectedAlbumIDs.contains(album.id) {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text("Albums to protect")
                    }
                    .help("Leave out every group that includes a photo in these albums.")
                    .accessibilityLabel("Albums to protect")
                }
            }
            settingsRow("From") {
                DatePicker("From", selection: $quietDraft.start, displayedComponents: .date)
                    .labelsHidden()
                    .accessibilityLabel("From")
            }
            settingsRow("To") {
                DatePicker("To", selection: $quietDraft.end, displayedComponents: .date)
                    .labelsHidden()
                    .accessibilityLabel("To")
                Spacer()
                Button("Add Dates") { addQuietPeriod() }
                    .nativeButton()
                    .help("Leave out every group that includes a photo taken in these dates.")
            }
            ForEach(model.protections.quietPeriods) { period in
                HStack(spacing: 12) {
                    Text(verbatim: rangeText(period))
                        .font(.callout)
                        .monospacedDigit()
                    Spacer()
                    Button("Remove") { removeQuietPeriod(period) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove quiet dates")
                }
            }
        }
    }

    private func rangeText(_ period: QuietPeriod) -> String {
        let start = period.normalizedStart.formatted(date: .abbreviated, time: .omitted)
        let end = period.normalizedEnd.formatted(date: .abbreviated, time: .omitted)
        return "\(start) – \(end)"
    }

    private func addQuietPeriod() {
        var next = model.protections
        next.quietPeriods.append(QuietPeriod(start: quietDraft.start, end: quietDraft.end))
        Task { await model.setProtections(next) }
    }

    private func removeQuietPeriod(_ period: QuietPeriod) {
        var next = model.protections
        next.quietPeriods.removeAll { $0.id == period.id }
        Task { await model.setProtections(next) }
    }

    private func toggleProtectedAlbum(_ album: PhotoAlbum) {
        var next = model.protections
        if let index = next.protectedAlbumIDs.firstIndex(of: album.id) {
            next.protectedAlbumIDs.remove(at: index)
        } else {
            next.protectedAlbumIDs.append(album.id)
        }
        Task { await model.setProtections(next) }
    }

    // MARK: - Fine-tuning

    private var fineTuningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Fine-tuning")
                .font(.headline)
            OverrideSlider(
                title: localized("Likeness threshold"),
                enabled: Binding(
                    get: { model.groupingOverrides.likenessDistance != nil },
                    set: { on in Task { await model.toggleLikenessOverride(on) } }
                ),
                value: Binding(
                    get: { model.likenessOverrideDraft },
                    set: { model.likenessOverrideDraft = $0 }
                ),
                onCommit: { Task { await model.commitLikenessOverrideDrag() } },
                range: 0.30...0.85,
                display: { String(format: "%.2f", $0) },
                help: "Lower is stricter; higher is looser."
            )
            OverrideSlider(
                title: localized("Time reach"),
                enabled: Binding(
                    get: { model.groupingOverrides.timeReach != nil },
                    set: { on in Task { await model.toggleTimeReachOverride(on) } }
                ),
                value: Binding(
                    get: { model.timeReachOverrideDraft },
                    set: { model.timeReachOverrideDraft = $0 }
                ),
                onCommit: { Task { await model.commitTimeReachOverrideDrag() } },
                range: 0.5...2.0,
                display: { String(format: "× %.2f", $0) },
                help: "Scales grouping time windows."
            )
            OverrideSlider(
                title: localized("Burst slack"),
                enabled: Binding(
                    get: { model.groupingOverrides.burstSlack != nil },
                    set: { on in Task { await model.toggleBurstSlackOverride(on) } }
                ),
                value: Binding(
                    get: { model.burstSlackOverrideDraft },
                    set: { model.burstSlackOverrideDraft = $0 }
                ),
                onCommit: { Task { await model.commitBurstSlackOverrideDrag() } },
                range: 0...0.25,
                display: { String(format: "%.2f", $0) },
                help: "Extra likeness for rapid bursts."
            )
        }
    }

    private func settingsRow<Content: View>(_ title: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .frame(width: 168, alignment: .leading)
            content()
            Spacer()
        }
    }
}

/// Draft dates for the next quiet period. Kept off the flow: unsaved picks
/// must never affect grouping or marks.
private final class QuietPeriodDraft: ObservableObject {
    @Published var start: Date = Date()
    @Published var end: Date = Date()
}

/// A power-user override row: the title is the enable toggle, the slider stays
/// disabled until it is on, and the value shows the effective number. Mirrors
/// the Shrinkers settings pattern so the app family feels consistent.
private struct OverrideSlider: View {
    let title: String
    @Binding var enabled: Bool
    @Binding var value: Double
    let onCommit: () -> Void
    let range: ClosedRange<Double>
    let display: (Double) -> String
    var help: String = ""

    var body: some View {
        HStack(spacing: 12) {
            Toggle(title, isOn: $enabled)
                .frame(width: 168, alignment: .leading)
                .help(help.isEmpty ? "" : localized(help))
            Slider(value: $value, in: range, onEditingChanged: { editing in
                guard !editing else { return }
                onCommit()
            })
            .disabled(!enabled)
            .accessibilityLabel(Text(title))
            Text(display(value))
                .font(.caption.monospacedDigit())
                .foregroundStyle(enabled ? .secondary : .tertiary)
                .frame(width: 128, alignment: .trailing)
        }
    }
}

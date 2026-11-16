import KeepersCore
import KeepersPhotoKit
import SwiftUI

/// Root view: one screen per phase, nothing else. The app is a flow, not a
/// document — each phase is the whole window (UX intent doc).
struct RootView: View {
    @ObservedObject var model: KeepersFlow
    let images: ReviewImagesStore

    var body: some View {
        switch model.phase {
        case .onboarding:
            OnboardingView(model: model)
        case .scanning:
            ScanningView(model: model)
        case .review:
            ReviewView(model: model, images: images)
        case .committing:
            CommittingView()
        case .done(let outcome):
            DoneView(model: model, outcome: outcome)
        }
    }
}

// MARK: - Onboarding

/// One line, one button (UX intent doc: "Pick-library interaction"). The Swift
/// app drops the library picker entirely — PhotoKit reads the system library
/// (plan.md, Decision 10).
struct OnboardingView: View {
    @ObservedObject var model: KeepersFlow

    var body: some View {
        VStack(spacing: 16) {
            if model.authorization == .denied {
                Text("Keepers needs access to your photos.")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                Text("You can grant access in System Settings.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Link("Open System Settings", destination: URL(string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
                    .buttonStyle(.borderedProminent)
            } else {
                Text("Choose the copies to keep.")
                    .font(.title3)
                Text("Keepers finds groups of similar photos in your photo library.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Button("Open my photo library") {
                    Task { await model.requestAccessThenScan() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            // A failed scan stops here; without this line the button would
            // simply reappear and look like nothing happened.
            if let failure = model.scanFailureMessage {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.resumeIfPossible() }
    }
}

// MARK: - Scanning

/// One calm line + one gentle indicator. No phase chatter (UX intent doc).
struct ScanningView: View {
    @ObservedObject var model: KeepersFlow

    var body: some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)
            Text(model.scanLabel.isEmpty ? "Preparing your library" : model.scanLabel)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Review

/// The chronological stream of group cards, bottom bar, keyboard flow.
/// Marked-for-delete = red mark; kept = unmarked (intent doc: "the decision is
/// visible as a selection against a calm kept backdrop").
struct ReviewView: View {
    @ObservedObject var model: KeepersFlow
    var images: ReviewImagesStore
    /// Real display scale, passed down to every tile: the pixel request must
    /// match the panel (a 3× panel needs 3× the pixels).
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 0) {
            if let notice = model.restoreNotice {
                restoreBanner(notice)
            }
            ScrollView {
                LazyVStack(spacing: 16) {
                    ForEach(model.visibleGroups) { group in
                        GroupCardView(model: model, images: images, group: group,
                                      tileSize: model.tilePointSize,
                                      displayScale: displayScale,
                                      onCompare: { model.openCompare(group) })
                    }
                }
                .padding(16)
            }
            // A settings-triggered regroup keeps this screen up; this is the
            // only sign it is running. No text — a quiet half-second of work
            // does not need a sentence.
            .overlay(alignment: .top) {
                if model.reclusterPending {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            bottomBar
        }
        .frame(minWidth: 720, minHeight: 480)
        // Keyboard flow for the whole review, no mouse needed.
        // KeyDownBridge: .onKeyPress needs macOS 14, the floor is 13.
        .background(
            KeyDownBridge(
                onSpace: { model.toggleFocusedMark() },
                onUp: { model.focusPrevious() },
                onDown: { model.focusNext() },
                onReturn: { model.focusNext() }
            )
            .frame(width: 0, height: 0)
        )
        .sheet(isPresented: Binding(
            get: { model.compareGroup != nil },
            set: { if !$0 { model.compareGroup = nil } }
        )) {
            if let group = model.compareGroup {
                CompareView(model: model, images: images, group: group,
                            onClose: { model.closeCompare() })
            }
        }
    }

    /// Two different facts, two different sentences: the library itself moved
    /// under the session, or only the grouping did. Saying "your library
    /// changed" after a sensitivity switch was a lie.
    private func restoreBanner(_ notice: KeepersFlow.RestoreNotice) -> some View {
        let text = notice == .libraryChanged
            ? "Your library changed — take another look before deleting."
            : "These groups changed — take another look before deleting."
        return HStack {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .padding(.horizontal, 16)
        }
        .background(.yellow.opacity(0.12))
        .onTapGesture { model.dismissRestoreNotice() }
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(text)
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            // The plan's own refusal, in plain words. Silent when there is
            // nothing to explain.
            if let blocker = model.commitBlockerMessage {
                Text(blocker)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 24)
            }

            HStack(spacing: 12) {
                // Grouping: five stops, ends named, no numbers (invariant 6).
                // The drag writes a draft index; the re-cluster happens once,
                // on edit end — each stop costs a full re-cluster.
                HStack(spacing: 6) {
                    Text("Grouping")
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Text("Strict")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: $model.sensitivityDragIndex,
                        in: 0...Double(GroupingSettings.Sensitivity.allCases.count - 1),
                        step: 1,
                        onEditingChanged: { editing in
                            guard !editing else { return }
                            Task { await model.commitSensitivityDrag() }
                        }
                    )
                    .frame(width: 110)
                    .accessibilityLabel("How strictly to group similar photos")
                    Text("Loose")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("Include screenshots", isOn: Binding(
                    get: { model.screenshotsEnabled },
                    set: { _ in Task { await model.toggleScreenshots() } }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)

                Toggle("Include copies", isOn: Binding(
                    get: { model.lookalikesEnabled },
                    set: { _ in Task { await model.toggleLookalikes() } }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)

                Toggle("Unfinished only", isOn: $model.showOnlyUnfinished)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                Spacer()

                Button(model.commitButtonTitle) {
                    Task { await model.commit() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canCommit || model.reclusterPending)
            }
            .padding(.horizontal, 24)
        }
        .padding(.vertical, 12)
        .background(.bar)
    }
}

/// One group: a wrapping row of photo tiles. Tap a tile to mark; the protected
/// ones show a quiet label, and pressing that tile unlocks the mark.
struct GroupCardView: View {
    @ObservedObject var model: KeepersFlow
    var images: ReviewImagesStore
    /// `KeepersCore.Group` — SwiftUI's own `Group` makes the bare name
    /// ambiguous in an app target that imports both.
    let group: KeepersCore.Group
    var tileSize: Double = 132
    var displayScale: CGFloat = 2
    var onCompare: () -> Void = {}

    /// Adaptive, not a fixed HStack: a ten-photo burst must wrap instead of
    /// running off the card (the overflow defect). The minimum tracks the
    /// user's chosen tile size, so View > Bigger widens the tiles and the
    /// grid reflows to fewer per row.
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: tileSize, maximum: tileSize), spacing: 12)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(group.assetIdentifiers, id: \.self) { identifier in
                    PhotoTileView(model: model, images: images,
                                  identifier: identifier,
                                  pointSize: tileSize,
                                  displayScale: displayScale)
                }
            }
            Button {
                onCompare()
            } label: {
                Label("Compare", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.callout)
            }
            .buttonStyle(.borderless)
            .padding(.top, 2)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.background)
                .shadow(color: .black.opacity(0.06), radius: 4, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(model.isGroupReviewed(group) ? Color.green.opacity(0.35) : .clear,
                        lineWidth: 1.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Group of \(group.assetIdentifiers.count) photos")
    }
}

/// A single photo tile: thumbnail + mark. No number badges, no dates, no
/// metadata (hard invariant 6). A marked photo wears its mark; a kept photo is
/// just the photo.
struct PhotoTileView: View {
    @ObservedObject var model: KeepersFlow
    @ObservedObject var images: ReviewImagesStore
    let identifier: String
    var pointSize: Double = 132
    var displayScale: CGFloat = 2

    var body: some View {
        let asset = model.assetsByIdentifier[identifier]
        let marked = model.isMarked(identifier)
        let reverted = model.isRevertedByPlan(identifier)
        let protected = asset.flatMap(PhotoTileView.protectedLabel)
        let focused = model.focusedIdentifier == identifier

        Button {
            model.handleTileTap(identifier)
        } label: {
            ThumbnailView(identifier: identifier, store: images,
                          pointSize: pointSize, displayScale: displayScale)
                .overlay(alignment: .topTrailing) {
                    if marked {
                        Image(systemName: reverted
                              ? "arrow.uturn.backward.circle.fill" : "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(reverted ? Color.secondary : Color.red)
                            .padding(6)
                    } else if let label = protected {
                        Text(label)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.thinMaterial, in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(marked ? (reverted ? Color.secondary : Color.red) : .clear,
                                lineWidth: 2)
                )
                // Keyboard focus must be visible: arrows move an invisible
                // cursor otherwise, and Space marks a photo the user cannot
                // see they selected.
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(focused ? Color.accentColor : .clear, lineWidth: 2)
                        .padding(-3)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(alternativeDescription(marked: marked, protected: protected)))
        .accessibilityHint(Text(protected != nil && !model.hasAnyUnlock(identifier)
                                 ? "Press again to allow deleting this photo"
                                 : "Marks this photo for deletion"))
        .accessibilityAddTraits(marked ? [.isSelected] : [])
    }

    private func alternativeDescription(marked: Bool, protected: String?) -> String {
        var parts: [String] = []
        if marked {
            parts.append("Marked for deletion")
        } else {
            parts.append("Photo")
        }
        if let label = protected {
            parts.append(label)
        }
        return parts.joined(separator: ", ")
    }

    /// The single word the UX contract allows for protection: what the photo
    /// *is*, not what number it carries.
    static func protectedLabel(_ asset: AssetSnapshot) -> String? {
        if asset.isFavorite { return "Favorite" }
        if asset.hasAdjustments { return "Edited" }
        if asset.isHidden { return "Hidden" }
        if asset.isVideo { return "Video" }
        return nil
    }
}

// MARK: - Commit / done

/// The commit screen: one uninterrupted action, one quiet line about the
/// 30-day recovery (UX contract: no separate confirmation step).
struct CommittingView: View {
    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
            Text("Moving your photos to Recently Deleted…")
                .foregroundStyle(.secondary)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DoneView: View {
    @ObservedObject var model: KeepersFlow
    let outcome: CommitOutcome

    var body: some View {
        VStack(spacing: 16) {
            if outcome.movedAny {
                Text("Moved \(outcome.movedCount) photo\(outcome.movedCount == 1 ? "" : "s") to Recently Deleted.")
                    .font(.title3)
                Text("You can restore them from Photos for 30 days.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            } else if let error = outcome.error {
                Text(error)
                    .font(.title3)
                    .multilineTextAlignment(.center)
            } else {
                Text("Done.")
                    .font(.title3)
            }

            if !outcome.skipped.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(DeletionLogEntry(deleted: [], skipped: outcome.skipped)
                        .skippedPhrases.values.sorted(), id: \.self) { phrase in
                        Text(phrase)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                if model.hasMoreToReview {
                    Button("Keep reviewing") { model.backToReview() }
                        .controlSize(.large)
                }
                Button("Start over") { model.restart() }
                    .controlSize(.large)
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - UI preferences

/// UI preferences that must survive a relaunch but are not analysis state:
/// they never enter the session fingerprint (changing the zoom must not make
/// the user's marks read as stale).
enum UIPreferences {
    private static let tileSizeKey = "KeepersTilePointSize"
    private static let sensitivityKey = "KeepersSensitivity"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            tileSizeKey: TileZoom.defaultSize,
            sensitivityKey: GroupingSettings.Sensitivity.normal.rawValue,
        ])
    }

    static var tilePointSize: Double {
        get { TileZoom.snapped(UserDefaults.standard.double(forKey: tileSizeKey)) }
        set { UserDefaults.standard.set(newValue, forKey: tileSizeKey) }
    }

    /// The last sensitivity stop the user settled on. Restored before the
    /// first scan so a relaunch reproduces the saved session's fingerprint —
    /// without this, moving off "Normal" once meant every later launch read
    /// "these groups changed" and dropped the restored marks.
    static var sensitivity: GroupingSettings.Sensitivity {
        get {
            guard let raw = UserDefaults.standard.string(forKey: sensitivityKey),
                  let stop = GroupingSettings.Sensitivity(rawValue: raw)
            else { return .normal }
            return stop
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: sensitivityKey) }
    }
}

// MARK: - Entry point

@main
struct KeepersDesktopApp: App {
    @StateObject private var model: KeepersFlow
    @StateObject private var images = ReviewImagesStore()

    init() {
        UIPreferences.registerDefaults()
        let adapter = PhotoKitLibraryAdapter()
        let flow = KeepersFlow(
            access: adapter,
            tokens: adapter,
            loader: adapter,
            // One comparer per app run. It serves the opt-in screenshot pass;
            // the scan's membership pass never consults it (nothing user-facing
            // consumes similarity), so mode switches cost a re-cluster only.
            comparer: FeaturePrintComparer(),
            // The look-alike pass needs this to stay affordable at library
            // scale; the screenshot pass deliberately runs without it.
            prefilter: AHashPrefilter(),
            preferredSensitivity: UIPreferences.sensitivity
        )
        flow.tilePointSize = UIPreferences.tilePointSize
        _model = StateObject(wrappedValue: flow)
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, images: images)
                .onAppear { ThumbnailCoordinator.shared.destination = images }
                // View-state persistence: zoom and sensitivity are UI
                // preferences, written only when they actually change.
                .onChange(of: model.tilePointSize) { newValue in
                    UIPreferences.tilePointSize = newValue
                }
                .onChange(of: model.sensitivity) { newValue in
                    UIPreferences.sensitivity = newValue
                }
                // One alert for the one destructive housekeeping action.
                // (Commit deliberately has none — the button is the action.)
                .alert("Forget saved decisions?",
                       isPresented: $model.forgetConfirmationPresented) {
                    Button("Cancel", role: .cancel) {}
                    Button("Forget", role: .destructive) {
                        try? model.discardSavedDecisions()
                    }
                } message: {
                    Text("Your marks for this scan will be cleared. Photos already moved to Recently Deleted stay recoverable.")
                }
        }
        .windowResizability(.contentMinSize)
        .commands {
            // Cmd+Z for the last review action — the instinct after a stray
            // tap. Replaces the empty system action so macOS does not beep.
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoActionTitle.map { "Undo \($0)" } ?? "Undo") {
                    model.undoLast()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo)

                Button("Next unfinished group") {
                    model.focusNextUnfinishedGroup()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(model.phase != .review)
            }

            // The library commands. File, per macOS convention for
            // open/close/reload of what the window is showing.
            CommandGroup(after: .newItem) {
                Button("Refresh Scan") {
                    Task { await model.refreshScan() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.phase != .review)

                Button("Close Library") {
                    model.closeLibrary()
                }
                // No Cmd+W: that belongs to the window, and hijacking it
                // would surprise anyone closing the window to quit.
                .disabled(model.phase == .onboarding || model.phase == .scanning)
            }

            CommandGroup(after: .saveItem) {
                Button("Forget Saved Decisions…") {
                    model.forgetConfirmationPresented = true
                }
                .disabled(!model.hasSavedSession)
            }

            // Tile zoom: no on-screen control (review-controls plan,
            // decision 5). The View menu is where macOS users look for it.
            CommandGroup(after: .toolbar) {
                Button("Bigger Photos") {
                    if let next = TileZoom.bigger(than: model.tilePointSize) {
                        model.tilePointSize = next
                    }
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(TileZoom.bigger(than: model.tilePointSize) == nil)

                Button("Smaller Photos") {
                    if let next = TileZoom.smaller(than: model.tilePointSize) {
                        model.tilePointSize = next
                    }
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(TileZoom.smaller(than: model.tilePointSize) == nil)
            }
        }
    }
}

import KeepersCore
import KeepersPhotoKit
import SwiftUI

/// Root view: one screen per phase, nothing else. The app is a flow, not a
/// document — each phase is the whole window (UX intent doc).
struct RootView: View {
    @ObservedObject var model: AppModel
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
    @ObservedObject var model: AppModel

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
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Scanning

/// One calm line + one gentle indicator. No phase chatter (UX intent doc).
struct ScanningView: View {
    @ObservedObject var model: AppModel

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
    @ObservedObject var model: AppModel
    var images: ReviewImagesStore

    var body: some View {
        VStack(spacing: 0) {
            if model.staleSessionDetected {
                staleBanner
            }
            ScrollView {
                LazyVStack(spacing: 16) {
                    ForEach(model.groups) { group in
                        GroupCardView(model: model, images: images, group: group)
                    }
                }
                .padding(16)
            }
            bottomBar
        }
        .frame(minWidth: 720, minHeight: 480)
        // Keyboard flow for the whole review, no mouse needed.
        // KeyDownBridge: .onKeyPress needs macOS 14, the floor is 13.
        .background(
            KeyDownBridge(
                onSpace: { model.toggleFocusedMark() },
                onAdvance: { model.focusNext() },
                onBack: { model.focusPrevious() }
            )
            .frame(width: 0, height: 0)
        )
    }

    private var staleBanner: some View {
        HStack {
            Label("Your library changed — take another look before deleting.",
                  systemImage: "exclamationmark.triangle")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .padding(.horizontal, 16)
        }
        .background(.yellow.opacity(0.12))
        .onTapGesture { model.dismissStaleNotice() }
    }

    private var bottomBar: some View {
        HStack {
            Spacer()
            Button(model.markedCount == 0
                   ? "Review when ready"
                   : "Delete \(model.markedCount) marked photo\(model.markedCount == 1 ? "" : "s")") {
                Task { await model.commit() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canCommit)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
    }
}

/// One group: a row of photo tiles. Tap a tile to mark; the protected ones
/// show a quiet label and refuse the mark until explicitly unlocked.
struct GroupCardView: View {
    @ObservedObject var model: AppModel
    var images: ReviewImagesStore
    /// `KeepersCore.Group` — SwiftUI's own `Group` makes the bare name
    /// ambiguous in an app target that imports both.
    let group: KeepersCore.Group

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ForEach(group.assetIdentifiers, id: \.self) { identifier in
                    PhotoTileView(model: model, images: images, identifier: identifier)
                }
            }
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
    }
}

/// A single photo tile: thumbnail + mark. No number badges, no dates, no
/// metadata (hard invariant 6). A marked photo wears its mark; a kept photo is
/// just the photo.
struct PhotoTileView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var images: ReviewImagesStore
    let identifier: String

    var body: some View {
        let asset = model.assetsByIdentifier[identifier]
        let marked = model.isMarked(identifier)
        let protected = asset.flatMap(PhotoTileView.protectedLabel)

        Button {
            model.handleTileTap(identifier)
        } label: {
            ThumbnailView(identifier: identifier, store: images)
                .overlay(alignment: .topTrailing) {
                    if marked {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.red)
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
                        .stroke(marked ? Color.red : .clear, lineWidth: 2)
                )
        }
        .buttonStyle(.plain)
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
    @ObservedObject var model: AppModel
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

// MARK: - Entry point

@main
struct KeepersDesktopApp: App {
    @StateObject private var model = AppModel(loader: PhotoKitLibraryAdapter())
    @StateObject private var images = ReviewImagesStore()

    var body: some Scene {
        WindowGroup {
            RootView(model: model, images: images)
                .onAppear { ThumbnailCoordinator.shared.destination = images }
        }
        .windowResizability(.contentMinSize)
    }
}

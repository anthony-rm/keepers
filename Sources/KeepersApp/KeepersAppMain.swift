import AppKit
import KeepersCore
import KeepersPhotoKit
import SwiftUI
import UniformTypeIdentifiers

/// Root view: one screen per phase, nothing else. The app is a flow, not a
/// document — each phase is the whole window (UX intent doc).
struct RootView: View {
    @ObservedObject var model: KeepersFlow
    let images: ReviewImagesStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ZStack {
            switch model.phase {
            case .onboarding:
                OnboardingView(model: model)
                    .transition(phaseTransition)
            case .scanning:
                ScanningView(model: model)
                    .transition(phaseTransition)
            case .review:
                ReviewView(model: model, images: images)
                    .transition(phaseTransition)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: model.phase)
        .sheet(isPresented: Binding(
            get: { model.shortcutsPresented },
            set: { model.shortcutsPresented = $0 }
        )) {
            ShortcutsView(onClose: { model.shortcutsPresented = false })
        }
        .sheet(isPresented: Binding(
            get: { model.helpPresented },
            set: { model.helpPresented = $0 }
        )) {
            HowItWorksView(onClose: { model.helpPresented = false })
        }
        .sheet(isPresented: Binding(
            get: { model.historyPresented },
            set: { if !$0 { model.dismissHistory() } }
        )) {
            HistoryView(model: model, onClose: { model.dismissHistory() })
        }
        .sheet(isPresented: Binding(
            get: { model.statsPresented },
            set: { if !$0 { model.dismissStats() } }
        )) {
            StatsView(model: model, onClose: { model.dismissStats() })
        }
        .alert("Couldn't open that library", isPresented: Binding(
            get: { model.libraryOpenError != nil },
            set: { if !$0 { model.dismissLibraryOpenError() } }
        )) {
            Button("OK", role: .cancel) { model.dismissLibraryOpenError() }
        } message: {
            Text(model.libraryOpenError ?? "")
        }
        .overlay {
            if let name = model.openingLibraryName {
                OpeningLibraryOverlay(name: name)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18),
                   value: model.openingLibraryName)
        .onChange(of: model.phase) { phase in
            applyDemoSceneIfNeeded(phase)
        }
        .onAppear {
            guard DemoMode.isActive else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                for window in NSApp.windows where window.title == "Keepers" {
                    window.setFrameAutosaveName("KeepersDemoMainWindow")
                    window.setContentSize(NSSize(width: 1100, height: 860))
                    window.center()
                }
            }
        }
        .onChange(of: model.announcement) { announcement in
            if let announcement {
                AccessibilityAnnouncer.announce(announcement.text)
                Haptics.forAnnouncement(announcement.text)
            }
        }
        .onChange(of: model.commitStatus) { status in
            if let status {
                AccessibilityAnnouncer.announce(status.line)
                if status.isError {
                    Haptics.generic()
                } else {
                    Haptics.levelChange()
                }
            }
        }
    }

    private var phaseTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.985, anchor: .center)),
                removal: .opacity
            )
    }

    /// Demo-mode only: optionally pre-mark photos and open compare for the
    /// README screenshots. Compiles to a guard in normal runs.
    private func applyDemoSceneIfNeeded(_ phase: KeepersFlow.Phase) {
        guard phase == .review, DemoMode.isActive, !DemoMode.didApplyScene else { return }
        DemoMode.didApplyScene = true
        let marks = DemoMode.presetMarks
        let shouldCompare = DemoMode.autoOpenCompare
        Task { @MainActor in
            if !marks.isEmpty {
                try? await Task.sleep(nanoseconds: 600_000_000)
                for identifier in marks { model.handleTileTap(identifier) }
            }
            if shouldCompare {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let burstGroup = model.groups.first { group in
                    let counts = Dictionary(grouping: group.assetIdentifiers) {
                        model.assetsByIdentifier[$0]?.burstIdentifier
                    }
                    return counts.contains { $0.key != nil && $0.value.count >= 2 }
                }
                if let group = burstGroup ?? model.groups.max(by: { $0.size < $1.size }) {
                    model.openCompare(group)
                    openWindow(id: CompareWindowID.id)
                }
            }
        }
    }
}

/// Quiet modal while Photos switches to the chosen library.
struct OpeningLibraryOverlay: View {
    let name: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.10)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(localized("Opening %@ in Photos…", name))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(localized("Opening %@ in Photos", name))
    }
}

// MARK: - Onboarding

/// One interactive sample group, one action. The sample explains the unusual
/// default (kept unless tapped) without a paragraph of prose.
struct OnboardingView: View {
    @ObservedObject var model: KeepersFlow

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 12)
            if model.authorization == .denied {
                Image(systemName: "lock.shield")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text("Keepers needs access to your photos.")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("You can grant access in System Settings.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Link("Open System Settings", destination: URL(string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.tint)
                VStack(spacing: 5) {
                    Text("Choose the copies to keep.")
                        .font(.title2.weight(.semibold))
                    Text("Keepers gathers look-alike photos from your library.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                SampleGroupCard()
                Button("Open my photo library") {
                    Task { await model.requestAccessThenScan() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Free and open source · Your photos never leave your Mac")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            // A failed scan stops here; without this line the button would
            // simply reappear and look like nothing happened.
            if let failure = model.scanFailureMessage {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 12)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.10), Color.clear],
                startPoint: .top, endPoint: .center
            )
        )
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
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.08), Color.clear],
                startPoint: .top, endPoint: .center
            )
        )
    }
}

// MARK: - Review

/// Card bounds reported up from the stream, in the scroll view's named
/// coordinate space. No `@State` anywhere: the view feeds the model directly
/// (this CLT cannot expand SwiftUI's State macro).
private struct ReviewCardBoundsKey: PreferenceKey {
    static var defaultValue: [String: ReviewCardBounds] = [:]
    static func reduce(value: inout [String: ReviewCardBounds],
                       nextValue: () -> [String: ReviewCardBounds]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Namespaced view ids for ScrollViewReader: a group key, a tile identifier
/// and the top sentinel can never collide.
private enum ReviewScrollID {
    static let top = "reviewScrollTop"
    static func group(_ key: String) -> String { "reviewGroup-\(key)" }
    static func tile(_ identifier: String) -> String { "reviewTile-\(identifier)" }
}

/// The chronological stream of group cards, bottom bar, keyboard flow.
/// Marked-for-delete = red mark; kept = unmarked (intent doc: "the decision is
/// visible as a selection against a calm kept backdrop").
struct ReviewView: View {
    @ObservedObject var model: KeepersFlow
    var images: ReviewImagesStore
    /// Real display scale, passed down to every tile: the pixel request must
    /// match the panel (a 3× panel needs 3× the pixels).
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let scrollSpace = "reviewScroll"

    var body: some View {
        VStack(spacing: 0) {
            if model.externalLibraryChangeDetected {
                externalChangeBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let notice = model.restoreNotice {
                restoreBanner(notice)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        if model.visibleGroups.isEmpty {
                            emptyState
                        } else {
                            LazyVStack(spacing: 16) {
                                // Zero-height sentinel for "back to the top" scroll
                                // requests, preserving the stream's top padding.
                                Color.clear
                                    .frame(height: 0)
                                    .id(ReviewScrollID.top)
                                ForEach(model.visibleGroups, id: \.groupKey) { group in
                                    GroupCardView(model: model, images: images, group: group,
                                                  tileSize: model.tilePointSize,
                                                  displayScale: displayScale,
                                                  onCompare: { openCompareWindow(group) })
                                        .id(ReviewScrollID.group(group.groupKey))
                                        .background(cardBoundsReporter(for: group.groupKey))
                                        .transition(.asymmetric(
                                            insertion: .opacity.combined(with: .scale(scale: 0.97)),
                                            removal: .opacity.combined(with: .scale(scale: 0.96))
                                        ))
                                }
                            }
                            .padding(16)
                            .animation(reduceMotion ? nil
                                       : .spring(response: 0.44, dampingFraction: 0.86),
                                       value: model.orderRevision)
                        }
                    }
                    .coordinateSpace(name: Self.scrollSpace)
                    // Trackpad pinch over the stream scales the photo grid
                    // along the same ladder as View > Bigger/Smaller, with a
                    // haptic tick at each step.
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { value in
                                if model.pinchTileSize(magnification: Double(value)) {
                                    Haptics.selection()
                                }
                            }
                            .onEnded { _ in
                                model.endTilePinch()
                            }
                    )
                    .onPreferenceChange(ReviewCardBoundsKey.self) { bounds in
                        let height = Double(viewport.size.height)
                        model.noteReviewLayout(bounds, viewportHeight: height)
                        prefetchAroundVisible(bounds, viewportHeight: height)
                    }
                    // A scroll request can exist before this view mounts
                    // (relaunch focus restore from a cached scan); consume it
                    // once the stream is laid out.
                    .onAppear { consumeInitialScroll(proxy) }
                    // A rescan keeps the previous groups on screen while it
                    // works; the staged pass keeps the new time groups on
                    // screen while it finishes. The pill is the only sign and
                    // the only way to stop the long passes (Esc also does).
                    .overlay(alignment: .top) {
                        if (model.reclusterPending || model.passesPending) && !model.isCommitting {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                if model.passesPending && !model.reclusterPending {
                                    Text("Checking more photos")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Button("Stop") {
                                    model.cancelScan()
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                                .help("Stop scanning and keep the current groups (Esc)")
                                .accessibilityLabel("Stop scanning")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .shadow(color: .black.opacity(0.10), radius: 8, y: 2)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                               value: model.scanInProgress)
                    .overlay {
                        if model.isCommitting {
                            committingIndicator
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                               value: model.isCommitting)
                    .onChange(of: model.scrollRequest) { request in
                        guard let request else { return }
                        performScroll(proxy, request: request)
                        model.clearScrollRequest(request.id)
                    }
                }
            }
            bottomBar
                .disabled(model.isCommitting)
        }
        .frame(minWidth: 720, minHeight: 480)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22),
                   value: model.externalLibraryChangeDetected)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22),
                   value: model.restoreNotice)
        // Keyboard flow for the whole review, no mouse needed.
        // KeyDownBridge: .onKeyPress needs macOS 14, the floor is 13.
        .background(
            KeyDownBridge(
                onSpace: { model.toggleFocusedMark() },
                onUp: { model.focusPrevious() },
                onDown: { model.focusNext() },
                onReturn: { model.focusNext() },
                onEscape: { model.cancelScan() },
                onCommandDelete: { Task { await model.commit() } },
                onSwipeLeft: { model.focusNextGroup() },
                onSwipeRight: { model.focusPreviousGroup() }
            )
            .frame(width: 0, height: 0)
        )
    }

    private func openCompareWindow(_ group: KeepersCore.Group) {
        model.openCompare(group)
        openWindow(id: CompareWindowID.id)
    }

    /// Bring Photos forward so Recently Deleted — where the commit just moved
    /// the marked photos — is one click away.
    private func openPhotos() {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.Photos"
        ) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func performScroll(_ proxy: ScrollViewProxy, request: ReviewScrollRequest) {
        switch request.target {
        case .top:
            proxy.scrollTo(ReviewScrollID.top, anchor: .top)
        case .group(let key):
            proxy.scrollTo(ReviewScrollID.group(key), anchor: .top)
        case .item(let identifier):
            proxy.scrollTo(ReviewScrollID.tile(identifier), anchor: .center)
        }
    }

    private func consumeInitialScroll(_ proxy: ScrollViewProxy) {
        guard let request = model.scrollRequest else { return }
        DispatchQueue.main.async {
            guard model.scrollRequest?.id == request.id else { return }
            performScroll(proxy, request: request)
            model.clearScrollRequest(request.id)
        }
    }

    /// Empty review: a calm line, with the levers in the bar below.
    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(model.groups.isEmpty ? "No similar photos found." : "Nothing left to review.")
                .font(.title3)
            Text(model.groups.isEmpty
                 ? "Try Look wider or Include copies."
                 : (model.showBurstsOnly ? "Uncheck Bursts only to see every group."
                    : "Uncheck Unfinished only to see finished groups."))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.vertical, 120)
        .accessibilityElement(children: .combine)
    }

    /// External library change while reviewing: quiet bar + Refresh, which
    /// preserves the scroll position through the rebuild.
    private var externalChangeBanner: some View {
        HStack(spacing: 12) {
            Label("Your library changed", systemImage: "exclamationmark.triangle")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Refresh") {
                Task { await model.refreshScan() }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Rescan the library and keep your place")
            .accessibilityLabel("Refresh scan")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .background(.yellow.opacity(0.12))
        .accessibilityElement(children: .contain)
    }

    private func cardBoundsReporter(for key: String) -> some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .named(Self.scrollSpace))
            Color.clear.preference(
                key: ReviewCardBoundsKey.self,
                value: [key: ReviewCardBounds(minY: Double(frame.minY),
                                              maxY: Double(frame.maxY))]
            )
        }
    }

    /// Keep a screen or two of upcoming groups warm in the bounded image store
    /// so scrolling, shuffling and jumping land on sharp tiles instead of gray
    /// placeholders. Requests are deduped by the coordinator.
    private func prefetchAroundVisible(_ bounds: [String: ReviewCardBounds],
                                       viewportHeight: Double) {
        guard !bounds.isEmpty, !model.reclusterPending, !model.isCommitting else { return }
        let ordered = model.visibleGroups
        guard !ordered.isEmpty else { return }
        let visibleKeys = Set(bounds.filter {
            $0.value.maxY > 0 && $0.value.minY < viewportHeight
        }.keys)
        guard !visibleKeys.isEmpty else { return }
        var first = Int.max
        var last = -1
        for (index, group) in ordered.enumerated() where visibleKeys.contains(group.groupKey) {
            if index < first { first = index }
            if index > last { last = index }
        }
        guard last >= first else { return }
        let lower = max(0, first - 2)
        let upper = min(ordered.count - 1, last + 5)
        let pixels = CGFloat(max(240, model.tilePointSize * Double(displayScale)))
        for index in lower...upper {
            for identifier in ordered[index].assetIdentifiers {
                ThumbnailCoordinator.shared.request(identifier, pixelSize: pixels, fit: .fill)
            }
        }
    }

    /// The commit happens in place: the stream stays mounted and scrolled
    /// where it was, with this quiet overlay over it while Photos works.
    private var committingIndicator: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.large)
            Text("Moving your photos to Recently Deleted…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.05))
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
            // One quiet line after a commit (outcome, skipped photos, or the
            // error); cleared by the next action.
            if let status = model.commitStatus {
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    if status.offersOpenInPhotos {
                        Button("Open Photos") { openPhotos() }
                            .buttonStyle(.link)
                            .controlSize(.small)
                            .help("Open Photos to see Recently Deleted")
                            .accessibilityLabel("Open Photos to see Recently Deleted")
                    }
                    Text(status.line)
                        .font(.callout)
                        .foregroundStyle(status.isError ? Color.primary : Color.secondary)
                        .accessibilityLabel(status.line)
                }
                .padding(.horizontal, 24)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            // The plan's own refusal, in plain words. Silent when there is
            // nothing to explain.
            if let blocker = model.commitBlockerMessage {
                Text(blocker)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 24)
                    .transition(.opacity)
            }

            ReviewBarLayout(spacing: 10, lineSpacing: 8) {
                // Grouping: five stops, ends named, no numbers (invariant 6).
                // The drag writes a draft index; the re-cluster happens once,
                // on edit end — each stop costs a full re-cluster.
                HStack(spacing: 6) {
                    Text("Grouping")
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize()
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
                    .frame(width: 100)
                    .help("Drag to change how strictly similar photos are grouped")
                    .accessibilityLabel("How strictly to group similar photos")
                    .accessibilityHint("Drag between Strict and Loose")
                    Text("Loose")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .fixedSize()

                if !model.albums.isEmpty {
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
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .controlSize(.small)
                    .disabled(model.reclusterPending || model.isCommitting)
                    .help("Review only the photos in one album")
                    .accessibilityLabel("Album")
                    .accessibilityValue(model.selectedAlbumTitle ?? "All albums")
                }

                Toggle("Include screenshots", isOn: Binding(
                    get: { model.screenshotsEnabled },
                    set: { _ in Task { await model.toggleScreenshots() } }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .fixedSize()
                .help("Group duplicate screenshots across time")
                .accessibilityLabel("Include screenshots")
                .accessibilityHint("Groups duplicate screenshots across time")

                Toggle("Include copies", isOn: Binding(
                    get: { model.lookalikesEnabled },
                    set: { _ in Task { await model.toggleLookalikes() } }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .fixedSize()
                .help("Group re-imported copies and look-alikes across time")
                .accessibilityLabel("Include copies")
                .accessibilityHint("Groups re-imported copies and look-alikes across time")

                Toggle("Unfinished only", isOn: $model.showOnlyUnfinished)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Hide groups where every photo is marked")
                    .accessibilityLabel("Unfinished only")
                    .accessibilityHint("Hides groups where every photo is marked")

                Toggle("Bursts only", isOn: $model.showBurstsOnly)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Show only groups with a burst")
                    .accessibilityLabel("Bursts only")
                    .accessibilityHint("Shows only groups with a burst")

                Menu("Order") {
                    Button("Newest") { model.setGroupOrder(.newest) }
                    Button("Oldest") { model.setGroupOrder(.oldest) }
                    Button("Largest groups") { model.setGroupOrder(.largest) }
                    Button("Shuffled") { model.setGroupOrder(.shuffled) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.small)
                .help("Choose the order of groups (⇧⌘S shuffles)")
                .accessibilityLabel("Group order")
                .accessibilityHint("Newest, Oldest, Largest groups, or Shuffled")

                Button(model.commitButtonTitle) {
                    Task { await model.commit() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.delete, modifiers: .command)
                .help("Move marked photos to Recently Deleted (⌘⌫)")
                .disabled(!model.canCommit || model.reclusterPending || model.isCommitting)
            }
            .focusSection()
            .padding(.horizontal, 24)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.commitStatus)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                   value: model.commitBlockerMessage)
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
    @StateObject private var hover = TileHoverState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                        .id(ReviewScrollID.tile(identifier))
                }
            }
            HStack(spacing: 14) {
                Button {
                    onCompare()
                } label: {
                    Label("Compare", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderless)
                .help("Compare this group side by side")
                .accessibilityLabel("Compare group")

                Button {
                    model.toggleGroupReviewed(group)
                } label: {
                    Text(model.isGroupReviewed(group) ? "Unfinish" : "Finish")
                }
                .buttonStyle(.borderless)
                .help(model.isGroupReviewed(group)
                      ? "Return this group to unfinished (⇧⌘↩)"
                      : "Mark this group as finished (⇧⌘↩)")
                .accessibilityLabel(model.isGroupReviewed(group) ? "Unfinish group" : "Finish group")
            }
            .font(.callout)
            .padding(.top, 2)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.background)
                .shadow(color: .black.opacity(hover.isHovering ? 0.12 : 0.06),
                        radius: hover.isHovering ? 9 : 4, y: hover.isHovering ? 3 : 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(model.isGroupReviewed(group)
                        ? Color.green.opacity(0.35)
                        : (hover.isHovering ? Color.accentColor.opacity(0.28)
                                           : Color.primary.opacity(0.05)),
                        lineWidth: model.isGroupReviewed(group) ? 1.5 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                           value: hover.isHovering)
        )
        .onHover { hover.isHovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hover.isHovering)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Group of \(group.assetIdentifiers.count) photos")
        .contextMenu {
            Button("Mark All in Group") {
                model.markAll(in: group)
            }
            Button("Clear Marks in Group") {
                model.clearMarks(in: group)
            }
        }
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
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hover = TileHoverState()

    var body: some View {
        let asset = model.assetsByIdentifier[identifier]
        let marked = model.isMarked(identifier)
        let reverted = model.isRevertedByPlan(identifier)
        let protected = asset.flatMap(PhotoTileView.protectedLabel)
        let focused = model.focusedIdentifier == identifier
        let live = asset?.isLive == true

        return tileContent(marked: marked, reverted: reverted,
                           protected: protected, focused: focused, live: live)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            // Single click marks/keeps; double-click opens the side-by-side
            // quick look window. Exclusive ordering makes a double-click win.
            .gesture(
                TapGesture(count: 2).onEnded {
                    openQuickLook()
                }
                .exclusively(before: TapGesture(count: 1).onEnded {
                    model.handleTileTap(identifier)
                })
            )
            .contextMenu {
                Button("Keep Only This") {
                    model.deleteOthers(keeping: identifier)
                }
                if protected != nil && !model.hasAnyUnlock(identifier) {
                    Button("Allow deletion") {
                        model.allowDeletion(identifier)
                    }
                }
                Button("Inspect") {
                    openQuickLook()
                }
            }
            .onHover { hover.isHovering = $0 }
            .help(helpText(marked: marked, protected: protected, live: live))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(alternativeDescription(marked: marked, protected: protected,
                                                             live: live)))
            .accessibilityHint(Text(hintText(protected: protected, live: live)))
            .accessibilityAddTraits(marked ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction {
                model.handleTileTap(identifier)
            }
            .accessibilityAction(named: "Allow deletion") {
                model.allowDeletion(identifier)
            }
            .accessibilityAction(named: "Inspect") {
                openQuickLook()
            }
            .accessibilityAction(named: "Keep Only This") {
                model.deleteOthers(keeping: identifier)
            }
    }

    private func openQuickLook() {
        model.openCompare(focusing: identifier)
        openWindow(id: CompareWindowID.id)
    }

    private func tileContent(marked: Bool, reverted: Bool,
                             protected: String?, focused: Bool, live: Bool) -> some View {
        ThumbnailView(identifier: identifier, store: images,
                      pointSize: pointSize, displayScale: displayScale)
            .saturation(marked && !reverted ? 0.18 : 1)
            .opacity(reverted ? 0.58 : (marked ? 0.78 : 1))
            .overlay(alignment: .topTrailing) {
                if marked {
                    Image(systemName: reverted
                          ? "arrow.uturn.backward.circle.fill" : "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(reverted ? Color.secondary : Color.red)
                        .padding(6)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                } else if let label = protected {
                    if model.isAwaitingUnlockConfirmation(identifier) {
                        Text("Allow deletion")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.thinMaterial, in: Capsule())
                            .padding(6)
                    } else {
                        Text(label)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.thinMaterial, in: Capsule())
                            .padding(6)
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if live && protected == nil {
                    Text("Live")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: marked)
            )
            // Keyboard focus must be visible: arrows move an invisible
            // cursor otherwise, and Space marks a photo the user cannot
            // see they selected.
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(focused ? Color.accentColor : .clear, lineWidth: 2)
                    .padding(-3)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused)
            )
            .scaleEffect(hover.isHovering && !reduceMotion && !marked ? 1.035 : 1)
            .shadow(color: .black.opacity(hover.isHovering ? 0.24 : 0),
                    radius: hover.isHovering ? 10 : 0, y: hover.isHovering ? 4 : 0)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.26, dampingFraction: 0.72),
                       value: hover.isHovering)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.28, dampingFraction: 0.72),
                       value: marked)
    }

    private func helpText(marked: Bool, protected: String?, live: Bool) -> String {
        if let label = protected, !model.hasAnyUnlock(identifier) {
            return model.isAwaitingUnlockConfirmation(identifier)
                ? "Click again to allow deleting this photo"
                : "\(label) — click to see how to allow deletion; double-click to inspect"
        }
        let liveNote = live ? "Live Photo — kept or deleted as one item. " : ""
        return liveNote + (marked ? "Click to keep; double-click to inspect"
                                  : "Click to mark for deletion; double-click to inspect")
    }

    private func hintText(protected: String?, live: Bool) -> String {
        if let label = protected, !model.hasAnyUnlock(identifier) {
            return model.isAwaitingUnlockConfirmation(identifier)
                ? "Press again to allow deleting this photo"
                : "\(label); press to allow deletion"
        }
        return live
            ? "Live Photo, kept or deleted as one item; press to mark for deletion"
            : "Marks this photo for deletion; double-click to inspect"
    }

    private func alternativeDescription(marked: Bool, protected: String?,
                                        live: Bool) -> String {
        var parts: [String] = []
        if marked {
            parts.append("Marked for deletion")
        } else {
            parts.append(live ? "Live Photo" : "Photo")
        }
        if let label = protected {
            parts.append(label)
        }
        if live && marked {
            parts.append("Live Photo, kept or deleted as one item")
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

// MARK: - UI preferences

/// UI preferences that must survive a relaunch but are not analysis state:
/// they never enter the session fingerprint (changing the zoom must not make
/// the user's marks read as stale).
enum UIPreferences {
    private static let tileSizeKey = "KeepersTilePointSize"
    private static let sensitivityKey = "KeepersSensitivity"
    private static let screenshotsKey = "KeepersIncludeScreenshots"
    private static let lookalikesKey = "KeepersIncludeCopies"
    private static let onlyUnfinishedKey = "KeepersUnfinishedOnly"
    private static let burstsOnlyKey = "KeepersBurstsOnly"
    private static let albumKey = "KeepersSelectedAlbum"
    private static let groupOrderKey = "KeepersGroupOrder"
    private static let lastFocusedKey = "KeepersLastFocusedIdentifier"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            tileSizeKey: TileZoom.defaultSize,
            sensitivityKey: GroupingSettings.Sensitivity.normal.rawValue,
            screenshotsKey: false,
            lookalikesKey: false,
            onlyUnfinishedKey: false,
            burstsOnlyKey: false,
            albumKey: "",
            groupOrderKey: GroupOrderMode.newest.rawValue,
            lastFocusedKey: "",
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

    static var screenshots: Bool {
        get { UserDefaults.standard.bool(forKey: screenshotsKey) }
        set { UserDefaults.standard.set(newValue, forKey: screenshotsKey) }
    }

    static var lookalikes: Bool {
        get { UserDefaults.standard.bool(forKey: lookalikesKey) }
        set { UserDefaults.standard.set(newValue, forKey: lookalikesKey) }
    }

    static var onlyUnfinished: Bool {
        get { UserDefaults.standard.bool(forKey: onlyUnfinishedKey) }
        set { UserDefaults.standard.set(newValue, forKey: onlyUnfinishedKey) }
    }

    static var burstsOnly: Bool {
        get { UserDefaults.standard.bool(forKey: burstsOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: burstsOnlyKey) }
    }

    /// The album the review was narrowed to; nil means the whole library.
    static var albumID: String? {
        get {
            let value = UserDefaults.standard.string(forKey: albumKey) ?? ""
            return value.isEmpty ? nil : value
        }
        set { UserDefaults.standard.set(newValue ?? "", forKey: albumKey) }
    }

    /// The settled display order. Shuffled is never persisted: it is a fresh
    /// random order per press, not a lasting preference.
    static var groupOrder: GroupOrderMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: groupOrderKey),
                  let order = GroupOrderMode(rawValue: raw), order != .shuffled
            else { return .newest }
            return order
        }
        set {
            guard newValue != .shuffled else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: groupOrderKey)
        }
    }

    static var lastFocusedIdentifier: String? {
        get {
            let value = UserDefaults.standard.string(forKey: lastFocusedKey) ?? ""
            return value.isEmpty ? nil : value
        }
        set { UserDefaults.standard.set(newValue ?? "", forKey: lastFocusedKey) }
    }
}

// MARK: - Entry point

@main
struct KeepersDesktopApp: App {
    @StateObject private var model: KeepersFlow
    @StateObject private var images = ReviewImagesStore()

    init() {
        UIPreferences.registerDefaults()
        DemoMode.configure(from: ProcessInfo.processInfo.arguments)
        let flow: KeepersFlow
        if DemoMode.isActive {
            let adapter = DemoLibraryAdapter(
                status: DemoMode.onboardingOnly ? .notDetermined : .granted
            )
            let demoDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("KeepersDemo", isDirectory: true)
            try? FileManager.default.removeItem(at: demoDir)
            try? FileManager.default.createDirectory(at: demoDir, withIntermediateDirectories: true)
            let store = SessionStore(fileURL: demoDir.appendingPathComponent("session.json"))
            let log = DeletionLog(fileURL: demoDir.appendingPathComponent("DeletionLog.json"))
            if (try? log.entries())?.isEmpty ?? true {
                try? log.append(DeletionLogEntry(
                    committedAt: Date().addingTimeInterval(-86_400),
                    deleted: ["demo-lake-3", "demo-sunset-1", "demo-sunset-2"],
                    sensitivity: "normal",
                    sizes: ["demo-lake-3": 3_412_000, "demo-sunset-1": 2_876_000,
                            "demo-sunset-2": 4_105_000]
                ))
            }
            ThumbnailStore.installDemoImageProvider { identifier, pixelSize, fit in
                DemoArtwork.image(identifier: identifier, pixelSize: pixelSize, fit: fit)
            }
            flow = KeepersFlow(
                access: adapter,
                tokens: adapter,
                loader: adapter,
                store: store,
                cache: nil,
                historyLog: log,
                albumLister: adapter,
                committerFactory: { loader, sensitivity in
                    Committer(loader: loader, log: log, sensitivity: sensitivity,
                              sizeProvider: DemoAssetSizes())
                }
            )
            flow.tilePointSize = 184
        } else {
            let adapter = PhotoKitLibraryAdapter()
            flow = KeepersFlow(
                access: adapter,
                tokens: adapter,
                loader: adapter,
                // One comparer per app run, backed by the persistent print
                // cache so an unchanged library reuses derived prints across
                // relaunches, sensitivity changes and album changes.
                comparer: FeaturePrintComparer(cacheURL: FeaturePrintCacheStore.defaultURL()),
                // The look-alike pass needs this to stay affordable at library
                // scale; the screenshot pass deliberately runs without it.
                prefilter: AHashPrefilter(),
                preferredSensitivity: UIPreferences.sensitivity,
                preferredScreenshots: UIPreferences.screenshots,
                preferredLookalikes: UIPreferences.lookalikes,
                preferredOnlyUnfinished: UIPreferences.onlyUnfinished,
                preferredFocusedIdentifier: UIPreferences.lastFocusedIdentifier,
                cache: .defaultStore(),
                changeObserver: PhotoKitLibraryChangeObserver(),
                libraryOpener: PhotoKitLibraryOpener(),
                albumLister: adapter,
                preferredAlbumID: UIPreferences.albumID,
                preferredGroupOrder: UIPreferences.groupOrder,
                preferredBurstsOnly: UIPreferences.burstsOnly,
                committerFactory: { loader, sensitivity in
                    Committer(loader: loader, log: DeletionLog.defaultLog(),
                              sensitivity: sensitivity, sizeProvider: PhotoKitAssetSizes())
                }
            )
            flow.tilePointSize = UIPreferences.tilePointSize
        }
        _model = StateObject(wrappedValue: flow)
    }

    /// File > Open Library…: native panel, then the flow asks Photos to
    /// switch and verifies PhotoKit sees the chosen library before scanning.
    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.title = "Open a Photos Library"
        panel.message = "Choose another .photoslibrary for Keepers to review."
        panel.prompt = "Open"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if let type = UTType(filenameExtension: "photoslibrary") {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.openLibrary(at: url) }
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, images: images)
                .onAppear { ThumbnailCoordinator.shared.destination = images }
                // View-state persistence: zoom, sensitivity, review options
                // and the last focused photo are UI preferences, written only
                // when they actually change. Demo mode never touches them.
                .onChange(of: model.tilePointSize) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.tilePointSize = newValue
                }
                .onChange(of: model.sensitivity) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.sensitivity = newValue
                }
                .onChange(of: model.screenshotsEnabled) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.screenshots = newValue
                }
                .onChange(of: model.lookalikesEnabled) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.lookalikes = newValue
                }
                .onChange(of: model.showOnlyUnfinished) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.onlyUnfinished = newValue
                }
                .onChange(of: model.showBurstsOnly) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.burstsOnly = newValue
                }
                .onChange(of: model.selectedAlbumID) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.albumID = newValue
                }
                .onChange(of: model.groupOrder) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.groupOrder = newValue
                }
                .onChange(of: model.focusedIdentifier) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.lastFocusedIdentifier = newValue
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

        // Compare lives in its own resizable window (dark backdrop, standard
        // green-button full screen, can sit on a second display).
        Window("Compare", id: CompareWindowID.id) {
            CompareWindowView(model: model, images: images)
                .onAppear { ThumbnailCoordinator.shared.destination = images }
        }
        .windowResizability(.contentMinSize)

        .commands {
            // Undo/redo for review actions — the instinct after a stray tap.
            // Replaces the empty system action so macOS does not beep.
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoActionTitle.map { "Undo \($0)" } ?? "Undo") {
                    model.undoLast()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo)

                Button(model.redoActionTitle.map { "Redo \($0)" } ?? "Redo") {
                    model.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
            }

            // The review group actions and shortcuts, gathered where a macOS
            // user looks for them.
            CommandMenu("Review") {
                Button("Keep Only This Photo") {
                    model.keepOnlyFocusedPhoto()
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(!model.canKeepOnlyFocused)

                Button(model.focusedGroupIsReviewed ? "Unfinish Group" : "Finish Group") {
                    model.toggleFocusedGroupReviewed()
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!model.canToggleFocusedGroup)

                Divider()

                Button("Next unfinished group") {
                    model.focusNextUnfinishedGroup()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(model.phase != .review)

                Divider()

                Button("Newest First") {
                    model.setGroupOrder(.newest)
                }
                .disabled(model.phase != .review || model.reclusterPending || model.isCommitting)

                Button("Oldest First") {
                    model.setGroupOrder(.oldest)
                }
                .disabled(model.phase != .review || model.reclusterPending || model.isCommitting)

                Button("Largest Groups First") {
                    model.setGroupOrder(.largest)
                }
                .disabled(model.phase != .review || model.reclusterPending || model.isCommitting)

                Button("Shuffle Groups") {
                    model.shuffleGroups()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.phase != .review || model.reclusterPending || model.isCommitting)
            }

            // The library commands. File, per macOS convention for
            // open/close/reload of what the window is showing.
            CommandGroup(after: .newItem) {
                Button("Open Library…") {
                    chooseLibrary()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(model.isCommitting || model.openingLibraryName != nil)

                Button("Refresh Scan") {
                    Task { await model.refreshScan() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.phase != .review || model.reclusterPending
                          || model.isCommitting || model.passesPending)

                Button("Close Library") {
                    model.closeLibrary()
                }
                // No Cmd+W: that belongs to the window, and hijacking it
                // would surprise anyone closing the window to quit.
                .disabled(model.phase == .onboarding || model.phase == .scanning
                          || model.isCommitting)
            }

            CommandGroup(after: .saveItem) {
                Button("Move History…") {
                    model.showHistory()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button("Progress…") {
                    model.showStats()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Divider()

                Button("Forget Saved Decisions…") {
                    model.forgetConfirmationPresented = true
                }
                .disabled(!model.hasSavedSession)
            }

            CommandGroup(replacing: .help) {
                Button("How Keepers Works") {
                    model.helpPresented = true
                }

                Button("Shortcuts & Trackpad") {
                    model.closeCompare()
                    model.shortcutsPresented = true
                }
            }

            // Tile zoom: no on-screen control. The View menu is where macOS
            // users look for it.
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

/// The review bar's bottom line: every control keeps its label on one line,
/// and the controls wrap as whole elements onto extra rows when the window is
/// too narrow to hold them all. The commit button is always the last child
/// and stays right-aligned — beside the controls when the last row has room
/// for it, otherwise on a row of its own.
struct ReviewBarLayout: Layout {
    var spacing: CGFloat = 10
    var lineSpacing: CGFloat = 8

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private struct Plan {
        var rows: [Row]
        var commitIndex: Int
        var commitSize: CGSize
        var size: CGSize
    }

    /// Measures controls at their ideal single-line size and packs them into
    /// rows no wider than `maxWidth`; the commit button joins the last row
    /// only when it really fits beside the controls.
    private func makePlan(maxWidth: CGFloat, subviews: Subviews) -> Plan {
        let commitIndex = subviews.count - 1
        var rows: [Row] = []
        var current = Row()
        if commitIndex > 0 {
            for index in 0..<commitIndex {
                let size = subviews[index].sizeThatFits(.unspecified)
                let lead = current.indices.isEmpty ? 0 : spacing
                if !current.indices.isEmpty && current.width + lead + size.width > maxWidth {
                    rows.append(current)
                    current = Row()
                }
                let gap = current.indices.isEmpty ? 0 : spacing
                current.indices.append(index)
                current.width += gap + size.width
                current.height = max(current.height, size.height)
            }
            if !current.indices.isEmpty { rows.append(current) }
        }

        let commitSize = subviews[commitIndex].sizeThatFits(.unspecified)
        if let last = rows.last, last.width + spacing + commitSize.width <= maxWidth {
            rows[rows.count - 1].height = max(last.height, commitSize.height)
        } else {
            rows.append(Row(indices: [commitIndex], width: commitSize.width,
                            height: commitSize.height))
        }
        let height = rows.map(\.height).reduce(0, +)
            + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let widest = rows.map(\.width).max() ?? 0
        let width = maxWidth.isFinite ? maxWidth : max(widest, commitSize.width)
        return Plan(rows: rows, commitIndex: commitIndex,
                    commitSize: commitSize, size: CGSize(width: width, height: height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        makePlan(maxWidth: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let plan = makePlan(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (rowIndex, row) in plan.rows.enumerated() {
            var x = bounds.minX
            for index in row.indices where index != plan.commitIndex {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            if rowIndex == plan.rows.count - 1 {
                let size = plan.commitSize
                subviews[plan.commitIndex].place(
                    at: CGPoint(x: bounds.maxX - size.width,
                                y: y + (row.height - size.height) / 2),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
            }
            y += row.height + lineSpacing
        }
    }
}

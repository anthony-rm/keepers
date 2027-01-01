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
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.9),
                   value: model.phase)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.09), Color.clear],
                startPoint: .top, endPoint: .center
            )
            .ignoresSafeArea()
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .sheet(isPresented: Binding(
            get: { model.parametersPresented },
            set: { model.parametersPresented = $0 }
        )) {
            ParametersView(model: model)
        }
        .sheet(isPresented: Binding(
            get: { model.inspectedGroup != nil },
            set: { if !$0 { model.closeInspector() } }
        )) {
            if let group = model.inspectedGroup {
                GroupInspectorView(model: model, images: images, group: group)
            }
        }
        .sheet(isPresented: Binding(
            get: { model.planSummaryPresented },
            set: { if !$0 { model.dismissPlanSummary() } }
        )) {
            PlanSummaryView(model: model)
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
                for window in NSApp.windows
                    where window.isVisible && window.styleMask.contains(.titled)
                    && !(window is NSPanel) {
                    window.setFrameAutosaveName("KeepersDemoMainWindow")
                    window.setContentSize(NSSize(width: 1100, height: 860))
                    if DemoMode.offscreen {
                        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
                    } else {
                        window.center()
                    }
                    if DemoMode.noFocus {
                        window.orderFront(nil)
                    }
                    break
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

    /// Demo-mode only: optionally pre-mark photos and open the preview for the
    /// README screenshots. Compiles to a guard in normal runs.
    private func applyDemoSceneIfNeeded(_ phase: KeepersFlow.Phase) {
        guard phase == .review, DemoMode.isActive, !DemoMode.didApplyScene else { return }
        DemoMode.didApplyScene = true
        let marks = DemoMode.presetMarks
        let shouldPreview = DemoMode.autoOpenPreview
        Task { @MainActor in
            if !marks.isEmpty {
                try? await Task.sleep(nanoseconds: 600_000_000)
                for identifier in marks { model.handleTileTap(identifier) }
            }
            if shouldPreview {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let burstGroup = model.groups.first { group in
                    let counts = Dictionary(grouping: group.assetIdentifiers) {
                        model.assetsByIdentifier[$0]?.burstIdentifier
                    }
                    return counts.contains { $0.key != nil && $0.value.count >= 2 }
                }
                if let group = burstGroup ?? model.groups.max(by: { $0.size < $1.size }) {
                    model.openPreview(group)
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
            .nativeGlassCard(cornerRadius: DesignRadius.card)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(localized("Opening %@ in Photos", name))
    }
}

// MARK: - Onboarding

/// The same brand blue as the app icon; used for the onboarding illustration,
/// denial tile and primary action, like Shrinkers' teal.
enum KeepersBrand {
    static let color = Color(red: 0.23, green: 0.48, blue: 0.86)
}

/// One interactive sample group, one action. The sample explains the unusual
/// default (kept unless tapped) without a paragraph of prose.
struct OnboardingView: View {
    @ObservedObject var model: KeepersFlow

    var body: some View {
        ZStack {
            OnboardingBackdrop()
            // Wait for the access answer before painting controls. A
            // returning launch resolves to "granted" and leaves this screen a
            // frame later; painting the welcome buttons first let Full
            // Keyboard Access put the focus ring on one of them, which then
            // faded out over the departing onboarding.
            if model.hasResolvedAccess {
                VStack(spacing: 0) {
                    Spacer(minLength: 24)
                    if model.authorization == .denied {
                        deniedContent
                    } else {
                        welcomeContent
                    }
                    Spacer(minLength: 24)
                }
                .padding(40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.resumeIfPossible() }
    }

    private var welcomeContent: some View {
        VStack(spacing: 0) {
            appIconView
                .accessibilityHidden(true)
            Text("Pick the photos to delete.")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .padding(.top, 24)
            SampleGroupCard()
                .padding(.top, 26)
            Button {
                Task { await model.requestAccessThenScan() }
            } label: {
                Text("Open my photo library")
                    .frame(minWidth: 300)
            }
            .nativeProminentButton(tint: KeepersBrand.color)
            .controlSize(.large)
            .nativeActionButtonShape()
            .padding(.top, 30)

            // A failed scan stops here; without this line the button would
            // simply reappear and look like nothing happened.
            if let failure = model.scanFailureMessage {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                    .padding(.top, 14)
            }

            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(KeepersBrand.color)
                Text("Nothing moves until you press Move.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.top, 18)
        }
        .frame(maxWidth: 620)
    }

    private var deniedContent: some View {
        VStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignRadius.bar, style: .continuous)
                    .fill(.clear)
                Image(systemName: "lock.shield")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(KeepersBrand.color)
            }
            .frame(width: 92, height: 92)
            .nativeGlassCard(cornerRadius: DesignRadius.bar)
            .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
            Text("Keepers needs access to your photos.")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Link(destination: URL(string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!) {
                Text("Open System Settings")
                    .frame(minWidth: 300)
            }
            .nativeProminentButton(tint: KeepersBrand.color)
            .controlSize(.large)
            .nativeActionButtonShape()
        }
        .frame(maxWidth: 520)
    }

    @ViewBuilder private var appIconView: some View {
        if let icon = Self.appIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: DesignRadius.bar, style: .continuous))
                .shadow(color: KeepersBrand.color.opacity(0.32), radius: 20, y: 9)
        } else {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(KeepersBrand.color)
                .frame(width: 96, height: 96)
        }
    }

    private static var appIcon: NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp.applicationIconImage
    }
}

private struct OnboardingBackdrop: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(
                colors: [KeepersBrand.color.opacity(0.16), KeepersBrand.color.opacity(0.03), .clear],
                center: UnitPoint(x: 0.5, y: 0.24),
                startRadius: 20,
                endRadius: 600
            )
            RadialGradient(
                colors: [Color.accentColor.opacity(0.09), .clear],
                center: UnitPoint(x: 0.88, y: 0.86),
                startRadius: 10,
                endRadius: 460
            )
        }
        .ignoresSafeArea()
    }
}

// MARK: - Scanning

/// One calm line + one gentle indicator. No phase chatter (UX intent doc).
struct ScanningView: View {
    @ObservedObject var model: KeepersFlow

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text(model.scanLabel.isEmpty ? "Preparing your library" : model.scanLabel)
                .font(.title2.weight(.semibold))
            if !model.scanDetail.isEmpty {
                Text(model.scanDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Review

/// Namespaced view ids for ScrollViewReader: a group key, a tile identifier
/// and the top sentinel can never collide.
private enum ReviewScrollID {
    static let top = "reviewScrollTop"
    static func group(_ key: String) -> String { "reviewGroup-\(key)" }
    static func tile(_ identifier: String) -> String { "reviewTile-\(identifier)" }
}

final class BottomBarMetrics: ObservableObject {
    @Published var height: CGFloat = 0
}

/// Reports the bottom bar's laid-out height directly from AppKit. A SwiftUI
/// preference from an overlay can be dropped before reaching the scroll view,
/// which left the content padding too small and hid the last cards behind the
/// bar; `layout`/`setFrameSize` on the bar's own background always fires.
struct BarHeightReader: NSViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> HeightView {
        let view = HeightView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: HeightView, context: Context) {
        nsView.onChange = onChange
        nsView.report()
    }

    final class HeightView: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var lastHeight: CGFloat = -1

        /// Measurement only: never steal clicks or scroll-bar drags from the
        /// scroll view underneath the bottom overlay.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            report()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            report()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        func report() {
            let height = bounds.height
            guard abs(height - lastHeight) > 0.5 else { return }
            lastHeight = height
            let callback = onChange
            DispatchQueue.main.async { callback?(height) }
        }
    }
}

/// First-paint cascade for the review columns; kept off the flow so flipping
/// it never re-clusters or re-persists anything.
@MainActor
final class ReviewRevealState: ObservableObject {
    @Published var revealed = false
}

/// Caches the review stream's masonry columns and column heights for one set
/// of inputs. Every published change (a mark tap, an announce, progress)
/// re-evaluates the review body; redistributing thousands of groups and
/// summing their heights on each of those made every tap pay O(groups).
@MainActor
final class ReviewLayoutMemo: ObservableObject {
    /// Per-column card geometry in scroll-content coordinates: `top` is the
    /// card's top measured from the content's top edge (including the stream's
    /// top padding), so viewport y is simply `top - visibleTop`.
    struct Schedule {
        struct Card {
            let key: String
            let top: Double
            let height: Double
        }
        let columns: [[Card]]
    }

    struct Result {
        let columns: [[KeepersCore.Group]]
        let columnHeights: [Double]
        let schedule: Schedule
    }

    private struct Key: Equatable {
        let visibleRevision: Int
        let width: CGFloat
        let tileSize: Double
    }

    private var key: Key?
    private var result: Result?
    private(set) var generation = 0

    func layout(visibleRevision: Int, width: CGFloat, tileSize: Double,
                compute: () -> Result) -> Result {
        let key = Key(visibleRevision: visibleRevision, width: width, tileSize: tileSize)
        if let result, self.key == key { return result }
        let fresh = compute()
        self.key = key
        result = fresh
        generation &+= 1
        return fresh
    }
}

/// Turns AppKit scroll metrics into card bounds for `KeepersFlow` and the
/// prefetch window using the deterministic masonry schedule. Replaces the
/// per-card GeometryReader preferences: the stream reports no SwiftUI
/// geometry at all, and the work is driven by the scroll view's bounds
/// notification (the same one the scroll bar uses).
@MainActor
final class ReviewBoundsDriver: ObservableObject {
    private weak var controller: ReviewScrollController?
    private var listener: UUID?
    private weak var model: KeepersFlow?
    private var prefetch: (([String: ReviewCardBounds], Double) -> Void)?
    private var schedule: ReviewLayoutMemo.Schedule?
    private var scheduleGeneration: Int?
    private var previousAnchor: Double?

    func configure(model: KeepersFlow, schedule: ReviewLayoutMemo.Schedule,
                   generation: Int,
                   prefetch: @escaping ([String: ReviewCardBounds], Double) -> Void) {
        self.model = model
        self.schedule = schedule
        self.prefetch = prefetch
        guard generation != scheduleGeneration else { return }
        scheduleGeneration = generation
        previousAnchor = nil
        refresh()
    }

    func attach(_ controller: ReviewScrollController) {
        detach()
        self.controller = controller
        listener = controller.addListener { [weak self] in self?.refresh() }
        refresh()
    }

    func detach() {
        if let listener { controller?.removeListener(listener) }
        listener = nil
    }

    private func refresh() {
        guard let controller, let schedule, let model else { return }
        let height = Double(controller.viewportHeight)
        guard height > 0 else { return }
        // Card tops are in content coordinates; the anchor shifts them into
        // viewport coordinates (`top - visibleTop`).
        let anchor = -Double(controller.documentVisibleTop)
        let delta = previousAnchor.map { anchor - $0 } ?? 0
        previousAnchor = anchor
        let bounds = Self.bounds(schedule: schedule, anchor: anchor,
                                 viewportHeight: height, scrolledBy: delta)
        guard !bounds.isEmpty else { return }
        model.noteReviewLayout(bounds, viewportHeight: height)
        model.noteScrollActivity()
        prefetch?(bounds, height)
    }

    /// Visible cards plus the band that crossed the top since the previous
    /// frame (so `noteReviewLayout` can mark them reviewed), plus the closest
    /// card above the viewport (so the top anchor is known whenever the list
    /// is scrolled past its start). Everything else is skipped by binary
    /// search per column: the cost follows what is visible, not library size.
    static func bounds(schedule: ReviewLayoutMemo.Schedule, anchor: Double,
                       viewportHeight: Double, scrolledBy delta: Double) -> [String: ReviewCardBounds] {
        var bounds: [String: ReviewCardBounds] = [:]
        var nearestAboveKey: String?
        var nearestAbove: ReviewCardBounds?
        let bandFloor = min(0, delta)
        for column in schedule.columns where !column.isEmpty {
            var low = 0
            var high = column.count
            while low < high {
                let mid = (low + high) / 2
                if column[mid].top + column[mid].height > bandFloor { high = mid } else { low = mid + 1 }
            }
            var index = low
            if index > 0 {
                let above = column[index - 1]
                let minY = anchor + above.top
                let rect = ReviewCardBounds(minY: minY, maxY: minY + above.height)
                if nearestAbove == nil || rect.maxY > nearestAbove!.maxY {
                    nearestAbove = rect
                    nearestAboveKey = above.key
                }
            }
            while index < column.count {
                let card = column[index]
                let minY = anchor + card.top
                if minY >= viewportHeight { break }
                let maxY = minY + card.height
                if maxY > bandFloor {
                    bounds[card.key] = ReviewCardBounds(minY: minY, maxY: maxY)
                }
                index += 1
            }
        }
        if let key = nearestAboveKey, let rect = nearestAbove {
            bounds[key] = rect
        }
        return bounds
    }
}

/// Advances the "already seen" dwell clock while the review stream is mounted
/// and the app is active. Scrolling pauses it (no accumulation), and the model
/// ignores ticks while preview, inspector, Parameters, Before You Move or Move
/// History are open — those count as study through their own action instead.
@MainActor
final class ReviewDwellTicker: ObservableObject {
    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0

    func start(model: KeepersFlow) {
        stop()
        lastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self, weak model] _ in
            Task { @MainActor in
                guard let self else { return }
                let now = CACurrentMediaTime()
                let elapsed = min(max(now - self.lastTick, 0), 0.5)
                self.lastTick = now
                guard NSApp.isActive, NSApp.keyWindow != nil,
                      !ScrollActivityMonitor.shared.isScrolling,
                      let model else { return }
                model.tickReviewDwell(seconds: elapsed)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// Defers the review stream's look-ahead image requests until the scroll has
/// settled. Hover preferences fire on every scroll frame; letting each frame
/// request the next groups queued PhotoKit work for photos flying past the
/// viewport — each one decoded, installed and evicted again. Mounted tiles
/// still load themselves during the scroll; this warms what comes next once
/// the gesture stops.
@MainActor
final class ReviewPrefetchScheduler: ObservableObject {
    private var pending: Task<Void, Never>?
    private var latestWork: (@MainActor () -> Void)?

    /// Per-frame reports only replace the stored work; a single waiting task
    /// sleeps until the gesture settles and then runs the newest request.
    func schedule(_ work: @escaping @MainActor () -> Void) {
        latestWork = work
        guard pending == nil else { return }
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            var waited = 0
            while ScrollActivityMonitor.shared.isScrolling && waited < 40 {
                try? await Task.sleep(nanoseconds: 60_000_000)
                if Task.isCancelled { break }
                waited += 1
            }
            let fire = !Task.isCancelled && !ScrollActivityMonitor.shared.isScrolling
            let work = latestWork
            pending = nil
            latestWork = nil
            if fire { work?() }
        }
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        latestWork = nil
    }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var barMetrics = BottomBarMetrics()
    @StateObject private var scrollHolder = ReviewScrollHolder()
    @StateObject private var paletteStore = PaletteStore()
    @StateObject private var reveal = ReviewRevealState()
    @StateObject private var layoutMemo = ReviewLayoutMemo()
    @StateObject private var prefetchScheduler = ReviewPrefetchScheduler()
    @StateObject private var boundsDriver = ReviewBoundsDriver()
    @StateObject private var dwellTicker = ReviewDwellTicker()

    private static let scrollSpace = "reviewScroll"

    /// The photo whose palette washes the background: the previewed photo,
    /// then the focused photo, then the first photo of the visible stream.
    private var palettePhotoIdentifier: String? {
        model.previewIdentifier
            ?? model.focusedIdentifier
            ?? model.visibleGroups.first?.assetIdentifiers.first
    }

    /// Palette wash for the review chrome (bars, pills, status cards): the
    /// same colour as the backdrop, capped so text keeps its contrast.
    private var chromeTint: Color? { paletteStore.palette?.chromeTint }

    /// Card width: two photo tiles plus their gap and the card padding.
    private var cardWidth: CGFloat {
        CGFloat(model.tilePointSize) * 2 + 12 + 24
    }

    /// Cards keep their natural two-tile width and stack in balanced masonry
    /// columns, so short cards fill the space beside tall ones instead of
    /// leaving a row-height hole under them.
    private func masonryColumns(for groups: [KeepersCore.Group],
                                viewportWidth: CGFloat) -> [[KeepersCore.Group]] {
        let width = cardWidth
        let available = max(width, viewportWidth - 32)
        let count = max(1, Int((available + 16) / (width + 16)))
        return ReviewMasonry.distribute(groups, columnCount: count)
    }

    var body: some View {
        let groups = model.visibleGroups
        VStack(spacing: 0) {
            if model.externalLibraryChangeDetected {
                externalChangeBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if model.restoreNotice != nil {
                restoreBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            GeometryReader { viewport in
                let layout = layoutMemo.layout(visibleRevision: model.visibleGroupsRevision,
                                               width: viewport.size.width,
                                               tileSize: model.tilePointSize) {
                    let columns = masonryColumns(for: groups, viewportWidth: viewport.size.width)
                    let heights = columns.map {
                        ReviewMasonry.columnHeight($0, tilePointSize: model.tilePointSize)
                    }
                    let schedule = ReviewLayoutMemo.Schedule(columns: columns.map { column in
                        var offset = 16.0
                        return column.map { group in
                            let height = ReviewMasonry.cardHeight(
                                photoCount: group.assetIdentifiers.count,
                                tilePointSize: model.tilePointSize)
                            let card = ReviewLayoutMemo.Schedule.Card(key: group.groupKey,
                                                                      top: offset,
                                                                      height: height)
                            offset += height + ReviewMasonry.cardSpacing
                            return card
                        }
                    })
                    return ReviewLayoutMemo.Result(columns: columns, columnHeights: heights,
                                                   schedule: schedule)
                }
                let columns = layout.columns
                let columnHeights = layout.columnHeights
                let _ = boundsDriver.configure(model: model, schedule: layout.schedule,
                                               generation: layoutMemo.generation) { bounds, height in
                    prefetchScheduler.schedule {
                        prefetchAroundVisible(bounds, viewportHeight: height,
                                              ordered: model.visibleGroups)
                    }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        if groups.isEmpty {
                            emptyState
                        } else {
                            VStack(spacing: 0) {
                                // Zero-height sentinel for "back to the top" scroll
                                // requests, preserving the stream's top padding.
                                // Its scroll-space y is the single geometry anchor
                                // the card bounds are derived from.
                                Color.clear
                                    .frame(height: 0)
                                    .id(ReviewScrollID.top)
                                HStack(alignment: .top, spacing: 16) {
                                    ForEach(columns.indices, id: \.self) { index in
                                        LazyVStack(spacing: CGFloat(ReviewMasonry.cardSpacing)) {
                                            ForEach(columns[index], id: \.groupKey) { group in
                                                GroupCardView(
                                                    model: model, images: images,
                                                    group: group,
                                                    tileSize: model.tilePointSize,
                                                    displayScale: displayScale,
                                                    reviewed: model.isGroupReviewed(group),
                                                    finished: model.isGroupFinished(group),
                                                    tiles: group.assetIdentifiers.map { identifier in
                                                        let asset = model.assetsByIdentifier[identifier]
                                                        return TileDisplayState(
                                                            identifier: identifier,
                                                            marked: model.isMarked(identifier),
                                                            reverted: model.isRevertedByPlan(identifier),
                                                            protectedLabel: asset.flatMap(PhotoTileView.protectedLabel),
                                                            awaitingUnlock: model.isAwaitingUnlockConfirmation(identifier),
                                                            hasUnlock: model.hasAnyUnlock(identifier),
                                                            focused: model.focusedIdentifier == identifier,
                                                            live: asset?.isLive == true)
                                                    },
                                                    onPreview: { model.openPreview(group) })
                                                    .equatable()
                                                    .id(ReviewScrollID.group(group.groupKey))
                                                    .transition(.asymmetric(
                                                        insertion: .opacity.combined(with: .scale(scale: 0.97)),
                                                        removal: .opacity.combined(with: .scale(scale: 0.96))
                                                    ))
                                            }
                                        }
                                        .frame(width: cardWidth,
                                               height: CGFloat(columnHeights[index]),
                                               alignment: .top)
                                        .opacity(reveal.revealed ? 1 : 0)
                                        .offset(y: reveal.revealed ? 0 : 12)
                                        .animation(reduceMotion ? nil
                                                   : DesignMotion.settle.delay(Double(index) * 0.06),
                                                   value: reveal.revealed)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                            }
                            .padding(.top, 16)
                            .padding(.horizontal, 16)
                            .padding(.bottom, max(120, barMetrics.height + 16))
                            .background(ScrollViewBridge(controller: scrollHolder.controller))
                            .animation(reduceMotion ? nil
                                       : DesignMotion.gentle,
                                       value: model.orderRevision)
                            .animation(reduceMotion ? nil
                                       : DesignMotion.standard,
                                       value: model.tilePointSize)
                            .animation(reduceMotion ? nil
                                       : DesignMotion.settle,
                                       value: columns.count)
                        }
                    }
                    .coordinateSpace(name: Self.scrollSpace)
                    .scrollIndicators(.hidden)
                    .onAppear { revealIfNeeded() }
                    .onAppear { boundsDriver.attach(scrollHolder.controller) }
                    .onAppear { dwellTicker.start(model: model) }
                    // The native overlay knob is proportional to
                    // viewport/content (~10 pt on a full library) and cannot be
                    // grabbed reliably; the custom bar keeps a 44 pt minimum
                    // thumb across the full window height.
                    .overlay(alignment: .trailing) {
                        ReviewScrollBar(controller: scrollHolder.controller)
                    }
                    .onChange(of: barMetrics.height) { _ in
                        scrollHolder.controller.refresh()
                    }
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
                    .onDisappear {
                        dwellTicker.stop()
                        boundsDriver.detach()
                        prefetchScheduler.cancel()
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
                            VStack(spacing: 8) {
                                ProgressView()
                                Text(model.scanLabel.isEmpty
                                     ? "Checking more photos"
                                     : model.scanLabel)
                                    .font(.callout)
                                    .multilineTextAlignment(.center)
                                if !model.scanDetail.isEmpty {
                                    Text(model.scanDetail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Button("Stop") {
                                    model.cancelScan()
                                }
                                .nativeBarButton()
                                .help("Stop scanning and keep the current groups (Esc)")
                                .accessibilityLabel("Stop scanning")
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                            .frame(minWidth: 220, maxWidth: 300)
                            .nativeGlassCard(cornerRadius: DesignRadius.card, tint: chromeTint)
                            .padding(.top, 12)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .accessibilityElement(children: .contain)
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
                    // Overlay, not a bottom safe-area inset: keeping the bar off
                    // the scroll view's safe area lets the native vertical
                    // scroller span the full window height. The trailing gap
                    // keeps the overlay out of the scroller column so a drag on
                    // the scroll bar can pass the bar's vertical band and reach
                    // the bottom; the content gets matching bottom padding from
                    // the measured bar height so the last cards scroll clear.
                    .overlay(alignment: .bottom) {
                        bottomBar
                            .padding(.trailing, 20)
                            .disabled(model.isCommitting)
                            .background(BarHeightReader { height in
                                barMetrics.height = height
                            }.allowsHitTesting(false))
                    }
                }
            }
        }
        .navigationTitle("Review")
        .frame(minWidth: 720, minHeight: 480)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22),
                   value: model.externalLibraryChangeDetected)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22),
                   value: model.restoreNotice)
        // Keyboard flow for the whole review, no mouse needed; the same bridge
        // serves the stream and the preview overlay so arrows never double-fire.
        // KeyDownBridge: .onKeyPress needs macOS 14, the floor is 13.
        .background(
            KeyDownBridge(
                onSpace: { model.togglePreview() },
                onLeft: { model.focusLeft() },
                onRight: { model.focusRight() },
                onUp: { model.focusPreviousGroup() },
                onDown: { model.focusNextGroup() },
                onReturn: { model.toggleFocusedMark() },
                onEscape: { model.handleEscape() },
                onCommandDelete: { Task { await model.commit() } },
                onSwipeLeft: { model.focusNextGroup() },
                onSwipeRight: { model.focusPreviousGroup() }
            )
            .frame(width: 0, height: 0)
        )
        .overlay {
            if model.previewIdentifier != nil {
                PhotoPreviewOverlay(model: model, images: images, palette: paletteStore.palette)
                    .transition(reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.90, anchor: .center)))
                    .zIndex(20)
            }
        }
        .animation(reduceMotion ? nil : DesignMotion.quick,
                   value: model.previewIdentifier != nil)
        .background(AmbientPaletteBackground(palette: paletteStore.palette))
        .animation(reduceMotion ? nil : DesignMotion.tint, value: paletteStore.palette)
        .task(id: palettePhotoIdentifier) {
            paletteStore.request(palettePhotoIdentifier)
        }
    }

    /// Bring Photos forward so Recently Deleted — where the commit just moved
    /// the marked photos — is one click away.
    private func openPhotos() {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.Photos"
        ) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// First paint rises into place once, with the columns staggered; Reduce
    /// Motion paints it instantly.
    private func revealIfNeeded() {
        guard !reveal.revealed else { return }
        guard !reduceMotion else {
            reveal.revealed = true
            return
        }
        DispatchQueue.main.async { reveal.revealed = true }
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

    /// Empty review: one calm line.
    private var emptyState: some View {
        Text(localized(model.groups.isEmpty ? "No similar photos found." : "Nothing left to review."))
            .font(.title3)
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
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text("Your library changed")
                    .font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Refresh") {
                Task { await model.refreshScan() }
            }
            .nativeBarButton()
            .help("Rescan the library and keep your place")
            .accessibilityLabel("Refresh scan")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .nativeGlassBar(cornerRadius: DesignRadius.bar, tint: chromeTint)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
    }

    /// Keep a screen or two of upcoming groups warm in the bounded image store
    /// so scrolling, shuffling and jumping land on sharp tiles instead of gray
    /// placeholders. Requests are deduped by the coordinator.
    private func prefetchAroundVisible(_ bounds: [String: ReviewCardBounds],
                                       viewportHeight: Double,
                                       ordered: [KeepersCore.Group]) {
        guard !bounds.isEmpty, !model.reclusterPending, !model.isCommitting else { return }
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
        // One group above and three below, once the scroll has settled.
        let lower = max(0, first - 1)
        let upper = min(ordered.count - 1, last + 3)
        for index in lower...upper {
            let identifiers = ordered[index].assetIdentifiers
            for (offset, identifier) in identifiers.enumerated() {
                let isStretchedLone = identifiers.count % 2 == 1
                    && offset == identifiers.count - 1
                let pointSize = isStretchedLone
                    ? model.tilePointSize * 2 + 12
                    : model.tilePointSize
                let pixels = max(CGFloat(pointSize), 240 / max(1, displayScale))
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
        .nativeGlassCard(cornerRadius: DesignRadius.card, tint: chromeTint)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.05))
    }

    /// The library itself moved under the session (add, delete, edit); saved
    /// marks were not applied. A regroup of the same library never warns.
    private var restoreBanner: some View {
        let text = localized("Your library changed. Saved marks were cleared.")
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(text)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .nativeGlassBar(cornerRadius: DesignRadius.bar, tint: chromeTint)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .onTapGesture { model.dismissRestoreNotice() }
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(text)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            // One quiet line after a commit (outcome, skipped photos, or the
            // error); cleared by the next action.
            if let status = model.commitStatus {
                HStack(spacing: 10) {
                    if status.offersOpenInPhotos {
                        Button {
                            openPhotos()
                        } label: {
                            Label("Open Photos", systemImage: "photo.on.rectangle")
                        }
                        .nativeBarButton()
                        .help("Open Photos to see Recently Deleted")
                        .accessibilityLabel("Open Photos to see Recently Deleted")
                    }
                    Text(status.line)
                        .font(.callout)
                        .foregroundStyle(status.isError ? Color.primary : Color.secondary)
                        .accessibilityLabel(status.line)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .nativeGlassPill(tint: chromeTint)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            // The plan's own refusal, in plain words. Silent when there is
            // nothing to explain.
            if let blocker = model.commitBlockerMessage {
                HStack(spacing: 8) {
                    Text(blocker)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if model.scanInProgress {
                        Button("Stop") {
                            model.cancelScan()
                        }
                        .nativeBarButton()
                        .help("Stop measuring and keep the current groups (Esc)")
                        .accessibilityLabel("Stop scanning")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .nativeGlassPill(tint: chromeTint)
                .transition(.opacity)
            }

            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        model.parametersPresented = true
                    } label: {
                        Label("Parameters…", systemImage: "slider.horizontal.3")
                    }
                    .nativeBarButton()
                    .help("Parameters (⌘,)")
                    .accessibilityLabel("Parameters")
                    .accessibilityHint("Opens the parameters window")

                    if model.hasMarkedPhotos {
                        Divider().frame(height: 18)
                        Button {
                            model.showPlanSummary()
                        } label: {
                            Label("Before You Move…", systemImage: "checklist")
                        }
                        .nativeBarButton()
                        .help("Review what will move before committing (⌘I)")
                        .accessibilityLabel("Before You Move")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .nativeGlassBar(cornerRadius: DesignRadius.bar, tint: chromeTint)

                Button {
                    Task { await model.commit() }
                } label: {
                    Label(model.commitButtonTitle, systemImage: "trash")
                }
                .nativeProminentButton()
                .controlSize(.large)
                .keyboardShortcut(.delete, modifiers: .command)
                .help("Move marked photos to Recently Deleted (⌘⌫)")
                .disabled(!model.canCommit || model.reclusterPending || model.isCommitting)
            }
            .focusSection()
            .frame(maxWidth: .infinity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.commitStatus)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                   value: model.commitBlockerMessage)
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .padding(.top, 4)
    }
}

/// What one tile draws, extracted by the stream so the card and the tile can
/// both be `Equatable`: a model publish that changes nothing a tile shows
/// skips its body without touching the view tree.
struct TileDisplayState: Equatable {
    let identifier: String
    var marked = false
    var reverted = false
    var protectedLabel: String?
    var awaitingUnlock = false
    var hasUnlock = false
    var focused = false
    var live = false
}

/// One group: a wrapping row of photo tiles. Tap a tile to mark; the protected
/// ones show a quiet label, and pressing that tile unlocks the mark. The
/// stream observes the model and passes the display state down; the card is
/// `Equatable`, so a mark elsewhere or a scroll-past flush does not rebuild
/// the cards whose state did not change.
struct GroupCardView: View, Equatable {
    let model: KeepersFlow
    var images: ReviewImagesStore
    /// `KeepersCore.Group` — SwiftUI's own `Group` makes the bare name
    /// ambiguous in an app target that imports both.
    let group: KeepersCore.Group
    var tileSize: Double = 132
    var displayScale: CGFloat = 2
    var reviewed: Bool = false
    var finished: Bool = false
    var tiles: [TileDisplayState] = []
    var onPreview: () -> Void = {}
    @StateObject private var hover = TileHoverState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: GroupCardView, rhs: GroupCardView) -> Bool {
        lhs.group == rhs.group
            && lhs.tileSize == rhs.tileSize
            && lhs.displayScale == rhs.displayScale
            && lhs.reviewed == rhs.reviewed
            && lhs.finished == rhs.finished
            && lhs.tiles == rhs.tiles
            && lhs.model === rhs.model
            && lhs.images === rhs.images
    }

    /// Photos wrap two per row; a lone last photo stretches across the full
    /// card width instead of leaving an empty half-row, which is what made
    /// odd-sized groups look broken.
    private var rows: [[TileDisplayState]] {
        stride(from: 0, to: tiles.count, by: 2).map { start in
            Array(tiles[start..<min(start + 2, tiles.count)])
        }
    }

    var body: some View {
        let rows = self.rows
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows.indices, id: \.self) { rowIndex in
                    let row = rows[rowIndex]
                    HStack(spacing: 12) {
                        ForEach(row, id: \.identifier) { state in
                            PhotoTileView(model: model, images: images,
                                          identifier: state.identifier,
                                          pointSize: tileSize,
                                          tileWidth: row.count == 1
                                              ? CGFloat(tileSize) * 2 + 12
                                              : CGFloat(tileSize),
                                          displayScale: displayScale,
                                          marked: state.marked,
                                          reverted: state.reverted,
                                          protectedLabel: state.protectedLabel,
                                          awaitingUnlock: state.awaitingUnlock,
                                          hasUnlock: state.hasUnlock,
                                          focused: state.focused,
                                          live: state.live)
                                .equatable()
                                .id(ReviewScrollID.tile(state.identifier))
                        }
                    }
                }
            }
            HStack(spacing: 14) {
                Button {
                    onPreview()
                } label: {
                    Label("Preview", systemImage: "eye")
                }
                .buttonStyle(.borderless)
                .help("Preview this group")
                .accessibilityLabel("Preview group")

                Button {
                    model.openInspector(for: group)
                } label: {
                    Label("Why", systemImage: "info.circle")
                }
                .buttonStyle(.borderless)
                .help("Why these photos are grouped")
                .accessibilityLabel("Why this group")

                Button {
                    model.toggleGroupReviewed(group)
                } label: {
                    Text(finished ? "Unfinish" : "Finish")
                }
                .buttonStyle(.borderless)
                .help(finished
                      ? localized("Return this group to unfinished (⇧⌘↩)")
                      : localized("Mark this group as finished (⇧⌘↩)"))
                .accessibilityLabel(localized(finished
                                              ? "Unfinish group" : "Finish group"))

                if tiles.contains(where: { $0.marked }) {
                    Button("Keep All") {
                        model.clearMarks(in: group)
                    }
                    .buttonStyle(.borderless)
                    .help("Unmark every photo in this group")
                    .accessibilityLabel("Keep all photos in this group")
                }
            }
            .font(.callout)
            .frame(height: 20, alignment: .center)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(12)
        .nativeScrollCard(cornerRadius: DesignRadius.card)
        .overlay(
            RoundedRectangle(cornerRadius: DesignRadius.card, style: .continuous)
                .stroke(reviewed
                        ? Color.green.opacity(0.35)
                        : (hover.isHovering ? Color.accentColor.opacity(0.28)
                                           : Color.primary.opacity(0.05)),
                        lineWidth: reviewed ? 1.5 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                           value: hover.isHovering)
        )
        .onHover { hover.setHovering($0) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hover.isHovering)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localized("Group of %d photos", group.assetIdentifiers.count))
        .contextMenu {
            Button("Why This Group") {
                model.openInspector(for: group)
            }
            Button("Mark All in Group") {
                model.markAll(in: group)
            }
            Button("Clear Marks in Group") {
                model.clearMarks(in: group)
            }
        }
    }
}

/// One photo tile: thumbnail + mark. No number badges, no dates, no metadata
/// (hard invariant 6). A marked photo wears its mark; a kept photo is just the
/// photo. The parent card observes the model and passes the few values the
/// tile draws; the tile itself is `Equatable`, so a model publish (a mark, a
/// scroll-past memory flush) only re-renders the tiles whose drawn state
/// actually changed instead of every tile on screen.
struct PhotoTileView: View, Equatable {
    let model: KeepersFlow
    var images: ReviewImagesStore
    let identifier: String
    var pointSize: Double = 132
    /// Wider than tall for the stretched lone tile of an odd group; nil = square.
    var tileWidth: CGFloat? = nil
    var displayScale: CGFloat = 2
    var marked: Bool = false
    var reverted: Bool = false
    var protectedLabel: String? = nil
    var awaitingUnlock: Bool = false
    var hasUnlock: Bool = false
    var focused: Bool = false
    var live: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hover = TileHoverState()

    static func == (lhs: PhotoTileView, rhs: PhotoTileView) -> Bool {
        lhs.identifier == rhs.identifier
            && lhs.pointSize == rhs.pointSize
            && lhs.tileWidth == rhs.tileWidth
            && lhs.displayScale == rhs.displayScale
            && lhs.marked == rhs.marked
            && lhs.reverted == rhs.reverted
            && lhs.protectedLabel == rhs.protectedLabel
            && lhs.awaitingUnlock == rhs.awaitingUnlock
            && lhs.hasUnlock == rhs.hasUnlock
            && lhs.focused == rhs.focused
            && lhs.live == rhs.live
            && lhs.model === rhs.model
            && lhs.images === rhs.images
    }

    var body: some View {
        tileContent()
            .contentShape(RoundedRectangle(cornerRadius: DesignRadius.small))
            // Single click marks/keeps; double-click opens the preview on this
            // photo. Exclusive ordering makes a double-click win.
            .gesture(
                TapGesture(count: 2).onEnded {
                    openPreview()
                }
                .exclusively(before: TapGesture(count: 1).onEnded {
                    model.handleTileTap(identifier)
                })
            )
            .contextMenu {
                Button("Keep Only This") {
                    model.deleteOthers(keeping: identifier)
                }
                if protectedLabel != nil && !hasUnlock {
                    Button("Allow deletion") {
                        model.allowDeletion(identifier)
                    }
                }
                Button("Preview") {
                    openPreview()
                }
            }
            .onHover { hover.setHovering($0) }
            .help(helpText())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(alternativeDescription()))
            .accessibilityHint(Text(hintText()))
            .accessibilityAddTraits(marked ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction {
                model.handleTileTap(identifier)
            }
            .accessibilityActions {
                Button("Keep Only This") {
                    model.deleteOthers(keeping: identifier)
                }
                Button("Preview") {
                    openPreview()
                }
                if protectedLabel != nil, !hasUnlock {
                    Button("Allow deletion") {
                        model.allowDeletion(identifier)
                    }
                }
            }
    }

    private func openPreview() {
        model.openPreview(focusing: identifier)
    }

    private func tileContent() -> some View {
        ThumbnailView(identifier: identifier, store: images,
                      pointSize: pointSize, width: tileWidth,
                      displayScale: displayScale)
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
                } else if let label = protectedLabel {
                    if awaitingUnlock {
                        Text("Allow deletion")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .nativeGlassPill()
                            .padding(6)
                    } else {
                        Text(localized(label))
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .nativeGlassPill()
                            .padding(6)
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if live && protectedLabel == nil {
                    Text("Live")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .nativeGlassPill()
                        .padding(6)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.small)
                    .stroke(marked ? (reverted ? Color.secondary : Color.red) : .clear,
                            lineWidth: 2)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: marked)
            )
            // Keyboard focus must be visible: arrows move an invisible
            // cursor otherwise, and Space marks a photo the user cannot
            // see they selected.
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.small)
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

    private func helpText() -> String {
        if let label = protectedLabel, !hasUnlock {
            return awaitingUnlock
                ? localized("Click again to allow deleting this photo")
                : localized("%@ — click to allow deletion; double-click to preview",
                            localized(label))
        }
        let liveNote = live ? localized("Live Photo, kept or deleted as one item.") + " " : ""
        return liveNote + (marked ? localized("Click to keep; double-click to preview")
                                  : localized("Click to mark for deletion; double-click to preview"))
    }

    private func hintText() -> String {
        if let label = protectedLabel, !hasUnlock {
            return awaitingUnlock
                ? localized("Press again to allow deleting this photo")
                : localized("%@; press to allow deletion", localized(label))
        }
        return live
            ? localized("Live Photo, kept or deleted as one item; press to mark for deletion")
            : localized("Marks this photo for deletion; double-click to preview")
    }

    private func alternativeDescription() -> String {
        var parts: [String] = []
        if marked {
            parts.append(localized("Marked for deletion"))
        } else {
            parts.append(localized(live ? "Live Photo" : "Photo"))
        }
        if let label = protectedLabel {
            parts.append(localized(label))
        }
        if live && marked {
            parts.append(localized("Live Photo, kept or deleted as one item"))
        }
        return parts.joined(separator: ", ")
    }

    /// The single word the UX contract allows for protection: what the photo
    /// *is*, not what number it carries.
    static func protectedLabel(_ asset: AssetSnapshot) -> String? {
        if asset.isFavorite { return "Favorite" }
        if asset.hasAdjustments { return "Edited" }
        if asset.isHidden { return "Hidden" }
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
    private static let groupingOverridesKey = "KeepersGroupingOverrides"
    private static let onlyUnfinishedKey = "KeepersUnfinishedOnly"
    private static let certainOnlyKey = "KeepersCertainOnly"
    private static let protectionsKey = "KeepersLeaveAlone"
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
            certainOnlyKey: false,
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

    /// Power-user overrides encoded as JSON; absent means "follow the preset".
    static var groupingOverrides: GroupingOverrides {
        get {
            guard let data = UserDefaults.standard.data(forKey: groupingOverridesKey),
                  let decoded = try? JSONDecoder().decode(GroupingOverrides.self, from: data)
            else { return GroupingOverrides() }
            return decoded
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: groupingOverridesKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: groupingOverridesKey)
            }
        }
    }

    static var onlyUnfinished: Bool {
        get { UserDefaults.standard.bool(forKey: onlyUnfinishedKey) }
        set { UserDefaults.standard.set(newValue, forKey: onlyUnfinishedKey) }
    }

    static var certainOnly: Bool {
        get { UserDefaults.standard.bool(forKey: certainOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: certainOnlyKey) }
    }

    /// Leave Alone rules; absent or unreadable means "none".
    static var protections: ReviewProtections {
        get {
            guard let data = UserDefaults.standard.data(forKey: protectionsKey),
                  let decoded = try? JSONDecoder().decode(ReviewProtections.self, from: data)
            else { return .none }
            return decoded
        }
        set {
            if newValue == .none {
                UserDefaults.standard.removeObject(forKey: protectionsKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: protectionsKey)
            }
        }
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

enum LightfastLinks {
    static let suite = URL(string: "https://github.com/anthony-rm/lightfast")!
    static let keepers = URL(string: "https://github.com/anthony-rm/keepers")!
    static let shrinkers = URL(string: "https://github.com/anthony-rm/shrinkers")!
}

@MainActor func showLightfastAboutPanel() {
    let credits = NSAttributedString(
        string: localized("Part of Lightfast — a small suite of macOS apps for Apple Photos."),
        attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
    )
    NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
}

@main
struct KeepersDesktopApp: App {
    @StateObject private var model: KeepersFlow
    private let images = ReviewImagesStore()

    init() {
        UIPreferences.registerDefaults()
        DemoMode.configure(from: ProcessInfo.processInfo.arguments)
        let flow: KeepersFlow
        if DemoMode.isActive {
            let adapter = DemoLibraryAdapter(
                status: DemoMode.onboardingOnly ? .notDetermined : .granted,
                stress: DemoMode.stress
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
                estimateSizeProvider: DemoAssetSizes(),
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
                preferredGroupingOverrides: UIPreferences.groupingOverrides,
                preferredOnlyUnfinished: UIPreferences.onlyUnfinished,
                preferredCertainOnly: UIPreferences.certainOnly,
                preferredProtections: UIPreferences.protections,
                preferredFocusedIdentifier: UIPreferences.lastFocusedIdentifier,
                cache: .defaultStore(),
                changeObserver: PhotoKitLibraryChangeObserver(),
                libraryOpener: PhotoKitLibraryOpener(),
                albumLister: adapter,
                preferredAlbumID: UIPreferences.albumID,
                preferredGroupOrder: UIPreferences.groupOrder,
                preferredBurstsOnly: UIPreferences.burstsOnly,
                estimateSizeProvider: PhotoKitEstimateSizes(),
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
                .onChange(of: model.groupingOverrides) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.groupingOverrides = newValue
                }
                .onChange(of: model.showOnlyUnfinished) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.onlyUnfinished = newValue
                }
                .onChange(of: model.certainOnly) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.certainOnly = newValue
                }
                .onChange(of: model.protections) { newValue in
                    guard !DemoMode.isActive else { return }
                    UIPreferences.protections = newValue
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
        .defaultSize(width: 1100, height: 860)
        .windowResizability(.contentMinSize)

        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Keepers") {
                    showLightfastAboutPanel()
                }
            }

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

                Button(model.focusedGroupIsFinished ? "Unfinish Group" : "Finish Group") {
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
                Button("Before You Move…") {
                    model.showPlanSummary()
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(!model.hasMarkedPhotos)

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

            // Standard macOS Settings slot (⌘,): every grouping and review
            // parameter lives here, away from the calm review surface.
            CommandGroup(replacing: .appSettings) {
                Button("Parameters…") {
                    model.parametersPresented = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .help) {
                Button("How Keepers Works") {
                    model.helpPresented = true
                }

                Button("Shortcuts & Trackpad") {
                    model.shortcutsPresented = true
                }

                Divider()

                Menu("Lightfast") {
                    Button("Keepers on GitHub") {
                        NSWorkspace.shared.open(LightfastLinks.keepers)
                    }
                    Button("Shrinkers on GitHub") {
                        NSWorkspace.shared.open(LightfastLinks.shrinkers)
                    }
                    Button("Lightfast suite on GitHub") {
                        NSWorkspace.shared.open(LightfastLinks.suite)
                    }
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
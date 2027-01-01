import Foundation

/// What the review bar says after one commit, in plain words. The flow hands
/// the UI a finished line — the view never assembles outcome text itself.
public struct CommitStatus: Equatable, Sendable {
    public var message: String
    public var detail: String?
    public var isError: Bool
    /// How many photos this commit moved. Drives the "Open Photos" recovery
    /// link beside the status line; zero for refusals and failures.
    public var movedCount: Int

    public init(message: String, detail: String? = nil, isError: Bool = false,
                movedCount: Int = 0) {
        self.message = message
        self.detail = detail
        self.isError = isError
        self.movedCount = movedCount
    }

    public init(outcome: CommitOutcome) {
        let phrases = Set(DeletionLogEntry(deleted: [], skipped: outcome.skipped)
            .skippedPhrases.values).sorted()
        detail = phrases.isEmpty ? nil : localized("Not moved: %@", phrases.joined(separator: ", "))
        movedCount = outcome.movedAny ? outcome.movedCount : 0
        if outcome.movedAny {
            let n = outcome.movedCount
            message = n == 1
                ? localized("Moved 1 photo to Recently Deleted.")
                : localized("Moved %d photos to Recently Deleted.", n)
            isError = false
        } else if let error = outcome.error {
            message = error
            isError = true
        } else {
            message = localized("Done.")
            isError = false
        }
    }

    /// True when the status line should offer a way back to Photos.
    public var offersOpenInPhotos: Bool { movedCount > 0 && !isError }

    /// The single quiet line the bar renders.
    public var line: String {
        guard let detail else { return message }
        return message + " " + detail
    }
}

/// Where the review stream should scroll itself. Core asks for a target; the
/// view owns the actual scroll proxy and the sentinel id for `.top`.
public enum ReviewScrollTarget: Equatable, Sendable {
    case group(String)
    case item(String)
    case top
}

/// One spoken-feedback message for assistive technologies. The app target
/// posts it to AppKit; keeping the text here lets tests assert what was said.
public struct Announcement: Equatable, Sendable {
    public var id: Int
    public var text: String

    public init(id: Int, text: String) {
        self.id = id
        self.text = text
    }
}

/// Thread-safe cancellation bit handed to background grouping work (the
/// detached task cannot read main-actor state).
public final class ScanCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

public struct ReviewScrollRequest: Equatable, Sendable {
    public var id: Int
    public var target: ReviewScrollTarget

    public init(id: Int, target: ReviewScrollTarget) {
        self.id = id
        self.target = target
    }
}

/// A group card's vertical extent in the review stream's coordinate space.
/// Plain numbers so the view can report geometry without Core importing
/// SwiftUI or CoreGraphics.
public struct ReviewCardBounds: Equatable, Sendable {
    public var minY: Double
    public var maxY: Double

    public init(minY: Double, maxY: Double) {
        self.minY = minY
        self.maxY = maxY
    }
}

/// Display order of the review stream. Presentation only: the engine's own
/// chronological ordering is untouched.
public enum GroupOrderMode: String, Equatable, Sendable, CaseIterable {
    case newest
    case oldest
    case largest
    case shuffled

    public var announcement: String {
        switch self {
        case .newest: return "Newest first"
        case .oldest: return "Oldest first"
        case .largest: return "Largest groups first"
        case .shuffled: return "Group order shuffled"
        }
    }
}

/// The app's whole flow, as one testable state machine: authorize → scan →
/// review → (re-check) → commit. Lives in `KeepersCore` (pure Foundation) so
/// the fake-loader test infrastructure covers the real UI state machine —
/// the exact class of bug the acceptance pass found (button count vs plan,
/// dead unlock path, silent reverts) can never hide here again.
///
/// ObservableObject rather than @Observable: the app floor is macOS 13.
/// `@MainActor` so every UI mutation lands on one
/// thread. Views observe this; nothing in it imports Photos — library access
/// and change tokens arrive through `LibraryAccess` / `LibraryChangeTokens`.
@MainActor
public final class KeepersFlow: ObservableObject {

    // MARK: - Types

    public enum Phase: Equatable {
        case onboarding
        case scanning
        case review
    }

    /// The saved decisions were not restored because the library itself
    /// changed underneath the session (add, delete, edit). A different
    /// grouping of the same library is not an external change: the user's
    /// marks are per photo and stay valid, so no warning is raised for it.
    public enum RestoreNotice: Equatable {
        /// The library itself changed since the session (add, delete, edit).
        case libraryChanged
    }

    /// A single user action that can be undone and redone with Cmd+Z /
    /// Cmd+Shift+Z. The delta snapshots only the touched keys, so the stack
    /// stays cheap even after hundreds of marks.
    private struct UndoStep {
        var kind: Kind
        var delta: ReviewDelta

        enum Kind {
            case mark(String)
            case unmark(String)
            case override(String)
            case markGroup(String)
            case unmarkGroup(String)
            case keepOnly
            case markGroupAll
            case clearGroupMarks
        }
    }

    /// Marks, overrides and reviewed/finished membership for one action's
    /// touched keys. Seen-by-study and explicitly-finished are separate.
    private struct ReviewDelta {
        var identifiers: Set<String>
        var marksBefore: [String: PlanAction]
        var marksAfter: [String: PlanAction]
        var overridesBefore: [String: Set<OverrideCode>]
        var overridesAfter: [String: Set<OverrideCode>]
        var reviewedKeys: Set<String>
        var reviewedBefore: Set<String>
        var reviewedAfter: Set<String>
        var finishedKeys: Set<String>
        var finishedBefore: Set<String>
        var finishedAfter: Set<String>
    }

    private struct UndoBefore {
        var marks: [String: PlanAction]
        var overrides: [String: Set<OverrideCode>]
        var reviewed: Set<String>
        var finished: Set<String>
    }

    // MARK: - Published state

    @Published public private(set) var phase: Phase = .onboarding
    @Published public private(set) var authorization: LibraryAccessStatus = .notDetermined
    /// True once the access check has produced an answer. The onboarding
    /// screen waits for it before painting its welcome content: a returning
    /// launch resolves to "granted" and switches to the scan a frame later,
    /// and painting the welcome screen first left its focus ring (Full
    /// Keyboard Access focuses the first button) fading out over the
    /// departing onboarding.
    @Published public private(set) var hasResolvedAccess = false
    @Published public private(set) var groups: [Group] = []
    @Published public private(set) var scanLabel: String = ""
    /// Optional second line: the estimated time left once progress exists.
    @Published public private(set) var scanDetail: String = ""
    /// Seconds left, rounded estimate from comparer progress; nil when the
    /// remaining time is not known yet.
    @Published public private(set) var estimatedSecondsRemaining: TimeInterval?
    @Published public private(set) var sensitivity: GroupingSettings.Sensitivity = .normal
    @Published public private(set) var screenshotsEnabled = false
    /// The look-alike pass: opt-in like screenshots, off by default.
    @Published public private(set) var lookalikesEnabled = false
    /// Power-user overrides on top of the sensitivity preset; empty by default.
    @Published public private(set) var groupingOverrides = GroupingOverrides()
    /// Draft slider positions for the fine-tuning overrides. Committed on
    /// drag end so one drag costs one re-cluster, not one per tick.
    @Published public var likenessOverrideDraft: Double = 0.55
    @Published public var timeReachOverrideDraft: Double = 1.0
    @Published public var burstSlackOverrideDraft: Double = 0.10
    @Published public private(set) var restoreNotice: RestoreNotice?

    /// Albums the review can be narrowed to. Empty when the library exposes
    /// no albums or no album lister was injected.
    @Published public private(set) var albums: [PhotoAlbum] = []
    /// The album the review is narrowed to; nil reviews the whole library.
    @Published public private(set) var selectedAlbumID: String?
    /// What the Why This Group inspector is showing, keyed on stable groupKey.
    @Published public private(set) var inspectedGroupKey: String?
    /// Sizes read on demand for the inspected group only; never the stream.
    @Published public private(set) var inspectedSizes: [String: Int64] = [:]
    /// Narrow the stream to high-confidence groups; never changes grouping.
    @Published public var certainOnly = false
    /// Leave Alone: user protections that hide groups and block marks.
    @Published public private(set) var protections = ReviewProtections.none
    /// Every identifier protected by the current Leave Alone rules.
    @Published public private(set) var ruleProtectedIdentifiers: Set<String> = []
    /// Narrow the stream to groups that contain a burst cluster.
    @Published public var showBurstsOnly = false

    /// The photo shown in the full-window preview; nil when preview is closed.
    /// Lives on the model — not `@State` — because this CLT cannot expand
    /// SwiftUI's State macro (no plugin dylib in the CLT).
    @Published public private(set) var previewIdentifier: String?

    /// identifier → the user's mark. Absent = kept (the UX contract: kept is
    /// the default, marks are the exception).
    @Published public private(set) var marks: [String: PlanAction] = [:]
    @Published public private(set) var overrides: [String: Set<OverrideCode>] = [:]
    /// Groups scrolled past (or finished via the button). Deliberately not
    /// `@Published`: scroll-past updates arrive many times per gesture and
    /// publishing each one re-evaluated the whole stream mid-scroll. Explicit
    /// actions notify; scroll-past memory notifies once in `flushReviewedMemory`.
    public private(set) var reviewedGroupKeys: Set<String> = []
    /// Groups finished explicitly with Finish (not merely scrolled past or
    /// fully marked). "Unfinished only" hides these; marking every photo for
    /// deletion never hides a group before commit.
    public private(set) var finishedGroupKeys: Set<String> = []

    // MARK: - Derived review caches

    /// `visibleGroups` was rebuilt (reversed, filtered, reviewed keys sunk) on
    /// every read, and the review body reads it on every published change —
    /// each mark tap paid for it across the whole library. Its inputs are a
    /// handful of revision counters bumped at the mutation sites below plus
    /// the @Published display options, so a cache hit is O(1) and a miss
    /// recomputes once.
    private var groupsRevision = 0
    private var assetsRevision = 0
    private var ruleProtectedRevision = 0
    private var appliedReviewedRevision = 0
    private var finishedRevision = 0

    private struct HiddenCacheKey: Equatable {
        let groups: Int
        let protected: Int
    }
    private var hiddenGroupsMemo: (key: HiddenCacheKey, groups: Set<String>)?
    private var reviewableGroupsMemo: (key: HiddenCacheKey, groups: [Group])?

    private struct VisibleCacheKey: Equatable {
        let hidden: HiddenCacheKey
        let appliedReviewed: Int
        let finished: Int
        let order: GroupOrderMode
        let seed: UInt64?
        let unfinishedOnly: Bool
        let burstsOnly: Bool
        let certainOnly: Bool
    }
    private var visibleGroupsMemo: (key: VisibleCacheKey, groups: [Group])?
    /// Bumped each time `visibleGroups` is recomputed from changed inputs;
    /// the view's masonry cache keys on it.
    public private(set) var visibleGroupsRevision = 0

    private var assetGroupIndex: [String: Int] = [:]
    private var assetGroupIndexRevision = -1

    private var hiddenCacheKey: HiddenCacheKey {
        HiddenCacheKey(groups: groupsRevision, protected: ruleProtectedRevision)
    }

    /// First group (in stream order) holding `identifier`, via a lazily built
    /// identifier → index table; the old linear scan ran over every group's
    /// members on every tap.
    private func groupContaining(_ identifier: String) -> Group? {
        if assetGroupIndexRevision != groupsRevision {
            var index: [String: Int] = [:]
            index.reserveCapacity(groups.reduce(0) { $0 + $1.assetIdentifiers.count })
            for (groupIndex, group) in groups.enumerated() {
                for member in group.assetIdentifiers { index[member] = groupIndex }
            }
            assetGroupIndex = index
            assetGroupIndexRevision = groupsRevision
        }
        guard let groupIndex = assetGroupIndex[identifier], groups.indices.contains(groupIndex) else {
            return nil
        }
        return groups[groupIndex]
    }

    /// True for the duration of one commit. The phase stays `.review` so the
    /// review stream stays mounted and its scroll position survives.
    @Published public private(set) var isCommitting = false
    /// One calm line for the bar after a commit; cleared by the next action.
    @Published public private(set) var commitStatus: CommitStatus?
    /// The stream's next programmatic scroll (shuffle, preview close, commit
    /// anchor restore, keyboard focus follow). The view consumes and clears it.
    @Published public private(set) var scrollRequest: ReviewScrollRequest?
    /// The seed for the current shuffled order; nil when the order is not
    /// shuffled. Never persisted — relaunch or rescan returns to newest-first.
    @Published public private(set) var shuffleSeed: UInt64?
    /// Display order of the review stream: newest, oldest, largest groups,
    /// or shuffled. Not persisted; resets to newest-first on rescan/relaunch.
    @Published public private(set) var groupOrder: GroupOrderMode = .newest
    /// The protected photo awaiting its second deliberate confirmation; the
    /// tile shows "Allow deletion" while this matches.
    @Published public private(set) var pendingUnlockIdentifier: String?
    /// Photos changed while the review is open (external change observer).
    @Published public private(set) var externalLibraryChangeDetected = false
    /// Spoken-feedback message for the latest action; the app posts each new
    /// id to `NSAccessibility`.
    @Published public private(set) var announcement: Announcement?
    /// Help > Keyboard Shortcuts sheet, driven from the menu.
    @Published public var shortcutsPresented = false
    /// App Settings / review bar Parameters window.
    @Published public var parametersPresented = false
    /// Help > How Keepers Works sheet (replays the onboarding explainer).
    @Published public var helpPresented = false

    /// True while the opt-in time-free passes (screenshots / look-alikes) run
    /// after the time-clustered groups have already been published. The review
    /// stream stays interactive; commit waits until the passes settle because
    /// they can still add groups. Stop / Esc cancels them.
    @Published public private(set) var passesPending = false

    /// The library chosen in File > Open Library… while Photos is switching.
    @Published public private(set) var openingLibraryName: String?
    /// A calm, honest reason the chosen library could not be opened.
    @Published public var libraryOpenError: String?
    /// The move history (DeletionLog.json, newest first), loaded on demand for
    /// the in-app history sheet.
    @Published public private(set) var historyEntries: [DeletionLogEntry] = []
    @Published public var historyPresented = false
    /// Running totals across the deletion log, shown by the progress sheet.
    @Published public private(set) var stats: DeletionStats = .empty
    @Published public var statsPresented = false
    /// Rough "keep one photo per group" space estimate for the progress sheet.
    @Published public private(set) var potentialSavings: PotentialSavings = .empty
    /// Before You Move: read-only summary of the plan on screen.
    @Published public var planSummaryPresented = false
    @Published public private(set) var markedBytes: Int64 = 0
    @Published public private(set) var markedSizedPhotos = 0
    @Published public private(set) var isEstimatingSavings = false

    /// Bumped at stable ordering moments so the view can animate group moves
    /// (sinking reviewed cards, shuffle, pass merge).
    @Published public private(set) var orderRevision = 0

    // MARK: - Keyboard focus (Space marks, arrows move)

    /// Where the keyboard flow points. Groups in display order; index within
    /// the group. `nil` position = no focus yet.
    @Published public private(set) var focusedGroupKey: String?
    @Published public private(set) var focusedIdentifier: String?

    /// Groups with nothing left unmarked are collapsed when this is on.
    /// View-state only; never persisted, never touches the plan.
    @Published public var showOnlyUnfinished = false

    /// True when there is a saved session on disk (drives the "forget saved
    /// decisions" menu item). Maintained where the file's existence changes:
    /// restore notices it, `persist` (re)creates it, forgetting removes it.
    @Published public private(set) var hasSavedSession = false

    /// The size of the review stream's tiles, in points. View state, not
    /// analysis state: it never touches grouping, the plan, or the session —
    /// the app layer persists it in UserDefaults.
    @Published public var tilePointSize: Double = 132

    /// Trackpad pinch over the stream scales the tiles along the same ladder
    /// as View > Bigger/Smaller. `magnification` is the gesture's cumulative
    /// factor since the pinch began; returns true when the snapped size moved.
    public func pinchTileSize(magnification: Double) -> Bool {
        guard phase == .review, !isCommitting else { return false }
        if tilePinchStart == nil { tilePinchStart = tilePointSize }
        let start = tilePinchStart ?? tilePointSize
        let low = TileZoom.steps.first ?? 96
        let high = TileZoom.steps.last ?? 264
        let raw = min(high, max(low, start * magnification))
        let snapped = TileZoom.snapped(raw)
        guard snapped != tilePointSize else { return false }
        tilePointSize = snapped
        return true
    }

    public func endTilePinch() {
        tilePinchStart = nil
    }

    /// The sensitivity slider's live drag position, committed to
    /// `sensitivity` only when the drag ends. Each stop costs a re-cluster, so
    /// applying per tick would queue a scan for every pixel of the drag.
    @Published public var sensitivityDragIndex: Double =
        Double(GroupingSettings.Sensitivity.normal.sliderIndex)

    /// Commit the slider's dragged position. Called on drag end.
    public func commitSensitivityDrag() async {
        guard !isCommitting else { return }
        let stop = GroupingSettings.Sensitivity
            .atSliderIndex(Int(sensitivityDragIndex.rounded()))
        sensitivityDragIndex = Double(stop.sliderIndex)
        await changeSensitivity(to: stop)
    }

    /// True while a settings-triggered re-cluster is running with the review
    /// still on screen. Interaction stays possible but *mutation* is paused:
    /// marks are about to be reset by the restore pass, and a tap racing
    /// that reset could attach to a membership that is changing under it.
    /// The private setter is deliberate; the test target reaches it through
    /// `@testable`-visible `setReclusterPendingForTests`.
    @Published public internal(set) var reclusterPending = false

    /// Test seam for the pending window, which only `scan(silent:)` opens.
    func setReclusterPendingForTests(_ pending: Bool) {
        reclusterPending = pending
    }

    /// The "forget saved decisions" alert lives on the model because `@State`
    /// does not compile in an `App` struct with this CLT.
    @Published public var forgetConfirmationPresented = false

    /// Set by "Close Library": `OnboardingView.task` re-runs
    /// `resumeIfPossible()` whenever its view appears, and access is still
    /// granted, so without this flag closing the library would instantly
    /// reopen it.
    @Published public private(set) var resumeSuppressed = false

    /// One calm line when a scan fails. Set only on failure; the onboarding
    /// view renders it under the button.
    @Published public private(set) var scanFailureMessage: String?

    // MARK: - Dependencies
    private let access: LibraryAccess
    private let tokens: LibraryChangeTokens
    private let loader: LibraryLoader
    private let store: SessionStore
    private let cache: GroupingCacheStore?
    private let changeObserver: LibraryChangeObserving?
    private var isObservingLibrary = false
    private var preferredFocusedIdentifier: String?
    /// Observer echoes from our own commit can arrive in more than one wave —
    /// and a trailing Photos transaction can land after the first token
    /// refresh. Callbacks inside this window are swallowed (and the token
    /// re-read) so a self-made change never surfaces as "Your library
    /// changed". Cleared once the window has passed.
    /// Internal test seam alongside `ownChangeSuppressionSeconds`; clear it
    /// to simulate the grace window having elapsed.
    var ownChangeGraceUntil: Date?
    /// Seconds after an own commit during which observer callbacks are
    /// treated as echoes of that commit. Internal test seam: 0 disables it.
    var ownChangeSuppressionSeconds: TimeInterval = 3.0
    /// Internal test seam so remaining-time estimates are deterministic
    /// without sleeping in tests.
    var progressNow: () -> Date = { Date() }
    private var progressBatchStartedAt: Date?
    private var progressBatchTotal = 0
    private var progressBatchCompleted = 0
    private var progressBatchActive = false
    private let committerFactory: (LibraryLoader, String) -> Committer
    private let ruleCalendar: Calendar
    private let libraryOpener: ExternalLibraryOpening
    private let historyLog: DeletionLog
    /// Size seam for the progress sheet's potential-savings estimate. Read-only
    /// like every other library interaction; nil keeps the card at "—".
    private let estimateSizeProvider: AssetSizeProviding?
    /// Album scoping seam; nil means the album picker never appears.
    private let albumLister: AlbumListing?
    /// The order a fresh scan lands in. Starts as the persisted preference and
    /// follows any settled choice so a Close Library / rescan keeps it.
    private var preferredGroupOrder: GroupOrderMode
    /// Suppresses the stale-session banner for the scan right after an
    /// explicit File > Open Library… switch: a different library is not "your
    /// library changed" mid-review, it is the library you asked for.
    private var suppressStaleNoticeOnce = false
    /// True between a staged scan's first publish and its pass merge; the
    /// saved session is restored once the final membership is known.
    private var deferSessionRestore = false
    /// The similarity seam. Always part of a scan: without it "similar" is
    /// never measured and the sensitivity modes degrade to pure time windows
    /// (the defect the acceptance pass fixed). Core cannot construct the
    /// Vision-backed comparer, so the app injects it; tests substitute a table.
    private let comparer: ImageComparer
    /// The pair prefilter behind the opt-in look-alike pass. Nil means the
    /// pass compares every pair — correct for tests and small libraries;
    /// the app injects the hash prefilter that makes library scale affordable.
    private let prefilter: PairPrefilter?

    public private(set) var assetsByIdentifier: [String: AssetSnapshot] = [:]

    private var loadedAssets: [AssetSnapshot]?
    private var loadedAssetsToken: String?

    private var undoStack: [UndoStep] = []
    private var redoStack: [UndoStep] = []
    /// The plan is rebuilt on every mutation, not on every read: tiles ask
    /// "will this mark survive the plan?" per photo, so a per-read rebuild
    /// would be O(photos × groups).
    private var planCache: DeletionPlan?
    private var announcementCounter = 0
    private var scanCancellation: ScanCancellation?
    private var scanGeneration = 0

    /// The reviewed keys the current order has sunk. Snapshotted at stable
    /// moments only (scan, shuffle, next-unfinished jump), never mid-scroll —
    /// cards must not jump under the reader.
    private var appliedReviewedKeys: Set<String> = []
    /// The top visible card while the stream is scrolled off the top; nil at
    /// the document top. Reported by the view's geometry pass.
    private var scrollAnchorKey: String?
    /// Cards substantially on screen at the last geometry report. Dwell only
    /// accumulates while nothing moves (each report clears the clocks), so a
    /// fast scroll never counts as studying a group.
    private var dwellEligible: Set<String> = []
    private var dwellSeconds: [String: Double] = [:]
    /// Minimum time a group must rest substantially on screen (app active,
    /// no scroll, no preview/inspector open) to count as already seen.
    public static let studiedDwellSeconds: Double = 2.0
    /// Durable already-seen memory keyed by canonical member signature.
    private var seenSnapshots: [String: SeenGroupSnapshot] = [:]
    private var scrollRequestCounter = 0
    /// Scroll-past memory is written on a short debounce; a fast scroll must
    /// not do one atomic session write per card.
    private var reviewedMemoryDirty = false
    private var reviewedMemoryTask: Task<Void, Never>?
    private var reviewedFlushDeadline: TimeInterval = 0
    private var tilePinchStart: Double?

    /// Bump when the grouping algorithm or engine changes so persisted
    /// grouping results are discarded.
    public static let groupingEngineVersion = "2026-12-25.1"

    public init(
        access: LibraryAccess,
        tokens: LibraryChangeTokens,
        loader: LibraryLoader,
        store: SessionStore = .defaultStore(),
        comparer: ImageComparer = NoImageComparer(),
        prefilter: PairPrefilter? = nil,
        preferredSensitivity: GroupingSettings.Sensitivity = .normal,
        preferredScreenshots: Bool = false,
        preferredLookalikes: Bool = false,
        preferredGroupingOverrides: GroupingOverrides = GroupingOverrides(),
        preferredOnlyUnfinished: Bool = false,
        preferredCertainOnly: Bool = false,
        preferredProtections: ReviewProtections = .none,
        preferredFocusedIdentifier: String? = nil,
        cache: GroupingCacheStore? = nil,
        changeObserver: LibraryChangeObserving? = nil,
        libraryOpener: ExternalLibraryOpening = UnavailableLibraryOpener(),
        historyLog: DeletionLog? = nil,
        albumLister: AlbumListing? = nil,
        preferredAlbumID: String? = nil,
        preferredGroupOrder: GroupOrderMode = .newest,
        preferredBurstsOnly: Bool = false,
        estimateSizeProvider: AssetSizeProviding? = nil,
        ruleCalendar: Calendar = .current,
        committerFactory: @escaping (LibraryLoader, String) -> Committer = {
            Committer(loader: $0, log: DeletionLog.defaultLog(), sensitivity: $1)
        }
    ) {
        self.access = access
        self.tokens = tokens
        self.loader = loader
        self.store = store
        self.cache = cache
        self.changeObserver = changeObserver
        self.comparer = comparer
        self.prefilter = prefilter
        self.libraryOpener = libraryOpener
        self.albumLister = albumLister
        self.preferredGroupOrder = preferredGroupOrder
        self.estimateSizeProvider = estimateSizeProvider
        self.historyLog = historyLog ?? DeletionLog(
            fileURL: store.fileURL.deletingLastPathComponent()
                .appendingPathComponent("DeletionLog.json")
        )
        self.sensitivity = preferredSensitivity
        self.sensitivityDragIndex = Double(preferredSensitivity.sliderIndex)
        self.screenshotsEnabled = preferredScreenshots
        self.lookalikesEnabled = preferredLookalikes
        self.groupingOverrides = preferredGroupingOverrides
        self.showOnlyUnfinished = preferredOnlyUnfinished
        self.certainOnly = preferredCertainOnly
        self.protections = preferredProtections
        self.ruleCalendar = ruleCalendar
        self.showBurstsOnly = preferredBurstsOnly
        self.selectedAlbumID = preferredAlbumID
        self.groupOrder = preferredGroupOrder
        self.preferredFocusedIdentifier = preferredFocusedIdentifier
        self.stats = DeletionStats(entries: self.historyLog.recentEntries())
        self.committerFactory = committerFactory
        syncOverrideDrafts()
        // Deliberately no Photos observer here: registering with
        // PHPhotoLibrary is the first Photos API touch that can make macOS
        // show the permission prompt. Observation starts only once access was
        // granted through the user's explicit "Open my photo library" click
        // (or on a returning launch that was already authorized).
    }

    deinit {
        changeObserver?.stopObserving()
    }

    private func invalidatePlan() {
        planCache = nil
    }

    // MARK: - Settings (one derived place)

    private var currentSettings: GroupingSettings {
        var settings = groupingOverrides.applying(to: sensitivity.settings)
        settings.clusterScreenshots = screenshotsEnabled
        settings.clusterLookalikes = lookalikesEnabled
        return settings
    }

    /// The settings a scan would use right now (preset + enabled overrides).
    public var effectiveGroupingSettings: GroupingSettings { currentSettings }

    /// True while any grouping/review parameter differs from its default.
    public var hasCustomParameters: Bool {
        sensitivity != .normal || screenshotsEnabled || lookalikesEnabled
            || !groupingOverrides.isEmpty || selectedAlbumID != nil
            || showOnlyUnfinished || showBurstsOnly || certainOnly || protections.isActive
            || groupOrder != .newest
    }

    private func syncOverrideDrafts() {
        let base = sensitivity.settings
        likenessOverrideDraft = Double(groupingOverrides.likenessDistance
                                       ?? base.featurePrintMaxDistance)
        timeReachOverrideDraft = groupingOverrides.timeReach ?? 1.0
        burstSlackOverrideDraft = Double(groupingOverrides.burstSlack
                                         ?? base.rapidBurstLikenessMargin)
    }

    private func regroupAfterParameterChange() async {
        guard authorization == .granted, phase == .review else { return }
        await scan(silent: true)
    }

    /// Replace the power-user overrides and re-cluster a review already on
    /// screen. The app persists `groupingOverrides` alongside the other UI
    /// preferences; the session fingerprint naturally picks up the result.
    public func setGroupingOverrides(_ overrides: GroupingOverrides) async {
        guard !isCommitting, !reclusterPending, !passesPending else { return }
        guard overrides != groupingOverrides else { return }
        groupingOverrides = overrides
        syncOverrideDrafts()
        await regroupAfterParameterChange()
    }

    public func toggleLikenessOverride(_ enabled: Bool) async {
        var next = groupingOverrides
        next.likenessDistance = enabled ? Float(likenessOverrideDraft) : nil
        await setGroupingOverrides(next)
    }

    public func commitLikenessOverrideDrag() async {
        guard groupingOverrides.likenessDistance != nil else { return }
        var next = groupingOverrides
        next.likenessDistance = Float(likenessOverrideDraft)
        await setGroupingOverrides(next)
    }

    public func toggleTimeReachOverride(_ enabled: Bool) async {
        var next = groupingOverrides
        next.timeReach = enabled ? timeReachOverrideDraft : nil
        await setGroupingOverrides(next)
    }

    public func commitTimeReachOverrideDrag() async {
        guard groupingOverrides.timeReach != nil else { return }
        var next = groupingOverrides
        next.timeReach = timeReachOverrideDraft
        await setGroupingOverrides(next)
    }

    public func toggleBurstSlackOverride(_ enabled: Bool) async {
        var next = groupingOverrides
        next.burstSlack = enabled ? Float(burstSlackOverrideDraft) : nil
        await setGroupingOverrides(next)
    }

    public func commitBurstSlackOverrideDrag() async {
        guard groupingOverrides.burstSlack != nil else { return }
        var next = groupingOverrides
        next.burstSlack = Float(burstSlackOverrideDraft)
        await setGroupingOverrides(next)
    }

    /// Reset grouping, pass, review-filter and order parameters to defaults.
    /// One re-cluster follows if anything visible changed; nothing else is
    /// touched (marks stay as they are until the scan's own safe restore).
    public func resetParameters() async {
        guard !isCommitting, !reclusterPending, !passesPending else { return }
        var needsRegroup = sensitivity != .normal || screenshotsEnabled
            || lookalikesEnabled || !groupingOverrides.isEmpty
        let hadProtections = protections.isActive
        sensitivity = .normal
        sensitivityDragIndex = Double(GroupingSettings.Sensitivity.normal.sliderIndex)
        screenshotsEnabled = false
        lookalikesEnabled = false
        groupingOverrides = GroupingOverrides()
        syncOverrideDrafts()
        showOnlyUnfinished = false
        showBurstsOnly = false
        certainOnly = false
        if selectedAlbumID != nil {
            selectedAlbumID = nil
            needsRegroup = true
        }
        if hadProtections {
            await setProtections(.none)
        }
        if phase == .review, !groups.isEmpty {
            if groupOrder != .newest { setGroupOrder(.newest) }
        } else {
            groupOrder = .newest
            preferredGroupOrder = .newest
            shuffleSeed = nil
        }
        guard needsRegroup else { return }
        await regroupAfterParameterChange()
    }

    // MARK: - Authorization

    public func requestAccess() async {
        authorization = await access.requestAccess()
        hasResolvedAccess = true
    }

    /// Onboarding's single action: request access, and scan immediately when
    /// it is granted (the intent doc: "the button itself is the action").
    public func requestAccessThenScan() async {
        await requestAccess()
        if authorization == .granted {
            beginObservingLibraryIfNeeded()
            await scan()
        }
    }

    /// A returning launch: if access is already granted, go straight to the
    /// scan — the onboarding button is for the first ask, not a ritual.
    /// Skipped after an explicit Close Library (see `resumeSuppressed`).
    public func resumeIfPossible() async {
        guard phase == .onboarding, !resumeSuppressed else { return }
        authorization = await access.currentStatus()
        hasResolvedAccess = true
        if authorization == .granted {
            beginObservingLibraryIfNeeded()
            await scan()
        }
    }

    /// Register the Photos change observer only after access is granted.
    /// Doing this at init made macOS raise the photo-library permission prompt
    /// on launch, before the onboarding button was clicked.
    private func beginObservingLibraryIfNeeded() {
        guard !isObservingLibrary, authorization == .granted,
              let changeObserver else { return }
        isObservingLibrary = true
        changeObserver.startObserving { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleLibraryChangeNotification()
            }
        }
    }

    // MARK: - Scan

    /// Load the library, group it, and restore any decisions that still match.
    ///
    /// Order: enumerate → cluster (membership) → review. Membership never
    /// depends on similarity, so the sensitivity picker only changes how
    /// *strictly* time-far-walking groups are formed — never the safety rules.
    ///
    /// Feature-print measurement is deliberately not part of the scan: nothing
    /// user-facing consumes it (the UX contract allows no confidence surface),
    /// and deriving one print per grouped photo was the dominant scan cost on
    /// large libraries. The comparer still runs for the opt-in screenshot
    /// pass, whose clustering needs it, and for calibration tooling.
    ///
    /// Switching modes is cheap by design: the loaded library is reused while
    /// PhotoKit reports it unchanged — a re-pick costs a re-cluster, not a
    /// full rescan.
    ///
    /// `silent` keeps the review on screen while the re-cluster runs: a
    /// settings change is a sub-second regroup of a library already loaded,
    /// and yanking the whole screen away for it reads as a full rescan it
    /// isn't. A non-silent scan (open, refresh, resume) still owns the screen.
    private struct ScanAnchor {
        let key: String?
        let index: Int?
        let order: [String]
    }

    public func scan(silent: Bool = false, useCache: Bool = true) async {
        guard authorization == .granted, !isCommitting else { return }
        beginObservingLibraryIfNeeded()
        clearCommitStatus()
        flushReviewedMemory()
        // Any scan supersedes a previous one's pending passes (the generation
        // guard drops its late result).
        passesPending = false
        deferSessionRestore = false
        let oldOrder = visibleGroups.map(\.groupKey)
        let anchorKey = scrollAnchorKey
        let anchor = ScanAnchor(
            key: anchorKey,
            index: anchorKey.flatMap { oldOrder.firstIndex(of: $0) },
            order: oldOrder
        )
        let reviewOnScreen = phase == .review
        if reviewOnScreen {
            // Keep the previous groups on screen while the work runs: marks
            // are frozen (the restore pass will rebuild them) but the stream
            // stays scrollable, and the Stop control / Esc can cancel.
            reclusterPending = true
            scanLabel = localized("Updating your matches")
            scanDetail = ""
            estimatedSecondsRemaining = 0
        } else if !silent {
            phase = .scanning
            scanLabel = localized("Preparing your library")
            scanDetail = ""
            estimatedSecondsRemaining = nil
        }
        // A scan can fire while preview is open (menu-triggered); the
        // memberships it is about to rebuild must not stay on screen.
        closePreview()
        closeInspector()
        pendingUnlockIdentifier = nil
        invalidatePlan()

        scanGeneration += 1
        let generation = scanGeneration
        let cancellation = ScanCancellation()
        scanCancellation = cancellation
        installProgressHandler(generation: generation)
        defer {
            if scanCancellation === cancellation { scanCancellation = nil }
        }

        do {
            let settings = currentSettings
            // Silent scans are parameter changes over a library already listed:
            // re-enumerating every album (and counting its assets) is a
            // PhotoKit round trip per album that the picker does not need.
            if let albumLister, !silent || albums.isEmpty {
                albums = await albumLister.albums()
                if let selected = selectedAlbumID,
                   !albums.contains(where: { $0.id == selected }) {
                    selectedAlbumID = nil
                }
            }
            // A grouping cache is a fast path when the library cannot have
            // changed the analysis: same engine, settings and album, and the
            // persistent history since the cached token holds no asset
            // insert/delete and no grouping-field update. Photos' own
            // bookkeeping rows advance the change token every few seconds on
            // a synced library; they classify as non-asset churn here instead
            // of forcing a full rescan on every launch.
            if useCache, generation == scanGeneration, let cache,
               let entry = await Self.loadCache(cache, settings: settings,
                                                albumID: selectedAlbumID),
               let validation = await Self.validateCacheEntry(entry, tokens: tokens,
                                                              loader: loader) {
                let validated = validation.entry
                if validation.refreshed { Self.writeCache(validated, to: cache) }
                let ruleProtected = await computeRuleProtectedIdentifiers(assets: validated.assets)
                applyScanResult(assets: validated.assets, result: validated.result,
                                anchor: anchor,
                                reviewOnScreen: reviewOnScreen, silent: silent,
                                token: validated.libraryChangeToken,
                                ruleProtected: ruleProtected)
                revalidateCacheInBackground(entry: validated,
                                            generation: generation)
                return
            }

            // Reuse the loaded library when the library still reports itself
            // unchanged since the load. A new photo anywhere forces a genuine
            // re-enumeration.
            let token = tokens.captureToken()
            if loadedAssets == nil || token != loadedAssetsToken {
                let loaded = try await loader.loadAll()
                loadedAssets = loaded
                loadedAssetsToken = token
            }
            guard let libraryAssets = loadedAssets else { return }
            let assets = await scopedAssets(libraryAssets)
            guard generation == scanGeneration else { return }
            let ruleProtected = await computeRuleProtectedIdentifiers(assets: assets)
            guard generation == scanGeneration else { return }
            if !silent {
                scanLabel = localized("Finding similar photos")
                scanDetail = ""
                estimatedSecondsRemaining = nil
            }

            let effectiveComparer = comparer
            let effectivePrefilter = prefilter
            // Loading the print cache parses FeaturePrints.plist (tens of MB on
            // a large library); keep it off the main actor so the scan does not
            // hitch before the first groups paint.
            let cacheToken = loadedAssetsToken
            await Task.detached(priority: .userInitiated) {
                effectiveComparer.prepareForLibrary(changeToken: cacheToken)
                effectivePrefilter?.prepareForLibrary(changeToken: cacheToken)
            }.value
            guard generation == scanGeneration else { return }

            // First screen: the time-clustered groups publish as soon as the
            // sub-second pass finishes, then the opt-in screenshot/look-alike
            // passes run over the leftovers with the review already on screen.
            // A rescan over an open review keeps its previous groups until the
            // whole result is ready (the old groups stay reviewable, and the
            // restore/undo semantics don't get a half-rebuilt queue).
            if !reviewOnScreen {
                let timeResult = await Task.detached(priority: .userInitiated) {
                    groupAssetsTimePasses(assets, settings: settings,
                                          measureSimilarity: false,
                                          isCancelled: { cancellation.isCancelled })
                }.value
                guard generation == scanGeneration else { return }
                if cancellation.isCancelled {
                    reclusterPending = false
                    passesPending = false
                    clearProgress()
                    return
                }
                // The content pass runs whenever a real comparer can measure:
                // likeness reshapes the time candidates, so the first-paint
                // queue is not final yet.
                let wantsContentPass = effectiveComparer.canCompare
                    && timeResult.groups.contains {
                        ($0.kind == .tight || $0.kind == .loose) && $0.size >= 2
                    }
                let hasPasses = wantsContentPass
                    || settings.clusterScreenshots || settings.clusterLookalikes
                applyScanResult(assets: assets, result: timeResult,
                                anchor: anchor, reviewOnScreen: false, silent: silent,
                                token: loadedAssetsToken,
                                deferRestore: hasPasses,
                                ruleProtected: ruleProtected)
                if !hasPasses {
                    saveGroupingCache(assets: assets, result: timeResult, settings: settings)
                    return
                }

                passesPending = true
                scanLabel = localized("Measuring your photos")
                scanDetail = ""
                estimatedSecondsRemaining = nil
                progressBatchActive = false
                progressBatchTotal = 0
                progressBatchCompleted = 0
                progressBatchStartedAt = nil
                let merged = await Task.detached(priority: .userInitiated) {
                    groupAssetsAddTimeFreePasses(
                        timeResult, assets: assets, settings: settings,
                        comparer: effectiveComparer, prefilter: effectivePrefilter,
                        isCancelled: { cancellation.isCancelled })
                }.value
                guard generation == scanGeneration else { return }
                if cancellation.isCancelled {
                    passesPending = false
                    reclusterPending = false
                    clearProgress()
                    return
                }
                finishPasses(merged, assets: assets, settings: settings)
                return
            }

            // Off the main actor: clustering is background work, and a
            // main-thread comparer call gets nil = uncomparable by the
            // comparer's own guard. measureSimilarity: false keeps the wait
            // proportional to enumeration + clustering, not to the number of
            // grouped photos.
            let finalResult = await Task.detached(priority: .userInitiated) {
                groupAssets(assets, settings: settings, comparer: effectiveComparer,
                            prefilter: effectivePrefilter,
                            measureSimilarity: false,
                            isCancelled: { cancellation.isCancelled })
            }.value

            guard generation == scanGeneration else { return }
            if cancellation.isCancelled {
                reclusterPending = false
                passesPending = false
                clearProgress()
                return
            }

            applyScanResult(assets: assets, result: finalResult,
                            anchor: anchor, reviewOnScreen: reviewOnScreen,
                            silent: silent, token: loadedAssetsToken,
                            ruleProtected: ruleProtected)
            saveGroupingCache(assets: assets, result: finalResult, settings: settings)
        } catch {
            guard generation == scanGeneration, !cancellation.isCancelled else { return }
            // A failed scan is a quiet, honest stop: no partial groups, no
            // silent retry. The onboarding screen says one calm line. A silent
            // scan that fails mid-flight falls back to that same honest stop.
            groups = []
            groupsRevision &+= 1
            loadedAssets = nil
            loadedAssetsToken = nil
            undoStack = []
            redoStack = []
            groupOrder = .newest
            shuffleSeed = nil
            pendingUnlockIdentifier = nil
            externalLibraryChangeDetected = false
            dwellEligible = []
            dwellSeconds.removeAll(keepingCapacity: true)
            seenSnapshots = [:]
            scrollAnchorKey = nil
            appliedReviewedKeys = []
            appliedReviewedRevision &+= 1
            reclusterPending = false
            passesPending = false
            deferSessionRestore = false
            clearProgress()
            scanFailureMessage = localized("Could not read your photo library.")
            phase = .onboarding
        }
    }

    /// The staged scan's second act: the time-free passes added groups while
    /// the user may already have reviewed and marked time groups. Restore the
    /// saved session against the *final* membership, then re-apply whatever
    /// the user decided during the pass window on top (their fresh decisions
    /// win), persist under the final fingerprint, and cache the full result.
    private func finishPasses(_ result: GroupingResult, assets: [AssetSnapshot],
                              settings: GroupingSettings) {
        let previousGroupCount = groups.count
        let previousGroupKeys = Set(groups.map(\.groupKey))
        let pendingMarks = marks
        let pendingOverrides = overrides
        let pendingReviewed = reviewedGroupKeys
        let pendingFinished = finishedGroupKeys
        groups = result.groups
        groupsRevision &+= 1
        clearProgress()
        passesPending = false
        reclusterPending = false
        deferSessionRestore = false

        let hiddenIDs = hiddenAssetIdentifiers(in: result.groups,
                                               protected: ruleProtectedIdentifiers)
        let hiddenKeys = hiddenGroupKeys(in: result.groups,
                                         protected: ruleProtectedIdentifiers)
        restoreSessionIfFresh(result: result,
                              assetIdentifiers: Array(assetsByIdentifier.keys),
                              hiddenIdentifiers: hiddenIDs,
                              hiddenGroupKeys: hiddenKeys)
        consumeStaleNoticeSuppression()
        for (identifier, action) in pendingMarks where !hiddenIDs.contains(identifier) {
            marks[identifier] = action
            if let codes = pendingOverrides[identifier] { overrides[identifier] = codes }
        }
        reviewedGroupKeys.formUnion(pendingReviewed.subtracting(hiddenKeys))
        finishedGroupKeys.formUnion(pendingFinished.subtracting(hiddenKeys))
        finishedRevision &+= 1
        if let focused = focusedIdentifier,
           !groups.contains(where: { $0.assetIdentifiers.contains(focused) }) {
            clearFocus()
        }
        invalidatePlan()
        applyOrderSnapshot(animate: false)
        persist()
        saveGroupingCache(assets: assets, result: result, settings: settings)
        if result.groups.count != previousGroupCount
            || result.groups.contains(where: { !previousGroupKeys.contains($0.groupKey) }) {
            announce("Groups updated")
        }
    }

    // MARK: - Scan progress and remaining-time text

    /// Install the comparer's batch-progress callback for this scan run.
    /// Events from an older scan are dropped by the generation guard.
    private func installProgressHandler(generation: Int) {
        let handler: @Sendable (ComparerProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                self?.handleComparerProgress(progress, generation: generation)
            }
        }
        comparer.setProgressHandler(handler)
        prefilter?.setProgressHandler(handler)
    }

    /// Turn a batch-progress tick into the calm status pair: what is
    /// happening, the estimated time left, and that the user can leave the
    /// window open and come back when it is ready. The estimate is linear
    /// from the batch's own elapsed time (the first ~0.25 s stays
    /// indeterminate so one fast tick cannot produce a wild number).
    private func handleComparerProgress(_ progress: ComparerProgress, generation: Int) {
        guard generation == scanGeneration, progress.total > 0,
              !isCommitting, phase == .review || phase == .scanning else { return }
        let now = progressNow()
        if progress.completed == 0 || !progressBatchActive
            || progress.total != progressBatchTotal {
            progressBatchActive = true
            progressBatchTotal = progress.total
            progressBatchCompleted = 0
            progressBatchStartedAt = now
        } else if progress.completed <= progressBatchCompleted {
            return
        }
        progressBatchCompleted = min(progress.completed, progress.total)
        let total = progressBatchTotal
        if progressBatchCompleted >= total {
            let updating = localized("Updating your matches")
            // Each @Published write re-renders the mounted review stream.
            // Progress can tick at 10 Hz; publishing values that did not
            // change pins the main thread — where PhotoKit also delivers its
            // image callbacks — and makes the scan itself crawl.
            if scanLabel != updating || !scanDetail.isEmpty
                || estimatedSecondsRemaining != 0 {
                scanLabel = updating
                scanDetail = ""
                estimatedSecondsRemaining = 0
            }
            return
        }
        let measuring = localized("Measuring your photos")
        let elapsed = now.timeIntervalSince(progressBatchStartedAt ?? now)
        guard progressBatchCompleted > 0, elapsed >= 0.25 else {
            if scanLabel != measuring || !scanDetail.isEmpty
                || estimatedSecondsRemaining != nil {
                scanLabel = measuring
                scanDetail = ""
                estimatedSecondsRemaining = nil
            }
            return
        }
        let eta = elapsed * Double(total - progressBatchCompleted)
            / Double(progressBatchCompleted)
        let phrase = remainingTimePhrase(seconds: eta)
        // The displayed phrase moves in coarse buckets (5 s, minutes); only
        // publish when it actually changes.
        guard scanLabel != measuring || scanDetail != phrase else { return }
        scanLabel = measuring
        scanDetail = phrase
        estimatedSecondsRemaining = eta
    }

    /// Coarsely rounded remaining-time phrase so the line moves a handful of
    /// times, never every tick.
    private func remainingTimePhrase(seconds: TimeInterval) -> String {
        let rounded = max(1, Int(seconds.rounded()))
        if rounded < 10 { return localized("A few seconds left") }
        if rounded < 60 {
            let bucket = max(10, Int((Double(rounded) / 5).rounded()) * 5)
            return localized("About %d seconds left", bucket)
        }
        if rounded < 120 { return localized("About 1 minute left") }
        let minutes = max(2, Int((Double(rounded) / 60).rounded()))
        return localized("About %d minutes left", minutes)
    }

    private func clearProgress() {
        scanLabel = ""
        scanDetail = ""
        estimatedSecondsRemaining = nil
        progressBatchStartedAt = nil
        progressBatchTotal = 0
        progressBatchCompleted = 0
        progressBatchActive = false
    }

    private func consumeStaleNoticeSuppression() {
        guard suppressStaleNoticeOnce else { return }
        suppressStaleNoticeOnce = false
        restoreNotice = nil
    }

    private func applyScanResult(assets: [AssetSnapshot], result: GroupingResult,
                                 anchor: ScanAnchor, reviewOnScreen: Bool, silent: Bool,
                                 token: String?, deferRestore: Bool = false,
                                 ruleProtected: Set<String> = []) {
        // Never cache the scoped snapshot as the loaded library: the full
        // enumeration lives in `loadedAssets`, and scoping happens per scan.
        assetsByIdentifier = Dictionary(uniqueKeysWithValues:
            assets.map { ($0.localIdentifier, $0) })
        assetsRevision &+= 1
        groups = result.groups
        groupsRevision &+= 1
        ruleProtectedIdentifiers = ruleProtected
        ruleProtectedRevision &+= 1
        clearProgress()
        if let token { loadedAssetsToken = token }

        if deferRestore {
            // The final membership is still being computed by the time-free
            // passes; don't judge saved decisions against the partial queue.
            marks = [:]
            overrides = [:]
            reviewedGroupKeys = []
            finishedGroupKeys = []
            finishedRevision &+= 1
            restoreNotice = nil
            hasSavedSession = FileManager.default.fileExists(atPath: store.fileURL.path)
            sensitivityDragIndex = Double(sensitivity.sliderIndex)
        } else {
            let hiddenIDs = hiddenAssetIdentifiers(in: result.groups,
                                                   protected: ruleProtectedIdentifiers)
            let hiddenKeys = hiddenGroupKeys(in: result.groups,
                                             protected: ruleProtectedIdentifiers)
            restoreSessionIfFresh(result: result,
                                  assetIdentifiers: Array(assetsByIdentifier.keys),
                                  hiddenIdentifiers: hiddenIDs,
                                  hiddenGroupKeys: hiddenKeys)
            consumeStaleNoticeSuppression()
        }
        undoStack = []
        redoStack = []
        // A rescan returns to the preferred order (Newest unless the user
        // settled on another one); reviewed memory sinks again because this
        // is a stable ordering moment.
        groupOrder = preferredGroupOrder
        shuffleSeed = nil
        pendingUnlockIdentifier = nil
        dwellEligible = []
        dwellSeconds.removeAll(keepingCapacity: true)
        scrollAnchorKey = nil
        externalLibraryChangeDetected = false
        // A rescan can drop the focused photo (content resolution split its
        // group, or the photo left the scope): the focus cursor and its ring
        // must not outlive the element they point at.
        if let focused = focusedIdentifier,
           !groups.contains(where: { $0.assetIdentifiers.contains(focused) }) {
            clearFocus()
        }
        applyOrderSnapshot(animate: false)
        if let preferred = preferredFocusedIdentifier {
            preferredFocusedIdentifier = nil
            if let group = visibleGroups.first(where: { $0.assetIdentifiers.contains(preferred) }) {
                focusedGroupKey = group.groupKey
                focusedIdentifier = preferred
                requestScroll(to: .item(preferred))
            }
        } else if reviewOnScreen,
                  let target = restoreScrollAnchor(anchor.key, anchorIndex: anchor.index,
                                                   oldOrder: anchor.order) {
            requestScroll(to: target)
        }
        if !silent { phase = .review }
        reclusterPending = false
        if reviewOnScreen && !silent { announce("Groups updated") }
        // Keep the saved session pointing at exactly what is on screen: a scan
        // that did not touch any mark (settings change, cache relaunch) used
        // to leave the old fingerprint and change token behind, so every
        // relaunch re-warned "library changed" about a state the user had
        // already seen. Deferred restores persist once the passes finish.
        if !deferRestore { persist() }
    }

    private func saveGroupingCache(assets: [AssetSnapshot], result: GroupingResult,
                                   settings: GroupingSettings) {
        guard let cache, let token = loadedAssetsToken else { return }
        let entry = GroupingCacheEntry(
            engineVersion: Self.groupingEngineVersion,
            libraryChangeToken: token,
            settings: settings,
            assets: assets,
            result: result,
            albumID: selectedAlbumID
        )
        try? cache.save(entry)
    }

    /// Decode the grouping cache off the main actor: a full library's snapshots
    /// and groups are megabytes of JSON (~50 ms for 10k photos), and the scan
    /// path runs on the main actor.
    private static func loadCache(_ cache: GroupingCacheStore,
                                  settings: GroupingSettings,
                                  albumID: String?) async -> GroupingCacheEntry? {
        let engine = Self.groupingEngineVersion
        return await Task.detached(priority: .userInitiated) {
            guard let entry = try? cache.load(),
                  entry.engineVersion == engine,
                  entry.settings == settings,
                  entry.albumID == albumID else { return nil }
            return entry
        }.value
    }

    /// The cache entry with its snapshots refreshed, or nil when the library
    /// moved in a way that can invalidate the cached grouping. Anything
    /// unreadable is stale: a wrong cache would show groups the library no
    /// longer has.
    ///
    /// Off the main actor (history classification and asset fetches are
    /// PhotoKit round trips); the accepted entry carries the token of the
    /// state just validated so the next check reads only newer history.
    private struct CacheValidation: Sendable {
        let entry: GroupingCacheEntry
        let refreshed: Bool
    }

    nonisolated private static func validateCacheEntry(
        _ entry: GroupingCacheEntry,
        tokens: LibraryChangeTokens,
        loader: LibraryLoader
    ) async -> CacheValidation? {
        let report = tokens.changeReport(since: entry.libraryChangeToken)
        var patched = entry
        switch report.kind {
        case .none, .nonAsset:
            break
        case .assetSet, .unknown:
            return nil
        case .assetUpdates(let identifiers):
            guard !identifiers.isEmpty else { break }
            // Only assets this cache actually describes matter: Photos also
            // reports in-place updates for videos and for photos outside the
            // album scope, and neither is part of the analysis. An updated
            // photo the cache knows must still be readable and group-compatible
            // — anything else reruns the whole scan.
            var indexByID: [String: Int] = [:]
            indexByID.reserveCapacity(patched.assets.count)
            for (index, asset) in patched.assets.enumerated() {
                indexByID[asset.localIdentifier] = index
            }
            let known = identifiers.filter { indexByID[$0] != nil }
            guard !known.isEmpty else { break }
            guard let fresh = try? await loader.snapshots(for: Array(known)) else { return nil }
            var freshByID: [String: AssetSnapshot] = [:]
            freshByID.reserveCapacity(fresh.count)
            for snapshot in fresh { freshByID[snapshot.localIdentifier] = snapshot }
            for identifier in known {
                guard let current = freshByID[identifier],
                      let index = indexByID[identifier],
                      patched.assets[index].matchesGroupingFields(of: current)
                else { return nil }
                patched.assets[index] = current
            }
        }
        let refreshed = report.token != nil && report.token != entry.libraryChangeToken
        if let token = report.token { patched.libraryChangeToken = token }
        return CacheValidation(entry: patched, refreshed: refreshed)
    }

    /// Cache writes are megabytes of JSON; never hold the main actor for them.
    nonisolated private static func writeCache(_ entry: GroupingCacheEntry,
                                               to cache: GroupingCacheStore) {
        Task.detached(priority: .utility) {
            try? cache.save(entry)
        }
    }

    /// True only when the history since `token` might have moved assets in a
    /// way this review cares about. Photos' own bookkeeping rows do not.
    private func libraryMayHaveChangedAssets(since token: String?) -> Bool {
        switch tokens.changes(since: token) {
        case .none, .nonAsset: return false
        case .assetSet, .assetUpdates, .unknown: return true
        }
    }

    /// Saved decisions survive Photos' own bookkeeping and in-place updates
    /// that touch no marked photo. An insert/delete, an unreadable history, or
    /// an update to a marked photo still reads as "library changed"
    /// (fail-closed: an edited or favorited marked photo may no longer be
    /// deletable).
    private func sessionStillFresh(_ saved: SessionState) -> Bool {
        switch tokens.changes(since: saved.libraryChangeToken) {
        case .none, .nonAsset:
            return true
        case .assetSet, .unknown:
            return false
        case .assetUpdates(let identifiers):
            return !saved.selections.contains { identifiers.contains($0.identifier) }
        }
    }

    /// The cache is trusted only after a cheap history check; once the review
    /// is on screen, re-check in the background so a change that landed in
    /// between is still picked up.
    private func revalidateCacheInBackground(entry: GroupingCacheEntry, generation: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, generation == self.scanGeneration,
                  self.phase == .review, !self.isCommitting,
                  !self.reclusterPending else { return }
            guard let validation = await Self.validateCacheEntry(entry, tokens: self.tokens,
                                                                 loader: self.loader) else {
                await self.scan(silent: true, useCache: false)
                return
            }
            if validation.refreshed, let cache = self.cache {
                Self.writeCache(validation.entry, to: cache)
            }
        }
    }

    /// Observer seam: Photos changed while the review is open. Our own commit
    /// is expected and consumed silently; an external change raises the calm
    /// "Your library changed" bar until Refresh runs.
    func handleLibraryChangeNotification() {
        if isCommitting { return }
        if let deadline = ownChangeGraceUntil {
            if Date() < deadline {
                // Echo of our own commit, possibly a trailing transaction
                // that landed after `applyCommitOutcome` refreshed the token.
                // Absorb it and re-read the token so the session stays in
                // step; a relaunch must not report our own change as external.
                if let refreshed = tokens.captureToken() {
                    loadedAssetsToken = refreshed
                    persist()
                }
                return
            }
            ownChangeGraceUntil = nil
        }
        guard phase == .review, !reclusterPending, !passesPending, !groups.isEmpty else { return }
        // Photos can echo our own commit more than once, and a coalesced
        // change notification can arrive for a state we already loaded. Warn
        // only when the library really moved past the token this review is
        // built on; fail-closed when there is no token to compare (nil means
        // "cannot prove unchanged", which is exactly when the bar must show).
        if let token = loadedAssetsToken, !libraryMayHaveChangedAssets(since: token) { return }
        if !externalLibraryChangeDetected {
            externalLibraryChangeDetected = true
            announce("Your library changed")
        }
    }

    public func dismissExternalLibraryChange() {
        externalLibraryChangeDetected = false
    }

    /// Stop an in-flight rescan over the review screen, or the background
    /// passes still running after the time groups were published. The groups
    /// on screen stay exactly as they are; nothing further is applied.
    public func cancelScan() {
        if passesPending && !reclusterPending {
            passesPending = false
            scanCancellation?.cancel()
            clearProgress()
            announce("Scan stopped")
            return
        }
        guard reclusterPending else { return }
        scanCancellation?.cancel()
        clearProgress()
        announce("Scan stopped")
    }

    public func changeSensitivity(to sensitivity: GroupingSettings.Sensitivity) async {
        guard !isCommitting else { return }
        sensitivityDragIndex = Double(sensitivity.sliderIndex)
        guard sensitivity != self.sensitivity else { return }
        self.sensitivity = sensitivity
        syncOverrideDrafts()
        // Silent: the library is loaded, this is a sub-second re-cluster, and
        // the whole-screen progress state is for reads that actually cost
        // something (open, refresh).
        await regroupAfterParameterChange()
    }

    public func toggleScreenshots() async {
        guard !isCommitting else { return }
        screenshotsEnabled.toggle()
        await regroupAfterParameterChange()
    }

    public func toggleLookalikes() async {
        guard !isCommitting else { return }
        lookalikesEnabled.toggle()
        await regroupAfterParameterChange()
    }

    /// The assets the review is about: the whole library, or just the members
    /// of the chosen album. Membership is re-read every scan so an album
    /// edited in Photos is honored without a rescan.
    private func scopedAssets(_ assets: [AssetSnapshot]) async -> [AssetSnapshot] {
        guard let albumID = selectedAlbumID, let albumLister else { return assets }
        let members = await albumLister.assetIdentifiers(in: albumID)
        return assets.filter { members.contains($0.localIdentifier) }
    }

    /// File > review-bar album picker: narrow (or widen) the scan to one album.
    /// Runs as a silent re-cluster over the already-loaded library.
    public func setAlbum(_ albumID: String?) async {
        guard authorization == .granted, phase == .review,
              !isCommitting, !reclusterPending, !passesPending else { return }
        guard albumID != selectedAlbumID else { return }
        clearCommitStatus()
        selectedAlbumID = albumID
        await scan(silent: true)
    }

    /// The chosen album's title, for the picker; nil when reviewing the whole
    /// library (or the album vanished).
    public var selectedAlbumTitle: String? {
        guard let selectedAlbumID else { return nil }
        return albums.first { $0.id == selectedAlbumID }?.title
    }

    // MARK: - Leave Alone protections

    /// Group keys that contain at least one rule-protected photo. Those groups
    /// drop out of the review stream and savings estimate entirely.
    public var ruleHiddenGroupKeys: Set<String> {
        let key = hiddenCacheKey
        if let memo = hiddenGroupsMemo, memo.key == key { return memo.groups }
        let hidden = hiddenGroupKeys(in: groups, protected: ruleProtectedIdentifiers)
        hiddenGroupsMemo = (key, hidden)
        return hidden
    }

    /// Groups the stream is allowed to show, before presentation filters.
    public var reviewableGroups: [Group] {
        let hidden = ruleHiddenGroupKeys
        let key = hiddenCacheKey
        if let memo = reviewableGroupsMemo, memo.key == key { return memo.groups }
        let reviewable = groups.filter { !hidden.contains($0.groupKey) }
        reviewableGroupsMemo = (key, reviewable)
        return reviewable
    }

    public func isRuleProtected(_ identifier: String) -> Bool {
        ruleProtectedIdentifiers.contains(identifier)
    }

    /// Replace Leave Alone rules and recompute which photos they cover. No
    /// rescan is needed; marks in newly hidden groups are cleared so a hidden
    /// photo can never block the commit button.
    public func setProtections(_ new: ReviewProtections) async {
        guard authorization == .granted, phase == .review,
              !isCommitting, !reclusterPending, !passesPending else { return }
        guard new != protections else { return }
        clearCommitStatus()
        protections = new
        ruleProtectedIdentifiers = await computeRuleProtectedIdentifiers(
            assets: Array(assetsByIdentifier.values)
        )
        ruleProtectedRevision &+= 1
        pruneRuleProtectedState()
        undoStack = []
        redoStack = []
        invalidatePlan()
        applyOrderSnapshot(animate: false)
        persist()
    }

    private func hiddenGroupKeys(in source: [Group], protected: Set<String>) -> Set<String> {
        guard !protected.isEmpty else { return [] }
        return Set(source.compactMap { group in
            group.assetIdentifiers.contains { protected.contains($0) }
                ? group.groupKey : nil
        })
    }

    private func hiddenAssetIdentifiers(in source: [Group], protected: Set<String>) -> Set<String> {
        guard !protected.isEmpty else { return [] }
        var result = Set<String>()
        for group in source where group.assetIdentifiers.contains(where: { protected.contains($0) }) {
            result.formUnion(group.assetIdentifiers)
        }
        return result
    }

    private func computeRuleProtectedIdentifiers(assets: [AssetSnapshot]) async -> Set<String> {
        guard protections.isActive else { return [] }
        var result = Set<String>()
        if !protections.quietPeriods.isEmpty {
            for asset in assets where protections.isProtectedByQuietPeriod(
                asset.creationDate, calendar: ruleCalendar
            ) {
                result.insert(asset.localIdentifier)
            }
        }
        result.formUnion(await albumProtectedIdentifiers())
        return result
    }

    private func albumProtectedIdentifiers() async -> Set<String> {
        guard protections.needsAlbumMembership else { return [] }
        guard let albumLister else {
            // Cannot prove any photo is outside albums: fail closed.
            return Set(assetsByIdentifier.keys)
        }
        let albumIDs: [String]
        if protections.protectPhotosInAnyAlbum {
            if albums.isEmpty {
                albums = await albumLister.albums()
            }
            albumIDs = albums.filter(\.isUserAlbum).map(\.id)
        } else {
            let userAlbums = Set(albums.filter(\.isUserAlbum).map(\.id))
            albumIDs = protections.protectedAlbumIDs.filter { userAlbums.contains($0) }
        }
        var result = Set<String>()
        for albumID in albumIDs {
            result.formUnion(await albumLister.assetIdentifiers(in: albumID))
        }
        return result
    }

    private func pruneRuleProtectedState() {
        let hiddenKeys = hiddenGroupKeys(in: groups, protected: ruleProtectedIdentifiers)
        let hiddenIDs = hiddenAssetIdentifiers(in: groups, protected: ruleProtectedIdentifiers)
        for identifier in hiddenIDs {
            marks[identifier] = nil
            overrides[identifier] = nil
        }
        if !hiddenKeys.isEmpty {
            reviewedGroupKeys.subtract(hiddenKeys)
            finishedGroupKeys.subtract(hiddenKeys)
            finishedRevision &+= 1
        }
        if let focused = focusedIdentifier, hiddenIDs.contains(focused) {
            clearFocus()
        }
        if let preview = previewIdentifier, hiddenIDs.contains(preview) {
            closePreview()
        }
        if let key = inspectedGroupKey, hiddenKeys.contains(key) {
            closeInspector()
        }
    }

    // MARK: - Why This Group inspector

    public var inspectedGroup: Group? {
        guard let key = inspectedGroupKey else { return nil }
        return groups.first { $0.groupKey == key }
    }

    public var inspectedExplanation: GroupExplanation? {
        guard let group = inspectedGroup else { return nil }
        return explainGroup(group, assetsByIdentifier: assetsByIdentifier)
    }

    public func openInspector(for group: Group) {
        guard phase == .review, !isCommitting else { return }
        guard groups.contains(where: { $0.groupKey == group.groupKey }) else { return }
        noteGroupStudied(group.groupKey)
        inspectedSizes = [:]
        inspectedGroupKey = group.groupKey
    }

    public func closeInspector() {
        inspectedGroupKey = nil
        inspectedSizes = [:]
    }

    /// Fill the inspector's metadata with reported sizes for its members. A
    /// late answer after the inspector moved on is dropped.
    public func loadInspectorSizes() async {
        guard let group = inspectedGroup, let provider = estimateSizeProvider else {
            inspectedSizes = [:]
            return
        }
        let key = group.groupKey
        let identifiers = group.assetIdentifiers
        let sizes = await provider.sizes(for: identifiers)
        guard inspectedGroupKey == key else { return }
        inspectedSizes = sizes.filter { identifiers.contains($0.key) }
    }

    /// The "Refresh Scan" menu action: a genuine re-enumeration, not the
    /// cheap re-cluster a settings change already performs. New and deleted
    /// photos are picked up by the re-read; staleness still rides the change
    /// token/`refreshSessionIfFresh` gates.
    public func refreshScan() async {
        guard authorization == .granted, phase == .review, !isCommitting else { return }
        loadedAssets = nil
        loadedAssetsToken = nil
        await scan(useCache: false)
    }

    /// The "Close Library" menu action: back to onboarding with the cached
    /// enumeration dropped — same state as "Start over", plus the
    /// auto-resume suppression onboarding needs to not instantly reopen it.
    /// The session file stays: marks are recoverable, deliberate.
    public func closeLibrary() {
        guard !isCommitting else { return }
        flushReviewedMemory()
        restart()
        resumeSuppressed = true
    }

    /// The "Forget saved decisions" menu action: delete the session file and
    /// the in-memory decisions it backed, while keeping the current groups
    /// on screen (no rescan, no banner). The deletion log is a different
    /// file and is never touched.
    public func discardSavedDecisions() throws {
        guard !isCommitting else { return }
        try store.deleteSession()
        marks = [:]
        overrides = [:]
        reviewedGroupKeys = []
        finishedGroupKeys = []
        seenSnapshots = [:]
        finishedRevision &+= 1
        objectWillChange.send()
        undoStack = []
        redoStack = []
        reviewedMemoryTask?.cancel()
        reviewedMemoryTask = nil
        reviewedMemoryDirty = false
        appliedReviewedKeys = []
        appliedReviewedRevision &+= 1
        pendingUnlockIdentifier = nil
        clearCommitStatus()
        invalidatePlan()
        hasSavedSession = false
        restoreNotice = nil
    }

    /// Apply the saved session. Marks are fail-closed: when the library
    /// changed since the session was written (change token mismatch), saved
    /// selections are dropped and the "library changed" notice is raised.
    /// "Already seen" memory is durable: it is matched per group by exact
    /// members and each member's content revision, so it survives unrelated
    /// library changes, and a group is proposed again only when its membership
    /// or one of its photos changed (or it was explicitly Unfinished).
    private func restoreSessionIfFresh(result: GroupingResult,
                                       assetIdentifiers: [String],
                                       hiddenIdentifiers: Set<String> = [],
                                       hiddenGroupKeys: Set<String> = []) {
        marks = [:]
        overrides = [:]
        reviewedGroupKeys = []
        finishedGroupKeys = []
        seenSnapshots = [:]
        finishedRevision &+= 1
        restoreNotice = nil
        sensitivityDragIndex = Double(sensitivity.sliderIndex)
        hasSavedSession = FileManager.default.fileExists(atPath: store.fileURL.path)

        guard let saved = try? store.load() else { return }
        let known = Set(assetIdentifiers)
        let fresh = sessionStillFresh(saved)
        let groupsByKey = Dictionary(result.groups.map { ($0.groupKey, $0) },
                                     uniquingKeysWith: { a, _ in a })

        // Snapshots whose members all still exist. Each is indexed by its
        // member/revision signature, so matching a current group is O(1).
        var matchable: [String: SeenGroupSnapshot] = [:]
        for snapshot in saved.seenGroups ?? []
        where snapshot.members.allSatisfy({ known.contains($0.identifier) }) {
            matchable[snapshot.signature] = snapshot
        }
        if saved.seenGroups == nil {
            // Legacy session files carried only reviewed/finished group keys.
            // A groupKey hashes members + capture times and is stable across
            // scans, so an existing key is the same group; upgrade it to a
            // durable snapshot so later library changes keep it.
            let legacyFinished = Set(saved.finishedGroupKeys ?? [])
            for key in Set(saved.reviewedGroupKeys) {
                guard let group = groupsByKey[key],
                      let signature = seenSignature(forIdentifiers: group.assetIdentifiers) else { continue }
                let members = group.assetIdentifiers.sorted().compactMap { id in
                    assetsByIdentifier[id].map {
                        SeenGroupMember(identifier: id, revision: $0.contentRevision)
                    }
                }
                let snapshot = SeenGroupSnapshot(members: members,
                                                 finished: legacyFinished.contains(key))
                matchable[signature] = snapshot
            }
        }
        for group in result.groups where !hiddenGroupKeys.contains(group.groupKey) {
            guard let signature = seenSignature(forIdentifiers: group.assetIdentifiers),
                  let snapshot = matchable[signature] else { continue }
            reviewedGroupKeys.insert(group.groupKey)
            if snapshot.finished { finishedGroupKeys.insert(group.groupKey) }
        }
        seenSnapshots = matchable

        if fresh {
            for selection in saved.selections
            where known.contains(selection.identifier) && !hiddenIdentifiers.contains(selection.identifier) {
                marks[selection.identifier] = selection.action
                if !selection.overrides.isEmpty {
                    overrides[selection.identifier] = Set(selection.overrides)
                }
            }
        } else {
            restoreNotice = .libraryChanged
        }
        finishedRevision &+= 1
    }

    public func dismissRestoreNotice() {
        restoreNotice = nil
    }

    // MARK: - Plan-derived review state

    /// The validated plan for the current marks. Recomputed only when a
    /// mutation dirtied it — tiles ask per-photo plan questions.
    public func currentPlan() -> DeletionPlan {
        if let plan = planCache { return plan }
        let plan = buildPlan(
            groups: groups,
            assetsByIdentifier: assetsByIdentifier,
            selections: marks,
            overrides: overrides,
            settings: ["sensitivity": sensitivity.rawValue],
            protectedIdentifiers: ruleProtectedIdentifiers
        )
        planCache = plan
        return plan
    }

    /// What the commit button says. Derived from the plan, not the raw mark
    /// count: a full-group revert silently drops items from the executable
    /// plan, and saying "Delete 6" when 4 will move is a lie.
    public var commitButtonTitle: String {
        if passesPending { return localized("Measuring photos…") }
        let plan = currentPlan()
        if plan.ok, !plan.deleteIdentifiers.isEmpty {
            let n = plan.deleteIdentifiers.count
            return n == 1 ? localized("Move 1 photo")
                          : localized("Move %d photos", n)
        }
        return localized("Review when ready")
    }

    /// Commit is armed by a valid plan with at least one deletion — the same
    /// plan the commit path re-validates.
    public var canCommit: Bool {
        let plan = currentPlan()
        return !passesPending && plan.ok && !plan.deleteIdentifiers.isEmpty
    }

    /// One plain-words line for why the commit button is disabled while marks
    /// still stand. Nil when there is nothing to explain: marks exist and the
    /// plan is fine, or no marks at all.
    public var commitBlockerMessage: String? {
        if passesPending {
            return localized("Measuring your photos — Move unlocks when this finishes.")
        }
        if reclusterPending {
            return localized("Updating your matches — Move unlocks when this finishes.")
        }
        let plan = currentPlan()
        if !plan.ok {
            let blockers = plan.violations.filter { $0.code.isBlocking }
            let counts = Dictionary(grouping: blockers, by: \.code)
                .mapValues { $0.count }
            var parts: [String] = []
            for (code, count) in counts {
                switch code {
                case .deleteFavorite: parts.append(count == 1
                    ? localized("a favorite is marked")
                    : localized("%d favorites are marked", count))
                case .deleteEdited: parts.append(count == 1
                    ? localized("an edited photo is marked")
                    : localized("%d edited photos are marked", count))
                case .deleteHidden: parts.append(count == 1
                    ? localized("a hidden photo is marked")
                    : localized("%d hidden photos are marked", count))
                // Legacy of the video era: no video is ever loaded, so this
                // code can no longer be emitted; kept for an exhaustive switch.
                case .deleteVideo: break
                case .deleteProtectedByRule: parts.append(count == 1
                    ? localized("a marked photo is protected by your rules")
                    : localized("%d marked photos are protected by your rules", count))
                case .unknownIdentifier: parts.append(localized("a marked photo is no longer in the library"))
                case .notInGroup: parts.append(localized("a marked photo is no longer in a group"))
                case .noAssetSurvives: parts.append(localized("every photo would be deleted"))
                case .unknownOverride: parts.append(localized("an unrecognized setting was restored"))
                case .deleteAllInGroup: break   // never blocking
                }
            }
            guard !parts.isEmpty else { return localized("Some photos cannot be deleted.") }
            return localized("Tap the labeled photo first — %@.", parts.joined(separator: "; "))
        }
        // Plan fine but marks produce no deletions while marks exist — with
        // the full-group rule gone this is reachable only through protection
        // edge shapes that re-derive below; keep the honest-revert message
        // generic rather than claiming a rule the plan no longer has.
        let revertCount = marks.values.filter { $0 == .delete }.count - plan.deleteIdentifiers.count
        if revertCount > 0 {
            return localized("Some marked photos will not be deleted — tap them to see why.")
        }
        return nil
    }

    /// Plan-reverted marks, so the UI can show a faded mark instead of a
    /// promise the plan will not keep (bug: red ✗ on photos that will not
    /// delete).
    public func isRevertedByPlan(_ identifier: String) -> Bool {
        guard marks[identifier] == .delete else { return false }
        guard let item = currentPlan().items[identifier] else { return false }
        return item.action != .delete
    }

    /// The undoable/redoable action titles, for the Edit menu.
    public var undoActionTitle: String? { undoStack.last.map { undoTitle($0.kind) } }
    public var redoActionTitle: String? { redoStack.last.map { undoTitle($0.kind) } }

    private func undoTitle(_ kind: UndoStep.Kind) -> String {
        switch kind {
        case .mark: return "Mark"
        case .unmark: return "Unmark"
        case .override: return "Allow deletion"
        case .markGroup: return "Finish group"
        case .unmarkGroup: return "Unfinish group"
        case .keepOnly: return "Keep Only This"
        case .markGroupAll: return "Mark All in Group"
        case .clearGroupMarks: return "Clear Marks in Group"
        }
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    private func announce(_ text: String) {
        announcementCounter += 1
        announcement = Announcement(id: announcementCounter, text: text)
    }

    private func beforeSnapshot(identifiers: Set<String>,
                                reviewedKeys: Set<String>,
                                finishedKeys: Set<String> = []) -> UndoBefore {
        var marksBefore: [String: PlanAction] = [:]
        var overridesBefore: [String: Set<OverrideCode>] = [:]
        for id in identifiers {
            if let mark = marks[id] { marksBefore[id] = mark }
            if let codes = overrides[id] { overridesBefore[id] = codes }
        }
        return UndoBefore(marks: marksBefore, overrides: overridesBefore,
                          reviewed: reviewedGroupKeys.intersection(reviewedKeys),
                          finished: finishedGroupKeys.intersection(finishedKeys))
    }

    private func pushUndoStep(_ kind: UndoStep.Kind, identifiers: Set<String>,
                              reviewedKeys: Set<String>,
                              finishedKeys: Set<String> = [],
                              before: UndoBefore) {
        var marksAfter: [String: PlanAction] = [:]
        var overridesAfter: [String: Set<OverrideCode>] = [:]
        for id in identifiers {
            if let mark = marks[id] { marksAfter[id] = mark }
            if let codes = overrides[id] { overridesAfter[id] = codes }
        }
        let delta = ReviewDelta(
            identifiers: identifiers,
            marksBefore: before.marks, marksAfter: marksAfter,
            overridesBefore: before.overrides, overridesAfter: overridesAfter,
            reviewedKeys: reviewedKeys,
            reviewedBefore: before.reviewed,
            reviewedAfter: reviewedGroupKeys.intersection(reviewedKeys),
            finishedKeys: finishedKeys,
            finishedBefore: before.finished,
            finishedAfter: finishedGroupKeys.intersection(finishedKeys)
        )
        undoStack.append(UndoStep(kind: kind, delta: delta))
        redoStack.removeAll()
    }

    private func applyDelta(_ delta: ReviewDelta, forward: Bool) {
        let marksMap = forward ? delta.marksAfter : delta.marksBefore
        for id in delta.identifiers { marks[id] = marksMap[id] }
        let overridesMap = forward ? delta.overridesAfter : delta.overridesBefore
        for id in delta.identifiers { overrides[id] = overridesMap[id] }
        let reviewed = forward ? delta.reviewedAfter : delta.reviewedBefore
        for key in delta.reviewedKeys {
            if reviewed.contains(key) {
                reviewedGroupKeys.insert(key)
            } else {
                reviewedGroupKeys.remove(key)
            }
        }
        let finished = forward ? delta.finishedAfter : delta.finishedBefore
        for key in delta.finishedKeys {
            if finished.contains(key) {
                finishedGroupKeys.insert(key)
            } else {
                finishedGroupKeys.remove(key)
            }
        }
        if !delta.reviewedKeys.isEmpty || !delta.finishedKeys.isEmpty {
            for key in delta.reviewedKeys.union(delta.finishedKeys) {
                syncSeenSnapshot(for: key)
            }
            finishedRevision &+= 1
            objectWillChange.send()
        }
    }

    private func finishOrderAfterHistory(_ step: UndoStep) {
        guard !step.delta.reviewedKeys.isEmpty || !step.delta.finishedKeys.isEmpty else { return }
        applyOrderSnapshot()
        if let focused = focusedGroupKey,
           visibleGroups.contains(where: { $0.groupKey == focused }) {
            requestScroll(to: .group(focused))
        }
    }

    // MARK: - Tile interaction

    public func isMarked(_ identifier: String) -> Bool {
        marks[identifier] == .delete
    }

    public func isGroupReviewed(_ group: Group) -> Bool {
        reviewedGroupKeys.contains(group.groupKey)
    }

    /// Explicitly finished with Finish (what "Unfinished only" hides); a group
    /// can be already seen (green ring) without being finished.
    public func isGroupFinished(_ group: Group) -> Bool {
        finishedGroupKeys.contains(group.groupKey)
    }

    private func focusedGroup() -> Group? {
        if let identifier = focusedIdentifier,
           let group = groups.first(where: { $0.assetIdentifiers.contains(identifier) }) {
            return group
        }
        if let key = focusedGroupKey {
            return groups.first(where: { $0.groupKey == key })
        }
        return nil
    }

    public var focusedGroupIsReviewed: Bool {
        guard let group = focusedGroup() else { return false }
        return reviewedGroupKeys.contains(group.groupKey)
    }

    /// The focused group was explicitly finished (not merely seen/studied);
    /// drives the Finish/Unfinish label.
    public var focusedGroupIsFinished: Bool {
        guard let group = focusedGroup() else { return false }
        return finishedGroupKeys.contains(group.groupKey)
    }

    public var canToggleFocusedGroup: Bool {
        phase == .review && !reclusterPending && !isCommitting && focusedGroup() != nil
    }

    public var canKeepOnlyFocused: Bool {
        guard phase == .review, !reclusterPending, !isCommitting,
              let identifier = focusedIdentifier else { return false }
        return groups.contains { $0.assetIdentifiers.contains(identifier) }
    }

    /// The tap on one photo tile. Protected items refuse the mark *once* and
    /// surface their unlock — the second tap is the explicit unlock (plan.py's
    /// per-asset override flow, made visible).
    public func handleTileTap(_ identifier: String) {
        guard !ruleProtectedIdentifiers.contains(identifier) else { return }
        if let group = groupContaining(identifier) {
            focusedGroupKey = group.groupKey
            focusedIdentifier = identifier
        }
        toggleMark(identifier)
    }

    /// Tap a photo → mark for deletion. Tap again → unmark. Kept is the
    /// default (the intent doc's "kept is unmarked").
    ///
    /// A protected photo (favorite / edited / hidden) never unlocks on the
    /// first tap: that tap explains the protection (the tile shows
    /// "Allow deletion") and only a second deliberate tap installs the
    /// explicit override together with the mark.
    public func toggleMark(_ identifier: String) {
        guard !ruleProtectedIdentifiers.contains(identifier) else { return }
        guard marks[identifier] != nil || assetsByIdentifier[identifier] != nil else { return }
        guard !reclusterPending, !isCommitting else { return }   // membership swap / commit in flight
        clearCommitStatus()
        noteGroupStudied(containing: identifier)
        let ids: Set<String> = [identifier]

        if marks[identifier] == .delete {
            pendingUnlockIdentifier = nil
            let before = beforeSnapshot(identifiers: ids, reviewedKeys: [])
            marks[identifier] = nil
            pushUndoStep(.unmark(identifier), identifiers: ids, reviewedKeys: [], before: before)
            invalidatePlan()
            persist()
            announce("Kept")
            return
        }

        if let asset = assetsByIdentifier[identifier],
           let code = protectionOverride(for: asset),
           overrides[identifier]?.contains(code) != true {
            guard pendingUnlockIdentifier == identifier else {
                pendingUnlockIdentifier = identifier
                announce("\(protectionWord(for: asset)). Press again to allow deleting this photo.")
                return
            }
            pendingUnlockIdentifier = nil
            let before = beforeSnapshot(identifiers: ids, reviewedKeys: [])
            installOverride(identifier, code)
            marks[identifier] = .delete
            pushUndoStep(.override(identifier), identifiers: ids, reviewedKeys: [], before: before)
            invalidatePlan()
            persist()
            announce("Marked for deletion")
            return
        }

        pendingUnlockIdentifier = nil
        let before = beforeSnapshot(identifiers: ids, reviewedKeys: [])
        marks[identifier] = .delete
        pushUndoStep(.mark(identifier), identifiers: ids, reviewedKeys: [], before: before)
        invalidatePlan()
        persist()
        announce("Marked for deletion")
    }

    /// Explicit "Allow deletion" action (context menu / VoiceOver): installs
    /// the protected override and marks in one deliberate step.
    public func allowDeletion(_ identifier: String) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        guard !ruleProtectedIdentifiers.contains(identifier) else { return }
        guard marks[identifier] != .delete, let asset = assetsByIdentifier[identifier] else { return }
        clearCommitStatus()
        noteGroupStudied(containing: identifier)
        pendingUnlockIdentifier = nil
        let ids: Set<String> = [identifier]
        let before = beforeSnapshot(identifiers: ids, reviewedKeys: [])
        if let code = protectionOverride(for: asset),
           overrides[identifier]?.contains(code) != true {
            installOverride(identifier, code)
            marks[identifier] = .delete
            pushUndoStep(.override(identifier), identifiers: ids, reviewedKeys: [], before: before)
        } else {
            marks[identifier] = .delete
            pushUndoStep(.mark(identifier), identifiers: ids, reviewedKeys: [], before: before)
        }
        invalidatePlan()
        persist()
        announce("Marked for deletion")
    }

    public func isAwaitingUnlockConfirmation(_ identifier: String) -> Bool {
        pendingUnlockIdentifier == identifier
    }

    private func protectionWord(for asset: AssetSnapshot) -> String {
        if asset.isFavorite { return "Favorite" }
        if asset.hasAdjustments { return "Edited" }
        if asset.isHidden { return "Hidden" }
        return "Protected photo"
    }

    /// Which override unlocks this asset, in the plan's precedence order.
    private func protectionOverride(for asset: AssetSnapshot) -> OverrideCode? {
        if asset.isFavorite || asset.hasAdjustments || asset.isHidden { return .protect }
        return nil
    }

    private func installOverride(_ identifier: String, _ code: OverrideCode) {
        var codes = overrides[identifier] ?? []
        codes.insert(code)
        overrides[identifier] = codes
    }

    public func hasAnyUnlock(_ identifier: String) -> Bool {
        !(overrides[identifier]?.isEmpty ?? true)
    }

    public func hasOverride(_ identifier: String, _ code: OverrideCode) -> Bool {
        overrides[identifier]?.contains(code) ?? false
    }

    /// "Keep Only This": the named photo stays kept; every sibling in its
    /// group is marked for deletion. Protected siblings (favorite / edited /
    /// hidden) without an existing explicit unlock are left unmarked — a group
    /// action is not a per-photo unlock.
    public func deleteOthers(keeping identifier: String) {
        guard let group = groups.first(where: { $0.assetIdentifiers.contains(identifier) })
        else { return }
        deleteOthers(keeping: identifier, within: group.assetIdentifiers)
    }

    /// Same, limited to one group's members: photos outside it are never
    /// marked behind the user's back.
    private func deleteOthers(keeping identifier: String, within members: [String]) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        guard members.contains(identifier) else { return }
        clearCommitStatus()
        noteGroupStudied(containing: identifier)
        pendingUnlockIdentifier = nil
        let siblings = members.filter { $0 != identifier }
        let touched = Set(members)
        let before = beforeSnapshot(identifiers: touched, reviewedKeys: [])
        if marks[identifier] != nil { marks[identifier] = nil }
        var skippedProtected = false
        for sibling in siblings {
            if marks[sibling] == .delete { continue }
            if ruleProtectedIdentifiers.contains(sibling) {
                skippedProtected = true
                continue
            }
            if let asset = assetsByIdentifier[sibling],
               let code = protectionOverride(for: asset),
               overrides[sibling]?.contains(code) != true {
                skippedProtected = true
                continue
            }
            marks[sibling] = .delete
        }
        var marksAfter: [String: PlanAction] = [:]
        for id in touched { if let mark = marks[id] { marksAfter[id] = mark } }
        guard marksAfter != before.marks else { return }
        pushUndoStep(.keepOnly, identifiers: touched, reviewedKeys: [], before: before)
        invalidatePlan()
        persist()
        if skippedProtected {
            announce("Other photos marked for deletion; protected photos were left unmarked")
        } else {
            announce("Other photos in this group marked for deletion")
        }
    }

    public func keepOnlyFocusedPhoto() {
        guard let identifier = focusedIdentifier else { return }
        deleteOthers(keeping: identifier)
    }

    /// Card-level "Mark All in Group": marks every unprotected sibling without
    /// installing overrides, as one undoable step.
    public func markAll(in group: Group) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        guard let current = groups.first(where: { $0.groupKey == group.groupKey }) else { return }
        clearCommitStatus()
        noteGroupStudied(current.groupKey)
        pendingUnlockIdentifier = nil
        let touched = Set(current.assetIdentifiers)
        let before = beforeSnapshot(identifiers: touched, reviewedKeys: [])
        var skippedProtected = false
        for id in current.assetIdentifiers where marks[id] != .delete {
            if ruleProtectedIdentifiers.contains(id) {
                skippedProtected = true
                continue
            }
            if let asset = assetsByIdentifier[id],
               let code = protectionOverride(for: asset),
               overrides[id]?.contains(code) != true {
                skippedProtected = true
                continue
            }
            marks[id] = .delete
        }
        var marksAfter: [String: PlanAction] = [:]
        for id in touched { if let mark = marks[id] { marksAfter[id] = mark } }
        guard marksAfter != before.marks else { return }
        pushUndoStep(.markGroupAll, identifiers: touched, reviewedKeys: [], before: before)
        invalidatePlan()
        persist()
        announce(skippedProtected
                  ? "Photos marked for deletion; protected photos were left unmarked"
                  : "All photos in this group marked for deletion")
    }

    /// Card-level "Clear Marks in Group": clears every mark in the group as
    /// one undoable step (existing overrides stay, like a single unmark).
    public func clearMarks(in group: Group) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        guard let current = groups.first(where: { $0.groupKey == group.groupKey }) else { return }
        clearCommitStatus()
        noteGroupStudied(current.groupKey)
        pendingUnlockIdentifier = nil
        let touched = Set(current.assetIdentifiers)
        let before = beforeSnapshot(identifiers: touched, reviewedKeys: [])
        for id in current.assetIdentifiers where marks[id] != nil {
            marks[id] = nil
        }
        var marksAfter: [String: PlanAction] = [:]
        for id in touched { if let mark = marks[id] { marksAfter[id] = mark } }
        guard marksAfter != before.marks else { return }
        pushUndoStep(.clearGroupMarks, identifiers: touched, reviewedKeys: [], before: before)
        invalidatePlan()
        persist()
        announce("Marks cleared in this group")
    }

    public func markGroupReviewed(_ group: Group) {
        guard !reclusterPending, !isCommitting else { return }
        guard !finishedGroupKeys.contains(group.groupKey) else { return }
        clearCommitStatus()
        let key = group.groupKey
        let before = beforeSnapshot(identifiers: [], reviewedKeys: [key], finishedKeys: [key])
        reviewedGroupKeys.insert(key)
        finishedGroupKeys.insert(key)
        if let current = groups.first(where: { $0.groupKey == key }) {
            recordSeenSnapshot(for: current, finished: true)
        }
        finishedRevision &+= 1
        objectWillChange.send()
        pushUndoStep(.markGroup(key), identifiers: [], reviewedKeys: [key],
                     finishedKeys: [key], before: before)
        persist()
        announce("Group finished")
    }

    public func unmarkGroupReviewed(_ groupKey: String) {
        guard !reclusterPending, !isCommitting else { return }
        guard reviewedGroupKeys.contains(groupKey) || finishedGroupKeys.contains(groupKey) else { return }
        clearCommitStatus()
        let before = beforeSnapshot(identifiers: [], reviewedKeys: [groupKey], finishedKeys: [groupKey])
        reviewedGroupKeys.remove(groupKey)
        finishedGroupKeys.remove(groupKey)
        if let current = groups.first(where: { $0.groupKey == groupKey }) {
            removeSeenSnapshot(for: current)
        }
        finishedRevision &+= 1
        objectWillChange.send()
        pushUndoStep(.unmarkGroup(groupKey), identifiers: [], reviewedKeys: [groupKey],
                     finishedKeys: [groupKey], before: before)
        persist()
        announce("Group unfinished")
    }

    /// Direct finish/unfinish from the stream: an ordering moment, so reviewed
    /// memory applies immediately and the card stays in view.
    public func toggleGroupReviewed(_ group: Group) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        if finishedGroupKeys.contains(group.groupKey) {
            unmarkGroupReviewed(group.groupKey)
        } else {
            markGroupReviewed(group)
        }
        applyOrderSnapshot()
        if visibleGroups.contains(where: { $0.groupKey == group.groupKey }) {
            requestScroll(to: .group(group.groupKey))
        }
    }

    public func toggleFocusedGroupReviewed() {
        guard let group = focusedGroup() else { return }
        toggleGroupReviewed(group)
    }

    // MARK: - Undo & redo

    public func undoLast() {
        guard !reclusterPending, !isCommitting else { return }
        guard let step = undoStack.popLast() else { return }
        clearCommitStatus()
        pendingUnlockIdentifier = nil
        applyDelta(step.delta, forward: false)
        redoStack.append(step)
        invalidatePlan()
        persist()
        announce("Undid \(undoTitle(step.kind).lowercased())")
        finishOrderAfterHistory(step)
    }
    public func redo() {
        guard !reclusterPending, !isCommitting else { return }
        guard let step = redoStack.popLast() else { return }
        clearCommitStatus()
        pendingUnlockIdentifier = nil
        applyDelta(step.delta, forward: true)
        undoStack.append(step)
        invalidatePlan()
        persist()
        announce("Redid \(undoTitle(step.kind).lowercased())")
        finishOrderAfterHistory(step)
    }

    // MARK: - Keyboard focus (Space previews, arrows move, Return marks)

    /// Space: open the preview over the focused photo, or close it when open.
    public func togglePreview() {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        if previewIdentifier != nil {
            closePreview()
            return
        }
        if let identifier = focusedIdentifier,
           visibleGroups.contains(where: { $0.assetIdentifiers.contains(identifier) }) {
            openPreview(focusing: identifier)
            return
        }
        guard let group = visibleGroups.first,
              let first = group.assetIdentifiers.first else { return }
        openPreview(focusing: first)
    }

    /// Open the preview on one photo (double-click / context menu).
    public func openPreview(focusing identifier: String) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        guard let group = visibleGroups.first(where: { $0.assetIdentifiers.contains(identifier) })
                ?? groups.first(where: { $0.assetIdentifiers.contains(identifier) }) else { return }
        clearCommitStatus()
        noteGroupStudied(group.groupKey)
        focusedGroupKey = group.groupKey
        focusedIdentifier = identifier
        previewIdentifier = identifier
    }

    /// Open the preview for a group, starting on its first unmarked photo so a
    /// quick look lands where the decision still is.
    public func openPreview(_ group: Group) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        let current = visibleGroups.first(where: { $0.groupKey == group.groupKey }) ?? group
        let target = current.assetIdentifiers.first { !isMarked($0) }
            ?? current.assetIdentifiers.first
        guard let target else { return }
        openPreview(focusing: target)
    }

    /// Close the preview, leaving focus on the photo last shown so the stream
    /// scrolls back to it.
    public func closePreview() {
        guard previewIdentifier != nil else { return }
        previewIdentifier = nil
        if let identifier = focusedIdentifier,
           visibleGroups.contains(where: { $0.assetIdentifiers.contains(identifier) }) {
            requestScroll(to: .item(identifier))
        }
    }

    /// Photos in the previewed photo's group, in group order.
    public var previewMembers: [String] {
        guard let identifier = previewIdentifier,
              let group = visibleGroups.first(where: { $0.assetIdentifiers.contains(identifier) })
                ?? groups.first(where: { $0.assetIdentifiers.contains(identifier) })
        else { return [] }
        return group.assetIdentifiers
    }

    /// Zero-based position of the previewed photo inside its group.
    public var previewPosition: Int {
        guard let identifier = previewIdentifier,
              let index = previewMembers.firstIndex(of: identifier) else { return 0 }
        return index
    }

    /// Esc: close the preview when open, otherwise stop a background scan/pass.
    public func handleEscape() {
        if previewIdentifier != nil {
            closePreview()
        } else {
            cancelScan()
        }
    }

    /// Return: mark or unmark the focused/previewed photo. Never closes the
    /// preview — the decision is visible right on the photo.
    public func toggleFocusedMark() {
        guard !isCommitting else { return }
        guard let identifier = previewIdentifier ?? focusedIdentifier else { return }
        toggleMark(identifier)
    }

    /// Left arrow: previous photo of the same group, clamped at the edge.
    /// In preview it moves the previewed photo and keeps preview open.
    public func focusLeft() {
        moveWithinGroup(by: -1)
    }

    /// Right arrow: next photo of the same group, clamped at the edge.
    /// In preview it moves the previewed photo and keeps preview open.
    public func focusRight() {
        moveWithinGroup(by: 1)
    }

    private func moveWithinGroup(by delta: Int) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        clearCommitStatus()
        let ordered = visibleGroups
        guard !ordered.isEmpty else { return }
        let previewing = previewIdentifier != nil
        let currentIdentifier = previewing ? previewIdentifier : focusedIdentifier
        guard let identifier = currentIdentifier,
              let groupIndex = ordered.firstIndex(where: {
                  $0.assetIdentifiers.contains(identifier)
              }),
              let position = ordered[groupIndex].assetIdentifiers.firstIndex(of: identifier)
        else {
            if let first = ordered.first?.assetIdentifiers.first {
                setFocus(first, in: ordered[0], previewing: previewing,
                         scroll: .item(first))
            }
            return
        }
        let members = ordered[groupIndex].assetIdentifiers
        let next = min(max(0, position + delta), members.count - 1)
        guard next != position else { return }
        let target = members[next]
        setFocus(target, in: ordered[groupIndex], previewing: previewing,
                 scroll: .item(target))
    }

    /// Up arrow / swipe: first photo of the previous group in display order.
    public func focusPreviousGroup() {
        moveToAdjacentGroup(by: -1)
    }

    /// Down arrow / swipe: first photo of the next group in display order.
    public func focusNextGroup() {
        moveToAdjacentGroup(by: 1)
    }

    private func moveToAdjacentGroup(by delta: Int) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        clearCommitStatus()
        let ordered = visibleGroups
        guard !ordered.isEmpty else { return }
        let previewing = previewIdentifier != nil
        let currentIdentifier = previewing ? previewIdentifier : focusedIdentifier
        let targetIndex: Int
        if let identifier = currentIdentifier,
           let current = ordered.firstIndex(where: { $0.assetIdentifiers.contains(identifier) })
            ?? focusedGroupKey.flatMap({ key in
                ordered.firstIndex(where: { $0.groupKey == key })
            }) {
            targetIndex = delta > 0 ? min(current + 1, ordered.count - 1)
                                    : max(current - 1, 0)
        } else {
            targetIndex = delta > 0 ? 0 : ordered.count - 1
        }
        let group = ordered[targetIndex]
        guard let first = group.assetIdentifiers.first else { return }
        setFocus(first, in: group, previewing: previewing,
                 scroll: .group(group.groupKey))
    }

    private func setFocus(_ identifier: String, in group: Group, previewing: Bool,
                          scroll: ReviewScrollTarget) {
        focusedGroupKey = group.groupKey
        focusedIdentifier = identifier
        if previewing { previewIdentifier = identifier }
        requestScroll(to: scroll)
    }

    /// Jump to the next group with something still unmarked, from wherever
    /// focus currently sits (or from the start). Three thousand groups is a
    /// scroll; this is the shortcut through it. An ordering moment: reviewed
    /// memory sinks first, and the landed-on group is brought into view.
    public func focusNextUnfinishedGroup() {
        guard !reclusterPending, !isCommitting else { return }
        clearCommitStatus()
        applyOrderSnapshot()
        let ordered = visibleGroups
        guard !ordered.isEmpty else { return }
        let previewing = previewIdentifier != nil
        let start: Int
        if let key = focusedGroupKey,
           let idx = ordered.firstIndex(where: { $0.groupKey == key }) {
            start = idx + 1
        } else if let identifier = previewIdentifier,
                  let idx = ordered.firstIndex(where: { $0.assetIdentifiers.contains(identifier) }) {
            start = idx + 1
        } else {
            start = 0
        }
        for offset in 0..<ordered.count {
            let group = ordered[(start + offset) % ordered.count]
            guard !reviewedGroupKeys.contains(group.groupKey),
                  let target = group.assetIdentifiers.first(where: { !isMarked($0) })
            else { continue }
            focusedGroupKey = group.groupKey
            focusedIdentifier = target
            if previewing { previewIdentifier = target }
            requestScroll(to: .group(group.groupKey))
            return
        }
    }

    /// Groups the review stream shows. The engine stays chronological; the
    /// display is presentation: newest first (or shuffled), with reviewed
    /// groups sunk to the bottom at stable ordering moments, honoring the
    /// unfinished filter.
    public var visibleGroups: [Group] {
        let key = VisibleCacheKey(hidden: hiddenCacheKey,
                                  appliedReviewed: appliedReviewedRevision,
                                  finished: finishedRevision,
                                  order: groupOrder, seed: shuffleSeed,
                                  unfinishedOnly: showOnlyUnfinished,
                                  burstsOnly: showBurstsOnly,
                                  certainOnly: certainOnly)
        if let memo = visibleGroupsMemo, memo.key == key { return memo.groups }
        let ordered = orderedGroups(reviewableGroups, order: groupOrder,
                                    seed: shuffleSeed, reviewed: appliedReviewedKeys)
        var result = ordered
        if showOnlyUnfinished {
            result = result.filter { !finishedGroupKeys.contains($0.groupKey) }
        }
        if showBurstsOnly {
            result = result.filter(groupHasBurst)
        }
        if certainOnly {
            result = result.filter { $0.confidence == .high }
        }
        visibleGroupsMemo = (key, result)
        visibleGroupsRevision &+= 1
        return result
    }

    /// True when at least two members of the group share a burst identifier.
    public func groupHasBurst(_ group: Group) -> Bool {
        var counts: [String: Int] = [:]
        for identifier in group.assetIdentifiers {
            guard let burst = assetsByIdentifier[identifier]?.burstIdentifier else { continue }
            counts[burst, default: 0] += 1
            if counts[burst] == 2 { return true }
        }
        return false
    }

    private func orderedGroups(_ source: [Group], order: GroupOrderMode, seed: UInt64?,
                               reviewed: Set<String>) -> [Group] {
        let base = baseOrder(source, order: order, seed: seed)
        guard !reviewed.isEmpty else { return base }
        let unreviewed = base.filter { !reviewed.contains($0.groupKey) }
        let sunk = base.filter { reviewed.contains($0.groupKey) }
        return unreviewed + sunk
    }

    private func baseOrder(_ source: [Group], order: GroupOrderMode, seed: UInt64?) -> [Group] {
        let newestFirst = Array(source.reversed())
        switch order {
        case .newest:
            return newestFirst
        case .oldest:
            return source
        case .largest:
            // Stable for ties: chronological order (oldest first).
            return source.enumerated().sorted { lhs, rhs in
                if lhs.element.size != rhs.element.size {
                    return lhs.element.size > rhs.element.size
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
        case .shuffled:
            guard let seed else { return newestFirst }
            let ranked = newestFirst.enumerated().map { offset, group in
                (offset: offset, rank: Self.shuffleRank(for: group.groupKey, seed: seed),
                 group: group)
            }
            return ranked.sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.offset < rhs.offset
            }.map(\.group)
        }
    }

    /// A stable, process-independent hash so one seed always yields one order.
    private static func shuffleRank(for key: String, seed: UInt64) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325 ^ seed
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        hash = (hash ^ (hash >> 30)) &* 0xbf58476d1ce4e5b9
        hash = (hash ^ (hash >> 27)) &* 0x94d049bb133111eb
        return hash ^ (hash >> 31)
    }

    /// A stable ordering moment: the reviewed memory takes effect now, never
    /// while a scroll is in progress. Bulk membership swaps (a pass merge, a
    /// rescan) pass `animate: false`: every card may be replaced at once, and
    /// animating that swap leaves outgoing cards — and a focus ring drawn on
    /// one of them — fading for the spring's duration after their photos are
    /// already gone.
    private func applyOrderSnapshot(animate: Bool = true) {
        appliedReviewedKeys = reviewedGroupKeys
        appliedReviewedRevision &+= 1
        resetLayoutTracking()
        if animate { orderRevision += 1 }
    }

    // MARK: - Order controls & scroll anchoring

    /// Choose the review stream's order: Newest, Oldest, Largest groups
    /// first, or a fresh Shuffle. A stable ordering moment (reviewed memory
    /// sinks now) and the focused group stays in view, or the stream returns
    /// to the top when nothing is focused.
    public func setGroupOrder(_ order: GroupOrderMode) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        guard !groups.isEmpty else { return }
        clearCommitStatus()
        applyOrderSnapshot()
        let previous = visibleGroups.map(\.groupKey)
        groupOrder = order
        if order != .shuffled { preferredGroupOrder = order }
        if order == .shuffled {
            var newSeed = UInt64.random(in: .min ... .max)
            if groups.count > 1 {
                for _ in 0..<16 {
                    newSeed = UInt64.random(in: .min ... .max)
                    let candidate = orderedGroups(reviewableGroups, order: .shuffled,
                                                  seed: newSeed,
                                                  reviewed: appliedReviewedKeys)
                        .map(\.groupKey)
                    if candidate != previous { break }
                }
            }
            shuffleSeed = newSeed
        } else {
            shuffleSeed = nil
        }
        announce(order.announcement)
        if let focused = focusedGroupKey,
           visibleGroups.contains(where: { $0.groupKey == focused }) {
            requestScroll(to: .group(focused))
        } else {
            requestScroll(to: .top)
        }
    }

    /// Shuffle button / shortcut: selects Shuffled with a fresh seed.
    public func shuffleGroups() {
        setGroupOrder(.shuffled)
    }

    /// One quiet line after a commit; the next action clears it.
    public func clearCommitStatus() {
        guard commitStatus != nil else { return }
        commitStatus = nil
    }

    public func clearScrollRequest(_ id: Int) {
        guard scrollRequest?.id == id else { return }
        scrollRequest = nil
    }

    private func requestScroll(to target: ReviewScrollTarget) {
        // A programmatic jump is not the user scrolling past cards: forget
        // what was on screen so the jump cannot mark skipped groups reviewed.
        resetLayoutTracking()
        scrollRequestCounter += 1
        scrollRequest = ReviewScrollRequest(id: scrollRequestCounter, target: target)
    }

    private func resetLayoutTracking() {
        dwellEligible = []
        dwellSeconds.removeAll(keepingCapacity: true)
    }

    /// Geometry feedback from the review stream, called on scroll and layout
    /// changes. Derives the top visible card (so a commit that removes cards
    /// above the viewport keeps the reader's place) and which cards are
    /// substantially on screen right now. Screen presence alone marks nothing:
    /// every report resets the dwell clocks, and only time spent at rest on a
    /// card (see `tickReviewDwell`) counts as having studied it.
    public func noteReviewLayout(_ bounds: [String: ReviewCardBounds],
                                 viewportHeight: Double) {
        guard phase == .review else { return }
        if bounds.isEmpty {
            dwellEligible = []
            dwellSeconds.removeAll(keepingCapacity: true)
            scrollAnchorKey = nil
            return
        }
        var anchor: String?
        var anchorMinY = Double.infinity
        var anyAtOrAboveTop = false
        var eligible: Set<String> = []
        eligible.reserveCapacity(bounds.count)
        for (key, rect) in bounds {
            if rect.minY <= 0 { anyAtOrAboveTop = true }
            if rect.maxY > 0 && rect.minY < viewportHeight {
                if rect.minY < anchorMinY {
                    anchorMinY = rect.minY
                    anchor = key
                }
                let cardHeight = rect.maxY - rect.minY
                let visible = min(rect.maxY, viewportHeight) - max(rect.minY, 0)
                if cardHeight > 0, visible >= 0.6 * min(cardHeight, viewportHeight) {
                    eligible.insert(key)
                }
            }
        }
        scrollAnchorKey = anyAtOrAboveTop ? anchor : nil
        // Movement (or re-layout) resets the clocks: the time counts only when
        // the same cards stay put.
        dwellEligible = eligible
        dwellSeconds.removeAll(keepingCapacity: true)
    }

    /// Advances the dwell clock for cards currently at rest substantially on
    /// screen. The app's ticker calls this while the review stream is mounted,
    /// the app is active, the stream is not scrolling, and neither the preview
    /// nor the inspector is open. Reaching `studiedDwellSeconds` marks the
    /// group as already seen (the green ring); the publish + session write is
    /// debounced, so cards never move or re-render mid-gesture.
    public func tickReviewDwell(seconds: Double) {
        guard phase == .review, !reclusterPending, !isCommitting,
              previewIdentifier == nil, inspectedGroupKey == nil,
              !parametersPresented, !planSummaryPresented, !historyPresented,
              seconds > 0, !dwellEligible.isEmpty else { return }
        var studied: [String] = []
        for key in dwellEligible {
            guard !reviewedGroupKeys.contains(key),
                  !finishedGroupKeys.contains(key) else { continue }
            let total = (dwellSeconds[key] ?? 0) + seconds
            if total >= Self.studiedDwellSeconds {
                dwellSeconds[key] = nil
                studied.append(key)
            } else {
                dwellSeconds[key] = total
            }
        }
        guard !studied.isEmpty else { return }
        for key in studied.sorted() {
            guard !reviewedGroupKeys.contains(key),
                  let group = groups.first(where: { $0.groupKey == key }) else { continue }
            reviewedGroupKeys.insert(key)
            recordSeenSnapshot(for: group, finished: false)
        }
        reviewedMemoryDirty = true
        scheduleReviewedMemoryFlush()
    }

    // MARK: - Durable already-seen memory

    /// Record or refresh the durable snapshot of a studied group: exact
    /// members, each member's content revision, and whether it was explicitly
    /// finished. One snapshot per member set.
    private func recordSeenSnapshot(for group: Group, finished: Bool) {
        var members: [SeenGroupMember] = []
        members.reserveCapacity(group.assetIdentifiers.count)
        for identifier in group.assetIdentifiers.sorted() {
            guard let asset = assetsByIdentifier[identifier] else { return }
            members.append(SeenGroupMember(identifier: identifier,
                                           revision: asset.contentRevision))
        }
        guard !members.isEmpty else { return }
        let snapshot = SeenGroupSnapshot(members: members, finished: finished)
        let memberSet = Set(group.assetIdentifiers)
        seenSnapshots = seenSnapshots.filter {
            Set($0.value.members.map(\.identifier)) != memberSet
        }
        seenSnapshots[snapshot.signature] = snapshot
    }

    private func removeSeenSnapshot(for group: Group) {
        let memberSet = Set(group.assetIdentifiers)
        seenSnapshots = seenSnapshots.filter {
            Set($0.value.members.map(\.identifier)) != memberSet
        }
    }

    private func seenSignature(forIdentifiers identifiers: [String]) -> String? {
        var members: [SeenGroupMember] = []
        members.reserveCapacity(identifiers.count)
        for identifier in identifiers.sorted() {
            guard let asset = assetsByIdentifier[identifier] else { return nil }
            members.append(SeenGroupMember(identifier: identifier,
                                           revision: asset.contentRevision))
        }
        return members.isEmpty ? nil : SeenGroupSnapshot(members: members).signature
    }

    /// Sync the durable snapshot after an undo/redo changed a group's
    /// reviewed/finished state through a delta.
    private func syncSeenSnapshot(for groupKey: String) {
        guard let group = groups.first(where: { $0.groupKey == groupKey }) else { return }
        if reviewedGroupKeys.contains(groupKey) {
            recordSeenSnapshot(for: group, finished: finishedGroupKeys.contains(groupKey))
        } else {
            removeSeenSnapshot(for: group)
        }
    }

    /// Any deliberate interaction with a group's photo or controls counts as
    /// studying it: mark/unmark, unlock, keep-only, clear marks, preview,
    /// inspect, finish.
    private func noteGroupStudied(containing identifier: String) {
        guard phase == .review, !reclusterPending, !isCommitting else { return }
        let group = groupContaining(identifier)
            ?? groups.first(where: { $0.assetIdentifiers.contains(identifier) })
        guard let group else { return }
        noteGroupStudied(group.groupKey)
    }

    private func noteGroupStudied(_ groupKey: String) {
        guard phase == .review, !reclusterPending, !isCommitting,
              let group = groups.first(where: { $0.groupKey == groupKey }) else { return }
        let newlyReviewed = !reviewedGroupKeys.contains(groupKey)
        if newlyReviewed { reviewedGroupKeys.insert(groupKey) }
        recordSeenSnapshot(for: group, finished: finishedGroupKeys.contains(groupKey))
        dwellSeconds[groupKey] = nil
        reviewedMemoryDirty = true
        if newlyReviewed { scheduleReviewedMemoryFlush() }
    }

    /// Push the debounced scroll-past memory write back while the stream is
    /// still moving: the view calls this on each scroll notification, so the
    /// flush (a full publish + session write) happens only once the gesture
    /// has actually stopped instead of mid-scroll.
    public func noteScrollActivity() {
        guard reviewedMemoryDirty else { return }
        scheduleReviewedMemoryFlush()
    }

    private func scheduleReviewedMemoryFlush(delay: TimeInterval = 0.3) {
        reviewedFlushDeadline = Date().timeIntervalSinceReferenceDate + delay
        guard reviewedMemoryTask == nil else { return }
        reviewedMemoryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.reviewedMemoryDirty else { break }
                let remaining = self.reviewedFlushDeadline - Date().timeIntervalSinceReferenceDate
                if remaining <= 0 { break }
                try? await Task.sleep(nanoseconds: UInt64(min(remaining, 0.25) * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            self.reviewedMemoryTask = nil
            self.flushReviewedMemory()
        }
    }

    /// Flush the debounced scroll-past memory now. Called at boundaries that
    /// are about to reload the session from disk, and by tests.
    func flushReviewedMemory() {
        reviewedMemoryTask?.cancel()
        reviewedMemoryTask = nil
        guard reviewedMemoryDirty else { return }
        objectWillChange.send()
        persist()
    }

    // MARK: - Another library and move history

    /// True while any rescan/background pass is running over the review.
    public var scanInProgress: Bool { reclusterPending || passesPending }

    /// File > Open Library…: ask Photos to open the chosen `.photoslibrary`,
    /// wait for the injected opener to prove PhotoKit now sees it, then start
    /// fresh. Fail-closed: without that proof nothing is scanned and no mark
    /// is touched.
    public func openLibrary(at url: URL) async {
        guard !isCommitting else { return }
        clearCommitStatus()
        flushReviewedMemory()
        authorization = await access.currentStatus()
        hasResolvedAccess = true
        beginObservingLibraryIfNeeded()
        let name = url.deletingPathExtension().lastPathComponent
        libraryOpenError = nil
        openingLibraryName = name
        let outcome = await libraryOpener.open(url)
        openingLibraryName = nil
        switch outcome {
        case .switched:
            restart()
            resumeSuppressed = false
            suppressStaleNoticeOnce = true
            authorization = await access.currentStatus()
            if authorization == .granted {
                await scan()
            }
        case .notSwitched:
            libraryOpenError = localized("Photos didn't switch to “%@”. Open it in Photos, then try again.", name)
        case .unreadable(let message):
            libraryOpenError = message.isEmpty
                ? localized("That isn't a readable Photos library.") : message
        }
    }

    public func dismissLibraryOpenError() {
        libraryOpenError = nil
    }

    /// Load the append-only deletion log, newest first.
    public func loadHistory() {
        historyEntries = historyLog.recentEntries()
    }

    public func showHistory() {
        loadHistory()
        historyPresented = true
    }

    public func dismissHistory() {
        historyPresented = false
    }

    /// Recompute the progress totals from the deletion log.
    public func loadStats() {
        stats = DeletionStats(entries: historyLog.recentEntries())
    }

    public func showStats() {
        loadStats()
        statsPresented = true
    }

    public func dismissStats() {
        statsPresented = false
    }

    // MARK: - Before You Move

    public var hasMarkedPhotos: Bool {
        marks.values.contains(.delete)
    }

    /// The read-only summary of what the current marks would move.
    public var moveSummary: MoveSummary {
        let reviewable = reviewableGroups
        return MoveSummary(groups: reviewable, assetsByIdentifier: assetsByIdentifier,
                           plan: currentPlan(),
                           leftAloneGroups: groups.count - reviewable.count)
    }

    public func showPlanSummary() {
        guard phase == .review, !isCommitting else { return }
        markedBytes = 0
        markedSizedPhotos = 0
        planSummaryPresented = true
    }

    public func dismissPlanSummary() {
        planSummaryPresented = false
    }

    /// Reported sizes for the photos the plan would move; a late answer after
    /// the plan changed is dropped rather than shown against the wrong marks.
    public func loadPlanSummarySizes() async {
        let identifiers = currentPlan().deleteIdentifiers
        guard !identifiers.isEmpty, let provider = estimateSizeProvider else {
            markedBytes = 0
            markedSizedPhotos = 0
            return
        }
        let sizes = await provider.sizes(for: identifiers)
        guard currentPlan().deleteIdentifiers == identifiers else { return }
        var total: Int64 = 0
        var sized = 0
        for identifier in identifiers {
            if let size = sizes[identifier], size > 0 {
                total += size
                sized += 1
            }
        }
        markedBytes = total
        markedSizedPhotos = sized
    }

    /// Ask the injected size provider for the scanned groups' footprints and
    /// publish the rough "keep one per group" savings. Never writes to the
    /// library; a changed grouping while the provider works drops the result
    /// rather than attributing stale numbers to the new stream.
    public func loadPotentialSavings() async {
        let snapshotGroups = reviewableGroups
        guard !snapshotGroups.isEmpty, let provider = estimateSizeProvider else {
            potentialSavings = .empty
            isEstimatingSavings = false
            return
        }
        isEstimatingSavings = true
        defer { isEstimatingSavings = false }
        let identifiers = Array(Set(snapshotGroups.flatMap(\.assetIdentifiers))).sorted()
        let sizes = await provider.sizes(for: identifiers)
        guard reviewableGroups.map(\.groupKey) == snapshotGroups.map(\.groupKey) else {
            potentialSavings = .empty
            return
        }
        potentialSavings = PotentialSavings(groups: snapshotGroups, sizes: sizes)
    }

    // MARK: - Commit

    /// Delete the marked photos in place: the review stream stays mounted and
    /// keeps its scroll position, one quiet status line reports the outcome,
    /// and the moved photos simply drop out. Refuses silently while a regroup
    /// is pending, another commit is in flight, or the plan is not
    /// commit-able — the button and Cmd+Delete share exactly that gate.
    public func commit() async {
        guard phase == .review, !reclusterPending, !passesPending, !isCommitting else { return }
        let plan = currentPlan()
        guard plan.ok, !plan.deleteIdentifiers.isEmpty else { return }
        clearCommitStatus()
        pendingUnlockIdentifier = nil
        isCommitting = true
        // The preview shows memberships a commit may rewrite; close it before
        // the commit starts.
        closePreview()
        var committer = committerFactory(loader, sensitivity.rawValue)
        committer.protections = protections
        committer.ruleCalendar = ruleCalendar
        do {
            let outcome = try await committer.commit(plan: plan)
            applyCommitOutcome(outcome)
            commitStatus = CommitStatus(outcome: outcome)
            loadStats()
        } catch {
            commitStatus = CommitStatus(message: localized("could not reach your photo library"),
                                         isError: true)
        }
        isCommitting = false
    }

    private func applyCommitOutcome(_ outcome: CommitOutcome) {
        // Capture the viewport anchor before the structural change: groups
        // above the viewport may disappear, and the visible card must stay put.
        let oldOrder = visibleGroups.map(\.groupKey)
        let anchor = scrollAnchorKey
        let anchorIndex = anchor.flatMap { oldOrder.firstIndex(of: $0) }

        // The moved photos are gone; forget their marks. Skips keep theirs
        // so the user sees exactly what still stands.
        for identifier in outcome.moved {
            marks[identifier] = nil
            overrides[identifier] = nil
            assetsByIdentifier[identifier] = nil
        }
        if !outcome.moved.isEmpty { assetsRevision &+= 1 }
        invalidatePlan()
        // Drop the moved photos from every group so the stream shows only
        // what still exists — a group card must not render ghosts of photos
        // Recently Deleted now holds.
        if !outcome.moved.isEmpty {
            let moved = Set(outcome.moved)
            groups = groups.compactMap { group in
                let survivors = group.assetIdentifiers.filter { !moved.contains($0) }
                guard survivors.count >= 2 else { return nil }
                var g = group
                g.assetIdentifiers = survivors
                return g
            }
            groupsRevision &+= 1
            potentialSavings = .empty
            loadedAssets = loadedAssets?.filter { !moved.contains($0.localIdentifier) }
            // Our own Photos change is expected: capture the post-commit
            // token so the session stays fresh and swallow the observer echo.
            if let refreshed = tokens.captureToken() {
                loadedAssetsToken = refreshed
            }
            // Photos may deliver further observer callbacks / trailing
            // transactions for this same deletion after the token refresh;
            // treat callbacks in the grace window as own echoes.
            if ownChangeSuppressionSeconds > 0 {
                ownChangeGraceUntil = Date().addingTimeInterval(ownChangeSuppressionSeconds)
            }
            cache?.delete()
        }
        if let focused = focusedIdentifier,
           !groups.contains(where: { $0.assetIdentifiers.contains(focused) }) {
            clearFocus()
        }
        persist()
        undoStack = []
        redoStack = []
        resetLayoutTracking()
        if !outcome.moved.isEmpty,
           let target = restoreScrollAnchor(anchor, anchorIndex: anchorIndex,
                                            oldOrder: oldOrder) {
            requestScroll(to: target)
        }
    }

    /// Where the viewport should land after groups above it disappeared: the
    /// same card when it survived, else the nearest survivor below it.
    private func restoreScrollAnchor(_ anchor: String?, anchorIndex: Int?,
                                     oldOrder: [String]) -> ReviewScrollTarget? {
        guard let anchor, let anchorIndex else { return nil }
        let surviving = Set(visibleGroups.map(\.groupKey))
        if surviving.contains(anchor) { return .group(anchor) }
        for key in oldOrder[(anchorIndex + 1)...] where surviving.contains(key) {
            return .group(key)
        }
        return nil
    }

    public func restart() {
        phase = .onboarding
        groups = []
        groupsRevision &+= 1
        marks = [:]
        overrides = [:]
        reviewedGroupKeys = []
        finishedGroupKeys = []
        seenSnapshots = [:]
        dwellEligible = []
        dwellSeconds.removeAll(keepingCapacity: true)
        finishedRevision &+= 1
        clearProgress()
        restoreNotice = nil
        scanFailureMessage = nil
        undoStack = []
        redoStack = []
        clearFocus()
        previewIdentifier = nil
        closeInspector()
        groupOrder = preferredGroupOrder
        shuffleSeed = nil
        pendingUnlockIdentifier = nil
        preferredFocusedIdentifier = nil
        externalLibraryChangeDetected = false
        ownChangeGraceUntil = nil
        tilePinchStart = nil
        appliedReviewedKeys = []
        appliedReviewedRevision &+= 1
        scrollAnchorKey = nil
        scrollRequest = nil
        commitStatus = nil
        openingLibraryName = nil
        libraryOpenError = nil
        historyPresented = false
        statsPresented = false
        planSummaryPresented = false
        markedBytes = 0
        markedSizedPhotos = 0
        inspectedGroupKey = nil
        inspectedSizes = [:]
        potentialSavings = .empty
        isEstimatingSavings = false
        parametersPresented = false
        resetLayoutTracking()
        scanGeneration += 1
        scanCancellation?.cancel()
        scanCancellation = nil
        reclusterPending = false
        passesPending = false
        deferSessionRestore = false
        reviewedMemoryTask?.cancel()
        reviewedMemoryTask = nil
        reviewedMemoryDirty = false
        // "Start over" means from zero: drop the cached library so the next
        // scan re-enumerates.
        loadedAssets = nil
        loadedAssetsToken = nil
    }

    private func clearFocus() {
        focusedGroupKey = nil
        focusedIdentifier = nil
    }

    // MARK: - Persistence

    /// Memo for `currentFingerprint()`: the fingerprint hashes the whole
    /// analysis (settings + every group + every asset id), which is ~5 ms on a
    /// 10k-photo library and was paid on every mark tap and every reviewed
    /// key flush even though none of those change the analysis. Comparing the
    /// inputs costs a fraction of a millisecond and can never go stale:
    /// whatever moves them (settings, groups, assets) fails the comparison.
    private var fingerprintMemo: (settings: GroupingSettings, groupsRevision: Int,
                                  assetsRevision: Int, fingerprint: SessionFingerprint)?

    private func currentFingerprint() -> SessionFingerprint {
        let settings = currentSettings
        if let memo = fingerprintMemo, memo.settings == settings,
           memo.groupsRevision == groupsRevision,
           memo.assetsRevision == assetsRevision {
            return memo.fingerprint
        }
        let fingerprint = SessionFingerprint(
            settings: settings, groups: groups,
            assetIdentifiers: Array(assetsByIdentifier.keys)
        )
        fingerprintMemo = (settings, groupsRevision, assetsRevision, fingerprint)
        return fingerprint
    }

    private func persist() {
        // While the time-free passes are still adding groups, the queue on
        // screen is intentionally partial: writing it would overwrite the
        // saved session with a fingerprint that can never match the final
        // membership. The merge at the end of the pass persists once.
        guard !passesPending else { return }
        reviewedMemoryDirty = false
        reviewedMemoryTask?.cancel()
        reviewedMemoryTask = nil
        guard !groups.isEmpty || hasSavedSession else { return }   // nothing to attach decisions to
        let fingerprint = currentFingerprint()
        let selections = marks.map { identifier, action in
            SavedSelection(identifier: identifier, action: action,
                           overrides: Array(overrides[identifier] ?? [])
                               .sorted { $0.rawValue < $1.rawValue },
                           reason: nil)
        }
        .sorted { $0.identifier < $1.identifier }
        if !assetsByIdentifier.isEmpty {
            seenSnapshots = seenSnapshots.filter { _, snapshot in
                snapshot.members.allSatisfy { assetsByIdentifier[$0.identifier] != nil }
            }
        }
        let seen = seenSnapshots.values.sorted { $0.signature < $1.signature }
        let state = SessionState(
            fingerprint: fingerprint.value,
            sensitivity: sensitivity.rawValue,
            selections: selections,
            reviewedGroupKeys: reviewedGroupKeys.sorted(),
            libraryChangeToken: loadedAssetsToken ?? tokens.captureToken(),
            finishedGroupKeys: finishedGroupKeys.sorted(),
            seenGroups: seen.isEmpty ? nil : seen
        )
        do {
            try store.save(state)
            hasSavedSession = true
        } catch {
            // A failed write must not claim a session exists: the "Forget
            // saved decisions" item would then be offered for a file that
            // is not there.
            hasSavedSession = FileManager.default.fileExists(atPath: store.fileURL.path)
        }
    }
}

extension GroupingSettings.Sensitivity {
    /// The end labels and the settled stops' names.
    /// Interpolated stops have no word of their own — calibration never
    /// measured them — so the UI labels only the ends and the middle.
    public var displayName: String {
        switch self {
        case .closer: return localized("Look closer")
        case .slightlyCloser: return localized("A little closer")
        case .normal: return localized("Normal")
        case .slightlyWider: return localized("A little wider")
        case .wider: return localized("Look wider")
        }
    }
}

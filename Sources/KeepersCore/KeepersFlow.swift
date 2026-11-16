import Foundation

/// The app's whole flow, as one testable state machine: authorize → scan →
/// review → (re-check) → commit. Lives in `KeepersCore` (pure Foundation) so
/// the fake-loader test infrastructure covers the real UI state machine —
/// the exact class of bug the acceptance pass found (button count vs plan,
/// dead unlock path, silent reverts) can never hide here again.
///
/// ObservableObject rather than @Observable: the app floor is macOS 13
/// (plan.md, Decision 2). `@MainActor` so every UI mutation lands on one
/// thread. Views observe this; nothing in it imports Photos — library access
/// and change tokens arrive through `LibraryAccess` / `LibraryChangeTokens`.
@MainActor
public final class KeepersFlow: ObservableObject {

    // MARK: - Types

    public enum Phase: Equatable {
        case onboarding
        case scanning
        case review
        case committing
        case done(CommitOutcome)
    }

    /// Why a scan's saved decisions were not restored. The banner must say
    /// which — "your library changed" and "these groups changed" are
    /// different facts to the user, and the old single flag conflated them.
    public enum RestoreNotice: Equatable {
        /// The library itself changed since the session (add, delete, edit).
        case libraryChanged
        /// The library is unchanged but the analysis differs (settings moved,
        /// or a different app run regrouped). Nothing was lost — take a look.
        case groupsChanged
    }

    /// A single user action that can be undone with Cmd+Z.
    private struct UndoStep {
        var kind: Kind
        enum Kind {
            case mark(String)
            case unmark(String)
            case override(String)
            case markGroup(String)
        }
    }

    // MARK: - Published state

    @Published public private(set) var phase: Phase = .onboarding
    @Published public private(set) var authorization: LibraryAccessStatus = .notDetermined
    @Published public private(set) var groups: [Group] = []
    @Published public private(set) var scanLabel: String = ""
    @Published public private(set) var sensitivity: GroupingSettings.Sensitivity = .normal
    @Published public private(set) var screenshotsEnabled = false
    /// The look-alike pass: opt-in like screenshots, off by default (not part
    /// of the Python engine; the parity fixture must stay untouched).
    @Published public private(set) var lookalikesEnabled = false
    @Published public private(set) var restoreNotice: RestoreNotice?

    /// The group whose fullscreen compare sheet is open, and which member is
    /// showing. Lives on the model — not `@State` — because this CLT cannot
    /// expand SwiftUI's State macro (no plugin dylib in the CLT).
    @Published public var compareGroup: Group?
    @Published public var compareIndex: Int = 0

    /// identifier → the user's mark. Absent = kept (the UX contract: kept is
    /// the default, marks are the exception).
    @Published public private(set) var marks: [String: PlanAction] = [:]
    @Published public private(set) var overrides: [String: Set<OverrideCode>] = [:]
    @Published public private(set) var reviewedGroupKeys: Set<String> = []

    // MARK: - Keyboard focus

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

    /// The sensitivity slider's live drag position, committed to
    /// `sensitivity` only when the drag ends. Each stop costs a re-cluster, so
    /// applying per tick would queue a scan for every pixel of the drag.
    @Published public var sensitivityDragIndex: Double =
        Double(GroupingSettings.Sensitivity.normal.sliderIndex)

    /// Commit the slider's dragged position. Called on drag end.
    public func commitSensitivityDrag() async {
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
    /// does not compile in an `App` struct with this CLT (evidence.md §7) —
    /// same reason `compareGroup` does.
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
    private let committerFactory: (LibraryLoader, String) -> Committer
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
    /// The plan is rebuilt on every mutation, not on every read: tiles ask
    /// "will this mark survive the plan?" per photo, so a per-read rebuild
    /// would be O(photos × groups).
    private var planCache: DeletionPlan?

    public init(
        access: LibraryAccess,
        tokens: LibraryChangeTokens,
        loader: LibraryLoader,
        store: SessionStore = .defaultStore(),
        comparer: ImageComparer = NoImageComparer(),
        prefilter: PairPrefilter? = nil,
        preferredSensitivity: GroupingSettings.Sensitivity = .normal,
        committerFactory: @escaping (LibraryLoader, String) -> Committer = {
            Committer(loader: $0, log: DeletionLog.defaultLog(), sensitivity: $1)
        }
    ) {
        self.access = access
        self.tokens = tokens
        self.loader = loader
        self.store = store
        self.comparer = comparer
        self.prefilter = prefilter
        self.sensitivity = preferredSensitivity
        self.sensitivityDragIndex = Double(preferredSensitivity.sliderIndex)
        self.committerFactory = committerFactory
    }

    private func invalidatePlan() {
        planCache = nil
    }

    // MARK: - Settings (one derived place)

    private var currentSettings: GroupingSettings {
        var settings = sensitivity.settings
        settings.clusterScreenshots = screenshotsEnabled
        settings.clusterLookalikes = lookalikesEnabled
        return settings
    }

    // MARK: - Authorization

    public func requestAccess() async {
        authorization = await access.requestAccess()
    }

    /// Onboarding's single action: request access, and scan immediately when
    /// it is granted (the intent doc: "the button itself is the action").
    public func requestAccessThenScan() async {
        await requestAccess()
        if authorization == .granted {
            await scan()
        }
    }

    /// A returning launch: if access is already granted, go straight to the
    /// scan — the onboarding button is for the first ask, not a ritual.
    /// Skipped after an explicit Close Library (see `resumeSuppressed`).
    public func resumeIfPossible() async {
        guard phase == .onboarding, !resumeSuppressed else { return }
        authorization = await access.currentStatus()
        if authorization == .granted {
            await scan()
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
    /// pass, whose clustering needs it, and for calibration/parity tooling.
    ///
    /// Switching modes is cheap by design: the loaded library is reused while
    /// PhotoKit reports it unchanged — a re-pick costs a re-cluster, not a
    /// full rescan.
    ///
    /// `silent` keeps the review on screen while the re-cluster runs: a
    /// settings change is a sub-second regroup of a library already loaded,
    /// and yanking the whole screen away for it reads as a full rescan it
    /// isn't. A non-silent scan (open, refresh, resume) still owns the screen.
    public func scan(silent: Bool = false) async {
        guard authorization == .granted else { return }
        if !silent {
            phase = .scanning
            scanLabel = "Preparing your library"
        } else if phase == .review {
            // Keep the stream interactive but not mutable: marks are about to
            // be reset by the restore pass, and a tap racing that reset could
            // land on a group membership that is about to change under it.
            reclusterPending = true
        }
        // A scan can fire while a compare sheet is open (menu-triggered); the
        // memberships it is about to rebuild must not stay on screen.
        closeCompare()
        invalidatePlan()

        do {
            // Reuse the loaded library when the library still reports itself
            // unchanged since the load. A new photo anywhere forces a genuine
            // re-enumeration.
            let token = tokens.captureToken()
            if loadedAssets == nil || token != loadedAssetsToken {
                let assets = try await loader.loadAll()
                loadedAssets = assets
                loadedAssetsToken = token
            }
            guard let assets = loadedAssets else { return }
            assetsByIdentifier = Dictionary(uniqueKeysWithValues:
                assets.map { ($0.localIdentifier, $0) })
            if !silent { scanLabel = "Finding similar photos" }

            let settings = currentSettings
            let effectiveComparer = comparer
            let effectivePrefilter = prefilter
            // Off the main actor: clustering is background work, and a
            // main-thread comparer call gets nil = uncomparable by the
            // comparer's own guard. measureSimilarity: false keeps the wait
            // proportional to enumeration + clustering, not to the number of
            // grouped photos.
            let finalResult = await Task.detached(priority: .userInitiated) {
                groupAssets(assets, settings: settings, comparer: effectiveComparer,
                            prefilter: effectivePrefilter,
                            measureSimilarity: false)
            }.value

            groups = finalResult.groups
            scanLabel = ""

            restoreSessionIfFresh(result: finalResult, settings: settings,
                                  assetIdentifiers: Array(assetsByIdentifier.keys))
            undoStack = []
            if !silent { phase = .review }
            reclusterPending = false
        } catch {
            // A failed scan is a quiet, honest stop: no partial groups, no
            // silent retry. The onboarding screen says one calm line. A silent
            // scan that fails mid-flight falls back to that same honest stop.
            groups = []
            loadedAssets = nil
            loadedAssetsToken = nil
            undoStack = []
            reclusterPending = false
            scanFailureMessage = "Could not read your photo library."
            phase = .onboarding
        }
    }

    public func changeSensitivity(to sensitivity: GroupingSettings.Sensitivity) async {
        sensitivityDragIndex = Double(sensitivity.sliderIndex)
        guard sensitivity != self.sensitivity, authorization == .granted else { return }
        self.sensitivity = sensitivity
        // Silent: the library is loaded, this is a sub-second re-cluster, and
        // the whole-screen progress state is for reads that actually cost
        // something (open, refresh).
        await scan(silent: true)
    }

    public func toggleScreenshots() async {
        guard authorization == .granted else { return }
        screenshotsEnabled.toggle()
        await scan(silent: true)
    }

    public func toggleLookalikes() async {
        guard authorization == .granted else { return }
        lookalikesEnabled.toggle()
        await scan(silent: true)
    }

    /// The "Refresh Scan" menu action: a genuine re-enumeration, not the
    /// cheap re-cluster a settings change already performs. New and deleted
    /// photos are picked up by the re-read; staleness still rides the change
    /// token/`refreshSessionIfFresh` gates.
    public func refreshScan() async {
        guard authorization == .granted, phase == .review else { return }
        loadedAssets = nil
        loadedAssetsToken = nil
        await scan()
    }

    /// The "Close Library" menu action: back to onboarding with the cached
    /// enumeration dropped — same state as "Start over", plus the
    /// auto-resume suppression onboarding needs to not instantly reopen.
    /// The session file stays: marks are recoverable, deliberate.
    public func closeLibrary() {
        restart()
        resumeSuppressed = true
    }

    /// The "Forget saved decisions" menu action: delete the session file and
    /// the in-memory decisions it backed, while keeping the current groups
    /// on screen (no rescan, no banner). The deletion log is a different
    /// file and is never touched.
    public func discardSavedDecisions() throws {
        try store.deleteSession()
        marks = [:]
        overrides = [:]
        reviewedGroupKeys = []
        invalidatePlan()
        hasSavedSession = false
        restoreNotice = nil
    }

    /// Apply the saved session only when it matches this scan *and* the
    /// library itself has not changed since the session was saved. Two
    /// independent gates, both fail-closed, and each produces its own notice:
    ///  - change token mismatch → "your library changed" (facts may have moved);
    ///  - fingerprint mismatch → "these groups changed" (same library,
    ///    different analysis).
    /// Decisions are never silently applied.
    private func restoreSessionIfFresh(result: GroupingResult,
                                       settings: GroupingSettings,
                                       assetIdentifiers: [String]) {
        marks = [:]
        overrides = [:]
        reviewedGroupKeys = []
        restoreNotice = nil
        sensitivityDragIndex = Double(sensitivity.sliderIndex)
        hasSavedSession = FileManager.default.fileExists(atPath: store.fileURL.path)

        guard let saved = try? store.load() else { return }
        if !tokens.isUnchanged(since: saved.libraryChangeToken) {
            restoreNotice = .libraryChanged
            return
        }
        let current = SessionFingerprint(
            settings: settings,
            groups: result.groups,
            assetIdentifiers: assetIdentifiers
        )
        switch store.freshness(of: saved, against: current) {
        case .fresh:
            for selection in saved.selections {
                marks[selection.identifier] = selection.action
                if !selection.overrides.isEmpty {
                    overrides[selection.identifier] = Set(selection.overrides)
                }
            }
            reviewedGroupKeys = Set(saved.reviewedGroupKeys)
        case .stale:
            restoreNotice = .groupsChanged
        }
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
            settings: ["sensitivity": sensitivity.rawValue]
        )
        planCache = plan
        return plan
    }

    /// What the commit button says. Derived from the plan, not the raw mark
    /// count: a full-group revert silently drops items from the executable
    /// plan, and saying "Delete 6" when 4 will move is a lie.
    public var commitButtonTitle: String {
        let plan = currentPlan()
        if plan.ok, !plan.deleteIdentifiers.isEmpty {
            let n = plan.deleteIdentifiers.count
            return "Delete \(n) photo\(n == 1 ? "" : "s")"
        }
        return "Review when ready"
    }

    /// Commit is armed by a valid plan with at least one deletion — the same
    /// plan the commit path re-validates.
    public var canCommit: Bool {
        let plan = currentPlan()
        return plan.ok && !plan.deleteIdentifiers.isEmpty
    }

    /// One plain-words line for why the commit button is disabled while marks
    /// still stand. Nil when there is nothing to explain: marks exist and the
    /// plan is fine, or no marks at all.
    public var commitBlockerMessage: String? {
        let plan = currentPlan()
        if !plan.ok {
            let blockers = plan.violations.filter { $0.code.isBlocking }
            let counts = Dictionary(grouping: blockers, by: \.code)
                .mapValues { $0.count }
            var parts: [String] = []
            for (code, count) in counts {
                switch code {
                case .deleteFavorite: parts.append(count == 1 ? "a favorite is marked" : "\(count) favorites are marked")
                case .deleteEdited: parts.append(count == 1 ? "an edited photo is marked" : "\(count) edited photos are marked")
                case .deleteHidden: parts.append(count == 1 ? "a hidden photo is marked" : "\(count) hidden photos are marked")
                case .deleteVideo: parts.append(count == 1 ? "a video is marked" : "\(count) videos are marked")
                case .unknownIdentifier: parts.append("a marked photo is no longer in the library")
                case .notInGroup: parts.append("a marked photo is no longer in a group")
                case .noAssetSurvives: parts.append("every photo would be deleted")
                case .unknownOverride: parts.append("an unrecognized setting was restored")
                case .deleteAllInGroup: break   // never blocking
                }
            }
            guard !parts.isEmpty else { return "Some photos cannot be deleted." }
            return "Tap the labeled photo first — " + parts.joined(separator: "; ") + "."
        }
        // Plan fine but marks produce no deletions while marks exist — with
        // the full-group rule gone this is reachable only through protection
        // edge shapes that re-derive below; keep the honest-revert message
        // generic rather than claiming a rule the plan no longer has.
        let revertCount = marks.values.filter { $0 == .delete }.count - plan.deleteIdentifiers.count
        if revertCount > 0 {
            return "Some marked photos will not be deleted — tap them to see why."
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

    /// The undoable last action's title, for the menu. Nil = nothing to undo.
    public var undoActionTitle: String? {
        switch undoStack.last?.kind {
        case .mark: return "Mark"
        case .unmark: return "Unmark"
        case .override: return "Allow deletion"
        case .markGroup: return "Finish group"
        case nil: return nil
        }
    }

    public var canUndo: Bool { !undoStack.isEmpty }

    // MARK: - Tile interaction

    /// Anything left to decide? (Post-commit "Keep reviewing" offer.)
    public var hasMoreToReview: Bool {
        groups.contains { group in
            group.assetIdentifiers.contains { !isMarked($0) }
        }
    }

    public func isMarked(_ identifier: String) -> Bool {
        marks[identifier] == .delete
    }

    public func isGroupReviewed(_ group: Group) -> Bool {
        reviewedGroupKeys.contains(group.groupKey)
    }

    /// The tap on one photo tile. Protected items refuse the mark *once* and
    /// surface their unlock — the second tap is the explicit unlock (plan.py's
    /// per-asset override flow, made visible).
    public func handleTileTap(_ identifier: String) {
        if compareGroup != nil {
            handleCompareTap(identifier)
            return
        }
        toggleMark(identifier)
    }

    /// Tap a photo → mark for deletion. Tap again → unmark. Kept is the
    /// default (the intent doc's "kept is unmarked").
    ///
    /// A protected photo (favorite / edited / hidden / video) refuses the
    /// first mark: it surfaces its label and the unlock instead, and only an
    /// explicit second press installs the override and marks. That press is
    /// the same tile tap — the UI shows the label while unprotected, and the
    /// tap path here decides by override state.
    public func toggleMark(_ identifier: String) {
        guard marks[identifier] != nil || assetsByIdentifier[identifier] != nil else { return }
        guard !reclusterPending else { return }   // a regroup is swapping membership

        if marks[identifier] == .delete {
            marks[identifier] = nil
            undoStack.append(.init(kind: .unmark(identifier)))
            invalidatePlan()
            persist()
            return
        }

        // Protected-first flow: if the asset carries a protection flag and no
        // unlock yet, this tap does NOT mark. The tile shows the protection
        // word; the *next* tap on that same word installs the override and
        // marks together.
        if let asset = assetsByIdentifier[identifier],
           let code = protectionOverride(for: asset),
           overrides[identifier]?.contains(code) != true {
            installOverride(identifier, code)
            marks[identifier] = .delete
            undoStack.append(.init(kind: .override(identifier)))
            invalidatePlan()
            persist()
            return
        }

        marks[identifier] = .delete
        undoStack.append(.init(kind: .mark(identifier)))
        invalidatePlan()
        persist()
    }

    /// Which override unlocks this asset, in the plan's precedence order.
    private func protectionOverride(for asset: AssetSnapshot) -> OverrideCode? {
        if asset.isFavorite || asset.hasAdjustments || asset.isHidden { return .protect }
        if asset.isVideo { return .video }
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

    public func markGroupReviewed(_ group: Group) {
        guard !reviewedGroupKeys.contains(group.groupKey) else { return }
        reviewedGroupKeys.insert(group.groupKey)
        undoStack.append(.init(kind: .markGroup(group.groupKey)))
        persist()
    }
    // MARK: - Undo

    /// Undo the last review action. Deliberately shallow: one level per
    /// action, no cross-scan history — a rescan already clears the stack.
    public func undoLast() {
        guard let step = undoStack.popLast(), !reclusterPending else { return }
        switch step.kind {
        case .mark(let id):
            marks[id] = nil
        case .unmark(let id):
            marks[id] = .delete
        case .override(let id):
            overrides[id] = nil
            marks[id] = nil
        case .markGroup(let key):
            reviewedGroupKeys.remove(key)
        }
        invalidatePlan()
        persist()
    }

    // MARK: - Keyboard focus (Space marks, arrows move)

    /// Space: mark or unmark the focused photo.
    public func toggleFocusedMark() {
        guard let identifier = focusedIdentifier else { return }
        handleTileTap(identifier)
    }

    /// Enter/down: next photo, advancing to the next group at the end of one.
    /// The order is the *display* order (newest first), because keyboard
    /// movement must match what the eye sees.
    public func focusNext() {
        let ordered = visibleGroups
        guard let first = ordered.first else { return }
        if let key = focusedGroupKey,
           let gIndex = ordered.firstIndex(where: { $0.groupKey == key }),
           let identifier = focusedIdentifier,
           let iIndex = ordered[gIndex].assetIdentifiers.firstIndex(of: identifier),
           iIndex + 1 < ordered[gIndex].assetIdentifiers.count {
            focusedIdentifier = ordered[gIndex].assetIdentifiers[iIndex + 1]
            focusedGroupKey = ordered[gIndex].groupKey
            return
        }
        // advance group
        if let key = focusedGroupKey,
           let gIndex = ordered.firstIndex(where: { $0.groupKey == key }),
           gIndex + 1 < ordered.count {
            let next = ordered[gIndex + 1]
            focusedGroupKey = next.groupKey
            focusedIdentifier = next.assetIdentifiers.first
        } else {
            focusedGroupKey = first.groupKey
            focusedIdentifier = first.assetIdentifiers.first
        }
    }

    /// Up: previous photo, stepping back a group at the start of one.
    public func focusPrevious() {
        let ordered = visibleGroups
        guard let key = focusedGroupKey,
              let gIndex = ordered.firstIndex(where: { $0.groupKey == key }),
              let identifier = focusedIdentifier,
              let iIndex = ordered[gIndex].assetIdentifiers.firstIndex(of: identifier) else {
            focusNext()
            return
        }
        if iIndex > 0 {
            focusedIdentifier = ordered[gIndex].assetIdentifiers[iIndex - 1]
        } else if gIndex > 0 {
            let previous = ordered[gIndex - 1]
            focusedGroupKey = previous.groupKey
            focusedIdentifier = previous.assetIdentifiers.last
        }
    }

    /// Jump to the next group with something still unmarked, from wherever
    /// focus currently sits (or from the start). Three thousand groups is a
    /// scroll; this is the shortcut through it.
    public func focusNextUnfinishedGroup() {
        let ordered = visibleGroups
        guard !ordered.isEmpty else { return }
        let start: Int
        if let key = focusedGroupKey,
           let idx = ordered.firstIndex(where: { $0.groupKey == key }) {
            start = idx + 1
        } else {
            start = 0
        }
        for offset in 0..<ordered.count {
            let group = ordered[(start + offset) % ordered.count]
            guard !reviewedGroupKeys.contains(group.groupKey),
                  group.assetIdentifiers.contains(where: { !isMarked($0) }) else { continue }
            focusedGroupKey = group.groupKey
            focusedIdentifier = group.assetIdentifiers.first { !isMarked($0) }
            return
        }
    }

    /// Groups the review stream shows, honoring the unfinished filter, newest
    /// first. The engine stays chronological (its ordering is reference
    /// behaviour the parity fixture pins); the display is presentation, and
    /// the freshest duplicates are the ones worth triaging first.
    public var visibleGroups: [Group] {
        let ordered = Array(groups.reversed())
        guard showOnlyUnfinished else { return ordered }
        return ordered.filter { !$0.assetIdentifiers.allSatisfy(isMarked) }
    }

    // MARK: - Compare-mode movement (fullscreen, one group at a time)

    /// Step forward inside the compare group only; clamps at the group's end
    /// (fullscreen compare never spills into the next group).
    public func advanceWithinFocusedGroup() {
        guard let group = compareGroup,
              group.assetIdentifiers.indices.contains(compareIndex) else { return }
        let next = compareIndex + 1
        guard group.assetIdentifiers.indices.contains(next) else { return }
        compareIndex = next
        focusedIdentifier = group.assetIdentifiers[next]
    }

    public func retreatWithinFocusedGroup() {
        guard let group = compareGroup,
              group.assetIdentifiers.indices.contains(compareIndex) else { return }
        let previous = compareIndex - 1
        guard group.assetIdentifiers.indices.contains(previous) else { return }
        compareIndex = previous
        focusedIdentifier = group.assetIdentifiers[previous]
    }

    public func openCompare(_ group: Group) {
        compareGroup = group
        focusedGroupKey = group.groupKey
        // Resume at the first unmarked member — reopening a group lands where
        // the deciding actually happens.
        compareIndex = group.assetIdentifiers.firstIndex { !isMarked($0) } ?? 0
        focusedIdentifier = group.assetIdentifiers[compareIndex]
    }

    public func closeCompare() {
        compareGroup = nil
        compareIndex = 0
    }

    /// Enter in compare mode: the group counts as reviewed (its key joins
    /// `reviewedGroupKeys`, which the stream renders as the quiet green ring)
    /// and the sheet closes.
    public func validateCompareGroup(onClose: () -> Void) {
        if let group = compareGroup {
            markGroupReviewed(group)
        }
        closeCompare()
        onClose()
    }

    /// Inside compare mode: the identifier currently shown full-size.
    public var compareIdentifier: String? {
        guard let group = compareGroup,
              group.assetIdentifiers.indices.contains(compareIndex)
        else { return nil }
        return group.assetIdentifiers[compareIndex]
    }

    private func handleCompareTap(_ identifier: String) {
        toggleMark(identifier)
    }

    // MARK: - Commit

    public func commit() async {
        guard !reclusterPending else { return }   // membership is mid-swap
        let plan = currentPlan()
        guard plan.ok, !plan.deleteIdentifiers.isEmpty else {
            phase = .done(CommitOutcome(movedCount: 0, skipped: [:],
                                        error: "nothing to delete"))
            return
        }
        phase = .committing
        let committer = committerFactory(loader, sensitivity.rawValue)
        do {
            let outcome = try await committer.commit(plan: plan)
            // The moved photos are gone; forget their marks. Skips keep theirs
            // so the user sees exactly what still stands.
            for identifier in outcome.moved {
                marks[identifier] = nil
                overrides[identifier] = nil
            }
            invalidatePlan()
            // Drop the moved photos from every group so "keep reviewing" shows
            // only what still exists — a group card must not render ghosts of
            // photos Recently Deleted now holds.
            if !outcome.moved.isEmpty {
                let moved = Set(outcome.moved)
                groups = groups.compactMap { group in
                    let survivors = group.assetIdentifiers.filter { !moved.contains($0) }
                    guard survivors.count >= 2 else { return nil }
                    var g = group
                    g.assetIdentifiers = survivors
                    return g
                }
            }
            persist()
            undoStack = []
            phase = .done(outcome)
        } catch {
            phase = .done(CommitOutcome(movedCount: 0, skipped: [:],
                                        error: "could not reach your photo library"))
        }
    }

    public func backToReview() {
        phase = .review
    }

    public func restart() {
        phase = .onboarding
        groups = []
        marks = [:]
        overrides = [:]
        reviewedGroupKeys = []
        restoreNotice = nil
        scanFailureMessage = nil
        undoStack = []
        clearFocus()
        compareGroup = nil
        compareIndex = 0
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

    private func persist() {
        guard !groups.isEmpty else { return }   // nothing to attach decisions to
        let fingerprint = SessionFingerprint(
            settings: currentSettings,
            groups: groups,
            assetIdentifiers: Array(assetsByIdentifier.keys)
        )
        let selections = marks.map { identifier, action in
            SavedSelection(identifier: identifier, action: action,
                           overrides: Array(overrides[identifier] ?? [])
                               .sorted { $0.rawValue < $1.rawValue },
                           reason: nil)
        }
        .sorted { $0.identifier < $1.identifier }
        let state = SessionState(
            fingerprint: fingerprint.value,
            sensitivity: sensitivity.rawValue,
            selections: selections,
            reviewedGroupKeys: reviewedGroupKeys.sorted(),
            libraryChangeToken: loadedAssetsToken ?? tokens.captureToken()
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
    /// The end labels and the settled stops' names (plan.md, Decision 6).
    /// Interpolated stops have no word of their own — calibration never
    /// measured them — so the UI labels only the ends and the middle.
    public var displayName: String {
        switch self {
        case .closer: return "Look closer"
        case .slightlyCloser: return "A little closer"
        case .normal: return "Normal"
        case .slightlyWider: return "A little wider"
        case .wider: return "Look wider"
        }
    }
}

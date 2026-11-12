import Foundation
import KeepersCore
import KeepersPhotoKit

/// The app's whole flow, as one testable state machine: authorize → scan →
/// review → (re-check) → commit. The port of `keepers/review.py`'s ReviewModel
/// plus the scan orchestration of `keepers/jobs.py`, minus everything the
/// rewrite does differently (in-process PhotoKit, no analysis.json).
///
/// ObservableObject rather than @Observable: the app floor is macOS 13
/// (plan.md, Decision 2) and @Observable needs 14. `@MainActor` so every UI
/// mutation lands on one thread.
@MainActor
public final class AppModel: ObservableObject {
    public enum Phase: Equatable {
        case onboarding
        case scanning
        case review
        case committing
        case done(CommitOutcome)
    }

    public enum AuthorizationStatus: Equatable {
        case notDetermined
        case denied
        case granted
    }

    @Published public private(set) var phase: Phase = .onboarding
    @Published public private(set) var authorization: AuthorizationStatus = .notDetermined
    @Published public private(set) var groups: [Group] = []
    @Published public private(set) var scanProgress: Double = 0
    @Published public private(set) var scanLabel: String = ""
    @Published public private(set) var sensitivity: GroupingSettings.Sensitivity = .normal
    @Published public private(set) var staleSessionDetected = false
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

    private let loader: LibraryLoader
    private let committerFactory: (LibraryLoader, String) -> Committer
    private let store: SessionStore
    public private(set) var assetsByIdentifier: [String: AssetSnapshot] = [:]

    public init(
        loader: LibraryLoader,
        store: SessionStore = .defaultStore(),
        committerFactory: @escaping (LibraryLoader, String) -> Committer = {
            Committer(loader: $0, log: DeletionLog.defaultLog(), sensitivity: $1)
        }
    ) {
        self.loader = loader
        self.store = store
        self.committerFactory = committerFactory
    }

    // MARK: - Authorization

    public func requestAccess() async {
        let granted = await PhotoKitLibraryAdapter.requestAuthorization()
        authorization = granted ? .granted : .denied
    }

    /// Onboarding's single action: request access, and scan immediately when
    /// it is granted (the intent doc: "the button itself is the action").
    public func requestAccessThenScan() async {
        await requestAccess()
        if authorization == .granted {
            await scan()
        }
    }

    // MARK: - Sensitivity
    /// The three named sensitivities (plan.md, Decision 6) are the only way
    /// clustering settings change — no raw numbers ever reach the UI.
    ///
    /// Rescan on change: membership is a *function of the settings*, so
    /// switching modes regroups. When the new grouping's fingerprint happens
    /// to match the saved session (only possible switching back to a mode
    /// with an unchanged library), the marks restore; otherwise the fresh
    /// state stands (the same contract as a library-changed rescan).
    public func changeSensitivity(to sensitivity: GroupingSettings.Sensitivity) async {
        guard sensitivity != self.sensitivity, authorization == .granted else { return }
        await scan(sensitivity: sensitivity)
    }

    public func refreshAuthorizationStatus(_ status: AuthorizationStatus) {
        authorization = status
    }

    // MARK: - Scan

    /// Load the library, group it, and restore any decisions that still match.
    ///
    /// The Vision feature-print comparer is **always** part of the scan —
    /// without it, "similar" is never computed and the three sensitivity
    /// modes degrade to pure time-window tweaks, which the user rightly
    /// noticed as "no effect" (the photos' similarity signal pays off only
    /// in confidence, but it must be *measured* for that to happen).
    ///
    /// Order: enumerate → cluster (membership) → measure pair distances →
    /// finalize confidence with the mode's threshold. Membership never
    /// depends on similarity, so the sensitivity picker only changes how
    /// *strictly* time-far-walking groups are formed and how much corroboration
    /// the confidence needs — never the safety rules.
    ///
    /// Switching modes is cheap by design: the loaded library is reused
    /// while PhotoKit reports it unchanged (change-token gate below), and
    /// the shared comparer's memoized distances survive across switches —
    /// a re-pick costs a re-cluster, not a full rescan.
    ///
    /// Loaded assets + the library state they came from, and one shared
    /// comparer per app run (its memoized pair distances are the expensive
    /// part of a scan: thumbnail fetch + Vision per photo).
    private var loadedAssets: [AssetSnapshot]?
    private var loadedAssetsToken: String?
    private let sharedComparer = FeaturePrintComparer()

    public func scan(sensitivity: GroupingSettings.Sensitivity = .normal,
                     comparer: ImageComparer? = nil) async {
        guard authorization == .granted else { return }
        phase = .scanning
        scanProgress = 0
        scanLabel = "Preparing your library"
        self.sensitivity = sensitivity

        do {
            // Reuse the loaded library when PhotoKit still reports it
            // unchanged since the load. The change token is the same gate
            // the staleness banner uses; a new photo anywhere forces a
            // genuine re-enumeration.
            let token = LibraryChangeGate.captureToken()
            if loadedAssets == nil || token != loadedAssetsToken {
                let assets = try await loader.loadAll()
                loadedAssets = assets
                loadedAssetsToken = token
            }
            guard let assets = loadedAssets else { return }
            assetsByIdentifier = Dictionary(uniqueKeysWithValues:
                assets.map { ($0.localIdentifier, $0) })
            scanProgress = 0.3
            scanLabel = "Finding similar photos"

            let settings = sensitivity.settings
            let effectiveComparer = comparer ?? sharedComparer
            // Off the main actor: the whole run (thumbnail fetches for
            // prints + pairing) is background work; a main-thread call gets
            // nil = uncomparable by the comparer's own guard.
            let finalResult = await Task.detached(priority: .userInitiated) {
                groupAssets(assets, settings: settings, comparer: effectiveComparer)
            }.value
            scanProgress = 0.9

            groups = finalResult.groups
            scanProgress = 1
            scanLabel = ""

            restoreSessionIfFresh(result: finalResult, settings: settings,
                                  assetIdentifiers: Array(assetsByIdentifier.keys))
            phase = .review
        } catch {
            // A failed scan is a quiet, honest stop: no partial groups, no
            // silent retry. The screen still says one calm line.
            groups = []
            loadedAssets = nil
            loadedAssetsToken = nil
            phase = .onboarding
            scanLabel = "Could not read your photo library"
        }
    }

    /// Apply the saved session only when it matches this scan *and* the
    /// library itself has not changed since the session was saved. Two
    /// independent gates, both fail-closed:
    ///  - fingerprint — this analysis is the one the decisions belong to;
    ///  - PhotoKit change token — nothing at all touched the library since.
    /// Either mismatch sets `staleSessionDetected`; decisions are never
    /// silently applied.
    private func restoreSessionIfFresh(result: GroupingResult,
                                       settings: GroupingSettings,
                                       assetIdentifiers: [String]) {
        marks = [:]
        overrides = [:]
        reviewedGroupKeys = []
        staleSessionDetected = false

        guard let saved = try? store.load() else { return }
        if !LibraryChangeGate.isUnchanged(since: saved.libraryChangeToken) {
            staleSessionDetected = true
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
            }
            reviewedGroupKeys = Set(saved.reviewedGroupKeys)
        case .stale:
            staleSessionDetected = true
        }
    }

    // MARK: - Review

    public var markedCount: Int {
        marks.values.filter { $0 == .delete }.count
    }

    /// Commit is armed by a valid plan with at least one deletion — the same
    /// plan the commit path re-validates, so the button can only promise what
    /// the plan allows.
    public var canCommit: Bool {
        let plan = currentPlan()
        return plan.ok && !plan.deleteIdentifiers.isEmpty
    }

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

    public func dismissStaleNotice() {
        staleSessionDetected = false
    }

    // MARK: - Keyboard focus (Space marks, arrows move)

    /// Where the keyboard flow points. Groups in chronological order; index
    /// within the group. `nil` position = no focus yet.
    @Published public private(set) var focusedGroupKey: String?
    @Published public private(set) var focusedIdentifier: String?

    /// Space: mark or unmark the focused photo.
    public func toggleFocusedMark() {
        guard let identifier = focusedIdentifier else { return }
        handleTileTap(identifier)
    }

    /// Enter/down: next photo, advancing to the next group at the end of one.
    public func focusNext() {
        guard !groups.isEmpty else { return }
        if let key = focusedGroupKey,
           let gIndex = groups.firstIndex(where: { $0.groupKey == key }),
           let identifier = focusedIdentifier,
           let iIndex = groups[gIndex].assetIdentifiers.firstIndex(of: identifier),
           iIndex + 1 < groups[gIndex].assetIdentifiers.count {
            focusedIdentifier = groups[gIndex].assetIdentifiers[iIndex + 1]
            focusedGroupKey = groups[gIndex].groupKey
            return
        }
        // advance group
        if let key = focusedGroupKey,
           let gIndex = groups.firstIndex(where: { $0.groupKey == key }),
           gIndex + 1 < groups.count {
            let next = groups[gIndex + 1]
            focusedGroupKey = next.groupKey
            focusedIdentifier = next.assetIdentifiers.first
        } else {
            focusedGroupKey = groups[0].groupKey
            focusedIdentifier = groups[0].assetIdentifiers.first
        }
    }

    /// Up: previous photo, stepping back a group at the start of one.
    public func focusPrevious() {
        guard !groups.isEmpty else { return }
        guard let key = focusedGroupKey,
              let gIndex = groups.firstIndex(where: { $0.groupKey == key }),
              let identifier = focusedIdentifier,
              let iIndex = groups[gIndex].assetIdentifiers.firstIndex(of: identifier) else {
            focusNext()
            return
        }
        if iIndex > 0 {
            focusedIdentifier = groups[gIndex].assetIdentifiers[iIndex - 1]
        } else if gIndex > 0 {
            let previous = groups[gIndex - 1]
            focusedGroupKey = previous.groupKey
            focusedIdentifier = previous.assetIdentifiers.last
        }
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

    private func clearFocus() {
        focusedGroupKey = nil
        focusedIdentifier = nil
    }

    // MARK: - Tile interaction

    /// The tap on one photo tile. Protected items refuse the mark *once* and
    /// install their specific override instead — the second tap is the
    /// explicit unlock (plan.py's per-asset override flow, made visible).
    public func handleTileTap(_ identifier: String) {
        toggleMark(identifier)
    }

    /// Tap a photo → mark for deletion. Tap again → unmark. Kept is the default
    /// (the intent doc's "kept is unmarked").
    public func toggleMark(_ identifier: String) {
        guard marks[identifier] != nil || assetsByIdentifier[identifier] != nil else { return }
        if marks[identifier] == .delete {
            marks[identifier] = nil
        } else {
            marks[identifier] = .delete
        }
        persist()
    }

    /// An explicit per-item unlock (favorite / edited / hidden / video).
    /// Never silent: the user pressed the label's button.
    public func toggleOverride(_ identifier: String, _ code: OverrideCode) {
        var codes = overrides[identifier] ?? []
        if codes.contains(code) {
            codes.remove(code)
        } else {
            codes.insert(code)
        }
        overrides[identifier] = codes.isEmpty ? nil : codes
        persist()
    }

    public func hasOverride(_ identifier: String, _ code: OverrideCode) -> Bool {
        overrides[identifier]?.contains(code) ?? false
    }

    public func markGroupReviewed(_ group: Group) {
        reviewedGroupKeys.insert(group.groupKey)
        persist()
    }

    /// The validated plan for the current marks. Recomputed from scratch every
    /// time — the commit screen shows the plan, never UI state.
    public func currentPlan() -> DeletionPlan {
        buildPlan(
            groups: groups,
            assetsByIdentifier: assetsByIdentifier,
            selections: marks,
            overrides: overrides,
            settings: ["sensitivity": sensitivity.rawValue]
        )
    }

    // MARK: - Commit

    public func commit() async {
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
            }
            persist()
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
        staleSessionDetected = false
        // "Start over" means from zero: drop the cached library so the next
        // scan re-enumerates (the shared comparer keeps its distances —
        // they are per-photo facts, not per-scan state, and the library is
        // re-checked by the change token anyway).
        loadedAssets = nil
        loadedAssetsToken = nil
    }

    // MARK: - Persistence

    private func persist() {
        let fingerprint = SessionFingerprint(
            settings: sensitivity.settings,
            groups: groups,
            assetIdentifiers: Array(assetsByIdentifier.keys)
        )
        let selections = marks.map { identifier, action in
            SavedSelection(identifier: identifier, action: action,
                           overrides: Array(overrides[identifier] ?? []),
                           reason: nil)
        }
        .sorted { $0.identifier < $1.identifier }
        let state = SessionState(
            fingerprint: fingerprint.value,
            sensitivity: sensitivity.rawValue,
            selections: selections,
            reviewedGroupKeys: reviewedGroupKeys.sorted(),
            libraryChangeToken: LibraryChangeGate.captureToken()
        )
        try? store.save(state)
    }
}

extension GroupingSettings.Sensitivity {
    /// The three user-facing names (plan.md, Decision 6). These words are the
    /// whole settings surface — no numbers, no panel.
    public var displayName: String {
        switch self {
        case .closer: return "Look closer"
        case .normal: return "Normal"
        case .wider: return "Look wider"
        }
    }
}

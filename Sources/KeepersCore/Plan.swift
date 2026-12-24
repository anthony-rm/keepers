import Foundation

/// The validated deletion plan: selections turned into an executable,
/// safety-checked verdict.
///
/// Everything the UI shows is recomputed from the plan, never from stale UI
/// state. Protection rules:
///
/// * a favorite / hidden / edited asset needs an explicit `.protect` override;
/// * every identifier must exist and belong to a reviewed group;
/// * at least one asset must survive the whole plan (the library-level rule —
///   about nuking the entire library, not about any one group).
///
/// The former per-group "never delete a group in full" rule was removed
/// 2026-11-16 by user decision: a duplicate group is extra copies the user
/// marked, not a set containing an essential member, and its escape hatch
/// (the `.deleteAll` override) had no UI path — so the rule could only ever
/// silently spare one photo nobody asked to keep.
public enum PlanAction: String, Hashable, Sendable, Codable {
    case keep
    case delete
}

public enum OverrideCode: String, Hashable, Sendable, CaseIterable, Codable {
    case protect
    /// Legacy of the video era. Videos are no longer loaded or compared, so
    /// nothing needs or produces this override; it stays in the enum only so
    /// old session files decode as a recognized override instead of a parse
    /// failure. Nothing acts on it.
    case video
    /// Legacy of the removed full-group rule (2026-11-16). Kept so old
    /// session files decode as a recognized override instead of a parse
    /// failure; nothing acts on it.
    case deleteAll = "delete_all"
}

public enum ViolationCode: String, Hashable, Sendable {
    case unknownIdentifier = "unknown_uuid"
    case notInGroup = "not_in_group"
    /// Legacy of the removed full-group rule: buildPlan no longer emits it.
    /// Old deletion-log entries carrying it decode fine — the code is simply
    /// never produced and never blocks.
    case deleteAllInGroup = "delete_all_in_group"
    case deleteFavorite = "delete_favorite"
    case deleteEdited = "delete_edited"
    case deleteHidden = "delete_hidden"
    /// Legacy of the video era: buildPlan no longer emits it because videos
    /// are never loaded. Kept so old deletion-log entries decode and the
    /// exhaustive switches stay stable.
    case deleteVideo = "delete_video"
    /// A Leave Alone rule (album or quiet date range) protects this asset.
    /// Never overridable per photo.
    case deleteProtectedByRule = "delete_protected_by_rule"
    case noAssetSurvives = "no_asset_survives"
    /// Only reachable from restored session state: a saved override string that
    /// is not one of `OverrideCode`. Typed in-memory code cannot produce it.
    case unknownOverride = "unknown_override"

    /// Violations that make the plan unexecutable.
    public var isBlocking: Bool {
        switch self {
        case .unknownIdentifier, .notInGroup, .noAssetSurvives, .unknownOverride,
             .deleteFavorite, .deleteEdited, .deleteHidden, .deleteVideo,
             .deleteProtectedByRule:
            return true
        case .deleteAllInGroup:
            return false
        }
    }
}

public struct Violation: Hashable, Sendable {
    public var code: ViolationCode
    public var message: String
    public var identifier: String?
    public var groupId: String?

    public init(code: ViolationCode, message: String, identifier: String? = nil, groupId: String? = nil) {
        self.code = code
        self.message = message
        self.identifier = identifier
        self.groupId = groupId
    }
}

public struct PlanItem: Hashable, Sendable {
    public var identifier: String
    public var action: PlanAction
    public var groupId: String?
    public var reason: String

    public init(identifier: String, action: PlanAction, groupId: String? = nil, reason: String = "") {
        self.identifier = identifier
        self.action = action
        self.groupId = groupId
        self.reason = reason
    }
}

/// Raised by `buildPlan` in strict mode when anything at all is wrong.
public struct PlanRejected: Error, Sendable {
    public var violations: [Violation]
    public var message: String {
        violations.isEmpty
            ? "invalid plan"
            : violations.map { "\($0.code.rawValue): \($0.message)" }.joined(separator: "; ")
    }
}

public struct DeletionPlan: Sendable {
    public var items: [String: PlanItem]
    public var violations: [Violation]
    public var overrides: [String: Set<OverrideCode>]
    public var settings: [String: String]

    public init(
        items: [String: PlanItem] = [:],
        violations: [Violation] = [],
        overrides: [String: Set<OverrideCode>] = [:],
        settings: [String: String] = [:]
    ) {
        self.items = items
        self.violations = violations
        self.overrides = overrides
        self.settings = settings
    }

    /// Executable when no blocking violation exists. Reverted items are already
    /// `keep`, so they neither get deleted nor invalidate the plan. Whether the
    /// plan is *empty* is the caller's business (nothing to commit is not an
    /// error, it just leaves the commit button disabled).
    public var ok: Bool {
        !violations.contains { $0.code.isBlocking }
    }

    public var deleteIdentifiers: [String] {
        items.values.filter { $0.action == .delete }.map(\.identifier).sorted()
    }

    public var keepIdentifiers: [String] {
        items.values.filter { $0.action == .keep }.map(\.identifier).sorted()
    }

    public var deleteCount: Int { items.values.filter { $0.action == .delete }.count }
    public var keepCount: Int { items.values.filter { $0.action == .keep }.count }

    public var groupsAffected: Int {
        Set(items.values.filter { $0.action == .delete }.compactMap(\.groupId)).count
    }

    public var violationsByCode: [ViolationCode] {
        violations.map(\.code)
    }
}

/// Validate `selections` into a `DeletionPlan`.
///
/// - Parameters:
///   - selections: identifier → keep/delete, as the user left them.
///   - overrides: explicit per-identifier unlocks.
///   - unknownOverrides: override strings restored from a session file that
///     this build does not recognize. Reported as `.unknownOverride`, then
///     ignored — the safe reading is "no unlock was granted".
///   - reasons: optional human-readable rationale per identifier (audit trail).
public func buildPlan(
    groups: [Group],
    assetsByIdentifier: [String: AssetSnapshot],
    selections: [String: PlanAction],
    overrides: [String: Set<OverrideCode>] = [:],
    unknownOverrides: [String: [String]] = [:],
    reasons: [String: String] = [:],
    settings: [String: String] = [:],
    protectedIdentifiers: Set<String> = []
) -> DeletionPlan {
    var violations: [Violation] = []
    var items: [String: PlanItem] = [:]

    var groupOf: [String: String] = [:]
    for group in groups {
        for identifier in group.assetIdentifiers {
            groupOf[identifier] = group.groupId
        }
    }

    // Sorted so violations come out in a stable order across runs.
    for identifier in unknownOverrides.keys.sorted() {
        for code in unknownOverrides[identifier]!.sorted() {
            violations.append(Violation(
                code: .unknownOverride,
                message: "override '\(code)' is not recognised",
                identifier: identifier
            ))
        }
    }

    for identifier in selections.keys.sorted() {
        guard let asset = assetsByIdentifier[identifier] else {
            violations.append(Violation(
                code: .unknownIdentifier,
                message: "asset \(identifier) does not exist in the library",
                identifier: identifier
            ))
            continue
        }
        guard let groupId = groupOf[identifier] else {
            violations.append(Violation(
                code: .notInGroup,
                message: "asset \(identifier) is not part of any reviewed group",
                identifier: identifier
            ))
            continue
        }

        var action = selections[identifier]!
        let codes = overrides[identifier] ?? []

        // Protection cascade, in the plan's precedence order: the first match
        // wins and reverts the item, and later rules do not also fire.
        if action == .delete {
            if protectedIdentifiers.contains(identifier) {
                violations.append(Violation(
                    code: .deleteProtectedByRule,
                    message: "\(identifier) is protected by your Leave Alone rules",
                    identifier: identifier, groupId: groupId
                ))
                action = .keep
            } else if asset.isFavorite && !codes.contains(.protect) {
                violations.append(Violation(
                    code: .deleteFavorite,
                    message: "\(identifier) is favorited; an explicit override is required",
                    identifier: identifier, groupId: groupId
                ))
                action = .keep
            } else if asset.isEdited && !codes.contains(.protect) {
                violations.append(Violation(
                    code: .deleteEdited,
                    message: "\(identifier) has edits; an explicit override is required",
                    identifier: identifier, groupId: groupId
                ))
                action = .keep
            } else if asset.isHidden && !codes.contains(.protect) {
                violations.append(Violation(
                    code: .deleteHidden,
                    message: "\(identifier) is hidden; an explicit override is required",
                    identifier: identifier, groupId: groupId
                ))
                action = .keep
            }
        }

        items[identifier] = PlanItem(
            identifier: identifier,
            action: action,
            groupId: groupId,
            reason: reasons[identifier] ?? ""
        )
    }

    // Any group member the user never touched stays kept.
    for group in groups {
        for identifier in group.assetIdentifiers where items[identifier] == nil {
            items[identifier] = PlanItem(
                identifier: identifier,
                action: .keep,
                groupId: group.groupId,
                reason: reasons[identifier] ?? "not selected"
            )
        }
    }

    // -- library-level rule --------------------------------------------------
    // (The former per-group "never delete a group in full" rule was removed
    // 2026-11-16 by user decision — see this file's header. What remains is
    // the library-level guard: a plan that would delete every asset in the
    // library is refused, which is about nuking the whole library, not about
    // sparing one photo per group.)
    if !items.isEmpty && !items.values.contains(where: { $0.action == .keep }) {
        violations.append(Violation(
            code: .noAssetSurvives,
            message: "the plan would delete every asset; refusing"
        ))
    }

    let plan = DeletionPlan(items: items, violations: violations, overrides: overrides, settings: settings)
    return plan
}

/// Strict variant: throws `PlanRejected` when the plan carries any violation.
public func buildPlanStrict(
    groups: [Group],
    assetsByIdentifier: [String: AssetSnapshot],
    selections: [String: PlanAction],
    overrides: [String: Set<OverrideCode>] = [:],
    unknownOverrides: [String: [String]] = [:],
    reasons: [String: String] = [:],
    settings: [String: String] = [:],
    protectedIdentifiers: Set<String> = []
) throws -> DeletionPlan {
    let plan = buildPlan(
        groups: groups,
        assetsByIdentifier: assetsByIdentifier,
        selections: selections,
        overrides: overrides,
        unknownOverrides: unknownOverrides,
        reasons: reasons,
        settings: settings,
        protectedIdentifiers: protectedIdentifiers
    )
    if !plan.violations.isEmpty {
        throw PlanRejected(violations: plan.violations)
    }
    return plan
}

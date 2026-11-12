import Foundation

/// The validated deletion plan: selections turned into an executable,
/// safety-checked verdict. The port of `triphotos/plan.py`.
///
/// Everything the commit screen shows is recomputed from the plan, never from
/// UI state (the Python app's hard rule, kept). Protection rules:
///
/// * a group may never be deleted in full, unless the user sets an explicit
///   `.deleteAll` override on one of its members;
/// * a favorite / hidden / edited asset needs an explicit `.protect` override;
/// * a video needs an explicit `.video` override;
/// * every identifier must exist and belong to a reviewed group;
/// * at least one asset must survive the whole plan.
public enum PlanAction: String, Hashable, Sendable, Codable {
    case keep
    case delete
}

public enum OverrideCode: String, Hashable, Sendable, CaseIterable, Codable {
    case protect
    case video
    /// Deliberately delete an entire group. Never inferred, always explicit.
    case deleteAll = "delete_all"
}

public enum ViolationCode: String, Hashable, Sendable {
    case unknownIdentifier = "unknown_uuid"
    case notInGroup = "not_in_group"
    case deleteAllInGroup = "delete_all_in_group"
    case deleteFavorite = "delete_favorite"
    case deleteEdited = "delete_edited"
    case deleteHidden = "delete_hidden"
    case deleteVideo = "delete_video"
    case noAssetSurvives = "no_asset_survives"
    /// Only reachable from restored session state: a saved override string that
    /// is not one of `OverrideCode`. Typed in-memory code cannot produce it.
    case unknownOverride = "unknown_override"

    /// Violations that make the plan unexecutable.
    ///
    /// `.deleteAllInGroup` is deliberately absent: a whole-group selection is
    /// *reverted* to keep, so that group is already safe, and a full-group slip
    /// in one group must never block deleting superseded photos in the rest.
    /// This rule has its own regression test in the Python suite
    /// (`test_delete_all_does_not_block_valid_deletions_in_other_groups`) and is
    /// ported as such.
    public var isBlocking: Bool {
        switch self {
        case .unknownIdentifier, .notInGroup, .noAssetSurvives, .unknownOverride,
             .deleteFavorite, .deleteEdited, .deleteHidden, .deleteVideo:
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
    settings: [String: String] = [:]
) -> DeletionPlan {
    var violations: [Violation] = []
    var items: [String: PlanItem] = [:]

    var groupOf: [String: String] = [:]
    var groupMembers: [String: [String]] = [:]
    for group in groups {
        for identifier in group.assetIdentifiers {
            groupOf[identifier] = group.groupId
        }
        groupMembers[group.groupId] = group.assetIdentifiers
    }

    // Sorted so violations come out in a stable order across runs — the Python
    // engine sorts the same way for the same reason.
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
            if asset.isFavorite && !codes.contains(.protect) {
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
            } else if asset.isVideo && !codes.contains(.video) {
                violations.append(Violation(
                    code: .deleteVideo,
                    message: "\(identifier) is a video; deleting it requires an explicit override",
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

    // -- group-level rules ---------------------------------------------------
    for group in groups {
        let members = groupMembers[group.groupId] ?? []
        let deletes = members.filter { items[$0]?.action == .delete }
        guard !members.isEmpty, deletes.count == members.count else { continue }
        if !members.contains(where: { overrides[$0]?.contains(.deleteAll) == true }) {
            violations.append(Violation(
                code: .deleteAllInGroup,
                message: "group \(group.groupId) would be deleted in full; at least one asset must be kept",
                groupId: group.groupId
            ))
            for identifier in deletes {
                items[identifier]?.action = .keep
                items[identifier]?.reason = "reverted: full-group deletion blocked"
            }
        }
    }

    // -- library-level rule --------------------------------------------------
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
    settings: [String: String] = [:]
) throws -> DeletionPlan {
    let plan = buildPlan(
        groups: groups,
        assetsByIdentifier: assetsByIdentifier,
        selections: selections,
        overrides: overrides,
        unknownOverrides: unknownOverrides,
        reasons: reasons,
        settings: settings
    )
    if !plan.violations.isEmpty {
        throw PlanRejected(violations: plan.violations)
    }
    return plan
}

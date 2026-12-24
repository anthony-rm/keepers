import Foundation

/// What the library says about an asset *right now*, re-read at commit time.
///
/// Fail-closed contract: anything other than `.verified` means protected,
/// never "safe to delete". `.unverified` means PhotoKit itself did not
/// answer — not that a subprocess failed.
public enum LiveState: Hashable, Sendable {
    /// Present in the library, with the flags the plan's protection rules use.
    case verified(LiveFlags)
    /// Gone from the library since the scan. Never a delete candidate.
    case missing
    /// PhotoKit did not answer for this identifier.
    case unverified

    public var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }

    /// True when the asset must not be deleted without an explicit override.
    public var isProtected: Bool {
        switch self {
        case .verified(let flags): return flags.isProtected
        case .missing, .unverified: return true
        }
    }

    public var protectionReason: ProtectionReason? {
        switch self {
        case .unverified: return .unverified
        case .missing: return .missing
        case .verified(let flags): return flags.protectionReason
        }
    }
}

/// Committable live flags. Split out so `.verified` carries only what matters.
public struct LiveFlags: Hashable, Sendable {
    public var isFavorite: Bool
    public var isHidden: Bool
    public var hasAdjustments: Bool
    /// Live scan data used by Leave Alone rules at commit time. Nil means
    /// "unknown" and is protected whenever a rule needs it.
    public var creationDate: Date?
    public var albumIDs: Set<String>?

    public init(isFavorite: Bool = false, isHidden: Bool = false,
                hasAdjustments: Bool = false, creationDate: Date? = nil,
                albumIDs: Set<String>? = nil) {
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasAdjustments = hasAdjustments
        self.creationDate = creationDate
        self.albumIDs = albumIDs
    }

    public var isProtected: Bool { isFavorite || isHidden || hasAdjustments }

    /// First reason in the plan's precedence order, or nil when freely deletable.
    public var protectionReason: ProtectionReason? {
        if isFavorite { return .favorite }
        if hasAdjustments { return .edited }
        if isHidden { return .hidden }
        return nil
    }
}

public enum ProtectionReason: String, Hashable, Sendable, CaseIterable {
    case unverified
    case missing
    case favorite
    case edited
    case hidden
    case rule
}

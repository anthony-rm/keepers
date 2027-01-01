import CryptoKit
import Foundation

/// A fingerprint of the *analysis* a set of review decisions was made against.
///
/// It captures exactly what decides the review queue — the grouping settings
/// and the group membership — and nothing that changes on every scan
/// (timestamps, thumbnails, float noise). Stored with the session as a record
/// of the analysis that produced it; restoration itself is gated on the
/// library change token, because marks are per photo and remain valid when a
/// regrouping only changes membership.
public struct SessionFingerprint: Hashable, Sendable {
    public var value: String

    public init(_ value: String) { self.value = value }

    public init(settings: GroupingSettings, groups: [Group], assetIdentifiers: [String]) {
        // Canonical form: settings, then each group's (key, sorted members),
        // then the sorted asset list. The screenshot threshold joins only
        // when it has been diverged from the main print threshold; while it
        // tracks, sessions fingerprint as before.
        var settingsParts = [
            "tight=\(settings.tightSeconds)",
            "loose=\(settings.looseSeconds)",
            "gps=\(settings.gpsMaxMeters)",
            "print=\(settings.featurePrintMaxDistance)",
            "ratio=\(settings.featurePrintPairRatio)",
            "tspan=\(settings.tightMaxSpanSeconds)",
            "lspan=\(settings.looseMaxSpanSeconds)",
            "rapid=\(settings.rapidBurstSeconds)",
            "rmargin=\(settings.rapidBurstLikenessMargin)",
            "attach=\(settings.unmeasuredAttachSeconds)",
            "shots=\(settings.clusterScreenshots)",
        ]
        if !settings.screenshotPrintTracksMain {
            settingsParts.append("sprint=\(settings.screenshotPrintDistance)")
        }
        // Same rule as the screenshot flag: the look-alike flag is analysis
        // state (it adds groups), so it always fingerprints; its threshold
        // joins only when diverged from the main print threshold.
        settingsParts.append("alike=\(settings.clusterLookalikes)")
        if !settings.lookalikePrintTracksMain {
            settingsParts.append("lprint=\(settings.lookalikePrintDistance)")
        }
        let settingsText = settingsParts.joined(separator: ",")

        let groupText = groups
            .map { group in
                "\(group.groupKey):\(group.assetIdentifiers.sorted().joined(separator: ","))"
            }
            .sorted()
            .joined(separator: ";")

        let payload = "settings{\(settingsText)}groups{\(groupText)}assets{\(assetIdentifiers.sorted().joined(separator: ","))}"
        let digest = SHA256.hash(data: Data(payload.utf8))
        self.value = digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// A user decision about one asset, as stored in the session file.
public struct SavedSelection: Hashable, Codable, Sendable {
    public var identifier: String
    public var action: PlanAction
    public var overrides: [OverrideCode]
    public var reason: String?

    public init(identifier: String, action: PlanAction,
                overrides: [OverrideCode] = [], reason: String? = nil) {
        self.identifier = identifier
        self.action = action
        self.overrides = overrides
        self.reason = reason
    }
}

/// One member of a studied group, with the photo revision observed at the time.
public struct SeenGroupMember: Hashable, Codable, Sendable {
    public var identifier: String
    public var revision: String

    public init(identifier: String, revision: String) {
        self.identifier = identifier
        self.revision = revision
    }
}

/// Durable "already seen" memory for one studied group: its exact members and
/// each member's content revision. Matches a group across rescans and library
/// changes only while membership and every member revision are unchanged.
public struct SeenGroupSnapshot: Hashable, Codable, Sendable {
    /// Members sorted by identifier.
    public var members: [SeenGroupMember]
    /// True when the user explicitly finished the group (the "Unfinished only"
    /// filter hides it); false for a group only seen/studied.
    public var finished: Bool

    public init(members: [SeenGroupMember], finished: Bool = false) {
        self.members = members.sorted { $0.identifier < $1.identifier }
        self.finished = finished
    }

    /// Canonical form used to match a current group against saved memory.
    public var signature: String {
        members.map { "\($0.identifier)=\($0.revision)" }.joined(separator: ";")
    }
}

/// Persisted review state for one library scan.
///
/// `groupId` completion is keyed by `groupKey` (stable across rescans), never
/// by `groupId` (a display-order artifact).
public struct SessionState: Codable, Sendable {
    /// Bump when the on-disk shape changes incompatibly.
    public static let currentVersion = 2

    public var version: Int
    public var fingerprint: String
    public var savedAt: Date
    public var sensitivity: String
    public var selections: [SavedSelection]
    /// `groupKey`s the user has finished reviewing.
    public var reviewedGroupKeys: [String]
    /// Opaque PhotoKit change token from the last session (v2+). Absent on
    /// old sessions; absence reads as "cannot prove unchanged" — stale.
    public var libraryChangeToken: String?
    /// `groupKey`s explicitly finished with Finish; "Unfinished only" hides
    /// these. Optional so sessions written before this field still decode.
    public var finishedGroupKeys: [String]?
    /// Durable already-seen groups, independent of the session fingerprint:
    /// restored across library changes while members and their revisions stay
    /// unchanged. Optional so sessions written before this field still decode.
    public var seenGroups: [SeenGroupSnapshot]?

    public init(
        version: Int = SessionState.currentVersion,
        fingerprint: String,
        savedAt: Date = Date(),
        sensitivity: String = "normal",
        selections: [SavedSelection] = [],
        reviewedGroupKeys: [String] = [],
        libraryChangeToken: String? = nil,
        finishedGroupKeys: [String]? = nil,
        seenGroups: [SeenGroupSnapshot]? = nil
    ) {
        self.version = version
        self.fingerprint = fingerprint
        self.savedAt = savedAt
        self.sensitivity = sensitivity
        self.selections = selections
        self.reviewedGroupKeys = reviewedGroupKeys
        self.libraryChangeToken = libraryChangeToken
        self.finishedGroupKeys = finishedGroupKeys
        self.seenGroups = seenGroups
    }
}

public enum SessionStoreError: Error, CustomStringConvertible {
    case unreadable(String)
    case notASession(String)
    case wrongVersion(String, found: Int)

    public var description: String {
        switch self {
        case .unreadable(let name): return "could not read \(name)"
        case .notASession(let name): return "\(name) is not a Keepers session file"
        case .wrongVersion(let name, let found):
            return "\(name) was saved by a different version of Keepers (\(found))"
        }
    }
}

/// Where a saved session's analysis stands relative to the scan now on screen.
public enum SessionFreshness: Hashable, Sendable {
    /// Fingerprints match: identical analysis.
    case fresh
    /// Same library, different grouping (settings or analysis changed).
    /// The fingerprint is recorded for diagnostics; restoration keeps
    /// per-photo decisions and only the group keys that still exist.
    case stale(saved: String, current: String)
}

/// Load/save review state under Application Support.
///
/// `directory` is injectable so tests never touch the real user directory.
public struct SessionStore: Sendable {
    public var fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/Keepers/session.json`, honouring
    /// `KEEPERS_DATA_DIR` for tests and for a portable install.
    public static func defaultStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SessionStore {
        let base: URL
        if let override = environment["KEEPERS_DATA_DIR"], !override.isEmpty {
            base = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let support = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            )[0]
            base = support.appendingPathComponent("Keepers", isDirectory: true)
        }
        return SessionStore(fileURL: base.appendingPathComponent("session.json"))
    }

    public func load(from url: URL? = nil) throws -> SessionState {
        let target = url ?? fileURL
        let data: Data
        do {
            data = try Data(contentsOf: target)
        } catch {
            throw SessionStoreError.unreadable(target.lastPathComponent)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state: SessionState
        do {
            state = try decoder.decode(SessionState.self, from: data)
        } catch {
            throw SessionStoreError.notASession(target.lastPathComponent)
        }
        guard state.version == SessionState.currentVersion else {
            throw SessionStoreError.wrongVersion(target.lastPathComponent, found: state.version)
        }
        return state
    }

    /// Atomic write: a crash mid-save must not truncate the user's decisions.
    public func save(_ state: SessionState, to url: URL? = nil) throws {
        let target = url ?? fileURL
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try data.write(to: target, options: .atomic)
    }

    /// Remove the saved session file (the review bar's "forget" action).
    /// The deletion log is a separate file and is never touched here — it is
    /// the append-only recovery audit.
    public func deleteSession() throws {
        try FileManager.default.removeItem(at: fileURL)
    }

    /// Compare a saved fingerprint against the current analysis.
    public func freshness(of state: SessionState,
                          against current: SessionFingerprint) -> SessionFreshness {
        state.fingerprint == current.value
            ? .fresh
            : .stale(saved: state.fingerprint, current: current.value)
    }
}

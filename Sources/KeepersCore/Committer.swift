import Foundation

/// One commit, recorded. The port of the Python app's `deletion-log.json`
/// entries — same accountability, one entry per commit, plain JSON.
public struct DeletionLogEntry: Codable, Sendable, Equatable {
    public var committedAt: Date
    public var deleted: [String]
    /// identifier → plain-words reason it did not move.
    public var skipped: [String: String]
    public var sensitivity: String

    public init(
        committedAt: Date = Date(),
        deleted: [String],
        skipped: [String: String] = [:],
        sensitivity: String = "normal"
    ) {
        self.committedAt = committedAt
        self.deleted = deleted
        self.skipped = skipped
        self.sensitivity = sensitivity
    }

    /// Human phrases for the outcome card. No codes, no jargon — the UX
    /// contract extends to the log the user might open.
    public var skippedPhrases: [String: String] {
        skipped.mapValues(DeletionLogEntry.phrase(for:))
    }

    /// The complete reason vocabulary, kept here so a reader of the log file
    /// can find every string it might contain.
    private static func phrase(for reason: String) -> String {
        switch reason {
        case "missing": return localized("no longer in your library")
        case "unverified": return localized("could not be checked")
        case "favorite": return localized("marked as a favorite")
        case "edited": return localized("recently edited")
        case "hidden": return localized("hidden")
        default: return reason
        }
    }
}

/// Append-only `DeletionLog.json` — the Swift-side twin of the Python app's
/// `deletion-log.json`, but deliberately a *different file name* so the two
/// apps never append to each other's history while both are installed.
public struct DeletionLog: Sendable {
    public var fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultLog(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DeletionLog {
        DeletionLog(fileURL: SessionStore.defaultStore(environment: environment)
            .fileURL.deletingLastPathComponent()
            .appendingPathComponent("DeletionLog.json"))
    }

    public func entries() throws -> [DeletionLogEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw SessionStoreError.unreadable(fileURL.lastPathComponent)
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([DeletionLogEntry].self, from: data)
        } catch {
            throw SessionStoreError.notASession(fileURL.lastPathComponent)
        }
    }

    /// Newest first, for the in-app move history. A missing or unreadable log
    /// reads as empty rather than blocking the menu item.
    public func recentEntries() -> [DeletionLogEntry] {
        ((try? entries()) ?? []).sorted { $0.committedAt > $1.committedAt }
    }

    /// Append one commit entry, atomically, never rewriting history.
    public func append(_ entry: DeletionLogEntry) throws {
        var all = (try? entries()) ?? []
        all.append(entry)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(all)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }
}

/// The gate that guards one commit from start to finish.
public struct CommitOutcome: Sendable, Equatable {
    public var movedCount: Int
    /// What actually moved, so the model can forget those marks.
    public var moved: [String]
    public var skipped: [String: String]
    public var error: String?

    public var movedAny: Bool { movedCount > 0 }

    public init(movedCount: Int, moved: [String] = [], skipped: [String: String] = [:],
                error: String? = nil) {
        self.movedCount = movedCount
        self.moved = moved
        self.skipped = skipped
        self.error = error
    }
}

/// The commit flow, orchestrated. The port of `keepers/deleter.py`'s `Committer`,
/// reduced to its rule: plan → live re-check → delete → log.
///
/// Order matters and is deliberate:
///  1. the plan must be valid (`ok`) and non-empty;
///  2. every marked asset is re-checked live (favorites/edits/hidden *after* the
///     scan block the commit — hard invariant 3);
///  3. only what survived the re-check is deleted, in one batch;
///  4. the outcome is written to the deletion log whether or not anything moved.
///
/// Never throws for user-facing outcomes: refusals and skips are *values* in
/// `CommitOutcome`, so the UI can render them without an error path. Only
/// infrastructure faults (unreadable log directory) throw, and those leave
/// the library untouched.
public struct Committer: Sendable {
    public var loader: LibraryLoader
    public var checker: LiveStateChecker
    public var log: DeletionLog
    public var sensitivity: String

    public init(
        loader: LibraryLoader,
        checker: LiveStateChecker = LiveStateChecker(),
        log: DeletionLog,
        sensitivity: String = "normal"
    ) {
        self.loader = loader
        self.checker = checker
        self.log = log
        self.sensitivity = sensitivity
    }

    /// Run one commit. Nothing is deleted unless the live re-check passed for
    /// every planned deletion — a partial slip (delete the safe ones, report
    /// the rest) is exactly what the Python app's hard rules exist to prevent.
    public func commit(plan: DeletionPlan) async throws -> CommitOutcome {
        guard plan.ok, !plan.deleteIdentifiers.isEmpty else {
            return CommitOutcome(movedCount: 0, skipped: [:],
                                 error: localized("nothing valid to delete"))
        }

        let (allowed, failures) = try await checker.check(plan: plan, using: loader)

        guard failures.isEmpty else {
            let skipped = Dictionary(
                uniqueKeysWithValues: failures.map { ($0.identifier, $0.reason.rawValue) }
            )
            // The commit stopped *before* any deletion: safe from a stale plan,
            // honest about why, and the log records the attempt.
            try? log.append(DeletionLogEntry(
                deleted: [], skipped: skipped, sensitivity: sensitivity
            ))
            return CommitOutcome(movedCount: 0, skipped: skipped,
                                 error: localized("some photos are protected now"))
        }

        let outcome = try await loader.delete(allowed)
        var skipped = outcome.failed
        for identifier in allowed where !outcome.deleted.contains(identifier) {
            skipped[identifier] = skipped[identifier] ?? "unverified"
        }

        let entry = DeletionLogEntry(
            deleted: outcome.deleted,
            skipped: skipped,
            sensitivity: sensitivity
        )
        try log.append(entry)

        return CommitOutcome(
            movedCount: outcome.deleted.count,
            moved: outcome.deleted,
            skipped: skipped,
            error: skipped.isEmpty ? nil : localized("some photos could not be moved")
        )
    }
}

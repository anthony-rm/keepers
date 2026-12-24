import Foundation

/// The commit-time safety gate, enforced in-process.
///
/// Never trust scan data about protection state — it can be minutes or days
/// stale by the time the user commits. Everything marked for deletion is
/// re-read from the photo library right now, and anything other than a clean
/// verified answer blocks (fail closed). No degradation path, no override
/// prompt: if the live read cannot happen, the commit cannot happen, with one
/// honest error.
public struct LiveStateChecker: Sendable {
    public init() {}

    public struct Failure: Hashable, Sendable, Error {
        public var identifier: String
        public var reason: ProtectionReason

        public init(identifier: String, reason: ProtectionReason) {
            self.identifier = identifier
            self.reason = reason
        }
    }

    /// Re-read live state for every asset the plan wants to delete.
    ///
    /// Three families of outcomes, all fail-closed:
    ///  - missing / unverified → blocked (asset gone, or PhotoKit did not answer);
    ///  - now protected (favorited / edited / hidden since the scan) → blocked;
    ///  - verified and clean → allowed.
    ///
    /// An empty `states` map for a non-empty request is itself a failure set:
    /// every identifier is treated as `.unverified`.
    public func check(
        plan: DeletionPlan,
        using loader: LibraryLoader,
        protections: ReviewProtections = .none,
        calendar: Calendar = .current
    ) async throws -> (allowed: [String], failures: [Failure]) {
        let targets = plan.deleteIdentifiers
        guard !targets.isEmpty else { return ([], []) }

        let states = try await loader.liveState(for: targets)

        var allowed: [String] = []
        var failures: [Failure] = []
        let planOverrides = plan.overrides

        for identifier in targets {
            // Missing entry == unverified == protected. Never permission.
            let state = states[identifier] ?? .unverified
            guard case .verified(let flags) = state else {
                failures.append(Failure(
                    identifier: identifier,
                    reason: state.protectionReason ?? .unverified
                ))
                continue
            }
            if let reason = flags.protectionReason {
                // An explicit protect override still honors the user's unlock.
                // The plan builder already enforced its own override rules;
                // this re-check exists for state that *changed* since then,
                // which an override does not knowingly cover.
                if planOverrides[identifier]?.contains(.protect) != true {
                    failures.append(Failure(identifier: identifier, reason: reason))
                    continue
                }
            }
            if protections.isProtected(creationDate: flags.creationDate,
                                       albumIDs: flags.albumIDs,
                                       calendar: calendar) {
                failures.append(Failure(identifier: identifier, reason: .rule))
                continue
            }
            allowed.append(identifier)
        }

        // Deterministic order for the log and the UI message.
        return (allowed.sorted(), failures.sorted { $0.identifier < $1.identifier })
    }
}

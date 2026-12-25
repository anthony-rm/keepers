import Foundation
import Testing
@testable import KeepersCore

/// Permission-timing contracts: launching the app or showing onboarding must
/// never prompt Photos for access and must not register the PhotoKit change
/// observer before the user clicks "Open my photo library".

private final class GateAccess: LibraryAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var status: LibraryAccessStatus
    private let promptResult: LibraryAccessStatus
    private(set) var statusChecks = 0
    private(set) var prompts = 0

    init(status: LibraryAccessStatus, promptResult: LibraryAccessStatus? = nil) {
        self.status = status
        self.promptResult = promptResult ?? status
    }

    func currentStatus() async -> LibraryAccessStatus {
        lock.lock(); defer { lock.unlock() }
        statusChecks += 1
        return status
    }

    func requestAccess() async -> LibraryAccessStatus {
        lock.lock(); defer { lock.unlock() }
        prompts += 1
        status = promptResult
        return promptResult
    }
}

private final class GateObserver: LibraryChangeObserving, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var starts = 0
    private(set) var stops = 0
    private var handler: (@Sendable () -> Void)?

    func startObserving(_ handler: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        starts += 1
        self.handler = handler
    }

    func stopObserving() {
        lock.lock(); defer { lock.unlock() }
        stops += 1
        handler = nil
    }
}

private struct GateTokens: LibraryChangeTokens {
    func captureToken() -> String? { "token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class GateLibrary: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
    func liveState(for identifiers: [String]) async throws -> [String: LiveState] { [:] }
    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        DeletionOutcome(deleted: identifiers)
    }
}

@MainActor
private func makeGateFlow(
    access: GateAccess,
    observer: GateObserver,
    assets: [AssetSnapshot] = [photo("a", at: 0), photo("b", at: 3)]
) -> KeepersFlow {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-permission-\(UUID().uuidString)", isDirectory: true)
    let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
    let loader = GateLibrary(assets: assets)
    return KeepersFlow(
        access: access,
        tokens: GateTokens(),
        loader: loader,
        store: store,
        changeObserver: observer
    )
}

@MainActor
struct PermissionGateTests {

    @Test func launchAndOnboardingNeverPromptBeforeTheButton() async {
        let access = GateAccess(status: .notDetermined, promptResult: .granted)
        let observer = GateObserver()
        let flow = makeGateFlow(access: access, observer: observer)

        #expect(access.prompts == 0)
        #expect(access.statusChecks == 0)
        #expect(observer.starts == 0)
        #expect(flow.authorization == .notDetermined)
        #expect(!flow.hasResolvedAccess, "onboarding paints no controls before the check")

        // OnboardingView.task: reading the existing answer is not a prompt.
        await flow.resumeIfPossible()
        #expect(access.statusChecks == 1)
        #expect(access.prompts == 0)
        #expect(observer.starts == 0)
        #expect(flow.phase == .onboarding)
        #expect(flow.hasResolvedAccess)

        // The onboarding button asks, then starts observing and scanning.
        await flow.requestAccessThenScan()
        #expect(access.prompts == 1)
        #expect(observer.starts == 1)
        #expect(flow.phase == .review)
    }

    @Test func deniedPromptDoesNotStartObserving() async {
        let access = GateAccess(status: .notDetermined, promptResult: .denied)
        let observer = GateObserver()
        let flow = makeGateFlow(access: access, observer: observer)
        await flow.resumeIfPossible()
        await flow.requestAccessThenScan()

        #expect(access.prompts == 1)
        #expect(observer.starts == 0)
        #expect(flow.authorization == .denied)
        #expect(flow.phase == .onboarding)
    }

    @Test func returningGrantedLaunchObservesOnlyAfterTheStatusCheck() async {
        let access = GateAccess(status: .granted)
        let observer = GateObserver()
        let flow = makeGateFlow(access: access, observer: observer)
        #expect(observer.starts == 0)
        #expect(access.prompts == 0)

        await flow.resumeIfPossible()
        #expect(access.prompts == 0)
        #expect(observer.starts == 1)
        #expect(flow.phase == .review)

        // Later rescans and settings changes never register a second observer.
        await flow.scan(silent: true, useCache: false)
        #expect(observer.starts == 1)
    }
}

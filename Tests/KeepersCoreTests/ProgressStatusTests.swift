import Foundation
import Testing
@testable import KeepersCore

/// Contracts for the scan/measuring status line: what the app is doing and
/// an estimated remaining time from comparer progress.

private struct ProgressAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct ProgressTokens: LibraryChangeTokens {
    func captureToken() -> String? { "progress-token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

private final class ProgressLibrary: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    let loadEntered = Flag()
    let allowLoad = Flag()

    init(assets: [AssetSnapshot]) { self.assets = assets }

    func loadAll() async throws -> [AssetSnapshot] {
        loadEntered.set()
        while !allowLoad.value {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return assets
    }

    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        var states: [String: LiveState] = [:]
        for asset in assets where identifiers.contains(asset.localIdentifier) {
            states[asset.localIdentifier] = .verified(LiveFlags())
        }
        return states
    }

    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        DeletionOutcome(deleted: identifiers)
    }
}

/// Comparer that blocks the content pass so the test can inspect the
/// measuring status and drive progress ticks at controlled clock times.
private final class FlowProgressComparer: ImageComparer, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var handler: (@Sendable (ComparerProgress) -> Void)?
    private var didBlock = false

    func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func prefetch(_ identifiers: [String]) {
        lock.lock()
        let block = !didBlock
        didBlock = true
        lock.unlock()
        guard block else { return }
        entered.signal()
        release.wait()
    }

    func emit(_ completed: Int, _ total: Int) {
        lock.lock()
        let handler = self.handler
        lock.unlock()
        handler?(ComparerProgress(completed: completed, total: total))
    }

    func distance(between first: String, and second: String) -> Float? { 0.20 }
}

@MainActor
private func waitForProgress(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

@MainActor
struct ProgressStatusTests {

    @Test func loadingStageExplainsItselfAndClearsWhenReady() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-progress-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
        let library = ProgressLibrary(assets: [photo("a", at: 0), photo("b", at: 3)])
        let flow = KeepersFlow(
            access: ProgressAccess(), tokens: ProgressTokens(), loader: library,
            store: store, historyLog: log
        )
        let scan = Task { await flow.requestAccessThenScan() }
        #expect(await waitForProgress { flow.phase == .scanning && library.loadEntered.value })
        #expect(flow.scanLabel == "Preparing your library")
        #expect(flow.scanDetail.isEmpty)
        #expect(flow.estimatedSecondsRemaining == nil)

        library.allowLoad.set()
        await scan.value
        #expect(flow.phase == .review)
        #expect(flow.scanLabel.isEmpty)
        #expect(flow.scanDetail.isEmpty)
        #expect(flow.estimatedSecondsRemaining == nil)
    }

    @Test func measuringShowsEstimateThenUpdatingThenClears() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-progress-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
        let library = ProgressLibrary(assets: [photo("a", at: 0), photo("b", at: 3)])
        library.allowLoad.set()
        let comparer = FlowProgressComparer()
        let flow = KeepersFlow(
            access: ProgressAccess(), tokens: ProgressTokens(), loader: library,
            store: store, comparer: comparer, historyLog: log
        )
        var now = Date(timeIntervalSince1970: 1_000)
        flow.progressNow = { now }

        let scan = Task { await flow.requestAccessThenScan() }
        #expect(await waitForProgress { flow.phase == .review && flow.passesPending })
        #expect(comparer.entered.wait(timeout: .now() + 10) == .success)
        #expect(flow.scanLabel == "Measuring your photos")
        #expect(flow.scanDetail.isEmpty)
        #expect(flow.estimatedSecondsRemaining == nil)

        // Start of the batch, then 15 s later 2 of 10 photos are measured:
        // 15 / 2 * 8 = 60 s left, which rounds to "About 1 minute left".
        comparer.emit(0, 10)
        // Let the MainActor hop from the first tick land before moving the
        // clock: the batch's start time is stamped by that first processed tick.
        try? await Task.sleep(nanoseconds: 60_000_000)
        now = now.addingTimeInterval(15)
        comparer.emit(2, 10)
        #expect(await waitForProgress { flow.estimatedSecondsRemaining != nil })
        #expect(abs((flow.estimatedSecondsRemaining ?? 0) - 60) < 0.001)
        #expect(flow.scanLabel == "Measuring your photos")
        #expect(flow.scanDetail == "About 1 minute left")

        // Completion flips to the updating stage until the pass settles.
        comparer.emit(10, 10)
        #expect(await waitForProgress { flow.scanLabel == "Updating your matches" })
        #expect(flow.scanDetail.isEmpty)
        #expect(flow.estimatedSecondsRemaining == 0)

        comparer.release.signal()
        await scan.value
        #expect(!flow.passesPending)
        #expect(flow.scanLabel.isEmpty)
        #expect(flow.scanDetail.isEmpty)
        #expect(flow.estimatedSecondsRemaining == nil)
    }

    @Test func shortRemainingTimeUsesSecondsNotMinutes() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-progress-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
        let library = ProgressLibrary(assets: [photo("a", at: 0), photo("b", at: 3)])
        library.allowLoad.set()
        let comparer = FlowProgressComparer()
        let flow = KeepersFlow(
            access: ProgressAccess(), tokens: ProgressTokens(), loader: library,
            store: store, comparer: comparer, historyLog: log
        )
        var now = Date(timeIntervalSince1970: 2_000)
        flow.progressNow = { now }

        let scan = Task { await flow.requestAccessThenScan() }
        #expect(await waitForProgress { flow.phase == .review && flow.passesPending })
        #expect(comparer.entered.wait(timeout: .now() + 10) == .success)
        comparer.emit(0, 100)
        try? await Task.sleep(nanoseconds: 60_000_000)
        now = now.addingTimeInterval(3)
        comparer.emit(40, 100)
        #expect(await waitForProgress { flow.estimatedSecondsRemaining != nil })
        // 3 / 40 * 60 = 4.5 s -> "A few seconds left".
        #expect(abs((flow.estimatedSecondsRemaining ?? 0) - 4.5) < 0.001)
        #expect(flow.scanDetail == "A few seconds left")

        comparer.release.signal()
        await scan.value
        #expect(flow.scanDetail.isEmpty)
    }
}

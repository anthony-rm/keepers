import Foundation
import Testing
@testable import KeepersCore

/// Contracts for the two "Your library changed" notices: an observer echo of
/// our own commit must not raise the bar, and a scan — not just a mark — must
/// keep the saved session's fingerprint and change token current so the
/// restore banner does not repeat on every relaunch.

private struct BannerAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private final class BannerTokens: LibraryChangeTokens, @unchecked Sendable {
    private let lock = NSLock()
    private var token = "t1"

    func captureToken() -> String? {
        lock.lock(); defer { lock.unlock() }
        return token
    }

    func isUnchanged(since stored: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let stored else { return false }
        return stored == token
    }

    func advance(to newToken: String) {
        lock.lock(); token = newToken; lock.unlock()
    }
}

private final class BannerLibrary: LibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private let assets: [AssetSnapshot]
    private let tokens: BannerTokens

    init(assets: [AssetSnapshot], tokens: BannerTokens) {
        self.assets = assets
        self.tokens = tokens
    }

    func loadAll() async throws -> [AssetSnapshot] { assets }

    func liveState(for identifiers: [String]) async throws -> [String: LiveState] {
        var states: [String: LiveState] = [:]
        for asset in assets where identifiers.contains(asset.localIdentifier) {
            states[asset.localIdentifier] = .verified(LiveFlags())
        }
        return states
    }

    /// Simulates PhotoKit: the commit moves the library to a new change token.
    func delete(_ identifiers: [String]) async throws -> DeletionOutcome {
        tokens.advance(to: "t2")
        return DeletionOutcome(deleted: identifiers)
    }
}

@MainActor
private final class BannerHome {
    let directory: URL
    let store: SessionStore
    let log: DeletionLog

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-banner-\(UUID().uuidString)", isDirectory: true)
        store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
        log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    }
}

@MainActor
private func bannerFlow(
    assets: [AssetSnapshot], home: BannerHome, tokens: BannerTokens,
    sensitivity: GroupingSettings.Sensitivity = .normal
) -> KeepersFlow {
    let library = BannerLibrary(assets: assets, tokens: tokens)
    return KeepersFlow(
        access: BannerAccess(), tokens: tokens, loader: library, store: home.store,
        preferredSensitivity: sensitivity, historyLog: home.log,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: home.log, sensitivity: sensitivity)
        }
    )
}

@MainActor
struct LibraryChangeBannerTests {

    @Test func ownCommitEchoDoesNotRaiseTheBanner() async {
        let home = BannerHome()
        let tokens = BannerTokens()
        let assets = [photo("a", at: 0), photo("b", at: 3),
                      photo("c", at: 5000), photo("d", at: 5003)]
        let flow = bannerFlow(assets: assets, home: home, tokens: tokens)
        await flow.requestAccessThenScan()
        flow.handleTileTap("b")
        await flow.commit()
        #expect(!flow.externalLibraryChangeDetected)

        // Photos may deliver the change notification twice for one batch; the
        // review now sits on the post-commit token, so neither echo warns.
        flow.handleLibraryChangeNotification()
        flow.handleLibraryChangeNotification()
        #expect(!flow.externalLibraryChangeDetected)
        #expect(flow.announcement?.text != "Your library changed")

        // A genuine change afterwards still raises the bar once the
        // own-commit grace window has elapsed.
        flow.ownChangeGraceUntil = nil
        tokens.advance(to: "t3")
        flow.handleLibraryChangeNotification()
        #expect(flow.externalLibraryChangeDetected)
        #expect(flow.announcement?.text == "Your library changed")
    }

    @Test func trailingOwnCommitTransactionWithinGraceIsAbsorbed() async throws {
        let home = BannerHome()
        let tokens = BannerTokens()
        let assets = [photo("a", at: 0), photo("b", at: 3),
                      photo("c", at: 5000), photo("d", at: 5003)]
        let flow = bannerFlow(assets: assets, home: home, tokens: tokens)
        await flow.requestAccessThenScan()
        flow.handleTileTap("b")
        await flow.commit()
        #expect(tokens.captureToken() == "t2")
        let afterCommit = try home.store.load().libraryChangeToken
        #expect(afterCommit == "t2")

        // Photos lands a trailing transaction for the same deletion after
        // the commit's token refresh. Its notification arrives inside the
        // grace window: no external-change banner, and the saved session is
        // moved to the new token so a relaunch does not re-warn either.
        tokens.advance(to: "t3")
        flow.handleLibraryChangeNotification()
        #expect(!flow.externalLibraryChangeDetected)
        let afterEcho = try home.store.load().libraryChangeToken
        #expect(afterEcho == "t3")

        let relaunch = bannerFlow(assets: [photo("a", at: 0), photo("c", at: 5000),
                                           photo("d", at: 5003)],
                                  home: home, tokens: tokens)
        await relaunch.requestAccessThenScan()
        #expect(relaunch.restoreNotice == nil)
    }

    @Test func settingsChangeKeepsMarksAndRelaunchDoesNotRewarn() async {
        let home = BannerHome()
        let tokens = BannerTokens()
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let flow = bannerFlow(assets: assets, home: home, tokens: tokens)
        await flow.requestAccessThenScan()
        flow.handleTileTap("b")
        #expect(flow.restoreNotice == nil)

        // Changing sensitivity re-clusters the same library; the user's mark
        // is per photo and survives, with no "groups changed" warning.
        await flow.changeSensitivity(to: .wider)
        #expect(flow.restoreNotice == nil)
        #expect(flow.isMarked("b"))

        // The next launch reads a session that matches what the scan produced:
        // no repeated restore banner, and the mark is still there.
        let second = bannerFlow(assets: assets, home: home, tokens: tokens,
                                sensitivity: .wider)
        await second.requestAccessThenScan()
        #expect(second.restoreNotice == nil)
        #expect(second.isMarked("b"))

        let third = bannerFlow(assets: assets, home: home, tokens: tokens,
                               sensitivity: .wider)
        await third.requestAccessThenScan()
        #expect(third.restoreNotice == nil)
        #expect(third.isMarked("b"))
    }

    @Test func commitPersistsPostCommitTokenSoRelaunchDoesNotRewarn() async {
        let home = BannerHome()
        let tokens = BannerTokens()
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let flow = bannerFlow(assets: assets, home: home, tokens: tokens)
        await flow.requestAccessThenScan()
        flow.handleTileTap("b")
        await flow.commit()
        #expect(flow.commitStatus?.offersOpenInPhotos == true)
        #expect(tokens.captureToken() == "t2")

        // Relaunch against the post-commit library (only "a" remains: no
        // groups): the saved session matches it, so neither "library changed"
        // nor "groups changed" comes back.
        let relaunch = bannerFlow(assets: [photo("a", at: 0)], home: home, tokens: tokens)
        await relaunch.requestAccessThenScan()
        #expect(relaunch.restoreNotice == nil)
    }
}

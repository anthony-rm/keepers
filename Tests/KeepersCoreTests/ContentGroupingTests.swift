import Foundation
import Testing
@testable import KeepersCore

/// Contracts for the 2026-12-21 content-first grouping: inside a time window,
/// likeness decides membership; the Strict↔Loose slider sets how alike;
/// rapid bursts get slack; unmeasurable photos attach only when very close.

private struct ContentTable: ImageComparer {
    var table: [String: Float]
    func distance(between first: String, and second: String) -> Float? {
        table[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
    }
}

private final class ContentRecorder: ImageComparer, @unchecked Sendable {
    private let lock = NSLock()
    private var _seen: [String] = []
    var seen: [String] { lock.lock(); defer { lock.unlock() }; return _seen }

    func distance(between first: String, and second: String) -> Float? {
        lock.lock()
        _seen.append(contentsOf: [first, second])
        lock.unlock()
        return 0.9
    }
}

/// Records the order of prefetch and distance calls; prefetch is expected to
/// carry every still photo in the candidates, sorted, before the first pair.
private final class ContentEventRecorder: ImageComparer, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    var events: [String] { lock.lock(); defer { lock.unlock() }; return _events }

    func prepareForLibrary(changeToken: String?) {
        lock.lock()
        _events.append("prepare:\(changeToken ?? "nil")")
        lock.unlock()
    }

    func prefetch(_ identifiers: [String]) {
        lock.lock()
        _events.append("prefetch:" + identifiers.joined(separator: ","))
        lock.unlock()
    }

    func distance(between first: String, and second: String) -> Float? {
        lock.lock()
        _events.append("distance:\(first)|\(second)")
        lock.unlock()
        return 0.20
    }
}

/// A prefilter that proposes exactly one pair of leftover indices.
private struct FixedPairPrefilter: PairPrefilter {
    let pair: (Int, Int)
    func candidatePairs(for identifiers: [String]) -> [(Int, Int)] { [pair] }
}

private func contentSettings(
    tight: Double = 10, loose: Double = 60,
    threshold: Float = 0.55,
    rapid: Double = 1.5, margin: Float = 0.10, attach: Double = 3.0
) -> GroupingSettings {
    GroupingSettings(tightSeconds: tight, looseSeconds: loose,
                     featurePrintMaxDistance: threshold,
                     rapidBurstSeconds: rapid,
                     rapidBurstLikenessMargin: margin,
                     unmeasuredAttachSeconds: attach)
}

struct ContentGroupingTests {

    // MARK: - Likeness decides membership

    @Test func unrelatedPhotosInTheSameTimeWindowDoNotFormAGroup() {
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let comparer = ContentTable(table: ["a|b": 0.80])
        let result = groupAssets(assets, settings: contentSettings(), comparer: comparer,
                                 measureSimilarity: false)
        #expect(result.groups.isEmpty)
        #expect(result.ungroupedIdentifiers == ["a", "b"])
    }

    @Test func similarPhotosStayTogetherWithMeasuredSignals() {
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let comparer = ContentTable(table: ["a|b": 0.20])
        let result = groupAssets(assets, settings: contentSettings(), comparer: comparer,
                                 measureSimilarity: false)
        #expect(result.groups.count == 1)
        #expect(result.groups[0].assetIdentifiers == ["a", "b"])
        #expect(result.groups[0].kind == .tight)
        #expect(result.groups[0].groupId == "g00001")
        #expect(result.groups[0].signals.imagesSimilar == true)
        #expect(result.groups[0].signals.comparedPairs == 1)
        #expect(result.groups[0].confidence == .high)
        #expect(result.ungroupedIdentifiers.isEmpty)
    }

    @Test func everyMemberMustFitSoModerateMatchesCannotBridge() {
        // a≈b and b≈c, but a and c do not resemble each other: c must not be
        // dragged in through b alone.
        let assets = [photo("a", at: 0), photo("b", at: 3), photo("c", at: 6)]
        let bridge = ContentTable(table: ["a|b": 0.50, "b|c": 0.50, "a|c": 0.90])
        let result = groupAssets(assets, settings: contentSettings(), comparer: bridge,
                                 measureSimilarity: false)
        #expect(result.groups.map(\.assetIdentifiers) == [["a", "b"]])
        #expect(result.ungroupedIdentifiers == ["c"])
    }

    @Test func aWedgedUnrelatedFrameDoesNotBreakAPairOfDuplicates() {
        // a and c look alike; b sits between them in time and resembles both
        // poorly. All-pairs checking keeps a and c together and leaves b out.
        let assets = [photo("a", at: 0), photo("b", at: 3), photo("c", at: 6)]
        let wedged = ContentTable(table: ["a|b": 0.90, "b|c": 0.90, "a|c": 0.20])
        let result = groupAssets(assets, settings: contentSettings(), comparer: wedged,
                                 measureSimilarity: false)
        #expect(result.groups.map(\.assetIdentifiers) == [["a", "c"]])
        #expect(result.groups[0].start == fixtureDate(0))
        #expect(result.ungroupedIdentifiers == ["b"])
    }

    // MARK: - The slider sets the likeness bar

    @Test func sensitivityStopsSupplyTheLikenessThreshold() {
        let stops = GroupingSettings.Sensitivity.allCases
        #expect(stops.map(\.settings.featurePrintMaxDistance) == [0.35, 0.44, 0.55, 0.64, 0.75])
        for stop in stops {
            #expect(stop.settings.rapidBurstSeconds == 1.5)
            #expect(stop.settings.rapidBurstLikenessMargin == 0.10)
            #expect(stop.settings.unmeasuredAttachSeconds == 3.0)
        }
    }

    @Test func closerSplitsWhereWiderKeepsTogether() {
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let comparer = ContentTable(table: ["a|b": 0.50])
        // 0.50 clears Slightly closer's 0.44 but not Closer's 0.35; it clears
        // Normal's 0.55 and everything wider.
        let closer = groupAssets(assets, settings: GroupingSettings.Sensitivity.closer.settings,
                                 comparer: comparer, measureSimilarity: false)
        #expect(closer.groups.isEmpty)
        let slightlyCloser = groupAssets(assets,
                                         settings: GroupingSettings.Sensitivity.slightlyCloser.settings,
                                         comparer: comparer, measureSimilarity: false)
        #expect(slightlyCloser.groups.isEmpty)
        let normal = groupAssets(assets, settings: GroupingSettings.Sensitivity.normal.settings,
                                 comparer: comparer, measureSimilarity: false)
        #expect(normal.groups.count == 1)
        let wider = groupAssets(assets,
                                settings: GroupingSettings.Sensitivity.slightlyWider.settings,
                                comparer: comparer, measureSimilarity: false)
        #expect(wider.groups.count == 1)
    }

    // MARK: - Rapid-burst slack and shared bursts

    @Test func rapidBurstsGetSlackOnlyInsideTheirWindow() {
        let close = [photo("a", at: 0), photo("b", at: 1.2)]
        let atThreshold = [photo("a", at: 0), photo("b", at: 1.5)]
        let later = [photo("a", at: 0), photo("b", at: 2.0)]
        // 0.60 is over 0.55 but inside 0.55 + 0.10 if the pair is rapid.
        let comparer = ContentTable(table: ["a|b": 0.60])
        let closeResult = groupAssets(close, settings: contentSettings(), comparer: comparer,
                                      measureSimilarity: false)
        #expect(closeResult.groups.map(\.assetIdentifiers) == [["a", "b"]])

        let boundary = groupAssets(atThreshold, settings: contentSettings(), comparer: comparer,
                                   measureSimilarity: false)
        #expect(boundary.groups.map(\.assetIdentifiers) == [["a", "b"]])

        let late = groupAssets(later, settings: contentSettings(), comparer: comparer,
                               measureSimilarity: false)
        #expect(late.groups.isEmpty)

        // Too far even for slack.
        let tooFar = ContentTable(table: ["a|b": 0.70])
        let rejected = groupAssets(close, settings: contentSettings(), comparer: tooFar,
                                   measureSimilarity: false)
        #expect(rejected.groups.isEmpty)
    }

    @Test func sharedBurstIdentifierIsUnconditional() {
        let assets = [
            photo("a", at: 0) { $0.burstIdentifier = "B1" },
            photo("b", at: 30) { $0.burstIdentifier = "B1" },
        ]
        let comparer = ContentTable(table: ["a|b": 1.20])
        let result = groupAssets(assets, settings: contentSettings(), comparer: comparer,
                                 measureSimilarity: false)
        #expect(result.groups.map(\.kind) == [.loose])
        #expect(result.groups.map(\.assetIdentifiers) == [["a", "b"]])
    }

    // MARK: - What the comparer cannot measure

    @Test func unmeasurablePhotosAttachOnlyWithinTheAttachWindow() {
        let near = [
            AssetSnapshot(localIdentifier: "v", creationDate: fixtureDate(0),
                          pixelWidth: 1920, pixelHeight: 1080, isLive: true),
            photo("p", at: 2),
        ]
        let nearResult = groupAssets(near, settings: contentSettings(),
                                     comparer: ContentTable(table: [:]), measureSimilarity: false)
        #expect(nearResult.groups.map(\.assetIdentifiers) == [["v", "p"]])
        #expect(nearResult.groups[0].signals.comparedPairs == 0)

        let far = [
            AssetSnapshot(localIdentifier: "v", creationDate: fixtureDate(0),
                          pixelWidth: 1920, pixelHeight: 1080, isLive: true),
            photo("p", at: 4),
        ]
        let farResult = groupAssets(far, settings: contentSettings(),
                                    comparer: ContentTable(table: [:]), measureSimilarity: false)
        #expect(farResult.groups.isEmpty)
        #expect(farResult.ungroupedIdentifiers == ["p", "v"])
    }

    @Test func missingPrintIsUnmeasuredAndNeedsCloseness() {
        // No distance for the pair: at 2 s they attach, at 6 s time alone is
        // not enough.
        let comparer = ContentTable(table: [:])
        let close = [photo("a", at: 0), photo("b", at: 2)]
        let closeResult = groupAssets(close, settings: contentSettings(), comparer: comparer,
                                      measureSimilarity: false)
        #expect(closeResult.groups.map(\.assetIdentifiers) == [["a", "b"]])

        let apart = [photo("a", at: 0), photo("b", at: 6)]
        let apartResult = groupAssets(apart, settings: contentSettings(), comparer: comparer,
                                      measureSimilarity: false)
        #expect(apartResult.groups.isEmpty)
    }

    @Test func unmeasuredMemberMustBeCloseToEveryMemberItJoins() {
        let assets = [
            photo("a", at: 0), photo("b", at: 1),
            AssetSnapshot(localIdentifier: "v", creationDate: fixtureDate(4),
                          pixelWidth: 1920, pixelHeight: 1080, isLive: true),
        ]
        let comparer = ContentTable(table: ["a|b": 0.20])
        let result = groupAssets(assets, settings: contentSettings(), comparer: comparer,
                                 measureSimilarity: false)
        #expect(result.groups.map(\.assetIdentifiers) == [["a", "b"]])
        #expect(result.ungroupedIdentifiers == ["v"])
    }

    @Test func livePhotosAreNeverSentToTheComparer() {
        let comparer = ContentRecorder()
        let assets = [
            photo("p", at: 0),
            photo("l", at: 2) { $0.isLive = true },
        ]
        let result = groupAssets(assets, settings: contentSettings(), comparer: comparer,
                                 measureSimilarity: false)
        #expect(comparer.seen.isEmpty)
        #expect(result.groups.map(\.assetIdentifiers) == [["p", "l"]])
        #expect(result.ungroupedIdentifiers.isEmpty)
    }

    @Test func contentPassPrefetchesStillPhotosBeforeMeasuring() {
        let events = ContentEventRecorder()
        let assets = [
            photo("a", at: 0), photo("b", at: 3),
            photo("l", at: 1) { $0.isLive = true },
        ]
        let result = groupAssets(assets, settings: contentSettings(), comparer: events,
                                 measureSimilarity: false)
        #expect(!result.groups.isEmpty)
        let recorded = events.events
        #expect(recorded.first == "prefetch:a,b",
                "one sorted batch of still photos, before any distance call")
        #expect(recorded.dropFirst().allSatisfy { $0.hasPrefix("distance:") })
    }

    @Test func screenshotAndLookAlikePassesPrefetchOnlyTheirMeasuredPhotos() {
        // Four photos weeks apart: the time windows make no candidates, so
        // only the opt-in passes are in play.
        let assets = [
            photo("s1", at: 0) { $0.isScreenshot = true },
            photo("s2", at: 400_000) { $0.isScreenshot = true },
            photo("p1", at: 800_000),
            photo("p2", at: 1_200_000),
        ]

        // Screenshot pass: all-pairs over the two screenshot leftovers.
        let shotEvents = ContentEventRecorder()
        var settings = contentSettings()
        settings.clusterScreenshots = true
        _ = groupAssets(assets, settings: settings, comparer: shotEvents,
                        measureSimilarity: false)
        #expect(shotEvents.events.first == "prefetch:s1,s2")

        // Look-alike pass with a prefilter that proposes p1↔p2 only: the
        // prefetch carries the paired photos, never the whole leftover set.
        let lookEvents = ContentEventRecorder()
        var lookSettings = contentSettings()
        lookSettings.clusterLookalikes = true
        let prefilter = FixedPairPrefilter(pair: (2, 3))
        _ = groupAssets(assets, settings: lookSettings, comparer: lookEvents,
                        prefilter: prefilter, measureSimilarity: false)
        #expect(lookEvents.events.first == "prefetch:p1,p2")
    }

    // MARK: - Legacy path, determinism, compatibility

    @Test func unmeasurableComparerKeepsTheTimeCandidatesUntouched() {
        let assets = [photo("a", at: 0), photo("b", at: 10)]
        let settings = contentSettings()
        let candidates = groupAssetsTimePasses(assets, settings: settings,
                                               measureSimilarity: false)
        #expect(candidates.groups.map(\.assetIdentifiers) == [["a", "b"]])
        let finished = groupAssets(assets, settings: settings, comparer: NoImageComparer(),
                                   measureSimilarity: false)
        #expect(finished.groups.map(\.assetIdentifiers) == [["a", "b"]])
        #expect(finished.groups[0].signals.imagesSimilar == nil)
    }

    @Test func contentGroupsAreDeterministicUnderPermutation() {
        let assets = [photo("a", at: 0), photo("b", at: 3),
                      photo("c", at: 6), photo("d", at: 9)]
        let comparer = ContentTable(table: ["a|b": 0.2, "b|c": 1.0, "c|d": 0.2,
                                            "a|c": 1.0, "a|d": 1.0, "b|d": 1.0])
        let reference = groupAssets(assets, settings: contentSettings(), comparer: comparer,
                                    measureSimilarity: false)
        #expect(reference.groups.map(\.assetIdentifiers) == [["a", "b"], ["c", "d"]])
        #expect(reference.groups.map(\.groupId) == ["g00001", "g00002"])
        #expect(reference.groups[1].start == fixtureDate(6))

        let reversed = groupAssets(assets.reversed(), settings: contentSettings(),
                                   comparer: comparer, measureSimilarity: false)
        #expect(reversed.groups.map(\.groupId) == reference.groups.map(\.groupId))
        #expect(reversed.groups.map(\.groupKey) == reference.groups.map(\.groupKey))
        #expect(reversed.groups.map(\.assetIdentifiers) == reference.groups.map(\.assetIdentifiers))
    }

    @Test func stagedCompositionWithContentPassEqualsOneShot() {
        let assets = [photo("a", at: 0), photo("b", at: 3),
                      photo("c", at: 6), photo("d", at: 9)]
        let comparer = ContentTable(table: ["a|b": 0.2, "b|c": 1.0, "c|d": 0.2])
        let settings = contentSettings()
        let oneShot = groupAssets(assets, settings: settings, comparer: comparer,
                                  measureSimilarity: false)
        let time = groupAssetsTimePasses(assets, settings: settings, comparer: comparer,
                                         measureSimilarity: false)
        #expect(time.groups.count == 1, "first paint is still the time-only chain")
        let finished = groupAssetsAddTimeFreePasses(time, assets: assets, settings: settings,
                                                    comparer: comparer)
        #expect(finished.groups == oneShot.groups)
        #expect(finished.ungroupedIdentifiers == oneShot.ungroupedIdentifiers)
    }

    @Test func olderSettingsJSONDecodesWithTodayDefaults() throws {
        let json = """
        {"tightSeconds":4,"looseSeconds":20,"gpsMaxMeters":100,
         "featurePrintMaxDistance":0.35,"featurePrintPairRatio":0.5,
         "similaritySplitDistance":0.95,
         "clusterScreenshots":false,"clusterLookalikes":false}
        """
        let decoded = try JSONDecoder().decode(GroupingSettings.self, from: Data(json.utf8))
        #expect(decoded.tightSeconds == 4)
        #expect(decoded.tightMaxSpanSeconds == 60)
        #expect(decoded.looseMaxSpanSeconds == 180)
        #expect(decoded.rapidBurstSeconds == 1.5)
        #expect(decoded.rapidBurstLikenessMargin == 0.10)
        #expect(decoded.unmeasuredAttachSeconds == 3.0)

        let custom = contentSettings(rapid: 2.0, margin: 0.15, attach: 4.0)
        let again = try JSONDecoder().decode(GroupingSettings.self,
                                             from: JSONEncoder().encode(custom))
        #expect(again == custom)
    }

    @Test func fingerprintCoversTheContentRules() {
        let groups = [Group(groupId: "g00001", groupKey: "k", kind: .tight, confidence: .medium,
                            assetIdentifiers: ["a", "b"], start: fixtureDate(0),
                            end: fixtureDate(3), signals: GroupSignals())]
        let base = SessionFingerprint(settings: contentSettings(), groups: groups,
                                      assetIdentifiers: ["a", "b"]).value
        #expect(SessionFingerprint(settings: contentSettings(rapid: 2.0), groups: groups,
                                   assetIdentifiers: ["a", "b"]).value != base)
        #expect(SessionFingerprint(settings: contentSettings(margin: 0.2), groups: groups,
                                   assetIdentifiers: ["a", "b"]).value != base)
        #expect(SessionFingerprint(settings: contentSettings(attach: 4.0), groups: groups,
                                   assetIdentifiers: ["a", "b"]).value != base)
    }
}

// MARK: - Flow: the content pass runs as a staged background pass

private struct ContentFlowAccess: LibraryAccess {
    var status: LibraryAccessStatus = .granted
    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { status }
}

private struct ContentFlowTokens: LibraryChangeTokens {
    var token: String? = "token"
    func captureToken() -> String? { token }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class ContentFlowLibrary: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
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

/// Blocks on the a|b likeness check so the test can inspect the candidate
/// queue while the content pass is still running.
private final class GatedContentComparer: ImageComparer, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var waited = false

    func distance(between first: String, and second: String) -> Float? {
        let key = first < second ? "\(first)|\(second)" : "\(second)|\(first)"
        guard key == "a|b" else { return 1.0 }
        lock.lock()
        let firstWait = !waited
        waited = true
        lock.unlock()
        if firstWait {
            entered.signal()
            release.wait()
        }
        return 0.20
    }
}

private final class ContentPrefilterRecorder: PairPrefilter, @unchecked Sendable {
    private let lock = NSLock()
    private var _token: String?
    private var _handlerInstalled = false
    var token: String? { lock.lock(); defer { lock.unlock() }; return _token }
    var handlerInstalled: Bool {
        lock.lock(); defer { lock.unlock() }; return _handlerInstalled
    }
    func candidatePairs(for identifiers: [String]) -> [(Int, Int)] { [] }
    func prepareForLibrary(changeToken: String?) {
        lock.lock(); _token = changeToken; lock.unlock()
    }
    func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?) {
        lock.lock(); _handlerInstalled = handler != nil; lock.unlock()
    }
}

@MainActor
private func waitForContent(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

@MainActor
struct ContentPassFlowTests {

    @Test func firstPaintIsTheTimeCandidateThenContentResolvesIt() async {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-content-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: home.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: home.appendingPathComponent("DeletionLog.json"))
        let library = ContentFlowLibrary(assets: [photo("a", at: 0), photo("b", at: 3),
                                                  photo("c", at: 6)])
        let comparer = GatedContentComparer()
        let flow = KeepersFlow(
            access: ContentFlowAccess(), tokens: ContentFlowTokens(), loader: library,
            store: store, comparer: comparer, historyLog: log,
            committerFactory: { loader, sensitivity in
                Committer(loader: loader, log: log, sensitivity: sensitivity)
            }
        )

        let scan = Task { await flow.requestAccessThenScan() }
        #expect(await waitForContent { flow.phase == .review && flow.passesPending })
        #expect(flow.groups.map(\.assetIdentifiers) == [["a", "b", "c"]],
                "the first paint is the raw time candidate")
        #expect(comparer.entered.wait(timeout: .now() + 10) == .success)
        #expect(!flow.canCommit, "the content pass blocks commit while it runs")

        comparer.release.signal()
        #expect(await waitForContent { !flow.passesPending && flow.groups.count == 1 })
        _ = await scan.value
        #expect(flow.groups.map(\.assetIdentifiers) == [["a", "b"]])
        #expect(!flow.passesPending)
    }

    @Test func flowPreparesTheComparerForTheLibraryTokenBeforePrefetch() async {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-content-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: home.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: home.appendingPathComponent("DeletionLog.json"))
        let events = ContentEventRecorder()
        let flow = KeepersFlow(
            access: ContentFlowAccess(), tokens: ContentFlowTokens(token: "lib-1"),
            loader: ContentFlowLibrary(assets: [photo("a", at: 0), photo("b", at: 3)]),
            store: store, comparer: events, historyLog: log
        )
        await flow.requestAccessThenScan()
        let recorded = events.events
        #expect(recorded.first == "prepare:lib-1",
                "the cache is keyed on the library token before any prefetch")
        #expect(recorded.dropFirst().first == "prefetch:a,b")
    }

    @Test func flowPreparesThePrefilterForTheLibraryTokenWithProgress() async {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-content-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: home.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: home.appendingPathComponent("DeletionLog.json"))
        let prefilter = ContentPrefilterRecorder()
        let flow = KeepersFlow(
            access: ContentFlowAccess(), tokens: ContentFlowTokens(token: "lib-1"),
            loader: ContentFlowLibrary(assets: [photo("a", at: 0), photo("b", at: 3)]),
            store: store, comparer: ContentEventRecorder(), prefilter: prefilter,
            historyLog: log
        )
        await flow.requestAccessThenScan()
        #expect(prefilter.token == "lib-1",
                "the hash cache is keyed on the library token like the prints")
        #expect(prefilter.handlerInstalled,
                "prefilter batch progress reaches the same calm status line")
    }

    @Test func noOpComparerSkipsTheContentPassEntirely() async {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("keepers-content-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(fileURL: home.appendingPathComponent("session.json"))
        let log = DeletionLog(fileURL: home.appendingPathComponent("DeletionLog.json"))
        let flow = KeepersFlow(
            access: ContentFlowAccess(), tokens: ContentFlowTokens(),
            loader: ContentFlowLibrary(assets: [photo("a", at: 0), photo("b", at: 3)]),
            store: store, historyLog: log
        )
        await flow.requestAccessThenScan()
        #expect(flow.groups.count == 1)
        #expect(!flow.passesPending, "NoImageComparer cannot resolve content, so no pass runs")
    }
}

/// Records which prefetch entry point the passes use, so the cancellation
/// channel cannot silently fall back to the uninterruptible one.
private final class CancellablePrefetchRecorder: ImageComparer, @unchecked Sendable {
    private let lock = NSLock()
    private var _identifiers: [String] = []
    private var _cancellable = false
    var identifiers: [String] {
        lock.lock(); defer { lock.unlock() }; return _identifiers
    }
    var cancellable: Bool {
        lock.lock(); defer { lock.unlock() }; return _cancellable
    }

    func prefetch(_ identifiers: [String]) {
        lock.lock()
        _identifiers.append(contentsOf: identifiers)
        lock.unlock()
    }

    func prefetch(_ identifiers: [String], isCancelled: @Sendable () -> Bool) {
        lock.lock()
        _identifiers.append(contentsOf: identifiers)
        _cancellable = !isCancelled()
        lock.unlock()
    }

    func distance(between first: String, and second: String) -> Float? { 0.20 }
}

struct CancellablePrefetchTests {

    @Test func contentPassWarmsTheComparerThroughTheCancellablePrefetch() {
        let assets = [photo("a", at: 0), photo("b", at: 3)]
        let comparer = CancellablePrefetchRecorder()
        let timeResult = groupAssetsTimePasses(assets, settings: contentSettings(),
                                               measureSimilarity: false)
        let resolved = groupAssetsResolveTimeGroupsByContent(
            timeResult, assets: assets, settings: contentSettings(), comparer: comparer)
        #expect(comparer.identifiers == ["a", "b"])
        #expect(comparer.cancellable, "the pass hands its cancellation flag to the comparer")
        #expect(resolved.groups.map(\.assetIdentifiers) == [["a", "b"]])
    }
}

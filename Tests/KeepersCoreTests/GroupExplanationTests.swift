import Foundation
import Testing
@testable import KeepersCore

/// Why This Group inspector and the Certain matches only filter.

private struct ExplanationAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct ExplanationTokens: LibraryChangeTokens {
    func captureToken() -> String? { "explanation-token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class ExplanationLibrary: LibraryLoader, @unchecked Sendable {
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

/// Close only for the first pair, so one group is strong and its neighbour is
/// only a time candidate.
private struct OneClosePair: ImageComparer {
    func distance(between first: String, and second: String) -> Float? {
        let pair = Set([first, second])
        return pair == Set(["a-a", "a-b"]) ? 0.10 : nil
    }
}

private struct FixedExplanationSizes: AssetSizeProviding {
    var values: [String: Int64]
    func sizes(for identifiers: [String]) async -> [String: Int64] {
        values.filter { identifiers.contains($0.key) }
    }
}

@MainActor
private func makeExplanationFlow(
    assets: [AssetSnapshot],
    comparer: ImageComparer = NoImageComparer(),
    sizes: AssetSizeProviding? = nil
) -> KeepersFlow {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-explanation-\(UUID().uuidString)", isDirectory: true)
    let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
    let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    let loader = ExplanationLibrary(assets: assets)
    return KeepersFlow(
        access: ExplanationAccess(), tokens: ExplanationTokens(), loader: loader,
        store: store, comparer: comparer,
        historyLog: log,
        estimateSizeProvider: sizes,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: log, sensitivity: sensitivity)
        }
    )
}

private func explainedGroup(
    kind: Group.Kind = .tight,
    confidence: Group.Confidence = .high,
    signals: GroupSignals
) -> Group {
    Group(groupId: "g1", groupKey: "g1", kind: kind, confidence: confidence,
          assetIdentifiers: ["a", "b"], start: nil, end: nil, signals: signals)
}

struct GroupExplanationTests {

    @Test func reasonsAndProtectionWordsComeFromExistingSignals() {
        let group = explainedGroup(signals: GroupSignals(
            timeSpanSeconds: 5, maxGapSeconds: 5, gpsClose: true,
            sameDimensions: true, burstLinked: true, imagesSimilar: true
        ))
        let assets = [
            "a": AssetSnapshot(localIdentifier: "a", creationDate: Date(), isFavorite: true),
            "b": AssetSnapshot(localIdentifier: "b", creationDate: Date(), hasAdjustments: true),
        ]
        let explanation = explainGroup(group, assetsByIdentifier: assets)
        #expect(explanation.title == "Similar shots")
        #expect(explanation.confidenceLabel == "Strong match")
        #expect(explanation.reasons == ["Burst", "Same place", "Same dimensions",
                                       "Look alike", "Taken close together"])
        #expect(explanation.protectedLabels == ["Favorite", "Edited"])
        #expect(explanation.protectedSummary == "Protected: Favorite, Edited")
    }

    @Test func kindAndConfidenceWordsAreChosenPerGroup() {
        let screenshot = explainGroup(
            explainedGroup(kind: .screenshot, confidence: .medium,
                           signals: GroupSignals()),
            assetsByIdentifier: [:]
        )
        #expect(screenshot.title == "Duplicate screenshots")
        #expect(screenshot.confidenceLabel == "Likely match")
        #expect(screenshot.reasons == ["Taken on different days"])
        #expect(screenshot.protectedSummary == nil)

        let lookalike = explainGroup(
            explainedGroup(kind: .lookalike, confidence: .low,
                           signals: GroupSignals()),
            assetsByIdentifier: [:]
        )
        #expect(lookalike.title == "Look-alikes")
        #expect(lookalike.confidenceLabel == "Loose match")
        #expect(lookalike.reasons == ["Found across time"])

        let protected = explainGroup(
            explainedGroup(signals: GroupSignals(
                timeSpanSeconds: 4, maxGapSeconds: 4,
                imagesSimilar: true
            )),
            assetsByIdentifier: [
                "a": AssetSnapshot(localIdentifier: "a", isFavorite: true),
                "b": AssetSnapshot(localIdentifier: "b", isHidden: true),
            ]
        )
        #expect(protected.protectedLabels == ["Favorite", "Hidden"])
        #expect(protected.reasons == ["Look alike", "Taken close together"])
    }

    @MainActor
    @Test func inspectorOpensOnAGroupAndCloses() async {
        let flow = makeExplanationFlow(assets: [photo("a-a", at: 0), photo("a-b", at: 3)])
        await flow.requestAccessThenScan()
        let group = flow.visibleGroups[0]
        #expect(flow.inspectedGroup == nil)
        flow.openInspector(for: group)
        #expect(flow.inspectedGroup?.groupKey == group.groupKey)
        #expect(flow.inspectedExplanation?.title == "Similar shots")
        flow.closeInspector()
        #expect(flow.inspectedGroup == nil)
        #expect(flow.inspectedExplanation == nil)
    }

    @MainActor
    @Test func certainOnlyHidesMediumGroupsWithoutChangingGroupsOrMarks() async {
        let assets = [photo("a-a", at: 0), photo("a-b", at: 3)]
            + [photo("b-a", at: 1000), photo("b-b", at: 1003)]
        let flow = makeExplanationFlow(assets: assets, comparer: OneClosePair())
        await flow.requestAccessThenScan()
        #expect(flow.groups.map(\.confidence) == [.high, .medium])
        #expect(flow.visibleGroups.count == 2)

        flow.handleTileTap("a-a")
        flow.certainOnly = true
        #expect(flow.visibleGroups.map(\.confidence) == [.high])
        #expect(flow.groups.count == 2, "filtering is presentation only")
        #expect(flow.isMarked("a-a"))
        #expect(flow.hasCustomParameters)

        flow.certainOnly = false
        #expect(flow.visibleGroups.count == 2)
    }

    @MainActor
    @Test func inspectorLoadsSizesOnlyForItsOwnGroupAndClearsOnClose() async {
        let assets = [photo("a-a", at: 0), photo("a-b", at: 3),
                      photo("b-a", at: 1000), photo("b-b", at: 1003)]
        let sizes = FixedExplanationSizes(values: [
            "a-a": 1_200_000, "a-b": 2_400_000, "b-a": 9_900_000,
        ])
        let flow = makeExplanationFlow(assets: assets, sizes: sizes)
        await flow.requestAccessThenScan()
        let group = flow.visibleGroups.first {
            $0.assetIdentifiers.contains("a-a")
        }!
        flow.openInspector(for: group)
        await flow.loadInspectorSizes()
        #expect(flow.inspectedSizes == ["a-a": 1_200_000, "a-b": 2_400_000])
        flow.closeInspector()
        #expect(flow.inspectedSizes.isEmpty)
    }

    @MainActor
    @Test func resetParametersClearsCertainOnly() async {
        let flow = makeExplanationFlow(assets: [photo("a-a", at: 0), photo("a-b", at: 3)])
        await flow.requestAccessThenScan()
        flow.certainOnly = true
        #expect(flow.hasCustomParameters)
        await flow.resetParameters()
        #expect(!flow.certainOnly)
        #expect(!flow.hasCustomParameters)
    }
}

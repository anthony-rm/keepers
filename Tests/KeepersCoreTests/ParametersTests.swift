import Foundation
import Testing
@testable import KeepersCore

/// Parameters window contracts: power-user overrides layer safely on top of a
/// sensitivity preset, drafts commit once per drag, and Reset returns every
/// parameter to its default.

private struct ParamsAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private struct ParamsTokens: LibraryChangeTokens {
    func captureToken() -> String? { "params-token" }
    func isUnchanged(since token: String?) -> Bool { true }
}

private final class ParamsLibrary: LibraryLoader, @unchecked Sendable {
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

@MainActor
private func makeParametersFlow(
    assets: [AssetSnapshot],
    preferredSensitivity: GroupingSettings.Sensitivity = .normal,
    preferredOverrides: GroupingOverrides = GroupingOverrides()
) -> KeepersFlow {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("keepers-parameters-\(UUID().uuidString)", isDirectory: true)
    let store = SessionStore(fileURL: directory.appendingPathComponent("session.json"))
    let log = DeletionLog(fileURL: directory.appendingPathComponent("DeletionLog.json"))
    let loader = ParamsLibrary(assets: assets)
    return KeepersFlow(
        access: ParamsAccess(), tokens: ParamsTokens(), loader: loader,
        store: store,
        preferredSensitivity: preferredSensitivity,
        preferredGroupingOverrides: preferredOverrides,
        historyLog: log,
        committerFactory: { loader, sensitivity in
            Committer(loader: loader, log: log, sensitivity: sensitivity)
        }
    )
}

@MainActor
struct ParametersTests {

    @Test func overridesScalePresetAndClampOutOfRangeValues() {
        let base = GroupingSettings.Sensitivity.normal.settings
        #expect(GroupingOverrides().applying(to: base) == base)

        let tuned = GroupingOverrides(likenessDistance: 0.40, timeReach: 2.0, burstSlack: 0.20)
            .applying(to: base)
        #expect(tuned.featurePrintMaxDistance == 0.40)
        #expect(tuned.tightSeconds == 20)
        #expect(tuned.looseSeconds == 120)
        #expect(tuned.tightMaxSpanSeconds == 120)
        #expect(tuned.looseMaxSpanSeconds == 360)
        #expect(tuned.rapidBurstLikenessMargin == 0.20)
        #expect(tuned.featurePrintPairRatio == base.featurePrintPairRatio)

        let clamped = GroupingOverrides(likenessDistance: 9, timeReach: 99, burstSlack: 9)
            .applying(to: base)
        #expect(clamped.featurePrintMaxDistance == 1.20)
        #expect(clamped.tightSeconds == 40)          // 10 * max reach 4
        #expect(clamped.looseSeconds == 240)
        #expect(clamped.rapidBurstLikenessMargin == 0.5)
    }

    @Test func overridesSurviveCodableRoundTrip() throws {
        let overrides = GroupingOverrides(likenessDistance: 0.42, timeReach: 1.25, burstSlack: 0.08)
        let data = try JSONEncoder().encode(overrides)
        let decoded = try JSONDecoder().decode(GroupingOverrides.self, from: data)
        #expect(decoded == overrides)
        #expect(GroupingOverrides().isEmpty)
    }

    @Test func preferredOverridesSeedDraftsAndEffectiveSettings() async {
        let overrides = GroupingOverrides(likenessDistance: 0.42, timeReach: 1.5, burstSlack: 0.18)
        let flow = makeParametersFlow(
            assets: [photo("a", at: 0), photo("b", at: 3)],
            preferredOverrides: overrides
        )
        await flow.requestAccessThenScan()
        #expect(flow.groupingOverrides == overrides)
        #expect(abs(flow.likenessOverrideDraft - 0.42) < 0.001)
        #expect(abs(flow.timeReachOverrideDraft - 1.5) < 0.001)
        #expect(abs(flow.burstSlackOverrideDraft - 0.18) < 0.001)
        #expect(flow.effectiveGroupingSettings.featurePrintMaxDistance == 0.42)
        #expect(flow.effectiveGroupingSettings.looseSeconds == 90)   // 60 * 1.5
        #expect(flow.effectiveGroupingSettings.rapidBurstLikenessMargin == 0.18)
        #expect(flow.hasCustomParameters)
    }

    @Test func togglesCommitOnceAndResetRestoresEveryParameter() async {
        let flow = makeParametersFlow(assets: [photo("a", at: 0), photo("b", at: 3)])
        await flow.requestAccessThenScan()
        #expect(!flow.hasCustomParameters)

        flow.likenessOverrideDraft = 0.40
        await flow.toggleLikenessOverride(true)
        #expect(flow.groupingOverrides.likenessDistance == 0.40)
        #expect(flow.effectiveGroupingSettings.featurePrintMaxDistance == 0.40)

        flow.likenessOverrideDraft = 0.42
        await flow.commitLikenessOverrideDrag()
        #expect(flow.groupingOverrides.likenessDistance == 0.42)

        flow.timeReachOverrideDraft = 1.5
        await flow.toggleTimeReachOverride(true)
        #expect(flow.effectiveGroupingSettings.looseSeconds == 90)

        flow.burstSlackOverrideDraft = 0.20
        await flow.toggleBurstSlackOverride(true)
        #expect(flow.effectiveGroupingSettings.rapidBurstLikenessMargin == 0.20)

        flow.showOnlyUnfinished = true
        flow.showBurstsOnly = true
        flow.setGroupOrder(.oldest)
        #expect(flow.hasCustomParameters)

        await flow.resetParameters()
        #expect(!flow.hasCustomParameters)
        #expect(flow.sensitivity == .normal)
        #expect(flow.groupingOverrides == GroupingOverrides())
        #expect(flow.groupOrder == .newest)
        #expect(!flow.showOnlyUnfinished)
        #expect(!flow.showBurstsOnly)
        #expect(abs(flow.likenessOverrideDraft - 0.55) < 0.001)
        #expect(abs(flow.timeReachOverrideDraft - 1.0) < 0.001)
        #expect(abs(flow.burstSlackOverrideDraft - 0.10) < 0.001)
    }

    @Test func sensitivityChangeResyncsDisabledOverrideDrafts() async {
        let flow = makeParametersFlow(assets: [photo("a", at: 0), photo("b", at: 3)])
        await flow.requestAccessThenScan()
        #expect(abs(flow.likenessOverrideDraft - 0.55) < 0.001)

        flow.sensitivityDragIndex = Double(GroupingSettings.Sensitivity.closer.sliderIndex)
        await flow.commitSensitivityDrag()
        #expect(flow.sensitivity == .closer)
        #expect(abs(flow.likenessOverrideDraft - 0.35) < 0.001)

        // With an override on, the preset change leaves its draft untouched.
        flow.likenessOverrideDraft = 0.60
        await flow.toggleLikenessOverride(true)
        flow.sensitivityDragIndex = Double(GroupingSettings.Sensitivity.wider.sliderIndex)
        await flow.commitSensitivityDrag()
        #expect(flow.sensitivity == .wider)
        #expect(abs(flow.likenessOverrideDraft - 0.60) < 0.001)
        #expect(flow.effectiveGroupingSettings.featurePrintMaxDistance == 0.60)
    }
}

import Foundation
import Testing
@testable import KeepersCore

/// The screenshot pass's own print threshold (`screenshotPrintDistance`).
/// Tracking-by-default keeps every existing path — presets, calibration, the
/// golden replay — byte-identical; diverging it retunes only the screenshot
/// pass and joins the session fingerprint (tracking sessions must not).

private struct TableComparer: ImageComparer {
    let distances: [String: Float]
    func distance(between first: String, and second: String) -> Float? {
        distances[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
    }
}

private func shot(_ id: String, _ offset: Double) -> AssetSnapshot {
    photo(id, at: offset) { $0.isScreenshot = true }
}

struct ScreenshotThresholdTests {

    @Test func presetsTrackTheMainThreshold() {
        for stop in GroupingSettings.Sensitivity.allCases {
            let settings = stop.settings
            #expect(settings.screenshotPrintTracksMain)
            #expect(settings.screenshotPrintDistance == settings.featurePrintMaxDistance)
        }
    }

    @Test func trackerFollowsMainUntilDivorced() {
        var settings = GroupingSettings()
        settings.featurePrintMaxDistance = 0.7
        #expect(settings.screenshotPrintDistance == 0.7)

        settings.screenshotPrintDistance = 0.3
        #expect(!settings.screenshotPrintTracksMain)
        settings.featurePrintMaxDistance = 0.9
        #expect(settings.screenshotPrintDistance == 0.3, "divorced stays divorced")
    }

    @Test func divergedThresholdReshapesOnlyTheScreenshotPass() {
        // Four screenshots, each far outside every time window, so nothing
        // can cluster except the screenshot pass. s1/s2 measure 0.2 (joins
        // under any threshold here); s3/s4 measure 0.4 — inside a tracked
        // 0.55, outside a diverged 0.3.
        let assets = [shot("s1", 0), shot("s2", 100_000),
                      shot("s3", 200_000), shot("s4", 300_000)]
        let comparer = TableComparer(distances: ["s1|s2": 0.2, "s3|s4": 0.4])

        var settings = GroupingSettings(
            clusterScreenshots: true,
            screenshotPrintDistance: 0.3
        )
        let diverged = groupAssets(assets, settings: settings, comparer: comparer,
                                   measureSimilarity: false)
        #expect(diverged.groups.count == 1)
        #expect(diverged.groups[0].kind == Group.Kind.screenshot)
        #expect(diverged.groups[0].assetIdentifiers == ["s1", "s2"])

        // Same library, threshold tracking the main 0.55: the looser pass
        // also admits the 0.4 pair.
        settings = GroupingSettings(clusterScreenshots: true)
        let tracked = groupAssets(assets, settings: settings, comparer: comparer,
                                  measureSimilarity: false)
        let trackedMembers = tracked.groups.map { $0.assetIdentifiers }
        #expect(trackedMembers.contains(["s3", "s4"]),
                "the tracked 0.55 must admit the 0.4 pair")
        #expect(tracked.groups.allSatisfy { $0.kind == Group.Kind.screenshot })
    }

    @Test func divergedThresholdChangesTheFingerprint() {
        let diverged = SessionFingerprint(
            settings: GroupingSettings(featurePrintMaxDistance: 0.55,
                                       screenshotPrintDistance: 0.3),
            groups: [], assetIdentifiers: ["a"])
        let tracking = SessionFingerprint(
            settings: GroupingSettings(featurePrintMaxDistance: 0.55),
            groups: [], assetIdentifiers: ["a"])
        #expect(diverged.value != tracking.value)
    }

    @Test func trackingFingerprintIsIndependentOfTheKnob() {
        // Two construction paths that both track must fingerprint identically:
        // a session saved through one reads fresh through the other.
        let preset = SessionFingerprint(
            settings: GroupingSettings.Sensitivity.normal.settings,
            groups: [], assetIdentifiers: ["a"])
        let manual = SessionFingerprint(
            settings: GroupingSettings(tightSeconds: 10, looseSeconds: 60,
                                       featurePrintMaxDistance: 0.55),
            groups: [], assetIdentifiers: ["a"])
        #expect(preset.value == manual.value)
    }
}

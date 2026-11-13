import Foundation
import Testing
@testable import KeepersCore

/// The screenshot pass (a Keepers-only addition; the Python engine has no such
/// pass, which is why it is off by default and cannot touch the golden parity
/// fixture).

private struct TableComparer: ImageComparer {
    var table: [String: Float]
    func distance(between first: String, and second: String) -> Float? {
        table[first < second ? "\(first)|\(second)" : "\(second)|\(first)"]
    }
}

private func screenshot(_ id: String, at offset: Double) -> AssetSnapshot {
    photo(id, at: offset) { $0.isScreenshot = true }
}

@Test func screenshotPassFindsDuplicatesWeeksApart() {
    // Taken 30 days apart: no time window can join these. Only the print can.
    let assets = [screenshot("shot-1", at: 0), screenshot("shot-2", at: 30 * 86_400)]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterScreenshots = true
    let comparer = TableComparer(table: ["shot-1|shot-2": 0.1])

    let on = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(on.groups.count == 1)
    #expect(on.groups[0].kind == .screenshot)
    #expect(on.groups[0].assetIdentifiers == ["shot-1", "shot-2"])
    #expect(on.groups[0].confidence == .high)
    #expect(on.ungroupedIdentifiers.isEmpty)

    // Off (the parity-compatible default): nothing groups, nothing changes.
    var off = settings
    off.clusterScreenshots = false
    let offResult = groupAssets(assets, settings: off, comparer: comparer)
    #expect(offResult.groups.isEmpty)
    #expect(offResult.ungroupedIdentifiers == ["shot-1", "shot-2"])
}

@Test func screenshotPassIgnoresFarPairsAndNonScreenshots() {
    let day = 86_400.0
    // Each photo is days away from every other one, so only the screenshot
    // pass could join anything — and it only ever looks at screenshots.
    let assets = [
        screenshot("shot-1", at: 0),
        screenshot("shot-2", at: 30 * day),
        photo("normal-1", at: 2 * day),
        photo("normal-2", at: 40 * day),
    ]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterScreenshots = true
    // Everything measures far: no cluster, and the normal photos never enter
    // the screenshot pass at all.
    let comparer = TableComparer(table: [:])
    let result = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(result.groups.isEmpty)
    #expect(result.ungroupedIdentifiers == ["normal-1", "normal-2", "shot-1", "shot-2"])
}

@Test func screenshotPassLeavesTimeGroupsAlone() {
    // A tight pair of screenshots: the time engine already grouped them, so
    // the pass must not duplicate or re-shape that group.
    let assets = [screenshot("shot-1", at: 0), screenshot("shot-2", at: 3)]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterScreenshots = true
    let comparer = TableComparer(table: ["shot-1|shot-2": 0.1])
    let result = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(result.groups.count == 1)
    #expect(result.groups[0].kind == .tight)
}

@Test func screenshotPassIsTransitive() {
    // 1~2 and 2~3 are close; 1~3 is never measured close. Union-find must
    // still yield one group of three, not a pair plus a singleton.
    let assets = [
        screenshot("s1", at: 0),
        screenshot("s2", at: 30 * 86_400),
        screenshot("s3", at: 60 * 86_400),
    ]
    var settings = GroupingSettings.Sensitivity.normal.settings
    settings.clusterScreenshots = true
    let comparer = TableComparer(table: [
        "s1|s2": 0.2,
        "s2|s3": 0.2,
        "s1|s3": 0.9,
    ])
    let result = groupAssets(assets, settings: settings, comparer: comparer)
    #expect(result.groups.count == 1)
    #expect(result.groups[0].size == 3)
}

@Test func screenshotSettingChangesTheFingerprint() {
    let groups: [Group] = []
    var off = GroupingSettings.Sensitivity.normal.settings
    var on = off
    on.clusterScreenshots = true
    let a = SessionFingerprint(settings: off, groups: groups, assetIdentifiers: [])
    let b = SessionFingerprint(settings: on, groups: groups, assetIdentifiers: [])
    #expect(a.value != b.value, "toggling screenshots must not reuse a fingerprint")
}
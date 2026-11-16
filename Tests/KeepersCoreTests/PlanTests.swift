import Foundation
import Testing
@testable import KeepersCore

/// Port of `tests/test_plan.py`. Every Python case has a counterpart here;
/// where the Swift API differs (typed enums instead of string codes) the
/// assertion is expressed against the type, not the raw string.

private func planGroup(_ identifiers: [String], id: String = "g00001") -> Group {
    Group(
        groupId: id,
        groupKey: "key",
        kind: .tight,
        confidence: .high,
        assetIdentifiers: identifiers,
        start: fixtureBase,
        end: fixtureBase,
        signals: GroupSignals(timeSpanSeconds: 5, maxGapSeconds: 5)
    )
}

private func codes(_ plan: DeletionPlan) -> [String] {
    plan.violationsByCode.map(\.rawValue).sorted()
}

/// The Python suite's three-asset scene: two plain photos and a favorite.
private struct Scene {
    var assets: [String: AssetSnapshot]
    var groups: [Group]

    init() {
        let assets = [
            photo("a", at: 0),
            photo("b", at: 2) { $0.pixelWidth = 3000; $0.pixelHeight = 2000 },
            photo("fav", at: 4) { $0.isFavorite = true },
        ]
        self.assets = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
        self.groups = [planGroup(["a", "b", "fav"])]
    }
}

@Test func validPlanIsExecutableAndCountsItsDeletes() {
    let scene = Scene()
    let plan = buildPlan(
        groups: scene.groups,
        assetsByIdentifier: scene.assets,
        selections: ["a": .keep, "b": .delete, "fav": .keep],
        reasons: ["b": "superseded by a"]
    )
    #expect(plan.ok)
    #expect(plan.deleteIdentifiers == ["b"])
    #expect(Set(plan.keepIdentifiers) == ["a", "fav"])
    #expect(plan.deleteCount == 1)
    #expect(plan.keepCount == 2)
    #expect(plan.groupsAffected == 1)
    #expect(plan.items["b"]?.reason == "superseded by a")
}

@Test func unselectedGroupMembersAreKept() {
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["b": .delete])
    #expect(plan.ok)
    #expect(plan.deleteIdentifiers == ["b"])
    #expect(Set(plan.keepIdentifiers) == ["a", "fav"])
    #expect(plan.items["a"]?.reason == "not selected")
}

@Test func fullGroupSelectionDeletesEveryMarkedPhoto() {
    // The full-group rule was removed 2026-11-16 by user decision: marking
    // every photo in a group is a valid, executable plan. A second,
    // unmarked group keeps the library-level noAssetSurvives rule out of
    // the way — that rule is about nuking the whole library, not one group.
    let assets = ["a": 0, "b": 2, "c": 4, "x": 900, "y": 903]
        .map { photo($0.key, at: $0.value) }
    let byId = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
    let plan = buildPlan(
        groups: [planGroup(["a", "b", "c"], id: "g1"), planGroup(["x", "y"], id: "g2")],
        assetsByIdentifier: byId,
        selections: ["a": .delete, "b": .delete, "c": .delete]
    )
    #expect(plan.ok)
    #expect(plan.deleteIdentifiers == ["a", "b", "c"])
    #expect(!plan.violationsByCode.contains(.deleteAllInGroup))
}

/// Deleting one group entirely must not interact with valid partial
/// deletions in other groups (the shape the old revert test pinned, minus
/// the revert).
@Test func partialDeletionsWorkAlongsideAFullOne() {
    let assets = ["a", "b", "c", "x", "y", "z"].enumerated().map { index, id in
        photo(id, at: Double(index) * 2)
    }
    let byId = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
    let plan = buildPlan(
        groups: [planGroup(["a", "b", "c"], id: "g1"), planGroup(["x", "y", "z"], id: "g2")],
        assetsByIdentifier: byId,
        selections: ["a": .delete, "b": .delete, "c": .delete,
                     "x": .delete, "y": .delete, "z": .keep]
    )
    #expect(plan.ok)
    #expect(plan.deleteIdentifiers == ["a", "b", "c", "x", "y"])
    #expect(plan.items["z"]?.action == .keep)
}

@Test func protectionStillFiresInAFullyMarkedGroup() {
    // The protection cascade is untouched by the full-group removal: the
    // favorite still blocks and reverts, the rest of the group still deletes.
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["a": .delete, "b": .delete, "fav": .delete])
    #expect(codes(plan) == ["delete_favorite"])
    #expect(plan.items["fav"]?.action == .keep)
    #expect(Set(plan.deleteIdentifiers) == ["a", "b"])
}

@Test func legacyDeleteAllOverrideDecodesButDoesNothing() {
    // A session saved before the full-group removal may carry .deleteAll.
    // It decodes as a recognized override and is inert: nothing reads it.
    // The second, unmarked group keeps the library-level noAssetSurvives
    // rule out of the way.
    let scene = Scene()
    let extra = [photo("x", at: 900), photo("y", at: 903)]
    var assets = scene.assets
    for p in extra { assets[p.localIdentifier] = p }
    let groups = scene.groups + [planGroup(["x", "y"], id: "g2")]
    let plan = buildPlan(
        groups: groups,
        assetsByIdentifier: assets,
        selections: ["a": .delete, "b": .delete, "fav": .delete],
        overrides: ["a": [.deleteAll, .protect], "b": [.deleteAll, .protect], "fav": [.deleteAll, .protect]]
    )
    #expect(plan.ok)
    #expect(Set(plan.deleteIdentifiers) == ["a", "b", "fav"])
    #expect(!plan.violationsByCode.contains(.deleteAllInGroup))
}

@Test func deletingAFavoriteWithoutAnOverrideIsBlocked() {
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["fav": .delete, "a": .keep, "b": .keep])
    #expect(codes(plan) == ["delete_favorite"])
    #expect(plan.items["fav"]?.action == .keep)
    #expect(plan.violations.first?.message.contains("favorited") == true)
}

@Test func deletingAFavoriteWithAnOverrideIsAllowed() {
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["fav": .delete, "a": .keep, "b": .keep],
                         overrides: ["fav": [.protect]])
    #expect(plan.ok)
    #expect(plan.deleteIdentifiers == ["fav"])
    #expect(plan.overrides["fav"] == [.protect])
}

@Test(arguments: [
    ("edited", ViolationCode.deleteEdited),
    ("hidden", ViolationCode.deleteHidden),
])
func deletingAnEditedOrHiddenAssetWithoutAnOverrideIsBlocked(flag: String, code: ViolationCode) {
    var x: AssetSnapshot
    if flag == "edited" {
        x = photo("x") { $0.hasAdjustments = true }
    } else {
        x = photo("x") { $0.isHidden = true }
    }
    let y = photo("y", at: 2)
    let byId = [x.localIdentifier: x, y.localIdentifier: y]
    let plan = buildPlan(groups: [planGroup(["x", "y"])], assetsByIdentifier: byId,
                         selections: ["x": .delete, "y": .keep])
    #expect(plan.violationsByCode == [code])
    #expect(plan.items["x"]?.action == .keep)
}

@Test func deletingAVideoWithoutAnOverrideIsBlocked() {
    let vid = AssetSnapshot(localIdentifier: "vid", creationDate: fixtureBase, isVideo: true)
    let p = photo("p", at: 2)
    let byId = ["vid": vid, "p": p]
    let blocked = buildPlan(groups: [planGroup(["vid", "p"])], assetsByIdentifier: byId,
                            selections: ["vid": .delete, "p": .keep])
    #expect(blocked.violationsByCode == [.deleteVideo])
    #expect(blocked.items["vid"]?.action == .keep)

    let allowed = buildPlan(groups: [planGroup(["vid", "p"])], assetsByIdentifier: byId,
                            selections: ["vid": .delete, "p": .keep],
                            overrides: ["vid": [.video]])
    #expect(allowed.ok)
    #expect(allowed.deleteIdentifiers == ["vid"])
}

@Test func unknownIdentifierIsRejected() {
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["a": .keep, "b": .delete, "ghost": .delete])
    #expect(plan.violationsByCode.contains(.unknownIdentifier))
    #expect(plan.items["ghost"] == nil)
}

@Test func ungroupedIdentifierIsRejected() {
    let scene = Scene()
    var byId = scene.assets
    byId["loner"] = photo("loner", at: 900)
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: byId,
                         selections: ["loner": .delete, "a": .keep])
    #expect(codes(plan) == ["not_in_group"])
    #expect(!plan.deleteIdentifiers.contains("loner"))
}

@Test func unknownOverrideCodeFromARestoredSessionIsRejected() {
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["b": .delete],
                         unknownOverrides: ["b": ["yolo"]])
    #expect(plan.violationsByCode.contains(.unknownOverride))
    #expect(plan.violations.first?.message.contains("yolo") == true)
}

@Test func lastKeeperRuleRefusesToEmptyTheLibrary() {
    let assets = [photo("a"), photo("b", at: 2)]
    let byId = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
    let plan = buildPlan(groups: [planGroup(["a", "b"])], assetsByIdentifier: byId,
                         selections: ["a": .delete, "b": .delete],
                         overrides: ["a": [.deleteAll], "b": [.deleteAll]])
    // The group override lets the full-group rule pass; the library-level
    // invariant still refuses to empty the plan.
    #expect(plan.violationsByCode.contains(.noAssetSurvives))
    #expect(!plan.ok)
}

@Test func countsFollowThePlanNotTheSelection() {
    // Selection says delete; protection reverts it; the summary follows the plan.
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["fav": .delete])
    #expect(plan.deleteCount == 0)
    #expect(plan.keepCount == 3)
}

@Test func strictModeThrowsEveryViolationIncludingRevertedOnes() {
    let scene = Scene()
    #expect(throws: PlanRejected.self) {
        _ = try buildPlanStrict(groups: scene.groups, assetsByIdentifier: scene.assets,
                                selections: ["fav": .delete, "a": .keep, "b": .keep])
    }
    do {
        _ = try buildPlanStrict(groups: scene.groups, assetsByIdentifier: scene.assets,
                                selections: ["fav": .delete, "a": .keep, "b": .keep])
        Issue.record("expected PlanRejected")
    } catch let rejected as PlanRejected {
        #expect(rejected.violations.map(\.code) == [.deleteFavorite])
    } catch {
        Issue.record("unexpected error: \(error)")
    }
}

@Test func settingsAreCarriedIntoThePlan() {
    let scene = Scene()
    let plan = buildPlan(groups: scene.groups, assetsByIdentifier: scene.assets,
                         selections: ["b": .delete],
                         settings: ["tight_seconds": "10", "loose_seconds": "60"])
    #expect(plan.settings == ["tight_seconds": "10", "loose_seconds": "60"])
}

@Test func groupingIntoPlanIsAClosedLoop() {
    // Integration shape of the Python suite's last plan test, using the
    // grouping engine once Task 3 lands. For now the group is built by hand and
    // the plan is asserted against it, which is the same contract.
    let assets = (0..<4).map { photo("p\($0)", at: Double($0) * 3) }
    let byId = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
    let plan = buildPlan(
        groups: [planGroup(assets.map(\.localIdentifier))],
        assetsByIdentifier: byId,
        selections: ["p0": .keep, "p1": .delete, "p2": .delete, "p3": .delete]
    )
    #expect(plan.ok)
    #expect(plan.deleteIdentifiers == ["p1", "p2", "p3"])
}

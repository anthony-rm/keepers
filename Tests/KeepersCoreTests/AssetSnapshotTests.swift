import Foundation
import Testing
@testable import KeepersCore

/// Shared base date so fixtures read like a real shoot: 2024-07-14 15:00 UTC.
let fixtureBase = Date(timeIntervalSince1970: 1_720_969_200)

func fixtureDate(_ offsetSeconds: Double) -> Date {
    fixtureBase.addingTimeInterval(offsetSeconds)
}

/// A 4032x3024 still, the default shape for fixtures.
func photo(_ id: String, at offset: Double = 0, _ more: (inout AssetSnapshot) -> Void = { _ in }) -> AssetSnapshot {
    var a = AssetSnapshot(
        localIdentifier: id,
        creationDate: fixtureDate(offset),
        pixelWidth: 4032,
        pixelHeight: 3024
    )
    more(&a)
    return a
}

struct AssetSnapshotTests {
    @Test func defaultsDescribeAPlainPhoto() {
        let a = AssetSnapshot(localIdentifier: "L0/001")
        #expect(a.isPhoto)
        #expect(!a.isVideo)
        #expect(!a.hasGPS)
        #expect(!a.hasDimensions)
        #expect(!a.isEdited)
        #expect(a.creationDate == nil)
        #expect(a.burstIdentifier == nil)
    }

    @Test func videoIsNotAPhotoAndStillCountsAsAnAsset() {
        let v = AssetSnapshot(localIdentifier: "L0/002", isVideo: true)
        #expect(v.isVideo)
        #expect(!v.isPhoto)
    }

    @Test func gpsNeedsBothCoordinates() {
        var a = AssetSnapshot(localIdentifier: "L0/003")
        a.latitude = 48.8566
        #expect(!a.hasGPS)
        a.longitude = 2.3522
        #expect(a.hasGPS)
    }

    @Test func zeroDimensionsMeanUnknown() {
        let a = AssetSnapshot(localIdentifier: "L0/004", pixelWidth: 0, pixelHeight: 3024)
        #expect(!a.hasDimensions)
    }

    @Test func editedMeansPhotoKitHasAdjustments() {
        #expect(photo("L0/005").isEdited == false)
        #expect(photo("L0/006") { $0.hasAdjustments = true }.isEdited)
    }

    /// The scenario set the Python fixtures encode: a burst pair, a favorite,
    /// a video, an edited copy and an undated asset.
    @Test func fixtureScenarioCoversEveryProtectionRule() {
        let assets = [
            photo("burst-1", at: 0) { $0.burstIdentifier = "BURST-A" },
            photo("burst-2", at: 1) { $0.burstIdentifier = "BURST-A" },
            photo("fav", at: 30) { $0.isFavorite = true },
            AssetSnapshot(localIdentifier: "clip", creationDate: fixtureDate(60),
                          pixelWidth: 1920, pixelHeight: 1080, isVideo: true),
            photo("edited", at: 90) { $0.hasAdjustments = true },
            AssetSnapshot(localIdentifier: "undated"),
        ]
        #expect(assets.filter(\.isFavorite).map(\.localIdentifier) == ["fav"])
        #expect(assets.filter(\.isVideo).map(\.localIdentifier) == ["clip"])
        #expect(assets.filter(\.isEdited).map(\.localIdentifier) == ["edited"])
        #expect(assets.filter { $0.creationDate == nil }.map(\.localIdentifier) == ["undated"])
        let bursts = Dictionary(grouping: assets.compactMap(\.burstIdentifier), by: { $0 })
        #expect(bursts["BURST-A"]?.count == 2)
    }
}

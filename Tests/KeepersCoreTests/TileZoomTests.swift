import Testing
@testable import KeepersCore

/// View > Bigger / Smaller: a ladder with real edges, and a restored value
/// that always snaps to a step the UI can actually draw.

@Test func zoomLadderHasFiveStepsAroundTheShippedSize() {
    #expect(TileZoom.steps == [96, 132, 168, 216, 264])
    #expect(TileZoom.defaultSize == 132)
    // The shipped size sits low in the ladder: room to grow, one step down.
    #expect(TileZoom.index(of: TileZoom.defaultSize) == 1)
    #expect(TileZoom.bigger(than: TileZoom.defaultSize) != nil)
    #expect(TileZoom.smaller(than: TileZoom.defaultSize) != nil)
}

@Test func zoomStepsStopAtBothEnds() {
    var size = TileZoom.steps.first!
    var upSteps = 0
    while let next = TileZoom.bigger(than: size) { size = next; upSteps += 1 }
    #expect(size == TileZoom.steps.last)
    #expect(upSteps == TileZoom.steps.count - 1)
    #expect(TileZoom.bigger(than: size) == nil, "no zoom past the top step")

    var downSteps = 0
    while let next = TileZoom.smaller(than: size) { size = next; downSteps += 1 }
    #expect(size == TileZoom.steps.first)
    #expect(downSteps == TileZoom.steps.count - 1)
    #expect(TileZoom.smaller(than: size) == nil, "no zoom past the bottom step")
}

@Test func restoredZoomSnapsToTheNearestStep() {
    // A stored value from another build, a hand-edited plist, or 0 (absent
    // key) must never leave the UI between steps.
    #expect(TileZoom.snapped(0) == 96)
    #expect(TileZoom.snapped(150) == 132)
    #expect(TileZoom.snapped(160) == 168)
    #expect(TileZoom.snapped(10_000) == 264)
    for step in TileZoom.steps {
        #expect(TileZoom.snapped(step) == step)
        #expect(TileZoom.steps.contains(TileZoom.snapped(step + 3)))
    }
}

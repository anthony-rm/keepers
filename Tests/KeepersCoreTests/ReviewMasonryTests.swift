import Foundation
import Testing
@testable import KeepersCore

private func group(_ key: String, photos: Int) -> Group {
    Group(
        groupId: key,
        groupKey: key,
        kind: .tight,
        confidence: .high,
        assetIdentifiers: (0..<photos).map { "\(key)-\($0)" },
        start: nil,
        end: nil,
        signals: GroupSignals()
    )
}

@Test func equalGroupsAlternateBetweenColumns() {
    let groups = (0..<4).map { group("g\($0)", photos: 2) }
    let columns = ReviewMasonry.distribute(groups, columnCount: 2)
    #expect(columns.map { $0.map(\.groupKey) } == [["g0", "g2"], ["g1", "g3"]])
}

@Test func everyGroupLandsOnceAndKeepsStreamOrderWithinItsColumn() {
    let groups = (0..<9).map { group("g\($0)", photos: 2 + ($0 % 4)) }
    let columns = ReviewMasonry.distribute(groups, columnCount: 3)
    #expect(columns.count == 3)
    let flattened = columns.flatMap { $0 }
    #expect(flattened.count == groups.count)
    #expect(Set(flattened.map(\.groupKey)) == Set(groups.map(\.groupKey)))
    for column in columns {
        let order = column.map { Int($0.groupKey.dropFirst())! }
        #expect(order == order.sorted())
    }
}

@Test func tallGroupPushesFollowingGroupsToShorterColumns() {
    let groups = [group("tall", photos: 8), group("a", photos: 2), group("b", photos: 2)]
    let columns = ReviewMasonry.distribute(groups, columnCount: 2)
    #expect(columns[0].map(\.groupKey) == ["tall"])
    #expect(columns[1].map(\.groupKey) == ["a", "b"])
}

@Test func singleOrZeroColumnCountKeepsTheStreamOrder() {
    let groups = (0..<4).map { group("g\($0)", photos: 3) }
    let one = ReviewMasonry.distribute(groups, columnCount: 1)
    #expect(one.count == 1)
    #expect(one[0].map(\.groupKey) == groups.map(\.groupKey))
    let zero = ReviewMasonry.distribute(groups, columnCount: 0)
    #expect(zero.count == 1)
    #expect(zero[0].map(\.groupKey) == groups.map(\.groupKey))
}

@Test func cardHeightsTrackRowsAndTileSize() {
    // One photo row + fixed chrome; a third photo adds a second row + row gap.
    #expect(ReviewMasonry.cardHeight(photoCount: 2, tilePointSize: 144)
            == 144 + ReviewMasonry.cardFixedChrome)
    #expect(ReviewMasonry.cardHeight(photoCount: 3, tilePointSize: 144)
            == 2 * 144 + ReviewMasonry.rowSpacing + ReviewMasonry.cardFixedChrome)
    #expect(ReviewMasonry.cardHeight(photoCount: 4, tilePointSize: 144)
            == ReviewMasonry.cardHeight(photoCount: 3, tilePointSize: 144))
}

@Test func columnHeightSumsCardsAndInterCardSpacing() {
    let groups = [group("a", photos: 2), group("b", photos: 3)]
    let expected = ReviewMasonry.cardHeight(photoCount: 2, tilePointSize: 132)
        + ReviewMasonry.cardSpacing
        + ReviewMasonry.cardHeight(photoCount: 3, tilePointSize: 132)
    #expect(ReviewMasonry.columnHeight(groups, tilePointSize: 132) == expected)
    #expect(ReviewMasonry.columnHeight([], tilePointSize: 132) == 0)
}

@Test func oddGroupsEstimateAnExtraRow() {
    #expect(ReviewMasonry.estimatedHeightUnits(photoCount: 2)
            < ReviewMasonry.estimatedHeightUnits(photoCount: 3))
    #expect(ReviewMasonry.estimatedHeightUnits(photoCount: 3)
            == ReviewMasonry.estimatedHeightUnits(photoCount: 4))
    #expect(ReviewMasonry.estimatedHeightUnits(photoCount: 4)
            < ReviewMasonry.estimatedHeightUnits(photoCount: 5))
    #expect(ReviewMasonry.estimatedHeightUnits(photoCount: 0)
            == ReviewMasonry.estimatedHeightUnits(photoCount: 1))
}

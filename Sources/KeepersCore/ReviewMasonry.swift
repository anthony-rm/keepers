import Foundation

/// Column distribution for the review stream's masonry layout.
///
/// The stream used to be a row grid: every row waited for its tallest card,
/// so a two-photo group beside a larger one left a blank band underneath it.
/// Placing each group into the currently shortest column keeps the columns
/// level and lets short cards stack directly under each other. Heights are
/// counted in photo-row units without the tile's actual point size, so
/// pinch-zoom reflows cards inside their column instead of reshuffling them,
/// and assignment is deterministic (visible order must never depend on
/// dictionary iteration).
public enum ReviewMasonry {
    /// One card's controls row, padding and inter-card gap, expressed in
    /// photo-row units (roughly 90 pt against a 144 pt row at the default tile).
    private static let cardChromeUnits: Double = 0.62

    /// Vertical gap between cards in a column. Matches the stream's stacks.
    public static let cardSpacing: Double = 16
    /// Vertical gap between photo rows inside a card.
    public static let rowSpacing: Double = 12
    /// Padding (24) + photo-to-controls gap (8) + controls row with its top
    /// padding (22): the part of a card's height that does not depend on the
    /// tile size or photo count. `GroupCardView` pins the controls row to the
    /// same 20 pt (+2 pt top) so this stays exact.
    public static let cardFixedChrome: Double = 54

    /// Estimated height in photo-row units for a group of `photoCount`
    /// assets, two tiles per row.
    public static func estimatedHeightUnits(photoCount: Int) -> Double {
        let rows = (max(1, photoCount) + 1) / 2
        return Double(rows) + cardChromeUnits
    }

    /// Exact rendered height of one group card at `tilePointSize`.
    public static func cardHeight(photoCount: Int, tilePointSize: Double) -> Double {
        let rows = Double((max(1, photoCount) + 1) / 2)
        return rows * tilePointSize + (rows - 1) * rowSpacing + cardFixedChrome
    }

    /// Total height of a column's cards including the gaps between them.
    /// Feeding this to each column's frame keeps the scroll document height
    /// fixed, so lazy realization of upcoming cards cannot resize the scroll
    /// view mid-gesture (which showed up as jumpy scrolling).
    public static func columnHeight(_ groups: [Group], tilePointSize: Double) -> Double {
        guard !groups.isEmpty else { return 0 }
        let cards = groups.reduce(0.0) {
            $0 + cardHeight(photoCount: $1.assetIdentifiers.count, tilePointSize: tilePointSize)
        }
        return cards + Double(groups.count - 1) * cardSpacing
    }

    /// Splits `groups` (in display order) into `columnCount` columns, always
    /// adding the next group to the shortest column (leftmost on ties).
    /// Each column keeps the input order of the groups it receives.
    public static func distribute(_ groups: [Group], columnCount: Int) -> [[Group]] {
        let count = max(1, columnCount)
        var columns = Array(repeating: [Group](), count: count)
        var heights = Array(repeating: 0.0, count: count)
        for group in groups {
            var shortest = 0
            for index in 1..<count where heights[index] < heights[shortest] {
                shortest = index
            }
            columns[shortest].append(group)
            heights[shortest] += estimatedHeightUnits(photoCount: group.assetIdentifiers.count)
        }
        return columns
    }
}

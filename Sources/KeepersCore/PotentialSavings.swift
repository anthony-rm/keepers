import Foundation

/// A rough projection of the storage that keeping one photo per group would
/// free, computed from the sizes Photos reported for the scanned groups.
///
/// The largest measured member of each group is assumed kept, so the number is
/// a conservative floor: keeping any other member frees more. Sizes Photos did
/// not report are left out of the byte total, never guessed, and counted so
/// the panel can say the figure is partial.
public struct PotentialSavings: Equatable, Sendable {
    public var bytesSavable: Int64
    /// Sized assets in groups of two or more.
    public var measuredPhotos: Int
    /// Assets in those groups whose size Photos did not report.
    public var unmeasuredPhotos: Int
    public var groupsCounted: Int

    public static let empty = PotentialSavings()

    public init(bytesSavable: Int64 = 0, measuredPhotos: Int = 0,
                unmeasuredPhotos: Int = 0, groupsCounted: Int = 0) {
        self.bytesSavable = bytesSavable
        self.measuredPhotos = measuredPhotos
        self.unmeasuredPhotos = unmeasuredPhotos
        self.groupsCounted = groupsCounted
    }

    public init(groups: [Group], sizes: [String: Int64]) {
        var bytes: Int64 = 0
        var measured = 0
        var unmeasured = 0
        var counted = 0
        for group in groups where group.assetIdentifiers.count >= 2 {
            var known: [Int64] = []
            for identifier in group.assetIdentifiers {
                if let size = sizes[identifier], size > 0 {
                    known.append(size)
                    measured += 1
                } else {
                    unmeasured += 1
                }
            }
            guard let kept = known.max() else { continue }
            bytes += known.reduce(0, +) - kept
            counted += 1
        }
        self.init(bytesSavable: bytes, measuredPhotos: measured,
                  unmeasuredPhotos: unmeasured, groupsCounted: counted)
    }

    public var hasEstimate: Bool { bytesSavable > 0 }
}

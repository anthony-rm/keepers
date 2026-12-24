import Foundation

/// A date range the user wants left out of cleanup. Days are compared in the
/// provided calendar, both ends inclusive; the stored instants are normalized
/// only for display.
public struct QuietPeriod: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var start: Date
    public var end: Date

    public init(id: UUID = UUID(), start: Date, end: Date) {
        self.id = id
        self.start = start
        self.end = end
    }

    public var normalizedStart: Date { min(start, end) }
    public var normalizedEnd: Date { max(start, end) }

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: date)
        let lower = calendar.startOfDay(for: normalizedStart)
        let upper = calendar.startOfDay(for: normalizedEnd)
        return day >= lower && day <= upper
    }
}

/// User rules that take photos out of cleanup entirely. Additive to the
/// built-in favorite / edited / hidden / video protections; no rule ranks a
/// keeper and no rule is overridable per photo.
public struct ReviewProtections: Codable, Hashable, Sendable {
    public var protectPhotosInAnyAlbum: Bool
    public var protectedAlbumIDs: [String]
    public var quietPeriods: [QuietPeriod]

    public static let none = ReviewProtections()

    public init(protectPhotosInAnyAlbum: Bool = false,
                protectedAlbumIDs: [String] = [],
                quietPeriods: [QuietPeriod] = []) {
        self.protectPhotosInAnyAlbum = protectPhotosInAnyAlbum
        self.protectedAlbumIDs = protectedAlbumIDs
        self.quietPeriods = quietPeriods
    }

    public var isActive: Bool {
        protectPhotosInAnyAlbum || !protectedAlbumIDs.isEmpty || !quietPeriods.isEmpty
    }

    public var needsAlbumMembership: Bool {
        protectPhotosInAnyAlbum || !protectedAlbumIDs.isEmpty
    }

    /// True when the date is inside any quiet period. An unknown date cannot
    /// be proven outside, so it is protected while a quiet period exists.
    public func isProtectedByQuietPeriod(_ date: Date?, calendar: Calendar = .current) -> Bool {
        guard !quietPeriods.isEmpty else { return false }
        guard let date else { return true }
        return quietPeriods.contains { $0.contains(date, calendar: calendar) }
    }

    /// True when the albums qualify under the album rules. Unknown membership
    /// cannot be proven clear, so it is protected while an album rule exists.
    public func isProtectedByAlbums(_ albumIDs: Set<String>?) -> Bool {
        guard needsAlbumMembership else { return false }
        guard let albumIDs else { return true }
        if protectPhotosInAnyAlbum, !albumIDs.isEmpty { return true }
        if !protectedAlbumIDs.isEmpty,
           !albumIDs.isDisjoint(with: Set(protectedAlbumIDs)) { return true }
        return false
    }

    public func isProtected(creationDate: Date?, albumIDs: Set<String>?,
                            calendar: Calendar = .current) -> Bool {
        isProtectedByQuietPeriod(creationDate, calendar: calendar)
            || isProtectedByAlbums(albumIDs)
    }
}

import Foundation

/// Read-only arithmetic behind the Before You Move sheet. Nothing here
/// decides a keeper: it only describes what the current plan does.
public struct MoveSummary: Equatable, Sendable {
    public var groupsAffected: Int
    public var photosMoving: Int
    public var photosStaying: Int
    public var blockedPhotos: Int
    public var protectedStaying: Int
    public var leftAloneGroups: Int
    public var isBlocked: Bool

    public static let empty = MoveSummary()

    public init(groupsAffected: Int = 0, photosMoving: Int = 0, photosStaying: Int = 0,
                blockedPhotos: Int = 0, protectedStaying: Int = 0,
                leftAloneGroups: Int = 0, isBlocked: Bool = false) {
        self.groupsAffected = groupsAffected
        self.photosMoving = photosMoving
        self.photosStaying = photosStaying
        self.blockedPhotos = blockedPhotos
        self.protectedStaying = protectedStaying
        self.leftAloneGroups = leftAloneGroups
        self.isBlocked = isBlocked
    }

    public init(groups: [Group], assetsByIdentifier: [String: AssetSnapshot],
                plan: DeletionPlan, leftAloneGroups: Int = 0) {
        let moving = Set(plan.deleteIdentifiers)
        let blockedIdentifiers = Set(
            plan.violations
                .filter { $0.code.isBlocking }
                .compactMap(\.identifier)
        )
        var protectedStaying = 0
        for group in groups {
            for identifier in group.assetIdentifiers where !moving.contains(identifier) {
                guard let asset = assetsByIdentifier[identifier] else { continue }
                if asset.isFavorite || asset.isEdited || asset.isHidden || asset.isVideo {
                    protectedStaying += 1
                }
            }
        }
        self.init(
            groupsAffected: plan.groupsAffected,
            photosMoving: moving.count,
            photosStaying: plan.keepCount,
            blockedPhotos: blockedIdentifiers.count,
            protectedStaying: protectedStaying,
            leftAloneGroups: leftAloneGroups,
            isBlocked: !plan.ok
        )
    }
}

import Foundation

/// One asset, reduced to exactly what the engine consumes.
///
/// Videos are not assets Keepers knows about: the loader enumerates still
/// photos only, so this type has no video flag and the engine cannot compare
/// a video with a photo.
///
/// `isScreenshot` comes from PhotoKit's own `mediaSubtypes.photoScreenshot`
/// flag — Apple's classification, since filenames are not exposed on macOS.
/// There is no `fileSize`: PhotoKit exposes no byte count on macOS; sizes are
/// read through the separate estimate seam.
///
/// Every field except `localIdentifier` is optional-in-effect: PhotoKit yields
/// an asset with no capture date, no location, or zero dimensions, and the
/// engine must degrade rather than crash.
public struct AssetSnapshot: Hashable, Sendable, Codable {
    public var localIdentifier: String
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    /// 0 when PhotoKit reports no pixels.
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var isFavorite: Bool
    public var isHidden: Bool
    public var hasAdjustments: Bool
    public var isScreenshot: Bool
    public var burstIdentifier: String?
    /// Live Photo. Grouped like a photo; never hashed, never auto-deleted.
    public var isLive: Bool

    public init(
        localIdentifier: String,
        creationDate: Date? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        hasAdjustments: Bool = false,
        isScreenshot: Bool = false,
        burstIdentifier: String? = nil,
        isLive: Bool = false
    ) {
        self.localIdentifier = localIdentifier
        self.creationDate = creationDate
        self.latitude = latitude
        self.longitude = longitude
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasAdjustments = hasAdjustments
        self.isScreenshot = isScreenshot
        self.burstIdentifier = burstIdentifier
        self.isLive = isLive
    }

    // -- derived, mirroring Asset's properties ------------------------------

    public var hasGPS: Bool { latitude != nil && longitude != nil }

    /// Both dimensions known. The dimensions signal only compares these.
    public var hasDimensions: Bool { pixelWidth > 0 && pixelHeight > 0 }

    /// The engine's notion of "edited" (the plan's `delete_edited` rule).
    public var isEdited: Bool { hasAdjustments }

    /// Per-photo content revision kept in the durable "already seen" memory:
    /// edited state, pixel geometry and capture date. When one of these changes
    /// for a member of a studied group, the group no longer matches its saved
    /// signature and is proposed again.
    public var contentRevision: String {
        let edited = hasAdjustments ? "e" : "-"
        let date = creationDate?.timeIntervalSince1970 ?? 0
        return "\(edited)|\(pixelWidth)x\(pixelHeight)|\(date)"
    }

    /// True when both snapshots describe the same photo for grouping purposes:
    /// same identity, time, place, geometry, screenshot/burst/live flags.
    /// Protection flags (`isFavorite`, `isHidden`, `hasAdjustments`) are
    /// deliberately outside this: they steer the plan, not membership, and the
    /// commit path re-reads them live anyway.
    public func matchesGroupingFields(of other: AssetSnapshot) -> Bool {
        localIdentifier == other.localIdentifier
            && creationDate == other.creationDate
            && latitude == other.latitude
            && longitude == other.longitude
            && pixelWidth == other.pixelWidth
            && pixelHeight == other.pixelHeight
            && isScreenshot == other.isScreenshot
            && burstIdentifier == other.burstIdentifier
            && isLive == other.isLive
    }
}

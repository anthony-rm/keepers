import Foundation

/// One asset, reduced to exactly what the engine consumes.
///
/// This is the Swift counterpart of `triphotos.reader.Asset`, with two
/// deliberate differences (plan.md, porting map):
///
/// - `isScreenshot` comes from PhotoKit's own `mediaSubtypes.photoScreenshot`
///   flag instead of the Python reader's UTI/filename heuristics — Apple's
///   classification is strictly better and filenames are not exposed on macOS
///   (evidence.md §1).
/// - There is no `fileSize`. PhotoKit exposes no byte count on macOS, and the
///   UX contract forbids showing one anyway. The plan model therefore carries
///   no `estimated_bytes`.
///
/// Every field except `localIdentifier` is optional-in-effect: PhotoKit yields
/// an asset with no capture date, no location, or zero dimensions, and the
/// engine must degrade rather than crash.
public struct AssetSnapshot: Hashable, Sendable, Codable {
    public var localIdentifier: String
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    /// 0 when PhotoKit reports no pixels (the Python reader's `None`).
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var isVideo: Bool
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
        isVideo: Bool = false,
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
        self.isVideo = isVideo
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasAdjustments = hasAdjustments
        self.isScreenshot = isScreenshot
        self.burstIdentifier = burstIdentifier
        self.isLive = isLive
    }

    // -- derived, mirroring Asset's properties ------------------------------

    public var isPhoto: Bool { !isVideo }

    public var hasGPS: Bool { latitude != nil && longitude != nil }

    /// Both dimensions known. The dimensions signal only compares these.
    public var hasDimensions: Bool { pixelWidth > 0 && pixelHeight > 0 }

    /// The engine's notion of "edited" (the plan's `delete_edited` rule).
    public var isEdited: Bool { hasAdjustments }
}

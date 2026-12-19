import Foundation

/// A cluster of assets that plausibly show the same thing.
///
/// The port of `triphotos.grouping.Group`. `groupKey` is the part that survives
/// a rescan (it hashes the earliest members' identity), while `groupId` is a
/// display-order artifact of one scan — the session fingerprint keys on
/// `groupKey` for exactly that reason.
public struct Group: Hashable, Sendable, Identifiable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable {
        case tight
        case loose
        /// Time-free screenshot duplicates (only when `clusterScreenshots` is
        /// on; the Python engine has no such pass, so the golden fixture has
        /// none of these).
        case screenshot
        /// Time-free look-alikes over all leftovers (only when
        /// `clusterLookalikes` is on) — re-imported copies, saved-from-web
        /// duplicates, re-exports of edits.
        case lookalike
    }

    public enum Confidence: String, Hashable, Sendable, CaseIterable, Codable {
        case high
        case medium
        case low
    }

    public var groupId: String
    /// Stable across rescans: derived from member identifiers, not from order.
    public var groupKey: String
    public var kind: Kind
    public var confidence: Confidence
    public var assetIdentifiers: [String]
    public var start: Date?
    public var end: Date?
    public var signals: GroupSignals

    public var id: String { groupId }
    public var size: Int { assetIdentifiers.count }

    public init(
        groupId: String,
        groupKey: String,
        kind: Kind,
        confidence: Confidence,
        assetIdentifiers: [String],
        start: Date?,
        end: Date?,
        signals: GroupSignals
    ) {
        self.groupId = groupId
        self.groupKey = groupKey
        self.kind = kind
        self.confidence = confidence
        self.assetIdentifiers = assetIdentifiers
        self.start = start
        self.end = end
        self.signals = signals
    }
}

/// The corroborating evidence behind one group. Optional fields are genuine
/// "unknown", never "false": no GPS on the assets is not evidence of distance.
public struct GroupSignals: Hashable, Sendable, Codable {
    public var timeSpanSeconds: Double
    public var maxGapSeconds: Double
    public var gpsClose: Bool?
    public var gpsMaxMeters: Double?
    public var sameDimensions: Bool?
    public var dimensionVariants: Int
    public var burstLinked: Bool
    /// `nil` when no pair could be compared (no prints, or no two photos).
    public var imagesSimilar: Bool?
    public var comparedPairs: Int

    public init(
        timeSpanSeconds: Double = 0,
        maxGapSeconds: Double = 0,
        gpsClose: Bool? = nil,
        gpsMaxMeters: Double? = nil,
        sameDimensions: Bool? = nil,
        dimensionVariants: Int = 0,
        burstLinked: Bool = false,
        imagesSimilar: Bool? = nil,
        comparedPairs: Int = 0
    ) {
        self.timeSpanSeconds = timeSpanSeconds
        self.maxGapSeconds = maxGapSeconds
        self.gpsClose = gpsClose
        self.gpsMaxMeters = gpsMaxMeters
        self.sameDimensions = sameDimensions
        self.dimensionVariants = dimensionVariants
        self.burstLinked = burstLinked
        self.imagesSimilar = imagesSimilar
        self.comparedPairs = comparedPairs
    }

    /// The strongest evidence available. Only these can lift a group above the
    /// time window's baseline tier (the Python engine's `_confidence`).
    public var hasStrongCorroboration: Bool {
        burstLinked || imagesSimilar == true
    }
}

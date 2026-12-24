import Foundation

/// Plain-words account of why Keepers put a set of photos in one group.
///
/// Everything here is already recorded on the group by the grouping engine;
/// the stream never renders it. The user opens the inspector when they want it.
public struct GroupExplanation: Equatable, Sendable {
    public var title: String
    public var confidenceLabel: String
    public var reasons: [String]
    public var protectedLabels: [String]

    public init(title: String, confidenceLabel: String, reasons: [String],
                protectedLabels: [String]) {
        self.title = title
        self.confidenceLabel = confidenceLabel
        self.reasons = reasons
        self.protectedLabels = protectedLabels
    }

    public var protectedSummary: String? {
        guard !protectedLabels.isEmpty else { return nil }
        return localized("Protected: %@", protectedLabels.joined(separator: ", "))
    }
}

public func explainGroup(
    _ group: Group,
    assetsByIdentifier: [String: AssetSnapshot]
) -> GroupExplanation {
    let title: String
    switch group.kind {
    case .tight, .loose: title = localized("Similar shots")
    case .screenshot: title = localized("Duplicate screenshots")
    case .lookalike: title = localized("Look-alikes")
    }

    let confidence: String
    switch group.confidence {
    case .high: confidence = localized("Strong match")
    case .medium: confidence = localized("Likely match")
    case .low: confidence = localized("Loose match")
    }

    let signals = group.signals
    var reasons: [String] = []
    if signals.burstLinked { reasons.append(localized("Burst")) }
    if signals.gpsClose == true { reasons.append(localized("Same place")) }
    if signals.sameDimensions == true { reasons.append(localized("Same dimensions")) }
    if signals.imagesSimilar == true { reasons.append(localized("Look alike")) }
    switch group.kind {
    case .tight, .loose:
        if reasons.isEmpty || signals.timeSpanSeconds > 0 {
            reasons.append(localized("Taken close together"))
        }
    case .screenshot:
        reasons.append(localized("Taken on different days"))
    case .lookalike:
        reasons.append(localized("Found across time"))
    }

    var hasFavorite = false
    var hasEdited = false
    var hasHidden = false
    var hasVideo = false
    for identifier in group.assetIdentifiers {
        guard let asset = assetsByIdentifier[identifier] else { continue }
        hasFavorite = hasFavorite || asset.isFavorite
        hasEdited = hasEdited || asset.isEdited
        hasHidden = hasHidden || asset.isHidden
        hasVideo = hasVideo || asset.isVideo
    }
    var protected: [String] = []
    if hasFavorite { protected.append(localized("Favorite")) }
    if hasEdited { protected.append(localized("Edited")) }
    if hasHidden { protected.append(localized("Hidden")) }
    if hasVideo { protected.append(localized("Video")) }

    return GroupExplanation(title: title, confidenceLabel: confidence,
                            reasons: reasons, protectedLabels: protected)
}

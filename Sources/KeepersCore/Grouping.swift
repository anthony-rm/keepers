import CryptoKit
import Foundation

/// User-tunable clustering parameters.
///
/// Similarity is measured as Vision feature prints (Float embedding distance,
/// `featurePrintMaxDistance`). A pair is "close" when its distance is under a
/// threshold, and the group counts as corroborated when the fraction of close
/// pairs clears `featurePrintPairRatio`.
///
/// The default threshold is deliberately loose so an uncalibrated build
/// over-groups rather than silently missing duplicates; the KeepersCalibrate
/// tool measures real print distances so thresholds can be set from data.
public struct GroupingSettings: Hashable, Sendable, Codable {
    public var tightSeconds: Double
    public var looseSeconds: Double
    public var gpsMaxMeters: Double
    public var featurePrintMaxDistance: Float
    public var featurePrintPairRatio: Double
    /// Longest total span a tight chain may reach. Gap-only chaining lets a
    /// continuous sequence grow without bound (a walk at one frame per 9 s is
    /// still "tight" at Normal), so a chain stops extending once the next
    /// photo would put it past this span. Same idea for the loose pass.
    public var tightMaxSpanSeconds: Double
    public var looseMaxSpanSeconds: Double
    /// Photos captured within this many seconds of each other get a slightly
    /// looser likeness bar (`rapidBurstLikenessMargin`): a real burst moves
    /// between frames, so its shots can drift apart in print space.
    public var rapidBurstSeconds: Double
    /// Added to `featurePrintMaxDistance` for a pair inside `rapidBurstSeconds`.
    public var rapidBurstLikenessMargin: Float
    /// A photo the comparer cannot measure (Live Photo, iCloud-only print
    /// unavailable) joins a group only when it is within this many seconds of
    /// every member it would join — or shares a burst identifier. Beyond it,
    /// time alone is not evidence enough to put it in a pile.
    public var unmeasuredAttachSeconds: Double
    /// Run the time-free screenshot pass (see `screenshotGroups`).
    ///
    /// Off by default. Turning it on can only add groups over leftovers,
    /// never change an existing time group: the pass runs over assets the
    /// time passes did not claim.
    public var clusterScreenshots: Bool

    /// Run the time-free look-alike pass over the leftovers (see
    /// `lookalikeClusters`).
    ///
    /// Same off-by-default rule as `clusterScreenshots`: it can only add
    /// groups over assets the time passes did not claim, and joins the
    /// session fingerprint when on.
    public var clusterLookalikes: Bool

    /// Print-distance threshold for the screenshot pass's clustering.
    ///
    /// Unset tracks `featurePrintMaxDistance`, which is what the pass applied
    /// before this knob existed — so every existing constructor path
    /// (presets, calibration) behaves exactly as before, and a sensitivity
    /// stop tunes the screenshot pass along with the time windows for free. Set it to diverge: week-apart captures of the same
    /// screen are a different population from same-shot bursts, with their
    /// own distance statistics.
    public var screenshotPrintDistance: Float {
        get { screenshotPrintDistanceOverride ?? featurePrintMaxDistance }
        set { screenshotPrintDistanceOverride = newValue }
    }
    private var screenshotPrintDistanceOverride: Float?

    /// True while the screenshot threshold tracks `featurePrintMaxDistance`.
    /// The session fingerprint encodes the threshold only when this is false
    /// — tracking sessions fingerprint exactly as before this field existed.
    var screenshotPrintTracksMain: Bool { screenshotPrintDistanceOverride == nil }

    /// Print-distance threshold for the look-alike pass's clustering.
    /// Unset tracks `featurePrintMaxDistance` — same pattern as the
    /// screenshot threshold: every existing path behaves byte-identically,
    /// and the first caller that tunes look-alikes separately picks the
    /// number (and joins the fingerprint by diverging).
    public var lookalikePrintDistance: Float {
        get { lookalikePrintDistanceOverride ?? featurePrintMaxDistance }
        set { lookalikePrintDistanceOverride = newValue }
    }
    private var lookalikePrintDistanceOverride: Float?

    var lookalikePrintTracksMain: Bool { lookalikePrintDistanceOverride == nil }

    public init(
        tightSeconds: Double = 10,
        looseSeconds: Double = 60,
        gpsMaxMeters: Double = 100,
        featurePrintMaxDistance: Float = 0.55,
        featurePrintPairRatio: Double = 0.5,
        tightMaxSpanSeconds: Double = 60,
        looseMaxSpanSeconds: Double = 180,
        rapidBurstSeconds: Double = 1.5,
        rapidBurstLikenessMargin: Float = 0.10,
        unmeasuredAttachSeconds: Double = 3.0,
        clusterScreenshots: Bool = false,
        screenshotPrintDistance: Float? = nil,
        clusterLookalikes: Bool = false,
        lookalikePrintDistance: Float? = nil
    ) {
        self.tightSeconds = tightSeconds
        self.looseSeconds = looseSeconds
        self.gpsMaxMeters = gpsMaxMeters
        self.featurePrintMaxDistance = featurePrintMaxDistance
        self.featurePrintPairRatio = featurePrintPairRatio
        self.tightMaxSpanSeconds = tightMaxSpanSeconds
        self.looseMaxSpanSeconds = looseMaxSpanSeconds
        self.rapidBurstSeconds = rapidBurstSeconds
        self.rapidBurstLikenessMargin = rapidBurstLikenessMargin
        self.unmeasuredAttachSeconds = unmeasuredAttachSeconds
        self.clusterScreenshots = clusterScreenshots
        self.screenshotPrintDistanceOverride = screenshotPrintDistance
        self.clusterLookalikes = clusterLookalikes
        self.lookalikePrintDistanceOverride = lookalikePrintDistance
    }

    private enum CodingKeys: String, CodingKey {
        case tightSeconds, looseSeconds, gpsMaxMeters, featurePrintMaxDistance
        case featurePrintPairRatio, tightMaxSpanSeconds, looseMaxSpanSeconds
        case rapidBurstSeconds, rapidBurstLikenessMargin, unmeasuredAttachSeconds
        case clusterScreenshots, screenshotPrintDistanceOverride
        case clusterLookalikes, lookalikePrintDistanceOverride
    }

    /// Decode with defaults for fields added after a cache/settings value was
    /// written: an older GroupingCache.json or grouped result must still read,
    /// with today's span caps and content rules filled in.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = GroupingSettings()
        self.init(
            tightSeconds: try container.decodeIfPresent(Double.self, forKey: .tightSeconds)
                ?? defaults.tightSeconds,
            looseSeconds: try container.decodeIfPresent(Double.self, forKey: .looseSeconds)
                ?? defaults.looseSeconds,
            gpsMaxMeters: try container.decodeIfPresent(Double.self, forKey: .gpsMaxMeters)
                ?? defaults.gpsMaxMeters,
            featurePrintMaxDistance: try container.decodeIfPresent(Float.self, forKey: .featurePrintMaxDistance)
                ?? defaults.featurePrintMaxDistance,
            featurePrintPairRatio: try container.decodeIfPresent(Double.self, forKey: .featurePrintPairRatio)
                ?? defaults.featurePrintPairRatio,
            tightMaxSpanSeconds: try container.decodeIfPresent(Double.self, forKey: .tightMaxSpanSeconds)
                ?? defaults.tightMaxSpanSeconds,
            looseMaxSpanSeconds: try container.decodeIfPresent(Double.self, forKey: .looseMaxSpanSeconds)
                ?? defaults.looseMaxSpanSeconds,
            rapidBurstSeconds: try container.decodeIfPresent(Double.self, forKey: .rapidBurstSeconds)
                ?? defaults.rapidBurstSeconds,
            rapidBurstLikenessMargin: try container.decodeIfPresent(Float.self, forKey: .rapidBurstLikenessMargin)
                ?? defaults.rapidBurstLikenessMargin,
            unmeasuredAttachSeconds: try container.decodeIfPresent(Double.self, forKey: .unmeasuredAttachSeconds)
                ?? defaults.unmeasuredAttachSeconds,
            clusterScreenshots: try container.decodeIfPresent(Bool.self, forKey: .clusterScreenshots)
                ?? defaults.clusterScreenshots,
            screenshotPrintDistance: try container.decodeIfPresent(Float.self, forKey: .screenshotPrintDistanceOverride),
            clusterLookalikes: try container.decodeIfPresent(Bool.self, forKey: .clusterLookalikes)
                ?? defaults.clusterLookalikes,
            lookalikePrintDistance: try container.decodeIfPresent(Float.self, forKey: .lookalikePrintDistanceOverride)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tightSeconds, forKey: .tightSeconds)
        try container.encode(looseSeconds, forKey: .looseSeconds)
        try container.encode(gpsMaxMeters, forKey: .gpsMaxMeters)
        try container.encode(featurePrintMaxDistance, forKey: .featurePrintMaxDistance)
        try container.encode(featurePrintPairRatio, forKey: .featurePrintPairRatio)
        try container.encode(tightMaxSpanSeconds, forKey: .tightMaxSpanSeconds)
        try container.encode(looseMaxSpanSeconds, forKey: .looseMaxSpanSeconds)
        try container.encode(rapidBurstSeconds, forKey: .rapidBurstSeconds)
        try container.encode(rapidBurstLikenessMargin, forKey: .rapidBurstLikenessMargin)
        try container.encode(unmeasuredAttachSeconds, forKey: .unmeasuredAttachSeconds)
        try container.encode(clusterScreenshots, forKey: .clusterScreenshots)
        try container.encodeIfPresent(screenshotPrintDistanceOverride, forKey: .screenshotPrintDistanceOverride)
        try container.encode(clusterLookalikes, forKey: .clusterLookalikes)
        try container.encodeIfPresent(lookalikePrintDistanceOverride, forKey: .lookalikePrintDistanceOverride)
    }

    /// Throws-free validation: the three named sensitivities are the only way
    /// the app sets these, so a rejected value can only come from restored
    /// state.
    public var validationError: String? {
        if looseSeconds < tightSeconds { return "loose window must be >= tight window" }
        if tightSeconds < 0 { return "windows must be non-negative" }
        return nil
    }

    public var isValid: Bool { validationError == nil }
}

/// Power-user overrides applied on top of the chosen sensitivity preset.
///
/// Every field is `nil` by default, meaning "follow the preset". The
/// Parameters sheet exposes each one behind an explicit enable toggle, so
/// average users never see a number and power users can still fine-tune.
public struct GroupingOverrides: Hashable, Sendable, Codable {
    /// Custom Vision print distance (lower = stricter likeness).
    public var likenessDistance: Float?
    /// Multiplier applied to the preset's time windows and span caps.
    public var timeReach: Double?
    /// Extra likeness slack for frames inside the rapid-burst window.
    public var burstSlack: Float?

    public init(likenessDistance: Float? = nil,
                timeReach: Double? = nil,
                burstSlack: Float? = nil) {
        self.likenessDistance = likenessDistance
        self.timeReach = timeReach
        self.burstSlack = burstSlack
    }

    public var isEmpty: Bool {
        likenessDistance == nil && timeReach == nil && burstSlack == nil
    }

    /// Apply the enabled overrides to a preset's settings. Values are
    /// clamped defensively so a restored preference can never make grouping
    /// nonsensical; the UI offers narrower ranges (0.30–0.85, 0.5×–2×, 0–0.25).
    public func applying(to base: GroupingSettings) -> GroupingSettings {
        var settings = base
        if let likenessDistance {
            settings.featurePrintMaxDistance = min(max(likenessDistance, 0.10), 1.20)
        }
        if let timeReach {
            let reach = min(max(timeReach, 0.25), 4.0)
            settings.tightSeconds *= reach
            settings.looseSeconds *= reach
            settings.tightMaxSpanSeconds *= reach
            settings.looseMaxSpanSeconds *= reach
        }
        if let burstSlack {
            settings.rapidBurstLikenessMargin = min(max(burstSlack, 0), 0.5)
        }
        return settings
    }
}

/// The similarity seam: distance between two identifiers' feature prints.
///
/// Implemented in `KeepersPhotoKit` over Vision. `Grouping` calls it
/// only for pairs of photos inside a candidate cluster, and treats `nil`
/// (no print available) as "this pair cannot be compared" rather than as
/// "different" — an iCloud-optimized asset with no local pixels must not
/// *reduce* a group's confidence.
///
/// Coarse progress of a comparer batch: how many photos still need a print
/// measurement out of the batch total. Counts stay in the engine — the UI only
/// renders the flow's words and estimated time.
public struct ComparerProgress: Equatable, Sendable {
    public var completed: Int
    public var total: Int

    public init(completed: Int, total: Int) {
        self.completed = completed
        self.total = total
    }
}

/// The similarity seam: distance between two identifiers' feature prints.
public protocol ImageComparer: Sendable {
    func distance(between first: String, and second: String) -> Float?
    /// Whether this comparer can measure anything at all. The no-op comparer
    /// says false so a staged scan does not schedule a similarity refine pass
    /// that can never split a group.
    var canCompare: Bool { get }
    /// Optional batch hook: derive whatever the comparer needs for these
    /// identifiers before `distance` is called one pair at a time. The
    /// grouping pass calls it once per pass with every still photo in
    /// scope; real comparers warm a persistent cache here. Default is a
    /// no-op, so test stubs need not implement it.
    func prefetch(_ identifiers: [String])
    /// Cancellable form of `prefetch`: the grouping pass hands the scan's
    /// cancellation flag so a long derivation stops between photos instead of
    /// running to the end after the user pressed Stop. Defaults to the
    /// uninterruptible call.
    func prefetch(_ identifiers: [String], isCancelled: @Sendable () -> Bool)
    /// Tell the comparer which library snapshot it is measuring (the
    /// persistent change token). A comparer with a disk cache keys its
    /// saved prints on this token and drops them when the library changed,
    /// so edited photos never keep stale measurements. Default is a no-op.
    func prepareForLibrary(changeToken: String?)
    /// Optional progress hook for `prefetch`: called with coarse batch
    /// progress so the flow can show what is happening and estimate the
    /// remaining time. Called off the main thread; nil clears it. Default
    /// is a no-op.
    func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?)
}

public extension ImageComparer {
    var canCompare: Bool { true }
    func prefetch(_ identifiers: [String]) {}
    func prefetch(_ identifiers: [String], isCancelled: @Sendable () -> Bool) {
        guard !isCancelled() else { return }
        prefetch(identifiers)
    }
    func prepareForLibrary(changeToken: String?) {}
    func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?) {}
}

/// No-op comparer: no similarity signal at all. Groups then reach only the
/// confidence their time/burst evidence supports.
public struct NoImageComparer: ImageComparer {
    public init() {}
    public func distance(between first: String, and second: String) -> Float? { nil }
    public var canCompare: Bool { false }
}

/// Cheap pair prefilter for large time-free passes.
///
/// All-pairs Vision prints over a whole leftover population is O(n²) print
/// derivations — hours at library scale. A prefilter cuts the pair list to
/// plausible candidates first; the comparer then measures only those.
public protocol PairPrefilter: Sendable {
    /// The plausible candidate pairs, as index pairs into `identifiers`.
    /// Every returned pair will be measured by the comparer; pairs not
    /// returned are never measured.
    func candidatePairs(for identifiers: [String]) -> [(Int, Int)]
    /// Same, with a cancellation check for long prefilters (the look-alike
    /// pass hashes every leftover photo). Defaults to the uninterruptible call.
    func candidatePairs(for identifiers: [String],
                        isCancelled: @Sendable () -> Bool) -> [(Int, Int)]
    /// Tell the prefilter which library snapshot it is hashing for, so its
    /// persistent hash cache can be trusted or stamp-validated like the
    /// comparer's prints. Default is a no-op.
    func prepareForLibrary(changeToken: String?)
    /// Optional progress hook while a prefilter derives missing hashes, using
    /// the same batch shape as `ImageComparer.setProgressHandler`. Default is
    /// a no-op.
    func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?)
}

public extension PairPrefilter {
    func candidatePairs(for identifiers: [String],
                        isCancelled: @Sendable () -> Bool) -> [(Int, Int)] {
        candidatePairs(for: identifiers)
    }
    func prepareForLibrary(changeToken: String?) {}
    func setProgressHandler(_ handler: (@Sendable (ComparerProgress) -> Void)?) {}
}

/// Pass-everything prefilter: the "no prefilter" default.
public struct AllPairsPrefilter: PairPrefilter {
    public init() {}
    public func candidatePairs(for identifiers: [String]) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        guard identifiers.count >= 2 else { return pairs }
        for i in 0..<(identifiers.count - 1) {
            for j in (i + 1)..<identifiers.count {
                pairs.append((i, j))
            }
        }
        return pairs
    }
}

public struct GroupingResult: Sendable, Codable {
    public var groups: [Group]
    public var ungroupedIdentifiers: [String]
    public var undatedIdentifiers: [String]
    public var settings: GroupingSettings

    public init(
        groups: [Group] = [],
        ungroupedIdentifiers: [String] = [],
        undatedIdentifiers: [String] = [],
        settings: GroupingSettings = GroupingSettings()
    ) {
        self.groups = groups
        self.ungroupedIdentifiers = ungroupedIdentifiers
        self.undatedIdentifiers = undatedIdentifiers
        self.settings = settings
    }

    public var groupedAssetCount: Int { groups.reduce(0) { $0 + $1.size } }

    public func group(for identifier: String) -> Group? {
        groups.first { $0.assetIdentifiers.contains(identifier) }
    }
}

// MARK: - Geometry

public enum Geo {
    static let earthRadiusMeters = 6_371_000.0

    /// Great-circle distance in meters.
    public static func haversineMeters(
        lat1: Double, lon1: Double, lat2: Double, lon2: Double
    ) -> Double {
        let p1 = lat1 * .pi / 180
        let p2 = lat2 * .pi / 180
        let dp = p2 - p1
        let dl = (lon2 - lon1) * .pi / 180
        let a = pow(sin(dp / 2), 2) + cos(p1) * cos(p2) * pow(sin(dl / 2), 2)
        return 2 * earthRadiusMeters * asin(min(1.0, sqrt(a)))
    }
}

// MARK: - Grouping

/// Cluster assets into near-duplicate candidate groups.
///
/// Two stages:
///
/// 1. **Time candidates** (`groupAssetsTimePasses`): tight then loose chains —
///    consecutive gaps within the window, capped by the span limits. This is
///    the fast, unmeasured first paint.
/// 2. **Content resolution and opt-in passes** (`groupAssetsAddTimeFreePasses`):
///    inside each time candidate, likeness decides who stays together when the
///    comparer can measure (a photo joins only if it resembles *every* member
///    of the group at `featurePrintMaxDistance`, with burst slack inside
///    `rapidBurstSeconds`, unconditional equality for shared burst ids, and
///    unmeasured photos attaching only within `unmeasuredAttachSeconds`); then
///    the opt-in screenshot / look-alike passes cluster leftovers across time.
///
/// With `NoImageComparer` (`canCompare == false`) the time candidates stand
/// as the result — the pure time-only grouping used for calibration and
/// fixtures.
///
/// `measureSimilarity: false` skips the comparer while forming the time
/// candidates (their `imagesSimilar` stays nil); the content pass still
/// measures the pairs membership needs.
///
/// Output is deterministic: input is sorted by (capture time, identifier)
/// before clustering, and no signal depends on dictionary iteration order.
public func groupAssets(
    _ assets: [AssetSnapshot],
    settings: GroupingSettings = GroupingSettings(),
    comparer: ImageComparer = NoImageComparer(),
    prefilter: PairPrefilter? = nil,
    measureSimilarity: Bool = true,
    isCancelled: @Sendable () -> Bool = { false }
) -> GroupingResult {
    if isCancelled() { return GroupingResult(settings: settings) }
    let time = groupAssetsTimePasses(
        assets, settings: settings, comparer: comparer,
        measureSimilarity: measureSimilarity, isCancelled: isCancelled
    )
    if isCancelled() { return GroupingResult(settings: settings) }
    return groupAssetsAddTimeFreePasses(
        time, assets: assets, settings: settings, comparer: comparer,
        prefilter: prefilter, isCancelled: isCancelled
    )
}

/// The fast first stage of `groupAssets`: enumerate and chain by time only.
/// Runs in well under a second even on a 13k library. Its groups are the
/// *candidate* queue — the content pass inside `groupAssetsAddTimeFreePasses`
/// only ever splits them (or drops singletons), so the first paint shows real
/// photos fast and the final membership settles in the background.
/// Calling `groupAssetsAddTimeFreePasses` on the returned result reproduces
/// `groupAssets` (pinned by StagedGroupingTests).
public func groupAssetsTimePasses(
    _ assets: [AssetSnapshot],
    settings: GroupingSettings = GroupingSettings(),
    comparer: ImageComparer = NoImageComparer(),
    measureSimilarity: Bool = true,
    isCancelled: @Sendable () -> Bool = { false }
) -> GroupingResult {
    if isCancelled() { return GroupingResult(settings: settings) }
    let items = assets.filter { $0.creationDate != nil }
        .sorted { lhs, rhs in
            let l = lhs.creationDate!, r = rhs.creationDate!
            if l != r { return l < r }
            return lhs.localIdentifier < rhs.localIdentifier
        }
    let undated = assets.filter { $0.creationDate == nil }
        .map(\.localIdentifier).sorted()

    let tightClusters = clusters(items, windowSeconds: settings.tightSeconds,
                                 maxSpanSeconds: settings.tightMaxSpanSeconds)
        .filter { $0.count >= 2 }
    if isCancelled() { return GroupingResult(settings: settings) }
    let inTight = Set(tightClusters.flatMap { $0.map(\.localIdentifier) })

    let leftovers = items.filter { !inTight.contains($0.localIdentifier) }
    let looseClusters = clusters(leftovers, windowSeconds: settings.looseSeconds,
                                 maxSpanSeconds: settings.looseMaxSpanSeconds)
        .filter { $0.count >= 2 }
    if isCancelled() { return GroupingResult(settings: settings) }

    var groups: [Group] = []
    // Time-clustered groups consult the comparer only for the similarity
    // signal; with measurement off they get a nil-returning one, which
    // signalReport already reads as "this pair cannot be compared".
    let signalComparer = measureSimilarity ? comparer : NoImageComparer()
    for cluster in tightClusters {
        if isCancelled() { return GroupingResult(settings: settings) }
        groups.append(makeGroup(index: groups.count + 1, kind: .tight, members: cluster,
                                settings: settings, comparer: signalComparer))
    }
    for cluster in looseClusters {
        if isCancelled() { return GroupingResult(settings: settings) }
        groups.append(makeGroup(index: groups.count + 1, kind: .loose, members: cluster,
                                settings: settings, comparer: signalComparer))
    }
    // Chronological order; groupId breaks ties so the order is total.
    groups.sort { lhs, rhs in
        let l = lhs.start ?? .distantPast, r = rhs.start ?? .distantPast
        return l == r ? lhs.groupId < rhs.groupId : l < r
    }
    let grouped = Set(groups.flatMap { $0.assetIdentifiers })
    return GroupingResult(
        groups: groups,
        ungroupedIdentifiers: items.filter { !grouped.contains($0.localIdentifier) }
            .map(\.localIdentifier).sorted(),
        undatedIdentifiers: undated,
        settings: settings
    )
}

/// The finishing passes on top of a completed `groupAssetsTimePasses` result:
/// first the content pass resolves each time candidate (likeness — not the
/// clock — decides who stays together; see
/// `groupAssetsResolveTimeGroupsByContent`), then the opt-in screenshot and
/// look-alike clustering runs over leftovers. Returned groups carry the same
/// ids a one-shot `groupAssets` run assigns, so the two compositions are
/// identical.
///
/// Live Photos are one decision unit in the time passes, but hashing the still
/// would double-measure a Live Photo the hashing passes deliberately skip.
public func groupAssetsAddTimeFreePasses(
    _ timeResult: GroupingResult,
    assets: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer = NoImageComparer(),
    prefilter: PairPrefilter? = nil,
    isCancelled: @Sendable () -> Bool = { false }
) -> GroupingResult {
    if isCancelled() { return GroupingResult(settings: settings) }
    let resolvedTime = groupAssetsResolveTimeGroupsByContent(
        timeResult, assets: assets, settings: settings,
        comparer: comparer, isCancelled: isCancelled)
    if isCancelled() { return GroupingResult(settings: settings) }
    let items = assets.filter { $0.creationDate != nil }
        .sorted { lhs, rhs in
            let l = lhs.creationDate!, r = rhs.creationDate!
            if l != r { return l < r }
            return lhs.localIdentifier < rhs.localIdentifier
        }
    let undated = assets.filter { $0.creationDate == nil }
        .map(\.localIdentifier).sorted()

    var groups = resolvedTime.groups
    let inTime = Set(groups.flatMap { $0.assetIdentifiers })

    // Screenshots are the one class the time anchor genuinely cannot see: the
    // same screen captured weeks apart is a true duplicate the time windows
    // will never join. The pass runs on leftovers only, so it can add groups
    // but never change one the time engine already made.
    var claimed = inTime
    if settings.clusterScreenshots {
        let screenshotLeftovers = items.filter {
            $0.isScreenshot && !$0.isLive && !inTime.contains($0.localIdentifier)
        }
        for cluster in screenshotClusters(screenshotLeftovers, settings: settings,
                                          comparer: comparer, isCancelled: isCancelled) {
            if isCancelled() { return GroupingResult(settings: settings) }
            groups.append(makeGroup(index: groups.count + 1, kind: .screenshot, members: cluster,
                                    settings: settings, comparer: comparer))
        }
        claimed.formUnion(screenshotLeftovers.map(\.localIdentifier))
    }

    // The look-alike pass: the same time-free matching for everything the
    // time engine and (when on) the screenshot pass did not already claim —
    // re-imported copies, saved-from-web duplicates, re-exports of edits.
    // Re-composed screens are hash-resistant, which is exactly why the
    // screenshot pass keeps its all-pairs Vision shape while this pass runs
    // behind the cheap prefilter that makes whole-library scale affordable.
    if settings.clusterLookalikes {
        let lookalikeLeftovers = items.filter {
            !$0.isLive && !claimed.contains($0.localIdentifier)
        }
        for cluster in lookalikeClusters(lookalikeLeftovers, settings: settings,
                                         comparer: comparer, prefilter: prefilter,
                                         isCancelled: isCancelled) {
            if isCancelled() { return GroupingResult(settings: settings) }
            groups.append(makeGroup(index: groups.count + 1, kind: .lookalike, members: cluster,
                                    settings: settings, comparer: comparer))
        }
    }
    if isCancelled() { return GroupingResult(settings: settings) }

    // Chronological order; groupId breaks ties so the order is total.
    groups.sort { lhs, rhs in
        let l = lhs.start ?? .distantPast, r = rhs.start ?? .distantPast
        return l == r ? lhs.groupId < rhs.groupId : l < r
    }

    // Screenshot/lookalike members are grouped too — the leftover list is
    // "never in any group", not "missed by the time engine".
    let groupedIdentifiers = Set(groups.flatMap { $0.assetIdentifiers })
    let ungrouped = items
        .filter { !groupedIdentifiers.contains($0.localIdentifier) }
        .map(\.localIdentifier).sorted()

    return GroupingResult(
        groups: groups,
        ungroupedIdentifiers: ungrouped,
        undatedIdentifiers: undated,
        settings: settings
    )
}

/// Chain items whose consecutive gaps are within `windowSeconds`, stopping a
/// chain once adding the next item would push its total span past
/// `maxSpanSeconds`. The span cap is what bounds drift: gap-only chaining
/// lets a continuous sequence (a walk, a market) become one endless group as
/// long as each step is close enough.
private func clusters(_ items: [AssetSnapshot], windowSeconds: Double,
                      maxSpanSeconds: Double) -> [[AssetSnapshot]] {
    var result: [[AssetSnapshot]] = []
    var current: [AssetSnapshot] = []
    for asset in items {
        if let first = current.first, let last = current.last {
            let date = asset.creationDate!
            let gap = date.timeIntervalSince(last.creationDate!)
            let span = date.timeIntervalSince(first.creationDate!)
            if gap <= windowSeconds && span <= maxSpanSeconds {
                current.append(asset)
                continue
            }
            result.append(current)
            current = []
        }
        current.append(asset)
    }
    if !current.isEmpty { result.append(current) }
    return result
}

/// Resolve the time candidates by content: inside each tight or loose time
/// cluster, only photos that actually look alike stay together.
///
/// The clock still decides *where* to look — no photo is ever compared with a
/// photo outside its time window — but likeness now decides membership:
///
///  - Two measurable still photos (not Live Photos, print available) belong
///    together when their print distance is at or below
///    `featurePrintMaxDistance` — the same number the Strict↔Loose slider
///    sets, so the slider controls how alike photos must look. A pair within
///    `rapidBurstSeconds` gets `rapidBurstLikenessMargin` of slack so a real
///    burst survives its own frame-to-frame drift; a shared burst identifier
///    is one decision unit and always stays together.
///  - A photo with no usable measurement (Live Photo, iCloud-only print)
///    joins a group only when it is within `unmeasuredAttachSeconds` of every
///    member it joins — or shares a burst identifier. Time alone is not
///    evidence enough to pile it with something it might not resemble.
///
/// Assignment is greedy in time order and requires the new photo to fit
/// *every* member of a candidate group (complete linkage, not union-find):
/// A can resemble B and B resemble C without A and C ever sharing a group,
/// so a moderate match cannot bridge two unrelated subjects together. The
/// first group it fits wins; otherwise it starts its own, and groups left
/// with one member are not groups (the photos return to leftovers).
///
/// Deterministic: member order is time order (the time pass's), groups are
/// numbered chronologically exactly like the time pass, and a library whose
/// comparer cannot measure (`canCompare == false`) keeps the time candidates
/// untouched — the unmeasured, time-only queue is the best available there.
public func groupAssetsResolveTimeGroupsByContent(
    _ timeResult: GroupingResult,
    assets: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer,
    isCancelled: @Sendable () -> Bool = { false }
) -> GroupingResult {
    if isCancelled() { return GroupingResult(settings: settings) }
    guard comparer.canCompare else { return timeResult }

    let assetsById = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })

    // Warm the comparer for every measurable still in the candidates in one
    // batch: print derivation waits mostly on PhotoKit image delivery, and
    // doing it pair-by-pair inside the clustering loops leaves the cores idle.
    var seenForPrefetch = Set<String>()
    var prefetchIds: [String] = []
    for group in timeResult.groups where group.kind == .tight || group.kind == .loose {
        for identifier in group.assetIdentifiers {
            guard let asset = assetsById[identifier], !asset.isLive,
                  seenForPrefetch.insert(identifier).inserted else { continue }
            prefetchIds.append(identifier)
        }
    }
    if !prefetchIds.isEmpty {
        comparer.prefetch(prefetchIds.sorted(), isCancelled: isCancelled)
        if isCancelled() { return GroupingResult(settings: settings) }
    }

    struct Piece {
        let kind: Group.Kind
        let members: [AssetSnapshot]
        let unchangedGroup: Group?
    }

    var pieces: [Piece] = []
    for group in timeResult.groups {
        if isCancelled() { return GroupingResult(settings: settings) }
        guard group.kind == .tight || group.kind == .loose else {
            pieces.append(Piece(kind: group.kind, members: [], unchangedGroup: group))
            continue
        }
        let members = group.assetIdentifiers.compactMap { assetsById[$0] }
        guard members.count >= 2 else {
            pieces.append(Piece(kind: group.kind, members: members, unchangedGroup: group))
            continue
        }
        for component in contentGroups(members, settings: settings,
                                       comparer: comparer, isCancelled: isCancelled) {
            if isCancelled() { return GroupingResult(settings: settings) }
            pieces.append(Piece(kind: group.kind, members: component,
                                unchangedGroup: nil))
        }
    }

    // Chronological renumbering; input order breaks ties so members of one
    // time cluster keep their order.
    let ordered = pieces.enumerated().sorted { lhs, rhs in
        let l = lhs.element.members.first?.creationDate
            ?? lhs.element.unchangedGroup?.start ?? .distantPast
        let r = rhs.element.members.first?.creationDate
            ?? rhs.element.unchangedGroup?.start ?? .distantPast
        if l != r { return l < r }
        return lhs.offset < rhs.offset
    }.map(\.element)

    var newGroups: [Group] = []
    for piece in ordered {
        let index = newGroups.count + 1
        if let existing = piece.unchangedGroup {
            var renumbered = existing
            renumbered.groupId = String(format: "g%05d", index)
            newGroups.append(renumbered)
        } else {
            newGroups.append(makeGroup(index: index, kind: piece.kind,
                                       members: piece.members, settings: settings,
                                       comparer: comparer))
        }
    }

    let items = assets.filter { $0.creationDate != nil }
        .sorted { lhs, rhs in
            let l = lhs.creationDate!, r = rhs.creationDate!
            if l != r { return l < r }
            return lhs.localIdentifier < rhs.localIdentifier
        }
    let grouped = Set(newGroups.flatMap(\.assetIdentifiers))
    let ungrouped = items.filter { !grouped.contains($0.localIdentifier) }
        .map(\.localIdentifier).sorted()

    return GroupingResult(
        groups: newGroups,
        ungroupedIdentifiers: ungrouped,
        undatedIdentifiers: timeResult.undatedIdentifiers,
        settings: settings
    )
}

/// Greedy complete-linkage inside one time cluster: a member joins the first
/// existing group it matches on every pair; otherwise it seeds a new group.
/// Singleton groups are discarded by the caller (they stay leftovers).
private func contentGroups(
    _ members: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer,
    isCancelled: @Sendable () -> Bool
) -> [[AssetSnapshot]] {
    var groups: [[AssetSnapshot]] = []
    for member in members {
        if isCancelled() { return [] }
        var joined = false
        for index in groups.indices {
            var fits = true
            for existing in groups[index] {
                if !pairLinks(member, existing, settings: settings, comparer: comparer) {
                    fits = false
                    break
                }
            }
            if fits {
                groups[index].append(member)
                joined = true
                break
            }
        }
        if !joined { groups.append([member]) }
    }
    return groups.filter { $0.count >= 2 }
}

/// Would these two members sit in the same group?
///
/// A shared burst identifier is unconditional (one burst, one decision unit).
/// Otherwise a pair of measurable still photos links when its print distance
/// clears the slider's threshold — with `rapidBurstLikenessMargin` of slack
/// inside `rapidBurstSeconds`. A pair the comparer cannot measure (Live Photo,
/// missing print) links only when the two captures are within
/// `unmeasuredAttachSeconds`: time alone stops being evidence quickly.
private func pairLinks(_ a: AssetSnapshot, _ b: AssetSnapshot,
                       settings: GroupingSettings,
                       comparer: ImageComparer) -> Bool {
    if let burst = a.burstIdentifier, burst == b.burstIdentifier {
        return true
    }
    let gap = abs(a.creationDate!.timeIntervalSince(b.creationDate!))
    if !a.isLive, !b.isLive,
       let distance = comparer.distance(between: a.localIdentifier, and: b.localIdentifier) {
        let slack = gap <= settings.rapidBurstSeconds ? settings.rapidBurstLikenessMargin : 0
        return distance <= settings.featurePrintMaxDistance + slack
    }
    return gap <= settings.unmeasuredAttachSeconds
}

/// Time-free clustering for screenshots: union-find over "print says duplicate"
/// pairs. A pair joins when the comparer measures it close — the whole point
/// is that capture time says nothing here, so time is not an input.
///
/// The pair set is deliberately small: comparing every pair of every screenshot
/// is O(n²) prints, but the comparer memoizes and print derivation is the same
/// work the review thumbnails already pay. A library with thousands of
/// screenshots pays it once, in the background, like any other scan.
private func screenshotClusters(
    _ items: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer,
    isCancelled: @Sendable () -> Bool
) -> [[AssetSnapshot]] {
    clusterByMeasuredPairs(
        items, maxDistance: settings.screenshotPrintDistance,
        comparer: comparer, prefilter: AllPairsPrefilter(), isCancelled: isCancelled)
}

/// The look-alike pass: the screenshot pass generalized to every leftover
/// photo. Same union-find shape, but whole-library scale demands the cheap
/// prefilter (nil = every pair, which keeps small fixtures and tests honest)
/// and its own threshold — the populations differ from screenshots.
private func lookalikeClusters(
    _ items: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer,
    prefilter: PairPrefilter?,
    isCancelled: @Sendable () -> Bool
) -> [[AssetSnapshot]] {
    clusterByMeasuredPairs(
        items, maxDistance: settings.lookalikePrintDistance,
        comparer: comparer, prefilter: prefilter ?? AllPairsPrefilter(),
        isCancelled: isCancelled)
}

/// Union-find over measured pairs. Shared by both time-free passes.
private func clusterByMeasuredPairs(
    _ items: [AssetSnapshot],
    maxDistance: Float,
    comparer: ImageComparer,
    prefilter: PairPrefilter,
    isCancelled: @Sendable () -> Bool
) -> [[AssetSnapshot]] {
    guard items.count >= 2, !isCancelled() else { return [] }

    var parent = Array(items.indices)
    func find(_ i: Int) -> Int {
        var i = i
        while parent[i] != i {
            parent[i] = parent[parent[i]]
            i = parent[i]
        }
        return i
    }
    func union(_ a: Int, _ b: Int) {
        let ra = find(a), rb = find(b)
        if ra != rb { parent[rb] = ra }
    }

    let identifiers = items.map(\.localIdentifier)
    if isCancelled() { return [] }
    let pairs = prefilter.candidatePairs(for: identifiers, isCancelled: isCancelled)
    if isCancelled() { return [] }
    // Warm the comparer with only the photos the prefilter actually pairs:
    // for the screenshot pass that is every member (all pairs), for the
    // look-alike pass it is the prefiltered subset, not the whole leftovers.
    // A comparer with a persistent cache stamps and keeps these vectors too.
    if !pairs.isEmpty {
        var involved = Set<Int>()
        for (i, j) in pairs {
            involved.insert(i)
            involved.insert(j)
        }
        comparer.prefetch(involved.map { identifiers[$0] }.sorted(),
                          isCancelled: isCancelled)
        if isCancelled() { return [] }
    }
    var step = 0
    for (i, j) in pairs {
        step += 1
        if step & 63 == 0, isCancelled() { return [] }
        if let d = comparer.distance(between: identifiers[i],
                                     and: identifiers[j]),
           d <= maxDistance {
            union(i, j)
        }
    }

    var byRoot: [Int: [AssetSnapshot]] = [:]
    for i in items.indices {
        byRoot[find(i), default: []].append(items[i])
    }
    // Dictionary iteration order is seeded per process; group ids are assigned
    // by reading these clusters in order. Sorting by each cluster's earliest
    // member (items are already time/identifier sorted) keeps both the
    // one-shot and staged runs deterministic and id-identical.
    return byRoot.values
        .filter { $0.count >= 2 }
        .sorted { lhs, rhs in
            let l = lhs.first?.localIdentifier ?? "", r = rhs.first?.localIdentifier ?? ""
            let lt = lhs.first?.creationDate ?? .distantPast
            let rt = rhs.first?.creationDate ?? .distantPast
            return lt == rt ? l < r : lt < rt
        }
}


private func makeGroup(
    index: Int,
    kind: Group.Kind,
    members: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer
) -> Group {
    let signals = signalReport(members, settings: settings, comparer: comparer)
    return Group(
        groupId: String(format: "g%05d", index),
        groupKey: groupKey(for: members),
        kind: kind,
        confidence: confidence(kind: kind, signals: signals),
        assetIdentifiers: members.map(\.localIdentifier),
        start: members.first?.creationDate,
        end: members.last?.creationDate,
        signals: signals
    )
}

/// 12 hex chars of a SHA-1 over each member's identity and capture time.
///
/// Stable across rescans for identical membership — the session fingerprint
/// relies on that, and so does "which groups did I already review". The key
/// material is `<identifier>:<timestamp>` per member, joined with `|`.
private func groupKey(for members: [AssetSnapshot]) -> String {
    let material = members
        .map { "\($0.localIdentifier):\(groupKeyTimestamp($0.creationDate))" }
        .joined(separator: "|")
    let digest = Insecure.SHA1.hash(data: Data(material.utf8))
    return String(digest.map { String(format: "%02x", $0) }.joined().prefix(12))
}

/// Deterministic UTC timestamp for group-key material: `2024-07-14 15:00:00+00:00`.
///
/// Fractional seconds are rendered as microseconds when present: truncating
/// them would make two assets half a second apart hash to the same key
/// material.
private func groupKeyTimestamp(_ date: Date?) -> String {
    guard let date else { return "None" }
    let wholeSeconds = date.timeIntervalSince1970.rounded(.down)
    let fraction = date.timeIntervalSince1970 - wholeSeconds
    let whole = Date(timeIntervalSince1970: wholeSeconds)

    // DateFormatter construction costs ~100 µs; grouping calls this once per
    // member of every group (~10k times on a large library), so the formatter
    // is cached — without this the pure engine blows its time budget on
    // formatter setup alone.
    let formatter = GroupKeyTimestamp.formatter
    var text = formatter.string(from: whole)
    if fraction > 0.0000005 {
        let micros = Int((fraction * 1_000_000).rounded())
        text += String(format: ".%06d", micros)
    }
    text += "+00:00"
    return text
}

private enum GroupKeyTimestamp {
    static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

private func signalReport(
    _ assets: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer
) -> GroupSignals {
    // Live Photos are grouped by time like any photo, but their still is
    // never hashed or printed: the live still is one decision unit, and a
    // Vision print of the frame would measure a different population from
    // the stills-only passes.
    let photos = assets.filter { !$0.isLive }

    var gaps: [Double] = []
    if assets.count > 1 {
        for (a, b) in zip(assets, assets.dropFirst()) {
            gaps.append(b.creationDate!.timeIntervalSince(a.creationDate!))
        }
    }
    var span = 0.0
    if assets.count > 1 {
        span = assets.last!.creationDate!.timeIntervalSince(assets.first!.creationDate!)
    }

    // -- GPS ----------------------------------------------------------------
    var gpsClose: Bool?
    var gpsMax: Double?
    let located = assets.filter(\.hasGPS)
    if located.count >= 2 {
        var worst = 0.0
        for (i, a) in located.enumerated() {
            for b in located[(i + 1)...] {
                worst = max(worst, Geo.haversineMeters(
                    lat1: a.latitude!, lon1: a.longitude!,
                    lat2: b.latitude!, lon2: b.longitude!
                ))
            }
        }
        gpsMax = worst
        gpsClose = worst <= settings.gpsMaxMeters
    }

    // -- dimensions ---------------------------------------------------------
    var sameDimensions: Bool?
    var variants = 0
    let dims = Set(photos.filter(\.hasDimensions).map { "\($0.pixelWidth)x\($0.pixelHeight)" })
    if dims.count >= 2 {
        variants = dims.count
        sameDimensions = false
    } else if dims.count == 1 {
        variants = 1
        sameDimensions = true
    }

    // -- burst linkage ------------------------------------------------------
    var burstCounts: [String: Int] = [:]
    for asset in assets {
        guard let burst = asset.burstIdentifier else { continue }
        burstCounts[burst, default: 0] += 1
    }
    let burstLinked = burstCounts.values.contains { $0 >= 2 }

    // -- image similarity ---------------------------------------------------
    var imagesSimilar: Bool?
    var pairs = 0
    var closePairs = 0
    var seen: [String: Float] = [:]
    for (i, a) in photos.enumerated() {
        for b in photos[(i + 1)...] {
            let key = a.localIdentifier < b.localIdentifier
                ? "\(a.localIdentifier)\u{1}\(b.localIdentifier)"
                : "\(b.localIdentifier)\u{1}\(a.localIdentifier)"
            let distance: Float?
            if let cached = seen[key] {
                distance = cached
            } else {
                distance = comparer.distance(between: a.localIdentifier, and: b.localIdentifier)
                if let d = distance { seen[key] = d }
            }
            guard let d = distance else { continue }
            pairs += 1
            if d <= settings.featurePrintMaxDistance { closePairs += 1 }
        }
    }
    if pairs > 0 {
        imagesSimilar = (Double(closePairs) / Double(pairs)) >= settings.featurePrintPairRatio
    }

    return GroupSignals(
        timeSpanSeconds: span,
        maxGapSeconds: gaps.max() ?? 0,
        gpsClose: gpsClose,
        gpsMaxMeters: gpsMax,
        sameDimensions: sameDimensions,
        dimensionVariants: variants,
        burstLinked: burstLinked,
        imagesSimilar: imagesSimilar,
        comparedPairs: pairs
    )
}

/// Tier from the strongest available corroboration within the window.
private func confidence(kind: Group.Kind, signals: GroupSignals) -> Group.Confidence {
    switch kind {
    case .tight:
        return signals.hasStrongCorroboration ? .high : .medium
    case .loose:
        // A loose window only ever reaches medium, and only with a strong signal.
        return signals.hasStrongCorroboration ? .medium : .low
    case .screenshot:
        // Every member pair in a screenshot cluster was measured close by the
        // comparer — that IS the corroboration — so the floor is medium, high
        // with GPS or dimensions agreement on top.
        return signals.hasStrongCorroboration ? .high : .medium
    case .lookalike:
        // Same logic as the screenshot pass: membership came from measured
        // pairs, so measured closeness is the baseline corroboration.
        return signals.hasStrongCorroboration ? .high : .medium
    }
}

// MARK: - Presets

extension GroupingSettings {
    /// The five sensitivity stops: three calibrated anchors plus one
    /// interpolated stop between each pair. Raw numbers never reach the UI:
    /// exposing them was the one place the old UI broke its own no-jargon
    /// contract. The anchors keep their original raw values so existing
    /// sessions and deletion-log entries decode unchanged.
    public enum Sensitivity: String, Sendable, CaseIterable {
        case closer
        case slightlyCloser = "slightly-closer"
        case normal
        case slightlyWider = "slightly-wider"
        case wider

        public var settings: GroupingSettings {
            switch self {
            case .closer:
                return GroupingSettings(tightSeconds: 4, looseSeconds: 20,
                                        featurePrintMaxDistance: 0.35,
                                        tightMaxSpanSeconds: 24,
                                        looseMaxSpanSeconds: 60)
            case .slightlyCloser:
                return GroupingSettings(tightSeconds: 6, looseSeconds: 35,
                                        featurePrintMaxDistance: 0.44,
                                        tightMaxSpanSeconds: 36,
                                        looseMaxSpanSeconds: 105)
            case .normal:
                return GroupingSettings(tightSeconds: 10, looseSeconds: 60,
                                        featurePrintMaxDistance: 0.55,
                                        tightMaxSpanSeconds: 60,
                                        looseMaxSpanSeconds: 180)
            case .slightlyWider:
                return GroupingSettings(tightSeconds: 17, looseSeconds: 120,
                                        featurePrintMaxDistance: 0.64,
                                        tightMaxSpanSeconds: 102,
                                        looseMaxSpanSeconds: 360)
            case .wider:
                return GroupingSettings(tightSeconds: 30, looseSeconds: 240,
                                        featurePrintMaxDistance: 0.75,
                                        tightMaxSpanSeconds: 180,
                                        looseMaxSpanSeconds: 720)
            }
        }

        /// Position on the review bar's slider, 0 = closest. `allCases` order
        /// is the slider's left-to-right order.
        public var sliderIndex: Int {
            Self.allCases.firstIndex(of: self) ?? 0
        }

        public static func atSliderIndex(_ index: Int) -> Sensitivity {
            allCases[min(max(index, 0), allCases.count - 1)]
        }
    }
}

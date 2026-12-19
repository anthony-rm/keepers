import CryptoKit
import Foundation

/// User-tunable clustering parameters. The port of
/// `triphotos.grouping.GroupingSettings`.
///
/// The one signal that changes shape: the Python engine compared perceptual
/// hashes (64-bit Hamming distance, `phashMaxDistance`), the rewrite compares
/// Vision feature prints (Float embeddding distance, `featurePrintMaxDistance`).
/// The *structure* of the signal is identical — a pair is "close" when its
/// distance is under a threshold, and the group counts as corroborated when the
/// fraction of close pairs clears `featurePrintPairRatio`.
///
/// The distance threshold is an unverified number until Task 10 calibrates it
/// against the real library (plan.md, Decision 5); the default here is
/// deliberately loose so an uncalibrated build over-groups rather than silently
/// missing duplicates.
public struct GroupingSettings: Hashable, Sendable, Codable {
    public var tightSeconds: Double
    public var looseSeconds: Double
    public var gpsMaxMeters: Double
    public var featurePrintMaxDistance: Float
    public var featurePrintPairRatio: Double
    /// Run the time-free screenshot pass (see `screenshotGroups`).
    ///
    /// Off by default because it is *not* part of the Python engine the golden
    /// parity test replays: with it off, grouping output is byte-for-byte the
    /// ported behaviour. Turning it on can only add groups, never change an
    /// existing one — the pass runs over leftovers only.
    public var clusterScreenshots: Bool

    /// Run the time-free look-alike pass over the leftovers (see
    /// `lookalikeClusters`).
    ///
    /// Same off-by-default rule as `clusterScreenshots`: not part of the
    /// Python engine, can only add groups over assets the time passes did not
    /// claim, and joins the session fingerprint when on.
    public var clusterLookalikes: Bool

    /// Print-distance threshold for the screenshot pass's clustering.
    ///
    /// Unset tracks `featurePrintMaxDistance`, which is what the pass applied
    /// before this knob existed — so every existing constructor path
    /// (presets, calibration, the golden replay) behaves exactly as before,
    /// and a sensitivity stop tunes the screenshot pass along with the time
    /// windows for free. Set it to diverge: week-apart captures of the same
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
        self.clusterScreenshots = clusterScreenshots
        self.screenshotPrintDistanceOverride = screenshotPrintDistance
        self.clusterLookalikes = clusterLookalikes
        self.lookalikePrintDistanceOverride = lookalikePrintDistance
    }

    /// Throws-free validation, unlike the Python `__post_init__`: the three
    /// named sensitivities (plan.md, Decision 6) are the only way the app sets
    /// these, so a rejected value can only come from restored state.
    public var validationError: String? {
        if looseSeconds < tightSeconds { return "loose window must be >= tight window" }
        if tightSeconds < 0 { return "windows must be non-negative" }
        return nil
    }

    public var isValid: Bool { validationError == nil }
}

/// The similarity seam: distance between two identifiers' feature prints.
///
/// Implemented in `KeepersPhotoKit` over Vision (Task 10). `Grouping` calls it
/// only for pairs of photos inside a candidate cluster, and treats `nil`
/// (no print available) as "this pair cannot be compared" rather than as
/// "different" — an iCloud-optimized asset with no local pixels must not
/// *reduce* a group's confidence.
public protocol ImageComparer: Sendable {
    func distance(between first: String, and second: String) -> Float?
}

/// No-op comparer: no similarity signal at all. Groups then reach only the
/// confidence their time/burst evidence supports, which is the history of the
/// Python app before hashing ran.
public struct NoImageComparer: ImageComparer {
    public init() {}
    public func distance(between first: String, and second: String) -> Float? { nil }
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
}

public extension PairPrefilter {
    func candidatePairs(for identifiers: [String],
                        isCancelled: @Sendable () -> Bool) -> [(Int, Int)] {
        candidatePairs(for: identifiers)
    }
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
/// Time is the anchor: assets are chained when consecutive capture-time gaps are
/// within the window. Everything else (GPS, dimensions, burst, image
/// similarity) only reports how confident we are that the cluster really shows
/// one thing. Two disjoint passes keep every asset in at most one group:
///
/// 1. **tight** — gaps within `tightSeconds`; these are the primary groups.
/// 2. **loose** — assets left over as singletons, chained within
///    `looseSeconds`, yielding lower-confidence groups.
///
/// `measureSimilarity: false` skips the comparer for the time-clustered
/// groups: membership is identical (similarity never decides it) and
/// `imagesSimilar` stays nil — the "not yet measured" reading. The scan path
/// uses this because nothing user-facing consumes the confidence it would
/// compute, and deriving a print per grouped photo was the scan's dominant
/// cost. The screenshot pass always measures: its clustering needs the prints.
///
/// Three disjoint passes keep every asset in at most one group:
///
/// 1. **tight** — gaps within `tightSeconds`; these are the primary groups.
/// 2. **loose** — assets left over as singletons, chained within
///    `looseSeconds`, yielding lower-confidence groups.
/// 3. **screenshot** / **lookalike** — time-free print clustering over the
///    leftovers (opt-in; see `clusterScreenshots` / `clusterLookalikes`).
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

/// The fast stage of `groupAssets`: enumerate-and-cluster only. Time is the
/// anchor, so this runs in well under a second even on a 13k library and is
/// exactly the prefix of the full result — same groups, same ids, same keys,
/// because the opt-in passes only ever add groups over leftovers.
///
/// Call `groupAssetsAddTimeFreePasses` with the returned result to finish;
/// the composition is equal to `groupAssets` (pinned by StagedGroupingTests).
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

    let tightClusters = clusters(items, windowSeconds: settings.tightSeconds)
        .filter { $0.count >= 2 }
    if isCancelled() { return GroupingResult(settings: settings) }
    let inTight = Set(tightClusters.flatMap { $0.map(\.localIdentifier) })

    let leftovers = items.filter { !inTight.contains($0.localIdentifier) }
    let looseClusters = clusters(leftovers, windowSeconds: settings.looseSeconds)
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

/// The opt-in passes on top of a completed `groupAssetsTimePasses` result:
/// screenshot and look-alike clustering over leftovers only. Returned groups
/// carry the same ids a one-shot `groupAssets` run assigns (the prefix keeps
/// its ids; extras start after them), so the two compositions are identical.
///
/// Live Photos are never hashed or printed — a Live Photo is one decision
/// unit in the time passes, but hashing its still would double-measure a
/// video-bearing asset the protection rules keep separate.
public func groupAssetsAddTimeFreePasses(
    _ timeResult: GroupingResult,
    assets: [AssetSnapshot],
    settings: GroupingSettings,
    comparer: ImageComparer = NoImageComparer(),
    prefilter: PairPrefilter? = nil,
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

    var groups = timeResult.groups
    let inTime = Set(groups.flatMap { $0.assetIdentifiers })

    // Screenshots are the one class the time anchor genuinely cannot see: the
    // same screen captured weeks apart is a true duplicate the time windows
    // will never join. The pass runs on leftovers only, so it can add groups
    // but never change one the time engine already made.
    var claimed = inTime
    if settings.clusterScreenshots {
        let screenshotLeftovers = items.filter {
            $0.isScreenshot && !$0.isVideo && !$0.isLive
                && !inTime.contains($0.localIdentifier)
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
            !$0.isVideo && !$0.isLive && !claimed.contains($0.localIdentifier)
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

/// Chain items whose consecutive gaps are within `windowSeconds`.
private func clusters(_ items: [AssetSnapshot], windowSeconds: Double) -> [[AssetSnapshot]] {
    var result: [[AssetSnapshot]] = []
    var current: [AssetSnapshot] = []
    for asset in items {
        if let last = current.last {
            let gap = asset.creationDate!.timeIntervalSince(last.creationDate!)
            if gap <= windowSeconds {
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
/// relies on that, and so does "which groups did I already review". The
/// material is byte-identical to the Python engine's
/// (`f"{uuid}:{date.isoformat()}"`), so group keys are comparable across the two
/// implementations; that is what makes the golden parity test exact rather
/// than approximate.
private func groupKey(for members: [AssetSnapshot]) -> String {
    let material = members
        .map { "\($0.localIdentifier):\(pythonTimestamp($0.creationDate))" }
        .joined(separator: "|")
    let digest = Insecure.SHA1.hash(data: Data(material.utf8))
    return String(digest.map { String(format: "%02x", $0) }.joined().prefix(12))
}

/// `2024-07-14 15:00:00+00:00`, matching Python's `str(datetime)` — note the
/// space, not `T`: `grouping.py` builds key material with
/// `f"{a.uuid}:{a.date_created}"`, and `str()` is not `isoformat()`. Getting
/// this wrong silently breaks group-key parity with the Python engine, which is
/// exactly what the golden test caught.
///
/// Fractional seconds are rendered as microseconds when present, because
/// `str()` does: `…:02.500000+00:00`. Truncating them would make two assets half
/// a second apart hash to the same key material.
private func pythonTimestamp(_ date: Date?) -> String {
    guard let date else { return "None" }
    let wholeSeconds = date.timeIntervalSince1970.rounded(.down)
    let fraction = date.timeIntervalSince1970 - wholeSeconds
    let whole = Date(timeIntervalSince1970: wholeSeconds)

    // DateFormatter construction costs ~100 µs; the grouping run calls this
    // once per member of every group (~10k times on the real library), so the
    // formatter is cached — without this the pure engine blows its 2 s budget
    // on formatter setup alone.
    let formatter = PythonTimestamp.formatter
    var text = formatter.string(from: whole)
    if fraction > 0.0000005 {
        let micros = Int((fraction * 1_000_000).rounded())
        text += String(format: ".%06d", micros)
    }
    // The formatter is pinned to UTC (PhotoKit dates are absolute instants;
    // Python's dates carry the library's UTC offset, which `str()` renders as
    // `+00:00` for the values the engine sees).
    text += "+00:00"
    return text
}

private enum PythonTimestamp {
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
    // Live Photos are grouped by time like any photo, but their live still
    // is never hashed or printed: the timed still + video pair is one
    // decision unit, and a Vision print of the frame would measure a
    // different population from the stills-only passes.
    let photos = assets.filter { $0.isPhoto && !$0.isLive }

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

    // -- dimensions (photos only; videos are never compared) ----------------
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
    /// The five sensitivity stops: the three Task-10 calibrated anchors plus
    /// one interpolated stop between each pair (review-controls plan, 2026).
    /// Raw numbers never reach the UI: exposing them was the one place the
    /// old UI broke its own no-jargon contract. The anchors keep their
    /// original raw values so existing sessions and deletion-log entries
    /// decode unchanged.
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
                                        featurePrintMaxDistance: 0.35)
            case .slightlyCloser:
                return GroupingSettings(tightSeconds: 6, looseSeconds: 35,
                                        featurePrintMaxDistance: 0.44)
            case .normal:
                return GroupingSettings(tightSeconds: 10, looseSeconds: 60,
                                        featurePrintMaxDistance: 0.55)
            case .slightlyWider:
                return GroupingSettings(tightSeconds: 17, looseSeconds: 120,
                                        featurePrintMaxDistance: 0.64)
            case .wider:
                return GroupingSettings(tightSeconds: 30, looseSeconds: 240,
                                        featurePrintMaxDistance: 0.75)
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

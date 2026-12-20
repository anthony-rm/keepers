import Foundation

/// Running totals across every commit recorded in the deletion log: what the
/// progress panel renders. Pure arithmetic so the numbers can be tested
/// without a library.
public struct DeletionStats: Equatable, Sendable {
    public var photosMoved: Int
    public var bytesFreed: Int64
    /// How many moved photos came with a size Photos reported.
    public var sizedPhotos: Int
    /// Commit entries recorded, including ones that moved nothing.
    public var commits: Int
    public var skippedPhotos: Int
    public var lastMovedAt: Date?

    public static let empty = DeletionStats()

    public init(photosMoved: Int = 0, bytesFreed: Int64 = 0, sizedPhotos: Int = 0,
                commits: Int = 0, skippedPhotos: Int = 0, lastMovedAt: Date? = nil) {
        self.photosMoved = photosMoved
        self.bytesFreed = bytesFreed
        self.sizedPhotos = sizedPhotos
        self.commits = commits
        self.skippedPhotos = skippedPhotos
        self.lastMovedAt = lastMovedAt
    }

    public init(entries: [DeletionLogEntry]) {
        var totalPhotos = 0
        var totalBytes: Int64 = 0
        var totalSized = 0
        var totalSkipped = 0
        var lastDate: Date?
        for entry in entries {
            totalPhotos += entry.deleted.count
            totalSkipped += entry.skipped.count
            if !entry.deleted.isEmpty {
                if let sizes = entry.sizes {
                    for identifier in entry.deleted {
                        if let size = sizes[identifier], size > 0 {
                            totalBytes += size
                            totalSized += 1
                        }
                    }
                }
                if lastDate == nil || entry.committedAt > lastDate! {
                    lastDate = entry.committedAt
                }
            }
        }
        self.init(photosMoved: totalPhotos, bytesFreed: totalBytes,
                  sizedPhotos: totalSized, commits: entries.count,
                  skippedPhotos: totalSkipped, lastMovedAt: lastDate)
    }

    public var hasMovedPhotos: Bool { photosMoved > 0 }

    /// True when at least one moved photo carried a reported size.
    public var hasSizeData: Bool { sizedPhotos > 0 }
}

import Foundation

/// A source importer reports its real per-file outcome. App organization never
/// infers success from a changed count, a path match in another source or a timer.
nonisolated struct WallpaperSourceImportResult: Sendable {
    enum Disposition: Sendable { case added, existing, failed }
    struct Item: Sendable {
        let sourceURL: URL
        let disposition: Disposition
        let organizationItem: WallpaperOrganizationItem?
        let failureMessage: String?
        var isFailure: Bool { disposition == .failed || organizationItem?.isAvailable == false }
    }
    let items: [Item]

    typealias Summary = (added: Int, existing: Int, failed: Int, examples: [Item])

    static func summarized(_ results: [Self], failureLimit: Int) -> ([WallpaperOrganizationItem], Summary) {
        var imported: [WallpaperOrganizationItem] = []
        var summary: Summary = (0, 0, 0, [])
        for result in results {
            // Duplicate suppression belongs to an individual source receipt.
            var seen = Set<WallpaperReference>()
            for item in result.items {
                switch item.disposition {
                case .added: summary.added += 1
                case .existing: summary.existing += 1
                case .failed: break
                }
                // An unreadable source still counts as added or existing.
                if item.isFailure {
                    summary.failed += 1
                    if summary.examples.count < failureLimit { summary.examples.append(item) }
                }
                guard let value = item.organizationItem, value.isPublishedLocally, value.isAvailable else { continue }
                if seen.isEmpty { seen.reserveCapacity(result.items.count) }
                if seen.insert(value.reference).inserted { imported.append(value) }
            }
        }
        return (imported, summary)
    }
}

/// Physical deletion is separate from relationship SQL. A failed durability
/// acknowledgement may follow an actual unlink and must not claim rollback.
nonisolated struct WallpaperSourceDeletionResult: Sendable {
    struct Item: Sendable {
        let reference: WallpaperReference
        let sourceURL: URL
        let succeeded: Bool
        let sourceFileDeleted: Bool
        let failureMessage: String?
    }
    let items: [Item]
}

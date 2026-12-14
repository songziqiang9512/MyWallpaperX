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

    var organizationItems: [WallpaperOrganizationItem] {
        var seen = Set<WallpaperReference>()
        var result: [WallpaperOrganizationItem] = []
        for index in items.indices {
            guard let value = items[index].organizationItem, value.isPublishedLocally, value.isAvailable else { continue }
            if seen.isEmpty { seen.reserveCapacity(items.count) }
            guard seen.insert(value.reference).inserted else { continue }
            result.append(value)
        }
        return result
    }

    static func summary(_ results: [Self], failureLimit: Int) -> (added: Int, existing: Int, failed: Int, examples: [Item]) {
        var added = 0, existing = 0, failed = 0
        var examples: [Item] = []
        for result in results {
            for index in result.items.indices {
                let item = result.items[index]
                switch item.disposition {
                case .added: added += 1
                case .existing: existing += 1
                case .failed: break
                }
                // An unreadable source still counts as added or existing.
                guard item.isFailure else { continue }
                failed += 1
                if examples.count < failureLimit { examples.append(item) }
            }
        }
        return (added, existing, failed, examples)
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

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
    var addedCount: Int { items.count(where: { $0.disposition == .added }) }
    var existingCount: Int { items.count(where: { $0.disposition == .existing }) }
    var failures: [Item] {
        let failed: (Item) -> Bool = { $0.disposition == .failed || $0.organizationItem?.isAvailable == false }
        return items.allSatisfy(failed) ? items : items.filter(failed)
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

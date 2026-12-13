//
//  SteamWorkshopGridLayoutSupport.swift
//  MyWallpaperX
//

import AppKit

enum SteamWorkshopGridLayoutSupport {
    static let sectionInset = NSEdgeInsets(top: WallpaperLibraryGridMetrics.topInset,
        left: WallpaperLibraryGridMetrics.edgeInset, bottom: WallpaperLibraryGridMetrics.bottomInset,
        right: WallpaperLibraryGridMetrics.edgeInset)

    static func shouldAnimateChange(from previous: SteamWorkshopGridItems, to next: SteamWorkshopGridItems,
                                    visibleCount: Int, reduceMotion: Bool) -> Bool {
        guard !reduceMotion, !previous.rows.isEmpty, previous.orderedIDs != next.orderedIDs else { return false }
        let limit = max(20, visibleCount + 20)
        let (smaller, larger) = previous.rows.count <= next.rows.count
            ? (previous.orderedIDs, next.indexByID) : (next.orderedIDs, previous.indexByID)
        // Unique IDs: each unmatched row on the smaller side adds a removal
        // and an insertion beyond the difference in list sizes.
        var changes = larger.count - smaller.count
        guard changes <= limit else { return false }
        for id in smaller where larger[id] == nil {
            changes += 2
            if changes > limit { return false }
        }
        return true
    }
}

/// Keep the published rows in feed order; lookups only need the position of each unique ID.
struct SteamWorkshopGridItems {
    let rows: [SteamWorkshopBrowserItem]
    let orderedIDs: [String]
    let indexByID: [String: Int]

    init(_ rows: [SteamWorkshopBrowserItem] = [], replacing previous: Self? = nil) {
        self.rows = rows
        orderedIDs = rows.map(\.id)
        if let previous, orderedIDs == previous.orderedIDs {
            indexByID = previous.indexByID
        } else {
            indexByID = Dictionary(uniqueKeysWithValues: zip(orderedIDs, rows.indices))
        }
    }

    subscript(id: String) -> SteamWorkshopBrowserItem? {
        indexByID[id].map { rows[$0] }
    }
}

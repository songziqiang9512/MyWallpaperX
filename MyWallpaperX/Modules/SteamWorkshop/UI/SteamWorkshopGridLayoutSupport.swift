//
//  SteamWorkshopGridLayoutSupport.swift
//  MyWallpaperX
//

import AppKit

enum SteamWorkshopGridLayoutSupport {
    static let sectionInset = NSEdgeInsets(top: WallpaperLibraryGridMetrics.topInset,
        left: WallpaperLibraryGridMetrics.edgeInset, bottom: WallpaperLibraryGridMetrics.bottomInset,
        right: WallpaperLibraryGridMetrics.edgeInset)

    static func shouldAnimateChange(from previous: [String], to next: [String],
                                    visibleCount: Int, reduceMotion: Bool) -> Bool {
        guard !reduceMotion, !previous.isEmpty, previous != next else { return false }
        let oldIDs = Set(previous), newIDs = Set(next)
        let changes = oldIDs.symmetricDifference(newIDs).count
        return changes <= max(20, visibleCount + 20)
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

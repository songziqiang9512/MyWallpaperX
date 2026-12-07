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

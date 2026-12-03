//
//  SteamWorkshopService+BrowserSupport.swift
//  MyWallpaperX
//

import Foundation

extension SteamWorkshopService {
    nonisolated static func workshopItemIDSearchID(from query: String) -> String? {
        guard let string = WallpaperProvider.workshopItemIDSearchID(from: query),
              let id = UInt64(string), id != 0 else { return nil }
        return String(id)
    }
}

//
//  ImportedVideoPlaybackObserver.swift
//  MyWallpaperX
//

import Foundation

enum ImportedVideoPlaybackObserver {
    static func make(
        name: Notification.Name,
        source: WallpaperProvider,
        wallpaperManager: WallpaperManager
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
            guard let request = ImportedVideoPlaybackRequest(notification: notification) else { return }
            wallpaperManager.processImportedVideos(.playback(request, source: source))
        }
    }
}

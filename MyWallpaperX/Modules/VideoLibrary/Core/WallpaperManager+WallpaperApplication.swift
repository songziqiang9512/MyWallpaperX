//
//  WallpaperManager+WallpaperApplication.swift
//  MyWallpaperX
//

import Foundation
import AppKit

extension WallpaperManager {
    func setAsWallpaper(_ wallpaper: VideoWallpaper,
                        admission: ImportedVideoPlaybackAdmission? = nil,
                        libraryPending: WallpaperPlaybackSequence.Pending? = nil) {
        let libraryPending = libraryPending ?? admission?.libraryPending
        guard let libraryPending else {
            _ = requestLibraryPlayback(reference: .init(provider: .videoLibrary, sourceID: wallpaper.id))
            return
        }
        guard acceptsLibraryPlayback(libraryPending), libraryPending.ticket.runtime == .video else { return }
        if let admission, !acceptsImportedVideoPlayback(admission) { return }
        let targetPath = normalizedPath(wallpaper.path)
        guard pathExists(targetPath) else {
            switchFailed(libraryPending.ticket, reason: String(localized: "The video file is no longer available; the original wallpaper was kept"))
            return
        }
        pendingWallpaper = wallpaper
        NotificationCenter.default.post(name: .pixabayDownloadsPlaybackPathDidChange,
                                       object: nil, userInfo: ["path": targetPath])
        guard acceptsLibraryPlayback(libraryPending) else { return }
        prepareVideoSwitch(wallpaper, admission: admission, libraryPending: libraryPending)
        PlaybackVolumeState.shared.setNormalizedVolume(Float(settings.volume / 100))
        PlaybackCommandMultiplexer.shared.dispatch(.setVolume(Float(settings.volume)))
    }

    func updateCommittedVideoStill(with wallpaper: VideoWallpaper) {
        let path = wallpaper.path
        let shouldSync = settings.syncSystemWallpaper
        guard shouldSync || VideoStillFrame.currentCachedPath(wallpaper.staticFramePath, forSource: path) == nil else { return }
        let committed = playbackSwitch.committed
        desktopFrameSync = shouldSync ? DesktopFrameSync { [weak self] in
            guard let self, self.playbackSwitch.committed == committed, self.currentWallpaper?.path == path else { return nil }
            return self.systemDesktop
        } : nil
        // The library still needs the poster after desktop sync has been cancelled.
        generateStaticFrameIfNeeded(for: URL(fileURLWithPath: path)) { [weak sync = desktopFrameSync] path in
            sync?.applyVideoPreview(path)
        }
    }

    func restoreSystemDesktopWallpaperOnTermination() {
        desktopFrameSync = nil
        systemDesktop.restoreOnTermination(syncEnabled: settings.syncSystemWallpaper)
    }

    func scheduleRuntimeFrameSystemWallpaperSync(kind: DesktopFrameSync.Capture, recordID: String) {
        guard settings.syncSystemWallpaper, let committed = playbackSwitch.committed else { return }
        desktopFrameSync = DesktopFrameSync { [weak self] in
            guard let self, self.playbackSwitch.committed == committed else { return nil }
            switch kind {
            case .web:
                guard self.activeWallpaperRuntime == .web, WallpaperEngine.shared.currentWebRecordID == recordID else { return nil }
            case .scene:
                let client = SceneDaemonClient.shared
                guard self.activeWallpaperRuntime == .scene, !recordID.isEmpty,
                      (client.activeRecordID ?? client.launchState?.recordID) == recordID else { return nil }
            }
            return self.systemDesktop
        }
        desktopFrameSync?.scheduleCapture(kind, in: staticFrameCacheDirectory)
    }

    func reportMissingIndexedFile(path: String, displayTitle: String) {
        let normalized = normalizedPath(path)
        guard !missingIndexedFilePaths.contains(normalized) else { return }
        missingIndexedFilePaths.insert(normalized)
        pendingMissingIndexedTitles.insert(displayTitle)
        scheduleMissingIndexedFilesAlert()
    }

    private func scheduleMissingIndexedFilesAlert() {
        missingIndexedAlertWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.pendingMissingIndexedTitles.isEmpty else { return }
            let titles = self.pendingMissingIndexedTitles.sorted()
            self.pendingMissingIndexedTitles.removeAll()
            self.presentMissingIndexedFilesAlert(titles: titles)
        }
        missingIndexedAlertWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: workItem)
    }

    private func presentMissingIndexedFilesAlert(titles: [String]) {
        guard !titles.isEmpty else { return }
        let preview = titles.prefix(5).joined(separator: "\n")
        let remaining = max(0, titles.count - 5)
        let suffix = remaining > 0 ? String(localized: "\n\(remaining) more not shown") : ""
        let message = String(localized: "Source file is missing. You can relocate or import it:\n\(preview)\(suffix)")

        let alert = makeAppAlert(
            title: String(localized: "Invalid Files Found"),
            message: message,
            style: .warning,
            buttons: [String(localized: "OK")]
        )
        presentAppAlert(alert, in: appModalHostWindow())
    }
}

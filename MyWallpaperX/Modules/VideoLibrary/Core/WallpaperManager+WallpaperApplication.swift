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
        let shouldSync = settings.syncSystemWallpaper
        guard shouldSync || VideoStillFrame.currentCachedPath(wallpaper.staticFramePath, forSource: wallpaper.path) == nil else { return }
        let committedExecution = playbackSwitch.committed
        generateStaticFrameIfNeeded(for: URL(fileURLWithPath: wallpaper.path)) { [weak self] path in
            guard shouldSync, let self, let path else { return }
            // 确认用户当前壁纸未切走
            guard self.playbackSwitch.committed == committedExecution,
                  self.currentWallpaper?.path == wallpaper.path,
                  self.settings.syncSystemWallpaper else { return }
            try? self.systemDesktop.apply(.videoPreview(URL(fileURLWithPath: path)))
        }
    }

    func restoreSystemDesktopWallpaperOnTermination() {
        pendingSystemWallpaperSyncWorkItem?.cancel()
        pendingSystemWallpaperSyncWorkItem = nil
        systemDesktop.restoreOnTermination(syncEnabled: settings.syncSystemWallpaper)
    }

    enum RuntimeFrameSyncKind { case web, scene }

    // Let the initial transition finish before asking the committed helper for a frame.
    private static let runtimeFrameSyncDelay: TimeInterval = 5

    func scheduleRuntimeFrameSystemWallpaperSync(kind: RuntimeFrameSyncKind, recordID: String) {
        pendingSystemWallpaperSyncWorkItem?.cancel()
        pendingSystemWallpaperSyncWorkItem = nil
        guard settings.syncSystemWallpaper, let committed = playbackSwitch.committed else { return }

        let isCurrent = { [weak self] in
            guard let self, self.settings.syncSystemWallpaper, self.playbackSwitch.committed == committed,
                  self.pendingSystemWallpaperSyncWorkItem?.isCancelled == false else { return false }
            switch kind {
            case .web:
                return self.activeWallpaperRuntime == .web && WallpaperEngine.shared.currentWebRecordID == recordID
            case .scene:
                let client = SceneDaemonClient.shared
                return self.activeWallpaperRuntime == .scene && !recordID.isEmpty
                    && (client.activeRecordID ?? client.launchState?.recordID) == recordID
            }
        }
        let deliver: (URL?) -> Void = { [weak self] url in
            guard let url else { return }
            // The capture belongs to this callback even after its manager is released.
            defer { try? FileManager.default.removeItem(at: url) }
            guard let self, isCurrent() else { return }
            try? self.systemDesktop.apply(.capture(url))
        }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, isCurrent() else { return }
            switch kind {
            case .scene:
                SceneDaemonClient.shared.captureSurfaceFrame(completion: deliver)
            case .web:
                let directory = self.staticFrameCacheDirectory
                WallpaperEngine.shared.captureWebWallpaperFrame { image in
                    guard let image, isCurrent() else { return }
                    DispatchQueue.global(qos: .utility).async {
                        guard let url = Self.persistRuntimeSyncFrame(image, in: directory) else { return }
                        DispatchQueue.main.async { deliver(url) }
                    }
                }
            }
        }
        pendingSystemWallpaperSyncWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.runtimeFrameSyncDelay, execute: workItem)
    }

    nonisolated private static func persistRuntimeSyncFrame(_ image: NSImage, in directory: URL) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let representation = NSBitmapImageRep(data: tiff),
              let jpeg = representation.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            return nil
        }
        let url = directory.appendingPathComponent("runtime-sync-web-\(UUID().uuidString).jpg")
        do {
            try jpeg.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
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

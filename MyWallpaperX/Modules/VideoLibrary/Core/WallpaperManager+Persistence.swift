//
//  WallpaperManager+Persistence.swift
//  MyWallpaperX
//

import AppKit
import Foundation

extension WallpaperManager {
    var defaults: UserDefaults { .standard }

    func reconcileInitialVideoSelection(removed: Set<String>) {
        func canonical(_ value: VideoWallpaper) -> VideoWallpaper? {
            if let exact = wallpapers.first(where: { $0.id == value.id && $0.path == value.path }) { return exact }
            let path = normalizedPath(value.path)
            return wallpapers.first { normalizedPath($0.path) == path }
        }
        if let current = currentWallpaper {
            if let row = canonical(current) { currentWallpaper = row }
            else if removed.contains(normalizedPath(current.path)) { currentWallpaper = nil }
        }
        if let pending = pendingWallpaper {
            if let row = canonical(pending) { pendingWallpaper = row }
            else if removed.contains(normalizedPath(pending.path)) { pendingWallpaper = nil }
        }
        for (id, selection) in switchSelections {
            if case .video(let wallpaper) = selection, let row = canonical(wallpaper) {
                switchSelections[id] = .video(row)
            }
        }
    }

    func reportUnreadableInitialIndexChanges() {
        DispatchQueue.main.async {
            let alert = makeAppAlert(title: String(localized: "Some Video Library Changes Can’t Be Restored"),
                                     message: String(localized: "Couldn’t read the launch recovery record. The original record and video library were kept; operations that weren’t restored need to be retried."),
                                     style: .warning, buttons: [String(localized: "OK")])
            presentAppAlert(alert, in: nil)
        }
    }

    func scheduleSettingsAutoPersist() {
        // 设置项合并短延迟写盘，避免滑块和连续切换造成高频 UserDefaults 写入。
        settingsAutoSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.saveSettings()
        }
        settingsAutoSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    func loadSettings() {
        // 设置是轻量配置，优先从 UserDefaults 读取；没有就使用默认值。
        if var loadedSettings: WallpaperSettings = loadCodableValue(forKey: settingsKey) {
            let hotkeys = WallpaperSettings.normalizedHotkeyBindings(
                previous: loadedSettings.previousWallpaperHotkey, next: loadedSettings.nextWallpaperHotkey,
                playPause: loadedSettings.togglePlaybackHotkey, muteToggle: loadedSettings.toggleMuteHotkey)
            (loadedSettings.previousWallpaperHotkey, loadedSettings.nextWallpaperHotkey,
             loadedSettings.togglePlaybackHotkey, loadedSettings.toggleMuteHotkey) = hotkeys
            settings = loadedSettings
            if loadedSettings.volume > 0 {
                previousAudibleVolume = loadedSettings.volume
            }
        }
        PlaybackPolicyController.shared.updateSettings(settings)
    }

    func saveSettings() {
        saveCodableValue(settings, forKey: settingsKey)
        PlaybackPolicyController.shared.updateSettings(settings)
    }

    /// Explicit import needs an acknowledgement, unlike the normal debounced
    /// writer. It uses the same UserDefaults key and cancels the old work item.
    func persistSettingsNow(_ snapshot: WallpaperSettings) throws {
        let data = try JSONEncoder().encode(snapshot)
        settingsAutoSaveWorkItem?.cancel()
        settingsAutoSaveWorkItem = nil
        defaults.set(data, forKey: settingsKey)
        guard defaults.synchronize(), defaults.data(forKey: settingsKey) == data else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func flushPersistentState() {
        // Flush source index, runtime intent and preferences. Store flushes relationships/history separately.
        settingsAutoSaveWorkItem?.cancel()
        settingsAutoSaveWorkItem = nil
        saveSettings()
        videoLibrary.flushWallpaperIndex()
    }

    private func loadCodableValue<T: Decodable>(forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return decode(T.self, from: data)
    }

    func saveCodableValue<T: Encodable>(_ value: T, forKey key: String) {
        // 写盘前先做编码和去重，减少相同数据反复写入。
        guard let data = encode(value) else { return }
        if defaults.data(forKey: key) == data {
            return
        }
        defaults.set(data, forKey: key)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }

    private func encode<T: Encodable>(_ value: T) -> Data? {
        try? JSONEncoder().encode(value)
    }

    func resetToFreshInstallState() {
        // 这里的语义是“重新安装级重置”，所以必须清掉库、缓存、最近使用、标签和运行中状态。
        videoLibrary.reset()
        settingsAutoSaveWorkItem?.cancel()
        settingsAutoSaveWorkItem = nil
        pendingSystemWallpaperSyncWorkItem?.cancel()
        pendingSystemWallpaperSyncWorkItem = nil
        missingIndexedAlertWorkItem?.cancel()
        missingIndexedAlertWorkItem = nil

        isPlaying = true
        // #7 Manager 侧去重变量已移除，Engine 侧统一去重。

        settings = defaultSettings
        previousAudibleVolume = defaultSettings.volume
        // 全新安装级重置也必须清除独立静音意图；默认音量恢复 50% 后不能继续静音。
        PlaybackMuteState.shared.setMuted(false)
        currentWallpaper = nil
        lastWorkshopPlaybackRecordID = nil

        // 重置是"重新安装级"：停掉任何运行中的壁纸——web/scene 不能在
        // 重置后继续播放，runtime 标记也不能被 flush 再次持久化（否则
        // 下次启动落入 web/scene 空转分支）。停止会把 isPlaying 压成
        // false，但初次安装语义是自动播放：恢复播放态，由 App 唯一恢复
        // owner 随后在新目录/关系投影就绪后恢复用户选择。
        if activeWallpaperRuntime == .scene {
            SceneDaemonClient.shared.stop(postsLaunchState: false)
        }
        stopCurrentPlayback()
        activeWallpaperRuntime = .video
        isPlaying = true

        // Scene 帧率档与库 UI 状态同样属于"设置"，与 SIL 侧重置对齐，
        // 兑现"恢复所有设置为初次安装状态"的弹窗承诺。
        PlaybackCommandMultiplexer.shared.applyQualityPreference(.defaults)
        // Retired preferences are removed only by explicit fresh-install reset.
        for key in ["WallpaperTags", "RecentWallpapers", "PerSelectionSortStates", "gridZoomOffset"] {
            UserDefaults.standard.removeObject(forKey: key)
        }

        clearPreviewCacheArtifacts()

        // 同步重置图片库（图片库无缩略图缓存，只清库数据和 UserDefaults）
        let sil = SILService.shared
        sil.invalidatePendingMetadataLoad()
        sil.wallpapers.removeAll()
        UserDefaults.standard.removeObject(forKey: "SILTags")
        UserDefaults.standard.removeObject(forKey: "SILSortState")
        UserDefaults.standard.removeObject(forKey: "SILGridZoomOffset")
        try? FileManager.default.removeItem(at: sil.silPersistenceURL)

        libraryPlaybackResetRequested?()
        applyEngineSettings(reloadWallpaper: false)
        updateLoginItemStatus()
        flushPersistentState()
        NotificationCenter.default.post(name: .wallpaperManagerDidResetToFreshInstallState, object: self)
    }

}

extension WallpaperManager {
    func clearPreviewCacheArtifacts(completion: (@Sendable () -> Void)? = nil) {
        // 预览缓存可重建；仅保留当前桌面或退出恢复基线仍引用的文件。
        let retired = thumbnailCacheDirectory.appendingPathExtension("clear-" + UUID().uuidString)
        let protected = systemDesktop.protectedCacheEntries
        let detached = previewTasks.clear {
            let moved: Bool
            do { try FileManager.default.moveItem(at: thumbnailCacheDirectory, to: retired); moved = true }
            catch { moved = false }
            try? FileManager.default.createDirectory(at: thumbnailCacheDirectory, withIntermediateDirectories: true)
            clearUnprotectedStaticFrameFiles(keeping: protected)
            try? FileManager.default.createDirectory(at: staticFrameCacheDirectory, withIntermediateDirectories: true)
            return moved
        }
        deletionQueue.async {
            if detached { try? FileManager.default.removeItem(at: retired) }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    private func clearUnprotectedStaticFrameFiles(keeping protected: Set<String>) {
        let directory = staticFrameCacheDirectory
        if protected.isEmpty { try? FileManager.default.removeItem(at: directory); return }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !protected.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

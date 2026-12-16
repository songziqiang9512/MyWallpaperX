//
//  SteamWorkshopItemDetailSheet+Observation.swift
//  MyWallpaperX
//

import AppKit
import Combine

extension AppKitSteamWorkshopItemDetailView {
    /// 已下载条目的「文件大小」优先取本地样本目录合计（record.sizeText，
    /// 入库扫描时递归统计整个样本目录）；抓取的页面标称值仅作未下载时
    /// 或整库扫描后仍无本地值时展示；首次扫描期间不把标称值代作本地测量。
    var resolvedFileSizeText: String? {
        if let record = service.downloadRecord(for: currentItem.id) {
            if !record.sizeText.isEmpty { return record.sizeText }
            if !service.hasCompletedInstalledLibraryLoad { return nil }
        }
        return currentItem.fileSizeText
    }

    /// Coalesces rebuild storms: a single download completion publishes
    /// several `objectWillChange` pulses in a row and a full rebuild tears
    /// down and recreates ~60-80 views each time. Sinks mark dirty here and
    /// one rebuild runs per main-queue pass with the latest state.
    func scheduleRebuild(force: Bool = false) {
        isForcedRebuildScheduled = isForcedRebuildScheduled || force
        guard !isRebuildScheduled else { return }
        isRebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRebuildScheduled else { return }
            let force = self.isForcedRebuildScheduled
            self.isForcedRebuildScheduled = false
            self.isRebuildScheduled = false
            if force { self.rebuild() }
            else { self.rebuildIfDisplayChanged() }
        }
    }

    func observeService() {
        WallpaperManager.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleFooterRefresh() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .sceneWallpaperLaunchStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild(force: true) }
            .store(in: &cancellables)

        service.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild() }
            .store(in: &cancellables)

        service.steamAuth.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.service.steamSubscriptions.synchronizeAccount()
                if self.service.steamAuth.isOnline { self.subscriptionHint = nil }
                self.scheduleRebuild(force: true)
            }
            .store(in: &cancellables)
        service.steamSubscriptions.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild(force: true) }
            .store(in: &cancellables)
    }
}

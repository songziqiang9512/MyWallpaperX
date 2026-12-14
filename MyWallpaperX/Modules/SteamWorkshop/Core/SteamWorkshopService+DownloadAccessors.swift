//
//  SteamWorkshopService+DownloadAccessors.swift
//  MyWallpaperX
//

import AppKit
import Foundation

extension SteamWorkshopService {
    func canLaunchDownloadRecord(_ record: SteamWorkshopDownloadRecord) -> Bool {
        guard record.status == .ready else { return false }
        switch record.contentType {
        case .scene: return true
        case .web: return webLaunchEntryIsValid(for: record)
        case .video, .unknown: return record.videoURL != nil
        }
    }

    func cachedCanLaunchDownloadRecord(_ record: SteamWorkshopDownloadRecord) -> Bool {
        guard record.status == .ready else { return false }
        // Cards project the published record. Current files belong to the
        // selected engine and its action-time entry checks.
        switch record.contentType {
        case .web: return record.entryHTMLURL != nil
        case .scene: return true
        case .video, .unknown: return record.exportedVideoURL != nil || record.sourceVideoURL != nil
        }
    }

    var activeFilterDisplayParts: [String] {
        var parts: [String] = []
        parts.append(
            contentsOf: SteamWorkshopThemeFilter.allCases
                .filter { facetFilters.themes.contains($0) }
                .map(\.displayName)
        )
        if let ageRating = facetFilters.ageRating.activeDisplayName { parts.append(ageRating) }
        parts.append(
            contentsOf: WallpaperContentResolution.workshopChoices
                .filter { facetFilters.resolutions.contains($0) }
                .map(\.displayName)
        )
        return parts
    }

    var activeFilterSummary: String {
        let parts = activeFilterDisplayParts
        return parts.isEmpty ? String(localized: "Unfiltered") : parts.joined(separator: " · ")
    }


    var hasVisibleBrowserItems: Bool {
        !displayedBrowserItems.isEmpty
    }

    func currentAccountDownloadJob(for itemID: String) -> SteamDownloadJob? {
        guard let job = downloadJobStore.activeJob(forWorkshopItemId: itemID),
              job.accountSteamId == currentSteamDownloadAccount else { return nil }
        return job
    }

    func isDownloading(itemID: String) -> Bool {
        currentAccountDownloadJob(for: itemID)?.state == .running
    }

    func isQueuedForDownload(itemID: String) -> Bool {
        currentAccountDownloadJob(for: itemID)?.state == .queued
    }

    func latestDownloadRecord(for itemID: String) -> SteamWorkshopDownloadRecord? {
        let rows = downloads
        // Quickly reject unrelated numeric IDs, but never accept canonically
        // equivalent spellings without checking the original bytes.
        for index in rows.indices where rows[index].id == itemID && rows[index].id.utf8.elementsEqual(itemID.utf8) {
            return rows[index]
        }
        return nil
    }

    /// Match the first download per opaque ID in one pass. Keep only the
    /// requested rows, without a persistent index to invalidate on publication.
    func latestDownloadRecords(for references: [WallpaperReference]) -> [WallpaperReference: SteamWorkshopDownloadRecord] {
        let rows = downloads
        guard !rows.isEmpty, !references.isEmpty else { return [:] }
        var pending = Set(references)
        var result: [WallpaperReference: SteamWorkshopDownloadRecord] = [:]
        for index in rows.indices {
            let key = WallpaperReference(provider: .steamWorkshop, sourceID: rows[index].id)
            guard pending.remove(key) != nil else { continue }
            result[key] = rows[index]
            if pending.isEmpty { break }
        }
        return result
    }

    func downloadRecord(for itemID: String) -> SteamWorkshopDownloadRecord? {
        guard let record = latestDownloadRecord(for: itemID),
              record.status == .ready else {
            return nil
        }
        return record
    }

    /// 该下载记录是否正在作为当前壁纸播放（下载页卡片播放态的判定源）。
    func isRecordCurrentlyPlaying(_ record: SteamWorkshopDownloadRecord) -> Bool {
        switch record.contentType {
        case .unknown:
            return false
        case .scene:
            return SceneDaemonClient.shared.activeRecordID == record.id
        case .web:
            return isActiveWebRecord(record)
        case .video:
            guard WallpaperEngine.shared.currentPlaybackContentKind == .video,
                  let path = WallpaperEngine.shared.currentContentPath else { return false }
            return [record.exportedVideoURL, record.sourceVideoURL].compactMap { $0 }
                .contains { $0.resolvingSymlinksInPath().standardizedFileURL.path == path }
        }
    }

    func playableDownloadRecord(for itemID: String) -> SteamWorkshopDownloadRecord? {
        guard let record = latestDownloadRecord(for: itemID),
              canLaunchDownloadRecord(record) else {
            return nil
        }
        return record
    }

    func isDownloaded(itemID: String) -> Bool {
        downloadRecord(for: itemID) != nil
    }

}

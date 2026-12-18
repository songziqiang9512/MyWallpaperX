//
//  WallpaperLibrarySupport.swift
//  MyWallpaperX
//

import Foundation
import AVFoundation
import CoreMedia

enum ManualNavigationDirection {
    case previous
    case next
}

nonisolated struct WallpaperInspectorDetails: Equatable, Sendable {
    let fileSizeText: String
    let formatText: String
    let durationText: String
    let codecText: String
    let resolutionText: String
    let addedDateText: String
    let pathText: String
    var isLoading = false
    var nominalFrameRateText: String? = nil
}

@MainActor
@discardableResult
func loadWallpaperInspectorDetails(
    for wallpaper: VideoWallpaper,
    completion: @escaping (WallpaperInspectorDetails) -> Void
) -> Task<Void, Never> {
    let url = URL(fileURLWithPath: wallpaper.path, isDirectory: false)
    let path = wallpaper.path
    let ext = url.pathExtension
    let formatText = ext.isEmpty ? String(localized: "Unknown") : ext.uppercased()
    let indexedDuration = wallpaper.duration.map(formattedDuration)

    // Keep every section present before mounting; file facts arrive with AV metadata.
    completion(WallpaperInspectorDetails(
        fileSizeText: wallpaper.fileSize.map { String(format: "%.2f MB", Double($0) / (1024 * 1024)) } ?? String(localized: "Reading…"),
        formatText: formatText, durationText: indexedDuration ?? String(localized: "Reading…"),
        codecText: String(localized: "Reading…"), resolutionText: wallpaper.resolution ?? String(localized: "Reading…"),
        addedDateText: String(localized: "Reading…"), pathText: path, isLoading: true))

    return Task { @MainActor in
        guard !Task.isCancelled,
              let details = await prepareWallpaperInspectorDetails(for: wallpaper, url: url,
                  formatText: formatText, indexedDuration: indexedDuration) else { return }
        guard !Task.isCancelled else { return }
        completion(details)
    }
}

@concurrent
nonisolated private func prepareWallpaperInspectorDetails(
    for wallpaper: VideoWallpaper, url: URL, formatText: String, indexedDuration: String?
) async -> WallpaperInspectorDetails? {
    guard !Task.isCancelled else { return nil }
    let path = wallpaper.path
    let attributes = (try? FileManager.default.attributesOfItem(atPath: path)) ?? [:]
    let fileSize = attributes[.size] as? Int64 ?? 0
    let fileSizeText = String(format: "%.2f MB", Double(fileSize) / (1024 * 1024))
    let creationDate = attributes[.creationDate] as? Date ?? Date()
    let dateFormatter = DateFormatter()
    dateFormatter.dateStyle = .medium
    dateFormatter.timeStyle = .medium
    let addedDateText = dateFormatter.string(from: creationDate)
    guard !Task.isCancelled else { return nil }

    let asset = AVURLAsset(url: url)
    let measured = try? await asset.load(.duration)
    let seconds = measured.flatMap { time -> Int? in
        let value = CMTimeGetSeconds(time)
        return value > 0 ? Int(exactly: value.rounded()) : nil
    }
    let durationText = seconds.map(formattedDuration) ?? indexedDuration ?? String(localized: "Unknown")
    guard !Task.isCancelled else { return nil }

    let trackDetails: WallpaperVideoTrackDetails?
    let resolution: String?
    do {
        trackDetails = try await WallpaperVideoTrackDetails.load(from: asset)
        resolution = trackDetails?.resolutionText
    } catch {
        trackDetails = nil
        resolution = wallpaper.resolution
    }

    return WallpaperInspectorDetails(
        fileSizeText: fileSizeText,
        formatText: formatText,
        durationText: durationText,
        codecText: trackDetails?.codecText ?? String(localized: "Unknown"),
        resolutionText: resolution ?? String(localized: "Unknown"),
        addedDateText: addedDateText,
        pathText: path,
        nominalFrameRateText: trackDetails?.nominalFrameRateText
    )
}

nonisolated private func formattedDuration(_ seconds: Int) -> String {
    let totalSeconds = max(0, seconds)
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let remainingSeconds = totalSeconds % 60

    if hours > 0 {
        return "\(hours):" + String(format: "%02d:%02d", minutes, remainingSeconds)
    }
    return String(format: "%d:%02d", minutes, remainingSeconds)
}

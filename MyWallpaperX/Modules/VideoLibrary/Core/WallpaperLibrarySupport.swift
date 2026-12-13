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
    let formatText = url.pathExtension.isEmpty ? String(localized: "Unknown") : url.pathExtension.uppercased()

    // Keep every section present before mounting; file facts arrive with AV metadata.
    completion(WallpaperInspectorDetails(
        fileSizeText: wallpaper.fileSize.map { String(format: "%.2f MB", Double($0) / (1024 * 1024)) } ?? String(localized: "Reading…"),
        formatText: formatText, durationText: wallpaper.duration.map { formattedDuration(Double($0)) } ?? String(localized: "Reading…"),
        codecText: String(localized: "Reading…"), resolutionText: wallpaper.resolution ?? String(localized: "Reading…"),
        addedDateText: String(localized: "Reading…"), pathText: path, isLoading: true))

    return Task { @MainActor in
        guard !Task.isCancelled,
              let details = await prepareWallpaperInspectorDetails(for: wallpaper) else { return }
        guard !Task.isCancelled else { return }
        completion(details)
    }
}

@concurrent
nonisolated private func prepareWallpaperInspectorDetails(for wallpaper: VideoWallpaper) async -> WallpaperInspectorDetails? {
    guard !Task.isCancelled else { return nil }
    let path = wallpaper.path
    let url = URL(fileURLWithPath: path, isDirectory: false)
    let formatText = url.pathExtension.isEmpty ? String(localized: "Unknown") : url.pathExtension.uppercased()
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
    var durationText = wallpaper.duration.map { formattedDuration(Double($0)) } ?? String(localized: "Unknown")
    if let duration = try? await asset.load(.duration) {
        let durationSeconds = CMTimeGetSeconds(duration)
        if durationSeconds.isFinite && durationSeconds > 0 {
            durationText = formattedDuration(durationSeconds)
        }
    }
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

nonisolated private func formattedDuration(_ seconds: Double) -> String {
    let totalSeconds = max(0, Int(seconds.rounded()))
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let remainingSeconds = totalSeconds % 60

    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
    }
    return String(format: "%d:%02d", minutes, remainingSeconds)
}

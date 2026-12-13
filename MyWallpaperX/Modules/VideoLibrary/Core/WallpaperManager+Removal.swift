//
//  WallpaperManager+Removal.swift
//  MyWallpaperX
//

import Foundation

extension WallpaperManager {
    func enqueueDeletionTask(_ task: @escaping () -> Void) {
        // 删除任务统一走后台队列，避免大批量移除时阻塞前台交互。
        deletionQueue.async(execute: task)
    }

    /// Only the explicit checked removal uses this file operation. Source rows
    /// remain facts; the relationship Store owns durable library exclusion.
    func deleteSourceFiles(_ targets: [VideoWallpaper], completion: @escaping (WallpaperSourceDeletionResult) -> Void) {
        // The command supplies current rows in this Main turn; queued work rechecks them at unlink.
        let epoch = videoLibrary.wallpaperIndexSaveEpoch
        var results: [WallpaperSourceDeletionResult.Item] = []
        var requests: [(WallpaperReference, WallpaperSourceFileDeletion.Prepared)] = []
        var seen = Set<WallpaperReference>()
        for target in targets {
            let reference = WallpaperReference(provider: .videoLibrary, sourceID: target.id)
            guard seen.insert(reference).inserted else { continue }
            let url = URL(fileURLWithPath: target.path).standardizedFileURL
            do {
                guard !isLocalSourceFileInUse(url.path) else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: String(localized: "The source video is playing or being prepared. Stop playback first, then try again.")])
                }
                requests.append((reference, try WallpaperSourceFileDeletion.prepare(url)))
            } catch {
                results.append(.init(reference: reference, sourceURL: url, succeeded: false, sourceFileDeleted: false,
                    failureMessage: error.localizedDescription))
            }
        }
        guard !requests.isEmpty else { completion(.init(items: results)); return }
        enqueueDeletionTask { [weak self] in
            guard let self else { return }
            var results = results
            var outcomes: [Data: WallpaperSourceFileDeletion.Outcome] = [:]
            for (reference, request) in requests {
                let key = Data(request.url.path.utf8), prior = outcomes[key]
                let normalized = self.normalizedPath(request.url.path)
                let unlinked = DispatchQueue.main.sync {
                    guard self.videoLibrary.wallpaperIndexSaveEpoch == epoch
                        && self.wallpapers.contains(where: { $0.id.utf8.elementsEqual(reference.sourceID.utf8) && self.normalizedPath($0.path) == normalized })
                        && !self.isLocalSourceFileInUse(request.url.path) else {
                        return WallpaperSourceFileDeletion.Outcome(sourceFileDeleted: false,
                            failureMessage: String(localized: "The library or playback state changed; the source file was not deleted"))
                    }
                    // The original playback admission is MainActor-isolated.
                    // Nothing can accept this source between this guard and unlink.
                    return prior ?? WallpaperSourceFileDeletion.unlinkPrepared(request)
                }
                let outcome = unlinked.succeeded && prior == nil
                    ? WallpaperSourceFileDeletion.synchronizeDirectory(after: request) : unlinked
                outcomes[key] = outcome
                results.append(.init(reference: reference, sourceURL: request.url, succeeded: outcome.succeeded,
                    sourceFileDeleted: outcome.sourceFileDeleted, failureMessage: outcome.failureMessage))
            }
            let report = WallpaperSourceDeletionResult(items: results)
            DispatchQueue.main.async { completion(report) }
        }
    }

    func isLocalSourceFileInUse(_ path: String) -> Bool {
        let path = normalizedPath(path)
        let tickets = [playbackSwitch.committed?.ticket, playbackSwitch.pending?.selection.ticket].compactMap { $0 }
            + playbackSwitch.cancellations.values.map(\.ticket) + playbackSwitch.retirements.values.map(\.ticket)
        return tickets.contains { ticket in
            switch switchSelections[ticket.id] {
            case .video(let wallpaper): return normalizedPath(wallpaper.path) == path
            case .systemStill(let url): return normalizedPath(url.path) == path
            default: return false
            }
        }
    }
}

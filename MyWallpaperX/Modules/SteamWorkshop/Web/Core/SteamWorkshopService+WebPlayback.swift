import Foundation

/// A reservation binds the original selection and renderer UUID before author IO begins.
@MainActor struct WebPlaybackProcessPreparation {
    let requestID: UUID
    let cancel: () -> Void
    let isCurrent: () -> Bool
    let submit: (ResolvedWebPlaybackContext, WallpaperEngine.WebRuntimeProfile, PlaybackResourceLifetime?) -> Bool
}

extension SteamWorkshopService {
    func prepareWebWallpaper(_ record: SteamWorkshopDownloadRecord, pending: WallpaperPlaybackSequence.Pending) -> Bool {
        guard let process = prepareWebPlaybackProcess?(pending) else {
            clearLaunchPending(matching: record.id)
            return false
        }
        // Admission may synchronously revoke the previous preparation.
        let launchGeneration = webLaunchIntentGeneration
        guard webLaunchEntryIsValid(for: record) else {
            clearLaunchPending(matching: record.id)
            downloadError = String(localized: "No playable HTML entry file found.")
            process.cancel()
            return false
        }
        cancelWebProcessPreparation = process.cancel
        webLaunchPreparationTask = Task { [weak self] in
            guard let self else { process.cancel(); return }
            defer {
                // A newer selection already cancelled this reservation.
                if webLaunchIntentGeneration == launchGeneration {
                    cancelWebProcessPreparation = nil
                    webLaunchPreparationTask = nil
                    process.cancel()
                }
            }
            let preparation = await prepareWebPlaybackContext(for: record)
            guard !Task.isCancelled, launchGeneration == self.webLaunchIntentGeneration else { return }
            guard process.isCurrent() else {
                clearLaunchPending(matching: record.id)
                return
            }
            guard let preparation else {
                clearLaunchPending(matching: record.id)
                downloadError = String(localized: "No playable HTML entry file found.")
                return
            }
            let profile = recommendedWebRuntimeProfile(for: preparation.descriptor)
            let accepted = process.submit(preparation.context, profile, preparation.resourceLifetime)
            guard launchGeneration == webLaunchIntentGeneration else { return }
            guard accepted else {
                clearLaunchPending(matching: record.id)
                return
            }
            statusMessage = String(localized: "Sent \(record.title) to the HTML Web wallpaper experiment host")
            scheduleLaunchPendingFallbackClear(recordID: record.id)
        }
        return true
    }
}

import Foundation

struct SteamWorkshopScenePlaybackRequest {
    let rootURL: URL
    let propertyOverrides: [String: SceneUserPropertyValue]
    let userPropertyTextures: [String: ScenePlaybackTextureReference]
    let recordID: String
    let resourceLifetime: PlaybackResourceLifetime?
    var source: ScenePlaybackSource? = nil
    var intentEpoch: UInt64? = nil
    var libraryPending: WallpaperPlaybackSequence.Pending? = nil
    var userShortcuts: ScenePlaybackShortcutConfiguration = .empty
    var presentation = ScenePlaybackPresentation()
}

extension SteamWorkshopService {
    @discardableResult
    func requestSceneRender(_ record: SteamWorkshopDownloadRecord, newSelection: Bool = true,
                            libraryPending: WallpaperPlaybackSequence.Pending? = nil) -> Bool {
        guard record.contentType == .scene else { return false }
        if newSelection && libraryPending == nil {
            requestLibraryPlayback?(WallpaperReference(provider: .steamWorkshop, sourceID: record.id))
            return false
        }
        let intent = prepareScenePlaybackIntent?(record.id, newSelection, libraryPending)
        guard let intent else { return false }

        let generation = webLaunchIntentGeneration
        let admission: SceneSourceAdmission
        do {
            admission = try sceneSourceAdmission(for: record)
        } catch {
            intent.cancel()
            clearLaunchPending(matching: record.id)
            downloadError = error.localizedDescription
            return false
        }
        let preset = SteamWorkshopScenePreset(record: record)
        let propertyOverrides = preset.values.merging(scenePropertyOverrides(for: record)) { _, user in user }
        withResolvedSceneTexturePropertyReferences(for: record) { [weak self] references in
            guard let self, self.webLaunchIntentGeneration == generation, intent.isCurrent() else { return }
            var request = SteamWorkshopScenePlaybackRequest(
                rootURL: admission.source.rootURL, propertyOverrides: propertyOverrides,
                userPropertyTextures: preset.textures.merging(references) { _, user in user },
                recordID: record.id,
                resourceLifetime: admission.resourceLifetime, source: admission.source,
                intentEpoch: intent.intentEpoch, libraryPending: libraryPending
            )
            request.userShortcuts = self.sceneShortcutConfiguration(for: record)
            request.presentation = self.scenePresentation(for: record)
            NotificationCenter.default.post(name: .steamWorkshopSceneReadyToRender,
                object: nil, userInfo: ["request": request])
        }
        statusMessage = String(localized: "Preparing \(record.title) in the background; the current wallpaper keeps playing")
        return true
    }
}

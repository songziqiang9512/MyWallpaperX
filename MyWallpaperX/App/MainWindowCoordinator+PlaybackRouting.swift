import AppKit

// Shell translates module events into product requests. Selection, activation,
// rollback and retirement belong to WallpaperManager's single transaction.
extension MainWindowCoordinator {
    static func configure(with manager: WallpaperManager) {
        wallpaperManager = manager
        guard observerTokens.isEmpty else { return }
        observerTokens.append(ImportedVideoPlaybackObserver.make(
            name: .pixabayVideoReadyToPlay, context: .pixabayPlayback, wallpaperManager: manager))
        observerTokens.append(ImportedVideoPlaybackObserver.make(
            name: .steamWorkshopVideoReadyToPlay, context: .steamPlayback, wallpaperManager: manager))
        observe(.steamWorkshopSceneReadyToRender) { notification in
            guard let request = notification.userInfo?["request"] as? SteamWorkshopScenePlaybackRequest else { return }
            SteamWorkshopService.shared.markLaunchPending(recordID: request.recordID)
            var load = ScenePlaybackLoadRequest(rootURL: request.rootURL,
                propertyOverrides: request.propertyOverrides, userPropertyTextures: request.userPropertyTextures,
                recordID: request.recordID)
            load.source = request.source
            load.userShortcuts = request.userShortcuts
            load.presentation = request.presentation
            manager.setSceneWallpaper(load, resourceLifetime: request.resourceLifetime, intentEpoch: request.intentEpoch,
                                      libraryPending: request.libraryPending)
        }
        observe(.sceneWallpaperLaunchStateDidChange) { notification in
            guard let state = notification.object as? SceneWallpaperLaunchState else { return }
            // Progress only: a Scene launched event is not a product commit.
            switch state.phase {
            case .accepted, .preparingModel, .preparingPrograms, .preparingResources, .preparingSurfaces:
                SteamWorkshopService.shared.statusMessage = String(localized: "\(state.message); the current wallpaper will keep playing")
            case .launched:
                SteamWorkshopService.shared.statusMessage = String(localized: "Scene surface started; waiting for the first frame")
            case .failed, .cancelled, .stopped: break
            }
        }
        observe(.wallpaperSwitchDidFail) { notification in
            SteamWorkshopService.shared.statusMessage = notification.userInfo?["message"] as? String ?? String(localized: "Wallpaper Switch Failed")
        }
        observe(.staticImageWallpaperReadyToApply) { notification in
            guard let url = notification.userInfo?["imageURL"] as? URL else { return }
            guard let image = SILService.shared.wallpapers.first(where: { $0.path.utf8.elementsEqual(url.path.utf8) }) else { return }
            _ = manager.requestLibraryPlayback(reference: .init(provider: .staticImageLibrary, sourceID: image.id))
        }

    }

    private static func observe(_ name: Notification.Name, handler: @escaping @MainActor (Notification) -> Void) {
        observerTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
            MainActor.assumeIsolated { handler(notification) }
        })
    }
}

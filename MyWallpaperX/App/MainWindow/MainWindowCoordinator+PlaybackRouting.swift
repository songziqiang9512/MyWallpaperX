import AppKit

// Shell translates module events into product requests. Selection, activation,
// rollback and retirement belong to WallpaperManager's single transaction.
extension MainWindowCoordinator {
    static func configure(with manager: WallpaperManager) {
        wallpaperManager = manager
        guard observerTokens.isEmpty else { return }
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
    }

    private static func observe(_ name: Notification.Name, handler: @escaping @MainActor (Notification) -> Void) {
        observerTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
            MainActor.assumeIsolated { handler(notification) }
        })
    }
}

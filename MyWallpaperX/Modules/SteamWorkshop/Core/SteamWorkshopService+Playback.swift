import AppKit
import Foundation

extension SteamWorkshopService {
    func revealItem(_ record: SteamWorkshopDownloadRecord) {
        if record.contentType == .web {
            FinderRevealCoordinator.shared.reveal([
                record.ownEntryHTMLURL ?? record.projectFileURL ?? record.folderURL
            ])
            return
        }
        FinderRevealCoordinator.shared.reveal([record.folderURL])
    }

    @discardableResult
    func setAsWallpaper(_ record: SteamWorkshopDownloadRecord,
                        libraryPending: WallpaperPlaybackSequence.Pending? = nil) -> Bool {
        guard let libraryPending else {
            requestLibraryPlayback?(WallpaperReference(provider: .steamWorkshop, sourceID: record.id))
            return false
        }
        // New selection revokes stale import autoplay before async preparation,
        // independently of the later visible-output handoff notification.
        ImportedVideoAutoplayGate.shared.invalidate()
        advanceWebLaunchIntentGeneration()
        markLaunchPending(recordID: record.id)
        guard record.status == .ready else {
            clearLaunchPending(matching: record.id)
            return false
        }
        if record.contentType == .scene {
            return requestSceneRender(record, libraryPending: libraryPending)
        }
        if let itemID = record.requiredWebDependencyID {
            clearLaunchPending(matching: record.id)
            let alert = makeAppAlert(
                title: String(localized: "Missing Dependencies"),
                message: String(localized: "“\(record.title)” is missing dependency \(itemID). You can play it again after the download finishes."),
                style: .warning,
                buttons: [String(localized: "Cancel"), String(localized: "Download Dependencies")]
            )
            presentAppAlert(alert, in: appModalHostWindow()) { [weak self] response in
                guard let self, response == .alertSecondButtonReturn else { return }
                self.requestMissingDependencyDownload(for: record)
            }
            return false
        }

        if record.contentType == .web {
            return prepareWebWallpaper(record, pending: libraryPending)
        }

        guard let videoURL = record.videoURL else {
            clearLaunchPending(matching: record.id)
            downloadError = String(localized: "No playable video file found.")
            return false
        }
        // The import retains the record and actual video version until completion.
        let resourceLifetime: PlaybackResourceLifetime?
        do {
            resourceLifetime = try libraryVersionLifetime(recordID: record.id, consumedRoots: [record.folderURL, videoURL])
        } catch {
            clearLaunchPending(matching: record.id)
            downloadError = error.localizedDescription
            return false
        }

        guard let admission = prepareVideoPlaybackIntent?(
            WallpaperReference(provider: .steamWorkshop, sourceID: record.id), libraryPending) else {
            clearLaunchPending(matching: record.id)
            downloadError = String(localized: "The video playback entry point isn’t ready yet.")
            return false
        }
        ImportedVideoPlaybackRequest(
            localURL: videoURL,
            admission: admission,
            resourceLifetime: resourceLifetime
        )
            .post(name: .steamWorkshopVideoReadyToPlay)
        statusMessage = String(localized: "Sent \(record.title) to the video library and prepared it for playback")
        scheduleLaunchPendingFallbackClear(recordID: record.id)
        return true
    }

    /// web/scene 用 recordID 归属通知清除 pending；video 没有 Steam
    /// identity 贯穿导入链，所以保留一次性兜底，且不让无归属旧通知
    /// 清除更新的点击。
    func scheduleLaunchPendingFallbackClear(recordID: String) {
        let generation = webLaunchIntentGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.webLaunchIntentGeneration == generation else { return }
            self.clearLaunchPending(matching: recordID)
        }
    }

    func installLaunchPendingObservers() {
        NotificationCenter.default.addObserver(
            forName: .sceneWallpaperLaunchStateDidChange, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      let state = notification.object
                        as? SceneWallpaperLaunchState else { return }
                switch state.phase {
                case .launched, .failed, .cancelled, .stopped:
                    guard let recordID = state.recordID else { return }
                    self.clearLaunchPending(matching: recordID)
                case .accepted, .preparingModel, .preparingPrograms,
                     .preparingResources, .preparingSurfaces:
                    break
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: .wallpaperRuntimeWillSwitch, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      let recordID = notification.userInfo?["recordID"]
                        as? String else { return }
                self.clearLaunchPending(matching: recordID)
            }
        }
    }

}

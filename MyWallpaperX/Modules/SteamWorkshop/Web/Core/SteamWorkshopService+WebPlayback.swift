import AppKit
import Combine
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
        // M0.5：点击即进入 pending（≤1 runloop turn 渲染加载态）。
        // 早退路径立即清除；scene 由 launch 终态清除；video/web 由
        // runtime 切换通知清除，1.5s 兜底防挂死。
        // 每次点击（含早退）递增代际：让在飞的 web 异步启动整体退役，
        // 见 web 分支的代际校验。
        advanceWebLaunchIntentGeneration()
        markLaunchPending(recordID: record.id)
        if record.contentType == .scene {
            guard record.status == .ready else {
                clearLaunchPending(matching: record.id)
                return false
            }
            return requestSceneRender(record, libraryPending: libraryPending)
        }
        if case let .missing(itemID) = record.dependencyStatus {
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

        // Start the empty renderer before validation/cache/resource preparation;
        // these stages already consume part of the click-to-play critical path.
        // Every early return below releases it without loading author content.
        let processPreparation = record.contentType == .web ? prepareWebPlaybackProcess?(libraryPending) : nil
        // The product intent callback inside preparation may synchronously
        // advance this owner. Sample only after that admission is complete.
        let launchGeneration = webLaunchIntentGeneration
        if record.contentType == .web && processPreparation == nil { return false }
        let requestID = processPreparation?.requestID ?? UUID()
        let cancelProcessPreparation = processPreparation?.cancel
        cancelWebProcessPreparation = cancelProcessPreparation
        var processPreparationTransferred = false
        defer {
            if !processPreparationTransferred {
                cancelProcessPreparation?()
                if webLaunchIntentGeneration == launchGeneration { cancelWebProcessPreparation = nil }
            }
        }
        guard canLaunchDownloadRecord(record) else {
            clearLaunchPending(matching: record.id)
            downloadError = record.contentType == .web
                ? String(localized: "The current WEB sample still has a runtime blocker, so it can’t be played directly yet.")
                : String(localized: "This item can’t be played right now.")
            return false
        }

        if record.contentType == .web {
            // Web preparation reads/scans in the background and returns the
            // same descriptor used to prepare the playback properties.
            // 代际校验：窗口内有更新的点击时本请求整体退役——成功通知与
            // 失败出口都不得覆盖新点击的 pending / 状态 / 最终壁纸。
            processPreparationTransferred = true
            webLaunchPreparationTask = Task { [weak self] in
                defer {
                    cancelProcessPreparation?()
                    if self?.webLaunchIntentGeneration == launchGeneration {
                        self?.cancelWebProcessPreparation = nil
                        self?.webLaunchPreparationTask = nil
                    }
                }
                guard let self else { return }
                let preparation = await self.prepareWebPlaybackContext(for: record)
                guard !Task.isCancelled, launchGeneration == self.webLaunchIntentGeneration else {
                    // 更新的点击已在 setAsWallpaper 入口同步 mark 过 pending
                    //（或已随早退自行清除），退役请求不触碰任何共享状态——
                    // 也不清 pending，避免同名重击时提前熄灭加载态。
                    return
                }
                guard processPreparation?.isCurrent() != false else {
                    self.clearLaunchPending(matching: record.id)
                    return
                }
                guard let preparation else {
                    self.clearLaunchPending(matching: record.id)
                    self.downloadError = String(localized: "No playable HTML entry file found.")
                    return
                }
                let playbackContext = preparation.context
                let runtimeProfile = self.recommendedWebRuntimeProfile(for: preparation.descriptor)
                let playbackResourceLifetime = preparation.resourceLifetime
                NotificationCenter.default.post(
                    name: .steamWorkshopWebWallpaperReadyToPlay,
                    object: nil,
                    userInfo: [
                        "requestID": requestID,
                        "libraryPending": libraryPending,
                        "intentEpoch": processPreparation?.intentEpoch as Any,
                        "recordID": record.id,
                        "entryURL": playbackContext.effectiveEntryURL,
                        "rootURL": playbackContext.effectiveRootURL,
                        "propertiesJSON": playbackContext.propertyPayloadJSON as Any,
                        "resourceGrants": playbackContext.resourceGrants,
                        "language": playbackContext.language,
                        "allowedNetworkHosts": playbackContext.allowedNetworkHosts,
                        "runtimeProfile": runtimeProfile,
                        "resourceLifetime": playbackResourceLifetime as Any
                    ]
                )
                self.statusMessage = String(localized: "Sent \(record.title) to the HTML Web wallpaper experiment host")
                self.scheduleLaunchPendingFallbackClear(recordID: record.id)
            }
            return true
        }

        // The Video import consumer retains this version until import finishes.
        let resourceLifetime: PlaybackResourceLifetime?
        do {
            resourceLifetime = try libraryVersionLifetime(for: record)
        } catch {
            clearLaunchPending(matching: record.id)
            downloadError = error.localizedDescription
            return false
        }

        guard let videoURL = record.videoURL else {
            clearLaunchPending(matching: record.id)
            downloadError = String(localized: "No playable video file found.")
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

    // MARK: - Launch pending（M0.5）

    /// web/scene 用 recordID 归属通知清除 pending；video 没有 Steam
    /// identity 贯穿导入链，所以保留一次性兜底，且不让无归属旧通知
    /// 清除更新的点击。
    private func scheduleLaunchPendingFallbackClear(recordID: String) {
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

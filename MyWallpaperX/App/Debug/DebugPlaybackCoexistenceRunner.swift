#if DEBUG
import AppKit
import CoreGraphics
import Foundation

@MainActor
enum DebugPlaybackCoexistenceRunner {
    private static let bundleNamespace = "com.songziqiang.MyWallpaperX.Debug.Coexistence"
    static let reservedBundleID: String? = {
        guard let bundleID = Bundle.main.bundleIdentifier,
              bundleID == bundleNamespace || bundleID.hasPrefix(bundleNamespace + ".") else { return nil }
        return bundleID
    }()
    private static let reportFlag = "--mwx-debug-coexistence-report"
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains(reportFlag) }
    static var hasIsolatedEnvironment: Bool {
        guard let bundleID = reservedBundleID, bundleID.count > bundleNamespace.count + 1 else { return false }
        return isRequested
            && !DebugWebPlaybackRunner.runsIsolatedWebWorkshopSample
            && !DebugScenePlaybackRunner.runsIsolatedSceneSample
            && !DebugSceneDaemonClientRunner.isRequested
            && !DebugSystemMediaRunner.isRequested
            && DebugWebPlaybackRunner.hasIsolatedProductEnvironment(bundleID: bundleID, reportFlag: reportFlag)
    }

    private struct Receipt {
        let selection: PlaybackSwitchTransaction.Selection
        let pid: Int32
        let evidence: [String: Any]
        let windows: [Int]
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static var sceneCapture: [String: Any]?

    static func prepareIfRequested() {
        guard isRequested else { return }
        let scene = SceneDaemonClient.shared
        // Use the existing child launch flag that includes clocks and window IDs in capture replies.
        scene.debugStartupPrefixObserver = { _ in }
        scene.debugStartupWireObserver = { _, _, _, payload in
            if let capture = payload["debugCapture"] as? [String: Any] { sceneCapture = capture }
        }
    }

    static func scheduleIfRequested() {
        guard isRequested, let rawReport = DebugScenePlaybackRunner.argumentValue(after: reportFlag) else { return }
        let report = URL(fileURLWithPath: rawReport)
        Task { @MainActor in
            // Deferred AppKit termination runs a nested loop while the library flushes.
            defer { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
            var result: [String: Any] = ["parentPID": ProcessInfo.processInfo.processIdentifier]
            do {
                try await run(
                    sceneID: DebugScenePlaybackRunner.argumentValue(after: "--mwx-debug-coexistence-scene"),
                    webID: DebugScenePlaybackRunner.argumentValue(after: "--mwx-debug-coexistence-web"),
                    phase: DebugScenePlaybackRunner.argumentValue(after: "--mwx-debug-coexistence-phase"),
                    directory: report.deletingLastPathComponent(), result: &result)
                result["passed"] = true
            } catch {
                result["passed"] = false
                result["failure"] = error.localizedDescription
                NSLog("MWX COEXISTENCE: %@", error.localizedDescription)
            }
            do {
                try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                    .write(to: report, options: .atomic)
            } catch {
                NSLog("MWX COEXISTENCE report: %@", error.localizedDescription)
            }
        }
    }

    private static func run(sceneID: String?, webID: String?, phase: String?, directory: URL,
                            result: inout [String: Any]) async throws {
        guard let sceneID, let webID, let workspace = MyWallpaperXApplication.libraryWorkspace,
              phase == "switch" || phase == "restore" || phase == "quality-import"
                || phase == "scene-reapply" || phase == "scene-selection-edit" || phase == "scene-reflection-in-place"
        else { throw Failure("invalid phase or product library unavailable") }
        let manager = WallpaperManager.shared
        let mux = PlaybackCommandMultiplexer.shared
        let scene = WallpaperReference(provider: .steamWorkshop, sourceID: sceneID)
        let web = WallpaperReference(provider: .steamWorkshop, sourceID: webID)
        var preference = PlaybackQualityPreference.defaults
        SceneQualityPreset.medium.apply(to: &preference)
        preference.webFrameRateMode = .followAnimationFrameRate
        let selectedFPS = preference.animationFrameRate.rawValue
        result["requestedFPS"] = selectedFPS

        if phase == "restore" {
            preference.scene.postProcessing = .disabled
            guard manager.settings.restorePlaybackOnLaunch, PlaybackQualityPreference.current == preference,
                  SceneQualityPreset.matching(preference) == nil else { throw Failure("restored quality request differs") }
            SteamWorkshopService.shared.performStartupLibraryReloadIfNeeded()
            let restored = try await receipt(for: scene, runtime: .scene, after: nil)
            guard mux.isUserPaused, mux.isPlaybackPaused else { throw Failure("restoration lost user's pause request") }
            result["restored"] = restored.evidence
            result["scene"] = try await scenePauseResume("restored", receipt: restored, fps: selectedFPS,
                initiallyPaused: true, directory: directory)
            return
        }

        guard manager.playbackSwitch.committed == nil, manager.playbackSwitch.pending == nil,
              SceneQualityPreset.matching(preference) == .medium else { throw Failure("fresh product was not idle") }
        var settings = manager.settings
        settings.restorePlaybackOnLaunch = true
        settings.multiDisplayEnabled = false
        settings.pauseWhenOtherAppFocused = false
        settings.pauseWhenOtherAppFullscreen = false
        settings.pauseWhenUnplugged = false
        settings.pauseWhenIdle = false
        settings.syncSystemWallpaper = false
        manager.settings = settings
        if phase == "scene-reflection-in-place" {
            preference.scene.reflections = .disabled
            preference.scene.shadows = .disabled
            if ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-reflection-hdr") {
                preference.scene.postProcessing = .ultra
            }
            if ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-reflection-auto-msaa2") {
                preference.scene.textures = .automatic
                preference.scene.antiAliasing = .msaa2
            }
        }
        mux.applyQualityPreference(preference)
        let workshop = SteamWorkshopService.shared
        workshop.reloadInstalledItems()
        guard await DebugWebPlaybackRunner.awaitInstalledRecord(sceneID, using: workshop)?.contentType == .scene,
              await DebugWebPlaybackRunner.awaitInstalledRecord(webID, using: workshop)?.contentType == .web
        else { throw Failure("installed fixtures unavailable") }
        if phase == "scene-reflection-in-place" {
            result["sceneReflectionInPlace"] = try await switchSceneReflection(scene, web: web,
                workspace: workspace, directory: directory)
            return
        }
        guard let videoURL = DebugVideoFixture.videoURL(named: "A"),
              let alternateVideoURL = DebugVideoFixture.videoURL(named: "B") else {
            throw Failure("debug videos unavailable")
        }
        manager.processImportedVideos(from: [videoURL, alternateVideoURL], presentingIn: nil,
                                      context: .library, presentsSummary: false)
        let video = try await wait("real video index") {
            manager.wallpapers.first { URL(fileURLWithPath: $0.path).standardizedFileURL == videoURL.standardizedFileURL }
        }
        let videoReference = WallpaperReference(provider: .videoLibrary, sourceID: video.id)
        if phase == "scene-reapply" {
            result["sceneReapply"] = try await reapplySceneQuality(scene, web: web, video: videoReference,
                workspace: workspace, directory: directory)
            return
        }
        if phase == "scene-selection-edit" {
            result["sceneSelectionEdit"] = try await editQualityDuringSceneSelection(scene, web: web,
                video: videoReference, workspace: workspace, directory: directory)
            return
        }
        let importsQuality = phase == "quality-import"
        let references: [(String, WallpaperReference, WallpaperRuntimeKind)] = [
            ("scene-in", scene, .scene), ("web", web, .web), ("video", videoReference, .video), ("scene-back", scene, .scene)
        ]
        var previous: Receipt?
        var rows: [[String: Any]] = []
        for (label, reference, runtime) in importsQuality ? references.dropLast() : references[...] {
            if importsQuality && runtime == .video {
                let view = workspace.presentation
                guard view.switchPage(.videos) else { throw Failure("Videos page unavailable for import") }
                var query = view.queryState
                query.sort = .name
                query.ascending = true
                guard view.setQueryState(query) else { throw Failure("Video name order unavailable") }
                _ = try await wait("multiple indexed Videos entries") {
                    let items = view.queryResult.items
                    return items.count > 1 && items.contains { $0.reference == reference } ? items.count : nil
                }
                workspace.play(reference)
            } else {
                workspace.requestSingle(reference)
            }
            let current = try await receipt(for: reference, runtime: runtime, after: previous)
            rows.append(current.evidence)
            result["switches"] = rows
            if importsQuality {
                result["import-\(runtime.rawValue)"] = try await qualityImport(runtime, receipt: current,
                    presentation: workspace.presentation, directory: directory)
                previous = current
                continue
            }
            switch runtime {
            case .scene:
                result[label] = try await scenePauseResume(label, receipt: current, fps: selectedFPS,
                    initiallyPaused: false, directory: directory)
            case .web, .video:
                if runtime == .video, WallpaperEngine.shared.currentContentPath != video.path {
                    throw Failure("video selected a different input")
                }
                try await captureMotion(label, receipt: current, directory: directory)
            case .systemStill: break
            }
            previous = current
        }
        if importsQuality {
            guard references.dropLast().allSatisfy({ (result["import-\($0.2.rawValue)"] as? [String: Any])?["preserved"] as? Bool == true })
            else { throw Failure("quality import interrupted active playback") }
            return
        }
        preference.scene.postProcessing = .disabled
        mux.applyQualityPreference(preference)
        mux.dispatch(.pause)
        guard PlaybackQualityPreference.current == preference, mux.isUserPaused,
              SceneQualityPreset.matching(preference) == nil else { throw Failure("custom quality or pause not retained") }
        result["savedPaused"] = true
    }

    private static func selectQualitySettings(in window: NSWindow) throws -> (root: NSView, settings: AppKitSettingsContainerView) {
        guard let root = window.contentView,
              let settings = findView(in: root, matching: { $0 as? AppKitSettingsContainerView }),
              let sidebar = findView(in: root, matching: { view -> NSTableView? in
                  guard let table = view as? NSTableView, table.column(withIdentifier: .init("SettingsCategory")) >= 0
                  else { return nil }
                  return table
              }),
              let row = AppSettingsSection.allCases.firstIndex(of: .quality), row < sidebar.numberOfRows else {
            throw Failure("native Scene quality category unavailable")
        }
        sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        guard sidebar.selectedRow == row, settings.visibleSection == .quality else {
            throw Failure("native Scene quality category unavailable")
        }
        return (root, settings)
    }

    private static func findView<View: NSView>(in view: NSView, matching: (NSView) -> View?) -> View? {
        if let match = matching(view) { return match }
        for child in view.subviews {
            if let match = findView(in: child, matching: matching) { return match }
        }
        return nil
    }

    private static func editQualityDuringSceneSelection(_ scene: WallpaperReference, web: WallpaperReference,
                                                        video: WallpaperReference, workspace: WallpaperLibraryWorkspace,
                                                        directory: URL) async throws -> [String: Any] {
        let manager = WallpaperManager.shared
        let daemon = SceneDaemonClient.shared
        let controller = SettingsWindowController.shared
        let edit = DebugScenePlaybackRunner.argumentValue(after: "--mwx-debug-scene-selection-edit") ?? "cold"
        let initialFPS = PlaybackQualityPreference.current.animationFrameRate.rawValue
        controller.showWindow()
        defer { controller.window?.close() }
        guard let window = controller.window else { throw Failure("native settings window unavailable") }
        let (root, settings) = try selectQualitySettings(in: window)
        workspace.requestSingle(video)
        let initial = try await receipt(for: video, runtime: .video, after: nil)
        try await capture("selection-edit-video", receipt: initial, directory: directory)
        guard workspace.presentation.switchPage(.downloads) else { throw Failure("Downloads page unavailable") }
        _ = try await wait("Scene and Web in Downloads") {
            let references = workspace.presentation.queryResult.items.map(\.reference)
            return references.contains(scene) && references.contains(web) ? true : nil
        }
        let popup = settings.scenePostProcessingPopup
        popup.scrollToVisible(popup.bounds)
        root.layoutSubtreeIfNeeded()
        let selected = popup.indexOfItem(withRepresentedObject: ScenePostProcessingMode.disabled.rawValue)
        guard selected >= 0, popup.visibleRect.height > 0 else { throw Failure("post-processing input unavailable") }

        let previousObserver = daemon.debugStartupObserver
        let previousWireObserver = daemon.debugStartupWireObserver
        let previousPrefixObserver = daemon.debugStartupPrefixObserver
        defer {
            daemon.debugStartupObserver = previousObserver
            daemon.debugStartupWireObserver = previousWireObserver
            daemon.debugStartupPrefixObserver = previousPrefixObserver
        }
        var prepared: [[String: Any]] = []
        var presented: [String] = []
        var finalized: [String] = []
        var didSave = false
        var markerRetained = false
        var originalSnapshot: WallpaperPlaybackSequence.Snapshot?
        var portableImport: Task<Bool, Error>?
        daemon.debugStartupPrefixObserver = { observation in
            previousPrefixObserver?(observation)
            guard edit == "portable", observation.phase == .loadEnqueueAttempted, portableImport == nil else { return }
            portableImport = Task {
                try await importQuality(["sceneTextureQuality": SceneTextureQuality.performance.rawValue],
                    to: directory.appendingPathComponent("selection-quality-import.json"))
                return prepared.isEmpty && manager.playbackSwitch.pending?.phase == .preparing
                    && manager.playbackSwitch.pending?.selection.ticket.id == observation.ticketID
            }
        }
        daemon.debugStartupObserver = { observation in
            previousObserver?(observation)
            if observation.phase == .parentFinalized { finalized.append(observation.requestID.uuidString) }
            guard observation.phase == .prepared, let pending = manager.playbackSwitch.pending,
                  pending.phase == .preparing, pending.selection.ticket.runtime == .scene,
                  let quality = daemon.pendingSwitchExecution?.preparationQuality else { return }
            let windows = onscreenWindows(requireVisibleAlpha: true)
            prepared.append([
                "request": observation.requestID.uuidString, "ticket": pending.selection.ticket.id.uuidString,
                "postProcessing": quality.postProcessing.rawValue,
                "textureQuality": quality.textures.rawValue,
                "videoRetained": manager.playbackSwitch.committed == initial.selection
                    && initial.windows.allSatisfy { windows[$0] == initial.pid },
            ])
            guard prepared.count == 1 else { return }
            originalSnapshot = manager.libraryPlaybackSequence.pending?.proposal.snapshot
            let hadMarker = SteamWorkshopService.shared.isLaunchPending(scene.sourceID)
            if edit == "fps" {
                let control = settings.sceneFPSControl
                control.integerValue = 25
                didSave = control.sendAction(control.action, to: control.target)
                    && PlaybackQualityPreference.current.animationFrameRate.rawValue == 25
            } else if edit == "cold" {
                popup.selectItem(at: selected)
                didSave = popup.sendAction(popup.action, to: popup.target)
                    && PlaybackQualityPreference.current.scene.postProcessing == .disabled
            }
            markerRetained = hadMarker && SteamWorkshopService.shared.isLaunchPending(scene.sourceID)
        }
        daemon.debugStartupWireObserver = { generation, pid, uptime, payload in
            previousWireObserver?(generation, pid, uptime, payload)
            if payload["event"] as? String == "firstFramePresented", let request = payload["requestID"] as? String {
                presented.append(request)
            }
        }
        workspace.play(scene)
        let current = try await receipt(for: scene, runtime: .scene, after: initial)
        let importedWhilePreparing = try await portableImport?.value ?? false
        if edit == "portable" { didSave = PlaybackQualityPreference.current.scene.textures == .performance }
        let expectedFPS = edit == "fps" ? 25 : initialFPS
        let cadence = try await wait("Scene cadence after selection") {
            daemon.activeAnimationCadence.flatMap { $0.requestedFPS.rawValue == expectedFPS ? $0 : nil }
        }
        let capture = try await captureScene("selection-edit-scene", receipt: current, directory: directory)
        settings.refreshFromState()
        let sequence = manager.libraryPlaybackSequence.committed?.snapshot
        return [
            "committed": current.evidence, "prepared": prepared, "finalized": finalized, "presented": presented,
            "saved": didSave, "capture": capture,
            "applied": daemon.activePreparedRenderQuality?.postProcessing.rawValue ?? "",
            "appliedTextures": daemon.activePreparedRenderQuality?.textures.rawValue ?? "",
            "importedWhilePreparing": importedWhilePreparing,
            "markerRetained": markerRetained, "effectiveFPS": cadence.effectiveFPS,
            "pendingQualityVisible": !settings.reapplySceneQualityButton.isHiddenOrHasHiddenAncestor,
            "sameSelectionSnapshot": originalSnapshot == sequence && sequence?.source == .page(.downloads),
        ]
    }

    private static func reapplySceneQuality(_ scene: WallpaperReference, web: WallpaperReference,
                                            video: WallpaperReference, workspace: WallpaperLibraryWorkspace,
                                            directory: URL) async throws -> [String: Any] {
        let manager = WallpaperManager.shared
        let mux = PlaybackCommandMultiplexer.shared
        let daemon = SceneDaemonClient.shared
        let controller = SettingsWindowController.shared
        controller.showWindow()
        defer { controller.window?.close() }
        guard let window = controller.window else { throw Failure("native settings window unavailable") }
        let (root, settings) = try selectQualitySettings(in: window)
        guard settings.reapplySceneQualityButton.isHiddenOrHasHiddenAncestor, workspace.presentation.switchPage(.downloads)
        else { throw Failure("native Scene quality control or Downloads page unavailable") }
        _ = try await wait("Scene and Web in Downloads") {
            let references = workspace.presentation.queryResult.items.map(\.reference)
            return references.contains(scene) && references.contains(web) ? true : nil
        }
        workspace.play(scene)
        let initial = try await receipt(for: scene, runtime: .scene, after: nil)
        let originalQuality = PlaybackQualityPreference.current.scene.preparationQuality
        guard let original = manager.libraryPlaybackSequence.committed?.snapshot,
              original.source == .page(.downloads), original.entries.count > 1,
              daemon.activePreparedRenderQuality == originalQuality,
              originalQuality.postProcessing == .enabled, originalQuality.textures == .full,
              settings.reapplySceneQualityButton.isHiddenOrHasHiddenAncestor else {
            throw Failure("Scene did not start with the original quality or library scope")
        }

        let post = settings.scenePostProcessingPopup
        let texture = settings.sceneTextureQualityPopup
        func choose(_ value: String, in popup: NSPopUpButton) -> Bool {
            let index = popup.indexOfItem(withRepresentedObject: value)
            guard index >= 0 else { return false }
            popup.selectItem(at: index)
            return popup.sendAction(popup.action, to: popup.target)
        }
        func windowsStillOwnOutput(_ receipt: Receipt) -> Bool {
            let visible = onscreenWindows(requireVisibleAlpha: true)
            return receipt.windows.allSatisfy { visible[$0] == receipt.pid }
        }

        root.layoutSubtreeIfNeeded()
        post.scrollToVisible(post.bounds)
        root.layoutSubtreeIfNeeded()
        guard post.visibleRect.width + 1 >= post.intrinsicContentSize.width, post.visibleRect.height > 0 else {
            throw Failure("Scene post-processing control was clipped")
        }
        try await captureWindow("settings-reapply", id: window.windowNumber, directory: directory)
        mux.dispatch(.pause)
        try await Task.sleep(for: .milliseconds(350))
        let before = try await captureScene("scene-reapply-before", receipt: initial, directory: directory)
        var intermediateQuality = originalQuality
        intermediateQuality.postProcessing = .disabled
        var finalQuality = intermediateQuality
        finalQuality.textures = .performance
        var abandonedQuality = finalQuality
        abandonedQuality.textures = .full

        let observer = daemon.debugStartupObserver
        let wireObserver = daemon.debugStartupWireObserver
        let prefixObserver = daemon.debugStartupPrefixObserver
        defer {
            daemon.debugStartupObserver = observer
            daemon.debugStartupWireObserver = wireObserver
            daemon.debugStartupPrefixObserver = prefixObserver
        }
        var loads: [String] = []
        var prepared: [SceneDaemonStartupObservation] = []
        var finalized: [String] = []
        var presented: [String] = []
        var oldWindowSamples: [[String: Any]] = []
        var newPresentationUptime: Double?
        var originalCommittedAtPresentation = false
        var supersedingEditSaved = false
        var revertingToApplied = false
        var revertedEditSaved = false
        func sampleOriginalWindows(at phase: String) {
            let visible = windowsStillOwnOutput(initial)
            let uptime = ProcessInfo.processInfo.systemUptime * 1_000
            oldWindowSamples.append(["phase": phase, "uptimeMs": uptime,
                "visible": visible,
                "committed": manager.playbackSwitch.committed == initial.selection])
        }
        daemon.debugStartupPrefixObserver = { observation in
            prefixObserver?(observation)
            if observation.phase == .loadEnqueueAttempted, let request = observation.requestID {
                loads.append(request.uuidString)
            }
        }
        daemon.debugStartupWireObserver = { generation, pid, uptime, payload in
            wireObserver?(generation, pid, uptime, payload)
            guard let request = payload["requestID"] as? String else { return }
            switch payload["event"] as? String {
            case "launchStateChanged":
                if prepared.count == 2, request == prepared[1].requestID.uuidString,
                   payload["phase"] as? String == "launched", newPresentationUptime == nil {
                    sampleOriginalWindows(at: "latest-launched")
                }
            case "firstFramePresented":
                presented.append(request)
                if prepared.count == 2, request == prepared[1].requestID.uuidString {
                    newPresentationUptime = payload["uptimeMs"] as? Double
                    originalCommittedAtPresentation = manager.playbackSwitch.committed == initial.selection
                }
            default: break
            }
        }
        daemon.debugStartupObserver = { observation in
            observer?(observation)
            switch observation.phase {
            case .parentFinalized:
                finalized.append(observation.requestID.uuidString)
            case .prepared:
                prepared.append(observation)
                if prepared.count == 1,
                   daemon.pendingSwitchExecution?.preparationQuality == intermediateQuality {
                    sampleOriginalWindows(at: "superseded-prepared")
                    supersedingEditSaved = choose(SceneTextureQuality.performance.rawValue, in: texture)
                        && PlaybackQualityPreference.current.scene.preparationQuality == finalQuality
                } else if prepared.count == 2,
                          daemon.pendingSwitchExecution?.preparationQuality == finalQuality {
                    sampleOriginalWindows(at: "latest-prepared")
                } else if revertingToApplied, prepared.count == 3,
                          daemon.pendingSwitchExecution?.preparationQuality == abandonedQuality {
                    revertedEditSaved = choose(SceneTextureQuality.performance.rawValue, in: texture)
                        && PlaybackQualityPreference.current.scene.preparationQuality == finalQuality
                }
            }
        }

        let manualRetry = ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-reapply-manual")
        if manualRetry {
            try await importQuality(["scenePostProcessingMode": ScenePostProcessingMode.disabled.rawValue],
                                    to: directory.appendingPathComponent("scene-reapply-import.json"))
            // The Settings sheet refreshes its controls when the import finishes.
            settings.refreshFromState()
            let button = settings.reapplySceneQualityButton
            _ = try await wait("pending Scene quality button after portable import") {
                !button.isHiddenOrHasHiddenAncestor && button.isEnabled ? true : nil
            }
            button.scrollToVisible(button.bounds)
            root.layoutSubtreeIfNeeded()
            try await captureWindow("settings-reapply-pending", id: window.windowNumber, directory: directory)
            guard PlaybackQualityPreference.current.scene.preparationQuality == intermediateQuality,
                  daemon.activePreparedRenderQuality == originalQuality, loads.isEmpty,
                  manager.playbackSwitch.committed == initial.selection, manager.playbackSwitch.pending == nil,
                  windowsStillOwnOutput(initial), mux.isUserPaused else {
                throw Failure("portable cold quality did not preserve the original Scene before manual retry")
            }
            button.performClick(nil)
        } else {
            guard choose(ScenePostProcessingMode.disabled.rawValue, in: post),
                  PlaybackQualityPreference.current.scene.preparationQuality == intermediateQuality else {
                throw Failure("native post-processing action did not save the cold change")
            }
        }
        let latest = try await receipt(for: scene, runtime: .scene, after: initial)
        guard let superseded = prepared.first, prepared.count == 2, supersedingEditSaved,
              let expectedPresentation = newPresentationUptime, originalCommittedAtPresentation,
              let latestRequest = latest.evidence["request"] as? String,
              latestRequest == prepared[1].requestID.uuidString,
              latest.selection.ticket.id == prepared[1].ticketID,
              superseded.requestID != prepared[1].requestID,
              presented == [latestRequest], finalized == [latestRequest],
              loads == prepared.map({ $0.requestID.uuidString }),
              daemon.activePreparedRenderQuality == finalQuality else {
            let committedSuperseded = daemon.activePreparedRenderQuality == intermediateQuality
            throw Failure("latest Scene quality did not commit: loaded \(loads.count), presented \(presented.count), "
                          + "finalized \(finalized.count), newer saved \(supersedingEditSaved), "
                          + "superseded quality committed \(committedSuperseded)")
        }
        let oldSamplesBeforePresent = oldWindowSamples.filter {
            guard let phase = $0["phase"] as? String, phase.hasSuffix("-prepared") else { return false }
            return ($0["uptimeMs"] as? Double ?? .infinity) < expectedPresentation
        }
        guard oldSamplesBeforePresent.contains(where: { $0["phase"] as? String == "superseded-prepared" }),
              oldSamplesBeforePresent.contains(where: { $0["phase"] as? String == "latest-prepared" }),
              oldSamplesBeforePresent.allSatisfy({ $0["visible"] as? Bool == true && $0["committed"] as? Bool == true }) else {
            throw Failure("original Scene window or selection disappeared before the latest presentation")
        }
        guard let session = manager.libraryPlaybackSequence.committed,
              session.ticket == latest.selection.ticket, session.snapshot == original,
              mux.isUserPaused else {
            throw Failure("automatic Scene quality change lost its playback scope or pause intent")
        }
        _ = try await wait("no pending Scene quality after adoption") {
            settings.reapplySceneQualityButton.isHiddenOrHasHiddenAncestor ? true : nil
        }
        try await captureWindow("settings-reapply-applied", id: window.windowNumber, directory: directory)
        let after = try await captureScene("scene-reapply-after", receipt: latest, directory: directory)
        try await Task.sleep(for: .milliseconds(350))
        let still = try await captureScene("scene-reapply-still", receipt: latest, directory: directory)
        guard after["sceneTime"] as? Double == 0, still["isPlaybackPaused"] as? Bool == true,
              still["isFrameDriverActive"] as? Bool == false,
              still["sceneTime"] as? Double == after["sceneTime"] as? Double,
              still["sessionID"] as? String != before["sessionID"] as? String else {
            throw Failure("automatically reapplied Scene did not keep the new session paused")
        }

        revertingToApplied = true
        guard choose(SceneTextureQuality.full.rawValue, in: texture) else {
            throw Failure("native texture action did not start the return-to-applied scenario")
        }
        _ = try await wait("return to applied quality settles without replacement") {
            revertedEditSaved && manager.playbackSwitch.pending == nil && manager.playbackSwitch.cancellations.isEmpty
                && daemon.pendingSwitchTicket == nil && settings.reapplySceneQualityButton.isHiddenOrHasHiddenAncestor ? true : nil
        }
        let rate = settings.sceneFPSControl
        rate.integerValue = 25
        guard rate.sendAction(rate.action, to: rate.target) else { throw Failure("native frame rate action unavailable") }
        let cadence = try await wait("Scene hot frame-rate change on the same execution") {
            daemon.activeAnimationCadence.flatMap { $0.requestedFPS.rawValue == 25 ? $0 : nil }
        }
        let reverted = try await captureScene("scene-reapply-reverted", receipt: latest, directory: directory)
        guard prepared.count == 3, loads == prepared.map({ $0.requestID.uuidString }),
              presented == [latestRequest], finalized == [latestRequest],
              daemon.activeSwitchTicket == latest.selection.ticket, daemon.activePreparedRenderQuality == finalQuality,
              cadence.effectiveFPS == 25, windowsStillOwnOutput(latest), mux.isUserPaused,
              reverted["sessionID"] as? String == still["sessionID"] as? String,
              reverted["sceneTime"] as? Double == still["sceneTime"] as? Double,
              reverted["isFrameDriverActive"] as? Bool == false else {
            throw Failure("return-to-applied or hot edit disturbed the adopted Scene")
        }

        mux.dispatch(.resume)
        try await Task.sleep(for: .milliseconds(500))
        let resumed = try await captureScene("scene-reapply-resumed", receipt: latest, directory: directory)
        guard let frozen = still["sceneTime"] as? Double, let time = resumed["sceneTime"] as? Double,
              time > frozen, resumed["isFrameDriverActive"] as? Bool == true else {
            throw Failure("automatically reapplied Scene clock did not resume")
        }

        var previous = latest
        for (reference, kind) in [(web, WallpaperRuntimeKind.web), (video, .video)] {
            workspace.requestSingle(reference)
            previous = try await receipt(for: reference, runtime: kind, after: previous)
            let mode: ScenePostProcessingMode = kind == .web ? .enabled : .disabled
            guard choose(mode.rawValue, in: post),
                  PlaybackQualityPreference.current.scene.postProcessing == mode,
                  settings.reapplySceneQualityButton.isHiddenOrHasHiddenAncestor,
                  manager.playbackSwitch.pending == nil, manager.playbackSwitch.committed == previous.selection,
                  windowsStillOwnOutput(previous) else {
                throw Failure("a Scene quality edit interrupted or reloaded \(kind.rawValue)")
            }
        }
        guard loads.count == 3, presented == [latestRequest], finalized == [latestRequest] else {
            throw Failure("a non-Scene quality edit started another Scene candidate")
        }
        return ["before": before, "after": after, "still": still, "reverted": reverted, "resumed": resumed,
                "original": initial.evidence, "latest": latest.evidence, "entryCount": original.entries.count,
                "manualRetryAfterImport": manualRetry,
                "preparedRequests": loads, "presentedRequests": presented, "finalizedRequests": finalized,
                "oldWindowSamples": oldSamplesBeforePresent, "latestPresentationUptimeMs": expectedPresentation,
                "previousCommittedAtPresentation": originalCommittedAtPresentation,
                "requestedFPSAfterHotEdit": cadence.requestedFPS.rawValue, "nonSceneActionsPreserved": true,
                "control": ["language": Bundle.main.preferredLocalizations.first ?? "",
                            "title": post.titleOfSelectedItem ?? "",
                            "visibleWidth": Double(post.visibleRect.width),
                            "intrinsicWidth": Double(post.intrinsicContentSize.width)]]
    }

    private static func importQuality(_ fields: [String: Any], to file: URL) async throws {
        guard let coordinator = MyWallpaperXApplication.personalSettings, coordinator.allowsEditing else {
            throw Failure("product import owner unavailable")
        }
        try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 8, "exportedAt": "2026-01-01T00:00:00Z",
            "preferences": fields, "sources": [], "collections": ["libraryExclusionStates": []]
        ]).write(to: file)
        _ = try await coordinator.importPersonalSettings(from: file)
    }

    private static func qualityImport(_ runtime: WallpaperRuntimeKind, receipt: Receipt,
                                      presentation: WallpaperLibraryPresentation, directory: URL) async throws -> [String: Any] {
        let mux = PlaybackCommandMultiplexer.shared
        let scene = SceneDaemonClient.shared
        let isScene = runtime == .scene
        let isWeb = runtime == .web
        let fps: Int
        switch runtime {
        case .scene: fps = 25
        case .web: fps = 30
        case .video: fps = 24
        case .systemStill: throw Failure("quality import requires an active dynamic engine")
        }
        let label = "\(runtime.rawValue)-import"
        let isVideo = runtime == .video
        let videoPath = WallpaperEngine.shared.currentContentPath
        let videoOrder = isVideo ? presentation.queryResult.items.map(\.reference.sourceID) : []
        let videoSequence = isVideo ? WallpaperManager.shared.libraryPlaybackSequence.committed?.snapshot : nil
        if isVideo {
            guard videoSequence?.source == .page(.videos), videoSequence?.sourceQuery?.sort == .name,
                  videoSequence?.sourceQuery?.ascending == true,
                  videoSequence?.entries.map(\.reference.sourceID) == videoOrder else {
                throw Failure("active Video sequence did not capture the ascending page")
            }
        }
        let before: [String: Any]
        if isScene {
            before = try await captureScene(label + "-before", receipt: receipt, directory: directory)
        } else {
            before = [:]
            try await capture(label + "-before", receipt: receipt, directory: directory)
        }
        if isWeb { mux.dispatch(.pause) }
        defer { if isWeb && mux.isUserPaused { mux.dispatch(.resume) } }
        let file = directory.appendingPathComponent(label + ".json")
        var fields: [String: Any] = [isWeb ? "playbackPerformanceProfile" : "animationFramesPerSecond": fps]
        if isScene { fields["sceneTextureQuality"] = SceneTextureQuality.performance.rawValue }
        if isVideo { fields["videoLibrarySort"] = ["mode": "name", "ascending": false] }
        try await importQuality(fields, to: file)
        let applied = PlaybackQualityPreference.current
        guard applied.animationFrameRate.rawValue == fps,
              !isScene || applied.scene.textures == .performance else { throw Failure("portable quality was not saved") }
        let onscreen = onscreenWindows()
        let preserved = WallpaperManager.shared.playbackSwitch.committed == receipt.selection
            && receipt.windows.allSatisfy { onscreen[$0] == receipt.pid }
        var result: [String: Any] = ["savedFPS": fps, "preserved": preserved, "identity": receipt.evidence]
        if isVideo {
            let sorted = presentation.queryResult.items.map(\.reference.sourceID)
            guard try presentation.videoSortPreference() == .init(mode: .name, ascending: false),
                  sorted == Array(videoOrder.reversed()) else { throw Failure("imported Videos order did not reverse") }
            result["orderBefore"] = videoOrder
            result["orderAfter"] = sorted
        }
        guard preserved else { return result }
        if isVideo {
            let sequence = WallpaperManager.shared.libraryPlaybackSequence.committed?.snapshot
            guard videoPath != nil, WallpaperEngine.shared.currentContentPath == videoPath,
                  sequence?.sourceQuery == videoSequence?.sourceQuery,
                  sequence?.entries.map(\.reference.sourceID) == videoOrder else {
                throw Failure("Videos sort import changed the active file or captured playback order")
            }
            result["playbackOrder"] = videoOrder
        }
        if isScene {
            let cadence = try await wait("imported Scene cadence") {
                scene.activeAnimationCadence.flatMap { $0.requestedFPS.rawValue == fps ? $0 : nil }
            }
            let after = try await captureScene(label + "-after", receipt: receipt, directory: directory)
            guard cadence.effectiveFPS == Double(fps),
                  let start = before["sceneTime"] as? Double, let end = after["sceneTime"] as? Double,
                  end > start, before["sessionID"] as? String == after["sessionID"] as? String else {
                throw Failure("live Scene did not preserve its session and clock")
            }
            result["sceneBefore"] = before
            result["sceneAfter"] = after
            result["effectiveFPS"] = cadence.effectiveFPS
        } else {
            if isWeb {
                guard mux.isPlaybackPaused, mux.isUserPaused else { throw Failure("quality import cleared the Web pause") }
                mux.dispatch(.resume)
            }
            try await Task.sleep(for: .milliseconds(550))
            try await capture(label + "-after", receipt: receipt, directory: directory)
        }
        return result
    }

    private static func receipt(for reference: WallpaperReference, runtime: WallpaperRuntimeKind,
                                after previous: Receipt?) async throws -> Receipt {
        let manager = WallpaperManager.shared
        let engine = WallpaperEngine.shared
        let scene = SceneDaemonClient.shared
        guard let web = engine.dedicatedWebHostAdapter as? WebDaemonHostAdapter else {
            throw Failure("product Web daemon adapter unavailable")
        }
        return try await wait("finalized \(runtime.rawValue) \(reference.sourceID)") {
            guard let current = manager.playbackSwitch.committed, let execution = current.executionID,
                  current.ticket.runtime == runtime, current.ticket != previous?.selection.ticket,
                  current.executionID != previous?.selection.executionID,
                  manager.libraryPlaybackSequence.committed?.ticket == current.ticket,
                  manager.libraryPlaybackSequence.committed?.reference == reference,
                  manager.playbackSwitch.retirements.isEmpty else { return nil }
            let onscreen = onscreenWindows()
            guard previous?.windows.allSatisfy({ onscreen[$0] == nil }) != false else { return nil }
            let pid: Int32
            let request: String
            switch runtime {
            case .scene:
                guard scene.activeRecordID == reference.sourceID, scene.activeSwitchTicket == current.ticket,
                      let id = scene.activeRequestID, let activePID = scene.debugProcessIdentifier,
                      engine.activeVideoExecution == nil, web.activeRequest == nil else { return nil }
                (pid, request) = (activePID, id.uuidString)
            case .web:
                guard let open = web.activeRequest, open.recordID == reference.sourceID,
                      let activePID = web.debugActiveProcessIdentifier, scene.activeIntent == nil,
                      engine.activeVideoExecution == nil else { return nil }
                (pid, request) = (activePID, open.id.uuidString)
            case .video:
                guard let active = engine.activeVideoExecution, active.id == execution, active.finalized,
                      let display = active.sessions.values.first, let id = display.latestFinalizedPlayRequestID,
                      id == active.requests[display.displayID],
                      scene.activeIntent == nil, web.activeRequest == nil else { return nil }
                (pid, request) = (display.process.processIdentifier, String(id))
            case .systemStill: return nil
            }
            let windows = onscreen.filter { $0.value == pid }.map(\.key).sorted()
            guard !windows.isEmpty else { return nil }
            return Receipt(selection: current, pid: pid, evidence: ["runtime": runtime.rawValue,
                "reference": reference.sourceID, "ticket": current.ticket.id.uuidString,
                "epoch": current.ticket.epoch, "execution": execution.uuidString,
                "request": request, "pid": pid, "windows": windows], windows: windows)
        }
    }

    private static func scenePauseResume(_ label: String, receipt: Receipt, fps: Int,
                                         initiallyPaused: Bool, directory: URL) async throws -> [String: Any] {
        let scene = SceneDaemonClient.shared
        let mux = PlaybackCommandMultiplexer.shared
        let cadence = try await wait("Scene cadence") { scene.activeAnimationCadence }
        guard cadence.requestedFPS.rawValue == fps, cadence.effectiveFPS == Double(fps) else {
            throw Failure("Scene did not adopt the requested cadence on this display")
        }
        if !initiallyPaused { mux.dispatch(.pause) }
        try await Task.sleep(for: .milliseconds(300))
        let first = try await captureScene(label + "-paused", receipt: receipt, directory: directory)
        try await Task.sleep(for: .milliseconds(400))
        let still = try await captureScene(label + "-still", receipt: receipt, directory: directory)
        guard let frozen = first["sceneTime"] as? Double, still["sceneTime"] as? Double == frozen,
              first["isPlaybackPaused"] as? Bool == true, still["isPlaybackPaused"] as? Bool == true,
              still["isFrameDriverActive"] as? Bool == false else { throw Failure("Scene clock did not freeze") }
        mux.dispatch(.resume)
        try await Task.sleep(for: .milliseconds(500))
        let resumed = try await captureScene(label + "-resumed", receipt: receipt, directory: directory)
        guard resumed["isPlaybackPaused"] as? Bool == false, resumed["isFrameDriverActive"] as? Bool == true,
              let time = resumed["sceneTime"] as? Double, time > frozen else { throw Failure("Scene clock did not resume") }
        return ["requestedFPS": fps, "effectiveFPS": cadence.effectiveFPS, "paused": first,
            "still": still, "resumed": resumed]
    }

    private static func switchSceneReflection(_ scene: WallpaperReference, web: WallpaperReference,
                                              workspace: WallpaperLibraryWorkspace, directory: URL) async throws -> [String: Any] {
        let expected = DebugScenePlaybackRunner.argumentValue(after: "--mwx-debug-scene-reflection-use")
        guard let expected, let enabledUse = SceneReflectionUse(rawValue: expected),
              enabledUse == .live || enabledUse == .inactive else { throw Failure("expected live or inactive reflection") }
        let daemon = SceneDaemonClient.shared
        let mux = PlaybackCommandMultiplexer.shared
        let controller = SettingsWindowController.shared
        guard let window = controller.window, workspace.presentation.switchPage(.downloads)
        else { throw Failure("native Scene reflection control unavailable") }
        window.contentViewController?.loadViewIfNeeded()
        window.orderBack(nil)
        let (_, settings) = try selectQualitySettings(in: window)
        let control = settings.sceneReflectionsSwitch
        let label = settings.sceneReflectionUseLabel
        let prefixObserver = daemon.debugStartupPrefixObserver
        let wireObserver = daemon.debugStartupWireObserver
        defer {
            daemon.debugStartupPrefixObserver = prefixObserver
            daemon.debugStartupWireObserver = wireObserver
            window.close()
        }
        var loads: [String] = []
        typealias Completion = (request: String, pid: Int32, generation: UInt64, time: UInt64,
                                displays: [SceneRasterDisplayStatus])
        var completed: Completion?
        var frameStats: [[String: Any]] = []
        daemon.debugStartupPrefixObserver = { observation in
            prefixObserver?(observation)
            if observation.phase == .loadEnqueueAttempted, let request = observation.requestID {
                loads.append(request.uuidString)
            }
        }
        daemon.debugStartupWireObserver = { generation, pid, time, payload in
            wireObserver?(generation, pid, time, payload)
            if payload["event"] as? String == "animationCadenceChanged", let pid,
               let request = payload["requestID"] as? String,
               let displays = SceneDaemonProtocol.rasterDisplayStatuses(payload["rasterDisplays"]) {
                completed = (request, pid, generation, time, displays)
            } else if payload["event"] as? String == "frameStats", let pid, let request = daemon.activeRequestID {
                var row = payload.filter { ["gpuAllocatedBytes", "renderTargetPoolBytes", "rendered"].contains($0.key) }
                row["activeRequest"] = request.uuidString
                row["pid"] = pid
                row["generation"] = generation
                row["uptimeMicros"] = time
                frameStats.append(row)
            }
        }

        var observations: [[String: Any]] = []
        let enabledTitle = enabledUse == .live
            ? String(localized: "Live scene reflection", table: "SceneQuality")
            : String(localized: "No scene reflection sampled", table: "SceneQuality")
        func observe(_ name: String, _ quality: SceneReflectionQuality, toggle: Bool,
                     collectStats: Bool = false, pausesImmediately: Bool = false) async throws -> Receipt {
            let state: NSControl.StateValue = quality == .enabled ? .on : .off
            let use: SceneReflectionUse = quality == .enabled ? enabledUse : .disabled
            let title = quality == .enabled ? enabledTitle : String(localized: "Disabled")
            let start = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000)
            if toggle {
                control.state = state
                guard control.sendAction(control.action, to: control.target),
                      PlaybackQualityPreference.current.scene.reflections == quality
                else { throw Failure("Settings did not save reflection \(quality.rawValue)") }
                if pausesImmediately { mux.dispatch(.pause) }
            }
            let event: Completion = try await wait("\(name) completed reflection \(use.rawValue)",
                                                   seconds: observations.count < 2 ? 60 : 25) {
                guard let completed, !toggle || completed.time >= start,
                      daemon.activeRequestID?.uuidString == completed.request,
                      completed.displays == daemon.activeRasterDisplayStatuses, completed.displays.count == 1,
                      let activeUse = completed.displays.first?.reflection,
                      activeUse == use || (quality == .disabled && activeUse == .cleared),
                      control.state == state, !label.isHiddenOrHasHiddenAncestor,
                      label.stringValue == (activeUse == .cleared
                          ? String(localized: "Reflection disabled · cleared environment", table: "SceneQuality") : title),
                      settings.reapplySceneQualityButton.isHiddenOrHasHiddenAncestor else { return nil }
                return completed
            }
            let current = try await receipt(for: scene, runtime: .scene, after: nil)
            guard current.evidence["request"] as? String == event.request, current.pid == event.pid else {
                throw Failure("\(name) completed reflection belonged to another Scene execution")
            }
            let capture = try await captureScene("reflection-" + name, receipt: current, directory: directory)
            var row: [String: Any] = ["name": name, "selected": quality.rawValue, "readout": label.stringValue,
                "displays": event.displays.map(\.wireObject), "generation": event.generation, "completedUptimeMicros": event.time,
                "capture": capture, "execution": current.evidence]
            if toggle { row["appliedMilliseconds"] = Double(event.time - start) / 1_000 }
            if collectStats {
                let sampleStart = frameStats.endIndex
                let settled: [[String: Any]] = try await wait("\(name) steady Scene frame counters") {
                    let matching = frameStats.dropFirst(sampleStart).filter {
                        $0["activeRequest"] as? String == event.request && $0["pid"] as? Int32 == event.pid
                            && $0["generation"] as? UInt64 == event.generation
                    }
                    return matching.count >= 2 ? Array(matching.prefix(2)) : nil
                }
                row["frameStats"] = settled
            }
            observations.append(row)
            return current
        }

        workspace.play(scene)
        _ = try await observe("cold-disabled", .disabled, toggle: false, collectStats: true)
        _ = try await observe("playing-enabled", .enabled, toggle: true, collectStats: true)
        if ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-reflection-hdr") {
            try await Task.sleep(for: .seconds(9))
        }
        _ = try await observe("playing-disabled", .disabled, toggle: true, collectStats: true)
        _ = try await observe("playing-restored", .enabled, toggle: true, collectStats: true)
        _ = try await observe("paused-after-disable", .disabled, toggle: true, pausesImmediately: true)
        _ = try await observe("paused-enabled", .enabled, toggle: true)
        _ = try await observe("paused-disabled", .disabled, toggle: true)
        let last = try await observe("paused-restored", .enabled, toggle: true)

        mux.dispatch(.resume)
        workspace.play(web)
        _ = try await receipt(for: web, runtime: .web, after: last)
        _ = try await wait("reflection result cleared on Web takeover") {
            daemon.activeRasterDisplayStatuses.isEmpty && label.isHidden ? true : nil
        }
        return ["observations": observations, "sceneLoads": loads, "clearedOnWeb": true,
                "language": Bundle.main.preferredLocalizations.first ?? ""]
    }

    private static func captureScene(_ name: String, receipt: Receipt, directory: URL) async throws -> [String: Any] {
        sceneCapture = nil
        let url: URL? = await withCheckedContinuation { continuation in
            SceneDaemonClient.shared.captureSurfaceFrame { continuation.resume(returning: $0) }
        }
        guard let url else { throw Failure("Scene window capture unavailable") }
        let prefix = "mwx-scene-frame-"
        let stem = url.deletingPathExtension().lastPathComponent
        let isOwnedCapture = url.deletingLastPathComponent().path == "/private/tmp"
            && url.pathExtension == "jpg" && stem.hasPrefix(prefix)
            && UUID(uuidString: String(stem.dropFirst(prefix.count))) != nil
        defer { if isOwnedCapture { try? FileManager.default.removeItem(at: url) } }
        guard isOwnedCapture, let snapshot = sceneCapture, let captureID = snapshot["captureID"] as? String,
              url.lastPathComponent == "\(prefix)\(captureID).jpg" else {
            throw Failure("Scene capture lacked a matched debug receipt")
        }
        guard snapshot["requestID"] as? String == receipt.evidence["request"] as? String,
              snapshot["daemonPID"] as? Int32 == receipt.pid,
              WallpaperManager.shared.playbackSwitch.committed == receipt.selection else {
            throw Failure("Scene capture did not belong to the active execution")
        }
        try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(name + ".jpg"))
        return snapshot
    }

    private static func captureMotion(_ label: String, receipt: Receipt, directory: URL) async throws {
        let mux = PlaybackCommandMultiplexer.shared
        mux.dispatch(.pause)
        try await Task.sleep(for: .milliseconds(350))
        try await capture(label + "-paused", receipt: receipt, directory: directory)
        try await Task.sleep(for: .milliseconds(400))
        try await capture(label + "-still", receipt: receipt, directory: directory)
        mux.dispatch(.resume)
        try await Task.sleep(for: .milliseconds(450))
        try await capture(label + "-resumed", receipt: receipt, directory: directory)
        try await Task.sleep(for: .milliseconds(450))
        try await capture(label + "-running", receipt: receipt, directory: directory)
    }

    private static func capture(_ name: String, receipt: Receipt, directory: URL) async throws {
        let image = directory.appendingPathComponent(name + ".png")
        if receipt.selection.ticket.runtime == .web {
            let frame: NSImage? = await withCheckedContinuation { continuation in
                WallpaperEngine.shared.captureWebWallpaperFrame { continuation.resume(returning: $0) }
            }
            guard let tiff = frame?.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw Failure("Web window capture unavailable")
            }
            try png.write(to: image, options: .atomic)
        } else {
            // The outer runner owns Screen Recording for the actual Video daemon window.
            let window = receipt.windows[0]
            guard onscreenWindows()[window] == receipt.pid else { throw Failure("Video window lost its owner") }
            try await captureWindow(name, id: window, directory: directory)
            guard onscreenWindows()[window] == receipt.pid else { throw Failure("Video window changed during capture") }
        }
        guard WallpaperManager.shared.playbackSwitch.committed == receipt.selection else {
            throw Failure("window capture left the committed execution")
        }
    }

    private static func captureWindow(_ name: String, id: Int, directory: URL) async throws {
        let request = ["window": id, "name": name] as [String: Any]
        try JSONSerialization.data(withJSONObject: request)
            .write(to: directory.appendingPathComponent("capture-request.json"), options: .atomic)
        let image = directory.appendingPathComponent(name + ".png")
        _ = try await wait("physical window capture \(name)") {
            FileManager.default.fileExists(atPath: image.path) ? true : nil
        }
    }

    private static func onscreenWindows(requireVisibleAlpha: Bool = false) -> [Int: Int32] {
        let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let level = Int(CGWindowLevelForKey(.desktopWindow))
        return info.reduce(into: [:]) { windows, row in
            guard let number = row[kCGWindowNumber as String] as? Int,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  let layer = row[kCGWindowLayer as String] as? Int, (level...level + 2).contains(layer),
                  !requireVisibleAlpha || (row[kCGWindowAlpha as String] as? Double ?? 0) > 0 else { return }
            windows[number] = pid
        }
    }

    private static func wait<Value>(_ fact: String, seconds: Double = 25, _ observe: () -> Value?) async throws -> Value {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if let value = observe() { return value }
            try await Task.sleep(for: .milliseconds(75))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw Failure("timed out waiting for " + fact)
    }
}
#endif

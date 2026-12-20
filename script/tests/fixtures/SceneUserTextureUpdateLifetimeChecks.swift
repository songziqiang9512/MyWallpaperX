import Foundation

extension Checks {
    static func userImagePreparationLifetimeChecks() -> [String: Bool] {
        var results: [String: Bool] = [:]
        for label in ["manual", "coverage-retry", "automatic"] {
            let automatic = label == "automatic"
            let key = "other", url = URL(fileURLWithPath: "/fixture/held-lifetime.jpg")
            let old = SceneDesktopWallpaperSession()
            weak let uploadQueue = old.launchContext!.preparedDeviceResources.baseImages.textureLoader.uploadCommandQueue
            weak let budget = old.launchContext!.preparedDeviceResources.baseImages.textureLoader.decodeCacheBudget
            weak var graph: FixturePreparedGraph?
            do {
                let prepared = FixturePreparedGraph()
                precondition(prepared.data.count == 8 * 1_024 * 1_024)
                old.launchContext!.fixturePreparedGraph = prepared
                graph = prepared
            }
            if label == "coverage-retry" {
                old.launchContext!.userTextureProjection[key] = .init(worldExtent: SIMD2(20, 20), layerIDs: [1])
                old.launchContext!.preparedDeviceResources.baseImages.automaticMipDemand = 1
            }
            let decodeCount = SceneTextureLoader.counts().0
            var outcome: ScenePlaybackTextureUpdateOutcome?
            if automatic {
                old.userPropertyTextureLoad = SceneUserPropertyTextureLoader().load(
                    urlsByPropertyKey: [key: url], device: old.launchContext!.preparedDeviceResources.device,
                    colorBudget: [key: .minimumExtent(SIMD2(4, 2))])
                old.promoteAutomaticUserTextures(keys: [key])
            } else {
                old.applyUserTextureUpdate(.init(references: [key: .init(url: url)], resetKeys: [],
                    values: [key: .string(url.path)], revision: 1, recordID: "record"),
                    resolvedURLs: [key: url]) { outcome = $0 }
            }
            let entryDeadline = Date().addingTimeInterval(2)
            while !SceneTextureLoader.heldDecodeEntered() {
                precondition(Date() < entryDeadline, "decoder did not enter")
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            results[label + "-heldDecodeIsExpectedAttempt"] =
                SceneTextureLoader.counts().0 - decodeCount == (label == "manual" ? 1 : 2)
            old.cancelPendingUserTextureUpdates()
            old.surfaces.removeAll()
            old.launchContext = nil
            results[label + "-unrelatedGraphReleasedBeforeDecodeTerminal"] = graph == nil
            results[label + "-retirementStillWaitsForEnteredDecode"] = outcome == nil
                && old.retiringSurfaceDrain.wait(timeout: .now()) == .timedOut
            results[label + "-admittedResourcesStillOwnedByRunningDecode"] = uploadQueue != nil && budget != nil
            let prior = old.userPropertyTextureLoad.textures[key]
            if label == "automatic" {
                let next = SceneDesktopWallpaperSession()
                let input = URL(fileURLWithPath: "/fixture/new-lighter-scene.jpg")
                var succeeds = true
                for revision in 1...12 {
                    var nextOutcome: ScenePlaybackTextureUpdateOutcome?
                    next.applyUserTextureUpdate(.init(references: [key: .init(url: input)], resetKeys: [],
                        values: [key: .string(input.path)], revision: UInt64(revision), recordID: "record"),
                        resolvedURLs: [key: input]) { nextOutcome = $0 }
                    let nextDeadline = Date().addingTimeInterval(2)
                    while nextOutcome == nil && Date() < nextDeadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
                    }
                    succeeds = succeeds && nextOutcome == .applied
                        && next.userPropertyTextureLoad.textures[key]?.name == "new-lighter-scene.jpg:premultipliedColor"
                        && old.retiringSurfaceDrain.wait(timeout: .now()) == .timedOut
                    if !succeeds { break }
                }
                results["lightSessionPublishesTwelveRevisionsWhileOldDecoderDrains"] = succeeds
            }
            SceneTextureLoader.allowHeldDecodeToFinish()
            let terminalDeadline = Date().addingTimeInterval(2)
            while (old.retiringSurfaceDrain.wait(timeout: .now()) == .timedOut || uploadQueue != nil || budget != nil)
                    && Date() < terminalDeadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            results[label + "-canceledDecodeDrainsWithoutPublication"] = (automatic || outcome == .superseded)
                && old.retiringSurfaceDrain.wait(timeout: .now()) == .success && graph == nil
                && old.pendingUserTextureUpdates.isEmpty && old.userPropertyTextureLoad.textures[key] === prior
            results[label + "-admittedHandlesReleaseAfterRealTerminal"] = uploadQueue == nil && budget == nil
        }
        return results
    }

    static func initialMediaPreparationLifetimeChecks() -> [String: Bool] {
        func wait(_ label: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            precondition(condition(), "Initial media lifetime: " + label)
        }
        let key = SceneUserPropertyTextureIdentity(propertyKey: "other", purpose: .premultipliedColor)!
        func declaration(_ name: String) -> SceneUserPropertyVideoDeclaration {
            let url = URL(fileURLWithPath: "/fixture/" + name + ".mp4")
            return .init(identity: key, file: SceneVideoOwnedFile(url), source: SceneTextureLoader.currentSourceKey(for: url)!)
        }
        let old = SceneDesktopWallpaperSession()
        let metadata = SceneVideoTextureSource(declaration("late-metadata"))
        let registry = old.videoTextureSourceRegistry!
        registry.pendingSceneScriptMetadataSources = [metadata]
        registry.preparedVideoSourceReferences = ["late-metadata": 7]
        weak var unrelatedGraph: FixturePreparedGraph?
        weak let sourceDomain = old.launchContext!.propertyVectorScriptProgram.domain
        do {
            let graph = FixturePreparedGraph()
            old.launchContext!.fixturePreparedGraph = graph
            unrelatedGraph = graph
        }
        let accepted = old.prepareInitialVideos()
        wait("metadata started") { metadata.metadataStarted }
        old.initialVideoPreparation?.cancel()
        old.initialVideoPreparation = nil
        old.surfaces.removeAll()
        old.launchContext = nil
        old.videoTextureSourceRegistry = nil
        let earlyRelease = unrelatedGraph == nil
        let stillWaiting = sourceDomain != nil && old.retiringSurfaceDrain.wait(timeout: .now()) == .timedOut
        metadata.completeMetadata()
        wait("true fence and domain terminal") {
            old.retiringSurfaceDrain.wait(timeout: .now()) == .success && sourceDomain == nil
        }
        let terminal = unrelatedGraph == nil && registry.metadataCompletions == 0 && old.staticFrameRequests == 0

        let active = SceneDesktopWallpaperSession()
        let activeRegistry = active.videoTextureSourceRegistry!
        let currentMetadata = SceneVideoTextureSource(declaration("original-metadata"))
        activeRegistry.pendingSceneScriptMetadataSources = [currentMetadata]
        activeRegistry.preparedVideoSourceReferences = ["original-metadata": 9]
        let originalDomain = active.launchContext!.propertyVectorScriptProgram.domain!
        _ = active.prepareInitialVideos()
        wait("active metadata started") { currentMetadata.metadataStarted }
        // Changing only the active context's synthetic domain keeps the original
        // authority test focused: the admitted call still configures its domain.
        let alternate = SceneScriptQuickJSDomain()
        active.launchContext!.propertyVectorScriptProgram.domain = alternate
        currentMetadata.completeMetadata()
        wait("active metadata terminal") { active.retiringSurfaceDrain.wait(timeout: .now()) == .success }
        return [
            "initialMediaDoesNotOwnRetiredPreparedGraph": earlyRelease && accepted,
            "initialMediaKeepsOriginalDomainAndFenceUntilActualReturn": stillWaiting && terminal,
            "initialMediaSuccessConfiguresOriginalDomain": originalDomain.configuredVideoSources == [["original-metadata": 9]]
                && alternate.configuredVideoSources.isEmpty && active.initialVideoPreparation == nil
                && active.staticFrameRequests == 1 && activeRegistry.metadataCompletions == 1,
        ]
    }
}

final class SceneDesktopWallpaperHost {
    static let usesDebugEvidenceWindow = false
    var sceneRenderQuality = SceneRenderQuality()
    var activeSession: SceneDesktopWallpaperSession?
    var candidateSession: SceneDesktopWallpaperSession?
    // HOST_QUALITY_METHOD
}
enum SceneFramePerformanceTelemetry { static let debugEvidence: Int? = nil }
enum SceneGraphExecutionResetReason { case testTeardown }

struct SceneBloomConfiguration {
    static let disabled = Self()
    var suppressedByQuality: Bool?
    var suppressed: Self { Self(suppressedByQuality: true) }
    func resolving(_ snapshot: Int, frozenUserValues: [Int: Int]?) -> Self { self }
}

final class BloomAttachmentTransport {
    private(set) var standardTargets: Int? = 1
    private(set) var pendingStandardTargetRetirement: UUID?
    var renderUse: ScenePostProcessingUse?
    // STANDARD_TARGET_RETIREMENT_METHODS
}

struct RenderQualityInput: Equatable {
    let bloom: Bool
    let reflection: Bool
    let volume: SceneVolumeLightingQuality
}

final class ReflectionHistoryTransport {
    var renderUse: SceneReflectionUse?
    var retirements = 0
    var publish: (() -> Void)?
}

extension SceneMetalView {
    func renderFrame(simulationFrame: SimulationFrame?, bloom: SceneBloomConfiguration, shadowTier: SceneShadowQuality, volumeLighting: SceneVolumeLightingQuality, usesPreparedMSAA: Bool,
                     sceneReflectionEnabled: Bool, onReflectionSnapshotPublished: (() -> Void)?,
                     dynamicTextSnapshot: SceneDynamicTextTextureStore.Snapshot?,
                     collectsInitialVideoReadiness: Bool,
                     textureUseRevision: UInt64?,
                     performanceTelemetry: Int?) -> SceneMetalRenderer.FrameOutcome {
        draws += 1
        qualityInputs.append(.init(bloom: bloom.suppressedByQuality != true,
            reflection: sceneReflectionEnabled, volume: volumeLighting))
        requestedTextureUseRevisions.append(textureUseRevision)
        drawnFrameIndices.append(simulationFrame!.timing.frameIndex)
        drawnMediaGenerations.append(simulationFrame!.mediaThumbnail.generation)
        preparedTextSnapshot = dynamicTextSnapshot
        drawnTextGenerations.append(dynamicTextSnapshot?.generation ?? -1)
        onRender?()
        if plan == .synchronousDrop { return .dropped(reasonCode: "controlled-sync-failure") }
        if plan == .deferred || submissions.blocked { return .deferred(reasonCode: "controlled-in-flight") }
        let buffer = MTLCommandBuffer()
        let candidate = SceneMetalRenderer.PreparedFrame(commandBuffer: buffer,
            initialVideoPresentation: collectsInitialVideoReadiness ? (videoPresentation ?? .init()) : nil,
            renderUse: .init(rasterSampleCount: renderQuality.samples,
                didFailMultisamplePreparation: false, shadow: renderQuality.shadow,
                volume: renderVolumeUse, textures: renderTextureUse, postProcessing: bloomPostProcess?.renderUse,
                reflection: reflection.renderUse),
            submit: { [self] present in
                commits += 1
                presentationFlags.append(present)
                reflection.publish = onReflectionSnapshotPublished
                buffer.commit()
            },
            cancel: { [self] in cancels += 1 })
        buffers.append(buffer)
        candidates.append(candidate)
        if plan == .cancelled { candidate.cancel() }
        return .prepared(candidate)
    }
    func retireReflectionSnapshots() { reflection.retirements += 1 }
}

extension Harness {
    static func absentBloomChangesKeepFrozenOutput() {
        for initial: ScenePostProcessingMode in [.enabled, .disabled] {
            let owner = SceneDesktopWallpaperSession()
            owner.scenePostProcessing = initial
            owner.inPlacePostProcessingSupport = .noBloom
            owner.setPlaybackPaused(true)
            let surface = owner.attach(), view = surface.metalView
            let paused = owner.sceneClock.snapshot()
            owner.startFrameDriver()
            complete(view, 0, true)

            let other: ScenePostProcessingMode = initial == .enabled ? .disabled : .enabled
            for mode in [other, .ultra, .ultraDisplayHDR, initial] {
                owner.applySceneRenderQuality(.init(postProcessing: mode))
                precondition(owner.scenePostProcessing == (mode.usesHDRWorkingDomain ? other : mode))
                precondition(view.commits == 1 && view.draws == 1)
                stopped(owner)
            }

            owner.inPlaceReflectionSupport = .noReceiver
            owner.applySceneRenderQuality(.init(postProcessing: initial))
            precondition(owner.sceneReflectionEnabled && view.commits == 1)
            owner.applySceneRenderQuality(.init(postProcessing: initial, reflections: .disabled))
            precondition(!owner.sceneReflectionEnabled && view.commits == 1)
            owner.inPlaceVolumeSupport = .pointLight
            owner.applySceneRenderQuality(.init(postProcessing: other, volumeLighting: .disabled))
            precondition(owner.scenePostProcessing == other && view.commits == 2
                && owner.sceneReflectionEnabled && view.qualityInputs.map(\.volume) == [.enabled, .disabled])
            complete(view, 1, true)
            stopped(owner)
            frozen(owner, paused)
        }
    }

    static func standardBloomOutputChanges() {
        let owner = SceneDesktopWallpaperSession()
        owner.setPlaybackPaused(true)
        let surface = owner.attach(), view = surface.metalView
        let before = owner.sceneClock.snapshot()
        let bloom = BloomAttachmentTransport()
        view.bloomPostProcess = bloom
        owner.scenePostProcessing = .enabled
        owner.inPlacePostProcessingSupport = .standardBloom
        owner.startFrameDriver()
        complete(view, 0, true)

        bloom.renderUse = .init(hdrWorkingSpace: false, bloom: .disabled, display: .sdr)
        owner.applySceneRenderQuality(.init(postProcessing: .disabled))
        let retirement = bloom.pendingStandardTargetRetirement
        precondition(retirement != nil && view.qualityInputs.map(\.bloom) == [true, false])
        complete(view, 1, false)
        precondition(bloom.pendingStandardTargetRetirement == retirement && bloom.standardTargets != nil)
        precondition(RunLoop.main.fireNext())
        complete(view, 2, true)
        precondition(bloom.pendingStandardTargetRetirement == nil && bloom.standardTargets == nil)

        bloom.renderUse = .init(hdrWorkingSpace: false, bloom: .standard, display: .sdr)
        owner.applySceneRenderQuality(.init(postProcessing: .enabled))
        complete(view, 3, true)
        precondition(view.qualityInputs.map(\.bloom) == [true, false, false, true])
        frozen(owner, before)
        stopped(owner)
    }

    static func standardBloomChangesBeforeNextPlayingTick() {
        let owner = SceneDesktopWallpaperSession()
        let surface = owner.attach(), view = surface.metalView
        let bloom = BloomAttachmentTransport()
        view.bloomPostProcess = bloom
        owner.scenePostProcessing = .enabled
        owner.inPlacePostProcessingSupport = .standardBloom
        var simulatedFrames = 0
        owner.activeSimulationProbe = { [unowned owner] in
            simulatedFrames += 1
            return owner.renderSurfaces()
        }
        owner.startFrameDriver()
        complete(view, 0, true)
        precondition(surface.didSubmitSimulationFrame && simulatedFrames == 1)
        let playingTimer = owner.frameTimer

        bloom.renderUse = .init(hdrWorkingSpace: false, bloom: .disabled, display: .sdr)
        owner.applySceneRenderQuality(.init(postProcessing: .disabled))
        precondition(view.draws == 1 && owner.frameTimer === playingTimer)
        owner.setPlaybackPaused(true)
        let paused = owner.sceneClock.snapshot()
        precondition(simulatedFrames == 1 && view.qualityInputs.map(\.bloom) == [true, false],
                     "pausing before the next playing tick must display the already frozen frame with Bloom disabled")
        complete(view, 1, true)
        precondition(bloom.standardTargets == nil && surface.didSubmitSimulationFrame)
        frozen(owner, paused)
        stopped(owner)
    }

    static func canvasVolumeOutputChanges(_ prepared: SceneVolumeLightingQuality, rendered: SceneVolumeUse.Rendered) {
        let owner = SceneDesktopWallpaperSession()
        let surface = owner.attach(), view = surface.metalView
        let high = SceneVolumeUse.rendered(rendered)
        let shadow = SceneShadowUse.active([.init(family: .point, face: 0, limit: .receiverExtent)])
        owner.preparedVolumeLighting = prepared
        owner.sceneVolumeLighting = prepared
        owner.inPlaceVolumeSupport = .pointLight
        owner.onDisplayQualityChanged = {}
        view.renderQuality = (1, shadow)
        view.renderVolumeUse = high
        var simulatedFrames = 0
        owner.activeSimulationProbe = { [unowned owner] in
            simulatedFrames += 1
            return owner.renderSurfaces()
        }
        owner.startFrameDriver()
        complete(view, 0, true)
        precondition(surface.qualityStatus.completed?.volume == high && surface.qualityStatus.completed?.shadow == shadow)
        let playingTimer = owner.frameTimer

        view.renderVolumeUse = .disabled
        owner.applySceneRenderQuality(.init(volumeLighting: .disabled))
        precondition(view.retiredVolumeDepth && view.commandQueue.barriers.isEmpty)
        precondition(view.draws == 1 && owner.frameTimer === playingTimer)
        owner.setPlaybackPaused(true)
        let paused = owner.sceneClock.snapshot()
        precondition(simulatedFrames == 1 && view.qualityInputs.map(\.volume) == [prepared, .disabled])
        precondition(surface.qualityStatus.completed?.volume == high, "quality tracks the last completed frame")
        complete(view, 1, true)
        precondition(surface.qualityStatus.completed?.volume == .disabled
            && surface.qualityStatus.completed?.shadow == shadow)

        view.renderVolumeUse = high
        owner.applySceneRenderQuality(.init(volumeLighting: prepared))
        complete(view, 2, true)
        precondition(view.qualityInputs.map(\.volume) == [prepared, .disabled, prepared] && simulatedFrames == 1)
        precondition(surface.qualityStatus.completed?.volume == high && surface.qualityStatus.completed?.shadow == shadow)
        frozen(owner, paused)
        stopped(owner)
    }

    static func crossVolumeOrdersPreservesFrozenCohort() {
        let owner = SceneDesktopWallpaperSession()
        owner.inPlaceVolumeSupport = .pointBothOrders
        owner.onDisplayQualityChanged = {}
        owner.setPlaybackPaused(true)
        let surfaces = [owner.attach(1), owner.attach(2)]
        let paused = owner.sceneClock.snapshot()
        let high = SceneVolumeUse.rendered(.init(point: .fourPoint))
        let ultra = SceneVolumeUse.rendered(.init(point: .sixPoint))
        for surface in surfaces { surface.metalView.renderVolumeUse = high }
        owner.startFrameDriver()
        for surface in surfaces { complete(surface.metalView, 0, true) }

        for surface in surfaces { surface.metalView.renderVolumeUse = ultra }
        owner.applySceneRenderQuality(.init(volumeLighting: .ultra))
        for surface in surfaces {
            precondition(surface.qualityStatus.completed?.volume == high)
            precondition(surface.metalView.qualityInputs.map(\.volume) == [.enabled, .ultra])
            complete(surface.metalView, 1, true)
            precondition(surface.qualityStatus.completed?.volume == ultra)
            precondition(!surface.metalView.retiredVolumeDepth)
            surface.metalView.renderVolumeUse = high
        }
        owner.applySceneRenderQuality(.init(volumeLighting: .enabled))
        for surface in surfaces {
            complete(surface.metalView, 2, true)
            precondition(surface.qualityStatus.completed?.volume == high)
            precondition(surface.metalView.qualityInputs.map(\.volume) == [.enabled, .ultra, .enabled])
        }
        owner.applySceneRenderQuality(.init(volumeLighting: .enabled))
        precondition(surfaces.allSatisfy { $0.metalView.commits == 3 })
        frozen(owner, paused)
        stopped(owner)
    }

    static func volumeQualityChanges() {
        canvasVolumeOutputChanges(.enabled, rendered: .init(point: .fourPoint, spot: true))
        canvasVolumeOutputChanges(.ultra, rendered: .init(point: .sixPoint))
        crossVolumeOrdersPreservesFrozenCohort()
        volumeReopensAfterDepthRetirement()
        sharedSpotlightVolumeOutputChanges()
    }

    static func volumeReopensAfterDepthRetirement() {
        for startsPaused in [true, false] {
            let owner = SceneDesktopWallpaperSession()
            if startsPaused { owner.setPlaybackPaused(true) }
            let surface = owner.attach(), view = surface.metalView
            owner.inPlaceVolumeSupport = startsPaused ? .pointBothOrders : .pointLight
            owner.preparedVolumeLighting = .ultra
            owner.sceneVolumeLighting = .ultra
            owner.inPlaceShadowSupport = .allTiers
            owner.sceneShadowQuality = .high
            owner.onDisplayQualityChanged = {}
            owner.activeSimulationProbe = { [unowned owner] in owner.renderSurfaces() }
            let volume = SceneVolumeUse.rendered(.init(point: .sixPoint))
            view.renderVolumeUse = volume
            owner.startFrameDriver()
            view.volumeDepthPinned = true
            owner.applySceneRenderQuality(.init(shadows: .high, volumeLighting: .disabled))
            precondition(view.retiredVolumeDepth && surface.waitsForQualityQueue)
            owner.applySceneRenderQuality(.init(shadows: .high, volumeLighting: .ultra))
            if !startsPaused { owner.setPlaybackPaused(true) }
            let before = owner.sceneClock.snapshot()
            owner.applySceneRenderQuality(.init(shadows: .medium, volumeLighting: .ultra))
            precondition(view.commandQueue.barriers.count == 1 && view.draws == 1)
            precondition(view.retiredShadowFaceLimits == [1024] && owner.renderSurfaces() == .busy)
            complete(view, 0, true)
            view.commandQueue.barriers[0].complete(true)
            DispatchQueue.main.drain()
            precondition(!surface.waitsForQualityQueue && view.qualityInputs.map(\.volume) == [.ultra, .ultra])
            complete(view, 1, true)
            precondition(surface.qualityStatus.completed?.volume == volume && owner.sceneShadowQuality == .medium)
            frozen(owner, before)
            stopped(owner)
        }
    }

    static func sharedSpotlightVolumeOutputChanges() {
        let owner = SceneDesktopWallpaperSession()
        owner.inPlaceVolumeSupport = .spotlight
        owner.onDisplayQualityChanged = {}
        owner.setPlaybackPaused(true)
        let surface = owner.attach(), view = surface.metalView
        let paused = owner.sceneClock.snapshot()
        view.renderVolumeUse = .rendered(.init(spot: true))
        owner.startFrameDriver()
        complete(view, 0, true)

        owner.applySceneRenderQuality(.init(volumeLighting: .ultra))
        precondition(owner.sceneVolumeLighting == .ultra && view.commits == 1)
        view.renderVolumeUse = .disabled
        owner.applySceneRenderQuality(.init(volumeLighting: .disabled))
        precondition(!view.retiredVolumeDepth && view.commandQueue.barriers.isEmpty)
        complete(view, 1, true)
        view.renderVolumeUse = .rendered(.init(spot: true))
        owner.applySceneRenderQuality(.init(volumeLighting: .enabled))
        complete(view, 2, true)
        precondition(view.qualityInputs.map(\.volume) == [.enabled, .disabled, .enabled])
        precondition(surface.qualityStatus.completed?.volume == .rendered(.init(spot: true)))
        frozen(owner, paused)
        stopped(owner)
    }

    static func combinedQualityOutputChanges() {
        for hasReflectionHistory in [true, false] {
            let on = SceneRenderQuality(postProcessing: .enabled,
                reflections: hasReflectionHistory ? .enabled : .disabled)
            let off = SceneRenderQuality(postProcessing: .disabled, volumeLighting: .disabled, reflections: .disabled)
            let host = SceneDesktopWallpaperHost(), owner = SceneDesktopWallpaperSession()
            owner.setPlaybackPaused(true)
            let surface = owner.attach(), view = surface.metalView
            let paused = owner.sceneClock.snapshot()
            host.sceneRenderQuality = on
            host.activeSession = owner
            owner.scenePostProcessing = .enabled
            owner.sceneReflectionEnabled = hasReflectionHistory
            owner.inPlacePostProcessingSupport = .standardBloom
            owner.inPlaceVolumeSupport = hasReflectionHistory ? .none : .pointLight
            owner.inPlaceReflectionSupport = hasReflectionHistory ? .prepared : .none
            let prepared = SceneRenderPreparation(quality: on,
                inPlaceReflectionSupport: hasReflectionHistory ? .prepared : .none, inPlacePostProcessingSupport: .standardBloom,
                inPlaceVolumeSupport: owner.inPlaceVolumeSupport)
            precondition(prepared.satisfies(off) == !hasReflectionHistory,
                         "volume-off remains a cold requirement when the prepared scene owns reflection history")

            let inputOn = RenderQualityInput(bloom: true, reflection: hasReflectionHistory, volume: .enabled)
            let inputOff = RenderQualityInput(bloom: false, reflection: false, volume: hasReflectionHistory ? .enabled : .disabled)
            owner.startFrameDriver()
            complete(view, 0, true)
            host.applySceneRenderQuality(off)
            precondition(host.sceneRenderQuality == off && view.qualityInputs == [inputOn, inputOff]
                && view.presentationFlags == [true, true], "one accepted vector must submit one combined frame")
            precondition(view.reflection.retirements == (hasReflectionHistory ? 1 : 0))
            complete(view, 1, true)
            stopped(owner)

            view.reflection.renderUse = hasReflectionHistory ? .waitingForHistory : nil
            host.applySceneRenderQuality(on)
            precondition(view.qualityInputs == [inputOn, inputOff, inputOn] && view.commits == 3)
            complete(view, 2, true)
            stopped(owner)
            if hasReflectionHistory {
                let publish = view.reflection.publish!
                view.reflection.renderUse = .live
                publish()
                publish()
                precondition(view.qualityInputs == [inputOn, inputOff, inputOn, inputOn] && view.commits == 4,
                             "only the pending reflection publication adds a follow-up frame")
                complete(view, 3, true)
            }
            let settled = view.commits
            host.applySceneRenderQuality(on)
            precondition(view.commits == settled && surface.onReflectionSnapshotPublished == nil)
            frozen(owner, paused)
            stopped(owner)
        }
    }

    static func displayHDRAndVolumeChangeTogether() {
        let owner = SceneDesktopWallpaperSession()
        owner.setPlaybackPaused(true)
        let hdr = owner.attach(1), sdr = owner.attach(2)
        hdr.window.screen = Screen(maximumPotentialExtendedDynamicRangeColorComponentValue: 4)
        sdr.window.screen = Screen()
        owner.inPlaceVolumeSupport = .pointLight
        let paused = owner.sceneClock.snapshot()
        owner.startFrameDriver()
        complete(hdr.metalView, 0, true)
        complete(sdr.metalView, 0, true)

        owner.applySceneRenderQuality(.init(postProcessing: .ultraDisplayHDR, volumeLighting: .disabled))
        precondition(hdr.metalView.metalLayer.wantsExtendedDynamicRangeContent
            && !sdr.metalView.metalLayer.wantsExtendedDynamicRangeContent)
        for view in [hdr.metalView, sdr.metalView] {
            precondition(view.qualityInputs.map(\.volume) == [.enabled, .disabled] && view.commits == 2)
            complete(view, 1, true)
        }
        frozen(owner, paused)
        stopped(owner)
    }

    static func activeAdmission(_ scenario: String) {
        let owner = SceneDesktopWallpaperSession()
        let first = owner.attach(1), second = owner.attach(2)
        var simulations: [TimeInterval] = []
        owner.activeSimulationProbe = { [unowned owner] in
            simulations.append(TransportTime.now)
            return owner.renderSurfaces()
        }
        owner.startFrameDriver()
        first.metalView.submissions.blocked = true
        second.metalView.submissions.blocked = scenario != "activeAdmissionMixed"
        let scheduled = owner.frameDriverDeadline!
        precondition(RunLoop.main.fireNext())
        if scenario == "activeAdmissionMixed" {
            precondition(simulations == [100, scheduled] && second.metalView.commits == 2)
            second.metalView.submissions.blocked = true
            precondition(RunLoop.main.fireNext() && simulations.count == 2)
            _ = owner.attach(1)
            first.metalView.submissions.complete()
            precondition(simulations.count == 2)
            owner.setPlaybackPaused(true)
            second.metalView.submissions.complete()
            precondition(simulations.count == 2)
            stopped(owner)
            return
        }
        precondition(simulations == [100] && RunLoop.main.activeCount == 1)
        if scenario == "activeAdmissionWake" {
            TransportTime.now += 0.004
            second.metalView.submissions.complete()
            precondition(simulations == [100, TransportTime.now] && second.metalView.commits == 2)
            first.metalView.submissions.complete()
            precondition(simulations.count == 2 && RunLoop.main.activeCount == 1)
        } else {
            TransportTime.now = owner.frameDriverDeadline! + 0.04
            for _ in 0..<2 {
                precondition(RunLoop.main.fireNext())
                precondition(simulations == [100], "GPU admission timeout advanced simulation while every surface was blocked")
                precondition(RunLoop.main.activeCount == 1)
                precondition(abs(owner.frameDriverDeadline! - TransportTime.now - 1.0 / 60) < 0.000001)
            }
            TransportTime.now += 0.004
            first.metalView.submissions.complete()
            precondition(simulations == [100, TransportTime.now] && first.metalView.commits == 2)
            second.metalView.submissions.complete()
            precondition(simulations.count == 2 && RunLoop.main.activeCount == 1)
        }
        precondition(abs(owner.frameDriverDeadline! - TransportTime.now - 1.0 / 60) < 0.000001)
        owner.setPlaybackPaused(true)
        stopped(owner)
    }
    static func rasterSamples() {
        var status = SceneDesktopWallpaperSession.SurfaceQualityStatus()
        let initial = status.observe(4)!
        precondition(status.complete(initial, succeeded: true) && status.observe(4) == nil)
        let compositionFallback = status.observe(1)!
        let abandonedPreparation = status.observe(1, didFailPreparation: true)!
        precondition(status.complete(compositionFallback, succeeded: true))
        precondition(!status.complete(abandonedPreparation, succeeded: false))
        precondition(status.completed?.samples == 1 && status.completed?.didFailPreparation == false)

        let preparationFallback = status.observe(1, didFailPreparation: true)!
        let earlierView = status.observe(1)!
        let newer = status.observe(1, didFailPreparation: true)!
        precondition(status.complete(newer, succeeded: true))
        precondition(!status.complete(earlierView, succeeded: true))
        precondition(!status.complete(preparationFallback, succeeded: true))
        precondition(status.completed?.samples == 1 && status.completed?.didFailPreparation == true)
        precondition(status.observe(1, didFailPreparation: true) == nil)

        let success = status.observe(4, didFailPreparation: true)!
        precondition(status.complete(success, succeeded: true))
        precondition(status.completed?.samples == 4 && status.completed?.didFailPreparation == false)
        precondition(status.observe(4) == nil)

        var inPlace = SceneDesktopWallpaperSession.SurfaceQualityStatus()
        let previous = inPlace.observe(4, requestedSamples: 4)!
        precondition(inPlace.complete(previous, succeeded: true))
        let disabled = inPlace.observe(1, requestedSamples: 1)!
        let restored = inPlace.observe(4, requestedSamples: 4)!
        precondition(inPlace.completed?.requestedSamples == 4)
        precondition(!inPlace.complete(restored, succeeded: true))
        precondition(!inPlace.complete(disabled, succeeded: true))
        precondition(inPlace.completed?.requestedSamples == 4 && inPlace.completed?.samples == 4)
        let realDisabled = inPlace.observe(1, requestedSamples: 1)!
        precondition(inPlace.complete(realDisabled, succeeded: true))
        precondition(inPlace.completed?.requestedSamples == 1 && inPlace.completed?.samples == 1)

        let texture = SceneTextureUseSample(revision: 0, bindings: .init(reduced:
            .init(width: 1024, height: 512, baseMip: 1, mipCount: 2, reason: .authoredMip)))
        let observedTexture = status.observe(4, textures: texture)!
        let unrelatedChange = status.observe(1)!
        precondition(status.complete(observedTexture, succeeded: true))
        precondition(status.complete(unrelatedChange, succeeded: true))
        precondition(status.completed?.textures == texture && status.observe(1) == nil)
        let noBinding = SceneTextureUseSample(revision: 1)
        let failedObservation = status.observe(1, textures: noBinding)!
        precondition(!status.complete(failedObservation, succeeded: false) && status.completed?.textures == texture)
        let retry = status.observe(1, textures: noBinding)!
        precondition(status.complete(retry, succeeded: true) && status.completed?.textures == noBinding)

        // Point/spot High and Ultra share map sizes. Tier identity still
        // advances only when its own frame successfully completes.
        let spot: SceneShadowUse = .active([.init(family: .spot, face: 1024)])
        let medium = status.observe(1, shadow: spot, shadowTier: .medium)!
        let high = status.observe(1, shadow: spot, shadowTier: .high)!
        precondition(status.complete(high, succeeded: true))
        precondition(!status.complete(medium, succeeded: true))
        precondition(status.completed?.shadowTier == .high)
        let ultra = status.observe(1, shadow: spot, shadowTier: .adaptive)!
        precondition(!status.complete(ultra, succeeded: false))
        precondition(status.completed?.shadowTier == .high)

        let (editingOwner, editingSurface, _) = fixture()
        let editingView = editingSurface.metalView
        editingOwner.onDisplayQualityChanged = {}
        editingOwner.inPlaceShadowSupport = .enabledTiers
        editingOwner.sceneShadowQuality = .high
        editingView.renderQuality = (1, spot)
        _ = editingOwner.renderSurfaces()
        complete(editingView, 0, true)
        // A second High command is still in flight even though its receipt is unchanged.
        editingSurface.didSubmitSimulationFrame = false
        _ = editingOwner.renderSurfaces()
        precondition(editingView.draws == 2 && editingSurface.pendingPausedFrame != nil)
        editingOwner.applySceneRenderQuality(.init(shadows: .disabled, textures: .performance))
        precondition(editingOwner.sceneShadowQuality == .high)
        precondition(editingView.retiredShadowFaceLimits.isEmpty && editingView.commandQueue.barriers.isEmpty)
        editingOwner.inPlaceShadowSupport = .allTiers
        editingOwner.applySceneRenderQuality(.init(shadows: .disabled, textures: .performance))
        precondition(editingView.retiredShadowFaceLimits == [0])
        precondition(editingOwner.renderSurfaces() == .busy && editingView.draws == 2)
        editingOwner.sceneClock.resume(hostTime: TransportTime.now)
        _ = editingOwner.renderSurfaces()
        precondition(editingView.draws == 2, "resume must not submit behind a barrier reused by the next paused edit")
        editingOwner.sceneClock.pause(hostTime: TransportTime.now)
        editingOwner.applySceneRenderQuality(.init(shadows: .medium, textures: .performance))
        editingOwner.applySceneRenderQuality(.init(shadows: .disabled, textures: .performance))
        precondition(editingView.commandQueue.barriers.count == 1)
        complete(editingView, 1, true)
        precondition(editingView.draws == 2)
        editingView.renderQuality = (1, .noReceiver)
        let frozen = editingOwner.sceneClock.snapshot()
        editingView.commandQueue.barriers[0].complete(true)
        DispatchQueue.main.drain()
        precondition(editingView.draws == 3)
        complete(editingView, 2, true)
        precondition(editingSurface.qualityStatus.completed?.shadowTier == .disabled)
        precondition(editingSurface.qualityStatus.completed?.shadow == .disabled)
        editingOwner.applySceneRenderQuality(.init(shadows: .high, textures: .performance))
        editingView.renderQuality = (1, spot)
        editingView.commandQueue.barriers[1].complete(true)
        DispatchQueue.main.drain()
        precondition(editingView.draws == 4)
        complete(editingView, 3, true)
        precondition(editingSurface.qualityStatus.completed?.shadowTier == .high)
        precondition(editingSurface.qualityStatus.completed?.shadow == spot)
        precondition(editingOwner.sceneClock.snapshot() == frozen)
        stopped(editingOwner)

        let owner = SceneDesktopWallpaperSession()
        let surface = owner.attach()
        var changes = 0
        owner.onDisplayQualityChanged = { changes += 1 }
        let view = surface.metalView
        let shadow: SceneShadowUse = .active([.init(family: .point, face: 1024, limit: .lightFamily)])
        view.renderQuality = (4, shadow)
        view.renderTextureUse = .init(revision: 0)
        view.hasPreparedOrdinaryTexture = true
        _ = owner.renderSurfaces()
        precondition(view.requestedTextureUseRevisions == [0])
        precondition(changes == 0 && surface.qualityStatus.completed == nil)
        complete(view, 0, true)
        precondition(changes == 1 && surface.qualityStatus.completed?.textures?.bindings == .init())

        // A prepared image can become visible without replacing its texture. An
        // original binding in the earlier frame must not hide the later smaller one.
        let retained = SceneTextureUseSample(revision: 0, bindings: .init(retained:
            .init(width: 2048, height: 1024, baseMip: 0, mipCount: 3, reason: .preservedPixels)))
        view.renderTextureUse = retained
        view.hasPreparedSmallerTexture = true
        _ = owner.renderSurfaces()
        complete(view, 1, true)
        precondition(changes == 2 && surface.qualityStatus.completed?.textures == retained)
        view.renderTextureUse = texture
        _ = owner.renderSurfaces()
        precondition(view.requestedTextureUseRevisions == [0, 0, 0])
        complete(view, 2, true)
        precondition(changes == 3 && surface.qualityStatus.completed?.textures == texture)

        // Retained color has no new quality observations.
        view.renderQuality = (nil, nil)
        view.renderTextureUse = nil
        _ = owner.renderSurfaces()
        precondition(view.requestedTextureUseRevisions == [0, 0, 0, nil])
        view.ordinaryTextureRevision = 1
        complete(view, 3, true)
        precondition(changes == 3 && surface.qualityStatus.completed?.shadow == shadow)

        view.renderQuality = (4, .noReceiver)
        _ = owner.renderSurfaces()
        precondition(view.requestedTextureUseRevisions.last == 1)
        complete(view, 4, false)
        precondition(changes == 3 && surface.qualityStatus.completed?.shadow == shadow)
        _ = owner.renderSurfaces()
        let replacement = owner.attach()
        complete(view, 5, true)
        precondition(changes == 3 && replacement.qualityStatus.completed == nil)

        owner.sceneShadowQuality = .disabled
        replacement.metalView.renderQuality = (1, .noReceiver)
        _ = owner.renderSurfaces()
        complete(replacement.metalView, 0, true)
        precondition(changes == 4 && replacement.qualityStatus.completed?.shadow == .disabled)

        // Observe the replacement revision once, then observe the restored
        // authored binding after the surface makes it eligible again.
        let replacementView = replacement.metalView
        replacementView.ordinaryTextureRevision = 1
        replacementView.renderTextureUse = .init(revision: 1)
        _ = owner.renderSurfaces()
        complete(replacementView, 1, true)
        precondition(replacement.qualityStatus.completed?.textures?.bindings == .init())
        replacementView.renderTextureUse = nil
        _ = owner.renderSurfaces()
        precondition(replacementView.requestedTextureUseRevisions.last == .some(nil))
        complete(replacementView, 2, true)

        replacementView.ordinaryTextureRevision = 2
        replacementView.hasPreparedOrdinaryTexture = true
        replacementView.hasPreparedSmallerTexture = true
        replacementView.renderTextureUse = .init(revision: 2, bindings: texture.bindings)
        _ = owner.renderSurfaces()
        precondition(replacementView.requestedTextureUseRevisions.last == 2)
        complete(replacementView, 3, true)
        precondition(replacement.qualityStatus.completed?.textures?.bindings.reduced == texture.bindings.reduced)

        replacement.simulationFrame?.propertyRevision = 1
        replacementView.renderTextureUse = .init(revision: 2, bindings: retained.bindings)
        _ = owner.renderSurfaces()
        precondition(replacementView.requestedTextureUseRevisions.last == 2)
        precondition(replacement.qualityStatus.completed?.textures?.bindings.reduced == texture.bindings.reduced)
        complete(replacementView, 4, false)
        precondition(replacement.qualityStatus.completed?.textures?.propertyRevision == nil)
        _ = owner.renderSurfaces()
        complete(replacementView, 5, true)
        precondition(replacement.qualityStatus.completed?.textures ==
                     .init(revision: 2, propertyRevision: 1, bindings: retained.bindings))
        replacementView.renderTextureUse = nil
        _ = owner.renderSurfaces()
        precondition(replacementView.requestedTextureUseRevisions.last == .some(nil))
        complete(replacementView, 6, true)

        replacement.simulationFrame?.propertyRevision = 2
        replacementView.renderTextureUse = .init(revision: 2, bindings: texture.bindings)
        _ = owner.renderSurfaces()
        complete(replacementView, 7, true)
        precondition(replacement.qualityStatus.completed?.textures ==
                     .init(revision: 2, propertyRevision: 2, bindings: texture.bindings))
        _ = owner.renderSurfaces()
        precondition(replacementView.requestedTextureUseRevisions.last == .some(nil))
        complete(replacementView, 8, true)
    }
}

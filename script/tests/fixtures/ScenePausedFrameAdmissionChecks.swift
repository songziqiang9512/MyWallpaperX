enum SceneDesktopWallpaperHost { static let usesDebugEvidenceWindow = false }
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
    var submittedSuppressions: [Bool] = []
    var renderUse: ScenePostProcessingUse?
    // STANDARD_TARGET_RETIREMENT_METHODS
}

extension Harness {
    static func standardBloomOutputChanges() {
        let owner = SceneDesktopWallpaperSession()
        owner.setPlaybackPaused(true)
        let surface = owner.attach(), view = surface.metalView
        let before = owner.sceneClock.snapshot()
        let bloom = BloomAttachmentTransport()
        view.bloomPostProcess = bloom
        owner.scenePostProcessing = .enabled
        owner.supportsInPlaceStandardBloomChange = true
        owner.startFrameDriver()
        complete(view, 0, true)

        bloom.renderUse = .init(hdrWorkingSpace: false, bloom: .disabled, display: .sdr)
        owner.applyScenePostProcessing(.disabled)
        let retirement = bloom.pendingStandardTargetRetirement
        precondition(retirement != nil && bloom.submittedSuppressions == [false, true])
        complete(view, 1, false)
        precondition(bloom.pendingStandardTargetRetirement == retirement && bloom.standardTargets != nil)
        precondition(RunLoop.main.fireNext())
        complete(view, 2, true)
        precondition(bloom.pendingStandardTargetRetirement == nil && bloom.standardTargets == nil)

        bloom.renderUse = .init(hdrWorkingSpace: false, bloom: .standard, display: .sdr)
        owner.applyScenePostProcessing(.enabled)
        complete(view, 3, true)
        precondition(bloom.submittedSuppressions == [false, true, true, false])
        frozen(owner, before)
        stopped(owner)
    }

    static func standardBloomChangesBeforeNextPlayingTick() {
        let owner = SceneDesktopWallpaperSession()
        let surface = owner.attach(), view = surface.metalView
        let bloom = BloomAttachmentTransport()
        view.bloomPostProcess = bloom
        owner.scenePostProcessing = .enabled
        owner.supportsInPlaceStandardBloomChange = true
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
        owner.applyScenePostProcessing(.disabled)
        precondition(view.draws == 1 && owner.frameTimer === playingTimer)
        owner.setPlaybackPaused(true)
        let paused = owner.sceneClock.snapshot()
        precondition(simulatedFrames == 1 && bloom.submittedSuppressions == [false, true],
                     "pausing before the next playing tick must display the already frozen frame with Bloom disabled")
        complete(view, 1, true)
        precondition(bloom.standardTargets == nil && surface.didSubmitSimulationFrame)
        frozen(owner, paused)
        stopped(owner)
    }

    static func standardVolumeOutputChanges() {
        let owner = SceneDesktopWallpaperSession()
        let surface = owner.attach(), view = surface.metalView
        let high = SceneVolumeUse.rendered(.init(point: .fourPoint, spot: true))
        let shadow = SceneShadowUse.active([.init(family: .point, face: 0, limit: .receiverExtent)])
        owner.supportsInPlaceStandardVolumeChange = true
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
        owner.applySceneVolumeLighting(.disabled)
        precondition(view.draws == 1 && owner.frameTimer === playingTimer)
        owner.setPlaybackPaused(true)
        let paused = owner.sceneClock.snapshot()
        precondition(simulatedFrames == 1 && view.volumeLightingInputs == [true, false])
        precondition(surface.qualityStatus.completed?.volume == high, "quality tracks the last completed frame")
        complete(view, 1, true)
        precondition(surface.qualityStatus.completed?.volume == .disabled
            && surface.qualityStatus.completed?.shadow == shadow)

        view.renderVolumeUse = high
        owner.applySceneVolumeLighting(.enabled)
        complete(view, 2, true)
        precondition(view.volumeLightingInputs == [true, false, true] && simulatedFrames == 1)
        precondition(surface.qualityStatus.completed?.volume == high && surface.qualityStatus.completed?.shadow == shadow)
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

        owner.shadowsDisabled = true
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

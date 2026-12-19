import AppKit
import Metal
import QuartzCore
import simd

class SceneMetalView: NSView {
    let metalDevice: MTLDevice
    private let presentationStreamID: UInt64
    let renderer: SceneMetalRenderer
    let metalLayer: CAMetalLayer
    let requiresReadableDrawableWithoutBloomOrReflection: Bool
    let usesLinearDisplayOutput: Bool
    private(set) var hdrDisplayRequested: Bool
    var fitsCanvas: Bool { cameraAdjustment.layout == .fit }
    private(set) var cameraAdjustment: SceneCameraProjection.Adjustment
    private(set) var flippedHorizontally: Bool
    private(set) var allowsMouseParallax: Bool
    private var freeBackdropRGB: UInt32?
    var displayOutput: SceneDisplayMappingPostProcess.Output = .sRGB
    private let solidLayerTexture: MTLTexture?
    private var userPropertyTextureLoad: SceneUserPropertyTextureLoadResult
    private var userPropertyVideoSources: [SceneUserPropertyTextureIdentity: SceneVideoTextureSource] = [:]
    var imageTextures = SceneBaseImageTextureStore()
    private var spriteAnimations: [Int: SceneSpriteAnimation] = [:]
    private var spriteTextureSourceCount = 0
    var spriteAnimationLayerIDs: Dictionary<Int, SceneSpriteAnimation>.Keys { spriteAnimations.keys }
    private var specializedBaseTextureSamplings: [Int: SceneTextureSampling] = [:]
    private var videoSourceRegistry: SceneVideoTextureSourceRegistry?
#if DEBUG
    var debugDrawableUnavailableFrameCount: UInt64 = 0
    private let timelineFrameEvidence = SceneTimelineFrameEvidence.make(
        evidenceWindow: SceneDesktopWallpaperHost.usesDebugEvidenceWindow)
#endif
    var puppetGeometries: [Int: ScenePuppetMeshGeometry] = [:]
    var imagePipeline: SceneImageLayerPipeline?
    var particlePipeline: SceneParticleMetalPipeline?
    private var preparedTextSnapshot: SceneDynamicTextTextureStore.Snapshot?
    private(set) var submittedTextSnapshot: SceneDynamicTextTextureStore.Snapshot?
    private var firstFramePresentationRegistration:
        ((CAMetalDrawable) -> Bool)?
    private var dynamicImageTextures: SceneDynamicImageTextureProvider?
    weak var preparedBaseImages: ScenePreparedBaseImageResources?
    private var deferredBaseImageURLs: [Int: SceneResourceView.FileInput] = [:]
    private var adoptedDeferredBaseImageURLs: [Int: SceneResourceView.FileInput] = [:]
    private(set) var ordinaryTextureRevision: UInt64 = 0
    private(set) var hasPreparedOrdinaryTexture = false
    private(set) var hasPreparedSmallerTexture = false
    let offscreenTexturePool: SceneOffscreenTexturePool
    var pointerState = SceneSurfacePointerState()
    var sceneScriptPointerEvents = SceneSurfacePointerEventBuffer()
    var parallaxPointerSmoother: SceneParallaxPointerSmoother
    var trackingArea: NSTrackingArea?
    #if DEBUG
        let debugFrameCapture = SceneDebugFrameCapture()
    #endif

    var renderTargetResidentByteCost: Int {
        offscreenTexturePool.residentByteCost
            + renderer.dependencyRuntime.renderTargetResidentByteCost
            + renderer.imageCompositor.renderTargetResidentByteCost
            + renderer.staticModelDepthTargetPool.residentByteCost
            + (particlePipeline?.renderTargetResidentByteCost ?? 0)
    }

    /// Session adopts a complete resource revision between frame callbacks.
    /// Encoding only reads this immutable value, including every purpose.
    func adoptUserPropertyTextures(
        _ snapshot: SceneUserPropertyTextureLoadResult,
        videoSources: [SceneUserPropertyTextureIdentity: SceneVideoTextureSource] = [:]
    ) {
        userPropertyTextureLoad = snapshot
        userPropertyVideoSources = videoSources
        refreshOrdinaryTextureObservations()
        ordinaryTextureRevision &+= 1
    }

    func applyPresentation(adjustment: SceneCameraProjection.Adjustment,
                           flipped: Bool, allowsMouseParallax: Bool, freeBackdropRGB: UInt32? = nil) {
        let oldSize = metalLayer.drawableSize
        let oldPosition = metalLayer.position
        let oldAdjustment = cameraAdjustment
        let placementChanged = adjustment.horizontalPosition != oldAdjustment.horizontalPosition
            || adjustment.verticalPosition != oldAdjustment.verticalPosition
        let fitChanged = (adjustment.layout == .fit) != (oldAdjustment.layout == .fit)
        let fitPlacementChanged = adjustment.layout == .fit && placementChanged
        let projectionChanged = adjustment.layout != oldAdjustment.layout || adjustment.zoom != oldAdjustment.zoom
            || (adjustment.layout == .cover && adjustment.position != oldAdjustment.position)
            || (adjustment.layout == .free && placementChanged)
            || self.allowsMouseParallax != allowsMouseParallax
        let flipChanged = flippedHorizontally != flipped
        let backdrop = adjustment.layout == .free ? freeBackdropRGB : nil
        let backdropChanged = self.freeBackdropRGB != backdrop
        self.freeBackdropRGB = backdrop
        cameraAdjustment = adjustment
        self.allowsMouseParallax = allowsMouseParallax
        if fitChanged || fitPlacementChanged { updateDrawableSize() }
        if flipChanged {
            flippedHorizontally = flipped
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            metalLayer.setAffineTransform(CGAffineTransform(scaleX: flipped ? -1 : 1, y: 1))
            CATransaction.commit()
        }
        let fittedOriginChanged = fitPlacementChanged && metalLayer.position != oldPosition
        if fitChanged || fittedOriginChanged || flipChanged { updateMouseLocationInScreen(NSEvent.mouseLocation) }
        if oldSize == metalLayer.drawableSize {
            if projectionChanged { invalidateFramingOutput() }
            else if fittedOriginChanged || backdropChanged { onRenderInvalidated?() }
        }
    }
    init?(
        renderDescriptor: SceneRenderDescriptor, textureQuality: SceneTextureQuality,
        utilitySourceRoutes: [Int: SceneUtilityLayerSourceRoute.Resolution],
        verifiedXRayStageKeys: Set<SceneAuthoredEffectRenderPlan.EffectKey>,
        baseMaterialProviderBindings: SceneBaseMaterialProviderBindingProgram = .empty,
        stockNoiseTextures: SceneStockNoiseTextureStore = .empty,
        staticModelResources: ScenePreparedStaticModelResources = .empty,
        allowsProjectedSpotVolume: Bool = true,
        allowsSceneReflection: Bool = true,
        hasNoReflectionReceivers: Bool,
        usesScriptModels: Bool = false,
        bloomPreparation: SceneBloomConfiguration.Preparation,
        instantiatedSceneScriptTargets: Set<SceneDynamicTarget> = [],
        scriptSourceEvidence: [SceneScriptSourceEvidenceIR] = [],
        pipelineRepository: SceneImageEffectPipelineRepository,
        imageLayerPipeline: SceneImageLayerPipeline,
        resolvedMaterialRuntime: SceneResolvedMaterialRuntimeBridge,
        userPropertyTextureLoad: SceneUserPropertyTextureLoadResult = .empty,
        userPropertyVideoSources: [SceneUserPropertyTextureIdentity: SceneVideoTextureSource] = [:],
        hdrDisplayRequested: Bool,
        presentationStreamID: UInt64,
        firstFramePresentationRegistration:
            ((CAMetalDrawable) -> Bool)? = nil,
        frame: NSRect,
        cameraAdjustment: SceneCameraProjection.Adjustment = .init(),
        flippedHorizontally: Bool = false,
        allowsMouseParallax: Bool = true,
        freeBackdropRGB: UInt32? = nil
    ) {
        guard let renderer = SceneMetalRenderer(
            renderDescriptor: renderDescriptor, textureQuality: textureQuality,
            utilitySourceRoutes: utilitySourceRoutes,
            verifiedXRayStageKeys: verifiedXRayStageKeys,
            baseMaterialProviderBindings: baseMaterialProviderBindings,
            stockNoiseTextures: stockNoiseTextures,
            staticModelResources: staticModelResources,
            ordinaryRasterSampleCount: imageLayerPipeline.multisampleRasterSampleCount,
            allowsProjectedSpotVolume: allowsProjectedSpotVolume,
            allowsSceneReflection: allowsSceneReflection,
            hasNoReflectionReceivers: hasNoReflectionReceivers,
            usesScriptModels: usesScriptModels,
            preparesBloom: bloomPreparation == .pipeline,
            instantiatedSceneScriptTargets: instantiatedSceneScriptTargets,
            scriptSourceEvidence: scriptSourceEvidence,
            pipelineRepository: pipelineRepository, resolvedMaterialRuntime: resolvedMaterialRuntime
        ) else { return nil }
        metalDevice = renderer.device
        self.hdrDisplayRequested = hdrDisplayRequested
        self.presentationStreamID = presentationStreamID
        self.firstFramePresentationRegistration =
            firstFramePresentationRegistration
        self.renderer = renderer
        self.cameraAdjustment = cameraAdjustment
        self.freeBackdropRGB = cameraAdjustment.layout == .free ? freeBackdropRGB : nil
        self.flippedHorizontally = flippedHorizontally
        self.allowsMouseParallax = allowsMouseParallax
        solidLayerTexture = SceneSolidLayerTexture.make(device: renderer.device)
        self.userPropertyTextureLoad = userPropertyTextureLoad
        self.userPropertyVideoSources = userPropertyVideoSources
        let layer = CAMetalLayer()
        layer.device = renderer.device
        layer.pixelFormat = imageLayerPipeline.pixelFormat
        // Fix transfer for this surface's entire lifetime, including SDR
        // fallback. In-flight drawables must not change meaning on a toggle.
        usesLinearDisplayOutput = renderDescriptor.hdrEnabled
            && renderer.displayMappingPostProcess != nil && layer.pixelFormat == .rgba16Float
        layer.colorspace = CGColorSpace(name: usesLinearDisplayOutput
            ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB)
        // HDR terminal export needs blits even when optional mapping pipeline
        // preparation fails: accumulating scenes safely export retained raw.
        requiresReadableDrawableWithoutBloomOrReflection = renderDescriptor.persistsSceneColor
            || renderer.displayMappingPostProcess != nil
            || renderDescriptor.requiresReadableFramebuffer(
                sceneBackgroundLayerIDs: resolvedMaterialRuntime.sceneBackgroundLayerIDs,
                utilityCaptureLayerIDs: renderer.utilityCaptureLayerIDs,
                dependencyPlan: renderer.dependencyRuntime.plan
            )
        // Removing Bloom's PSOs must preserve readability for an existing MSAA color continuation.
        let rootMaySeedFromBloomDrawable = bloomPreparation == .zeroContribution && renderer.multisampleTargets != nil
        layer.framebufferOnly = !requiresReadableDrawableWithoutBloomOrReflection
            && !renderer.hasPreparedReflectionConsumers
            && renderer.bloomPostProcess == nil
            && !rootMaySeedFromBloomDrawable
        #if DEBUG
            debugFrameCapture.configure(layer)
        #endif
        layer.contentsGravity = .resizeAspect
        layer.frame = CGRect(origin: .zero, size: frame.size)
        if flippedHorizontally { layer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1)) }
        // Prime drawableSize so the very first render has a non-zero target.
        let initialScale = NSScreen.main?.backingScaleFactor ?? 1
        layer.contentsScale = initialScale
        layer.drawableSize = CGSize(width: frame.width * initialScale, height: frame.height * initialScale)
        metalLayer = layer
        offscreenTexturePool = SceneOffscreenTexturePool(
            device: metalDevice, pixelFormat: imageLayerPipeline.pixelFormat
        )
        parallaxPointerSmoother = SceneParallaxPointerSmoother()
        super.init(frame: frame)
        let backingLayer = CALayer()
        backingLayer.addSublayer(layer)
        self.layer = backingLayer
        wantsLayer = true
        imagePipeline = imageLayerPipeline
        if usesLinearDisplayOutput {
            NotificationCenter.default.addObserver(self, selector: #selector(displayEnvironmentChanged(_:)),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(displayEnvironmentChanged(_:)),
                name: NSWindow.didChangeScreenNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(displayEnvironmentChanged(_:)),
                name: NSWindow.didChangeScreenProfileNotification, object: nil)
        }
        updateDrawableSize()
        refreshDisplayOutput()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func setDisplayHDRRequested(_ requested: Bool) -> Bool {
        hdrDisplayRequested = requested
        return refreshDisplayOutput()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    // MARK: - Texture loading and diagnostics

    func loadImageLayers(
        privateMediaCacheDirectory: URL, resourceView: SceneResourceView,
        videoSourceRegistry: SceneVideoTextureSourceRegistry,
        preparedBaseImages: ScenePreparedBaseImageResources,
        spriteTextureLoader: SceneMultiImageSpriteTextureLoader,
        textureAnimationPlaybackRuntime: SceneTextureAnimationPlaybackRuntime,
        destroyedAuthoredLayerIDs: Set<Int>,
        preparePuppet: (SceneRenderDescriptor.Layer, ScenePuppetLayerLoad.PreparedPose, MTLTexture)
            -> ScenePuppetMeshGeometry.Outcome,
        textLoadMessages: [String] = [],
        logURL: URL? = nil
    ) {
        let loader = preparedBaseImages.textureLoader
        var resolver = SceneTexturePathResolver(
            resourceView: resourceView,
            descriptor: renderer.renderDescriptor
        )
#if DEBUG
        var report = SceneStartupReportBuffer(enabled: logURL != nil)
#endif
        var loaded = SceneBaseImageTextureStore()
        var loadedSpriteAnimations: [Int: SceneSpriteAnimation] = [:]
        var loadedSpecializedBaseTextureSamplings: [Int: SceneTextureSampling] = [:]
        var loadedVideoLayerCount = 0
        var preparedBaseImageHitCount = 0
        self.preparedBaseImages = preparedBaseImages
        puppetGeometries.removeAll(keepingCapacity: true)
        deferredBaseImageURLs.removeAll(keepingCapacity: true)
        adoptedDeferredBaseImageURLs.removeAll(keepingCapacity: true)
#if DEBUG
        report.append("Scene preview texture load report")
#endif

#if DEBUG
        report.append("camera: projection=cover parallax=\(renderer.renderDescriptor.camera.parallaxEnabled) amount=\(renderer.renderDescriptor.camera.parallaxAmount) delay=\(renderer.renderDescriptor.camera.parallaxDelay) mouseInfluence=\(renderer.renderDescriptor.camera.parallaxMouseInfluence)")
#endif

#if DEBUG
        report.append(SceneCameraShake.reportLine(renderer.renderDescriptor.camera))
#endif

#if DEBUG
        report.append("privateMediaCacheDirectory: \(privateMediaCacheDirectory.path)")
#endif

#if DEBUG
        report.append(contentsOf: userPropertyTextureLoad.reportLines)
#endif

#if DEBUG
        report.append(preparedBaseImages.reportLine)
#endif

        let imageLayers = renderer.renderDescriptor.layers.filter {
            $0.isImageRenderable && !destroyedAuthoredLayerIDs.contains($0.id)
        }
#if DEBUG
        report.append("imageLayerCount: \(imageLayers.count)")
#endif

#if DEBUG
        report.append("solidLayerCount: \(imageLayers.filter { $0.contentKind == "solid" }.count)")
#endif

#if DEBUG
        report.append(contentsOf: renderer.baseMaterialProviderBindings.reportLines())
#endif

        for layer in imageLayers {
#if DEBUG
            let name = report.isEnabled ? (layer.name ?? "(unnamed)") : ""
            let placementSummary = report.isEnabled
                ? renderer.debugPlacementSummary(for: layer) : ""
#endif
            let primaryTextureURL = layer.contentKind != "solid"
                || layer.staticBaseTexturePath != nil
                ? resolver.resolvePrimaryTexture(for: layer) : nil
            if layer.contentKind == "solid", primaryTextureURL == nil {
                guard let texture = solidLayerTexture else {
#if DEBUG
                    report.append("layer \(layer.id) \"\(name)\": procedural solid texture unavailable; \(placementSummary)")
#endif

                    continue
                }
                loaded.set(texture, candidate: nil, layerID: layer.id)
#if DEBUG
                if report.isEnabled {
                    let color = SIMD3(layer.colorRGB ?? [], fill: 1)
                    var message = String(
                        format: "layer %d \"%@\": OK procedural solid tint=(%.5f, %.5f, %.5f)",
                        layer.id, name, color.x, color.y, color.z
                    )
                    if let effectSummary = renderer.effectExecutionTelemetry.effectRuntimeSummary(for: layer.id) {
                        message += "; \(effectSummary)"
                    }
                    message += "; \(placementSummary)"
                    report.append(message)

                }
#endif

                continue
            }
            guard let url = primaryTextureURL else {
#if DEBUG
                report.append("layer \(layer.id) \"\(name)\": no texture URL (built-in or unresolvable); \(placementSummary)")
#endif

                continue
            }
            let preparedBaseImage = preparedBaseImages.outcome(
                for: layer.id,
                url: url,
                device: metalDevice
            )
            if case .failed(.resourceReadFailed)? = preparedBaseImage { continue }
            if preparedBaseImages.deferredLayerIDs.contains(layer.id),
               preparedBaseImage == nil
            {
                deferredBaseImageURLs[layer.id] = url
#if DEBUG
                report.append(
                    "layer \(layer.id) \"\(name)\":"
                        + " deferred-static-base; \(placementSummary)"
                )
#endif

                continue
            }
            let videoSource: SceneVideoTextureSource?
            do {
                if case .loaded? = preparedBaseImage {
                    videoSource = nil
                } else if let modelPath = layer.imagePath,
                   case let .video(sourceKey, file, _)? = preparedBaseImages.dynamicImageResources[modelPath.lowercased()]?.product,
                   url == resolver.resolvePrimaryTexture(modelPath: modelPath) {
                    videoSource = try videoSourceRegistry.source(sourceKey: sourceKey, preparedFile: file,
                        owner: .ordinary, layerID: layer.id, device: metalDevice,
                        onSourceCreationFailure: { loaded.markOrdinaryVideoUnavailable(layerID: layer.id) })
                } else {
                    videoSource = try videoSourceRegistry.source(
                        from: url, layerID: layer.id, cacheDirectory: privateMediaCacheDirectory,
                        device: metalDevice, loader: loader,
                        onSourceCreationFailure: { loaded.markOrdinaryVideoUnavailable(layerID: layer.id) })
                }
            } catch { loaded.markOrdinaryVideoUnavailable(layerID: layer.id); continue }
            if videoSource != nil {
                loadedVideoLayerCount += 1
#if DEBUG
                report.append("layer \(layer.id) \"\(name)\": mp4 payload video source ready (\(url.lastPathComponent)) [\(url.diagnosticPath)]"
                    + (renderer.effectExecutionTelemetry.effectRuntimeSummary(for: layer.id).map { "; \($0)" } ?? "") + "; \(placementSummary)")
#endif

                continue
            }
            let baseImage = preparedBaseImage ?? SceneBaseImageTextureLoad.load(
                from: url,
                usesPuppet: layer.puppetMeshPath != nil,
                loader: loader,
                spriteTextureLoader: spriteTextureLoader,
                device: metalDevice
            )
            if preparedBaseImage != nil {
                preparedBaseImageHitCount += 1
            }
            switch baseImage {
            case let .loaded(baseLoad):
                let texture = baseLoad.texture
#if DEBUG
                var puppetMessage: String?
#endif
                if let pose = preparedBaseImages.puppets.posesByLayerID[layer.id] {
                    let puppetOutcome = preparePuppet(layer, pose, texture)
                    if let product = puppetOutcome.geometryProduct {
                        loaded.setPuppetGeometry(product, samplingAtlas: texture,
                            samplingCandidate: baseLoad.candidate, layerID: layer.id)
                    } else if puppetOutcome.allowsMissingMeshTextureProduct {
                        loaded.set(texture, candidate: nil, layerID: layer.id)
                    }
#if DEBUG
                    if report.isEnabled { puppetMessage = "; \(puppetOutcome.message)" }
#endif

                } else if layer.puppetMeshPath == nil {
                    loaded.set(
                        texture,
                        candidate: baseLoad.candidate,
                        layerID: layer.id
                    )
                }
                // Texture animation belongs to the authored base-image
                // resource, not to the quad geometry.  A Puppet layer still
                // samples that TEX through its world-space GeometryProduct,
                // so publish the same prepared definition and playback time
                // to both geometry kinds.
                if let animation = baseLoad.animation {
                    let identity = url.diagnosticPath
                    if case .success = textureAnimationPlaybackRuntime.register(
                        layerID: layer.id,
                        sourceIdentity: identity,
                        animation: animation
                    ) {
                        loadedSpriteAnimations[layer.id] = animation
                    } else {
#if DEBUG
                        report.append(
                            "layer \(layer.id) \"\(name)\":"
                                + " conflicting texture-animation definition"
                        )
#endif

                    }
                }
                if let sampling = baseLoad.baseTextureSampling {
                    loadedSpecializedBaseTextureSamplings[layer.id] = sampling
                }
#if DEBUG
                if report.isEnabled {
                    var message = "layer \(layer.id) \"\(name)\": OK"
                        + " \(url.lastPathComponent) → \(texture.width)×\(texture.height)"
                        + " [\(url.diagnosticPath)]"
                    message += baseLoad.message
                    if preparedBaseImage != nil {
                        message += "; launch-prepared-static-base"
                    }
                    message += puppetMessage ?? ""
                    if let animation = baseLoad.animation {
                        message += animation.reportSummary
                    }
                    if let effectSummary = renderer.effectExecutionTelemetry.effectRuntimeSummary(for: layer.id) {
                        message += "; \(effectSummary)"
                    }
                    message += "; \(placementSummary)"
                    report.append(message)

                }
#endif

            case let .failed(failure):
#if DEBUG
                if report.isEnabled {
                    var message = SceneBaseImageTextureLoad.failureReportLine(
                        failure,
                        layer: .init(id: layer.id, name: name),
                        url: url,
                        placementSummary: placementSummary
                    )
                    if preparedBaseImage != nil {
                        message += "; launch-prepared-static-base"
                    }
                    report.append(message)

                }
#endif

            }
        }
        imageTextures = loaded
        refreshOrdinaryTextureObservations()
        spriteAnimations = loadedSpriteAnimations
        spriteTextureSourceCount = loadedSpriteAnimations.values.reduce(into: 0) {
            if $1.requiresSourceEncoding { $0 += 1 }
        }
        specializedBaseTextureSamplings = loadedSpecializedBaseTextureSamplings
#if DEBUG
        report.append(contentsOf: renderer.runtimeReportLines())
#endif

        dynamicImageTextures = SceneDynamicImageTextureProvider(
            resources: preparedBaseImages.dynamicImageResources,
            proceduralSolidTexture: solidLayerTexture
        )
#if DEBUG
        report.append(contentsOf: textLoadMessages)
#endif
        self.videoSourceRegistry = videoSourceRegistry
#if DEBUG
        report.append("")
#endif

#if DEBUG
        report.append(
            "prepared static base resource usage: hits=\(preparedBaseImageHitCount)"
        )
#endif

#if DEBUG
        report.append(
            "prepared static model layers: \(renderer.staticModelResources.preparedLayerIDs)"
        )
        report.append("prepared model shadows: \(renderer.staticModelResources.preparesShadows)")
#endif

#if DEBUG
        if report.isEnabled {
            let loadedLayerCount = loaded.textures.count + loadedVideoLayerCount
            let reportedLayerCount = report.layerEntryCount
            report.append("loaded: \(loadedLayerCount) / \(reportedLayerCount)")

        }
#endif

#if DEBUG
        report.write(to: logURL)
#endif

    }

    func retireSpriteAnimations(layerIDs: Set<Int>) {
        for layerID in layerIDs {
            guard let encodedSource = spriteAnimations.removeValue(forKey: layerID)
                .map(\.requiresSourceEncoding) else { continue }
            if encodedSource { spriteTextureSourceCount -= 1 }
            imageTextures[layerID] = nil
            specializedBaseTextureSamplings.removeValue(forKey: layerID)
        }
    }

    func adoptPreparedDeferredBaseImage(layerID: Int) -> Bool {
        if imageTextures[layerID] != nil { return true }
        guard let preparedBaseImages,
              let url = deferredBaseImageURLs[layerID],
              let outcome = preparedBaseImages.outcome(
                  for: layerID,
                  url: url,
                  device: metalDevice
              ) else { return false }
        switch outcome {
        case let .loaded(loaded):
            imageTextures.set(
                loaded.texture,
                candidate: loaded.candidate,
                layerID: layerID
            )
            specializedBaseTextureSamplings[layerID] = loaded.baseTextureSampling
            adoptedDeferredBaseImageURLs[layerID] = url
            deferredBaseImageURLs.removeValue(forKey: layerID)
            return true
        case .failed:
            return false
        }
    }

    /// Rolls back a deferred base-image adoption that has not crossed the
    /// host's all-surface property/frame barrier.  The host may have already
    /// adopted a peer surface when a later surface or live-state validation
    /// fails, so this inverse must be explicit rather than relying on the
    /// next visibility request to hide the partially adopted texture.
    func discardPreparedDeferredBaseImages(layerIDs: Set<Int>) {
        for layerID in layerIDs {
            guard let url = adoptedDeferredBaseImageURLs.removeValue(
                forKey: layerID
            ) else { continue }
            imageTextures[layerID] = nil
            specializedBaseTextureSamplings.removeValue(forKey: layerID)
            deferredBaseImageURLs[layerID] = url
        }
    }

    /// Clears rollback records after the property/resource transition has
    /// crossed the host barrier and become the surface's new committed state.
    func commitPreparedDeferredBaseImages(layerIDs: Set<Int>) {
        var installed = false
        for layerID in layerIDs {
            guard adoptedDeferredBaseImageURLs.removeValue(forKey: layerID) != nil,
                  let candidate = imageTextures.candidates[layerID], candidate.ordinaryMipReason != nil else { continue }
            installed = true
        }
        if installed {
            refreshOrdinaryTextureObservations()
            ordinaryTextureRevision &+= 1
        }
    }

    /// A masked author fallback is replaced for the next reset without invalidating the current output.
    @discardableResult
    func replacePreparedBaseImages(
        _ updates: [Int: SceneBaseImageTextureLoad.Loaded], ignoresMaskedChanges: Bool = false
    ) -> Bool {
        var affectsOutput = false
        for (layerID, loaded) in updates {
            guard let previous = imageTextures[layerID] else { continue }
            if previous !== loaded.texture {
                if ignoresMaskedChanges && hasReadyUserTexture(for: layerID) {
                    renderer.textureRegistry.retireLayerSource(layerID, matching: previous)
                } else {
                    affectsOutput = true
                }
            }
            if let product = imageTextures.geometryProducts[layerID] {
                imageTextures.setPuppetGeometry(product, samplingAtlas: loaded.texture,
                    samplingCandidate: loaded.candidate, layerID: layerID)
            } else {
                imageTextures.set(loaded.texture, candidate: loaded.candidate, layerID: layerID)
            }
            specializedBaseTextureSamplings[layerID] = loaded.baseTextureSampling
        }
        if affectsOutput {
            refreshOrdinaryTextureObservations()
            ordinaryTextureRevision &+= 1
        }
        return affectsOutput
    }

    private func hasReadyUserTexture(for layerID: Int) -> Bool {
        guard let property = renderer.baseMaterialProviderBindings.baseMaterialBindings[layerID]?.provider
            .userPropertyIdentity else { return false }
        if case .ready? = userPropertyTextureLoad.providerStates[property] { return true }
        return userPropertyVideoSources[property] != nil
    }

    private func refreshOrdinaryTextureObservations() {
        hasPreparedOrdinaryTexture = false
        hasPreparedSmallerTexture = false
        for candidate in userPropertyTextureLoad.textureCandidates.values {
            guard let use = candidate.ordinaryTextureUse else { continue }
            hasPreparedOrdinaryTexture = true
            hasPreparedSmallerTexture = hasPreparedSmallerTexture || use.isReduced
        }
        for (layerID, candidate) in imageTextures.candidates {
            guard let use = candidate.ordinaryTextureUse, !hasReadyUserTexture(for: layerID) else { continue }
            hasPreparedOrdinaryTexture = true
            if use.isReduced {
                hasPreparedSmallerTexture = true
                break
            }
        }
    }

    func didReplacePreparedParticleColors() {
        ordinaryTextureRevision &+= 1
    }

    func registerFirstPresentation(_ registration: @escaping (CAMetalDrawable) -> Bool) {
        firstFramePresentationRegistration = registration
    }

    struct SimulationFrame {
        let timing: SceneFrameTiming
        let context: SceneFrameContext
        let propertyRevision: UInt64?
        let camera: SceneParticleCameraFrame
        let projection: SceneMetalRendererFrameWorldProjection
        var particles: [SceneParticleDrawBatch]
        let topology: SceneScriptLayerTopologySnapshot
        var mediaThumbnail: SceneMediaThumbnailTextureStore.Snapshot
        let mediaInputGeneration: UInt64
        let spriteTimes: [Int: Float]
        let puppetAnimationFrame: ScenePuppetAnimationPlaybackRuntime.FrameSnapshot
        let puppetRenderFrames: [Int: ScenePuppetPlaybackState.RenderFrame]
        let attachmentFrames: ScenePuppetAttachmentFrameSnapshot
    }
    var onRenderInvalidated: (() -> Void)?
    var onDisplayOutputChanged: (() -> Void)?

    func retireOversizedModelShadows(faceLimit: Int) {
        offscreenTexturePool.retireOversizedModelShadows(faceLimit: faceLimit,
            pointAtlasWidthLimit: faceLimit * SceneStaticModelShadowProjection.pointAtlasColumns)
    }

    func retireReflectionSnapshots() {
        renderer.imageCompositor.resolvedMaterialRuntime?.submissions.retireReflectionSnapshots(in: offscreenTexturePool)
    }

    func retirePointVolumeDepth() -> Bool {
        offscreenTexturePool.retirePointVolumeDepth()
    }

    func renderFrame(
        simulationFrame: SimulationFrame?,
        bloom: SceneBloomConfiguration,
        shadowTier: SceneShadowQuality, volumeLighting: SceneVolumeLightingQuality = .enabled, usesPreparedMSAA: Bool = true,
        sceneReflectionEnabled: Bool? = nil,
        onReflectionSnapshotPublished: (() -> Void)? = nil,
        dynamicTextSnapshot: SceneDynamicTextTextureStore.Snapshot? = nil,
        collectsInitialVideoReadiness: Bool = false,
        textureUseRevision: UInt64? = nil,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil
    ) -> SceneMetalRenderer.FrameOutcome {
        guard let simulationFrame else {
            return .deferred(reasonCode: "simulation-frame-unavailable")
        }
        let timing = simulationFrame.timing
        let savedContext = simulationFrame.context
        let frameContext: SceneFrameContext
        if savedContext.screenSize != metalLayer.drawableSize || savedContext.allowsMouseParallax != allowsMouseParallax {
            let camera = renderer.renderDescriptor.camera
            frameContext = SceneFrameContext(timing: savedContext.timing,
                dynamicValues: savedContext.dynamicValues,
                canvasSize: CGSize(width: CGFloat(camera.orthoWidth ?? Float(metalLayer.drawableSize.width)),
                                   height: CGFloat(camera.orthoHeight ?? Float(metalLayer.drawableSize.height))),
                screenSize: metalLayer.drawableSize, pointer: savedContext.pointer,
                cameraParallaxPosition: savedContext.cameraParallaxPosition,
                cameraParallaxMouseInfluence: savedContext.cameraParallaxMouseInfluence,
                allowsMouseParallax: allowsMouseParallax,
                materialFunctionMutations: [], audioSpectrum: savedContext.audioSpectrum,
                cameraProperties: savedContext.cameraProperties)
        } else { frameContext = savedContext }
#if DEBUG
        timelineFrameEvidence?.record(streamID: presentationStreamID,
            frameIndex: frameContext.frameIndex, sceneTime: frameContext.sceneTime, snapshot: frameContext.dynamicValues)
#endif
        let frameProjection = simulationFrame.projection
        let cameraFrame = savedContext.screenSize == frameContext.screenSize && simulationFrame.camera.adjustment == cameraAdjustment
            ? simulationFrame.camera : renderer.makeCameraFrame(
                frameContext: frameContext, descriptor: frameProjection.descriptor,
                layersByID: frameProjection.layersByID, worldFrames: frameProjection.worldFrames,
                perspectiveReplayRootIDs: frameProjection.utilityExecution.perspectiveReplayRootIDs,
                adjustment: cameraAdjustment)
        let particleBatches = simulationFrame.particles
        let layerTopology = simulationFrame.topology
        let mediaThumbnail = simulationFrame.mediaThumbnail
        let spriteAnimationPlaybackTimes = simulationFrame.spriteTimes
        let puppetAnimationFrame = simulationFrame.puppetAnimationFrame
        let puppetRenderFrames = simulationFrame.puppetRenderFrames
        // Paused retries reuse this prepared frame without executing VM,
        // physics or pointer smoothing a second time.
        guard !shouldDeferResolvedMaterialFrame else {
            return .deferred(reasonCode: "resolved-material-frame-in-flight")
        }
        guard let frameUserTextures = SceneFrameUserPropertyTextureAssembly.make(
            prepared: userPropertyTextureLoad, videoSources: userPropertyVideoSources, timing: timing
        ) else { return .deferred(reasonCode: "user-property-video-frame-unavailable") }
#if DEBUG
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
           timing.frameIndex < debugDrawableUnavailableFrameCount {
            NSLog("MWX DEBUG SCENE: phase=drawable-unavailable frame=%llu surface=%llu", timing.frameIndex, presentationStreamID)
            return .deferred(reasonCode: "debug-drawable-unavailable")
        }
#endif
#if DEBUG
        let frameStart = performanceTelemetry.map { _ in ProcessInfo.processInfo.systemUptime }
#endif
        // Unconditional always-on drawable wait measurement; independent of
        // the telemetry-gated frameStart/drawableAcquired constants above.
#if DEBUG
        let hubDrawableWaitStart = ProcessInfo.processInfo.systemUptime
#endif
        if metalLayer.wantsExtendedDynamicRangeContent { refreshDisplayOutput() }
        guard let drawable = metalLayer.nextDrawable() else {
#if DEBUG
        ScenePerformanceCounterHub.shared.add(
                .drawableWaitMicros,
                ScenePerformanceCounterHub.micros(since: hubDrawableWaitStart)
            )
#endif
#if DEBUG
            performanceTelemetry?.recordDrawableMiss()
#endif

            return .deferred(reasonCode: "drawable-unavailable")
        }
#if DEBUG
        ScenePerformanceCounterHub.shared.add(
            .drawableWaitMicros,
            ScenePerformanceCounterHub.micros(since: hubDrawableWaitStart)
        )
#endif
#if DEBUG
        let drawableAcquired = performanceTelemetry.map { _ in ProcessInfo.processInfo.systemUptime }
#endif

        preparedTextSnapshot = dynamicTextSnapshot
        let dynamicImageSnapshot = dynamicImageTextures?.snapshot(topology: layerTopology) {
            preparedBaseImages?.preparedOrdinaryAlias(for: $0)
        }
        var spriteFrames: [Int: SceneBaseImageTextureSample] = [:]
        for (layerID, animation) in spriteAnimations {
            guard let texture = imageTextures[layerID],
                  let sampling = specializedBaseTextureSamplings[layerID] else { continue }
            let transform = animation.transform(at: spriteAnimationPlaybackTimes[layerID] ?? 0)
            spriteFrames[layerID] = renderer.dependencyRuntime.plan.requiredProviderLayerIDs.contains(layerID)
                ? .spriteFrame(transform, texture: texture, sampling: sampling)
                : .init(textureFrame: transform, sampling: sampling)
        }
        let frameImageTextures = SceneFrameLayerTextureAssembly.make(
            base: imageTextures, dynamicImage: dynamicImageSnapshot,
            dynamicText: dynamicTextSnapshot,
            videoSources: videoSourceRegistry?.layerSources(deviceRegistryID: metalDevice.registryID) ?? [:],
            retiredLayerIDs: layerTopology.destroyedAuthoredLayerIDs, spriteFrames: spriteFrames,
            timing: timing,
            collectsInitialVideoReadiness: collectsInitialVideoReadiness
        )
        #if DEBUG
            let linearCapture = usesLinearDisplayOutput
            let compositionCaptureRequestID = SceneDesktopWallpaperHost.usesDebugEvidenceWindow
                ? debugFrameCapture.pendingRequestID : nil
            let frameReadback: (MTLTexture, MTLCommandBuffer) -> Void = { [debugFrameCapture] texture, buffer in
                debugFrameCapture.encodeIfRequested(texture: texture, commandBuffer: buffer,
                    linearSRGB: linearCapture)
            }
        #else
            let compositionCaptureRequestID: UInt64? = nil
            let frameReadback: ((MTLTexture, MTLCommandBuffer) -> Void)? = nil
        #endif
#if DEBUG
        if let frameStart, let drawableAcquired {

performanceTelemetry?.recordPreparation(
                drawableWait: drawableAcquired - frameStart,
                preEncode: ProcessInfo.processInfo.systemUptime - drawableAcquired
            )

        }
#endif
        let presentationRegistration = firstFramePresentationRegistration
        let onDrawableWillPresent: ((CAMetalDrawable) -> Void)?
        if presentationRegistration != nil || performanceTelemetry != nil {
            onDrawableWillPresent = { [weak self, presentationStreamID] drawable in
                self?.firstFramePresentationRegistration = nil
                _ = presentationRegistration?(drawable)
#if DEBUG
                performanceTelemetry?.recordWillPresent(
                    drawable,
                    streamID: presentationStreamID
                )
#endif

            }
        } else {
            onDrawableWillPresent = nil
        }
        let outcome = renderer.renderFrame(
            collectsInitialVideoReadiness: collectsInitialVideoReadiness,
            textureUseRevision: textureUseRevision,
            compositionCaptureRequestID: compositionCaptureRequestID,
            imageTextures: frameImageTextures,
            layerTopology: layerTopology,
            userPropertyTextures: frameUserTextures.textures,
            userPropertyTextureStates: frameUserTextures.states,
            mediaThumbnail: mediaThumbnail,
            specializedBaseTextureSamplings: specializedBaseTextureSamplings,
            imagePipeline: imagePipeline,
            frameProjection: frameProjection,
            particleBatches: particleBatches,
            particlePipeline: particlePipeline,
            offscreenTexturePool: offscreenTexturePool,
            frameContext: frameContext, bloom: bloom,
            shadowDimensionLimit: shadowTier.directionalDimensionLimit, volumeLighting: volumeLighting, usesPreparedMSAA: usesPreparedMSAA,
            sceneReflectionEnabled: sceneReflectionEnabled,
            onReflectionSnapshotPublished: onReflectionSnapshotPublished,
            cameraFrame: cameraFrame,
            freeBackdrop: freeBackdropRGB.flatMap { rgb in solidLayerTexture.map { (rgb, $0) } },
            encodeSourceUpdates: { [puppetGeometries, puppetRenderFrames, puppetAnimationFrame, spriteAnimations, spriteTextureSourceCount, spriteAnimationPlaybackTimes] commandBuffer, transaction, modelFrame in
                // Atlas UVs are already produced above; only a multi-image
                // TEX can encode source work. Keep the original producer order.
                if spriteTextureSourceCount > 0 {
                    for (layerID, animation) in spriteAnimations {
                        guard let playbackTime =
                            spriteAnimationPlaybackTimes[layerID] else { continue }
                        animation.encode(
                            playbackTime: playbackTime,
                            commandBuffer: commandBuffer, transaction: transaction
                        )
                    }
                }
                for (layerID, frame) in puppetRenderFrames {
                    guard let geometry = puppetGeometries[layerID],
                          let samples = puppetAnimationFrame[layerID] else { continue }
                    geometry.publish(frame: frame, animationFrame: samples,
                        sceneTime: frameContext.sceneTime,
                        frameIndex: frameContext.dynamicValues.frameIndex,
                        commandBuffer: commandBuffer, transaction: transaction)
                    if case .direct = frame.geometry {
                        modelFrame.publishDirectModelMesh(geometry.directModelMesh(on: commandBuffer),
                            for: layerID, on: commandBuffer)
                    }
                }
            },
            encodeFrameReadback: frameReadback,
            performanceTelemetry: performanceTelemetry,
            onDrawableWillPresent: onDrawableWillPresent,
            displayOutput: displayOutput,
            displayHDRRequest: !hdrDisplayRequested ? .off
                : metalLayer.wantsExtendedDynamicRangeContent ? .enabled : .targetUnavailable,
            to: drawable
        )
        if !outcome.isPrepared { preparedTextSnapshot = nil }
        return outcome
    }

    func commitPreparedFrameTexturePublication() {
        renderer.commitFrameTexturePublication()
    }

    func discardPreparedFrameTexturePublication() {
        renderer.discardFrameTexturePublication()
    }

    func commitPreparedMaterialAssetFrame() {
        renderer.commitResolvedMaterialAssetFrame()
    }

    func discardPreparedMaterialAssetFrame() {
        renderer.discardResolvedMaterialAssetFrame()
    }

    func commitPreparedDynamicTextFrame() {
        submittedTextSnapshot = preparedTextSnapshot ?? submittedTextSnapshot
        preparedTextSnapshot = nil
    }

    func discardPreparedDynamicTextFrame() {
        preparedTextSnapshot = nil
    }
}

import Foundation
import Metal
import QuartzCore
import simd

nonisolated extension SceneMetalRenderer {
    /// A local dependency miss skips this layer; an identity failure stops
    /// the caller's loop. The caller retains its utility defer in both cases.
    func encodeImageLayer(
        layer: SceneRenderDescriptor.Layer,
        baseSource: SceneBaseMaterialTextureSource,
        imageTextures: SceneBaseImageTextureSnapshot,
        imagePipeline: SceneImageLayerPipeline,
        specializedBaseTextureSamplings: [Int: SceneTextureSampling],
        resolvedMaterialFrameTargetPlans: [Int: SceneResolvedMaterialFrameTargetPlan],
        frameContext: SceneFrameContext,
        frameWorldFrames: [Int: simd_float4x4],
        cameraFrame: SceneParticleCameraFrame,
        model: simd_float4x4,
        mvp: simd_float4x4,
        usesPerspective: Bool,
        layerAlpha: Float,
        sourceMaterialAlpha: Float,
        viewportSize: CGSize,
        time: Float,
        offscreenTexturePool: SceneOffscreenTexturePool?,
        frameLightSnapshot: SceneLightSnapshot,
        reflection: ReflectionFrame,
        environmentSource: ((MTLCommandBuffer) -> SceneFrameTextureResource?)?,
        modelFrame: StaticModelFrame,
        layerMainPass: SceneMainPassEncoder,
        commandBuffer: MTLCommandBuffer,
        effectExecutionTrace: SceneEffectExecutionFrameTrace?
    ) -> (stop: Bool, outcome: SceneImageLayerCompositor.DrawOutcome?) {
        let texture = baseSource.texture
        let resolvedFramePlan = resolvedMaterialFrameTargetPlans[layer.id]
        let preparedSlots = resolvedFramePlan == nil
            ? nil
            : imageCompositor
                .preparedResolvedMaterialExternalDependencySlots(
                    layerID: layer.id
                )
        let requiresDependencyEffect = (
            resolvedFramePlan?.consumesExternalPrimaryDependency
                ?? dependencyRuntime.requiresEffect(for: layer.id)
        ) && preparedSlots?.isEmpty != true
        let dependencyResolution = resolveDependencyEffectInputs(
            layerID: layer.id,
            requiresDependencyEffect: requiresDependencyEffect,
            hasResolvedFramePlan: resolvedFramePlan != nil,
            preparedSlots: preparedSlots,
            dependencyRuntime: dependencyRuntime,
            textureRegistry: textureRegistry
        )
        let dependencyEffects = dependencyResolution.dependencyEffects
        let resolvedDependencyFailure = dependencyResolution.failure
        let geometryProduct = imageTextures.geometryProducts[layer.id]
        guard let terminal = imageLayerTerminalInputs(layerID: layer.id, model: model,
            cameraFrame: cameraFrame, usesPerspective: usesPerspective,
            frameLightSnapshot: frameLightSnapshot, modelFrame: modelFrame,
            pass: layerMainPass, commandBuffer: commandBuffer) else { return (true, nil) }
        let terminalMaterialState = terminal.state
        let terminalDepth = terminal.depth
        let fog = terminal.fog
        let cursorInverse = SceneLayerCursorGeometry.preciseInverseModelViewProjection(mvp)
        let cursorUV = SceneLayerCursorGeometry.layerUV(
            mouseNormalized: frameContext.pointer.current,
            inverseModelViewProjection: cursorInverse
        )
        let previousCursorUV = SceneLayerCursorGeometry.layerUV(
            mouseNormalized: frameContext.pointer.previous,
            inverseModelViewProjection: cursorInverse
        )
        let effectSourceExtent: SceneLayerEffectSourceExtent?
        if layer.contentKind == "solid", let resolvedFramePlan {
            let extent = resolvedFramePlan.allocation.graphPlan.fullFramePair.descriptor.extent
            effectSourceExtent = SceneLayerEffectSourceExtent(pixelSize: CGSize(
                width: extent.width, height: extent.height
            ))
        } else if layer.contentKind == "solid" {
            effectSourceExtent = SceneCaptureGeometryResolver
                .projectedPixelSize(
                    layerMVP: mvp,
                    viewportSize: viewportSize
                )
                .flatMap(SceneLayerEffectSourceExtent.init(pixelSize:))
        } else {
            effectSourceExtent = SceneLayerEffectSourceExtent.resolve(
                publishedRenderSizeWH:
                    imageTextures.layerSourceRenderSize(for: layer.id),
                authoredRenderSizeWH: layer.renderSizeWH,
                candidateMappedSize: baseSource.candidate?.mappedSize
            )
        }
        var terminalLayer = layer
        if layer.contentKind == "text", terminalMaterialState?.depthWrite == .disabled {
            terminalLayer.imageMaterialRenderState = terminalMaterialState
        }
        var request = SceneImageLayerDrawRequest(
            layer: terminalLayer,
            texture: texture,
            baseTextureCandidate: baseSource.candidate,
            baseTextureSampling: specializedBaseTextureSamplings[layer.id],
            masks: .empty,
            textureFrame: baseSource.spriteFrame?.textureFrame ?? .identity,
            mvp: mvp,
            uniforms: SceneImageLayerUniformValues(
                time: time,
                alpha: layerAlpha,
                cursorUV: cursorUV ?? .zero,
                previousCursorUV: previousCursorUV ?? cursorUV ?? .zero,
                cursorIsInside: frameContext.pointer.isInside && cursorUV != nil,
                previousCursorIsInside: frameContext.pointer.isInside
                    && previousCursorUV != nil,
                primaryButtonIsDown: frameContext.pointer.isPrimaryButtonDown,
                frameTime: Float(frameContext.frameTime),
                tint: baseSource.usesAuthoredLayerColor
                    ? SceneDynamicLayerValues.color(
                        layerID: layer.id,
                        authoredValue: layer.colorRGB,
                        snapshot: frameContext.dynamicValues
                    )
                    : SIMD3(repeating: 1),
                brightness: SceneDynamicLayerValues.brightness(
                    layerID: layer.id, authoredValue: layer.brightness,
                    snapshot: frameContext.dynamicValues)
            ),
            sourceMaterialAlpha: sourceMaterialAlpha,
            sourceMaterialColor: baseMaterialProviderBindings.sourceMaterialColor(
                        layer: layer, snapshot: frameContext.dynamicValues
                    ),
            offscreenTexturePool: offscreenTexturePool,
            resolvedMaterialFrameTargetPlan:
                resolvedFramePlan,
            effectSourceExtent: effectSourceExtent,
            requiresSourceCopy: false,
            finalCompositeAlpha: nil,
            dependencyEffects: dependencyEffects,
            requiresDependencyEffect: requiresDependencyEffect,
            blocksStaticLayerSourcePassthrough:
                dependencyRuntime.blocksStaticLayerSourcePassthrough(
                    for: layer.id
                ),
            dynamicValues: frameContext.dynamicValues,
            audioSpectrum: frameContext.audioSpectrum,
            geometryProduct: geometryProduct,
            distanceFog: fog
        )
        request.terminalMaterialState = terminalMaterialState
        request.terminalDepth = terminalDepth
        request.terminalMVP = terminalDepth == nil ? nil : SceneMatrix.reversingDepth(mvp)
        if let environmentSource, let geometryProduct,
           geometryProduct.prepare == nil, layer.effects.isEmpty, !usesPerspective, layerMainPass.isSceneRoot,
           layerMainPass.rasterSampleCount == 1, resolvedFramePlan == nil,
           !requiresDependencyEffect, geometryProduct.samplingTexture === texture,
           let profile = baseMaterialProviderBindings.lightingProfile(for: layer),
           profile.reflectsFromPuppetGeometry {
            if let material = preparePuppetReflection(profile: profile, model: model,
                camera: cameraFrame, layer: layer, pipeline: pipelineRepository.puppetReflection) {
                request.puppetReflection = environmentSource(commandBuffer).map(material.binding)
            }
        } else {
            preparePlainSourceLighting(request: &request, snapshot: frameLightSnapshot,
                model: model, worldFrame: frameWorldFrames[layer.id] ?? SceneMatrix.identity(),
                cameraFrame: cameraFrame, usesPerspective: usesPerspective,
                environmentSource: reflection.scratchReady ? environmentSource : nil,
                preparedResolution: modelFrame.plainLighting[layer.id])
        }
        let explicitLayerSourcePublication = imageTextures
            .explicitLayerSourcePublication(
                for: layer.id,
                matching: texture
            )
        let layerSourceGraphFallbackPublisher: ((MTLTexture) -> Bool)?
        if geometryProduct == nil,
           dependencyRuntime.requiresDemandedGraphOutputCapture(for: layer.id) {
            layerSourceGraphFallbackPublisher = { fallbackTexture in
                guard fallbackTexture === texture else { return false }
                return dependencyRuntime
                    .captureGraphSourceFallbackIfRequired(
                        layer: layer,
                        sourceTexture: fallbackTexture,
                        sourceCandidate: baseSource.candidate,
                        spriteFrame: baseSource.spriteFrame,
                        usesAuthoredLayerColor:
                            baseSource.usesAuthoredLayerColor,
                        layerMVP: mvp,
                        viewportSize: viewportSize,
                        pipeline: imagePipeline,
                        textureRegistry: textureRegistry,
                        mainPass: layerMainPass
                    ) == .published
            }
        } else {
            layerSourceGraphFallbackPublisher = nil
        }
        let resolvedMaterialGraphOutputPublisher: ((
            MTLTexture,
            SceneTextureContent
        ) -> SceneGraphOutputPublicationResult)?
        if dependencyRuntime.requiresDemandedGraphOutputCapture(
            for: layer.id
        ) {
            resolvedMaterialGraphOutputPublisher = { graphOutput, content in
                dependencyRuntime.publishGraphOutputIfRequired(
                    layerID: layer.id,
                    texture: graphOutput,
                    publicationRole: .visibleMainLoop,
                    textureRegistry: textureRegistry,
                    commandBuffer: commandBuffer,
                    geometryProduct: geometryProduct,
                    content: content,
                    imagePipeline: imagePipeline,
                    retainAuxiliary: layerMainPass.retainAuxiliaryRelease
                ) ?? .invalid(
                    reasonCode: "named-provider-publication-route-missing"
                )
            }
        } else {
            resolvedMaterialGraphOutputPublisher = nil
        }
        if let reasonCode = resolvedDependencyFailure {
            dependencyRuntime.recordBindingFailure(for: layer.id)
            imageCompositor.recordResolvedMaterialFramePreflightFailure(
                reasonCode
            )
            return (true, nil)
        }
        if request.requiresDependencyEffect,
           request.dependencyEffects.isEmpty, resolvedFramePlan == nil {
            dependencyRuntime.recordBindingFailure(for: layer.id)
            return (false, nil)
        }
        let drawOutcome = imageCompositor.drawOutcome(
            request,
            explicitLayerSourcePublication: explicitLayerSourcePublication,
            resolvedMaterialGraphOutputPublisher:
                resolvedMaterialGraphOutputPublisher,
            layerSourceGraphFallbackPublisher:
                layerSourceGraphFallbackPublisher,
            allowsUnpublishedStaticSourceDraw:
                layerSourceGraphFallbackPublisher == nil,
            pipeline: imagePipeline,
            mainPass: layerMainPass,
            executionTrace: effectExecutionTrace,
            executionOrigin: Self.effectExecutionOrigin(
                for: layer.contentKind
            )
        )
        if case .layerSourcePassthrough = drawOutcome {
#if DEBUG
            ScenePerformanceCounterHub.shared.bump(.fallbackBranches)
#endif
        }
        return (false, drawOutcome)
    }

    func puppetReflectionMaterial(_ profile: SceneBaseMaterialLightingProfile)
        -> (normal: SceneTextureSlotBinding, encoding: UInt32, map: SceneTextureSlotBinding?)? {
        guard let asset = profile.normalAsset,
              case let .ready(normal, encoding) = SceneBaseMaterialLitCapturePayload.TextureInput.resolve(
                textureRegistry.lookup(.asset(asset))) else { return nil }
        switch profile.mapSource {
        case let .asset(asset):
            guard case let .ready(map, _) = SceneBaseMaterialLitCapturePayload.TextureInput.resolve(
                textureRegistry.lookup(.asset(asset)), kind: .materialMap) else { return nil }
            return (normal, encoding, map)
        case .disabled:
            return (normal, encoding, nil)
        case .invalid, .unsupported:
            return nil
        }
    }

    func preparePuppetReflection(
        profile: SceneBaseMaterialLightingProfile, model: simd_float4x4, camera: SceneParticleCameraFrame,
        layer: SceneRenderDescriptor.Layer, pipeline: MTLRenderPipelineState?
    ) -> ScenePuppetReflectionBinding.Material? {
        guard let pipeline,
              let reflectivity = profile.reflection, let scalars = profile.scalarMaterial,
              let (normal, normalEncoding, map) = puppetReflectionMaterial(profile) else { return nil }
        let x = SIMD3(model.columns.0.x, model.columns.0.y, model.columns.0.z)
        let y = SIMD3(model.columns.1.x, model.columns.1.y, model.columns.1.z)
        var axis = simd_cross(x, y)
        let length = simd_length(axis)
        guard length > 0, length.isFinite else { return nil }
        axis *= (simd_dot(axis, SIMD3(model.columns.2.x, model.columns.2.y, model.columns.2.z)) < 0 ? -1 : 1) / length
        let components: UInt32 = map.map {
            let flags = (($0.sampling.rawFlags ?? 0) >> 20) & 7
            return (flags | profile.mapRequiredComponents) & profile.mapAllowedComponents
        } ?? 0
        let normalFrame = normal.uvTransform
        let mapFrame = map?.uvTransform
        return .init(pipeline: pipeline, normal: normal.texture, map: map?.texture,
            uniforms: .init(model: model, viewProjection: camera.viewProjection(for: layer),
                normalAxis: SIMD4(axis, 0), view: camera.materialView(usesPerspective: false),
                normalFrame0: SIMD4(normalFrame.origin.x, normalFrame.origin.y, normalFrame.xAxis.x, normalFrame.xAxis.y),
                normalFrame1: SIMD4(normalFrame.yAxis.x, normalFrame.yAxis.y, 0, 0),
                mapFrame0: SIMD4(mapFrame?.origin.x ?? 0, mapFrame?.origin.y ?? 0, mapFrame?.xAxis.x ?? 0, mapFrame?.xAxis.y ?? 0),
                mapFrame1: SIMD4(mapFrame?.yAxis.x ?? 0, mapFrame?.yAxis.y ?? 0, 0, 0),
                material: SIMD4(scalars.x, scalars.y, reflectivity.x, reflectivity.y),
                sampling: SIMD4(normal.sampling.imageLayerUniformMode, normalEncoding,
                    map?.sampling.imageLayerUniformMode ?? 0, components)))
    }

    func preparePuppetAtlasSurface(
        profile: SceneBaseMaterialLightingProfile, geometry: SceneGeometryProduct,
        model: simd_float4x4, camera: SceneParticleCameraFrame, layer: SceneRenderDescriptor.Layer,
        lighting: SceneLightSnapshot?, dynamicValues: SceneDynamicSnapshot,
        environmentSource: ((MTLCommandBuffer) -> SceneFrameTextureResource?)?
    ) -> ScenePuppetAtlasSurface? {
        guard let encodeMesh = geometry.encodeAtlasMesh else { return nil }
        if profile.lightsFromPuppetAtlas, let pipeline = pipelineRepository.puppetAtlasLighting,
           case let .payload(lit) = makeLitCapturePayload(profile: profile, snapshot: lighting,
                dynamicValues: dynamicValues, layerModelMatrix: model, layerWorldFrame: model,
                usesPerspective: false, cameraFrame: camera, sceneViewProjection: camera.viewProjection(for: layer),
                environmentSource: environmentSource, geometryProduct: geometry, atlasPipeline: pipeline) {
            let layerID = layer.id
            return .init(needsEnvironment: lit.requiresReflection && environmentSource != nil) { buffer, target in
                guard geometry.isPreparedForPublication(buffer),
                      let lit = lit.resolvingEnvironment(for: target, commandBuffer: buffer) else { return nil }
                return { encoder, source, target, uniforms, trace in
                    encoder.setCullMode(.none)
                    lit.pipeline.bind(encoder: encoder, bindsQuad: false)
                    guard lit.pipeline.drawLayer(texture: source, normalTexture: lit.normalTexture,
                        materialMapTexture: lit.materialMapTexture, environmentTexture: lit.environmentTexture,
                        mvp: matrix_identity_float4x4, uniforms: uniforms, litPayload: lit.lights,
                        encoder: encoder, encodeMesh: encodeMesh) else { return }
                    lit.recordEnvironmentSample()
#if DEBUG
                    trace?.recordComposition(.init(kind: "geometry-atlas-lighting", layerID: layerID,
                        source: .init(source, role: "base-color"), target: .init(target, role: "graph-source"),
                        access: "indexed-draw", outcome: "draw-encoded"))
                    if let environment = lit.environmentTexture {
                        trace?.recordComposition(.init(kind: "geometry-atlas-reflection", layerID: layerID, slot: 3,
                            source: .init(environment, role: "scene-environment"), target: .init(target, role: "graph-source"),
                            access: "texture-bind", outcome: "draw-encoded", details: lit.environmentProducerDetails))
                    }
#endif
                }
            }
        }
        guard let environmentSource,
              let material = preparePuppetReflection(profile: profile, model: model,
                    camera: camera, layer: layer, pipeline: pipelineRepository.puppetAtlasReflection)
        else { return nil }
        let layerID = layer.id
        return .init(needsEnvironment: true) { buffer, _ in
            guard geometry.isPreparedForPublication(buffer), let environment = environmentSource(buffer) else { return nil }
            let reflection = material.binding(environment)
            return { encoder, source, target, uniforms, trace in
                encoder.setCullMode(.none)
                reflection.bind(encoder: encoder, texture: source, mvp: matrix_identity_float4x4, layer: uniforms)
                if encodeMesh(encoder) {
                    reflection.observeSample?()
#if DEBUG
                    trace?.recordComposition(.init(kind: "geometry-atlas-reflection", layerID: layerID, slot: 5,
                        source: .init(reflection.environment, role: "scene-environment"),
                        target: .init(target, role: "graph-source"), access: "texture-bind",
                        outcome: "draw-encoded", details: reflection.observedProducer.map {
                            ["producerFrameIndex": String($0.frameIndex),
                             "producerSubmission": $0.commandBufferObservationID.uuidString]
                        }))
#endif
                }
            }
        }
    }

    func encodePreparedImageLayerOutput(
        layer: SceneRenderDescriptor.Layer,
        geometryProduct: SceneGeometryProduct?,
        imagePipeline: SceneImageLayerPipeline,
        model: simd_float4x4,
        mvp: simd_float4x4,
        cameraFrame: SceneParticleCameraFrame,
        usesPerspective: Bool,
        time: Float,
        frameLightSnapshot: SceneLightSnapshot,
        modelFrame: StaticModelFrame,
        layerMainPass: SceneMainPassEncoder,
        commandBuffer: MTLCommandBuffer,
        effectExecutionTrace: SceneEffectExecutionFrameTrace?
    ) -> (stop: Bool, outcome: SceneImageLayerCompositor.DrawOutcome?) {
        guard let result = imageCompositor.resolvedMaterialRuntime?.outputForComposite(
            layerID: layer.id, commandBuffer: commandBuffer) else { return (false, nil) }
        switch result {
        case let .failed(reasonCode):
            imageCompositor.recordResolvedMaterialFramePreflightFailure(reasonCode)
            return (true, nil)
        case let .encoded(texture, ticket):
            guard let terminal = imageLayerTerminalInputs(layerID: layer.id, model: model,
                cameraFrame: cameraFrame, usesPerspective: usesPerspective,
                frameLightSnapshot: frameLightSnapshot, modelFrame: modelFrame,
                pass: layerMainPass, commandBuffer: commandBuffer) else { return (true, nil) }
            // Source color/coverage and effect inputs are already in the
            // output; this request enters only the shared final compositor.
            var request = SceneImageLayerDrawRequest(layer: layer, texture: texture,
                masks: .empty, textureFrame: .identity, mvp: mvp,
                uniforms: .init(time: time, alpha: 1, cursorUV: .zero),
                offscreenTexturePool: nil, effectSourceExtent: nil,
                requiresSourceCopy: false, finalCompositeAlpha: nil,
                geometryProduct: geometryProduct, distanceFog: terminal.fog)
            request.terminalMaterialState = terminal.state
            request.terminalDepth = terminal.depth
            request.terminalMVP = terminal.depth == nil ? nil : SceneMatrix.reversingDepth(mvp)
            return (false, imageCompositor.drawPreparedOutput(request, ticket: ticket,
                pipeline: imagePipeline, mainPass: layerMainPass,
                executionTrace: effectExecutionTrace,
                executionOrigin: Self.effectExecutionOrigin(for: layer.contentKind)))
        }
    }

    private func imageLayerTerminalInputs(
        layerID: Int,
        model: simd_float4x4,
        cameraFrame: SceneParticleCameraFrame,
        usesPerspective: Bool,
        frameLightSnapshot: SceneLightSnapshot,
        modelFrame: StaticModelFrame,
        pass: SceneMainPassEncoder,
        commandBuffer: MTLCommandBuffer
    ) -> (state: SceneMaterialRenderState?, depth: SceneImageLayerTerminalDepthBinding?, fog: SceneImageDistanceFogUniforms)? {
        let terminalMaterialState = modelFrame.imageMaterialStates[layerID]
        let terminalDepth: SceneImageLayerTerminalDepthBinding?
        if terminalMaterialState?.requiresDepthAttachment == true {
            guard let binding = modelFrame.terminalDepthBinding(
                pass: pass, commandBuffer: commandBuffer) else {
                // Qualification already reserved this exact frame/pass. Losing
                // it now is an identity/lifecycle failure, not a visual fallback.
                modelFrame.sceneDepthFailureReason = "image-terminal-depth-binding-invalid"
                return nil
            }
            terminalDepth = binding
        } else { terminalDepth = nil }
        // The native camera contract is proven for world-space images.
        // Orthographic Fog's distance domain remains unproven; neither canvas
        // depth nor the fitted perspective eye is established by current probes.
        let fog = cameraFrame.defaultsToPerspective && usesPerspective ? SceneImageDistanceFogUniforms(
            color: frameLightSnapshot.distanceFogColor,
            range: frameLightSnapshot.distanceFogRange,
            cameraRelativeOrigin: model.columns.3
                - SIMD4(cameraFrame.perspectiveEyePosition, 0),
            modelX: model.columns.0,
            modelY: model.columns.1
        ) : .init()
        return (terminalMaterialState, terminalDepth, fog)
    }
}

nonisolated extension ScenePuppetReflectionBinding.Material {
    func binding(_ environment: SceneFrameTextureResource) -> ScenePuppetReflectionBinding {
        let texture = environment.publication.texture
        let sample = environment.recordEnvironmentSample
        let binding = ScenePuppetReflectionBinding(pipeline: pipeline, normal: normal,
            materialMap: map, environment: texture, observeSample: sample, uniforms: uniforms)
#if DEBUG
        var observed = binding
        if case let .provider(.sceneEnvironment(_, _, producer)) = environment.publication.candidate.identity {
            observed.observedProducer = (producer.frameIndex, producer.commandBufferObservationID)
        }
        return observed
#else
        return binding
#endif
    }
}

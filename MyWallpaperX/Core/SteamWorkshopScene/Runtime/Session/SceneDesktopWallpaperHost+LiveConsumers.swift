import Foundation

extension SceneDesktopWallpaperHost {
    static func prepareUserTextures(
        urls: [String: URL], requiredKeys: Set<String>, runtimeDescriptor: SceneRenderDescriptor,
        instances: [Int: SceneDocument.SceneLayerMaterialInstance],
        bindings: SceneBaseMaterialProviderBindingProgram, graphDemands: Set<SceneUserPropertyTextureIdentity>,
        resources: ScenePreparedDeviceResources, performanceLimit: Int?,
        automaticConstraints: ScenePreparedBaseImageResources.AutomaticMipConstraints?,
        videoCacheDirectory: URL, cancellation: SceneWallpaperLaunchCancellation?
    ) throws -> (load: SceneUserPropertyTextureLoadResult, demands: Set<SceneUserPropertyTextureIdentity>,
                 budget: SceneUserPropertyTextureLoader.ColorBudget,
                 projection: [String: SceneAutomaticTextureProjection.Source]) {
        let exact = graphDemands.union(resources.staticModels.userPropertyDemands)
        let demands = exact.union(bindings.userPropertyDemands)
            .union(runtimeDescriptor.texturePropertyKeys.compactMap {
                SceneUserPropertyTextureIdentity(propertyKey: $0, purpose: .premultipliedColor)
            })
        let consumers = performanceLimit != nil || automaticConstraints != nil ? boundedUserColorConsumers(
            descriptor: runtimeDescriptor, instances: instances, bindings: bindings, exactDemands: exact) : [:]
        let budget: SceneUserPropertyTextureLoader.ColorBudget = performanceLimit.map { limit in
            Dictionary(uniqueKeysWithValues: consumers.keys.map { ($0, .maximumLongEdge(limit)) })
        } ?? [:]
        var projection: [String: SceneAutomaticTextureProjection.Source] = [:]
        if let automaticConstraints {
            for (key, layers) in consumers {
                var use = SceneAutomaticTextureProjection.Source(worldExtent: .zero, layerIDs: [])
                for layer in layers {
                    guard layer.effects.isEmpty, !automaticConstraints.preservedLayerIDs.contains(layer.id),
                          let extent = ScenePreparedBaseImageResources.automaticMipUse(
                            layer, size: nil, originalSize: nil, group: nil) else { break }
                    use.include(layerID: layer.id, worldExtent: extent.world)
                }
                if use.layerIDs.count == layers.count { projection[key] = use }
            }
        }
        let scopedURLs = urls.values.filter { $0.startAccessingSecurityScopedResource() }
        defer { scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }
        let loader = resources.baseImages.textureLoader
        let load = SceneUserPropertyTextureLoader().load(
            urlsByPropertyKey: urls,
            requestedIdentities: demands.union(requiredKeys.compactMap {
                SceneUserPropertyTextureIdentity(propertyKey: $0, purpose: .premultipliedColor)
            }),
            textureUploadCommandQueue: loader.uploadCommandQueue, textureDecodeCacheBudget: loader.decodeCacheBudget,
            device: resources.device, colorBudget: budget.merging(
                SceneUserPropertyTextureLoader.projectedColorBudget(
                    projection, keys: urls.keys, cover: resources.baseImages.automaticMipDemand)
            ) { _, projected in projected }, videoCacheDirectory: videoCacheDirectory,
            isCancelled: { cancellation?.isCancelled == true })
        try cancellation?.check()
        guard load.satisfiesPreparedProperties(requiredKeys, selectedKeys: Set(urls.keys), demands: demands),
              urls.allSatisfy({ key, url in
                  !SceneUserPropertyTextureLoader.isVideo(url: url) || load.videoDeclarations[key] != nil
              }) else { throw SceneDesktopWallpaperHostLaunchError.requiredUserTextureUnavailable }
        return (load, demands, budget, projection)
    }

    /// Lower a shared property only when its authored uses agree with the
    /// prepared ordinary bindings. An inactive layer can become a consumer.
    private static func boundedUserColorConsumers(
        descriptor: SceneRenderDescriptor,
        instances: [Int: SceneDocument.SceneLayerMaterialInstance],
        bindings: SceneBaseMaterialProviderBindingProgram,
        exactDemands: Set<SceneUserPropertyTextureIdentity>
    ) -> [String: [SceneRenderDescriptor.Layer]] {
        guard !bindings.userPropertyDemands.isEmpty else { return [:] }
        let exactLayers = ScenePreparedBaseImageResources.fullResolutionMipLayerIDs(in: descriptor)
        let passesByLayer = SceneMaterialPropertyBindingCompiler.imageMaterialPasses(descriptor: descriptor)
        var exact = Set(exactDemands.map(\.propertyKey))
        var ordinary: [String: [SceneRenderDescriptor.Layer]] = [:]
        func propertyKeys(_ inputs: [SceneEffectTextureInput?]) -> [String] {
            inputs.compactMap { $0?.kind == .property ? $0?.value : nil }
        }
        for layer in descriptor.layers {
            let material = passesByLayer[layer.id, default: []].flatMap { propertyKeys($0.userTextureInputs) }
            if let binding = bindings.baseMaterialBindings[layer.id], binding.source == .materialPass,
               binding.slotIndex == 0, let identity = binding.provider.userPropertyIdentity,
               material == [identity.propertyKey], layer.colorMipSource == .userPropertyFallback,
               (layer.colorBlendMode ?? 0) == 0, bindings.lightingProfileByLayerID[layer.id]?.surfaceEnabled != true,
               !exactLayers.contains(layer.id) {
                ordinary[identity.propertyKey, default: []].append(layer)
            } else {
                exact.formUnion(material)
            }
            if let instance = instances[layer.id] { exact.formUnion(propertyKeys(instance.userTextureInputs)) }
            for effect in layer.effects {
                for pass in effect.passes { exact.formUnion(propertyKeys(pass.userTextureInputs)) }
            }
        }
        exact.forEach { ordinary.removeValue(forKey: $0) }
        return ordinary
    }

    /// Shared preparation facts for user-property and scalar-script inputs.
    /// This projection never constructs a VM or waits for surface resources.
    static func imageLayerModulationConsumerTargets(
        in descriptor: SceneRenderDescriptor,
        resolvedMaterialExecutionCapabilities:
            SceneResolvedMaterialExecutionCapabilityCatalog,
        sourceMaterialCandidateConsumerLayerIDs: Set<Int>
    ) -> Set<SceneDynamicTarget> {
        let referencedProviderLayerIDs = Set(
            SceneDependencyGraphAnalysis.references(in: descriptor.layers)
                .map(\.providerLayerID)
        )
        return descriptor.layers.reduce(into: []) { targets, layer in
            guard layer.contentKind == "image" else { return }
            // Visibility changes composition, not the prepared consumer's
            // lifetime. Hidden sources retain their latest value.
            var hasColorConsumer = layer.supportsDirectLayerColorConsumer
            // Completed sources own their tint. Only an ordinary capture
            // retains this downstream layer multiplier.
            if !hasColorConsumer, layer.supportsUserPropertyLayerColorConsumer,
               !sourceMaterialCandidateConsumerLayerIDs.contains(layer.id),
               let claim = resolvedMaterialExecutionCapabilities.claim(layerID: layer.id),
               let capability = resolvedMaterialExecutionCapabilities.resolve(claim.token),
               case .capturedLayerTexture = capability.sourceRoute,
               case .none = capability.dependencyOwnership {
                hasColorConsumer = true
            }
            if hasColorConsumer {
                targets.insert(.layer(layerID: layer.id, field: .color))
            }
            if layer.supportsUserPropertyImageSourceModulationConsumer,
               !sourceMaterialCandidateConsumerLayerIDs.contains(layer.id),
               !referencedProviderLayerIDs.contains(layer.id), hasColorConsumer {
                targets.insert(.layer(layerID: layer.id, field: .brightness))
            }
        }
    }

    static func unavailableLiveScriptPropertyTargets(
        in context: SceneDesktopWallpaperLaunchContext
    ) -> Set<SceneDynamicTarget> {
        let all = context.propertyVectorScriptProgram.livePropertyInputTargets
            .union(context.sceneScriptScalarProgram.livePropertyInputTargets)
            .union(context.sceneScriptStringProgram.livePropertyInputTargets)
        let active = context.propertyVectorScriptProgram
            .activeLivePropertyInputTargets
            .union(
                context.sceneScriptScalarProgram.activeLivePropertyInputTargets
            )
            .union(
                context.sceneScriptStringProgram.activeLivePropertyInputTargets
            )
        return all.subtracting(active)
    }

    static func makeLivePropertyState(
        runtimeInput: SceneRuntimeInput,
        resolvedMaterialExecutionCapabilities:
            SceneResolvedMaterialExecutionCapabilityCatalog,
        soundPlaybackProgram: SceneSoundPlaybackProgram,
        preparedStaticModelLayerIDs: Set<Int>,
        preparedImageMaterialTargets: Set<SceneDynamicTarget>,
        preparedDirectModelAnimationVisibilityTargets: Set<SceneDynamicTarget> = [],
        sourceMaterialCandidateConsumerLayerIDs: Set<Int> = [],
        preparedParticleVisibilityLayerIDs: Set<Int> = [],
        propertyVectorScriptProgram: SceneScriptVectorProgram,
        sceneScriptScalarProgram: SceneScriptScalarProgram,
        sceneScriptStringProgram: SceneScriptStringProgram,
        propertyDefinitions: [SceneUserPropertyDefinition] = [],
        conditionalAtlasPropertyKeys: Set<String> = []
    ) -> ScenePropertyLiveUpdateState {
        let scriptUserPropertyConsumerTargetsByKey = [
            propertyVectorScriptProgram.liveUserPropertyConsumerTargetsByKey,
            sceneScriptScalarProgram.liveUserPropertyConsumerTargetsByKey,
            sceneScriptStringProgram.liveUserPropertyConsumerTargetsByKey,
        ].reduce(into: [String: Set<SceneDynamicTarget>]()) { result, program in
            for (key, targets) in program {
                result[key, default: []].formUnion(targets)
            }
        }
        return ScenePropertyLiveUpdateState(
            program: runtimeInput.propertyBindingProgram,
            effectiveValues: runtimeInput.effectivePropertyValues,
            activeConsumerTargets: activeLiveConsumerTargets(
                in: runtimeInput.renderDescriptor,
                propertyBindingProgram: runtimeInput.propertyBindingProgram,
                resolvedMaterialExecutionCapabilities:
                    resolvedMaterialExecutionCapabilities,
                soundPlaybackProgram: soundPlaybackProgram,
                preparedStaticModelLayerIDs: preparedStaticModelLayerIDs,
                preparedImageMaterialTargets: preparedImageMaterialTargets,
                preparedDirectModelAnimationVisibilityTargets:
                    preparedDirectModelAnimationVisibilityTargets,
                sourceMaterialCandidateConsumerLayerIDs:
                    sourceMaterialCandidateConsumerLayerIDs,
                preparedParticleVisibilityLayerIDs:
                    preparedParticleVisibilityLayerIDs,
                propertyVectorScriptProgram: propertyVectorScriptProgram,
                sceneScriptScalarProgram: sceneScriptScalarProgram,
                sceneScriptStringProgram: sceneScriptStringProgram
            ),
            scriptUserPropertyConsumerTargetsByKey:
                scriptUserPropertyConsumerTargetsByKey,
            propertyDefinitions: propertyDefinitions,
            conditionalAtlasPropertyKeys: conditionalAtlasPropertyKeys
        )
    }

    static func activeLiveConsumerTargets(
        in descriptor: SceneRenderDescriptor,
        propertyBindingProgram: ScenePropertyBindingProgram,
        resolvedMaterialExecutionCapabilities:
            SceneResolvedMaterialExecutionCapabilityCatalog,
        soundPlaybackProgram: SceneSoundPlaybackProgram,
        preparedStaticModelLayerIDs: Set<Int>,
        preparedImageMaterialTargets: Set<SceneDynamicTarget>,
        preparedDirectModelAnimationVisibilityTargets: Set<SceneDynamicTarget> = [],
        sourceMaterialCandidateConsumerLayerIDs: Set<Int> = [],
        preparedParticleVisibilityLayerIDs: Set<Int> = [],
        propertyVectorScriptProgram: SceneScriptVectorProgram,
        sceneScriptScalarProgram: SceneScriptScalarProgram,
        sceneScriptStringProgram: SceneScriptStringProgram
    ) -> Set<SceneDynamicTarget> {
        let utilityPlans = SceneUtilityLayerRuntimePlanner.plans(
            in: descriptor,
            resolvedMaterialLayerIDs:
                resolvedMaterialExecutionCapabilities.executionLayerIDs,
            preparedNamedInputBindingsByConsumerLayerID:
                resolvedMaterialExecutionCapabilities
                    .preparedNamedInputBindingsByConsumerLayerID
        )
        let effectTargets = resolvedMaterialExecutionCapabilities.liveConsumerTargets
        let lightTargets = SceneLightSnapshot.liveConsumerTargets(
            descriptor: descriptor
        )
        let hasOrthographicCamera = descriptor.camera.orthoWidth.map {
            $0.isFinite && $0 > 0
        } == true && descriptor.camera.orthoHeight.map {
            $0.isFinite && $0 > 0
        } == true
        let cameraTargets = Set(
            propertyBindingProgram.instructions.compactMap {
                instruction -> SceneDynamicTarget? in
                guard case let .camera(field) = instruction.target else {
                    return nil
                }
                switch field {
                case .parallaxEnabled, .parallaxAmount, .parallaxDelay,
                     .parallaxMouseInfluence:
                    return instruction.target
                case .shakeEnabled, .shakeAmplitude, .shakeRoughness,
                     .shakeSpeed, .zoom, .generalZoom:
                    return hasOrthographicCamera ? instruction.target : nil
                case .origin, .eye, .center, .up:
                    return nil
                }
            }
        )
        let referencedProviderLayerIDs = Set(
            SceneDependencyGraphAnalysis.references(in: descriptor.layers)
                .map(\.providerLayerID)
        )
        let layerVisibilityTargets = Set(
            SceneDynamicLayerVisibilityRouteAdmission.targets(
                in: descriptor,
                candidates: propertyBindingProgram.liveLayerVisibilityTargets
            ).filter { target in
                guard case let .layer(layerID, .visibility) = target,
                      let layer = descriptor.layers.first(where: { $0.id == layerID }) else {
                    return false
                }
                if layer.staticModelPath != nil {
                    return preparedStaticModelLayerIDs.contains(layerID)
                }
                if layer.contentKind == "quad" {
                    guard let claim = resolvedMaterialExecutionCapabilities.claim(layerID: layerID),
                          let capability = resolvedMaterialExecutionCapabilities.resolve(claim.token),
                          case .transparentDirectDraw = capability.sourceRoute,
                          !capability.materials.isEmpty else { return false }
                    return true
                }
                guard let utilityPlan = utilityPlans[layerID] else {
                    return true
                }
                // No-output utilities need no Program. Prepared local raster
                // and effect sources retain their original planner capacity.
                if layer.effects.isEmpty, layer.dependencyLayerIDs.isEmpty,
                   layer.authoredDependencies.isEmpty,
                   !utilityPlan.requiresNamedTarget,
                   !referencedProviderLayerIDs.contains(layerID) {
                    return true
                }
                return utilityPlan.shouldCapture
            }
        )
        let modelMaterialTargets = Set<SceneDynamicTarget>(
            propertyBindingProgram.instructions.compactMap { instruction in
                guard case let .materialConstant(layerID, _, _, _) =
                        instruction.target,
                      preparedStaticModelLayerIDs.contains(layerID) else {
                    return nil
                }
                return instruction.target
            }
        )
        return descriptor.layers.reduce(
            into: effectTargets
                .union(imageLayerModulationConsumerTargets(
                    in: descriptor,
                    resolvedMaterialExecutionCapabilities:
                        resolvedMaterialExecutionCapabilities,
                    sourceMaterialCandidateConsumerLayerIDs:
                        sourceMaterialCandidateConsumerLayerIDs
                ))
                .union(propertyBindingProgram.instructions.compactMap {
                    instruction -> SceneDynamicTarget? in
                    guard case let .scene(field) = instruction.target else { return nil }
                    if field == .clearColor && !descriptor.camera.clearEnabled { return nil }
                    guard descriptor.camera.bloom.consumes(field) else { return nil }
                    return instruction.target
                })
                .union(cameraTargets)
                .union(lightTargets)
                .union(layerVisibilityTargets)
                .union(preparedParticleVisibilityLayerIDs.map {
                    .layer(layerID: $0, field: .visibility)
                })
                .union(modelMaterialTargets)
                .union(preparedImageMaterialTargets)
                .union(preparedDirectModelAnimationVisibilityTargets)
                .union(soundPlaybackProgram.liveConsumerTargets)
                .union(propertyVectorScriptProgram.livePropertyInputTargets)
                .union(sceneScriptScalarProgram.livePropertyInputTargets)
                .union(sceneScriptStringProgram.livePropertyInputTargets)
        ) { targets, layer in
            targets.insert(.layer(layerID: layer.id, field: .scale))
            switch layer.contentKind {
            case "image":
                targets.insert(.layer(layerID: layer.id, field: .alpha))
                for animationLayer in layer.puppetAnimationLayers
                    where animationLayer.visibilityBinding != nil {
                    guard let animationLayerID = animationLayer.id else { continue }
                    targets.insert(ScenePuppetAnimationPropertyTarget.visibility(
                        layerID: layer.id,
                        animationLayerID: animationLayerID
                    ))
                }
            case "text":
                targets.insert(.layer(layerID: layer.id, field: .alpha))
                guard layer.text != nil,
                      layer.textStyle != nil else { return }
                targets.insert(.text(layerID: layer.id, field: .content))
                targets.insert(.text(layerID: layer.id, field: .pointSize))
                targets.insert(.text(layerID: layer.id, field: .color))
                if layer.textStyle?.limitWidth == true {
                    targets.insert(.text(layerID: layer.id, field: .maxWidth))
                }
            case "solid":
                targets.insert(.layer(layerID: layer.id, field: .alpha))
                targets.insert(.layer(layerID: layer.id, field: .color))
            case "particle":
                targets.insert(.layer(layerID: layer.id, field: .alpha))
                let fields: [SceneDynamicParticleField] = [
                    .alpha, .size, .lifetime, .rate, .speed, .count,
                    .normalizedColor,
                ]
                targets.formUnion(fields.map {
                    .particle(layerID: layer.id, field: $0)
                })
                if layer.particleInstanceOverride?.brightness?.userPropertyKey != nil {
                    targets.insert(.particle(layerID: layer.id, field: .brightness))
                }
            case "composition", "project", "fullscreen":
                if utilityPlans[layer.id]?.shouldCapture == true {
                    targets.insert(.layer(layerID: layer.id, field: .alpha))
                }
            default:
                break
            }
        }
    }
}

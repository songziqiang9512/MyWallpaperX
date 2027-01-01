import Foundation
import Metal

nonisolated struct ScenePreparedDeviceResources {
    let pipelineRepository: SceneImageEffectPipelineRepository
    let imageLayerPipeline: SceneImageLayerPipeline
    let spriteTextureLoader: SceneMultiImageSpriteTextureLoader
    let baseImages: ScenePreparedBaseImageResources
    let staticModels: ScenePreparedStaticModelResources
    let particleColorMipSelection: SceneOrdinaryImageMipSelection?

    var device: MTLDevice { pipelineRepository.device }
}

nonisolated extension ScenePreparedDeviceResources {
    /// Both the first-surface worker and later surfaces use this launch-only
    /// preparation boundary. Rendering receives typed frame binding only.
    static func makeMaterialRuntime(
        catalog: SceneResolvedMaterialRuntimeCatalog,
        capabilities: SceneResolvedMaterialExecutionCapabilityCatalog,
        assets: SceneMaterialAssetTextureCatalog,
        device: MTLDevice,
        terminalSamples: Int,
        visibleExecutionRootLayerIDs: Set<Int> = [],
        capturesExecutionObservations: Bool
    ) -> SceneResolvedMaterialRuntimeBridge {
        let runtime = SceneResolvedMaterialRuntimeBridge(
            userPropertyDemands: catalog.userPropertyDemands,
            systemProviderDemands: catalog.systemProviderDemands,
            capabilities: capabilities, assets: assets, device: device,
            terminalSamples: terminalSamples, visibleExecutionRootLayerIDs: visibleExecutionRootLayerIDs,
            capturesExecutionObservations: capturesExecutionObservations)
        runtime.sourceMaterials = prepareSourceMaterialPrograms(catalog: catalog,
            assets: assets, device: device,
            encoder: runtime.submissions.executor?.materialEncoder,
            logSink: runtime.submissions.logSink)
        return runtime
    }
}

nonisolated extension ScenePreparedDeviceResources {
    private typealias OutputDomain = SceneResolvedMaterialRuntimeBridge.PreparedSourceMaterial.OutputDomain

    nonisolated private struct SourceEnvelope {
        let cache: SceneResolvedMaterialVariantCache
        let outputDomain: OutputDomain
        let buildsPuppetLayer: Bool
        let readsBones: Bool
        let dynamicTargets: Set<SceneDynamicTarget>
        let hasAudioSpectrumConsumer: Bool
        let requiresSceneEnvironment: Bool
        let stableLightingBindings: Set<SceneResolvedMaterialProgram.HostUniform>?
        let directLightSlots: (point: Int, spot: Int)
        let variantCount: Int

    }

    static func prepareSourceMaterialPrograms(
        catalog: SceneResolvedMaterialRuntimeCatalog,
        assets: SceneMaterialAssetTextureCatalog,
        device: MTLDevice,
        encoder: SceneResolvedMaterialPassEncoder?,
        logSink: SceneResolvedMaterialRuntimeBridge.LogSink
    ) -> [Int: SceneResolvedMaterialRuntimeBridge.PreparedSourceMaterial] {
        guard let encoder else { return [:] }
        let format = catalog.sourceMaterialTargetFormat.metalPixelFormat
        var prepared: [Int: SceneResolvedMaterialRuntimeBridge.PreparedSourceMaterial] = [:]
        for (layerID, entry) in catalog.sourceMaterialEntries.sorted(by: { $0.key < $1.key }) {
            let owner = entry.key.reportToken
            func reject(_ reason: String) {
                logSink("source material unavailable: owner=\(owner) reason=\(reason)")
            }
            guard case let .template(template, textureFormatSlots) = entry.entry else {
                if case let .failure(failure) = entry.entry { reject(String(describing: failure)) }
                continue
            }
            guard let primary = prepareSourceEnvelope(template: template, textureFormatSlots: textureFormatSlots,
                formatSeedSamplers: entry.formatSeedSamplers, capturesMainTarget: entry.capturesMainTarget,
                owner: owner, layerID: layerID, format: format, assets: assets, device: device, encoder: encoder,
                preserving: nil, reject: reject) else { continue }

            let withoutEnvironment = primary.requiresSceneEnvironment && primary.stableLightingBindings?.isEmpty == false
                ? entry.withoutEnvironment.flatMap { plan in
                    prepareSourceEnvelope(template: plan.template, textureFormatSlots: plan.textureFormatSlots,
                        formatSeedSamplers: plan.formatSeedSamplers, capturesMainTarget: false,
                        owner: owner, layerID: layerID, format: format, assets: assets, device: device, encoder: encoder,
                        preserving: primary, reject: { reason in
                            logSink("source material without environment unavailable: owner=\(owner) reason=\(reason)")
                        })
                } : nil
            let targets = primary.dynamicTargets.union(withoutEnvironment?.dynamicTargets ?? [])
            let scriptModelPath: String?
            if entry.sharedModelPath == nil, case .sampled = primary.outputDomain, targets.isEmpty {
                scriptModelPath = SceneModelResourceIdentity(entry.key.modelPath).value
            } else {
                scriptModelPath = nil
            }
            prepared[layerID] = .init(
                declaredDynamicTargets: targets,
                hasAudioSpectrumConsumer: primary.hasAudioSpectrumConsumer || withoutEnvironment?.hasAudioSpectrumConsumer == true,
                requiresSceneEnvironment: primary.requiresSceneEnvironment,
                bindFrame: { [primaryCache = primary.cache, fallbackCache = withoutEnvironment?.cache] input in
                    let cache: SceneResolvedMaterialVariantCache
                    if let fallbackCache, case .unavailable? = input.textureSnapshot.lookup(.sceneEnvironment) {
                        cache = fallbackCache
                    } else {
                        cache = primaryCache
                    }
                    return SceneResolvedMaterialProgramFinalizer.finalize(input, variantCache: cache)
                }, pixelFormat: format, outputDomain: primary.outputDomain,
                sharedModelPath: entry.sharedModelPath, scriptModelPath: scriptModelPath,
                bindsImageLayerColor: template.bindsImageLayerColor, buildsPuppetLayer: primary.buildsPuppetLayer,
                readsBones: primary.readsBones,
                cullsPuppetBackFaces: template.usesPuppetAtlas && template.renderState.rawValues.cullMode?
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "normal",
                directLightSlots: primary.directLightSlots)
            logSink("source material prepared: owner=\(owner) variants=\(primary.variantCount) withoutEnvironment=\(withoutEnvironment != nil)")
        }
        return prepared
    }

    private static func prepareSourceEnvelope(
        template: SceneResolvedMaterialTemplate,
        textureFormatSlots: Result<Set<Int>, SceneResolvedMaterialFailure>,
        formatSeedSamplers: [Int: SceneResolvedMaterialShaderSchema.Sampler],
        capturesMainTarget: Bool,
        owner: String, layerID: Int, format: MTLPixelFormat,
        assets: SceneMaterialAssetTextureCatalog, device: MTLDevice, encoder: SceneResolvedMaterialPassEncoder,
        preserving primary: SourceEnvelope?, reject: (String) -> Void
    ) -> SourceEnvelope? {
        guard case let .success(cache) = SceneResolvedMaterialVariantCache.launchValidated(
            template: template, textureFormatSlots: textureFormatSlots,
            maximumVariantCount: 32, assetFormatFacts: assets.launchFormatFacts,
            formatSeedSamplers: formatSeedSamplers
        ) else { reject("variant-schema"); return nil }
        switch cache.precompileLaunchEnvelope(implicitFramebufferIdentity: nil,
            outputIsRGBA8Unorm: format != .rgba16Float, assetStates: assets.launchStates) {
        case let .failure(failure): reject(String(describing: failure)); return nil
        case .success: break
        }
        let envelope = cache.launchEnvelopeCapabilitySnapshot()
        guard envelope.allEntriesReady, !envelope.variants.isEmpty else {
            reject("variant-envelope-incomplete"); return nil
        }
        var directLightSlots = (point: 0, spot: 0)
        var stableLightingBindings: Set<SceneResolvedMaterialProgram.HostUniform>?
        if template.sourceLighting != nil {
            for (index, variant) in envelope.variants.enumerated() {
                var lightingBindings = Set<SceneResolvedMaterialProgram.HostUniform>()
                for binding in variant.preparedUniformBindings {
                    guard case let .host(host) = binding.source else { continue }
                    switch host {
                    case .lightAmbientColor:
                        lightingBindings.insert(host)
                    case let .sourceDirectLight(field):
                        let count = binding.field.arrayCount ?? 0
                        if field.isPoint { directLightSlots.point = max(directLightSlots.point, count) }
                        else { directLightSlots.spot = max(directLightSlots.spot, count) }
                        lightingBindings.insert(host)
                    default: break
                    }
                }
                if index == 0 { stableLightingBindings = lightingBindings }
                else if lightingBindings != stableLightingBindings { stableLightingBindings = nil }
            }
        }
        let buildsPuppetLayer = envelope.variants.allSatisfy { $0.frontendProgram.vertexPositionInput?.buildsLayer == true }
        let readsBones = envelope.variants.contains { $0.frontendProgram.vertexPositionInput?.readsBones == true }
        let requiresSceneEnvironment = cache.hasSceneEnvironmentConsumer
        guard let outputDomain = sourceOutputDomain(template: template, variants: envelope.variants,
            layerID: layerID, capturesMainTarget: capturesMainTarget, reject: reject) else { return nil }
        if let primary,
           requiresSceneEnvironment || outputDomain != primary.outputDomain || buildsPuppetLayer != primary.buildsPuppetLayer || readsBones != primary.readsBones
            || stableLightingBindings != primary.stableLightingBindings || directLightSlots != primary.directLightSlots {
            reject("source-material-lighting-or-output-domain-changed"); return nil
        }
        let plans = envelope.variants.compactMap { variant in
            SceneResolvedMaterialPassEncoder.WarmupPlan(
                identity: owner, prepared: variant.preparedAssembly,
                pixelFormat: format, writeMask: .all, passRole: variant.preparedAssembly.sourcePassRole, device: device)
        }
        guard plans.count == envelope.variants.count else {
            reject("pipeline-plan-incomplete"); return nil
        }
        let report = encoder.warmup(plans)
        guard report.failedKeyCount == 0, report.readyKeyCount > 0 else {
            reject("pipeline-warmup"); return nil
        }
        return .init(cache: cache, outputDomain: outputDomain, buildsPuppetLayer: buildsPuppetLayer, readsBones: readsBones,
            dynamicTargets: Set(envelope.dynamicUniforms.map(\.target)),
            hasAudioSpectrumConsumer: cache.hasAudioSpectrumConsumer,
            requiresSceneEnvironment: requiresSceneEnvironment,
            stableLightingBindings: stableLightingBindings, directLightSlots: directLightSlots,
            variantCount: envelope.variants.count)
    }

    private static func sourceOutputDomain(
        template: SceneResolvedMaterialTemplate,
        variants: [SceneResolvedMaterialCompiledVariant],
        layerID: Int, capturesMainTarget: Bool, reject: (String) -> Void
    ) -> OutputDomain? {
        if capturesMainTarget {
            guard let sourceSlot = template.textureSlots.first ?? nil,
                  sourceSlot.candidates.count == 1,
                  case let .provider(.sceneBackground(consumerLayerID))? = sourceSlot.candidates.first?.reference,
                  consumerLayerID == layerID,
                  template.textureSlots.dropFirst().allSatisfy({ $0 == nil }),
                  variants.allSatisfy({ variant in
                      variant.activeSamplers.count == 1
                          && variant.textureSelectionFacts.candidatePurposes[0] == [.premultipliedColor]
                  }) else { reject("framebuffer-source-domain-unproven"); return nil }
            return .capturedMain
        }
        if variants.allSatisfy({ $0.activeSamplers[0] == nil }) {
            return .baseImage
        }
        guard let slot = template.textureSlots.first ?? nil else {
            reject("source-domain-unavailable"); return nil
        }
        var identities: [SceneFrameTextureIdentity] = []
        for candidate in slot.candidates.reversed() {
            let reference = candidate.reference
            let purposes = variants.compactMap { variant in
                variant.activeSamplers[0].flatMap {
                    SceneResolvedMaterialShaderSchema.purpose(for: reference, sampler: $0)
                }
            }
            guard purposes.count == variants.count, let purpose = purposes.first,
                  purposes.allSatisfy({ $0 == purpose }),
                  let identity = try? SceneResolvedMaterialTextureResolver.runtimeIdentity(reference, purpose: purpose)
            else { reject("source-domain-variant-dependent"); return nil }
            identities.append(identity)
        }
        return .sampled(identities)
    }
}

nonisolated extension SceneTexContainer.Condition {
    nonisolated func matches(_ values: [String: SceneUserPropertyValue]) -> Bool {
        guard let value = values[propertyKey] else { return false }
        switch self {
        case .boolean: return value.boolValue == true
        case let .equals(_, condition): return value.matches(.string(condition))
        }
    }
}

nonisolated extension ScenePreparedBaseImageResources {
    static func prepareConditionalAtlas(
        _ prepared: SceneTextureLoader.PreparedTexSource,
        selection: Set<UInt32>, loader: SceneTextureLoader, device: MTLDevice,
        checkCancellation: () throws -> Void
    ) throws -> SceneBaseImageTextureLoad.Loaded? {
        try withoutActuallyEscaping(checkCancellation) { checkCancellation in
            let outcome = try SceneBaseImageTextureLoad.loadOrdinaryCandidate(from: prepared.input,
                loader: loader, device: device, preparedTexSource: prepared,
                conditionalVariantIDs: selection, checkCancellation: checkCancellation)
            switch outcome {
            case let .loaded(loaded):
                return loaded
            case let .failed(failure):
                try failure.rethrowResourceReadFailure()
                return nil
            }
        }
    }
}

nonisolated extension ScenePreparedBaseImageResources {
    func preparedOrdinaryAlias(for layerID: Int) -> SceneTextureCandidate? {
        deferredLock.withLock {
            guard case let .loaded(loaded)? = entries[layerID]?.outcome else { return nil }
            return loaded.candidate
        }
    }
}

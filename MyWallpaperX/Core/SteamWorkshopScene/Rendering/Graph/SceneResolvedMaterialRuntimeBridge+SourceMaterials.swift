import CoreGraphics
import Foundation
import Metal
import simd

nonisolated extension SceneResolvedMaterialRuntimeBridge.FramePreparationRequest {
    func replacingSource(
        original: SceneBaseImageTextureSnapshot,
        prepared: SceneBaseImageTextureSnapshot
    ) -> Self {
        guard case .capturedLayerTexture = claim.sourceRoute,
              let old = original[claim.layerID], sourceTexture === old,
              let texture = prepared[claim.layerID], texture !== old,
              let candidate = prepared.candidate(for: claim.layerID, matching: texture),
              SceneBaseImageTextureCandidateResolver.sample(candidate: candidate, sourceTexture: texture) != nil
        else { return self }
        var uniforms = sourceUniforms
        uniforms?.textureFrame0 = candidate.uvTransform.uniform0
        uniforms?.textureFrame1 = candidate.uvTransform.uniform1
        if var sampling = uniforms?.sourceSampling {
            sampling.y &= ~UInt32(1)
            if candidate.content == .color(.resolved(.straightAlpha)) { sampling.y |= 1 }
            uniforms?.sourceSampling = sampling
        }
        uniforms?.consumeCompletedMaterialSource(candidate.identity)
        var inputs = frameInputs
        inputs.puppetAtlasSurface = nil
        return .init(claim: claim, targetPlan: targetPlan,
            materialFunctionInvocations: materialFunctionInvocations,
            sceneBackgroundResource: sceneBackgroundResource, sourceTexture: texture,
            sourceUniforms: uniforms, sourcePipeline: sourcePipeline,
            terminalReplayTarget: terminalReplayTarget, terminalReplayBlendMode: terminalReplayBlendMode,
            terminalReplayIsOptional: terminalReplayIsOptional,
            frameInputs: inputs)
    }
}

nonisolated extension SceneResolvedMaterialRuntimeBridge {
    nonisolated struct PreparedSourceMaterial {
        /// VM admission includes declarations inactive in the current variants.
        let declaredDynamicTargets: Set<SceneDynamicTarget>
        let hasAudioSpectrumConsumer: Bool
        let requiresSceneEnvironment: Bool
        let bindFrame: (SceneResolvedMaterialFinalizationInput)
            -> Result<SceneResolvedMaterialProgram, SceneResolvedMaterialFailure>
        let pixelFormat: MTLPixelFormat
        nonisolated enum OutputDomain: Equatable {
            case sampled([SceneFrameTextureIdentity])
            case baseImage
            case capturedMain

            func matchesSampledSource(_ program: SceneResolvedMaterialProgram, selected: SceneFrameTextureIdentity?) -> Bool {
                switch self {
                case .sampled:
                    selected != nil && program.textureSlots.first??.registryIdentity == selected
                case .baseImage:
                    (program.textureSlots.first ?? nil) == nil
                case .capturedMain:
                    false // Ordered main sources are validated with their frame resource.
                }
            }
        }
        let outputDomain: OutputDomain
        var sharedModelPath: String? = nil
        var scriptModelPath: String? = nil
        var bindsImageLayerColor = false
        var buildsPuppetLayer = false
        var readsBones = false
        var cullsPuppetBackFaces = false
        var directLightSlots: (point: Int, spot: Int) = (0, 0)
    }

    /// A prepared material and the exact ordered main attachment it reads.
    /// This is a frame input, never a published asset or persistent source cache.
    nonisolated struct FramebufferSourceMaterial {
        let material: PreparedSourceMaterial
        let source: SceneFrameTextureResource
        let unitModelMatrix: simd_float4x4
    }

    nonisolated struct SourceMaterialConsumer {
        let layerID: Int
        let prototypeLayerID: Int
        var renderSize: [Float]? = nil
    }

    func sourceMaterialConsumer(layerID: Int, modelPath: String?) -> SourceMaterialConsumer? {
        if sourceMaterials[layerID] != nil {
            return .init(layerID: layerID, prototypeLayerID: layerID)
        }
        guard !sourceMaterialPrototypeByModel.isEmpty, let modelPath else { return nil }
        let normalized = SceneModelResourceIdentity(modelPath).value
        guard let prototype = sourceMaterialPrototypeByModel[normalized],
              layerID < 0 || sourceMaterials[prototype]?.sharedModelPath != nil else { return nil }
        return .init(layerID: layerID, prototypeLayerID: prototype)
    }

    /// A deferred optional environment lets independent outputs take their
    /// leases first. Both phases read the original source images.
    func prepareSourceMaterials(
        imageTextures: SceneBaseImageTextureSnapshot,
        consumers: [SourceMaterialConsumer],
        registry: SceneFrameTextureRegistry,
        pool: SceneOffscreenTexturePool?,
        mainPass: SceneMainPassEncoder,
        commandBuffer: MTLCommandBuffer,
        prepareOptionalEnvironment: (() -> Bool)?, earlySourceByteAllowance: Int?,
        sourceDrawColor4: (Int) -> SIMD4<Float>?,
        sourceTransforms: @escaping (Int, SceneTextureUVTransform, CGSize) -> SceneAuthoredShaderSourceTransforms?
    ) -> SceneBaseImageTextureSnapshot? {
        guard let pool, let encoder = submissions.executor?.materialEncoder else {
            return prepareOptionalEnvironment?() == false ? nil : imageTextures
        }
        submissions.lock.lock()
        let canPrepare = submissions.frameIsActive && !submissions.framePreparationComplete
            && !submissions.frameRequiresDrop && submissions.frameFailure == nil
            && submissions.activeTransactions.isEmpty
        let original = canPrepare ? submissions.frame : nil
        submissions.lock.unlock()
        guard let original, original.frameIndex == registry.frameIndex,
              original.textureRegistrySnapshot.frameEpoch == registry.frameEpoch else {
            return prepareOptionalEnvironment?() == false ? nil : imageTextures
        }
        var sources: [Int: SceneLayerSourcePublication] = [:]
        var rasterizedMeshes: [Int] = []
        nonisolated struct SourceDraw {
            let layerID: Int
            let layerIDs: [Int]
            let material: PreparedSourceMaterial
            let sourceCandidate: SceneTextureCandidate
            let selected: SceneFrameTextureIdentity?
            let sourceUV: SceneTextureUVTransform
            let usesLayerGrid: Bool
            let target: SceneOffscreenTexturePool.PinnedTexture
            let earlyCharge: Int
        }
        func prepareSource(layerID: Int, consumers: [SourceMaterialConsumer],
                           material: PreparedSourceMaterial, frame: SceneResolvedMaterialFrameSnapshot,
                           earlyAllowance: Int? = nil) -> SourceDraw? {
            let layerIDs = consumers.compactMap { consumer -> Int? in
                let id = consumer.layerID
                guard let base = imageTextures[id],
                      imageTextures.candidate(for: id, matching: base) != nil else { return nil }
                return id
            }
            guard !layerIDs.isEmpty else { return nil }
            let sourceCandidate: SceneTextureCandidate?
            var selected: SceneFrameTextureIdentity?
            switch material.outputDomain {
            case let .sampled(identities):
                var candidate: SceneTextureCandidate?
                for identity in identities {
                    if let resource = frame.textureRegistrySnapshot.resource(for: identity) {
                        selected = identity
                        candidate = resource.publication.candidate
                        break
                    }
                }
                sourceCandidate = candidate
            case .baseImage:
                sourceCandidate = imageTextures[layerID].flatMap {
                    imageTextures.candidate(for: layerID, matching: $0)
                }
            case .capturedMain:
                return nil // Its source exists only at the authored layer-loop boundary.
            }
            guard let sourceCandidate,
                  let sourceUV = sourceCandidate.axisAlignedSourceUVTransform(),
                  !sourceCandidate.isSpriteSheet else { return nil }
            // A full image quad owns its coordinates. Slot zero can be an arbitrary
            // input (e.g. one tile), while atlas and shared draws retain their own grid.
            let imageQuad = sourceUV == .identity && material.sharedModelPath == nil
                && imageTextures.geometryProducts[layerID] == nil
            let extent = imageQuad || material.outputDomain == .baseImage || material.buildsPuppetLayer
                ? SceneLayerEffectSourceExtent.resolve(publishedRenderSizeWH: nil,
                    authoredRenderSizeWH: consumers.first?.renderSize, candidateMappedSize: nil) : nil
            let width = extent.flatMap { Int(exactly: $0.pixelSize.width.rounded(.up)) } ?? sourceCandidate.texture.width
            let height = extent.flatMap { Int(exactly: $0.pixelSize.height.rounded(.up)) } ?? sourceCandidate.texture.height
            let charge: Int
            if let earlyAllowance {
                guard let bytes = pool.colorTargetCharges(width: width, height: height) else { return nil }
                charge = max(bytes.pool, bytes.device)
                guard charge <= earlyAllowance else { return nil }
            } else {
                charge = 0
            }
            guard let target = pool.reserveSourceMaterial(layerID: layerID,
                width: width, height: height, commandBuffer: commandBuffer) else { return nil }
            return .init(layerID: layerID, layerIDs: layerIDs, material: material,
                         sourceCandidate: sourceCandidate, selected: selected, sourceUV: sourceUV,
                         usesLayerGrid: extent != nil, target: target, earlyCharge: charge)
        }
        func encodeSource(_ draw: SourceDraw, frame: SceneResolvedMaterialFrameSnapshot) {
            let layerID = draw.layerID
            let material = draw.material
            let sourceCandidate = draw.sourceCandidate
            let sourceUV = draw.sourceUV
            let target = draw.target
            let size = CGSize(width: target.texture.width, height: target.texture.height)
            let input = frame.finalizationInput(layerID: layerID,
                renderSize: size,
                modelViewProjection: SceneResolvedMaterialGraphExecutor.fullTargetMVP(target.texture),
                layerModelMatrix: matrix_identity_float4x4,
                effectOutputModelViewProjection: matrix_identity_float4x4,
                effectTextureProjectionMatrixInverse: matrix_identity_float4x4,
                sourceDrawColor4: material.bindsImageLayerColor ? sourceDrawColor4(layerID) : nil,
                makeSourceTransforms: material.bindsImageLayerColor ? { sourceTransforms(layerID, sourceUV, size) } : nil)
            let finalized = material.bindFrame(input)
            if case let .failure(failure) = finalized, frame.frameIndex <= 2 {
#if DEBUG
                submissions.logSink("source material frame rejected: layer=\(layerID) reason=\(failure)")
#endif
            }
            guard case let .success(program) = finalized,
                  material.outputDomain.matchesSampledSource(program, selected: draw.selected),
                  let pass = encoder.prepare(program: program, target: target.texture),
                  pass.storedContent == .color(.resolved(.premultipliedAlpha))
                    || pass.storedContent == .color(.resolved(.straightAlpha))
                    || pass.storedContent == .color(.resolved(.opaque)) else {
                target.pin.release()
                return
            }
            // A write can remain in a command buffer even if a later atom
            // validation fails; only submission completion/cancellation releases it.
            mainPass.retainCompositionPin(target.pin)
            let mesh = pass.usesPuppetAtlas ? imageTextures.geometryProducts[layerID]?.encodeAtlasMesh : nil
            guard encoder.encode(pass, commandBuffer: commandBuffer, atlasMesh: mesh) else { return }
            for consumerID in draw.layerIDs {
                let candidate = SceneTextureCandidate(texture: target.texture,
                    identity: .provider(.materialSource(layerID: consumerID,
                        frameEpoch: registry.frameEpoch, allocationGeneration: target.pin.generation)),
                    generation: .provider(contentGeneration: registry.frameEpoch),
                    purpose: pass.storedContent == .color(.resolved(.straightAlpha))
                        ? .straightAlbedo : .premultipliedColor, content: pass.storedContent,
                    physicalSize: size, mappedSize: draw.usesLayerGrid ? size : sourceCandidate.mappedSize,
                    uvTransform: draw.usesLayerGrid ? .identity : sourceCandidate.uvTransform,
                    sampling: sourceCandidate.sampling)
                let publication = SceneTextureProviderPublication(requestIdentity: .layerSource(consumerID),
                    candidate: candidate, contentGeneration: registry.frameEpoch)
                guard let source = SceneLayerSourcePublication(layerID: consumerID, publication: publication,
                    renderSizeWH: imageTextures.layerSourceRenderSize(for: consumerID),
                    effectRenderSizeWH: imageTextures.layerSourceEffectRenderSize(for: consumerID),
                    textPlacement: imageTextures.layerSourceTextPlacement(for: consumerID)) else { continue }
                sources[consumerID] = source
                if material.buildsPuppetLayer { rasterizedMeshes.append(consumerID) }
            }
            if frame.frameIndex <= 2 {
#if DEBUG
                submissions.logSink("source material encoded: layer=\(layerID) frame=\(frame.frameIndex) consumers=\(draw.layerIDs.count) target=\(target.texture.width)x\(target.texture.height)")
#endif
            }
        }
        // A clone can reuse the Program but must supply its own tint and placement.
        let groups = Dictionary(grouping: consumers) { consumer in
            if consumer.layerID < 0, sourceMaterials[consumer.prototypeLayerID]?.scriptModelPath != nil {
                return consumer.layerID
            }
            return consumer.prototypeLayerID
        }
        var environmentGroups: [(layerID: Int, consumers: [SourceMaterialConsumer], material: PreparedSourceMaterial)] = []
        for layerID in groups.keys.sorted() {
            guard let consumers = groups[layerID], let prototype = consumers.first?.prototypeLayerID,
                  let material = sourceMaterials[prototype],
                  material.pixelFormat == pool.pixelFormat else { continue }
            if prepareOptionalEnvironment != nil, material.requiresSceneEnvironment {
                environmentGroups.append((layerID, consumers, material))
            } else if let draw = prepareSource(layerID: layerID, consumers: consumers,
                                              material: material, frame: original) {
                encodeSource(draw, frame: original)
            }
        }
        let publicationFrame: SceneResolvedMaterialFrameSnapshot
        if let prepareOptionalEnvironment {
            var earlyDraws: [Int: SourceDraw] = [:]
            if var remaining = earlySourceByteAllowance {
                for group in environmentGroups {
                    if let draw = prepareSource(layerID: group.layerID, consumers: group.consumers,
                        material: group.material, frame: original, earlyAllowance: remaining) {
                        earlyDraws[group.layerID] = draw
                        remaining -= draw.earlyCharge
                    }
                }
            }
            guard prepareOptionalEnvironment() else { return nil }
            guard !sources.isEmpty || !environmentGroups.isEmpty else { return imageTextures }
            submissions.lock.lock()
            let overlaid = submissions.frame
            submissions.lock.unlock()
            guard let overlaid, overlaid.frameIndex == original.frameIndex,
                  overlaid.textureRegistrySnapshot.frameEpoch == original.textureRegistrySnapshot.frameEpoch
            else { return imageTextures }
            for group in environmentGroups {
                if let draw = earlyDraws[group.layerID] ?? prepareSource(layerID: group.layerID,
                    consumers: group.consumers, material: group.material, frame: overlaid) {
                    encodeSource(draw, frame: overlaid)
                }
            }
            publicationFrame = overlaid
        } else {
            publicationFrame = original
        }
        guard !sources.isEmpty,
              let textures = publicationFrame.textureRegistrySnapshot.overlayingLayerSources(sources),
              let updated = publicationFrame.replacingTextureSnapshot(textures) else { return imageTextures }
        submissions.lock.lock()
        let canPublish = submissions.frameIsActive && !submissions.framePreparationComplete
            && !submissions.frameRequiresDrop && submissions.frameFailure == nil
            && submissions.activeTransactions.isEmpty
            && submissions.frame?.textureRegistrySnapshot.frameEpoch == textures.frameEpoch
            && submissions.frame?.frameIndex == textures.frameIndex
        if canPublish { submissions.frame = updated }
        submissions.lock.unlock()
        guard canPublish else { return imageTextures }
        for (layerID, source) in sources { registry.set(source.publication, for: .layerSource(layerID)) }
        return imageTextures.replacingLayerSources(sources, rasterizedMeshes: rasterizedMeshes)
    }
}

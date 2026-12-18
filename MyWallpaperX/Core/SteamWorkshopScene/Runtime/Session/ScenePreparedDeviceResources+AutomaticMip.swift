import Foundation
@preconcurrency import Metal
import simd

nonisolated extension ScenePreparedBaseImageResources {
    typealias AutomaticMipPublication = @MainActor @Sendable (
        [Int: SceneBaseImageTextureLoad.Loaded], [Int: SceneParticleAutomaticColor], Bool
    ) -> Void

    nonisolated struct ImagePlanning {
        let models: Set<String>
        var retainsModelDefaultAliases = false
        var automaticMipConstraints: AutomaticMipConstraints?
        var scalablePlannedColorLayerIDs: Set<Int> = []
    }

    nonisolated struct AutomaticMipConstraints {
        var preservedLayerIDs: Set<Int>
        let exactSources: Set<SceneTextureLoader.SourceKey>
        var animatedTransformIDs: Set<Int> = []
        var particleColorUses: [SceneResourceView.FileInput: [Int: SceneParticleColorProjection]] = [:]
    }

    nonisolated struct AutomaticMipGroupPlacement {
        let worldFrame: simd_float4x4
        let ancestors: [Int]
    }

    static func requiresPlannedColorMip(_ layer: SceneRenderDescriptor.Layer) -> Bool {
        !layer.effects.isEmpty || layer.colorMipSource == .userPropertyFallback
    }

    static func automaticMipConstraints(
        targets: Set<SceneDynamicTarget>, descriptor: SceneRenderDescriptor,
        scalablePlannedColors: Set<Int>, lightingProfiles: [Int: SceneBaseMaterialLightingProfile],
        exactSources: Set<SceneTextureLoader.SourceKey>
    ) -> AutomaticMipConstraints? {
        guard !targets.contains(.camera(.zoom)), !targets.contains(.camera(.generalZoom)) else { return nil }
        var preserved: Set<Int> = []
        var transforms: Set<Int> = []
        for target in targets {
            switch target {
            case let .layer(id, .scale):
                transforms.insert(id)
                preserved.insert(id)
            case let .layer(id, .angles):
                transforms.insert(id)
            case let .layer(id, .perspective), let .layer(id, .size), let .particle(id, .size):
                preserved.insert(id)
            default: break
            }
        }
        preserved.formUnion(descriptor.layers.lazy.filter { layer in
            if requiresPlannedColorMip(layer) && !scalablePlannedColors.contains(layer.id) { return true }
            if layer.colorMipSource == .litCapture && lightingProfiles[layer.id]?.surfaceEnabled != false { return true }
            return transforms.contains(layer.id) && !rootRotationKeepsMipProjection(layer)
        }.map(\.id))
        return .init(preservedLayerIDs: preserved, exactSources: exactSources, animatedTransformIDs: transforms)
    }

    nonisolated static func rootRotationKeepsMipProjection(_ layer: SceneRenderDescriptor.Layer) -> Bool {
        // Root T·R·S preserves the upper bound on projected texture-axis lengths.
        layer.parentID == nil && layer.usesPerspective != true && layer.colorMipSource == .ordinary
            && layer.effects.isEmpty
    }

    static func automaticMipGroupPlacements(
        _ descendants: [SceneRenderDescriptor.Layer], descriptor: SceneRenderDescriptor
    ) -> [Int: AutomaticMipGroupPlacement] {
        guard !descendants.isEmpty else { return [:] }
        let byID = Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) })
        let frames = SceneLayerWorldFrameResolver.compute(
            layers: descendants, byID: byID, sceneOrthoHeight: descriptor.camera.orthoHeight)
        return descendants.reduce(into: [:]) { placements, layer in
            guard let frame = frames[layer.id] else { return }
            var ancestors: [Int] = []
            var parentID = layer.parentID
            // The ordinary mip source already proved a complete, acyclic transform chain.
            while let id = parentID {
                ancestors.append(id)
                parentID = byID[id]?.parentID
            }
            placements[layer.id] = .init(worldFrame: frame, ancestors: ancestors)
        }
    }

    nonisolated struct AutomaticParticleColorSource {
        let input: SceneResourceView.FileInput
        var projections: [Int: SceneParticleColorProjection]
    }

    static func resolveAutomaticParticleColors(
        _ uses: [SceneResourceView.FileInput: [Int: SceneParticleColorProjection]], loader: SceneTextureLoader,
        cancellationCheck: () throws -> Void
    ) throws -> [SceneTextureLoader.SourceKey: AutomaticParticleColorSource] {
        var sources: [SceneTextureLoader.SourceKey: AutomaticParticleColorSource] = [:]
        for (input, projections) in uses {
            try cancellationCheck()
            guard let source = try? loader.sourceKey(for: input) else { continue }
            if let current = sources[source] {
                if projections.isEmpty {
                    sources[source]?.projections.removeAll()
                } else if !current.projections.isEmpty {
                    sources[source]?.projections.merge(projections) { first, _ in first }
                }
            } else {
                sources[source] = .init(input: input, projections: projections)
            }
        }
        return sources
    }

    func prepareAutomaticParticleColors(
        _ sources: [SceneTextureLoader.SourceKey: AutomaticParticleColorSource], cover: Double,
        preserving: Set<SceneTextureLoader.SourceKey>, performanceLongEdge: Int?,
        cancellationCheck: @escaping () throws -> Void
    ) throws -> Bool {
        let nativeBC = device.supportsBCTextureCompression
        var hasReducedColor = false
        var publishedTextures: [MTLTexture] = []
        defer { textureLoader.evictTextures(containedIn: publishedTextures) }
        for (source, request) in sources where !request.projections.isEmpty && !preserving.contains(source) {
            let isRootSource = request.projections.values.first?.ancestors.isEmpty == true
            if performanceLongEdge != nil,
               request.projections.values.contains(where: { $0.ancestors.isEmpty != isRootSource }) { continue }
            try cancellationCheck()
            defer { textureLoader.evictDecodedCaches() }
            guard let prepared = try? textureLoader.prepareTexSource(from: request.input,
                      capturedSource: source, colorMipPreparation: .init(nativeBC: nativeBC),
                      checkCancellation: cancellationCheck),
                  let original = Self.automaticParticleOriginalSizes(prepared) else { continue }

            let selection: SceneOrdinaryImageMipSelection
            let projected: SceneAutomaticTextureProjection.Source?
            if isRootSource, let performanceLongEdge,
               max(original.physical.width, original.physical.height) > CGFloat(performanceLongEdge) {
                selection = .maximumLongEdge(performanceLongEdge)
                projected = nil
            } else {
                guard let maxWidth = request.projections.values.lazy.map(\.width).max() else { continue }
                let aspect = Float(original.physical.width / original.physical.height)
                let heightRatio = SceneParticleGPUInstance.validAspect(aspect) ? Double(1 / aspect) : 1
                let use = SceneAutomaticTextureProjection.Source(worldExtent: SIMD2(maxWidth, maxWidth * heightRatio),
                    layerIDs: request.projections.keys.sorted())
                guard let minimum = use.minimumExtent(for: cover) else { continue }
                selection = .minimumExtent(minimum)
                projected = use
            }
            guard case let .loaded(candidate)? = try? textureLoader.loadCandidate(from: prepared,
                    purpose: .straightAlbedo, device: device, mipSelection: selection,
                    checkCancellation: cancellationCheck) else { continue }
            publishedTextures.append(candidate.texture)
            guard let color = SceneParticleAutomaticColor(candidate: candidate,
                originalAspect: Float(original.mapped.width / original.mapped.height)) else { continue }
            for id in request.projections.keys { automaticParticleColors[id] = color }
            if let use = projected, candidate.authoredBaseMip > 0 {
                hasReducedColor = true
                automaticMipTails[source] = .init(use: use, input: request.input,
                    promotionThreshold: use.maximumCoverScale(forMappedSize: candidate.mappedSize), isParticle: true)
                for projection in request.projections.values {
                    for ancestor in projection.ancestors {
                        automaticMipSourcesByAncestor[ancestor, default: []].insert(source)
                    }
                }
            }
        }
        return hasReducedColor
    }

    private static func automaticParticleOriginalSizes(
        _ prepared: SceneTextureLoader.PreparedTexSource
    ) -> (mapped: CGSize, physical: CGSize)? {
        if let index = prepared.resource.indexedColor?.index {
            return (CGSize(width: index.imageWidth, height: index.imageHeight),
                    CGSize(width: index.textureWidth, height: index.textureHeight))
        }
        guard let container = prepared.container, container.imageCount == 1, !container.isAnimated,
              container.spriteFrames.isEmpty, container.imageWidth > 0, container.imageHeight > 0 else { return nil }
        return (CGSize(width: container.imageWidth, height: container.imageHeight),
                prepared.resource.firstEmbeddedMipSize
                    ?? CGSize(width: container.textureWidth, height: container.textureHeight))
    }

    nonisolated struct AutomaticMipTail {
        let use: SceneAutomaticTextureProjection.Source
        let input: SceneResourceView.FileInput
        // A planned dormant source has no uploaded texture to promote.
        var promotionThreshold: Double?
        var isParticle = false
    }

    static func fullResolutionMipLayerIDs(in descriptor: SceneRenderDescriptor) -> Set<Int> {
        var fullResolutionLayerIDs = SceneNamedTextureDependencyReferenceAnalysis.participatingLayerIDs(
            in: descriptor.layers, includingPotential: true)
        fullResolutionLayerIDs.formUnion(descriptor.materialPasses.lazy.flatMap(\.textureSlots)
            .compactMap { SceneNamedTextureReference.parse($0)?.providerLayerID })
        for layer in descriptor.layers {
            fullResolutionLayerIDs.formUnion(layer.dependencyLayerIDs)
            for dependency in layer.authoredDependencies { fullResolutionLayerIDs.insert(dependency.layerID) }
        }
        return fullResolutionLayerIDs
    }

    static func permitsMipSelection(
        _ layer: SceneRenderDescriptor.Layer, exactLayers: Set<Int>, highPerformance: Bool
    ) -> Bool {
        guard let source = layer.colorMipSource, !exactLayers.contains(layer.id) else { return false }
        let blend = layer.colorBlendMode ?? 0
        switch source {
        case .ordinary:
            return blend == 0 || (blend == 31 && highPerformance && !layer.effects.isEmpty)
        case .projectedOrdinary:
            return blend == 0
        case .litCapture:
            return blend == 0 || (highPerformance && blend == 31)
        case .userPropertyFallback:
            return blend == 0
        }
    }

    static func permitsInBudgetMipProjection(
        _ source: SceneTextureLoader.PreparedTexSource,
        preparation: SceneTexContainerReader.ColorMipPreparation, longEdge: Int
    ) -> Bool {
        if let index = source.resource.indexedColor?.index {
            return index.mips.count > 1 && max(index.mips[0].width, index.mips[0].height) <= longEdge
        }
        guard let container = source.container, preparation.permitsIndex(format: container.format),
              container.mips.count > 1 else { return false }
        return max(container.mips[0].width, container.mips[0].height) <= longEdge
    }

    static func automaticMipUse(
        _ layer: SceneRenderDescriptor.Layer, size: [Float]?, originalSize: [Float]?, group: AutomaticMipGroupPlacement?
    ) -> (world: SIMD2<Double>, capture: SIMD2<Int>)? {
        guard layer.usesPerspective != true else { return nil }
        let renderSize = size ?? layer.renderSizeWH
        if let group {
            return SceneAutomaticTextureProjection.worldExtent(size: renderSize, worldFrame: group.worldFrame)
                .map { ($0, .zero) }
        }
        guard layer.parentID == nil,
              layer.anglesXYZ?.prefix(2).allSatisfy({ $0 == 0 }) != false,
              let world = SceneAutomaticTextureProjection.worldExtent(size: renderSize, scale: layer.scaleXYZ)
        else { return nil }
        if layer.effects.isEmpty { return (world, .zero) }

        // The fixed local grid is independent of the drawable and survives normal mip changes.
        guard let originalSize else { return nil }
        let mapped = CGSize(width: CGFloat(originalSize[0]), height: CGFloat(originalSize[1]))
        guard layer.anglesXYZ?.allSatisfy({ $0 == 0 }) != false,
              SceneOffscreenResolutionPolicy.preferredImageCaptureExtent(mapped) == nil,
              let extent = SceneLayerEffectSourceExtent.resolve(publishedRenderSizeWH: size,
                  authoredRenderSizeWH: layer.renderSizeWH, candidateMappedSize: mapped) else { return nil }
        let placed = extent.placementSize(worldExtent: SIMD2(
            simd_length(SIMD4(Float(world.x), 0, 0, 0)), simd_length(SIMD4(Float(world.y), 0, 0, 0))))
        guard let width = Int(exactly: placed.width.rounded(.up)),
              let height = Int(exactly: placed.height.rounded(.up)),
              let (captureWidth, captureHeight) = SceneOffscreenResolutionPolicy.resolvedDimensions(
                width: width, height: height, hardLimit: SceneOffscreenResolutionPolicy.standardMaximumDimension,
                policy: .standard) else { return nil }
        return (world, SIMD2(captureWidth, captureHeight))
    }

    typealias AutomaticMipPlan = (source: SceneAutomaticTextureProjection.Source, selection: SceneOrdinaryImageMipSelection)

    static func publishedAutomaticMip(
        _ source: SceneAutomaticTextureProjection.Source,
        entries: [Int: Entry], cover: Double
    ) -> SceneBaseImageTextureLoad.Loaded? {
        for layerID in source.layerIDs {
            guard case let .loaded(loaded)? = entries[layerID]?.outcome,
                  let candidate = loaded.candidate else { continue }
            if candidate.authoredBaseMip == 0 || source.maximumCoverScale(forMappedSize: candidate.mappedSize) >= cover {
                return loaded
            }
        }
        return nil
    }

    static func automaticMipPlans(
        _ candidates: [SceneTextureLoader.SourceKey: SceneAutomaticTextureProjection.Source],
        cover: Double?, exactSources: Set<SceneTextureLoader.SourceKey>, constraints: AutomaticMipConstraints?,
        groups: [Int: AutomaticMipGroupPlacement]
    ) -> [SceneTextureLoader.SourceKey: AutomaticMipPlan] {
        guard let cover, let constraints else { return [:] }
        return candidates.reduce(into: [:]) { plans, element in
            let (source, use) = element
            guard !exactSources.contains(source), !constraints.exactSources.contains(source),
                  constraints.preservedLayerIDs.isDisjoint(with: use.layerIDs),
                  !use.layerIDs.contains(where: { layerID in
                      groups[layerID].map { !constraints.animatedTransformIDs.isDisjoint(with: $0.ancestors) } == true
                  }),
                  let minimum = use.minimumExtent(for: cover) else { return }
            plans[source] = (use, .minimumExtent(minimum))
        }
    }

    static func automaticMipSourcesByAncestor(
        _ tails: [SceneTextureLoader.SourceKey: AutomaticMipTail], groups: [Int: AutomaticMipGroupPlacement]
    ) -> [Int: Set<SceneTextureLoader.SourceKey>] {
        guard !groups.isEmpty else { return [:] }
        var sources: [Int: Set<SceneTextureLoader.SourceKey>] = [:]
        for (source, tail) in tails {
            for layer in tail.use.layerIDs {
                for ancestor in groups[layer]?.ancestors ?? [] {
                    sources[ancestor, default: []].insert(source)
                }
            }
        }
        return sources
    }

    static func shareRequestedModelAlias(
        _ layer: SceneRenderDescriptor.Layer, entry: Entry?, keys: Set<String>,
        materials: ScenePreparedImageMaterialCatalog,
        into resources: inout [String: ScenePreparedDynamicImageResource]
    ) {
        // Mip-tail candidates already use the ordinary model default, without an instance override.
        guard !keys.isEmpty, let model = layer.imagePath else { return }
        let key = model.lowercased()
        guard keys.contains(key), resources[key] == nil else { return }
        let identity = SceneModelResourceIdentity(model).value
        let state = materials.renderStates[identity]
        guard state?.requiresDepthAttachment != true,
              let profile = materials.profiles[identity],
              case let .loaded(loaded)? = entry?.outcome, loaded.animation == nil,
              let candidate = loaded.candidate, candidate.authoredBaseMip > 0,
              candidate.texture === loaded.texture else { return }
        resources[key] = .init(modelPath: model, product: .image(candidate),
            naturalSizeWH: entry?.naturalSizeWH, lightingProfile: profile, imageMaterialRenderState: state)
    }

    static func modelDefaultAlias(
        _ layer: SceneRenderDescriptor.Layer, model: String, entry: Entry,
        materials: ScenePreparedImageMaterialCatalog, puppets: ScenePreparedPuppetResources,
        retainAliases: Bool, tail: AutomaticMipTail?,
        resolver: inout SceneTexturePathResolver, loader: SceneTextureLoader
    ) throws -> ScenePreparedDynamicImageResource? {
        guard case let .loaded(loaded)? = entry.outcome, loaded.animation == nil,
              let candidate = loaded.candidate, candidate.texture === loaded.texture else { return nil }
        let identity = SceneModelResourceIdentity(model).value
        let profile = materials.profiles[identity]
        if let profile {
            guard layer.puppetMeshPath == nil || !profile.surfaceEnabled else { return nil }
            if layer.staticBaseTexturePath != nil {
                guard let input = resolver.resolvePrimaryTexture(modelPath: model),
                      try (input == entry.input || loader.sourceKey(for: input) == entry.source) else { return nil }
            }
        } else {
            // Launch joins the default texture with a successfully prepared source Program.
            guard retainAliases, layer.staticBaseTexturePath == nil, layer.puppetMeshPath == nil,
                  !materials.builtinModelPaths.contains(identity) else { return nil }
        }
        let pose = puppets.defaultPose(for: layer)
        guard layer.puppetMeshPath == nil || pose != nil else { return nil }
        let product: ScenePreparedDynamicImageResource.Product
        if tail?.use.layerIDs.contains(layer.id) == true, let naturalSize = entry.naturalSizeWH {
            guard retainAliases else { return nil }
            product = .ordinaryAlias(layerID: layer.id, sizeWH: naturalSize)
        } else {
            product = .image(candidate)
        }
        return .init(modelPath: model, product: product, naturalSizeWH: entry.naturalSizeWH,
                     puppetMeshPath: layer.puppetMeshPath, puppetPose: pose, lightingProfile: profile)
    }

    static func keepPublishedAutomaticTails(
        _ plans: [SceneTextureLoader.SourceKey: AutomaticMipPlan], entries: [Int: Entry],
        deferredLayerIDs: Set<Int>, loader: SceneTextureLoader
    ) -> [SceneTextureLoader.SourceKey: AutomaticMipTail] {
        var tails: [SceneTextureLoader.SourceKey: AutomaticMipTail] = [:]
        var textures: [MTLTexture] = []
        for (source, plan) in plans {
            if let deferredID = plan.source.layerIDs.first(where: { deferredLayerIDs.contains($0) }),
               let entry = entries[deferredID] {
                tails[source] = .init(use: plan.source, input: entry.input, promotionThreshold: nil)
            }
            for id in plan.source.layerIDs {
                guard let entry = entries[id], case let .loaded(loaded)? = entry.outcome,
                      let candidate = loaded.candidate else { continue }
                if candidate.authoredBaseMip > 0 {
                    tails[source] = .init(use: plan.source, input: entry.input,
                        promotionThreshold: plan.source.maximumCoverScale(forMappedSize: candidate.mappedSize))
                    textures.append(loaded.texture)
                } else { tails[source] = nil }
                break
            }
        }
        // Prepared entries are the shared owner of promotable tails.
        loader.evictTextures(containedIn: textures)
        return tails
    }

    @MainActor
    func retireAutomaticParticleColors(layerIDs: Set<Int>) {
        deferredLock.withLock {
            var removed = false
            for id in layerIDs { removed = automaticParticleColors.removeValue(forKey: id) != nil || removed }
            guard removed else { return }
            let retired = automaticMipTails.compactMap { source, tail in
                tail.isParticle && tail.use.layerIDs.allSatisfy { automaticParticleColors[$0] == nil } ? source : nil
            }
            for source in retired { automaticMipTails.removeValue(forKey: source) }
            // The in-flight publication clears the wait and wakes the held frame.
        }
    }

    @MainActor
    func promoteAutomaticMips(to density: Double?, publish: @escaping AutomaticMipPublication) {
        if let density {
            guard density.isFinite, deferredLock.withLock({
                guard !automaticMipTails.isEmpty, density > automaticMipDemand else { return false }
                automaticMipDemand = density
                return true
            }) else { return }
        }
        prepareAutomaticMips(publish: publish)
    }

    @MainActor
    func requireOriginalAutomaticMips(layerIDs: Set<Int>, ancestorIDs: Set<Int>, models: [String], cameraChanged: Bool,
        publish: @escaping AutomaticMipPublication
    ) {
        let changed = deferredLock.withLock {
            let count = scriptMipPromotions.count
            if cameraChanged {
                scriptMipPromotions.formUnion(automaticMipTails.keys)
            } else {
                func requireLayer(_ id: Int) {
                    if let source = entries[id]?.source, automaticMipTails[source]?.use.layerIDs.contains(id) == true {
                        scriptMipPromotions.insert(source)
                    } else if automaticParticleColors[id]?.ordinaryTextureUse.baseMip ?? 0 > 0 {
                        for (source, tail) in automaticMipTails where tail.isParticle && tail.use.layerIDs.contains(id) {
                            scriptMipPromotions.insert(source)
                        }
                    }
                }
                for id in layerIDs { requireLayer(id) }
                for id in ancestorIDs {
                    guard let sources = automaticMipSourcesByAncestor[id] else { continue }
                    let active = sources.filter { automaticMipTails[$0] != nil }
                    automaticMipSourcesByAncestor[id] = active.isEmpty ? nil : active
                    scriptMipPromotions.formUnion(active)
                }
                for model in models {
                    if case let .ordinaryAlias(id, _)? = dynamicImageResources[model.lowercased()]?.product {
                        requireLayer(id)
                    }
                }
            }
            return scriptMipPromotions.count != count
        }
        if changed { prepareAutomaticMips(publish: publish) }
    }

    @MainActor
    private func prepareAutomaticMips(publish: @escaping AutomaticMipPublication) {
        guard !preparingAutomaticMips else { return }
        let (cover, requests) = deferredLock.withLock {
            let requests = automaticMipTails.filter { source, tail in
                scriptMipPromotions.contains(source)
                    || tail.promotionThreshold.map { $0 < automaticMipDemand } == true
            }
            for source in requests.keys { automaticMipTails[source]?.promotionThreshold = automaticMipDemand }
            return (automaticMipDemand, requests)
        }
        guard !requests.isEmpty else { return }
        let originals = scriptMipPromotions
        preparingAutomaticMips = true
        deferredQueue.async { [weak self] in
            guard let self else { return }
            let prepared = Self.prepareAutomaticMipPromotions(requests, originals: originals, cover: cover,
                loader: self.deferredTextureLoader, device: self.device, checkCancellation: self.checkDeferredCancellation)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.preparingAutomaticMips = false
                var updates: [Int: SceneBaseImageTextureLoad.Loaded] = [:]
                var spriteUpdates: [Int: SceneParticleAutomaticColor] = [:]
                let resumesScriptFrame: Bool? = self.deferredLock.withLock {
                    guard !self.cancelled else { return nil }
                    let hadScriptWait = !self.scriptMipPromotions.isEmpty
                    for (source, product) in prepared {
                        guard var tail = requests[source] else { continue }
                        if case let .particle(candidate) = product {
                            guard self.automaticMipTails[source] != nil,
                                  let aspect = tail.use.layerIDs.lazy.compactMap({
                                      self.automaticParticleColors[$0]?.originalAspect
                                  }).first,
                                  let color = SceneParticleAutomaticColor(candidate: candidate,
                                      originalAspect: aspect) else { continue }
                            for id in tail.use.layerIDs where self.automaticParticleColors[id] != nil {
                                spriteUpdates[id] = color
                                self.automaticParticleColors[id] = color
                            }
                            tail.promotionThreshold = max(cover,
                                tail.use.maximumCoverScale(forMappedSize: candidate.mappedSize))
                            self.automaticMipTails[source] = candidate.authoredBaseMip > 0 ? tail : nil
                            continue
                        }
                        guard case let .baseImage(loaded) = product, var candidate = loaded.candidate else { continue }
                        var selected = loaded
                        var active: [Int] = []
                        for layerID in tail.use.layerIDs {
                            guard case let .loaded(current)? = self.entries[layerID]?.outcome else { continue }
                            active.append(layerID)
                            // A deferred load can complete at a newer size before this callback runs.
                            if let ready = current.candidate, ready.authoredBaseMip < candidate.authoredBaseMip {
                                selected = current
                                candidate = ready
                            }
                        }
                        for layerID in active { updates[layerID] = selected }
                        tail.promotionThreshold = max(cover, tail.use.maximumCoverScale(forMappedSize: candidate.mappedSize))
                        self.automaticMipTails[source] = candidate.authoredBaseMip > 0 ? tail : nil
                    }
                    for source in originals { self.automaticMipTails.removeValue(forKey: source) }
                    self.scriptMipPromotions.formIntersection(self.automaticMipTails.keys)
#if DEBUG
                    Self.reportAutomaticMipRetirement(entries: self.entries, layerIDs: updates.keys)
                    if !originals.isEmpty, SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
                        let full = originals.count { prepared[$0]?.baseMip == 0 }
                        NSLog("MWX Scene: phase=automatic-script-mip requested=%ld original=%ld",
                            originals.count, full)
                    }
#endif
                    for (layerID, loaded) in updates { self.entries[layerID]?.outcome = .loaded(loaded) }
                    return hadScriptWait && self.scriptMipPromotions.isEmpty
                }
                guard let resumesScriptFrame else { return }
                if !updates.isEmpty || !spriteUpdates.isEmpty || resumesScriptFrame {
                    publish(updates, spriteUpdates, resumesScriptFrame)
                }
                self.prepareAutomaticMips(publish: publish)
            }
        }
    }

    nonisolated enum AutomaticMipProduct {
        case baseImage(SceneBaseImageTextureLoad.Loaded)
        case particle(SceneTextureCandidate)

        var baseMip: Int? {
            switch self {
            case let .baseImage(loaded): loaded.candidate?.authoredBaseMip
            case let .particle(candidate): candidate.authoredBaseMip
            }
        }
    }

    static func prepareAutomaticMipPromotions(
        _ requests: [SceneTextureLoader.SourceKey: AutomaticMipTail],
        originals: Set<SceneTextureLoader.SourceKey>, cover: Double,
        loader: SceneTextureLoader, device: MTLDevice, checkCancellation: @escaping () throws -> Void
    ) -> [SceneTextureLoader.SourceKey: AutomaticMipProduct] {
        var updates: [SceneTextureLoader.SourceKey: AutomaticMipProduct] = [:]
        for (source, request) in requests {
            let selection: SceneOrdinaryImageMipSelection?
            if originals.contains(source) {
                selection = nil
            } else {
                guard let minimum = request.use.minimumExtent(for: cover) else { continue }
                selection = .minimumExtent(minimum)
            }
            do {
                defer { loader.evictDecodedCaches() }
                try checkCancellation()
                let nativeBC = device.supportsBCTextureCompression
                let mipPreparation = selection.map {
                    SceneBaseImageTextureLoad.colorMipPreparation(for: $0, nativeBC: nativeBC)
                } ?? .init(nativeBC: nativeBC)
                guard let prepared = try loader.prepareTexSource(from: request.input,
                        source: source, colorMipPreparation: mipPreparation,
                        checkCancellation: checkCancellation) else { continue }
                if request.isParticle {
                    guard case let .loaded(candidate) = try loader.loadCandidate(from: prepared,
                        purpose: .straightAlbedo, device: device, mipSelection: selection,
                        checkCancellation: checkCancellation) else { continue }
                    loader.evictTextures(containedIn: [candidate.texture])
                    updates[source] = .particle(candidate)
                } else if case let .loaded(loaded) = try SceneBaseImageTextureLoad.loadOrdinaryCandidate(
                    from: request.input, loader: loader, device: device, preparedTexSource: prepared,
                    mipSelection: selection, originalMipReason: .projection, checkCancellation: checkCancellation
                ) {
                    loader.evictTextures(containedIn: [loaded.texture])
                    updates[source] = .baseImage(loaded)
                }
            } catch is CancellationError { break } catch { continue }
        }
        return updates
    }

#if DEBUG
    static func reportAutomaticMipRetirement(
        entries: [Int: Entry], layerIDs: Dictionary<Int, SceneBaseImageTextureLoad.Loaded>.Keys
    ) {
        guard ProcessInfo.processInfo.environment["MWX_SCENE_DEBUG_INITIAL_WINDOW_SCALE"] != nil else { return }
        for layerID in layerIDs {
            guard case let .loaded(old)? = entries[layerID]?.outcome else { continue }
            let texture = old.texture
            let size = "\(texture.width)x\(texture.height)"
            let allocation = texture.allocatedSize
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak texture] in
                NSLog("MWX Scene: phase=automatic-mip-retirement layer=%ld size=%@ bytes=%ld released=%@",
                    layerID, size, allocation, texture == nil ? "true" : "false")
            }
        }
    }
#endif
}

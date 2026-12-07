import Foundation
import CoreGraphics
import Metal

nonisolated struct ScenePreparedDynamicImageResource {
    nonisolated enum Product {
        case image(SceneTextureCandidate)
        case ordinaryAlias(layerID: Int, sizeWH: [Float])
        case video(source: SceneTextureLoader.SourceKey, file: SceneVideoOwnedFile, sizeWH: [Float])
    }

    let modelPath: String
    let product: Product
    /// Source image extent retained before texture normalization/downscaling.
    var naturalSizeWH: [Float]? = nil
    var puppetMeshPath: String? = nil
    var puppetPose: ScenePuppetLayerLoad.PreparedPose? = nil
    /// A model-default built-in recipe, never an authored layer instance.
    var lightingProfile: SceneBaseMaterialLightingProfile? = nil
    var imageMaterialRenderState: SceneMaterialRenderState? = nil

    var renderSizeWH: [Float] {
        switch product {
        case let .image(candidate):
            [Float(candidate.texture.width), Float(candidate.texture.height)]
        case let .ordinaryAlias(_, sizeWH), let .video(_, _, sizeWH): sizeWH
        }
    }
}

nonisolated enum SceneDeferredBaseImageStatus: Equatable {
    case notDeferred
    case pending
    case loading
    case ready
    case failed(String)
}

/// Device-bound ordinary base images shared across AppKit surfaces. The same owner
/// prepares visible entries before activation and publishes dormant alternatives on demand.
/// Puppet models and atlases are shared; poses and GPU geometry remain surface-scoped.
nonisolated final class ScenePreparedBaseImageResources: @unchecked Sendable {
    var automaticMipTails: [SceneTextureLoader.SourceKey: AutomaticMipTail]
    var automaticMipDemand: Double
    var automaticParticleColors: [Int: SceneParticleAutomaticColor] = [:]
    var preparingAutomaticMips = false
    var scriptMipPromotions: Set<SceneTextureLoader.SourceKey> = []
    private(set) var watchesScriptMipProjection: Bool
    var automaticMipSourcesByAncestor: [Int: Set<SceneTextureLoader.SourceKey>]

    nonisolated struct Entry {
        let input: SceneResourceView.FileInput
        let source: SceneTextureLoader.SourceKey
        var outcome: SceneBaseImageTextureLoad.Outcome?
        let naturalSizeWH: [Float]?
        var deferredMip: (selection: SceneOrdinaryImageMipSelection?, reason: SceneTextureUse.Reason)?
    }

    nonisolated private struct ConditionalAtlas {
        let input: SceneResourceView.FileInput
        let conditions: SceneTextureAtlasConditions
        var layerIDs: Set<Int> = []
        var assetIdentities: Set<SceneAssetTextureIdentity> = []
    }

    nonisolated private struct ConditionalProduct {
        let selection: Set<UInt32>
        let loaded: SceneBaseImageTextureLoad.Loaded?
    }

    nonisolated struct ConditionalUpdates {
        var baseImages: [Int: SceneBaseImageTextureLoad.Loaded] = [:]
        var assets: [SceneAssetTextureIdentity: SceneTextureProviderState] = [:]
    }

    nonisolated private struct PreparedConditionalTransaction {
        var products: [SceneTextureLoader.SourceKey: ConditionalProduct] = [:]
        var assets: [SceneAssetTextureIdentity: SceneTextureProviderState] = [:]
    }

    typealias ConditionalSelections = [SceneTextureLoader.SourceKey: Set<UInt32>]

    nonisolated private struct ConditionalRequest {
        let generation: UInt64
        var selections: ConditionalSelections
        var result: Result<PreparedConditionalTransaction, Error>?
    }

    let textureLoader: SceneTextureLoader
    let puppets: ScenePreparedPuppetResources
    let puppetClipping: [String: PuppetClippingPreparation]
    let deferredTextureLoader: SceneTextureLoader
    private let deferredSpriteTextureLoader = SceneMultiImageSpriteTextureLoader()
    let deferredLock = NSLock()
    let deferredQueue: DispatchQueue
    private let sceneGeneration: UInt64
    let device: MTLDevice
    var entries: [Int: Entry]
    private var conditionalAtlases: [SceneTextureLoader.SourceKey: ConditionalAtlas]
    private(set) var conditionalPropertyKeys: Set<String>
    private var conditionalProducts: [SceneTextureLoader.SourceKey: ConditionalProduct]
    private var conditionalRequest: ConditionalRequest?
    private var deferredStates: [Int: SceneDeferredBaseImageStatus]
    private var requestedGenerations: [Int: UInt64] = [:]
    private var preferredLayerID: Int?
    private var workerScheduled = false
    var cancelled = false
    let dynamicImageResources: [String: ScenePreparedDynamicImageResource]
    let deferredLayerIDs: Set<Int>
    let hasPotentialBaseImageMips: Bool
    let loadedCount: Int
    let failedCount: Int

    private init(
        textureLoader: SceneTextureLoader,
        puppets: ScenePreparedPuppetResources,
        puppetClipping: [String: PuppetClippingPreparation],
        sceneGeneration: UInt64,
        device: MTLDevice,
        entries: [Int: Entry],
        conditionalAtlases: [SceneTextureLoader.SourceKey: ConditionalAtlas],
        conditionalProducts: [SceneTextureLoader.SourceKey: ConditionalProduct],
        dynamicImageResources: [String: ScenePreparedDynamicImageResource],
        deferredLayerIDs: Set<Int>,
        automaticMipTails: [SceneTextureLoader.SourceKey: AutomaticMipTail],
        automaticMipDemand: Double,
        watchesScriptMipProjection: Bool,
        automaticMipSourcesByAncestor: [Int: Set<SceneTextureLoader.SourceKey>],
        hasPotentialBaseImageMips: Bool, loadedCount: Int,
        failedCount: Int
    ) {
        self.textureLoader = textureLoader
        self.puppets = puppets
        self.puppetClipping = puppetClipping
        self.deferredTextureLoader = SceneTextureLoader(
            uploadCommandQueue: textureLoader.uploadCommandQueue,
            decodeCacheBudget: textureLoader.decodeCacheBudget
        )
        self.sceneGeneration = sceneGeneration
        self.device = device
        self.entries = entries
        self.automaticMipTails = automaticMipTails
        self.automaticMipDemand = automaticMipDemand
        self.watchesScriptMipProjection = watchesScriptMipProjection
        self.automaticMipSourcesByAncestor = automaticMipSourcesByAncestor
        self.conditionalAtlases = conditionalAtlases
        self.conditionalProducts = conditionalProducts
        self.conditionalPropertyKeys = Set(conditionalAtlases.values.flatMap { $0.conditions.bindings.values.map(\.propertyKey) })
        self.dynamicImageResources = dynamicImageResources
        self.deferredStates = Dictionary(uniqueKeysWithValues: deferredLayerIDs.map { ($0, .pending) })
        self.deferredLayerIDs = deferredLayerIDs
        self.hasPotentialBaseImageMips = hasPotentialBaseImageMips
        self.loadedCount = loadedCount
        self.failedCount = failedCount
        self.deferredQueue = DispatchQueue(
            label: "com.mywallpaperx.scene-deferred-base-images.\(sceneGeneration)",
            qos: .userInitiated
        )
    }

    static func prepare(
        descriptor: SceneRenderDescriptor,
        resourceView: SceneResourceView,
        device: MTLDevice,
        spriteTextureLoader: SceneMultiImageSpriteTextureLoader,
        sceneGeneration: UInt64,
        cacheDirectory: URL,
        effectivePropertyValues: [String: SceneUserPropertyValue] = [:],
        dynamicImageModelPaths: Set<String> = [],
        dynamicImageRequestsProvider: (() throws -> ImagePlanning)? = nil,
        deferredBaseImageLayerIDs: Set<Int> = [],
        imageGeometryModels: [SceneAssetCatalog.ModelAsset] = [],
        ordinaryColorMipLongEdge: Int? = nil,
        automaticMipDensity: Double? = nil,
        geometryPrepared: ([Int: [Float]]) -> Void = { _ in },
        uploadCommandQueue: SceneTextureUploadCommandQueue = .init(),
        decodeCacheBudget: SceneTextureDecodeCacheBudget = .init(
            maximumBytes: 1_024 * 1_024 * 1_024
        ),
        cancellationCheck: () throws -> Void
    ) throws -> ScenePreparedBaseImageResources {
        try withoutActuallyEscaping(cancellationCheck) { cancellationCheck in
            let textureLoader = SceneTextureLoader(
                uploadCommandQueue: uploadCommandQueue,
                decodeCacheBudget: decodeCacheBudget
            )
            let resolver = SceneTexturePathResolver(
                resourceView: resourceView,
                descriptor: descriptor
            )
            let puppets = try ScenePreparedPuppetResources.prepare(
                descriptor: descriptor, resourceView: resourceView,
                cancellationCheck: cancellationCheck)
            var entries: [Int: Entry] = [:]
            var loadedCount = 0
            var failedCount = 0
            var deferredLayerIDs: Set<Int> = []
            var conditionalAtlases: [SceneTextureLoader.SourceKey: ConditionalAtlas] = [:]
            var conditionalProducts: [SceneTextureLoader.SourceKey: ConditionalProduct] = [:]
            var conditionalInputs: [SceneTextureLoader.SourceKey: SceneTextureLoader.PreparedTexSource] = [:]
            let models = Dictionary(uniqueKeysWithValues: imageGeometryModels.map {
                ($0.relativePath, $0)
            })
            var imageRequests: [Int: (url: SceneResourceView.FileInput, source: SceneTextureLoader.SourceKey,
                direct: SceneTextureLoader.PreparedDirectImageSource?, videoPayload: Bool)] = [:]
            var videoModelPaths: Set<String> = []
            var hasPotentialBaseImageMips = false
            var geometry: [Int: [Float]] = [:]
            var automaticGroupCandidates: [SceneRenderDescriptor.Layer] = []
            var mipEligibility: [Int: (fixedLongEdge: Int?, projects: Bool)] = [:]
            let automaticCover = automaticMipDensity.flatMap { $0 > 0 ? $0 : nil }
            let fullResolutionLayerIDs = ordinaryColorMipLongEdge != nil || automaticCover != nil
                ? Self.fullResolutionMipLayerIDs(in: descriptor) : []
            let preparesNativeBC = device.supportsBCTextureCompression
                && (ordinaryColorMipLongEdge != nil || automaticMipDensity != nil)
            for layer in descriptor.layers where layer.isImageRenderable {
                try cancellationCheck()
                guard layer.contentKind != "solid" || layer.staticBaseTexturePath != nil else { continue }
                guard let url = resolver.resolvePrimaryTexture(for: layer) else {
                    hasPotentialBaseImageMips = hasPotentialBaseImageMips || layer.colorMipSource != nil
                    continue
                }
                let fixedLongEdge = layer.colorMipSource == .projectedOrdinary ? nil : ordinaryColorMipLongEdge
                let allowsMip = (fixedLongEdge != nil || automaticCover != nil)
                    && Self.permitsMipSelection(layer, exactLayers: fullResolutionLayerIDs,
                        highPerformance: ordinaryColorMipLongEdge != nil)
                let projectsWithinLimit = automaticCover != nil && layer.parentID == nil
                    && layer.colorMipSource == .ordinary && (layer.colorBlendMode ?? 0) == 0
                let rawRGBA: SceneTexContainerReader.ColorMipPreparation.RawRGBA? = if !allowsMip {
                    nil
                } else if let fixedLongEdge {
                    .maximumLongEdge(fixedLongEdge, projectsWithinLimit: projectsWithinLimit)
                } else {
                    automaticCover == nil ? nil : .projection(minimumExtent: nil)
                }
                let colorMipPreparation = SceneTexContainerReader.ColorMipPreparation(
                    nativeBC: preparesNativeBC && allowsMip, rawRGBA: rawRGBA)
                let preparedTex = try textureLoader.prepareTexSource(from: url, colorMipPreparation: colorMipPreparation,
                    checkCancellation: cancellationCheck)
                let direct = try textureLoader.prepareDirectImageSource(from: url, checkCancellation: cancellationCheck)
                let container = preparedTex?.container
                let isVideo = container?.isVideoMp4 == true
                let videoModelPath = isVideo && layer.contentKind == "image" ? layer.imagePath.flatMap {
                    url == resolver.resolvePrimaryTexture(modelPath: $0) ? $0 : nil
                } : nil
                if let videoModelPath { videoModelPaths.insert(videoModelPath) }
                let videoPayload = videoModelPath != nil && layer.puppetMeshPath == nil
                    && container?.format == 0 && container?.isVolume == false
                if layer.colorMipSource != nil && !(videoPayload && container?.mips.count == 1) {
                    hasPotentialBaseImageMips = true
                }
                guard let source = preparedTex?.source ?? direct?.source else { continue }
                guard preparedTex?.indexedColorSize != nil || SceneBaseImageTextureLoad.specializedLoadReason(
                    url: url, container: container, usesPuppet: false
                ) == nil else {
                    continue
                }
                let naturalSize = try direct.map {
                    try textureLoader.preparedNaturalImageSize(from: $0, checkCancellation: cancellationCheck)
                } ?? preparedTex?.indexedColorSize ?? container.map { CGSize(width: $0.imageWidth, height: $0.imageHeight) }
                let naturalSizeWH = naturalSize.map { [Float($0.width), Float($0.height)] }
                entries[layer.id] = .init(input: url, source: source, outcome: nil, naturalSizeWH: naturalSizeWH)
                if layer.contentKind == "image", layer.puppetMeshPath == nil, !isVideo,
                   let model = layer.imagePath.flatMap({ models[$0] }) {
                    if model.autosize == true, let naturalSizeWH,
                       naturalSizeWH.allSatisfy({ $0.isFinite && $0 > 0 }) {
                        geometry[layer.id] = naturalSizeWH
                    } else if model.autosize != true, layer.size == nil,
                              !model.hasDeclaredSizeFields, model.declaredSizeWH == nil,
                              case let .object(authored)? = layer.initialConfiguration,
                              authored["size"] == nil {
                        geometry[layer.id] = [1, 1]
                    }
                }
                if let preparedTex, let variants = container?.conditionalVariants, !variants.isEmpty {
                    if conditionalAtlases[source] == nil {
                        conditionalAtlases[source] = .init(input: url, conditions: SceneTextureAtlasConditions(variants))
                        conditionalInputs[source] = preparedTex
                    }
                    conditionalAtlases[source]?.layerIDs.insert(layer.id)
                    continue
                }
                if automaticCover != nil, fixedLongEdge == nil, allowsMip,
                   layer.parentID != nil, layer.usesPerspective != true,
                   naturalSizeWH != nil,
                   (preparedTex?.resource.indexedColor?.index.mips.count ?? container?.mips.count ?? 0) > 1 {
                    automaticGroupCandidates.append(layer)
                }
                if allowsMip, let preparedTex {
                    mipEligibility[layer.id] = (fixedLongEdge, fixedLongEdge.map {
                        projectsWithinLimit && Self.permitsInBudgetMipProjection(preparedTex,
                            preparation: colorMipPreparation, longEdge: $0)
                    } ?? true)
                }
                if deferredBaseImageLayerIDs.contains(layer.id) {
                    deferredLayerIDs.insert(layer.id)
                    continue
                }
                imageRequests[layer.id] = (url, source, direct?.admitForPreparation() == true ? direct : nil, videoPayload)
            }
            try cancellationCheck()
            geometryPrepared(geometry)
            uploadCommandQueue.beginMipmapBatch()
            for (source, atlas) in conditionalAtlases {
                try cancellationCheck()
                let selection = atlas.conditions.selection { $0.matches(effectivePropertyValues) }
                if let loaded = try prepareConditionalAtlas(conditionalInputs.removeValue(forKey: source)!,
                    selection: selection, loader: textureLoader, device: device,
                    checkCancellation: cancellationCheck) {
                    conditionalProducts[source] = .init(selection: selection, loaded: loaded)
                    loadedCount += atlas.layerIDs.count
                } else {
                    failedCount += atlas.layerIDs.count
                }
            }
            let defaultMipReason: SceneTextureUse.Reason =
                ordinaryColorMipLongEdge == nil && automaticMipDensity == nil ? .highQuality : .preservedPixels
            func loadInitialImage(_ layer: SceneRenderDescriptor.Layer, mipSelection: SceneOrdinaryImageMipSelection? = nil,
                                  originalMipReason: SceneTextureUse.Reason) throws {
                guard let request = imageRequests.removeValue(forKey: layer.id) else { return }
                try cancellationCheck()
                if request.videoPayload {
                    // Preserve the ordinary revision boundary without reparsing a non-uploadable payload.
                    if let source = try textureLoader.sourceKey(for: request.url, checkCancellation: cancellationCheck),
                       source != request.source { throw SceneResourceView.ReadError.sourceChanged }
                    failedCount += 1
                    return
                }
                let outcome = SceneBaseImageTextureLoad.load(
                    from: request.url,
                    usesPuppet: layer.puppetMeshPath != nil,
                    loader: textureLoader,
                    spriteTextureLoader: spriteTextureLoader,
                    device: device, source: request.source, preparedDirectImageSource: request.direct,
                    mipSelection: mipSelection, originalMipReason: originalMipReason,
                    checkCancellation: cancellationCheck
                )
                if case let .failed(failure) = outcome { try failure.rethrowResourceReadFailure() }
                switch outcome {
                case .loaded:
                    entries[layer.id] = .init(input: request.url, source: request.source, outcome: outcome,
                        naturalSizeWH: entries[layer.id]?.naturalSizeWH)
                    loadedCount += 1
                case .failed:
                    failedCount += 1
                }
            }
            var mipTailLayers: [(layer: SceneRenderDescriptor.Layer, fixedLimit: Bool)] = []
            var automaticSources: [SceneTextureLoader.SourceKey: SceneAutomaticTextureProjection.Source] = [:]
            let fixedExactSources = Set(fullResolutionLayerIDs.compactMap { entries[$0]?.source })
            var exactSources = fixedExactSources
            let automaticGroups = Self.automaticMipGroupPlacements(automaticGroupCandidates, descriptor: descriptor)
            for layer in descriptor.layers {
                var mipReason = defaultMipReason
                if let eligibility = mipEligibility[layer.id], let entry = entries[layer.id], let size = entry.naturalSizeWH {
                    if let fixedLongEdge = eligibility.fixedLongEdge {
                        if size.contains(where: { $0 > Float(fixedLongEdge) }) {
                            mipTailLayers.append((layer, true))
                            continue
                        }
                        mipReason = .alreadyFits
                    }
                    if eligibility.projects, let automaticCover,
                       let use = Self.automaticMipUse(layer, size: geometry[layer.id], originalSize: size,
                           group: automaticGroups[layer.id]),
                       let required = SceneAutomaticTextureProjection.minimumExtent(worldExtent: use.world, coverScale: automaticCover) {
                        if size[0] / 2 >= Float(max(required.x, use.capture.x)), size[1] / 2 >= Float(max(required.y, use.capture.y)) {
                            automaticSources[entry.source, default: .init(worldExtent: use.world, layerIDs: [])]
                                .include(layerID: layer.id, worldExtent: use.world, capture: use.capture)
                            mipTailLayers.append((layer, false))
                            continue
                        }
                        mipReason = .projection
                    }
                }
                if automaticCover != nil, let source = entries[layer.id]?.source { exactSources.insert(source) }
                if deferredLayerIDs.contains(layer.id) { entries[layer.id]?.deferredMip = (nil, mipReason) }
                try loadInitialImage(layer, originalMipReason: mipReason)
            }
            let planning = try dynamicImageRequestsProvider?() ?? .init(models: dynamicImageModelPaths)
            let requestedModels = planning.models
            let imageMaterials = ScenePreparedImageMaterialCatalog(descriptor: descriptor)
            let performanceSelection = ordinaryColorMipLongEdge.map(SceneOrdinaryImageMipSelection.maximumLongEdge)
            let requestedAliasKeys = performanceSelection == nil ? [] : Set(requestedModels.map { $0.lowercased() })
            var dynamicImageResources: [String: ScenePreparedDynamicImageResource] = [:]
            var constraints = planning.automaticMipConstraints
            if constraints != nil {
                for path in requestedModels {
                    guard let input = resolver.resolvePrimaryTexture(modelPath: path),
                          let source = try textureLoader.sourceKey(for: input,
                            checkCancellation: cancellationCheck) else { continue }
                    exactSources.insert(source)
                }
                if planning.retainsModelDefaultAliases {
                    constraints?.preservedLayerIDs.formUnion(deferredLayerIDs)
                }
            }
            let particleSources = try Self.resolveAutomaticParticleColors(constraints?.particleColorUses ?? [:],
                loader: textureLoader, cancellationCheck: cancellationCheck)
            let automaticPlans = Self.automaticMipPlans(automaticSources, cover: automaticCover,
                exactSources: exactSources.union(particleSources.keys), constraints: constraints, groups: automaticGroups)
            for (layer, fixedLimit) in mipTailLayers {
                let canScale = !Self.requiresPlannedColorMip(layer)
                    || planning.scalablePlannedColorLayerIDs.contains(layer.id)
                let sharesExactFallback = layer.colorMipSource == .userPropertyFallback
                    && entries[layer.id].map { fixedExactSources.contains($0.source) } == true
                let performance = fixedLimit && canScale && !sharesExactFallback ? performanceSelection : nil
                if deferredLayerIDs.contains(layer.id) {
                    entries[layer.id]?.deferredMip = (performance, .preservedPixels)
                } else {
                    let selection = fixedLimit ? performance : imageRequests[layer.id].flatMap { automaticPlans[$0.source]?.selection }
                    try loadInitialImage(layer, mipSelection: selection, originalMipReason: .preservedPixels)
                    Self.shareRequestedModelAlias(layer, entry: entries[layer.id], keys: fixedLimit ? requestedAliasKeys : [],
                        materials: imageMaterials, into: &dynamicImageResources)
                }
            }

            var videoFiles: [SceneTextureLoader.SourceKey: Result<SceneVideoOwnedFile, Error>] = [:]
            for modelPath in requestedModels.union(videoModelPaths).sorted() {
                try cancellationCheck()
                // Puppet resources enter below through mesh + straight atlas, never a quad.
                if models[modelPath]?.puppetPath != nil { continue }
                if dynamicImageResources[modelPath.lowercased()] != nil {
                    loadedCount += 1
                    continue
                }
                let modelIdentity = SceneModelResourceIdentity(modelPath).value
                if imageMaterials.proceduralSolidModelPaths.contains(modelIdentity) { continue }
                let materialState = imageMaterials.renderStates[modelIdentity]
                // Built-in literal and indirect requests require the same recipe.
                // Non-built-in source Programs retain their existing preparation.
                if imageMaterials.builtinModelPaths.contains(modelIdentity),
                   imageMaterials.profiles[modelIdentity] == nil { continue }
                guard let url = resolver.resolvePrimaryTexture(modelPath: modelPath) else {
                    failedCount += 1
                    continue
                }
                let preparedTex = try textureLoader.prepareTexSource(from: url, checkCancellation: cancellationCheck)
                let direct = try textureLoader.prepareDirectImageSource(from: url, checkCancellation: cancellationCheck)
                let container = preparedTex?.container
                if let preparedTex,
                   let declaration = try textureLoader.videoSourceDeclaration(
                    from: preparedTex, checkCancellation: cancellationCheck) {
                    // WebM keeps its existing asynchronous remux owner. This
                    // prepared constructor slice admits completed MP4 files.
                    guard !declaration.isWebM, let container,
                          container.imageWidth > 0, container.imageHeight > 0 else { continue }
                    let prepared = videoFiles[declaration.source] ?? Result {
                        try SceneVideoOwnedFile.snapshotAuthoredMP4(payload: declaration.payload, source: declaration.source,
                            cacheDirectory: cacheDirectory, checkCancellation: cancellationCheck)
                    }
                    videoFiles[declaration.source] = prepared
                    try cancellationCheck()
                    guard case let .success(file) = prepared else {
                        failedCount += 1
                        continue
                    }
                    let sizeWH = [Float(container.imageWidth), Float(container.imageHeight)]
                    dynamicImageResources[modelPath.lowercased()] = .init(modelPath: modelPath,
                        product: .video(source: declaration.source, file: file, sizeWH: sizeWH),
                        naturalSizeWH: sizeWH,
                        lightingProfile: imageMaterials.profiles[modelIdentity],
                        imageMaterialRenderState: materialState?.supportsImageNormalDepth == true ? nil : materialState)
                    loadedCount += 1
                    continue
                }
                guard SceneBaseImageTextureLoad.specializedLoadReason(
                    url: url, container: container, usesPuppet: false
                ) == nil else {
                    failedCount += 1
                    continue
                }
                let outcome = SceneBaseImageTextureLoad.load(
                    from: url, usesPuppet: false, loader: textureLoader,
                    spriteTextureLoader: spriteTextureLoader, device: device,
                    preparedTexSource: preparedTex, preparedDirectImageSource: direct,
                    checkCancellation: cancellationCheck)
                if case let .failed(failure) = outcome { try failure.rethrowResourceReadFailure() }
                switch outcome {
                case let .loaded(loaded):
                    guard loaded.animation == nil, let candidate = loaded.candidate,
                          candidate.texture === loaded.texture else { continue }
                    if materialState?.supportsImageNormalDepth == true,
                       candidate.content != .color(.resolved(.straightAlpha)) { continue }
                    dynamicImageResources[modelPath.lowercased()] = .init(
                        modelPath: modelPath, product: .image(candidate),
                        naturalSizeWH: try (direct.map {
                            try textureLoader.preparedNaturalImageSize(from: $0, checkCancellation: cancellationCheck)
                        } ?? container.map { CGSize(width: $0.imageWidth, height: $0.imageHeight) })
                            .map { [Float($0.width), Float($0.height)] },
                        lightingProfile: imageMaterials.profiles[modelIdentity],
                        imageMaterialRenderState: materialState
                    )
                    loadedCount += 1
                case .failed:
                    failedCount += 1
                }
            }
            try cancellationCheck()
            // Failed GPU publications are evicted before the particle provider retry.
            let mipmapFlush = uploadCommandQueue.flushMipmapBatch()
            let conversionFlush = uploadCommandQueue.flushUncommittedCommandBuffers()
            let failedTextures = mipmapFlush.failedTextures + conversionFlush
            if !failedTextures.isEmpty {
                func isFailed(_ outcome: SceneBaseImageTextureLoad.Outcome?) -> Bool {
                    guard case let .loaded(loaded)? = outcome else { return false }
                    return failedTextures.contains { $0 === loaded.texture }
                }
                var reclaimed = 0
                for (layerID, entry) in entries where isFailed(entry.outcome) {
                    entries[layerID] = .init(input: entry.input, source: entry.source,
                        outcome: nil, naturalSizeWH: entry.naturalSizeWH)
                    reclaimed += 1
                }
                for (modelPath, resource) in dynamicImageResources {
                    guard case let .image(candidate) = resource.product,
                          failedTextures.contains(where: { $0 === candidate.texture }) else { continue }
                    dynamicImageResources.removeValue(forKey: modelPath)
                    reclaimed += 1
                }
                // One failed texture may back several layer/model publications.
                loadedCount -= reclaimed
                failedCount += reclaimed
                textureLoader.evictTextures(containedIn: failedTextures)
            }
            let particleImageProviders = Set(descriptor.layers.filter { $0.contentKind == "particle" }
                .flatMap { $0.authoredDependencies.filter { $0.type == "emitterimage" }.map(\.layerID) })
            for layer in descriptor.layers where layer.isImageRenderable
                && particleImageProviders.contains(layer.id) && !deferredLayerIDs.contains(layer.id) {
                if case .loaded? = entries[layer.id]?.outcome { continue }
                if let source = entries[layer.id]?.source, conditionalProducts[source] != nil { continue }
                try cancellationCheck()
                guard let url = resolver.resolvePrimaryTexture(for: layer),
                      let source = try entries[layer.id]?.source
                        ?? textureLoader.sourceKey(for: url, checkCancellation: cancellationCheck) else { continue }
                let preparedTex = try textureLoader.prepareTexSource(from: url, source: source,
                    checkCancellation: cancellationCheck)
                guard preparedTex?.container?.isVideoMp4 != true else { continue }
                let outcome = SceneBaseImageTextureLoad.load(from: url, usesPuppet: layer.puppetMeshPath != nil,
                    loader: textureLoader, spriteTextureLoader: spriteTextureLoader, device: device,
                    source: source, preparedTexSource: preparedTex, checkCancellation: cancellationCheck)
                try cancellationCheck()
                let previous = entries[layer.id]
                entries[layer.id] = .init(input: url, source: source, outcome: outcome,
                    naturalSizeWH: previous?.naturalSizeWH ?? preparedTex?.container.map {
                        [Float($0.imageWidth), Float($0.imageHeight)] })
                if previous != nil { failedCount -= 1 }
                switch outcome {
                case .loaded: loadedCount += 1
                case .failed: failedCount += 1
                }
            }
            let automaticMipTails = Self.keepPublishedAutomaticTails(automaticPlans,
                entries: entries, deferredLayerIDs: deferredLayerIDs, loader: textureLoader)
            for layer in descriptor.layers where layer.contentKind == "image" {
                try cancellationCheck()
                guard let modelPath = layer.imagePath,
                      dynamicImageResources[modelPath.lowercased()] == nil,
                      let entry = entries[layer.id],
                      case let .loaded(loaded)? = entry.outcome, loaded.animation == nil,
                      let candidate = loaded.candidate, candidate.texture === loaded.texture,
                      let profile = try Self.modelDefaultProfile(layer, model: modelPath,
                        entry: entry, materials: imageMaterials, resolver: resolver, loader: textureLoader) else { continue }
                let pose = puppets.defaultPose(for: layer)
                guard layer.puppetMeshPath == nil || pose != nil else { continue }
                let product: ScenePreparedDynamicImageResource.Product
                if automaticMipTails[entry.source]?.use.layerIDs.contains(layer.id) == true, let naturalSize = entry.naturalSizeWH {
                    guard planning.retainsModelDefaultAliases else { continue }
                    product = .ordinaryAlias(layerID: layer.id, sizeWH: naturalSize)
                } else {
                    product = .image(candidate)
                }
                dynamicImageResources[modelPath.lowercased()] = .init(
                    modelPath: modelPath, product: product,
                    naturalSizeWH: entry.naturalSizeWH,
                    puppetMeshPath: layer.puppetMeshPath, puppetPose: pose,
                    lightingProfile: profile
                )
            }
            let puppetClipping = try preparePuppetClipping(resources: puppets,
                dynamicResources: dynamicImageResources, resolver: resolver,
                textureLoader: textureLoader, device: device,
                cancellationCheck: cancellationCheck)
            // GPU publications no longer need the loader's decoded CPU copies.
            textureLoader.evictDecodedCaches()
            let resources = ScenePreparedBaseImageResources(
                textureLoader: textureLoader,
                puppets: puppets,
                puppetClipping: puppetClipping,
                sceneGeneration: sceneGeneration,
                device: device,
                entries: entries,
                conditionalAtlases: conditionalAtlases.filter { conditionalProducts[$0.key] != nil },
                conditionalProducts: conditionalProducts,
                dynamicImageResources: dynamicImageResources,
                deferredLayerIDs: deferredLayerIDs,
                automaticMipTails: automaticMipTails,
                automaticMipDemand: automaticCover ?? 0,
                watchesScriptMipProjection: planning.retainsModelDefaultAliases && !automaticMipTails.isEmpty,
                automaticMipSourcesByAncestor: planning.retainsModelDefaultAliases
                    ? Self.automaticMipSourcesByAncestor(automaticMipTails, groups: automaticGroups) : [:],
                hasPotentialBaseImageMips: hasPotentialBaseImageMips, loadedCount: loadedCount,
                failedCount: failedCount
            )
            if let automaticCover, let constraints, !particleSources.isEmpty {
                let hasReducedColor = try resources.prepareAutomaticParticleColors(particleSources, cover: automaticCover,
                    preserving: exactSources.union(constraints.exactSources).union(entries.values.map(\.source)),
                    performanceLongEdge: ordinaryColorMipLongEdge, cancellationCheck: cancellationCheck)
                resources.watchesScriptMipProjection = resources.watchesScriptMipProjection || hasReducedColor
            }
            return resources
        }
    }

    func outcome(
        for layerID: Int,
        url: SceneResourceView.FileInput,
        device: MTLDevice
    ) -> SceneBaseImageTextureLoad.Outcome? {
        guard self.device.registryID == device.registryID else { return nil }
        guard let entry = deferredLock.withLock({ entries[layerID] }) else { return nil }
        // Reuse the prepared GPU result without reopening the input on the main thread.
        guard entry.input == url else { return .failed(.resourceReadFailed(SceneResourceView.ReadError.invalidHandle)) }
        if let atlas = conditionalOutcome(for: entry.source) { return .loaded(atlas) }
        return entry.outcome
    }

    func particleLayerImageCompilation(descriptor: SceneRenderDescriptor, destroyedIDs: Set<Int> = [])
        -> SceneParticleLayerImageEmitterCompilation {
        let snapshot = deferredLock.withLock { entries }
        let loaded: [Int: SceneBaseImageTextureLoad.Loaded] = snapshot
            .filter { !destroyedIDs.contains($0.key) }.compactMapValues { entry in
                if let atlas = conditionalOutcome(for: entry.source) { return atlas }
                guard case let .loaded(value)? = entry.outcome else { return nil }
                return value
            }
        return SceneParticleLayerImageEmitterCompiler.compile(descriptor: descriptor,
            texturesByLayerID: loaded.mapValues(\.texture),
            animatedSourceLayerIDs: Set(loaded.compactMap { $0.value.animation == nil ? nil : $0.key }),
            destroyedAuthoredLayerIDs: destroyedIDs)
    }

    /// Lock-protected snapshot for launch consumers that read the property keys
    /// outside the deferred worker.
    var conditionalPropertyKeySnapshot: Set<String> {
        deferredLock.withLock { conditionalPropertyKeys }
    }

    private func conditionalOutcome(for source: SceneTextureLoader.SourceKey) -> SceneBaseImageTextureLoad.Loaded? {
        deferredLock.lock()
        defer { deferredLock.unlock() }
        guard conditionalAtlases[source] != nil else { return nil }
        return conditionalProducts[source]?.loaded
    }

    // Joins the independently prepared launch inputs before any Surface starts.
    func addConditionalAssets(_ assets: [SceneTextureLoader.SourceKey: SceneMaterialAssetTextureCatalog.ConditionalAsset]) {
        deferredLock.lock()
        defer { deferredLock.unlock() }
        for (source, asset) in assets {
            conditionalAtlases[source, default: .init(input: asset.input, conditions: asset.conditions)]
                .assetIdentities.formUnion(asset.identities)
            if conditionalProducts[source] == nil {
                conditionalProducts[source] = .init(selection: asset.selection, loaded: nil)
            }
            conditionalPropertyKeys.formUnion(asset.conditions.bindings.values.map(\.propertyKey))
        }
    }

    func conditionalSelections(
        values: [String: SceneUserPropertyValue], changedKeys: Set<String>
    ) -> ConditionalSelections {
        deferredLock.lock()
        defer { deferredLock.unlock() }
        guard !conditionalPropertyKeys.isDisjoint(with: changedKeys) else { return [:] }
        return conditionalAtlases.reduce(into: [:]) { result, entry in
            let (source, atlas) = entry
            guard atlas.conditions.bindings.values.contains(where: { changedKeys.contains($0.propertyKey) }) else { return }
            let selection = atlas.conditions.selection { $0.matches(values) }
            if selection != conditionalProducts[source]?.selection { result[source] = selection }
        }
    }

    func requestConditionalAtlases(_ selections: ConditionalSelections, generation: UInt64) {
        deferredLock.lock()
        defer { deferredLock.unlock() }
        conditionalRequest = nil
        guard !selections.isEmpty, !cancelled else { return }
        conditionalRequest = .init(generation: generation, selections: selections)
        scheduleDeferredWorkerLocked()
    }

    func conditionalStatus(generation: UInt64) -> SceneDeferredBaseImageStatus {
        deferredLock.lock()
        defer { deferredLock.unlock() }
        guard let request = conditionalRequest, request.generation == generation else { return .notDeferred }
        switch request.result {
        case .success?: return .ready
        case .failure?: return .failed("conditional-atlas")
        case nil: return .loading
        }
    }

    @discardableResult
    func finishConditionalAtlases(
        generation: UInt64, commit: Bool
    ) -> ConditionalUpdates {
        deferredLock.lock()
        defer { deferredLock.unlock() }
        guard let request = conditionalRequest, request.generation == generation else { return .init() }
        conditionalRequest = nil
        guard commit, case let .success(prepared)? = request.result else { return .init() }
        var updates = ConditionalUpdates(assets: prepared.assets)
        for (source, product) in prepared.products {
            conditionalProducts[source] = product
            for layerID in conditionalAtlases[source]!.layerIDs { updates.baseImages[layerID] = product.loaded }
        }
        return updates
    }

    private func prepareRequestedConditionalAtlases(_ request: ConditionalRequest) {
        let checkCancellation = {
            self.deferredLock.lock()
            let valid = !self.cancelled && self.conditionalRequest?.generation == request.generation
            self.deferredLock.unlock()
            if !valid { throw CancellationError() }
        }
        let result = Result { try loadConditionalTransaction(request, checkCancellation: checkCancellation) }
        deferredLock.lock()
        if conditionalRequest?.generation == request.generation { conditionalRequest?.result = result }
        deferredLock.unlock()
    }

    private func loadConditionalTransaction(
        _ request: ConditionalRequest, checkCancellation: () throws -> Void
    ) throws -> PreparedConditionalTransaction {
        try withoutActuallyEscaping(checkCancellation) { checkCancellation in
            let loader = deferredTextureLoader
            var transaction = PreparedConditionalTransaction()
            for (source, selection) in request.selections {
                let atlas = deferredLock.withLock { conditionalAtlases[source] }!
                defer { loader.evictDecodedCaches() }
                guard let prepared = try loader.prepareTexSource(
                    from: atlas.input, source: source, checkCancellation: checkCancellation)
                else { throw ConditionalAtlasPreparationError.unavailable }
                var loaded: SceneBaseImageTextureLoad.Loaded?
                var candidates: [SceneTextureLoadPurpose: SceneTextureCandidate] = [:]
                if !atlas.layerIDs.isEmpty {
                    loaded = try Self.prepareConditionalAtlas(prepared, selection: selection, loader: loader,
                        device: device, checkCancellation: checkCancellation)
                    guard let loaded else { throw ConditionalAtlasPreparationError.unavailable }
                    candidates[.straightAlbedo] = loaded.candidate
                }
                for identity in atlas.assetIdentities {
                    let candidate: SceneTextureCandidate
                    if let existing = candidates[identity.purpose] {
                        candidate = existing
                    } else {
                        let outcome = try loader.loadCandidate(from: prepared, purpose: identity.purpose,
                            device: device, conditionalVariantIDs: selection, checkCancellation: checkCancellation)
                        guard case let .loaded(newCandidate) = outcome else {
                            throw ConditionalAtlasPreparationError.unavailable
                        }
                        candidate = newCandidate
                        candidates[identity.purpose] = newCandidate
                    }
                    let publication = SceneTextureProviderPublication(requestIdentity: .asset(identity),
                        candidate: candidate, contentGeneration: request.generation + 1)
                    guard publication.isComplete else { throw ConditionalAtlasPreparationError.unavailable }
                    transaction.assets[identity] = .ready(publication)
                }
                transaction.products[source] = .init(selection: selection, loaded: loaded)
            }
            return transaction
        }
    }

    nonisolated private enum ConditionalAtlasPreparationError: Error { case unavailable }

    @discardableResult
    func requestDeferredBaseImage(
        layerID: Int,
        requestGeneration: UInt64
    ) -> SceneDeferredBaseImageStatus {
        deferredLock.lock()
        guard !cancelled else {
            deferredLock.unlock()
            return .failed("cancelled")
        }
        guard let status = deferredStates[layerID] else {
            deferredLock.unlock()
            return .notDeferred
        }
        switch status {
        case .notDeferred, .ready, .failed, .loading:
            break
        case .pending:
            let supersededLayerIDs = requestedGenerations.compactMap {
                layerID, generation in
                generation < requestGeneration ? layerID : nil
            }
            for requestedLayerID in supersededLayerIDs {
                requestedGenerations.removeValue(forKey: requestedLayerID)
            }
            requestedGenerations[layerID] = requestGeneration
            preferredLayerID = layerID
            scheduleDeferredWorkerLocked()
        }
        deferredLock.unlock()
        return status
    }

    func deferredStatus(for layerID: Int) -> SceneDeferredBaseImageStatus {
        deferredLock.lock()
        let status = deferredStates[layerID] ?? .notDeferred
        deferredLock.unlock()
        return status
    }

    func cancelDeferredPreparation() {
        deferredLock.lock()
        cancelDeferredPreparationLocked()
        deferredLock.unlock()
    }

    /// Stops admission and joins actual reads/decode/upload on the original queue.
    func cancelAndDrainDeferredPreparation(completion: @escaping @Sendable () -> Void) {
        deferredLock.lock()
        cancelDeferredPreparationLocked()
        deferredQueue.async { [self] in
            withExtendedLifetime(self) { completion() }
        }
        deferredLock.unlock()
    }

    private func cancelDeferredPreparationLocked() {
        cancelled = true
        conditionalRequest = nil
        requestedGenerations.removeAll(keepingCapacity: false)
        preferredLayerID = nil
    }

    private func scheduleDeferredWorkerLocked() {
        guard !workerScheduled else { return }
        workerScheduled = true
        deferredQueue.async { [weak self] in self?.runDeferredWorker() }
    }

    private func runDeferredWorker() {
        while true {
            deferredLock.lock()
            if let conditionalRequest, !conditionalRequest.selections.isEmpty {
                self.conditionalRequest?.selections.removeAll()
                deferredLock.unlock()
                prepareRequestedConditionalAtlases(conditionalRequest)
                continue
            }
            guard !cancelled,
                  let layerID = nextRequestedLayerIDLocked(), let entry = entries[layerID] else {
                workerScheduled = false
                deferredLock.unlock()
                return
            }
            let generation = requestedGenerations[layerID] ?? 0
            let automaticSource = automaticMipTails[entry.source].flatMap { tail in
                tail.use.layerIDs.contains(layerID) ? tail.use : nil
            }
            var cover = automaticMipDemand
            let warm = automaticSource.flatMap { Self.publishedAutomaticMip($0, entries: entries, cover: cover) }
            deferredStates[layerID] = .loading
            deferredLock.unlock()

            func load(at cover: Double) -> SceneBaseImageTextureLoad.Outcome {
                let minimum = automaticSource?.minimumExtent(for: cover)
                let selection = minimum.map(SceneOrdinaryImageMipSelection.minimumExtent) ?? entry.deferredMip?.selection
                defer { deferredTextureLoader.evictDecodedCaches() }
                return SceneBaseImageTextureLoad.load(
                    from: entry.input, usesPuppet: false, loader: deferredTextureLoader,
                    spriteTextureLoader: deferredSpriteTextureLoader, device: device, source: entry.source,
                    mipSelection: selection, originalMipReason: entry.deferredMip?.reason,
                    checkCancellation: checkDeferredCancellation)
            }
            var outcome: SceneBaseImageTextureLoad.Outcome
            if let warm {
                do {
                    let current = try deferredTextureLoader.sourceKey(for: entry.input, checkCancellation: checkDeferredCancellation)
                    guard current == entry.source else { throw SceneResourceView.ReadError.sourceChanged }
                    outcome = .loaded(warm)
                } catch { outcome = .failed(.resourceReadFailed(error)) }
            } else { outcome = load(at: cover) }

            deferredLock.lock()
            var failedCover: Double?
            while !cancelled, cover < automaticMipDemand, let automaticSource,
                  case let .loaded(loaded) = outcome, let candidate = loaded.candidate, candidate.authoredBaseMip > 0,
                  automaticSource.maximumCoverScale(forMappedSize: candidate.mappedSize) < automaticMipDemand {
                cover = automaticMipDemand
                deferredLock.unlock()
                let replacement = load(at: cover)
                deferredLock.lock()
                guard case let .loaded(upgraded) = replacement else { failedCover = cover; break }
                if loaded.texture !== upgraded.texture, loaded.texture !== warm?.texture {
                    deferredTextureLoader.evictTextures(containedIn: [loaded.texture])
                }
                outcome = replacement
            }
            guard !cancelled else {
                workerScheduled = false
                deferredLock.unlock()
                return
            }
            switch outcome {
            case let .loaded(loaded):
                entries[layerID]?.outcome = outcome
                deferredStates[layerID] = .ready
                if var tail = automaticMipTails[entry.source], tail.use.layerIDs.contains(layerID) {
                    if let candidate = loaded.candidate, candidate.authoredBaseMip > 0 {
                        let coverage = tail.use.maximumCoverScale(forMappedSize: candidate.mappedSize)
                        tail.promotionThreshold = max(failedCover ?? 0, min(tail.promotionThreshold ?? coverage, coverage))
                        automaticMipTails[entry.source] = tail
                        if loaded.texture !== warm?.texture { deferredTextureLoader.evictTextures(containedIn: [loaded.texture]) }
                    } else if tail.promotionThreshold == nil {
                        automaticMipTails.removeValue(forKey: entry.source)
                    }
                }
            case let .failed(failure):
                deferredStates[layerID] = .failed(Self.failureCode(failure))
            }
            requestedGenerations.removeValue(forKey: layerID)
            if preferredLayerID == layerID {
                preferredLayerID = nil
            }
            let status = deferredStates[layerID]!
            deferredLock.unlock()
#if DEBUG
            if SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
                let statusName = if case let .failed(code) = status {
                    "failed:\(code)"
                } else if status == .notDeferred {
                    "not-deferred"
                } else {
                    String(describing: status)
                }
                NSLog(
                    "MWX deferred base image: schema=deferred-base-image-v2 sceneGeneration=%llu requestGeneration=%llu layer=%d status=%@",
                    sceneGeneration,
                    generation,
                    layerID,
                    statusName
                )
            }
#endif
        }
    }

    func checkDeferredCancellation() throws {
        deferredLock.lock()
        let stopped = cancelled
        deferredLock.unlock()
        if stopped { throw CancellationError() }
    }

    private func nextRequestedLayerIDLocked() -> Int? {
        if let preferredLayerID,
           requestedGenerations[preferredLayerID] != nil,
           case .pending? = deferredStates[preferredLayerID] {
            return preferredLayerID
        }
        return requestedGenerations
            .filter { layerID, _ in
                if case .pending? = deferredStates[layerID] { return true }
                return false
            }
            .max { lhs, rhs in
                lhs.value == rhs.value
                    ? lhs.key > rhs.key
                    : lhs.value < rhs.value
            }?.key
    }

    private nonisolated static func failureCode(
        _ failure: SceneTextureLoadOutcome
    ) -> String {
        switch failure {
        case .loaded: "invalid-loaded-failure"
        case .unsupportedFormat: "unsupported-format"
        case .unsupportedTexFormat: "unsupported-tex-format"
        case .texNoEmbeddedImage: "tex-no-embedded-image"
        case .texContainsVideoPayload: "tex-video-payload"
        case .decodeFailed: "decode-failed"
        case .resourceReadFailed: "resource-read-failed"
        case .textureAllocationFailed: "texture-allocation-failed"
        }
    }

    deinit {
        cancelDeferredPreparation()
    }

    var reportLine: String {
        "prepared static base resources: entries=\(deferredLock.withLock { entries.values.filter { $0.outcome != nil }.count })"
            + " dynamicImages=\(dynamicImageResources.count)"
            + " deferred=\(deferredLayerIDs.count)"
            + " loaded=\(loadedCount) failed=\(failedCount)"
            + " device=\(device.registryID)"
    }
}

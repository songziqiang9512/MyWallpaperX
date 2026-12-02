import CoreGraphics
import Foundation
import Metal

/// Candidate-only observation of the ordinary layer-video resource. Consumer
/// selection and visibility remain with the existing renderer/resolver.
enum SceneOrdinaryVideoFrameReadiness: Equatable {
    case ready
    case pending
    case unavailable
}

struct SceneBaseImageTextureSnapshot {
    let textures: [Int: MTLTexture]
    let geometryProducts: [Int: SceneGeometryProduct]
    let explicitLayerSources: [Int: SceneTextureProviderPublication]
    let spriteFrames: [Int: SceneBaseImageTextureSample]
    private let layerSourcePublications: [Int: SceneLayerSourcePublication]
    private let candidates: [Int: SceneTextureCandidate]
    private let pendingLayerSourceIDs: Set<Int>
    let initialVideoReadiness: [Int: SceneOrdinaryVideoFrameReadiness]?

    init(
        textures: [Int: MTLTexture],
        geometryProducts: [Int: SceneGeometryProduct] = [:],
        explicitLayerSources: [Int: SceneTextureProviderPublication] = [:],
        layerSourcePublications: [Int: SceneLayerSourcePublication] = [:],
        candidates: [Int: SceneTextureCandidate],
        spriteFrames: [Int: SceneBaseImageTextureSample] = [:],
        pendingLayerSourceIDs: Set<Int> = [],
        initialVideoReadiness: [Int: SceneOrdinaryVideoFrameReadiness]? = nil
    ) {
        var validatedTextures = textures
        var validatedExplicitLayerSources: [Int: SceneTextureProviderPublication] = [:]
        var validatedLayerSources: [Int: SceneLayerSourcePublication] = [:]
        let atomicLayerIDs = Set(layerSourcePublications.keys)
        for (layerID, publication) in explicitLayerSources
            where !atomicLayerIDs.contains(layerID)
        {
            guard let texture = textures[layerID],
                  texture === publication.texture,
                  publication.requestIdentity == .layerSource(layerID),
                  SceneLayerSourcePublication.supportsDirectTextureLane(
                      layerID: layerID,
                      publication: publication
                  )
            else {
                validatedTextures[layerID] = nil
                continue
            }
            // Existing direct-video publications intentionally carry
            // unresolved color metadata. Preserve their texture lane; typed
            // registry/material lookup remains incomplete for that metadata.
            validatedExplicitLayerSources[layerID] = publication
        }
        for (layerID, layerSource) in layerSourcePublications {
            guard let texture = textures[layerID],
                  layerSource.isComplete(layerID: layerID, matching: texture)
            else {
                validatedTextures[layerID] = nil
                validatedExplicitLayerSources[layerID] = nil
                continue
            }
            validatedLayerSources[layerID] = layerSource
            validatedExplicitLayerSources[layerID] = layerSource.publication
        }
        self.textures = validatedTextures
        self.geometryProducts = geometryProducts
        self.explicitLayerSources = validatedExplicitLayerSources
        self.layerSourcePublications = validatedLayerSources
        var validatedCandidates = candidates.filter { layerID, candidate in
            validatedTextures[layerID] === candidate.texture
        }
        for (layerID, layerSource) in validatedLayerSources {
            validatedCandidates[layerID] = layerSource.publication.candidate
        }
        self.candidates = validatedCandidates
        self.spriteFrames = spriteFrames
        self.pendingLayerSourceIDs = pendingLayerSourceIDs.subtracting(
            validatedLayerSources.keys
        )
        self.initialVideoReadiness = initialVideoReadiness.map { observations in
            observations.reduce(into: [:]) { result, entry in
                result[entry.key] = entry.value == .ready && validatedTextures[entry.key] == nil
                    ? .pending : entry.value
            }
        }
    }

    func replacingLayerSources(
        _ sources: [Int: SceneLayerSourcePublication]
    ) -> Self {
        guard !sources.isEmpty else { return self }
        var replacedTextures = textures
        var replacedPublications = layerSourcePublications
        for (layerID, source) in sources {
            replacedTextures[layerID] = source.texture
            replacedPublications[layerID] = source
        }
        return .init(textures: replacedTextures,
            geometryProducts: geometryProducts.filter { sources[$0.key] == nil },
            explicitLayerSources: explicitLayerSources,
            layerSourcePublications: replacedPublications, candidates: candidates,
            spriteFrames: spriteFrames.filter { sources[$0.key] == nil },
            pendingLayerSourceIDs: pendingLayerSourceIDs,
            initialVideoReadiness: initialVideoReadiness)
    }

    subscript(layerID: Int) -> MTLTexture? {
        textures[layerID]
    }

    func candidate(
        for layerID: Int,
        matching texture: MTLTexture
    ) -> SceneTextureCandidate? {
        guard let candidate = candidates[layerID],
              candidate.texture === texture
        else {
            return nil
        }
        return candidate
    }

    func explicitLayerSourcePublication(
        for layerID: Int,
        matching texture: MTLTexture
    ) -> SceneTextureProviderPublication? {
        guard let publication = explicitLayerSources[layerID],
              publication.texture === texture,
              publication.requestIdentity == .layerSource(layerID),
              publication.isComplete
        else {
            return nil
        }
        return publication
    }

    func layerSourceRenderSize(for layerID: Int) -> [Float]? {
        guard let texture = textures[layerID],
              let layerSource = layerSourcePublications[layerID],
              layerSource.isComplete(layerID: layerID, matching: texture)
        else {
            return nil
        }
        return layerSource.renderSizeWH
    }

    func layerSourceTextPlacement(for layerID: Int) -> (centerOffsetY: Float, rasterOffsetY: Float)? {
        guard let texture = textures[layerID],
              let source = layerSourcePublications[layerID],
              source.isComplete(layerID: layerID, matching: texture) else { return nil }
        return source.textPlacement
    }

    func layerSourceEffectRenderSize(for layerID: Int) -> [Float]? {
        guard let texture = textures[layerID],
              let layerSource = layerSourcePublications[layerID],
              layerSource.isComplete(layerID: layerID, matching: texture) else {
            return nil
        }
        return layerSource.effectRenderSizeWH ?? layerSource.renderSizeWH
    }

    func isLayerSourcePending(_ layerID: Int) -> Bool {
        pendingLayerSourceIDs.contains(layerID)
    }

    func geometryProduct(
        for layerID: Int,
        matching texture: MTLTexture
    ) -> SceneGeometryProduct? {
        guard let product = geometryProducts[layerID],
              product.matchesInstalledSource(
                  layerID: layerID,
                  texture: texture
              ) else { return nil }
        return product
    }
}

struct SceneBaseImageTextureStore {
    private(set) var textures: [Int: MTLTexture] = [:]
    private(set) var geometryProducts: [Int: SceneGeometryProduct] = [:]
    private(set) var candidates: [Int: SceneTextureCandidate] = [:]
    private(set) var publications: [Int: SceneTextureProviderPublication] = [:]
    private(set) var unavailableOrdinaryVideoLayerIDs: Set<Int> = []
    private var contentGeneration: UInt64 = 0

    subscript(layerID: Int) -> MTLTexture? {
        get { textures[layerID] }
        set {
            textures[layerID] = newValue
            candidates[layerID] = nil
            publications[layerID] = nil
            geometryProducts[layerID] = nil
            unavailableOrdinaryVideoLayerIDs.remove(layerID)
        }
    }

    mutating func set(
        _ texture: MTLTexture,
        candidate: SceneTextureCandidate?,
        layerID: Int
    ) {
        unavailableOrdinaryVideoLayerIDs.remove(layerID)
        textures[layerID] = texture
        let matchingCandidate = candidate.flatMap {
            $0.texture === texture ? $0 : nil
        }
        candidates[layerID] = matchingCandidate
        contentGeneration &+= 1
        publications[layerID] = matchingCandidate.flatMap {
            Self.publication(
                for: $0,
                layerID: layerID,
                contentGeneration: contentGeneration
            )
        }
        geometryProducts[layerID] = nil
    }

    /// Called only by the original load boundary after a declared video's
    /// Source construction actually failed, never from a missing frame.
    mutating func markOrdinaryVideoUnavailable(layerID: Int) {
        unavailableOrdinaryVideoLayerIDs.insert(layerID)
    }

    /// Installs the atlas and geometry atomically. The candidate retains only
    /// the atlas sampling contract used by source capture. The atlas is not a
    /// completed layer-source publication because only a mesh draw composes it.
    mutating func setPuppetGeometry(
        _ product: SceneGeometryProduct,
        samplingAtlas: MTLTexture,
        samplingCandidate: SceneTextureCandidate?,
        layerID: Int
    ) {
        unavailableOrdinaryVideoLayerIDs.remove(layerID)
        contentGeneration &+= 1
        textures[layerID] = samplingAtlas
        geometryProducts[layerID] = product.installing(
            resourceGeneration: contentGeneration,
            samplingTexture: samplingAtlas
        )
        candidates[layerID] = samplingCandidate.flatMap {
            $0.texture === samplingAtlas ? $0 : nil
        }
        publications[layerID] = nil
    }

    func snapshot(
        textures: [Int: MTLTexture],
        explicitLayerSources: [Int: SceneTextureProviderPublication] = [:],
        layerSourcePublications: [Int: SceneLayerSourcePublication] = [:],
        spriteFrames: [Int: SceneBaseImageTextureSample] = [:],
        pendingLayerSourceIDs: Set<Int> = [],
        initialVideoReadiness: [Int: SceneOrdinaryVideoFrameReadiness]? = nil
    ) -> SceneBaseImageTextureSnapshot {
        var combinedPublications = publications.filter { layerID, publication in
            textures[layerID] === publication.texture
        }
        combinedPublications.merge(explicitLayerSources) { _, replacement in
            replacement
        }
        var combinedLayerSources: [Int: SceneLayerSourcePublication] = [:]
        combinedLayerSources.merge(layerSourcePublications) { _, replacement in
            replacement
        }
        return SceneBaseImageTextureSnapshot(
            textures: textures,
            geometryProducts: geometryProducts.filter { textures[$0.key] != nil },
            explicitLayerSources: combinedPublications,
            layerSourcePublications: combinedLayerSources,
            candidates: candidates,
            spriteFrames: spriteFrames,
            pendingLayerSourceIDs: pendingLayerSourceIDs,
            initialVideoReadiness: initialVideoReadiness
        )
    }

    private static func publication(
        for candidate: SceneTextureCandidate,
        layerID: Int,
        contentGeneration: UInt64
    ) -> SceneTextureProviderPublication? {
        return SceneTextureProviderPublication(
            requestIdentity: .layerSource(layerID),
            candidate: candidate,
            contentGeneration: contentGeneration
        )
    }
}

enum SceneBaseImageTextureLoad {
    struct ReportLayerIdentity {
        let id: Int
        let name: String
    }

    enum Outcome {
        case loaded(Loaded)
        case failed(SceneTextureLoadOutcome)
    }

    nonisolated struct Loaded {
        let texture: MTLTexture
        let candidate: SceneTextureCandidate?
        let animation: SceneSpriteAnimation?
        /// TEX sampler metadata remains available when specialized loading
        /// cannot publish a normal candidate (animated/sprite/puppet routes).
        let baseTextureSampling: SceneTextureSampling?
        let message: String
    }

    static func failureReportLine(
        _ failure: SceneTextureLoadOutcome,
        layer: ReportLayerIdentity,
        url: SceneResourceView.FileInput,
        placementSummary: String
    ) -> String {
        let detail: String
        switch failure {
        case let .unsupportedFormat(ext):
            detail = "unsupported \(ext) (\(url.lastPathComponent))"
        case let .unsupportedTexFormat(code):
            detail = "unsupported .tex format \(code) (\(url.lastPathComponent))"
        case .texNoEmbeddedImage:
            detail = ".tex has no embedded JPEG/PNG (likely DXT)"
                + " — \(url.lastPathComponent)"
        case .texContainsVideoPayload:
            detail = ".tex is mp4 payload (animated/video)"
                + " — \(url.lastPathComponent)"
        case let .decodeFailed(message):
            detail = "decode failed (\(message))"
        case let .resourceReadFailed(error):
            detail = "resource read failed (\(error))"
        case let .textureAllocationFailed(width, height):
            detail = "texture allocation failed at \(width)×\(height)"
        case .loaded:
            detail = "internal candidate route mismatch"
        }
        return "layer \(layer.id) \"\(layer.name)\":"
            + " \(detail); \(placementSummary)"
    }

    static func load(
        from url: SceneResourceView.FileInput,
        usesPuppet: Bool,
        loader: SceneTextureLoader,
        spriteTextureLoader: SceneMultiImageSpriteTextureLoader,
        device: MTLDevice,
        source expectedSource: SceneTextureLoader.SourceKey? = nil,
        preparedTexSource: SceneTextureLoader.PreparedTexSource? = nil,
        preparedDirectImageSource: SceneTextureLoader.PreparedDirectImageSource? = nil,
        mipSelection: SceneOrdinaryImageMipSelection? = nil,
        originalMipReason: SceneTextureUse.Reason? = nil,
        checkCancellation: (() throws -> Void)? = nil
    ) -> Outcome {
        do {
            try checkCancellation?()
            if let preparedDirectImageSource, preparedDirectImageSource.input != url {
                throw SceneResourceView.ReadError.invalidHandle
            }
            if let preparedTexSource, preparedTexSource.input != url {
                throw SceneResourceView.ReadError.invalidHandle
            }
            let colorMipPreparation: SceneTexContainerReader.ColorMipPreparation
            if !usesPuppet, let mipSelection {
                let rgbaLongEdge: Int?
                if case let .maximumLongEdge(limit) = mipSelection { rgbaLongEdge = limit } else { rgbaLongEdge = nil }
                colorMipPreparation = .init(nativeBC: device.supportsBCTextureCompression, rgbaLongEdge: rgbaLongEdge)
            } else { colorMipPreparation = .full }
            let preparedTexSource = try preparedTexSource ?? loader.prepareTexSource(
                from: url, source: expectedSource, colorMipPreparation: colorMipPreparation,
                checkCancellation: checkCancellation)
            if url.pathExtension.lowercased() == "tex", preparedTexSource == nil {
                return .failed(.decodeFailed("TEX source unavailable: \(url.lastPathComponent)"))
            }
            let preparedDirectImageSource = try preparedDirectImageSource ?? (
                url.pathExtension.lowercased() == "tex" ? nil : loader.prepareDirectImageSource(
                    from: url, source: expectedSource, checkCancellation: checkCancellation))
            let source = preparedTexSource?.source ?? preparedDirectImageSource?.source
            if let expectedSource, let source, expectedSource != source {
                throw SceneResourceView.ReadError.sourceChanged
            }
            let container = preparedTexSource?.container
            // A static puppet atlas is a sampling resource, not a completed layer
            // publication. Its existing samplingCandidate carries the same typed
            // color and padded UV contract as an ordinary base image.
            let directFormat = container?.rawMetalPixelFormat ?? container?.metalPixelFormat
            let supportsCandidateFormat = directFormat.map {
                SceneBaseImageTextureCandidateResolver.supportsColorSampling(pixelFormat: $0)
            } ?? true
            let staticSingleImage = container?.imageCount == 1
                && container?.isAnimated == false
                && container?.spriteFrames.isEmpty == true
            if !supportsCandidateFormat, staticSingleImage {
                // Retain the existing specialized producer and its strict
                // Candidate geometry/sampler validation before dropping metadata.
                return try loadOrdinaryCandidate(
                    from: url, loader: loader, device: device,
                    purpose: .premultipliedColor, preparedTexSource: preparedTexSource,
                    preparedDirectImageSource: preparedDirectImageSource, checkCancellation: checkCancellation
                )
            }
            if usesPuppet, supportsCandidateFormat,
               (url.pathExtension.lowercased() != "tex"
                || staticSingleImage) {
                return try loadOrdinaryCandidate(
                    from: url,
                    loader: loader,
                    device: device, preparedTexSource: preparedTexSource,
                    preparedDirectImageSource: preparedDirectImageSource, checkCancellation: checkCancellation
                )
            }
            if preparedTexSource?.resource.indexedColor == nil, let specializedLoadReason = specializedLoadReason(
                url: url,
                container: container,
                usesPuppet: usesPuppet
            ) {
                return try specializedLoad(
                    from: url,
                    source: source,
                    container: container,
                    preparedTexSource: preparedTexSource,
                    reason: specializedLoadReason,
                    loader: loader,
                    spriteTextureLoader: spriteTextureLoader,
                    device: device, checkCancellation: checkCancellation
                )
            }
            return try loadOrdinaryCandidate(
                from: url,
                loader: loader,
                device: device, preparedTexSource: preparedTexSource,
                preparedDirectImageSource: preparedDirectImageSource,
                mipSelection: mipSelection, originalMipReason: originalMipReason, checkCancellation: checkCancellation
            )
        } catch { return .failed(.resourceReadFailed(error)) }
    }

    static func specializedLoadReason(
        url: SceneResourceView.FileInput,
        container: SceneTexContainer?,
        usesPuppet: Bool
    ) -> String? {
        if usesPuppet {
            return "puppet atlas"
        }
        guard url.pathExtension.lowercased() == "tex" else {
            return nil
        }
        guard let container else {
            return "unparsed TEX metadata"
        }
        if container.imageCount != 1 {
            return "multi-image TEX"
        }
        if container.isAnimated {
            return "animated TEX"
        }
        if !container.spriteFrames.isEmpty {
            return "sprite TEX"
        }
        return nil
    }

    private static func specializedLoad(
        from url: SceneResourceView.FileInput,
        source: SceneTextureLoader.SourceKey?,
        container: SceneTexContainer?,
        preparedTexSource: SceneTextureLoader.PreparedTexSource?,
        reason: String,
        loader: SceneTextureLoader,
        spriteTextureLoader: SceneMultiImageSpriteTextureLoader,
        device: MTLDevice,
        checkCancellation: (() throws -> Void)?
    ) throws -> Outcome {
        var crossImageFallbackMessage = ""
        if reason == "multi-image TEX",
           let source, let container, container.imageCount > 1
        {
            switch try spriteTextureLoader.playback(
                source: source,
                container: container,
                device: device,
                checkCancellation: checkCancellation
            ) {
            case let .loaded(playback):
                guard let animation = SceneSpriteAnimation(
                    frames: container.spriteFrames,
                    texturePlayback: playback
                ) else {
                    break
                }
                return .loaded(Loaded(
                    texture: playback.texture,
                    candidate: nil,
                    animation: animation,
                    baseTextureSampling: SceneTextureSampling(texFlags: container.flags),
                    message: "; base color cross-image sprite playback"
                ))
            case let .unsupported(detail):
                crossImageFallbackMessage =
                    "; cross-image sprite playback unavailable (\(detail))"
            }
        }
        guard let source else {
            return .failed(.decodeFailed(
                "file metadata unavailable: \(url.lastPathComponent)"
            ))
        }
        switch try loader.load(
            from: url,
            source: source,
            purpose: .premultipliedColor,
            device: device, preparedTexSource: preparedTexSource, checkCancellation: checkCancellation
        ) {
        case let .loaded(texture):
            return .loaded(Loaded(
                texture: texture,
                candidate: nil,
                animation: container.flatMap {
                    SceneSpriteAnimation(frames: $0.spriteFrames)
                },
                baseTextureSampling: container.map {
                    SceneTextureSampling(texFlags: $0.flags)
                },
                message: "; base color specialized authored load (\(reason))"
                    + crossImageFallbackMessage
            ))
        case let failure:
            return .failed(failure)
        }
    }
}

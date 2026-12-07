import Metal
import simd

/// One fail-closed source-stage plan for an image whose authored effect chain
/// has no runtime owner. The plan proves only that the exact layer source can
/// enter the final layer composite; it does not claim or publish effect output.
nonisolated struct SceneLayerSourcePassthroughPlan {
    nonisolated enum RejectionReason: String, Error {
        case routeUnavailable = "route-unavailable"
        case publicationUnavailable = "publication-unavailable"
        case imageSourceRequired = "image-source-required"
        case displayAuthorityUnavailable = "display-authority-unavailable"
        case visibleEffectUnavailable = "visible-effect-unavailable"
        case frameTargetPresent = "frame-target-present"
        case sourceCopyRequired = "source-copy-required"
        case finalAlphaPresent = "final-alpha-present"
        case dependencyPresent = "dependency-present"
        case sourceCoverageUnproven = "source-coverage-unproven"
        case layerBlendUnsupported = "layer-blend-unsupported"
        case textureFrameNonidentity = "texture-frame-nonidentity"
        case publicationRequestMismatch = "publication-request-mismatch"
        case publicationTextureMismatch = "publication-texture-mismatch"
        case publicationGenerationInvalid = "publication-generation-invalid"
        case publicationIncomplete = "publication-incomplete"
        case publicationPurposeInvalid = "publication-purpose-invalid"
        case publicationContentInvalid = "publication-content-invalid"
        case publicationSampleInvalid = "publication-sample-invalid"
        case staticSourceAtomInvalid = "static-source-atom-invalid"
        case currentMediaAtomInvalid = "current-media-atom-invalid"
        case sourceIdentityUnsupported = "source-identity-unsupported"
        case staticSourceGraphRolePresent = "static-source-graph-role-present"
        case projectedGeometryInvalid = "projected-geometry-invalid"
    }

    nonisolated enum SourceKind: Equatable {
        case staticResource
        case currentMedia
    }

    nonisolated struct SourceAtom {
        let kind: SourceKind
        let requestIdentity: SceneFrameTextureIdentity
        let resourceIdentity: SceneTextureResourceIdentity
        let resourceGeneration: SceneTextureResourceGeneration
        let contentGeneration: UInt64
        let purpose: SceneTextureLoadPurpose
        let content: SceneTextureContent
        let physicalSize: CGSize
        let mappedSize: CGSize
        let texture: MTLTexture
        let uvTransform: SceneTextureUVTransform
        let sampling: SceneTextureSampling
        let authoredFormat: SceneShaderTextureFormat?
    }

    nonisolated struct ProjectedClippedQuad {
        /// Perimeter order in Metal NDC: bottom-left, bottom-right,
        /// top-right, top-left.
        let ndcVertices: [SIMD2<Float>]
        /// The same quad after clipping to the canonical NDC viewport.
        let clippedNDCVertices: [SIMD2<Float>]
        let clippedArea: Float

        func cutsPixelCoverage(width: Int, height: Int) -> Bool {
            guard clippedArea < 4, let last = clippedNDCVertices.last else { return false }
            let scale = SIMD2(Double(width), Double(height)) * 0.5
            // Treat rounding in the existing Float clip as subpixel noise.
            let tolerance = 1.0 / 16.0
            var previous = (SIMD2(Double(last.x), Double(last.y)) + 1) * scale
            for vertex in clippedNDCVertices {
                let next = (SIMD2(Double(vertex.x), Double(vertex.y)) + 1) * scale
                let variesX = abs(next.x - previous.x) > tolerance
                let variesY = abs(next.y - previous.y) > tolerance
                if variesX && variesY
                    || variesX && abs(next.y - next.y.rounded()) > tolerance
                    || variesY && abs(next.x - next.x.rounded()) > tolerance { return true }
                previous = next
            }
            return false
        }

        /// Float clipping intersections can lose extrema through cancellation
        /// for large finite coordinates, so they must not narrow this footprint.
        func pixelRegion(width: Int, height: Int) -> MTLRegion? {
            guard let first = ndcVertices.first else { return nil }
            let minimum = ndcVertices.reduce(first, simd_min)
            let maximum = ndcVertices.reduce(first, simd_max)
            return Self.pixelRegion(
                minimum: SIMD2(Double(minimum.x), Double(minimum.y)),
                maximum: SIMD2(Double(maximum.x), Double(maximum.y)), width: width, height: height)
        }

        /// Metal's viewport is Y-down; round outward and retain a boundary pixel.
        static func pixelRegion(
            minimum: SIMD2<Double>, maximum: SIMD2<Double>, width: Int, height: Int
        ) -> MTLRegion? {
            guard width > 0, height > 0 else { return nil }
            let halfWidth = Double(width) * 0.5
            let halfHeight = Double(height) * 0.5
            let left = Int(max(0, min(Double(width), floor((minimum.x + 1) * halfWidth) - 1)))
            let right = Int(max(0, min(Double(width), ceil((maximum.x + 1) * halfWidth) + 1)))
            let top = Int(max(0, min(Double(height), floor((1 - maximum.y) * halfHeight) - 1)))
            let bottom = Int(max(0, min(Double(height), ceil((1 - minimum.y) * halfHeight) + 1)))
            guard right > left, bottom > top else { return nil }
            return MTLRegionMake2D(left, top, right - left, bottom - top)
        }
    }

    let layerID: Int
    let visibleEffectIDs: [String]
    let source: SourceAtom
    let modelViewProjection: simd_float4x4
    let projectedGeometry: ProjectedClippedQuad
    /// True when the plan exists only because the unpublished static-source
    /// draw-only rescue replaced the graph-role publication rejection. The
    /// plan proves nothing about publication identity and must never publish
    /// one; the named-graph consumer keeps its ordinary binding-miss path.
    let degradedFromPublication: Bool

    private init(
        layerID: Int,
        visibleEffectIDs: [String],
        source: SourceAtom,
        modelViewProjection: simd_float4x4,
        projectedGeometry: ProjectedClippedQuad,
        degradedFromPublication: Bool
    ) {
        self.layerID = layerID
        self.visibleEffectIDs = visibleEffectIDs
        self.source = source
        self.modelViewProjection = modelViewProjection
        self.projectedGeometry = projectedGeometry
        self.degradedFromPublication = degradedFromPublication
    }

    static func resolve(
        request: SceneImageLayerDrawRequest,
        publication: SceneTextureProviderPublication?,
        route: SceneResolvedMaterialClaimRoute,
        allowsStaticSourceGraphPublication: Bool = false,
        allowsUnpublishedStaticSourceDraw: Bool = false
    ) -> Result<Self, RejectionReason> {
        guard route.allowsLayerSourcePassthrough else {
            return .failure(.routeUnavailable)
        }
        guard let publication else { return .failure(.publicationUnavailable) }
        guard request.layer.contentKind == "image" else {
            return .failure(.imageSourceRequired)
        }
        guard SceneLayerVisibility.hasCurrentSourceDisplayAuthority(
            for: request.layer,
            snapshot: request.dynamicValues
        ) else { return .failure(.displayAuthorityUnavailable) }
        guard request.layer.effects.contains(where: { $0.visible != false }) else {
            return .failure(.visibleEffectUnavailable)
        }
        guard request.resolvedMaterialFrameTargetPlan == nil else {
            return .failure(.frameTargetPresent)
        }
        guard !request.requiresSourceCopy else { return .failure(.sourceCopyRequired) }
        guard request.finalCompositeAlpha == nil else {
            return .failure(.finalAlphaPresent)
        }
        guard request.dependencyEffects.isEmpty,
              !request.requiresDependencyEffect else {
            return .failure(.dependencyPresent)
        }
        guard !request.masks.blocksLayerSourcePassthrough(
            forVisibleEffects: request.layer.effects
        ) else { return .failure(.sourceCoverageUnproven) }
        guard SceneLayerColorBlendRenderer.supports(
            request.layer.colorBlendMode ?? 0
        ) else {
            return .failure(.layerBlendUnsupported)
        }
        guard request.textureFrame == .identity else {
            return .failure(.textureFrameNonidentity)
        }
        guard publication.requestIdentity == .layerSource(request.layer.id) else {
            return .failure(.publicationRequestMismatch)
        }
        guard publication.texture === request.texture else {
            return .failure(.publicationTextureMismatch)
        }
        guard publication.contentGeneration > 0 else {
            return .failure(.publicationGenerationInvalid)
        }
        guard publication.isComplete else { return .failure(.publicationIncomplete) }
        guard publication.candidate.purpose == .premultipliedColor
            || publication.candidate.purpose == .straightAlbedo else {
            return .failure(.publicationPurposeInvalid)
        }
        guard publication.candidate.content
                == .color(.resolved(.premultipliedAlpha))
                || publication.candidate.content
                == .color(.resolved(.opaque))
                || publication.candidate.content
                == .color(.resolved(.straightAlpha)) else {
            return .failure(.publicationContentInvalid)
        }
        guard let sourceSample = request.resolvedBaseTextureSample(),
              sourceSample.textureFrame == publication.candidate.uvTransform else {
            return .failure(.publicationSampleInvalid)
        }
        let resolvedSourceKind: SourceKind
        switch Self.sourceKind(request: request, publication: publication) {
        case let .success(value): resolvedSourceKind = value
        case let .failure(reason): return .failure(reason)
        }
        // Media is already an exact current display atom. A graph role may
        // still block its named publication, but it must not remove the
        // provider's own compositor result. Static files need an exact
        // reserved-target publisher; when no publisher is active this frame,
        // that role gates publication only, so the unpublished draw-only
        // rescue may keep the provider's own main-pass draw. The guard keeps
        // its rejection order while the flag-on path flows through the
        // remaining geometry guard into plan construction.
        let degradesToUnpublishedStaticDraw = resolvedSourceKind != .currentMedia
            && request.blocksStaticLayerSourcePassthrough
            && !allowsStaticSourceGraphPublication
        guard !degradesToUnpublishedStaticDraw
            || allowsUnpublishedStaticSourceDraw else {
            return .failure(.staticSourceGraphRolePresent)
        }
        guard let geometry = projectedGeometry(for: request.mvp) else {
            return .failure(.projectedGeometryInvalid)
        }
        if degradesToUnpublishedStaticDraw {
            // The draw-only plan is built from the request-side texture atom:
            // the same validated base sample the normal plan derives its UV
            // from, but sourced without any publication identity. The nil
            // branch is structurally unreachable - sourceKind resolution
            // above already rejects a static file without a resolvable base
            // candidate/sample - so this binding is an invariant, not a
            // defense; the failure spelling only keeps the reason family.
            guard let degradedCandidate = request.baseTextureCandidate,
                  let degradedSample = request.resolvedBaseTextureSample() else {
                return .failure(.staticSourceGraphRolePresent)
            }
            return .success(Self(
                layerID: request.layer.id,
                visibleEffectIDs: request.layer.effects.compactMap {
                    $0.visible != false ? $0.id : nil
                },
                source: SourceAtom(
                    kind: resolvedSourceKind,
                    requestIdentity: .layerSource(request.layer.id),
                    resourceIdentity: degradedCandidate.identity,
                    resourceGeneration: degradedCandidate.generation,
                    contentGeneration: publication.contentGeneration,
                    purpose: degradedCandidate.purpose,
                    content: degradedCandidate.content,
                    physicalSize: degradedCandidate.physicalSize,
                    mappedSize: degradedCandidate.mappedSize,
                    texture: request.texture,
                    uvTransform: degradedSample.textureFrame,
                    sampling: degradedSample.sampling,
                    authoredFormat: degradedCandidate.authoredFormat
                ),
                modelViewProjection: request.mvp,
                projectedGeometry: geometry,
                degradedFromPublication: true
            ))
        }
        return .success(Self(
            layerID: request.layer.id,
            visibleEffectIDs: request.layer.effects.compactMap {
                $0.visible != false ? $0.id : nil
            },
            source: SourceAtom(
                kind: resolvedSourceKind,
                requestIdentity: publication.requestIdentity,
                resourceIdentity: publication.candidate.identity,
                resourceGeneration: publication.candidate.generation,
                contentGeneration: publication.contentGeneration,
                purpose: publication.candidate.purpose,
                content: publication.candidate.content,
                physicalSize: publication.candidate.physicalSize,
                mappedSize: publication.candidate.mappedSize,
                texture: publication.texture,
                uvTransform: sourceSample.textureFrame,
                sampling: sourceSample.sampling,
                authoredFormat: publication.candidate.authoredFormat
            ),
            modelViewProjection: request.mvp,
            projectedGeometry: geometry,
            degradedFromPublication: false
        ))
    }

    private static func sourceKind(
        request: SceneImageLayerDrawRequest,
        publication: SceneTextureProviderPublication
    ) -> Result<SourceKind, RejectionReason> {
        switch (
            publication.candidate.identity,
            publication.candidate.generation
        ) {
        case (.file, .file), (.package, .package):
            guard publication.isComplete,
                  let requestCandidate = request.baseTextureCandidate,
                  sameAtom(requestCandidate, publication.candidate),
                  SceneBaseImageTextureCandidateResolver.sample(
                      candidate: requestCandidate,
                      sourceTexture: request.texture
                  ) != nil else {
                return .failure(.staticSourceAtomInvalid)
            }
            return .success(.staticResource)
        case let (
            .provider(.mediaThumbnailCurrent),
            .provider(contentGeneration)
        ):
            guard contentGeneration == publication.contentGeneration,
                  request.baseTextureCandidate.map({
                      sameAtom($0, publication.candidate)
                  }) ?? true,
                  publication.candidate.sampling.rawFlags == nil,
                  publication.candidate.authoredFormat == nil,
                  validCurrentMediaTexture(publication.texture) else {
                return .failure(.currentMediaAtomInvalid)
            }
            return .success(.currentMedia)
        case let (
            .provider(.video(candidateLayerID, lifecycleEpoch)),
            .provider(contentGeneration)
        ):
            guard candidateLayerID == request.layer.id,
                  lifecycleEpoch > 0,
                  contentGeneration == publication.contentGeneration,
                  request.baseTextureCandidate.map({
                      sameAtom($0, publication.candidate)
                  }) ?? false,
                  publication.candidate.sampling.rawFlags == nil,
                  publication.candidate.authoredFormat == nil,
                  validCurrentMediaTexture(publication.texture) else {
                return .failure(.currentMediaAtomInvalid)
            }
            return .success(.currentMedia)
        case (.builtIn, _), (.provider, _), (.file, _), (.package, _):
            return .failure(.sourceIdentityUnsupported)
        }
    }

    private static func sameAtom(
        _ lhs: SceneTextureCandidate,
        _ rhs: SceneTextureCandidate
    ) -> Bool {
        lhs.texture === rhs.texture
            && lhs.identity == rhs.identity
            && lhs.generation == rhs.generation
            && lhs.purpose == rhs.purpose
            && lhs.content == rhs.content
            && lhs.physicalSize == rhs.physicalSize
            && lhs.mappedSize == rhs.mappedSize
            && lhs.uvTransform == rhs.uvTransform
            && lhs.sampling == rhs.sampling
            && lhs.sampling.rawFlags == rhs.sampling.rawFlags
            && lhs.authoredFormat == rhs.authoredFormat
    }

    private static func validCurrentMediaTexture(_ texture: MTLTexture) -> Bool {
        (texture.pixelFormat == .rgba8Unorm
            || texture.pixelFormat == .bgra8Unorm)
            && texture.textureType == .type2D
            && texture.sampleCount == 1
            && texture.mipmapLevelCount == 1
            && texture.usage.contains(.shaderRead)
    }

    static func projectedGeometry(
        for mvp: simd_float4x4
    ) -> ProjectedClippedQuad? {
        guard mvp.columns.0.allFinite,
              mvp.columns.1.allFinite,
              mvp.columns.2.allFinite,
              mvp.columns.3.allFinite else {
            return nil
        }
        let localVertices: [SIMD4<Float>] = [
            SIMD4(-0.5, -0.5, 0, 1),
            SIMD4(0.5, -0.5, 0, 1),
            SIMD4(0.5, 0.5, 0, 1),
            SIMD4(-0.5, 0.5, 0, 1),
        ]
        var ndcVertices: [SIMD2<Float>] = []
        ndcVertices.reserveCapacity(localVertices.count)
        for localVertex in localVertices {
            let clip = mvp * localVertex
            guard clip.allFinite, clip.w > 0.000_001 else { return nil }
            let ndc = clip / clip.w
            guard ndc.allFinite,
                  ndc.z >= 0,
                  ndc.z <= 1 else {
                return nil
            }
            ndcVertices.append(SIMD2(ndc.x, ndc.y))
        }
        let clipped = ViewportEdge.allCases.reduce(ndcVertices) { polygon, edge in
            clip(polygon, to: edge)
        }
        let area = polygonArea(clipped)
        guard clipped.count >= 3,
              area.isFinite,
              area > 0.000_000_01 else {
            return nil
        }
        return ProjectedClippedQuad(
            ndcVertices: ndcVertices,
            clippedNDCVertices: clipped,
            clippedArea: area
        )
    }

    static func projectedRegion(
        bounds: SIMD4<Float>, mvp: simd_float4x4, width: Int, height: Int
    ) -> MTLRegion? {
        let w = Double(mvp.columns.3.w)
        guard mvp.columns.0.w == 0, mvp.columns.1.w == 0,
              w.isFinite, w > 0.000_001, bounds.x < bounds.z, bounds.y < bounds.w else { return nil }
        let xAxis = SIMD2(Double(mvp.columns.0.x), Double(mvp.columns.0.y))
        let yAxis = SIMD2(Double(mvp.columns.1.x), Double(mvp.columns.1.y))
        let origin = SIMD2(Double(mvp.columns.3.x), Double(mvp.columns.3.y))
        let x0 = xAxis * Double(bounds.x), x1 = xAxis * Double(bounds.z)
        let y0 = yAxis * Double(bounds.y), y1 = yAxis * Double(bounds.w)
        let magnitude = simd_max(simd_abs(x0), simd_abs(x1))
            + simd_max(simd_abs(y0), simd_abs(y1)) + simd_abs(origin)
        guard magnitude.x <= Double(Float.greatestFiniteMagnitude),
              magnitude.y <= Double(Float.greatestFiniteMagnitude) else { return nil }
        // Bound Float multiply/add and divide rounding, including cancellation
        // in the vertex shader when the projected rectangle is small.
        let rounding = magnitude * (8 * Double(Float.ulpOfOne))
        let minimum = (simd_min(x0, x1) + simd_min(y0, y1) + origin - rounding) / w
        let maximum = (simd_max(x0, x1) + simd_max(y0, y1) + origin + rounding) / w
        return ProjectedClippedQuad.pixelRegion(minimum: minimum, maximum: maximum, width: width, height: height)
    }

    nonisolated private enum ViewportEdge: CaseIterable {
        case left
        case right
        case bottom
        case top

        func contains(_ point: SIMD2<Float>) -> Bool {
            switch self {
            case .left: return point.x >= -1
            case .right: return point.x <= 1
            case .bottom: return point.y >= -1
            case .top: return point.y <= 1
            }
        }

        func intersection(
            from start: SIMD2<Float>,
            to end: SIMD2<Float>
        ) -> SIMD2<Float>? {
            let values: (boundary: Float, startAxis: Float, deltaAxis: Float)
            switch self {
            case .left:
                values = (-1, start.x, end.x - start.x)
            case .right:
                values = (1, start.x, end.x - start.x)
            case .bottom:
                values = (-1, start.y, end.y - start.y)
            case .top:
                values = (1, start.y, end.y - start.y)
            }
            guard values.deltaAxis.isFinite,
                  abs(values.deltaAxis) > 0.000_001 else {
                return nil
            }
            let progress = (values.boundary - values.startAxis)
                / values.deltaAxis
            guard progress.isFinite,
                  progress >= 0,
                  progress <= 1 else {
                return nil
            }
            let result = start + (end - start) * progress
            return result.allFinite ? result : nil
        }
    }

    private static func clip(
        _ polygon: [SIMD2<Float>],
        to edge: ViewportEdge
    ) -> [SIMD2<Float>] {
        guard var previous = polygon.last else { return [] }
        var previousInside = edge.contains(previous)
        var result: [SIMD2<Float>] = []
        for current in polygon {
            let currentInside = edge.contains(current)
            if currentInside != previousInside,
               let intersection = edge.intersection(from: previous, to: current) {
                result.append(intersection)
            }
            if currentInside { result.append(current) }
            previous = current
            previousInside = currentInside
        }
        return result
    }

    private static func polygonArea(_ polygon: [SIMD2<Float>]) -> Float {
        guard polygon.count >= 3 else { return 0 }
        var twiceSignedArea: Float = 0
        for index in polygon.indices {
            let next = polygon[(index + 1) % polygon.count]
            twiceSignedArea += polygon[index].x * next.y
                - next.x * polygon[index].y
        }
        return abs(twiceSignedArea) * 0.5
    }

}

nonisolated private extension SIMD2 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite }
}

nonisolated private extension SIMD4 where Scalar == Float {
    var allFinite: Bool {
        x.isFinite && y.isFinite && z.isFinite && w.isFinite
    }
}

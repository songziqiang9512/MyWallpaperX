import Foundation
import Metal

nonisolated enum SceneParticleChildControlPointCopyAdmission {
    case disabled
    case ignoredUnused(count: Int)
    case authoredFallback(count: Int)
    case supported(SceneParticleInstanceOverride, count: Int)
    case unsupported(String)
}

/// Common size remains separate from the prepared Sprite plane-shape ratio.
/// Mirroring, rotation, nested scaling, and world movement keep their existing bounds.
nonisolated struct SceneParticleChildTransform: Equatable {
    private static let minimumScale = 1.0 / 1_024.0
    private static let maximumScale = 1_024.0

    let origin: SIMD3<Double>
    let scale: SIMD3<Double>
    let spriteYScale: Float

    var hasScale: Bool { scale != SIMD3(repeating: 1) }

    init?(child: SceneParticleChild, allowsOrigin: Bool) {
        guard !child.hasMalformedTransformFields,
              let origin = Self.vector(child.origin, fallback: .zero),
              let angles = Self.vector(child.angles, fallback: .zero),
              let scale = Self.vector(child.scale, fallback: SIMD3(repeating: 1)),
              angles == .zero,
              allowsOrigin || origin == .zero,
              scale.x == scale.y || scale.z == 1,
              scale.x >= Self.minimumScale, scale.x <= Self.maximumScale,
              scale.y >= Self.minimumScale, scale.y <= Self.maximumScale,
              scale.z >= Self.minimumScale, scale.z <= Self.maximumScale
        else { return nil }
        self.origin = origin
        self.scale = scale
        spriteYScale = Float(scale.y / scale.x)
    }

    func position(_ value: SIMD3<Double>) -> SIMD3<Double> {
        value * scale
    }

    func inversePosition(_ value: SIMD3<Double>) -> SIMD3<Double> {
        value / scale
    }

    func velocity(_ value: SIMD3<Double>) -> SIMD3<Double> {
        value * scale
    }

    func size(_ value: Double) -> Double {
        value * scale.x
    }

    private static func vector(
        _ value: SceneParticleNumericValue?, fallback: SIMD3<Double>
    ) -> SIMD3<Double>? {
        guard let value else { return fallback }
        guard case let .vector(components) = value, components.count == 3,
              components.allSatisfy(\.isFinite) else { return nil }
        return SIMD3(components[0], components[1], components[2])
    }
}

nonisolated enum SceneParticleChildTemplateSupport {
    static func consumesControlPointValues(_ definition: SceneParticleDefinition) -> Bool {
        if definition.emitters.contains(where: {
            definition.emitterControlPointSource(for: $0) != nil
        }) { return true }
        if definition.initializers.contains(where: {
            $0.positionBetweenControlPointsPlan != nil
                || definition.positionAroundControlPointPlan(for: $0) != nil
        }) { return true }
        return definition.operators.contains { value in
            guard !value.audioResponse.isEnabled || value.hasBoundedAudioResponse else {
                return false
            }
            switch value.kind {
            case let .controlPointRadius(plan): return plan != nil
            case let .maintainControlPointDistance(plan): return plan != nil
            case .controlPointAttract:
                return definition.controlPointForcePlan(for: value) != nil
            case .reduceMovement:
                return definition.supportsBoundedReduceMovement(value)
            case .vortex:
                guard let point = definition.vortexPlan(for: value)?.controlPoint else { return false }
                return point == 0 || !definition.flags.isWorldSpace
            default: return false
            }
        }
    }

    /// Existing per-template envelope for event/nested Rope systems.
    static let maximumRopeSegmentsPerTemplate = 8_192
    /// Static children can share one root Rope's additional segment envelope.
    /// This is preparation work credit, not a GPU slot or total resident budget.
    static let maximumStaticRopeExpansionSegments =
        SceneParticleRopePlan.maximumGeneratedSegmentCount - maximumRopeSegmentsPerTemplate

    static func rawParentControlPointOverride(
        childDefinition: SceneParticleDefinition,
        parentDefinition: SceneParticleDefinition,
        parentOverride: SceneParticleInstanceOverride?,
        allowsCopy: Bool,
        allowsAuthoredFallback: Bool
    ) -> SceneParticleChildControlPointCopyAdmission {
        let mappings = childDefinition.controlPoints.filter {
            $0.copiesRawParentValue || ($0.rawFlags != 0 && $0.parentControlPoint != nil)
        }
        if mappings.isEmpty {
#if DEBUG
            let count = childDefinition.controlPoints.count { $0.parentControlPoint != nil }
            if count > 0 { return .ignoredUnused(count: count) }
#endif
            return .disabled
        }
        guard allowsCopy || allowsAuthoredFallback else {
            return .unsupported("rawParentControlPointCopyOutsideStaticDepthOne")
        }
        var slotMask: UInt8 = 0
        var values: [Int: SceneParticleBoundValue] = [:]
        for mapping in mappings {
            guard mapping.rawFlags == 4,
                  let childID = mapping.id, (0 ... 7).contains(childID),
                  let parentID = mapping.parentControlPoint, (0 ... 7).contains(parentID),
                  !mapping.hasMalformedOffset, !mapping.hasMalformedMetadata,
                  let offset = finiteVector(mapping.offset, fallback: .zero),
                  allowsAuthoredFallback || offset == .zero,
                  finiteVector(mapping.angles, fallback: .zero) == .zero
            else { return .unsupported("rawParentControlPointCopyMalformed") }
            let slot = UInt8(1) << childID
            guard slotMask & slot == 0 else { return .unsupported("rawParentControlPointCopyMalformed") }
            slotMask |= slot
            if allowsAuthoredFallback { continue }
            let sources = parentDefinition.controlPoints.filter { $0.id == parentID }
            guard sources.count == 1,
                  var value = finiteVector(sources[0].offset, fallback: .zero)
            else { return .unsupported("rawParentControlPointSourceUnavailable") }
            if let authored = parentOverride?.controlPoints[parentID] {
                guard authored.userPropertyKey == nil, !authored.hasScript, !authored.hasAnimation,
                      let override = finiteVector(authored.value, fallback: nil)
                else { return .unsupported("rawParentControlPointSourceDynamic") }
                value += override
            }
            values[childID] = SceneParticleBoundValue(
                value: .vector([value.x, value.y, value.z]),
                userPropertyKey: nil, hasScript: false, hasAnimation: false
            )
        }
        if allowsAuthoredFallback { return .authoredFallback(count: mappings.count) }
        return .supported(SceneParticleInstanceOverride(
            id: nil, alpha: nil, size: nil, lifetime: nil, rate: nil, speed: nil,
            count: nil, color: nil, normalizedColor: nil,
            controlPoints: values, controlPointAngles: [:]
        ), count: values.count)
    }

    static func transform(
        _ child: SceneParticleChild, allowsOrigin: Bool
    ) -> SceneParticleChildTransform? {
        SceneParticleChildTransform(child: child, allowsOrigin: allowsOrigin)
    }

    private static func finiteVector(
        _ value: SceneParticleNumericValue?, fallback: SIMD3<Double>?
    ) -> SIMD3<Double>? {
        guard let value else { return fallback }
        guard case let .vector(components) = value, components.count == 3,
              components.allSatisfy(\.isFinite) else { return nil }
        return SIMD3(components[0], components[1], components[2])
    }

    static func supportedRenderers(
        in definition: SceneParticleDefinition
    ) -> [SceneParticleRendererPlan] {
        definition.renderers.enumerated().compactMap { index, renderer in
            switch renderer.kind {
            case .sprite:
                return .init(index: index, renderer: renderer, trail: nil,
                             rope: nil, ropeTrail: nil)
            case .spriteTrail:
                guard let trail = SceneParticleTrailRenderPlan(
                    length: renderer.length,
                    minimumLength: renderer.minimumLength,
                    maximumLength: renderer.maximumLength,
                    hasMalformedFields: renderer.hasMalformedFields
                ) else { return nil }
                return .init(index: index, renderer: renderer, trail: trail,
                             rope: nil, ropeTrail: nil)
            case .rope:
                guard let rope = SceneParticleRopePlan(
                    renderer: renderer,
                    maximumParticleCount: definition.maximumCount ?? 1
                ) else { return nil }
                return .init(index: index, renderer: renderer, trail: nil,
                             rope: rope, ropeTrail: nil)
            default:
                return nil
            }
        }
    }

    static func loadTexture(
        _ source: SceneParticleTextureSource,
        textureLoader: SceneTextureLoader,
        builtInTextureRegistry: SceneParticleBuiltInTextureRegistry,
        device: MTLDevice,
        usesWholeImage: Bool,
        colorMipSelection: SceneOrdinaryImageMipSelection? = nil
    ) throws -> (
        texture: MTLTexture,
        animation: SceneSpriteAnimation?,
        sampling: SceneParticleTextureSampling,
        uvScale: SIMD2<Float>,
        staticAspect: Float,
        ordinaryTextureUse: SceneTextureUse.Binding?
    )? {
        switch source {
        case let .file(input):
            let prepared = try textureLoader.prepareTexSource(from: input)
            if input.pathExtension.lowercased() == "tex", prepared == nil { return nil }
            let container = prepared?.container
            if usesWholeImage, let container {
                // Rope samples the uploaded image without a sprite-frame clock.
                guard container.imageCount == 1 else { return nil }
            }
            let animation: SceneSpriteAnimation?
            if usesWholeImage {
                animation = nil
            } else {
                animation = try container.flatMap {
                    try SceneSpriteAnimation(container: $0, sourceInput: input)
                }
            }
            var uvScale = SIMD2<Float>(repeating: 1)
            var staticAspect: Float = 1
            var ordinaryTextureUse: SceneTextureUse.Binding?
            let texture: MTLTexture
            // Preserve the existing first-frame fallback for an unplayable
            // atlas. Static files use the loader's validated output geometry:
            // raw uploads can be cropped while embedded images retain padding.
            if container == nil || (container?.spriteFrames.isEmpty == true
                && container?.imageCount == 1 && container?.isAnimated == false) {
                let outcome: SceneTextureCandidateLoadOutcome
                if let prepared {
                    outcome = try textureLoader.loadCandidate(
                        from: prepared, purpose: .straightAlbedo, device: device,
                        mipSelection: colorMipSelection
                    )
                } else {
                    outcome = try textureLoader.loadCandidate(
                        from: input, purpose: .straightAlbedo, device: device
                    )
                }
                if case let .failed(failure) = outcome { try failure.rethrowResourceReadFailure() }
                guard case let .loaded(candidate) = outcome else { return nil }
                texture = candidate.texture
                ordinaryTextureUse = candidate.ordinaryTextureUse
                uvScale = SIMD2(
                    Float(candidate.mappedSize.width / candidate.physicalSize.width),
                    Float(candidate.mappedSize.height / candidate.physicalSize.height)
                )
                // Keep the authored ratio even if the upload was normalized to
                // the device budget and its integer dimensions were rounded.
                staticAspect = container.map {
                    Float($0.imageWidth) / Float($0.imageHeight)
                } ?? Float(candidate.mappedSize.width / candidate.mappedSize.height)
            } else {
                guard let prepared else { return nil }
                let outcome = try textureLoader.load(
                    from: input, source: prepared.source, purpose: .straightAlbedo,
                    device: device, preparedTexSource: prepared
                )
                try outcome.rethrowResourceReadFailure()
                guard case let .loaded(value) = outcome else { return nil }
                texture = value
            }
            guard let colorTexture = SceneParticleColorTextureAdapter.adapt(
                texture
            ) else { return nil }
            return (
                colorTexture, animation,
                container.map { SceneParticleTextureSampling(texFlags: $0.flags) }
                    ?? .directImageFallback,
                uvScale, staticAspect, ordinaryTextureUse
            )
        case let .builtIn(key):
            guard let texture = builtInTextureRegistry.texture(for: key) else { return nil }
            return (texture, nil, .directImageFallback, SIMD2(repeating: 1),
                    Float(texture.width) / Float(texture.height), nil)
        }
    }
}

nonisolated extension SceneParticleChildTemplate {
    func eventValueContext(
        for parent: SceneParticleState
    ) -> SceneParticleEventValueContext {
        let values = SceneParticleEventValues(
            color: parent.color, size: parent.size, alpha: parent.alpha
        )
        return switch trigger {
        case .spawn, .death:
            .snapshot(values)
        case .follow:
            .follow(values)
        case .staticChild:
            .unavailable
        }
    }
}

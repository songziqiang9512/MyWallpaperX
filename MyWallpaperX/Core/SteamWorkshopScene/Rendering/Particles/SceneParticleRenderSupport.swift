import simd

nonisolated enum SceneParticlePipelineBlendMode: String, Hashable, Sendable {
    case normal
    case translucent
    case additive
    case alphaToCoverage = "alphatocoverage"
}

nonisolated struct SceneParticlePipelineVariant: Hashable, Sendable {
    typealias Preparation = (required: Set<SceneParticlePipelineVariant>, sceneDepth: Set<SceneParticlePipelineVariant>)

    let isRefraction: Bool
    let blendMode: SceneParticlePipelineBlendMode
    let usesDepthAttachment: Bool
    let rasterSampleCount: Int

    init(
        isRefraction: Bool = false,
        blendMode: SceneParticlePipelineBlendMode,
        usesDepthAttachment: Bool = false,
        rasterSampleCount: Int = 1
    ) {
        self.isRefraction = isRefraction
        self.blendMode = blendMode
        self.usesDepthAttachment = usesDepthAttachment
        self.rasterSampleCount = rasterSampleCount
    }

    static let standaloneDefaults: Set<Self> = [
        .init(blendMode: .translucent),
        .init(blendMode: .additive),
        .init(blendMode: .translucent, usesDepthAttachment: true),
        .init(blendMode: .additive, usesDepthAttachment: true),
        .init(isRefraction: true, blendMode: .normal),
        .init(isRefraction: true, blendMode: .translucent),
        .init(isRefraction: true, blendMode: .additive),
    ]

    /// Input keys carry depth only for writers. A dormant writer makes every
    /// shader/blend in its layer reachable with the shared attachment too.
    static func includingLayerDepth(_ variants: Set<Self>) -> Set<Self> {
        guard variants.contains(where: \.usesDepthAttachment) else { return variants }
        return variants.union(variants.map {
            Self(isRefraction: $0.isRefraction, blendMode: $0.blendMode,
                 usesDepthAttachment: true)
        })
    }
}

nonisolated enum SceneParticlePipelineCullMode: String, Equatable, Sendable {
    case none
    case back
}

nonisolated struct SceneParticlePipelineRenderState: Equatable, Sendable {
    let blendMode: SceneParticlePipelineBlendMode
    let cullMode: SceneParticlePipelineCullMode
    let depthTestEnabled: Bool
    var depthWriteEnabled: Bool
    let overbright: Float

    func readsSceneDepth(usesSceneCamera: Bool, isRefraction: Bool) -> Bool {
        usesSceneCamera && !isRefraction && blendMode != .alphaToCoverage
            && depthTestEnabled && !depthWriteEnabled
    }

    nonisolated init(
        blendMode: SceneParticlePipelineBlendMode,
        cullMode: SceneParticlePipelineCullMode,
        depthTestEnabled: Bool = false,
        depthWriteEnabled: Bool = false,
        overbright: Float = 1
    ) {
        self.blendMode = blendMode
        self.cullMode = cullMode
        self.depthTestEnabled = depthTestEnabled
        self.depthWriteEnabled = depthWriteEnabled
        self.overbright = overbright
    }
}

nonisolated enum SceneParticleSpriteAnimationMode: Equatable, Sendable {
    case sequence
    case randomFrame

    nonisolated init(authoredValue: String?) {
        self = authoredValue?.lowercased() == "randomframe" ? .randomFrame : .sequence
    }
}

nonisolated struct SceneParticleSpriteFrameSelection: Equatable, Sendable {
    let currentIndex: Int
    let nextIndex: Int
    let mix: Float
}

nonisolated enum SceneParticleSpriteFrameSelector {
    static func select(
        mode: SceneParticleSpriteAnimationMode,
        frameDurations: [Float],
        frameEndTimes: [Float]? = nil,
        totalDuration authoredTotalDuration: Float? = nil,
        age: Float,
        lifetime: Float,
        sequenceMultiplier: Float = 1,
        particleID: UInt64,
        blendsFrames: Bool
    ) -> SceneParticleSpriteFrameSelection? {
        guard !frameDurations.isEmpty else { return nil }
        let hasPreparedTimeline = frameEndTimes?.count == frameDurations.count
            && authoredTotalDuration?.isFinite == true
            && (authoredTotalDuration ?? 0) > 0
        let total = hasPreparedTimeline
            ? authoredTotalDuration ?? 0
            : frameDurations.reduce(0) { $0 + effectiveDuration($1) }
        guard total > 0, total.isFinite else {
            return SceneParticleSpriteFrameSelection(currentIndex: 0, nextIndex: 0, mix: 0)
        }

        let animationLifetime: Double
        if mode == .randomFrame {
            animationLifetime = Double(stableUnit(particleID))
        } else {
            guard age.isFinite, lifetime.isFinite, sequenceMultiplier.isFinite else { return nil }
            // Float inputs can overflow in age/lifetime or multiplication even
            // though their normalized phase is representable.
            animationLifetime = lifetime > 0
                ? Double(age) / Double(lifetime) * Double(sequenceMultiplier)
                : 0
        }
        var phase = animationLifetime.truncatingRemainder(dividingBy: 1)
        if phase < 0 { phase += 1 }
        var elapsed = Float(phase * Double(total))
        if elapsed >= total { elapsed = 0 }

        let allowsBlend = blendsFrames && mode == .sequence
        if hasPreparedTimeline, let frameEndTimes {
            var lower = 0
            var upper = frameEndTimes.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if elapsed < frameEndTimes[middle] {
                    upper = middle
                } else {
                    lower = middle + 1
                }
            }
            let index = min(lower, frameDurations.count - 1)
            let frameStart = index == 0 ? 0 : frameEndTimes[index - 1]
            let duration = max(frameEndTimes[index] - frameStart, Float.leastNonzeroMagnitude)
            let next = min(index + 1, frameDurations.count - 1)
            let blend = allowsBlend ? min(max((elapsed - frameStart) / duration, 0), 1) : 0
            return SceneParticleSpriteFrameSelection(
                currentIndex: index,
                nextIndex: allowsBlend ? next : index,
                mix: blend
            )
        }
        for index in frameDurations.indices {
            let duration = effectiveDuration(frameDurations[index])
            if elapsed < duration || index == frameDurations.index(before: frameDurations.endIndex) {
                let next = min(index + 1, frameDurations.count - 1)
                let blend = allowsBlend ? min(max(elapsed / duration, 0), 1) : 0
                return SceneParticleSpriteFrameSelection(
                    currentIndex: index,
                    nextIndex: allowsBlend ? next : index,
                    mix: blend
                )
            }
            elapsed -= duration
        }
        return nil
    }

    private static func effectiveDuration(_ value: Float) -> Float {
        value.isFinite && value > 0 ? value : 1.0 / 60.0
    }

    private static func stableUnit(_ input: UInt64) -> Float {
        var value = input &+ 0x9E3779B97F4A7C15
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Float(value >> 40) * (1.0 / 16_777_216.0)
    }
}

nonisolated enum SceneParticleOrientation: Equatable, Sendable {
    case screen
    case upright
    case fixed
    case worldScreen
    case worldUpright
    case worldFixed

    nonisolated init(authoredValue: String?, isWorldSpace: Bool = false) {
        switch (authoredValue?.lowercased(), isWorldSpace) {
        case ("upright", false), ("vertical", false): self = .upright
        case ("upright", true), ("vertical", true): self = .worldUpright
        case ("fixed", false), ("world", false), ("worldspace", false): self = .fixed
        case ("fixed", true), ("world", true), ("worldspace", true): self = .worldFixed
        case (_, true): self = .worldScreen
        default: self = .screen
        }
    }

    nonisolated var isFixed: Bool {
        self == .fixed || self == .worldFixed
    }

    nonisolated var isWorldSpace: Bool {
        switch self {
        case .worldScreen, .worldUpright, .worldFixed: true
        case .screen, .upright, .fixed: false
        }
    }

    nonisolated func basis(
        cameraRight: SIMD3<Float>,
        cameraUp: SIMD3<Float>,
        cameraForward: SIMD3<Float>,
        worldUp: SIMD3<Float> = SIMD3(0, -1, 0),
        fixedRight: SIMD3<Float> = SIMD3(1, 0, 0),
        fixedUp: SIMD3<Float> = SIMD3(0, 1, 0)
    ) -> SceneParticleOrientationBasis {
        switch self {
        case .screen, .worldScreen:
            return SceneParticleOrientationBasis.orthonormalized(
                right: cameraRight,
                up: cameraUp
            )
        case .upright, .worldUpright:
            let up = SceneParticleOrientationBasis.normalized(
                worldUp,
                fallback: SIMD3(0, -1, 0)
            )
            // With the particle texture-up convention, this handedness keeps
            // cross(right, up) facing forward. Camera roll must not select the
            // sign: doing so mirrors the card when roll crosses 90 degrees.
            var right = simd_cross(up, cameraForward)
            if !simd_length_squared(right).isFinite || simd_length_squared(right) <= 1e-8 {
                right = cameraRight - up * simd_dot(cameraRight, up)
                if !simd_length_squared(right).isFinite || simd_length_squared(right) <= 1e-8 {
                    let reference: SIMD3<Float> = abs(up.x) < 0.9
                        ? SIMD3(1, 0, 0) : SIMD3(0, 0, 1)
                    right = reference - up * simd_dot(reference, up)
                }
            }
            return SceneParticleOrientationBasis(
                right: SceneParticleOrientationBasis.normalized(right, fallback: SIMD3(1, 0, 0)),
                up: up
            )
        case .fixed, .worldFixed:
            return SceneParticleOrientationBasis.orthonormalized(
                right: fixedRight,
                up: fixedUp
            )
        }
    }

    nonisolated func fixedBasisVectors(
        axis rawAxis: SIMD3<Float>,
        layerModel: simd_float4x4
    ) -> (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>) {
        let normal = SceneParticleOrientationBasis.normalized(
            rawAxis, fallback: SIMD3<Float>(0, 0, 1)
        )
        let reference = abs(normal.y) < 0.999
            ? SIMD3<Float>(0, 1, 0)
            : SIMD3<Float>(1, 0, 0)
        let localRight = simd_normalize(simd_cross(reference, normal))
        let localUp = simd_normalize(simd_cross(normal, localRight))
        let basisModel = isWorldSpace
            ? simd_float4x4(
                SIMD4(1, 0, 0, 0),
                SIMD4(0, -1, 0, 0),
                SIMD4(0, 0, 1, 0),
                SIMD4(0, 0, 0, 1)
            )
            : layerModel
        let transformedRight = basisModel * SIMD4(localRight.x, localRight.y, localRight.z, 0)
        let transformedUp = basisModel * SIMD4(localUp.x, localUp.y, localUp.z, 0)
        let transformedForward = basisModel * SIMD4(normal.x, normal.y, normal.z, 0)
        return (
            SIMD3(transformedRight.x, transformedRight.y, transformedRight.z),
            SIMD3(transformedUp.x, transformedUp.y, transformedUp.z),
            SIMD3(transformedForward.x, transformedForward.y, transformedForward.z)
        )
    }
}

nonisolated struct SceneParticleOrientationBasis: Equatable, Sendable {
    let right: SIMD3<Float>
    let up: SIMD3<Float>
    // Local Sprite geometry keeps the full model linear transform.
    // Direction/refraction axes retain their separate normalized contract.
    var localGeometry: simd_float3x3? = nil
    var localTrailNormal: SIMD3<Float>? = nil

    fileprivate static func orthonormalized(
        right rawRight: SIMD3<Float>,
        up rawUp: SIMD3<Float>
    ) -> SceneParticleOrientationBasis {
        let right = normalized(rawRight, fallback: SIMD3(1, 0, 0))
        let rejected = rawUp - right * simd_dot(rawUp, right)
        var up = normalized(rejected, fallback: SIMD3(0, 1, 0))
        if abs(simd_dot(right, up)) > 1e-4 {
            up = normalized(
                simd_cross(SIMD3(0, 0, 1), right),
                fallback: SIMD3(0, 1, 0)
            )
        }
        return SceneParticleOrientationBasis(right: right, up: up)
    }

    static func normalized(
        _ value: SIMD3<Float>,
        fallback: SIMD3<Float>
    ) -> SIMD3<Float> {
        let lengthSquared = simd_length_squared(value)
        return lengthSquared.isFinite && lengthSquared > 1e-8
            ? value / sqrt(lengthSquared)
            : fallback
    }
}

nonisolated struct SceneParticleFrameTransform: Equatable, Sendable {
    let origin: SIMD2<Float>
    let xAxis: SIMD2<Float>
    let yAxis: SIMD2<Float>

    static let identity = SceneParticleFrameTransform(
        origin: .zero,
        xAxis: SIMD2(1, 0),
        yAxis: SIMD2(0, 1)
    )

    nonisolated func orientedForTrail(_ enabled: Bool) -> SceneParticleFrameTransform {
        enabled ? verticalTrailSlice(tailPosition: 0, headPosition: 1) : self
    }

    nonisolated func verticalTrailSlice(
        tailPosition: Float,
        headPosition: Float
    ) -> SceneParticleFrameTransform {
        SceneParticleFrameTransform(
            origin: origin + yAxis * (1 - tailPosition),
            xAxis: yAxis * (tailPosition - headPosition),
            yAxis: xAxis
        )
    }
}

// Ten float4 values keep this layout identical to ParticleInstance in MSL.
nonisolated struct SceneParticleGPUInstance: Sendable {
    var positionAndSize: SIMD4<Float>
    var rotationAndAlpha: SIMD4<Float>
    var colorAndFrameMix: SIMD4<Float>
    var frame0A: SIMD4<Float>
    var frame0B: SIMD4<Float>
    var frame1A: SIMD4<Float>
    var frame1B: SIMD4<Float>
    var velocityAndTrail: SIMD4<Float>
    var trailHeadJoin: SIMD4<Float>
    var trailTailJoin: SIMD4<Float>

    /// Validate after child transforms and Float narrowing, at the upload boundary.
    var isFinite: Bool {
        func finite(_ value: SIMD4<Float>) -> Bool {
            value.x.isFinite && value.y.isFinite && value.z.isFinite && value.w.isFinite
        }
        return finite(positionAndSize) && finite(rotationAndAlpha)
            && finite(colorAndFrameMix) && finite(frame0A) && finite(frame0B)
            && finite(frame1A) && finite(frame1B) && finite(velocityAndTrail)
            && finite(trailHeadJoin) && finite(trailTailJoin)
    }

    nonisolated init(
        position: SIMD3<Float>,
        size: Float,
        rotation: SIMD3<Float>,
        color: SIMD3<Float>,
        alpha: Float,
        velocity: SIMD3<Float> = .zero,
        trailStretch: Float? = nil,
        trailUVRange: SIMD2<Float>? = nil,
        usesTrailDisplacement: Bool = false,
        usesWorldTrailDirection: Bool = false,
        trailHeadDirection: SIMD3<Float>? = nil,
        trailTailDirection: SIMD3<Float>? = nil,
        trailEndpointSizes: SIMD2<Float>? = nil,
        currentFrame: SceneParticleFrameTransform = .identity,
        nextFrame: SceneParticleFrameTransform? = nil,
        currentFrameAspect: Float = 1,
        nextFrameAspect: Float? = nil,
        frameMix: Float = 0
    ) {
        let joinedTrail = usesTrailDisplacement && trailHeadDirection != nil
            && trailTailDirection != nil && trailEndpointSizes != nil
        let headDirection = trailHeadDirection ?? .zero
        let tailDirection = trailTailDirection ?? .zero
        let endpointSizes = trailEndpointSizes ?? .zero
        trailHeadJoin = SIMD4(headDirection.x, headDirection.y, headDirection.z, endpointSizes.x * 0.5)
        trailTailJoin = SIMD4(tailDirection.x, tailDirection.y, tailDirection.z, endpointSizes.y * 0.5)
        let following = nextFrame ?? currentFrame
        let currentAspect = Self.validAspect(currentFrameAspect) ? currentFrameAspect : 1
        let authoredNextAspect = nextFrameAspect ?? currentAspect
        let followingAspect = Self.validAspect(authoredNextAspect) ? authoredNextAspect : currentAspect
        let frameBlend = min(max(frameMix, 0), 1)
        // The qualified unrotated square Sprite renders authored size 80 at
        // half the width of an 80-wide image in the official client and here.
        // Keep that half-size upload against the unit quad's [-0.5, 0.5] span.
        // This does not qualify rotated/parent-space or Trail/Rope dimensions.
        // Operators/collision retain the unmodified authored size.
        positionAndSize = SIMD4(position.x, position.y, position.z, size * 0.5)
        rotationAndAlpha = SIMD4(rotation.x, rotation.y, rotation.z, alpha)
        colorAndFrameMix = SIMD4(color.x, color.y, color.z, frameBlend)
        frame0A = SIMD4(
            currentFrame.origin.x,
            currentFrame.origin.y,
            currentFrame.xAxis.x,
            currentFrame.xAxis.y
        )
        let range = trailUVRange
            ?? (trailStretch == nil
                ? SIMD2(currentAspect, followingAspect)
                : SIMD2<Float>(0, 1))
        frame0B = SIMD4(
            currentFrame.yAxis.x,
            currentFrame.yAxis.y,
            range.x,
            range.y
        )
        frame1A = SIMD4(
            following.origin.x,
            following.origin.y,
            following.xAxis.x,
            following.xAxis.y
        )
        // The trail's longitudinal input is either a local direction, local
        // endpoint displacement, or a prepared world direction.
        let trailMode: Float = usesTrailDisplacement ? 1 : (usesWorldTrailDirection ? 2 : 0)
        frame1B = SIMD4(
            following.yAxis.x,
            following.yAxis.y,
            trailMode,
            joinedTrail ? 1 : 0
        )
        velocityAndTrail = SIMD4(
            velocity.x,
            velocity.y,
            velocity.z,
            trailStretch.map {
                // Velocity limits precede texture aspect; ribbons already carry endpoint displacement.
                let aspect = usesTrailDisplacement ? 1
                    : currentAspect + (followingAspect - currentAspect) * frameBlend
                return max($0, 0) / aspect
            } ?? -1
        )
    }

    static func validAspect(_ value: Float) -> Bool {
        value.isFinite && value >= 1.0 / 64.0 && value <= 64
    }
}

nonisolated struct SceneParticleLayerUniforms: Sendable {
    var viewProjection: simd_float4x4
    var layerModel: simd_float4x4
    var basisRight: SIMD4<Float>
    var basisUp: SIMD4<Float>
    var viewportSize: SIMD2<Float>
    var particleSizeScale: SIMD2<Float>
    var viewRight: SIMD4<Float>
    var viewUp: SIMD4<Float>
    var spriteRight: SIMD4<Float>
    var spriteUp: SIMD4<Float>
    var spriteForward: SIMD4<Float>
    // A local plane direction (w=0) or a homogeneous eye point with signed winding.
    var trailWidthReference: SIMD4<Float>
    var rasterClipX = SIMD4<Float>(1, 0, 0, 0)
    var rasterClipY = SIMD4<Float>(0, 1, 0, 0)

    nonisolated init(
        viewProjection: simd_float4x4,
        layerModel: simd_float4x4,
        basis: SceneParticleOrientationBasis,
        viewportSize: SIMD2<Float> = SIMD2(repeating: 1),
        sizeIsWorldSpace: Bool = false,
        viewBasis: SceneParticleOrientationBasis = .init(
            right: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0)
        )
    ) {
        self.viewProjection = viewProjection
        self.layerModel = layerModel
        trailWidthReference = SIMD4(sizeIsWorldSpace ? .zero : basis.localTrailNormal ?? .zero, 0)
        // Positions/displacements remain in the static layer frame; size has
        // its own coordinate responsibility. General world-space size is
        // already in scene units and must not inherit the node scale again.
        particleSizeScale = sizeIsWorldSpace ? SIMD2(repeating: 1) : SIMD2(
            simd_length(SIMD3(layerModel.columns.0.x, layerModel.columns.0.y, layerModel.columns.0.z)),
            simd_length(SIMD3(layerModel.columns.1.x, layerModel.columns.1.y, layerModel.columns.1.z))
        )
        basisRight = SIMD4(basis.right.x, basis.right.y, basis.right.z, 0)
        basisUp = SIMD4(basis.up.x, basis.up.y, basis.up.z, 0)
        viewRight = SIMD4(viewBasis.right.x, viewBasis.right.y, viewBasis.right.z, 0)
        viewUp = SIMD4(viewBasis.up.x, viewBasis.up.y, viewBasis.up.z, 0)
        let geometry: simd_float3x3
        if !sizeIsWorldSpace, let localGeometry = basis.localGeometry {
            // Preserve shear, reflection, and zero columns. Reconstructing
            // these from axis lengths or cross products changes the card.
            geometry = localGeometry
        } else {
            geometry = simd_float3x3(
                basis.right * particleSizeScale.x,
                basis.up * particleSizeScale.y,
                simd_normalize(simd_cross(basis.right, basis.up))
            )
        }
        spriteRight = SIMD4(geometry.columns.0, 0)
        spriteUp = SIMD4(geometry.columns.1, 0)
        spriteForward = SIMD4(geometry.columns.2, 0)
        self.viewportSize = viewportSize.x.isFinite && viewportSize.y.isFinite
            && viewportSize.x > 0 && viewportSize.y > 0
            ? viewportSize : SIMD2(repeating: 1)
    }
}

nonisolated extension SIMD3 where Scalar == Double {
    var particleFloatValue: SIMD3<Float> {
        SIMD3<Float>(Float(x), Float(y), Float(z))
    }
}

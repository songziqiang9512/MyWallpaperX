import Foundation
import simd

nonisolated extension SceneParticleSimulationMath {
    static func resolvedControlPointPosition(
        authored: SIMD3<Double>, dynamic: SIMD3<Double>?, instance: SIMD3<Double>?,
        followsPointer: Bool, requiresPointerValue: Bool
    ) -> SIMD3<Double>? {
        if followsPointer {
            // Cold preparation can inspect a pointer frame before a sample exists.
            guard !requiresPointerValue || dynamic != nil else { return nil }
            return authored + (dynamic ?? instance ?? .zero)
        }
        return dynamic ?? instance ?? authored
    }

    static func supportsControlPointSource(
        _ source: Int,
        in definition: SceneParticleDefinition
    ) -> Bool {
        guard (0 ... 7).contains(source) else { return false }
        var identities: Set<Int> = []
        for point in definition.controlPoints {
            guard let id = point.id, (0 ... 7).contains(id),
                  identities.insert(id).inserted else { return false }
        }
        return true
    }

    static func rotateXYZ(
        _ value: SIMD3<Double>, sine: SIMD3<Double>, cosine: SIMD3<Double>
    ) -> SIMD3<Double> {
        // Project-owned bounded convention: authored radians apply X, then Y, then Z.
        // This does not assert numerical parity with the official client.
        let aroundX = SIMD3(
            value.x,
            value.y * cosine.x - value.z * sine.x,
            value.y * sine.x + value.z * cosine.x
        )
        let aroundY = SIMD3(
            aroundX.x * cosine.y + aroundX.z * sine.y,
            aroundX.y,
            -aroundX.x * sine.y + aroundX.z * cosine.y
        )
        return SIMD3(
            aroundY.x * cosine.z - aroundY.y * sine.z,
            aroundY.x * sine.z + aroundY.y * cosine.z,
            aroundY.z
        )
    }
}

nonisolated struct SceneParticleEmitterControlPointFrame {
    let origin: SIMD3<Double>
    let controlPointOrigin: SIMD3<Double>
    let sine: SIMD3<Double>
    let cosine: SIMD3<Double>
    let usesWorldSphereBasis: Bool

    init(origin: SIMD3<Double>, sine: SIMD3<Double>, cosine: SIMD3<Double>,
         controlPointOrigin: SIMD3<Double> = .zero,
         usesWorldSphereBasis: Bool = false) {
        self.origin = origin
        self.sine = sine
        self.cosine = cosine
        self.controlPointOrigin = controlPointOrigin
        self.usesWorldSphereBasis = usesWorldSphereBasis
    }

    func position(for relative: SIMD3<Double>) -> SIMD3<Double> {
        origin + direction(for: relative)
    }

    func direction(for value: SIMD3<Double>) -> SIMD3<Double> {
        SceneParticleSimulationMath.rotateXYZ(value, sine: sine, cosine: cosine)
    }
}

nonisolated enum SceneParticleControlPointForceAdmission {
    case supported(SceneParticleControlPointForcePlan)
    case unsupported
}

nonisolated struct SceneParticleControlPointForcePlan {
    nonisolated enum SourceSpace: Sendable { case local, world }
    let controlPoint: Int
    let origin: SIMD3<Double>
    let acceleration: Double
    let maximumDistance: Double
    var sourceSpace: SourceSpace = .local
    var measuresWorldDistance = false
}

/// Scene facts are supplied at preparation, never inferred from a render fallback.
nonisolated struct SceneParticleControlPointForceEnvironment: Sendable {
    var defaultMaximumDistance: Double? = nil
    var allowsWorldSource: Bool = false
    var allowsLocalParentFallback: Bool = false
    static let unavailable = Self()
}

/// Current point conversion for this layer/cadence; unrelated to General-world birth anchoring.
nonisolated struct SceneParticleControlPointFrame: Equatable, Sendable {
    private let worldToLocal: simd_double4x4
    private let sceneOrthoHeight: Double

    init?(worldFrame: simd_float4x4?, sceneOrthoHeight: Float?) {
        guard let worldFrame, let sceneOrthoHeight, sceneOrthoHeight.isFinite, sceneOrthoHeight > 0,
              worldFrame.columns.0.w == 0, worldFrame.columns.1.w == 0,
              worldFrame.columns.2.w == 0, worldFrame.columns.3.w == 1 else { return nil }
        let source = simd_double4x4(columns: (
            SIMD4(Double(worldFrame[0][0]), Double(worldFrame[0][1]), Double(worldFrame[0][2]), Double(worldFrame[0][3])),
            SIMD4(Double(worldFrame[1][0]), Double(worldFrame[1][1]), Double(worldFrame[1][2]), Double(worldFrame[1][3])),
            SIMD4(Double(worldFrame[2][0]), Double(worldFrame[2][1]), Double(worldFrame[2][2]), Double(worldFrame[2][3])),
            SIMD4(Double(worldFrame[3][0]), Double(worldFrame[3][1]), Double(worldFrame[3][2]), Double(worldFrame[3][3]))
        ))
        let determinant = simd_determinant(source)
        guard (0..<4).allSatisfy({ column in (0..<4).allSatisfy { source[column][$0].isFinite } }),
              determinant.isFinite, determinant != 0 else { return nil }
        let inverse = source.inverse
        guard (0..<4).allSatisfy({ column in (0..<4).allSatisfy { inverse[column][$0].isFinite } })
        else { return nil }
        worldToLocal = inverse
        self.sceneOrthoHeight = Double(sceneOrthoHeight)
    }

    private init(worldToLocal: simd_double4x4, sceneOrthoHeight: Double) {
        self.worldToLocal = worldToLocal
        self.sceneOrthoHeight = sceneOrthoHeight
    }

    func childFrame(origin: SIMD3<Double>, scale: SIMD3<Double>) -> Self {
        // localPosition flips graphics Y after this matrix, so its child-origin
        // subtraction has the opposite sign in the matrix's Y translation.
        let rootToChild = simd_double4x4(columns: (
            SIMD4(1 / scale.x, 0, 0, 0),
            SIMD4(0, 1 / scale.y, 0, 0),
            SIMD4(0, 0, 1 / scale.z, 0),
            SIMD4(-origin.x / scale.x, origin.y / scale.y, -origin.z / scale.z, 1)
        ))
        return .init(worldToLocal: rootToChild * worldToLocal, sceneOrthoHeight: sceneOrthoHeight)
    }

    func localPosition(worldPoint: SIMD3<Double>) -> SIMD3<Double>? {
        let local = worldToLocal * SIMD4(worldPoint.x, sceneOrthoHeight - worldPoint.y, worldPoint.z, 1)
        let result = SIMD3(local.x, -local.y, local.z)
        return result.x.isFinite && result.y.isFinite && result.z.isFinite ? result : nil
    }
}

nonisolated extension SceneParticleControlPoint {
    func hasBoundedStaticInput(identity: Int, allowsLocalParentFallback: Bool = false) -> Bool {
        let usesParentFallback = allowsLocalParentFallback && rawFlags == 4 && parentControlPoint != nil
        guard id == identity, angles == nil, rawFlags == 0 || usesParentFallback else { return false }
        let value: SIMD3<Double>
        switch offset {
        case nil: value = .zero
        case let .vector(values) where values.count == 3:
            value = SIMD3(values[0], values[1], values[2])
        default: return false
        }
        return value.x.isFinite && value.y.isFinite && value.z.isFinite
            && abs(value.x) <= 1_000_000 && abs(value.y) <= 1_000_000
            && abs(value.z) <= 1_000_000
    }

    func hasBoundedWorldForceInput(identity: Int) -> Bool {
        guard (1 ... 7).contains(identity), id == identity,
              !hasMalformedOffset, !hasMalformedMetadata, rawFlags == 2,
              angles == nil, parentControlPoint == nil else { return false }
        return Self.boundedVector(offset, fallback: .zero) != nil
    }

    func boundedEmitterAngle(identity: Int) -> SIMD3<Double>? {
        guard id == identity, !hasMalformedMetadata, rawFlags == 0 || rawFlags == 16,
              parentControlPoint == nil else { return nil }
        return Self.boundedVector(angles, fallback: .zero)?.normalizedAngles
    }

    var boundedEmitterOffset: SIMD3<Double>? {
        guard !hasMalformedOffset else { return nil }
        return Self.boundedVector(offset, fallback: .zero)
    }

    private static func boundedVector(
        _ value: SceneParticleNumericValue?, fallback: SIMD3<Double>
    ) -> SIMD3<Double>? {
        let result: SIMD3<Double>
        switch value {
        case let .vector(values) where values.count == 3:
            result = SIMD3(values[0], values[1], values[2])
        case nil:
            result = fallback
        default:
            return nil
        }
        return result.isBounded ? result : nil
    }


}

private nonisolated extension SIMD3 where Scalar == Double {
    var isBounded: Bool {
        x.isFinite && y.isFinite && z.isFinite
            && abs(x) <= 1_000_000 && abs(y) <= 1_000_000 && abs(z) <= 1_000_000
    }

    var normalizedAngles: Self {
        let turn = 2 * Double.pi
        return .init(
            x.remainder(dividingBy: turn),
            y.remainder(dividingBy: turn),
            z.remainder(dividingBy: turn)
        )
    }
}

nonisolated extension SceneParticleBoundValue {
    var boundedStaticVector: SIMD3<Double>? {
        guard userPropertyKey == nil, !hasScript, !hasAnimation else { return nil }
        return boundedVectorSeed
    }

    var boundedVectorSeed: SIMD3<Double>? {
        guard case let .vector(values) = value, values.count == 3 else { return nil }
        let result = SIMD3(values[0], values[1], values[2])
        return result.isBounded ? result : nil
    }
}

nonisolated extension SceneParticleOperator {
    var controlPointForceAdmission: SceneParticleControlPointForceAdmission {
        controlPointForceAdmission(defaultMaximumDistance: nil)
    }

    func controlPointForceAdmission(
        defaultMaximumDistance: Double?
    ) -> SceneParticleControlPointForceAdmission {
        guard kind == .controlPointAttract, rawFlags == 0,
              Self.validBlendPair(start: blendInStart, end: blendInEnd),
              Self.validBlendPair(
                  start: blendOutStart,
                  end: blendOutEnd,
                  permitsInactiveTail: true
              ),
              Self.validBlendOrder(
                  blendInEnd: blendInEnd,
                  blendOutStart: blendOutStart
              ),
              !audioResponse.isEnabled,
              let acceleration = scale?.scalarValue, acceleration.isFinite,
              abs(acceleration) <= 1_000_000,
              !hasMalformedThreshold,
              let maximumDistance = threshold ?? defaultMaximumDistance, maximumDistance.isFinite,
              (0 ... 1_000_000).contains(maximumDistance),
              let origin = Self.boundedVector(origin),
              (0 ... 7).contains(controlPoint ?? 0) else { return .unsupported }
        return .supported(.init(
            controlPoint: controlPoint ?? 0,
            origin: origin,
            acceleration: acceleration * 0.75,
            maximumDistance: maximumDistance
        ))
    }

    private static func validBlendPair(
        start: Double?,
        end: Double?,
        permitsInactiveTail: Bool = false
    ) -> Bool {
        guard start != nil || end != nil else { return true }
        guard let start, let end, start.isFinite, end.isFinite,
              start <= end else { return false }
        if (0 ... 1).contains(start), (0 ... 1).contains(end) { return true }
        return permitsInactiveTail && start >= 1 && end <= 1_000_000
    }

    private static func validBlendOrder(
        blendInEnd: Double?,
        blendOutStart: Double?
    ) -> Bool {
        guard let blendInEnd, let blendOutStart else { return true }
        return blendInEnd <= blendOutStart
    }

    private static func boundedVector(
        _ value: SceneParticleNumericValue?
    ) -> SIMD3<Double>? {
        let result: SIMD3<Double>
        switch value {
        case let .vector(values) where values.count == 3:
            result = SIMD3(values[0], values[1], values[2])
        case .scalar: return nil
        case .vector: return nil
        case nil: result = .zero
        }
        guard result.x.isFinite, result.y.isFinite, result.z.isFinite,
              abs(result.x) <= 1_000_000, abs(result.y) <= 1_000_000,
              abs(result.z) <= 1_000_000 else { return nil }
        return result
    }
}

nonisolated extension SceneParticleDefinition {
    func hasAuthoredEmitterAngles(
        _ emitter: SceneParticleEmitter,
        instanceOverride: SceneParticleInstanceOverride?
    ) -> Bool {
        guard let source = emitter.controlPoint else { return false }
        return controlPoints.first(where: { $0.id == source })?.hasAuthoredAngles == true
            || instanceOverride?.controlPointAngles[source] != nil
    }

    func emitterControlPointFrame(
        for emitter: SceneParticleEmitter,
        instanceOverride: SceneParticleInstanceOverride?,
        dynamicControlPoints: [Int: SIMD3<Double>],
        dynamicControlPointAngles: [Int: SIMD3<Double>] = [:],
        controlPointsByID: [Int: SceneParticleControlPoint]? = nil,
        controlPointSourcesAreValid: Bool? = nil,
        preparedOrigin: SIMD3<Double>? = nil,
        controlPointFrame: SceneParticleControlPointFrame? = nil,
        worldSpaceFrame: SceneParticleWorldSpaceFrame? = nil,
        requiresLiveInput: Bool = true,
        hasChildStreamOrigin: Bool = false
    ) -> SceneParticleEmitterControlPointFrame? {
        let localOrigin = preparedOrigin
            ?? SceneParticleSimulationMath.vector(emitter.origin, fallback: .zero)
        let hasStreamedOrigin = hasChildStreamOrigin
            && (emitter.kind == .sphereRandom || emitter.kind == .boxRandom)
        guard let source = emitterControlPointSource(for: emitter) ?? (hasStreamedOrigin ? 0 : nil) else {
            let sphereBasis = flags.isWorldSpace && emitter.kind == .sphereRandom ? worldSpaceFrame : nil
            let position = emitter.origin == nil ? localOrigin
                : sphereBasis?.localParticleDirection(localOrigin) ?? localOrigin
            return .init(origin: position, sine: .zero, cosine: .init(repeating: 1),
                         usesWorldSphereBasis: sphereBasis != nil)
        }
        guard (0 ... 7).contains(source),
              controlPointSourcesAreValid
            ?? SceneParticleSimulationMath.supportsControlPointSource(source, in: self)
        else {
            return nil
        }
        let point: SceneParticleControlPoint?
        if let controlPointsByID {
            point = controlPointsByID[source]
        } else {
            point = controlPoints.first(where: { $0.id == source })
        }
        let angleOverride = instanceOverride?.controlPointAngles[source]
        let dynamicAngle = dynamicControlPointAngles[source]
        let dynamic = dynamicControlPoints[source]
        let positionOverride = dynamic == nil ? instanceOverride?.controlPoints[source] : nil
        let usesAngles = point?.hasAuthoredAngles == true
            || angleOverride != nil || dynamicAngle != nil
        var authoredPosition = SceneParticleSimulationMath.vector(point?.offset, fallback: .zero)
        var angles = SIMD3<Double>.zero
        if usesAngles {
            guard emitter.kind == .sphereRandom || emitter.kind == .boxRandom,
                  localOrigin.isBounded else { return nil }
            if let point {
                guard let defaultAngles = point.boundedEmitterAngle(identity: source)
                else { return nil }
                if point.followsPointer || (dynamic == nil && positionOverride?.value == nil) {
                    guard let offset = point.boundedEmitterOffset else { return nil }
                    authoredPosition = offset
                }
                angles = defaultAngles
            }
            if let dynamicAngle {
                guard dynamicAngle.isBounded else { return nil }
                angles = dynamicAngle.normalizedAngles
            } else if let angleOverride {
                guard let value = angleOverride.boundedStaticVector else { return nil }
                angles = value.normalizedAngles
            }
        }
        if let dynamic {
            guard dynamic.isBounded else { return nil }
        }
        let instancePosition: SIMD3<Double>?
        if let position = positionOverride {
            if usesAngles {
                guard let value = position.boundedStaticVector else { return nil }
                instancePosition = value
            } else if let value = position.value {
                instancePosition = SceneParticleSimulationMath.vector(value, fallback: .zero)
            } else { instancePosition = nil }
        } else { instancePosition = nil }
        guard var translation = SceneParticleSimulationMath.resolvedControlPointPosition(
            authored: authoredPosition, dynamic: dynamic, instance: instancePosition,
            followsPointer: point?.followsPointer == true,
            requiresPointerValue: requiresLiveInput && point?.hasBoundedPointerInput == true
        ) else { return nil }
        if (point?.rawFlags ?? 0) & 2 != 0, requiresLiveInput || controlPointFrame != nil {
            guard let local = controlPointFrame?.localPosition(worldPoint: translation) else { return nil }
            translation = local
        }
        let sine = SIMD3(sin(angles.x), sin(angles.y), sin(angles.z))
        let cosine = SIMD3(cos(angles.x), cos(angles.y), cos(angles.z))
        let rotatedOrigin = SceneParticleSimulationMath.rotateXYZ(localOrigin, sine: sine, cosine: cosine)
        return .init(origin: translation + rotatedOrigin, sine: sine, cosine: cosine, controlPointOrigin: translation)
    }

    func supportsBoundedControlPointForce(
        _ value: SceneParticleOperator,
        environment: SceneParticleControlPointForceEnvironment = .unavailable
    ) -> Bool {
        controlPointForcePlan(for: value, environment: environment) != nil
    }

    func controlPointForcePlan(
        for value: SceneParticleOperator,
        environment: SceneParticleControlPointForceEnvironment = .unavailable
    ) -> SceneParticleControlPointForcePlan? {
        guard case var .supported(plan) = value.controlPointForceAdmission(
            defaultMaximumDistance: environment.defaultMaximumDistance),
              SceneParticleSimulationMath.supportsControlPointSource(
                  plan.controlPoint, in: self
              ) else { return nil }
        guard let point = controlPoints.first(where: { $0.id == plan.controlPoint }) else {
            return plan
        }
        if point.hasBoundedPointerInput {
            plan.measuresWorldDistance = flags.isWorldSpace
            return plan
        }
        if point.hasBoundedStaticInput(identity: plan.controlPoint,
                                       allowsLocalParentFallback: environment.allowsLocalParentFallback) {
            return plan
        }
        guard environment.allowsWorldSource, plan.origin == .zero,
              point.hasBoundedWorldForceInput(identity: plan.controlPoint) else { return nil }
        plan.sourceSpace = .world
        return plan
    }

    /// Returns the launch-stable control-point identities that can consume the
    /// pointer.  The declaration graph and admission checks are immutable after
    /// parse, so callers on the realtime path should compute this once and pass
    /// it back to `pointerControlPointValues` for each frame.
    var pointerControlPointIdentities: [Int] {
        pointerControlPointIdentities(environment: .unavailable)
    }

    func pointerControlPointIdentities(
        environment: SceneParticleControlPointForceEnvironment
    ) -> [Int] {
        // Most particle definitions have no pointer-following control point.
        // Keep that common case off the operator/initializer scans entirely.
        guard controlPoints.contains(where: \.followsPointer) else { return [] }
        var identities = Set(operators.compactMap { value -> Int? in
            guard let plan = controlPointForcePlan(for: value, environment: environment),
                  controlPoints.contains(where: {
                      $0.id == plan.controlPoint && $0.hasBoundedPointerInput
                  }) else { return nil }
            return plan.controlPoint
        })
        let betweenPoints = initializers.compactMap(\.positionBetweenControlPointsPlan)
            .flatMap { [$0.controlPointStart, $0.controlPointEnd] }
        let maintainedPoints = operators.flatMap { value -> [Int] in
            switch value.kind {
            case let .maintainControlPointDistance(plan?): return [plan.start, plan.end]
            case let .controlPointRadius(plan?): return [plan.controlPoint]
            default: return []
            }
        }
        identities.formUnion((betweenPoints + maintainedPoints).filter { identity in
            controlPoints.contains { $0.id == identity && $0.hasBoundedPointerInput }
        })
        identities.formUnion(positionAroundPointerControlPointIdentities)
        identities.formUnion(emitterPointerControlPointIdentities)
        return identities.sorted()
    }

    /// The pointer value supplied for these identities is the layer-local
    /// unprojection through the layer's current model matrix — the same local
    /// space every emitter/control-point consumer composes in — so world-space
    /// and perspective systems share the demand with local ones.
    var emitterPointerControlPointIdentities: Set<Int> {
        return Set(emitters.compactMap { emitter in
            guard emitter.kind == .sphereRandom || emitter.kind == .boxRandom
            else { return nil }
            guard let identity = emitterControlPointSource(for: emitter),
                  SceneParticleSimulationMath.supportsControlPointSource(
                      identity, in: self
                  ),
                  controlPoints.contains(where: {
                      $0.id == identity && $0.hasBoundedPointerInput
                  }) else { return nil }
            return identity
        })
    }

    /// Resolves only the frame-varying pointer value against a prepared identity
    /// list.  Dynamic pointer coordinates stay live; topology/admission does not.
    func pointerControlPointValues(
        at position: SIMD3<Double>?, identities: [Int]
    ) -> [Int: SIMD3<Double>] {
        guard !identities.isEmpty else { return [:] }
        let value = Self.projectedPointerControlPoint(position)
        return Dictionary(uniqueKeysWithValues: identities.map { ($0, value) })
    }

    func applyPointerControlPointValues(
        to values: inout [Int: SIMD3<Double>], at position: SIMD3<Double>?, identities: [Int]
    ) {
        guard !identities.isEmpty else { return }
        let value = Self.projectedPointerControlPoint(position)
        for identity in identities { values[identity] = value }
    }

    private static func projectedPointerControlPoint(_ position: SIMD3<Double>?) -> SIMD3<Double> {
        guard let position, position.x.isFinite, position.y.isFinite, position.z.isFinite else {
            return .init(repeating: .nan)
        }
        return position
    }

    /// Standalone projection for diagnostics and focused tests. Production
    /// writes the same values into its scoped map using prepared identities.
    func pointerControlPointValues(
        at position: SIMD3<Double>?
    ) -> [Int: SIMD3<Double>] {
        pointerControlPointValues(at: position, identities: pointerControlPointIdentities)
    }
}

nonisolated extension SceneParticleDefinition {
    func vortexPlan(for value: SceneParticleOperator) -> SceneParticleVortexPlan? {
        guard var plan = value.vortexPlan else { return nil }
        if plan.pinsOriginRadius && !supportsRadiusVortexSequence { return nil }
        if let source = plan.controlPoint {
            guard SceneParticleSimulationMath.supportsControlPointSource(source, in: self) else { return nil }
            let point = controlPoints.first { $0.id == source }
            if source != 0 {
                guard let point, let angles = point.boundedEmitterAngle(identity: source),
                      point.boundedEmitterOffset != nil else { return nil }
                plan.defaultControlPointAngles = angles
            } else if let point,
               point.hasMalformedOffset || point.hasMalformedMetadata
                || !point.hasBoundedStaticInput(identity: 0)
                || (point.offset != nil && point.offset != .vector([0, 0, 0])) {
                return nil
            }
        }
        return plan
    }

    /// A radius constraint changes Movement integration, so admit the complete
    /// authored sequence once rather than guessing force interactions per frame.
    private var supportsRadiusVortexSequence: Bool {
        guard !flags.isWorldSpace else { return false }
        var sawMovement = false
        var sawVortex = false
        for value in operators {
            switch value.kind {
            case .movement:
                guard !sawMovement, !sawVortex, value.rawFlags == 0,
                      value.gravity == nil || value.gravity == .scalar(0)
                        || value.gravity == .vector([0, 0, 0]),
                      !value.audioResponse.isEnabled else { return false }
                sawMovement = true
            case .vortex:
                guard sawMovement, !sawVortex else { return false }
                sawVortex = true
            case .alphaFade, .alphaChange, .sizeChange, .colorChange,
                 .angularMovement, .oscillateAlpha, .oscillateSize, .inheritEventValue:
                break
            default:
                return false
            }
        }
        return sawMovement && sawVortex
    }

}

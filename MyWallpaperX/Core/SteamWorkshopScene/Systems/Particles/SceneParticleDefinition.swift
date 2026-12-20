import CoreFoundation
import Foundation

#if DEBUG
nonisolated struct SceneParticleComponentSource: Equatable, Sendable {
    let componentIndex: Int
    let kind: String
}

#endif

nonisolated enum SceneParticleNumericValue: Codable, Equatable, Sendable {
    case scalar(Double)
    case vector([Double])

    nonisolated var scalarValue: Double? {
        guard case let .scalar(value) = self else { return nil }
        return value
    }

    nonisolated var vectorValue: [Double]? {
        guard case let .vector(value) = self else { return nil }
        return value
    }
}

nonisolated struct SceneParticleSystemFlags: Equatable, Sendable {
    let rawValue: Int

    nonisolated var isWorldSpace: Bool { rawValue & 1 != 0 }
    nonisolated var disablesFrameBlending: Bool { rawValue & 2 != 0 }
    nonisolated var usesPerspective: Bool { rawValue & 4 != 0 }
    nonisolated var disablesColorOverrides: Bool { rawValue & 8 != 0 }
    nonisolated var disablesSpeedOverrides: Bool { rawValue & 16 != 0 }
    nonisolated var disablesCountOverrides: Bool { rawValue & 32 != 0 }
    nonisolated var disablesLifetimeOverrides: Bool { rawValue & 64 != 0 }
    nonisolated var disablesSizeOverrides: Bool { rawValue & 128 != 0 }
}

nonisolated enum SceneParticleEmitterKind: Equatable, Sendable {
    case sphereRandom
    case boxRandom
    case layerImage
    case unsupported(String)
}

nonisolated struct SceneParticlePeriodicEmission: Equatable, Sendable {
    let initialDelay: Double?
    let hasMalformedInitialDelay: Bool
    let minimumDuration: Double?
    let maximumDuration: Double?
    let minimumDelay: Double?
    let maximumDelay: Double?
    let maximumEmissionCount: Int?
    let hasMalformedFields: Bool

    nonisolated init(root: [String: Any]) {
        let scalarKeys = [
            "delay", "minperiodicduration", "maxperiodicduration",
            "minperiodicdelay", "maxperiodicdelay"
        ]
        initialDelay = Self.number(root["delay"])
        hasMalformedInitialDelay = root["delay"] != nil
            && !(root["delay"] is NSNull) && initialDelay == nil
        minimumDuration = Self.number(root["minperiodicduration"])
        maximumDuration = Self.number(root["maxperiodicduration"])
        minimumDelay = Self.number(root["minperiodicdelay"])
        maximumDelay = Self.number(root["maxperiodicdelay"])
        maximumEmissionCount = Self.integer(root["maxtoemitperperiod"])
        hasMalformedFields = scalarKeys.contains {
            root[$0] != nil && !(root[$0] is NSNull) && Self.number(root[$0]) == nil
        } || (root["maxtoemitperperiod"] != nil
            && !(root["maxtoemitperperiod"] is NSNull)
            && maximumEmissionCount == nil)
    }

    private nonisolated static func number(_ rawValue: Any?) -> Double? {
        if let value = rawValue as? NSNumber,
           CFGetTypeID(value) != CFBooleanGetTypeID() {
            return value.doubleValue
        }
        if let value = rawValue as? String {
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private nonisolated static func integer(_ rawValue: Any?) -> Int? {
        guard let value = number(rawValue), value.isFinite else { return nil }
        return Int(exactly: value)
    }
}

/// Loss-preserving particle audio metadata; effect audio constants are a
/// separate schema. Prepared response plans own supported numeric evaluation.
nonisolated struct SceneParticleAudioResponse: Equatable, Sendable {
    let mode: Int?
    let bounds: SceneParticleNumericValue?
    let exponent: Double?
    let frequencyStart: Int?
    let frequencyEnd: Int?

    static let none = SceneParticleAudioResponse(
        mode: nil,
        bounds: nil,
        exponent: nil,
        frequencyStart: nil,
        frequencyEnd: nil
    )

    /// Missing/zero mode disables audio even when auxiliary values remain.
    /// Unknown nonzero modes still require admission by the prepared plan.
    nonisolated var isEnabled: Bool {
        (mode ?? 0) != 0
    }
}

nonisolated struct SceneParticleEmitter: Equatable, Sendable {
    let id: Int?
    let kind: SceneParticleEmitterKind
    let origin: SceneParticleNumericValue?
    let directions: SceneParticleNumericValue?
    let sign: SceneParticleNumericValue?
    let distanceMinimum: SceneParticleNumericValue?
    let distanceMaximum: SceneParticleNumericValue?
    let rate: Double?
    let instantaneousCount: Int?
    let speedMinimum: Double?
    let speedMaximum: Double?
    let duration: Double?
    let controlPoint: Int?
    let audioResponse: SceneParticleAudioResponse
    let periodicEmission: SceneParticlePeriodicEmission
    let hasMalformedDirectionsOrSign: Bool
    let hasMalformedDuration: Bool
    let rawFlags: Int

    /// Official stock Rope emitters wire the public one-per-frame option as bit 2.
    nonisolated var limitsToOnePerFrame: Bool { rawFlags & 2 != 0 }
    nonisolated var usesRandomPeriodicEmission: Bool { rawFlags & 4 != 0 }

    nonisolated var boundedSpeedRange: ClosedRange<Double>? {
        let minimum = speedMinimum ?? 0
        let maximum = speedMaximum ?? 0
        guard minimum.isFinite, maximum.isFinite else { return nil }
        return min(minimum, maximum) ... max(minimum, maximum)
    }

    nonisolated var hasValidDirectionsAndSign: Bool {
        guard !hasMalformedDirectionsOrSign,
              let directionValues = Self.vectorComponents(directions),
              directionValues.allSatisfy(\.isFinite) else {
            return false
        }
        guard sign != nil else { return true }
        guard case .sphereRandom = kind, let signValues = Self.vectorComponents(sign) else {
            return false
        }
        return signValues.allSatisfy(\.isFinite)
    }

    private nonisolated static func vectorComponents(
        _ value: SceneParticleNumericValue?
    ) -> [Double]? {
        switch value {
        case let .scalar(number): [number, number, number]
        case let .vector(values) where values.count == 3: values
        case .vector: nil
        case nil: [1, 1, 0]
        }
    }
}

nonisolated struct SceneParticleMaintainControlPointDistancePlan: Equatable, Sendable {
    let start: Int
    let end: Int
}

nonisolated struct SceneParticleControlPointRadiusPlan: Equatable, Sendable {
    let controlPoint: Int
    let distance: Double
    let variableStrength: Double
}

nonisolated enum SceneParticleOperatorKind: Equatable, Sendable {
    case movement
    case alphaFade
    case alphaChange
    case sizeChange
    case colorChange
    case angularMovement
    case oscillatePosition
    case oscillateAlpha
    case oscillateSize
    case controlPointAttract
    case controlPointRadius(SceneParticleControlPointRadiusPlan?)
    case maintainControlPointDistance(SceneParticleMaintainControlPointDistancePlan?)
    case turbulence
    case boids(SceneParticleBoids)
    case vortex(SceneParticleVortex)
    case capVelocity(SceneParticleCapVelocity)
    case remapValue(SceneParticleRemapPlan?)
    case reduceMovement(SceneParticleReduceMovement)
    case collisionPlane(SceneParticleCollisionPlane)
    case collisionSphere(SceneParticleCollisionSpherePlan?)
    case collisionBounds(defaultResponse: Bool)
    case inheritEventValue(SceneParticleEventValueOperation?)
    case unsupported(String)
}

nonisolated extension SceneParticleDefinition {
    nonisolated var hasCanvasCollision: Bool {
        !flags.isWorldSpace && !flags.usesPerspective
            && operators.contains { $0.kind == .collisionBounds(defaultResponse: true) }
    }
}

nonisolated struct SceneParticleBoids: Equatable, Sendable {
    let neighborThreshold: Double?
    let separationFactor: Double?
    let cohesionFactor: Double?
    let alignmentFactor: Double?
    let hasMalformedFields: Bool
    let unsupportedFieldNames: [String]
}

nonisolated struct SceneParticleCapVelocity: Equatable, Sendable {
    let maximumSpeed: Double?
    let hasMalformedFields: Bool
    let unsupportedFieldNames: [String]
}

nonisolated struct SceneParticleOperator: Equatable, Sendable {
    let id: Int?
    let kind: SceneParticleOperatorKind
    let rawFlags: Int
    let gravity: SceneParticleNumericValue?
    let drag: Double?
    let force: SceneParticleNumericValue?
    let fadeInTime: Double?
    let fadeOutTime: Double?
    let startTime: Double?
    let endTime: Double?
    let startValue: SceneParticleNumericValue?
    let endValue: SceneParticleNumericValue?
    let frequencyMinimum: Double?
    let frequencyMaximum: Double?
    let scaleMinimum: SceneParticleNumericValue?
    let scaleMaximum: SceneParticleNumericValue?
    let phaseMinimum: Double?
    let phaseMaximum: Double?
    let mask: SceneParticleNumericValue?
    let blendInStart: Double?
    let blendInEnd: Double?
    let blendOutStart: Double?
    let blendOutEnd: Double?
    let controlPoint: Int?
    let origin: SceneParticleNumericValue?
    let scale: SceneParticleNumericValue?
    let timeScale: Double?
    let threshold: Double?
    var hasMalformedThreshold: Bool = false
    let speedMinimum: Double?
    let speedMaximum: Double?
    let audioResponse: SceneParticleAudioResponse

    nonisolated var isWorldSpaceMovement: Bool {
        kind == .movement && rawFlags & 1 != 0
    }
}

nonisolated enum SceneParticleRendererKind: Equatable, Sendable {
    case sprite
    case spriteTrail
    case rope
    case ropeTrail
    case unsupported(String)
}

nonisolated struct SceneParticleRenderer: Equatable, Sendable {
    let id: Int?
    let kind: SceneParticleRendererKind
    let orientation: String?
    let axis: SceneParticleNumericValue?
    let rawFlags: Int
    let length: Double?
    let minimumLength: Double?
    let maximumLength: Double?
    let segments: Int?
    let subdivision: Double?
    let fadesAlpha: Bool?
    let fadesSize: Bool?
    let uvScale: Double?
    let smoothsUV: Bool?
    let scrollsUV: Bool?
    let hasMalformedFields: Bool
    let unsupportedFieldNames: [String]

    nonisolated var isWorldSpace: Bool { rawFlags & 1 != 0 }
}

nonisolated struct SceneParticleControlPoint: Equatable, Sendable {
    let id: Int?
    let rawFlags: Int
    let offset: SceneParticleNumericValue?
    let angles: SceneParticleNumericValue?
    let parentControlPoint: Int?
    let hasAuthoredAngles: Bool
    let hasMalformedOffset: Bool
    let hasMalformedMetadata: Bool

    nonisolated var hasBoundedPointerInput: Bool {
        guard rawFlags == 1, let id, (0 ... 7).contains(id), angles == nil,
              parentControlPoint == nil else { return false }
        switch offset {
        case nil:
            return true
        case let .vector(values):
            return values.count == 3 && values.allSatisfy { $0 == 0 }
        default:
            return false
        }
    }

    nonisolated var followsPointer: Bool { rawFlags & 1 != 0 }
    nonisolated var isWorldSpace: Bool { rawFlags & 2 != 0 }
    nonisolated var copiesRawParentValue: Bool { rawFlags & 4 != 0 }
}

nonisolated struct SceneParticleChild: Equatable, Sendable {
    let id: Int?
    let path: String?
    let type: String?
    let maximumCount: Int?
    let controlPointStartIndex: Int?
    let probability: Double?
    let origin: SceneParticleNumericValue?
    let scale: SceneParticleNumericValue?
    let angles: SceneParticleNumericValue?
    let rawFlags: Int
    let hasMalformedTransformFields: Bool
}

nonisolated enum SceneParticleDiagnosticKind: String, Equatable, Sendable {
    case missingRequiredField
    case malformedComponent
    case unsupportedEmitter
    case unsupportedInitializer
    case unsupportedOperator
    case unsupportedRenderer
}

nonisolated struct SceneParticleDiagnostic: Equatable, Sendable {
    let kind: SceneParticleDiagnosticKind
    let path: String
    let componentName: String?
}

nonisolated struct SceneParticleDefinition: Equatable, Sendable {
    let materialPath: String?
    let maximumCount: Int?
    let startTime: Double?
    let flags: SceneParticleSystemFlags
    let animationMode: String?
    let sequenceMultiplier: Double?
    let emitters: [SceneParticleEmitter]
    let initializers: [SceneParticleInitializer]
    let operators: [SceneParticleOperator]
    let renderers: [SceneParticleRenderer]
    let rendererWasImplicit: Bool
    let controlPoints: [SceneParticleControlPoint]
    let children: [SceneParticleChild]
    let diagnostics: [SceneParticleDiagnostic]
#if DEBUG
    var componentObservationSources: [String: [SceneParticleComponentSource]]? = nil
#endif

    /// Sphere/Box emitters share the same source for pointer demand, emission
    /// and initializer admission. A pointer-driven CP0 is the implicit origin.
    func emitterControlPointSource(for emitter: SceneParticleEmitter) -> Int? {
        if let source = emitter.controlPoint { return source }
        guard emitter.kind == .sphereRandom || emitter.kind == .boxRandom
        else { return nil }
        return pointerDrivenSystemOriginControlPoint
    }

    /// CP0 when it carries the pointer flag, otherwise nil. A pointer-driven
    /// system origin also serves as the default source for emitters that
    /// omit an explicit control point.
    var pointerDrivenSystemOriginControlPoint: Int? {
        controlPoints.contains {
            $0.id == 0 && $0.hasBoundedPointerInput
        } ? 0 : nil
    }
}

nonisolated struct SceneParticleBoundValue: Codable, Equatable, Sendable {
    let value: SceneParticleNumericValue?
    let userPropertyKey: String?
    let hasScript: Bool
    let hasAnimation: Bool

    nonisolated var isStaticZeroScalar: Bool {
        guard userPropertyKey == nil, !hasScript, !hasAnimation,
              let scalar = value?.scalarValue,
              scalar.isFinite else {
            return false
        }
        return scalar <= 0
    }
}

nonisolated struct SceneParticleInstanceOverride: Codable, Equatable, Sendable {
    let id: Int?
    let alpha: SceneParticleBoundValue?
    let size: SceneParticleBoundValue?
    let lifetime: SceneParticleBoundValue?
    let rate: SceneParticleBoundValue?
    let speed: SceneParticleBoundValue?
    let count: SceneParticleBoundValue?
    let color: SceneParticleBoundValue?
    let normalizedColor: SceneParticleBoundValue?
    let controlPoints: [Int: SceneParticleBoundValue]
    let controlPointAngles: [Int: SceneParticleBoundValue]
    var brightness: SceneParticleBoundValue? = nil
    var usesLegacyColorTransfer: Bool? = nil
}

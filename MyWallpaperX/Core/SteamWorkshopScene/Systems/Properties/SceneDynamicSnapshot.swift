import Foundation

nonisolated enum SceneDynamicValueType: String, Codable, Equatable, Hashable, Sendable {
    case bool
    case scalar
    case vector2
    case vector3
    case vector4
    case string
}

nonisolated enum SceneDynamicValue: Codable, Equatable, Hashable, Sendable {
    case bool(Bool)
    case scalar(Double)
    case vector2(Double, Double)
    case vector3(Double, Double, Double)
    case vector4(Double, Double, Double, Double)
    case string(String)

    nonisolated var valueType: SceneDynamicValueType {
        switch self {
        case .bool: .bool
        case .scalar: .scalar
        case .vector2: .vector2
        case .vector3: .vector3
        case .vector4: .vector4
        case .string: .string
        }
    }

    nonisolated var isFinite: Bool {
        switch self {
        case .bool, .string:
            true
        case let .scalar(value):
            value.isFinite
        case let .vector2(x, y):
            x.isFinite && y.isFinite
        case let .vector3(x, y, z):
            x.isFinite && y.isFinite && z.isFinite
        case let .vector4(x, y, z, w):
            x.isFinite && y.isFinite && z.isFinite && w.isFinite
        }
    }
}

/// Launch-scoped typed publication fact for one direct user-property target.
/// Compiler owner transfer consumes the same identity and value type that the
/// runtime binding program will publish; it is not a second property registry.
nonisolated struct SceneDynamicUserPropertyProducer: Hashable, Sendable {
    let propertyKey: String
    let target: SceneDynamicTarget
    let valueType: SceneDynamicValueType?

    nonisolated init(
        propertyKey: String,
        target: SceneDynamicTarget,
        valueType: SceneDynamicValueType? = nil
    ) {
        self.propertyKey = propertyKey
        self.target = target
        self.valueType = valueType
    }
}

nonisolated enum SceneDynamicCameraField: String, Codable, Equatable, Hashable, Sendable {
    case origin
    case eye
    case center
    case up
    case zoom
    case generalZoom
    case parallaxEnabled
    case parallaxAmount
    case parallaxDelay
    case parallaxMouseInfluence
    case shakeEnabled
    case shakeAmplitude
    case shakeRoughness
    case shakeSpeed

    static let staticTransformFields: [Self] = [.eye, .center, .up, .zoom]

    /// Consumer-side bounds for direct user-property values.  The property
    /// catalog still owns the author's UI range; these bounds keep a wider or
    /// malformed catalog from publishing a value the existing camera frame
    /// cannot represent or execute.
    nonisolated var userPropertyScalarRange: ClosedRange<Double>? {
        let floatLimit = Double(Float.greatestFiniteMagnitude)
        return switch self {
        case .parallaxAmount, .parallaxMouseInfluence:
            -floatLimit ... floatLimit
        case .parallaxDelay:
            0 ... floatLimit
        case .shakeAmplitude:
            0 ... 1
        case .shakeRoughness:
            0 ... 2
        case .shakeSpeed:
            0 ... 5
        case .zoom, .generalZoom:
            0.01 ... 100
        case .origin, .eye, .center, .up, .parallaxEnabled, .shakeEnabled:
            nil
        }
    }
}

nonisolated enum SceneDynamicSceneField: String, Codable, Equatable, Hashable, Sendable {
    case clearColor
    case bloomEnabled
    case bloomStrength
    case bloomThreshold
    case bloomTint
    case bloomHDRStrength
    case bloomHDRThreshold
    case bloomHDRScatter
    case bloomHDRFeather
    case bloomHDRIterations
}

nonisolated enum SceneDynamicLayerField: String, Codable, Equatable, Hashable, Sendable {
    case solid
    case perspective
    case imageAlignment
    case visibility
    case alpha
    case brightness
    case intensity
    case radius
    case fov
    case origin
    case size
    case scale
    case angles
    case color
    case volume

    /// Camera-layer scalar outputs use the same representable degree domain
    /// as NativePerspectiveOverride; the terminal camera still validates pose.
    nonisolated static func acceptsFOV(_ value: Double) -> Bool {
        let degrees = Float(value)
        return degrees.isFinite && degrees > 0 && degrees < 180
    }

    /// Zero is a valid off signal, including positive Double values that
    /// quantize to Float zero. The current light consumer owns that outcome.
    nonisolated static func acceptsLightRadius(_ value: Double) -> Bool {
        value.isFinite && value >= 0
            && value <= Double(Float.greatestFiniteMagnitude)
    }
}

nonisolated private extension SceneDynamicLayerField {
    nonisolated var userPropertyScalarRange: ClosedRange<Double>? {
        switch self {
        case .intensity, .radius:
            0 ... Double(Float.greatestFiniteMagnitude)
        case .solid, .perspective, .imageAlignment, .visibility, .alpha, .brightness, .fov, .origin,
             .size, .scale, .angles, .color, .volume:
            nil
        }
    }
}

nonisolated enum SceneDynamicTextField: String, Codable, Equatable, Hashable, Sendable {
    case content
    case font
    case pointSize
    case color, backgroundColor
    case maxWidth
}

nonisolated enum SceneDynamicParticleField: Codable, Equatable, Hashable, Sendable {
    case alpha
    case size
    case lifetime
    case rate
    case speed
    case count
    case color
    case normalizedColor
    case brightness
    case controlPoint(Int)
    case controlPointAngles(Int)

    fileprivate nonisolated var sortKey: String {
        switch self {
        case .alpha: "alpha"
        case .size: "size"
        case .lifetime: "lifetime"
        case .rate: "rate"
        case .speed: "speed"
        case .count: "count"
        case .color: "color"
        case .normalizedColor: "normalizedColor"
        case .brightness: "brightness"
        case let .controlPoint(index): "controlPoint:\(index)"
        case let .controlPointAngles(index): "controlPointAngles:\(index)"
        }
    }
}

nonisolated enum SceneDynamicTarget: Codable, Equatable, Hashable, Sendable {
    case scene(SceneDynamicSceneField)
    case camera(SceneDynamicCameraField)
    case layer(layerID: Int, field: SceneDynamicLayerField)
    case effectVisibility(layerID: Int, effectIndex: Int)
    case effectConstant(layerID: Int, effectIndex: Int, passIndex: Int, name: String)
    case materialConstant(layerID: Int, passIndex: Int, name: String, materialPath: String = "")
    case text(layerID: Int, field: SceneDynamicTextField)
    case particle(layerID: Int, field: SceneDynamicParticleField)
    case scriptInstanceProperty(layerID: Int, path: [String])

    fileprivate nonisolated var sortKey: String {
        switch self {
        case let .scene(field):
            "scene:\(field.rawValue)"
        case let .camera(field):
            "camera:\(field.rawValue)"
        case let .layer(layerID, field):
            "layer:\(layerID):\(field.rawValue)"
        case let .effectVisibility(layerID, effectIndex):
            "layer:\(layerID):effect:\(effectIndex):visible"
        case let .effectConstant(layerID, effectIndex, passIndex, name):
            "layer:\(layerID):effect:\(effectIndex):pass:\(passIndex):\(name)"
        case let .materialConstant(layerID, passIndex, name, materialPath):
            "layer:\(layerID):material:\(Self.sortComponent(materialPath)):pass:\(passIndex):\(name)"
        case let .text(layerID, field):
            "layer:\(layerID):text:\(field.rawValue)"
        case let .particle(layerID, field):
            "layer:\(layerID):particle:\(field.sortKey)"
        case let .scriptInstanceProperty(layerID, path):
            "layer:\(layerID):script:\(path.map(Self.sortComponent).joined())"
        }
    }

    private nonisolated static func sortComponent(_ value: String) -> String {
        "\(value.utf8.count)#\(value)"
    }
}

nonisolated enum SceneDynamicSource: String, Codable, Equatable, Hashable, Sendable {
    case authored
    case userProperty
    case timeline
    case sceneScript

    fileprivate nonisolated var priority: Int {
        switch self {
        case .authored: 0
        case .userProperty: 1
        case .timeline: 2
        case .sceneScript: 3
        }
    }
}

nonisolated struct SceneDynamicTargetDefinition: Codable, Equatable, Hashable, Sendable {
    let target: SceneDynamicTarget
    let valueType: SceneDynamicValueType
    let authoredValue: SceneDynamicValue
    /// The authored UI domain of a direct scalar user-property producer.
    /// This is producer metadata, not a shader annotation: a material may
    /// intentionally expose a wider user range than its editor-time constant.
    let userPropertyNumericRange: ClosedRange<Double>?

    nonisolated init(
        target: SceneDynamicTarget,
        valueType: SceneDynamicValueType,
        authoredValue: SceneDynamicValue,
        userPropertyNumericRange: ClosedRange<Double>? = nil
    ) {
        self.target = target
        self.valueType = valueType
        self.authoredValue = authoredValue
        self.userPropertyNumericRange = userPropertyNumericRange
    }

    nonisolated func acceptsUserPropertyValue(_ value: SceneDynamicValue) -> Bool {
        if case .layer(_, .radius) = target,
           !target.acceptsRepresentableValue(value) { return false }
        let consumer = target.userPropertyScalarRange
        let authored = userPropertyNumericRange
        guard consumer != nil || authored != nil else { return true }
        func accepts(_ component: Double) -> Bool {
            component.isFinite && (consumer?.contains(component) ?? true) && (authored?.contains(component) ?? true)
        }
        switch value {
        case let .scalar(x): return accepts(x)
        case let .vector3(x, y, z): return accepts(x) && accepts(y) && accepts(z)
        default: return false
        }
    }
}

nonisolated private extension SceneDynamicTarget {
    nonisolated var transformLayerID: Int? {
        switch self {
        case let .layer(layerID, .origin), let .layer(layerID, .scale), let .layer(layerID, .angles):
            layerID
        default:
            nil
        }
    }

    nonisolated func acceptsRepresentableValue(_ value: SceneDynamicValue) -> Bool {
        switch self {
        case .layer(_, .fov):
            guard case let .scalar(degrees) = value else { return false }
            return SceneDynamicLayerField.acceptsFOV(degrees)
        case .layer(_, .radius):
            guard case let .scalar(radius) = value else { return false }
            return SceneDynamicLayerField.acceptsLightRadius(radius)
        case .layer(_, .intensity):
            guard case let .scalar(intensity) = value else { return false }
            return intensity.isFinite && intensity <= Double(Float.greatestFiniteMagnitude)
        default:
            return true
        }
    }

    nonisolated var userPropertyScalarRange: ClosedRange<Double>? {
        switch self {
        case let .camera(field):
            field.userPropertyScalarRange
        case let .layer(_, field):
            field.userPropertyScalarRange
        default:
            nil
        }
    }
}

nonisolated struct SceneDynamicResolvedValue: Equatable, Hashable, Sendable {
    let value: SceneDynamicValue
    let source: SceneDynamicSource
}

nonisolated struct SceneDynamicParticleValues: Equatable, Sendable {
    let alpha: Double?
    let size: Double?
    let lifetime: Double?
    let rate: Double?
    let speed: Double?
    let count: Double?
    let normalizedColor: SIMD3<Double>?
}

nonisolated struct SceneDynamicSnapshot: Equatable, Sendable {
    let frameIndex: UInt64
    let generation: UInt64
    private let values: [SceneDynamicTarget: SceneDynamicResolvedValue]
    private let authoredValues: [SceneDynamicTarget: SceneDynamicValue]
    private let userPropertyNumericRanges:
        [SceneDynamicTarget: ClosedRange<Double>]
    private let dynamicTransformLayerIDs: Set<Int>
    private let particleLayersWithValues: Set<Int>

    nonisolated var count: Int { values.count }

    nonisolated var dynamicTransformLayerIDsForFrame: Set<Int> {
        dynamicTransformLayerIDs
    }

    nonisolated subscript(target: SceneDynamicTarget) -> SceneDynamicResolvedValue? {
        values[target]
    }

    nonisolated func authoredValue(for target: SceneDynamicTarget) -> SceneDynamicValue? {
        authoredValues[target]
    }

    /// Returns the last published typed values for the requested runtime
    /// owners.  SceneScript callbacks receive the current property value, not
    /// the immutable authored seed, so the host uses this small projection as
    /// the next frame's callback input.  Keeping the projection here avoids a
    /// second mutable property registry while preserving the snapshot's
    /// identity and source metadata for normal consumers.
    nonisolated func values(
        for targets: Set<SceneDynamicTarget>,
        source: SceneDynamicSource? = nil,
        including: (SceneDynamicTarget, SceneDynamicValue) -> Bool = { _, _ in true }
    ) -> [SceneDynamicTarget: SceneDynamicValue] {
        var result: [SceneDynamicTarget: SceneDynamicValue] = [:]
        for target in targets {
            guard let resolved = values[target],
                  source == nil || source == resolved.source,
                  including(target, resolved.value) else { continue }
            // Bound the initial growth of dense program inputs. Empty and single hits need no reserve.
            if result.count == 1, source == nil {
                result.reserveCapacity(min(targets.count, values.count, 32))
            }
            result[target] = resolved.value
        }
        return result
    }

    /// Projects only the prepared Program input lanes from this snapshot.
    /// Definitions already establish the accepted value types; keeping the
    /// filter here makes every typed consumer use the same producer channel
    /// without exposing or rebuilding the complete resolved map.
    nonisolated func typedValues(
        for targets: Set<SceneDynamicTarget>,
        valueTypes: Set<SceneDynamicValueType>,
        source: SceneDynamicSource? = nil
    ) -> [SceneDynamicTarget: SceneDynamicValue] {
        guard !targets.isEmpty, !valueTypes.isEmpty else { return [:] }
        if valueTypes.count == 1, let type = valueTypes.first {
            return values(for: targets, source: source) { _, value in value.valueType == type }
        }
        return values(for: targets, source: source) { _, value in valueTypes.contains(value.valueType) }
    }

    nonisolated func userPropertyNumericRange(
        for target: SceneDynamicTarget
    ) -> ClosedRange<Double>? {
        userPropertyNumericRanges[target]
    }

    nonisolated func particleControlPoints(layerID: Int) -> [Int: SIMD3<Double>] {
        guard particleLayersWithValues.contains(layerID) else { return [:] }
        var result: [Int: SIMD3<Double>] = [:]
        for index in 0 ..< 8 {
            guard let resolved = self[.particle(layerID: layerID, field: .controlPoint(index))],
                  case let .vector3(x, y, z) = resolved.value,
                  x.isFinite, y.isFinite, z.isFinite else { continue }
            result[index] = SIMD3(x, y, z)
        }
        return result
    }

    nonisolated func particleControlPointAngles(layerID: Int) -> [Int: SIMD3<Double>] {
        guard particleLayersWithValues.contains(layerID) else { return [:] }
        var result: [Int: SIMD3<Double>] = [:]
        for index in 0 ..< 8 {
            guard let resolved = self[.particle(layerID: layerID, field: .controlPointAngles(index))],
                  case let .vector3(x, y, z) = resolved.value,
                  x.isFinite, y.isFinite, z.isFinite,
                  abs(x) <= 1_000_000, abs(y) <= 1_000_000,
                  abs(z) <= 1_000_000 else { continue }
            let turn = 2 * Double.pi
            result[index] = SIMD3(
                x.remainder(dividingBy: turn),
                y.remainder(dividingBy: turn),
                z.remainder(dividingBy: turn)
            )
        }
        return result
    }
    nonisolated func particleInstanceValues(layerID: Int) -> SceneDynamicParticleValues? {
        guard particleLayersWithValues.contains(layerID) else { return nil }
        func scalar(_ field: SceneDynamicParticleField) -> Double? {
            guard let resolved = self[.particle(layerID: layerID, field: field)],
                  case let .scalar(value) = resolved.value else { return nil }
            return value
        }
        let color: SIMD3<Double>? = {
            guard let value = self[.particle(layerID: layerID, field: .normalizedColor)],
                  case let .vector3(x, y, z) = value.value else { return nil }
            return SIMD3(x, y, z)
        }()
        let result = SceneDynamicParticleValues(
            alpha: scalar(.alpha), size: scalar(.size), lifetime: scalar(.lifetime),
            rate: scalar(.rate), speed: scalar(.speed), count: scalar(.count),
            normalizedColor: color
        )
        return result.alpha == nil && result.size == nil && result.lifetime == nil
            && result.rate == nil && result.speed == nil && result.count == nil
            && result.normalizedColor == nil ? nil : result
    }

    nonisolated func particleBrightness(layerID: Int, isBound: Bool) -> Double? {
        guard isBound, case let .scalar(value)? = self[.particle(layerID: layerID, field: .brightness)]?.value
        else { return nil }
        return value
    }

    nonisolated func hasSameValuePayload(as other: SceneDynamicSnapshot) -> Bool {
        guard values.count == other.values.count else { return false }
        return values.allSatisfy { target, resolved in
            other.values[target]?.value == resolved.value
        }
    }

    nonisolated func replacingIdentity(
        frameIndex: UInt64,
        generation: UInt64
    ) -> SceneDynamicSnapshot {
        SceneDynamicSnapshot(
            frameIndex: frameIndex,
            generation: generation,
            values: values,
            authoredValues: authoredValues,
            userPropertyNumericRanges: userPropertyNumericRanges,
            dynamicTransformLayerIDs: dynamicTransformLayerIDs,
            particleLayersWithValues: particleLayersWithValues
        )
    }

    /// Same-frame overlays preserve the authored lanes and their derived indices.
    fileprivate nonisolated func replacingResolvedValues(
        frameIndex: UInt64,
        generation: UInt64,
        values: [SceneDynamicTarget: SceneDynamicResolvedValue],
        dynamicTransformLayerIDs: Set<Int>,
        addedDefinitions: [SceneDynamicTargetDefinition] = []
    ) -> SceneDynamicSnapshot {
        var authoredValues = self.authoredValues
        var userPropertyNumericRanges = self.userPropertyNumericRanges
        var particleLayersWithValues = self.particleLayersWithValues
        for definition in addedDefinitions {
            if case let .particle(layerID, _) = definition.target { particleLayersWithValues.insert(layerID) }
            authoredValues[definition.target] = definition.authoredValue
            userPropertyNumericRanges[definition.target] = definition.userPropertyNumericRange
        }
        return SceneDynamicSnapshot(
            frameIndex: frameIndex,
            generation: generation,
            values: values,
            authoredValues: authoredValues,
            userPropertyNumericRanges: userPropertyNumericRanges,
            dynamicTransformLayerIDs: dynamicTransformLayerIDs,
            particleLayersWithValues: particleLayersWithValues
        )
    }

    fileprivate nonisolated func resolvedValuesForPreparation()
        -> [SceneDynamicTarget: SceneDynamicResolvedValue] {
        values
    }

    /// A scoped refresh cannot silently adopt a new schema while retaining
    /// unrelated resolved values and metadata from the accepted publication.
    fileprivate nonisolated func matchesPreparedSchema(
        _ index: SceneDynamicSnapshotDefinitionIndex
    ) -> Bool {
        index.authoredDiagnostics.isEmpty
            && authoredValues == index.authoredValueLanes
            && userPropertyNumericRanges == index.userPropertyNumericRanges
            && values.count == index.authoredValues.count
            && values.allSatisfy { target, resolved in
                index.definitionsByTarget[target]?.valueType == resolved.value.valueType
            }
    }

    nonisolated static func empty(
        frameIndex: UInt64,
        generation: UInt64 = 0
    ) -> SceneDynamicSnapshot {
        SceneDynamicSnapshot(
            frameIndex: frameIndex, generation: generation,
            values: [:], authoredValues: [:], userPropertyNumericRanges: [:],
            dynamicTransformLayerIDs: [], particleLayersWithValues: []
        )
    }

    fileprivate nonisolated init(
        frameIndex: UInt64,
        generation: UInt64,
        values: [SceneDynamicTarget: SceneDynamicResolvedValue],
        authoredValues: [SceneDynamicTarget: SceneDynamicValue],
        userPropertyNumericRanges:
            [SceneDynamicTarget: ClosedRange<Double>],
        dynamicTransformLayerIDs: Set<Int>, particleLayersWithValues: Set<Int>
    ) {
        self.particleLayersWithValues = particleLayersWithValues
        self.frameIndex = frameIndex
        self.generation = generation
        self.values = values
        self.authoredValues = authoredValues
        self.userPropertyNumericRanges = userPropertyNumericRanges
        self.dynamicTransformLayerIDs = dynamicTransformLayerIDs
    }
}

nonisolated struct SceneDynamicSnapshotDiagnostic: Equatable, Sendable {
    nonisolated enum Code: String, Equatable, Sendable {
        case duplicateDefinition
        case authoredTypeMismatch
        case unknownTarget
        case valueTypeMismatch
        case nonFiniteValue
        case valueOutOfRange
        case userPropertyValueOutOfRange
    }

    let code: Code
    let target: SceneDynamicTarget
    let source: SceneDynamicSource
}

nonisolated private extension SceneDynamicTargetDefinition {
    nonisolated var authoredDiagnostic: SceneDynamicSnapshotDiagnostic? {
        let code: SceneDynamicSnapshotDiagnostic.Code
        if authoredValue.valueType != valueType {
            code = .authoredTypeMismatch
        } else if !authoredValue.isFinite {
            code = .nonFiniteValue
        } else if !target.acceptsRepresentableValue(authoredValue) {
            code = .valueOutOfRange
        } else {
            return nil
        }
        return .init(code: code, target: target, source: .authored)
    }
}

/// Launch/revision-stable projection of dynamic target definitions.
///
/// The definition list is authored topology.  Building its target index and
/// validating authored values is therefore preparation work; frame updates
/// should only apply the current user/timeline/SceneScript values to this
/// immutable projection.
nonisolated struct SceneDynamicSnapshotDefinitionIndex: Sendable {
    fileprivate let definitionsByTarget:
        [SceneDynamicTarget: SceneDynamicTargetDefinition]
    fileprivate let authoredValues:
        [SceneDynamicTarget: SceneDynamicResolvedValue]
    fileprivate let authoredValueLanes:
        [SceneDynamicTarget: SceneDynamicValue]
    fileprivate let userPropertyNumericRanges:
        [SceneDynamicTarget: ClosedRange<Double>]
    fileprivate let dynamicTransformLayerIDs: Set<Int>
    fileprivate let authoredDiagnostics: [SceneDynamicSnapshotDiagnostic]
    fileprivate let particleLayersWithValues: Set<Int>

    nonisolated func contains(_ target: SceneDynamicTarget) -> Bool {
        definitionsByTarget[target] != nil
    }

    fileprivate init(definitions: [SceneDynamicTargetDefinition]) {
        var definitionsByTarget: [
            SceneDynamicTarget: SceneDynamicTargetDefinition
        ] = [:]
        var duplicateTargets: Set<SceneDynamicTarget> = []
        for definition in definitions {
            if definitionsByTarget[definition.target] != nil {
                duplicateTargets.insert(definition.target)
            } else {
                definitionsByTarget[definition.target] = definition
            }
        }

        var authoredValues: [
            SceneDynamicTarget: SceneDynamicResolvedValue
        ] = [:]
        var authoredValueLanes: [
            SceneDynamicTarget: SceneDynamicValue
        ] = [:]
        var userPropertyNumericRanges: [
            SceneDynamicTarget: ClosedRange<Double>
        ] = [:]
        var dynamicTransformLayerIDs: Set<Int> = []
        var authoredDiagnostics: [SceneDynamicSnapshotDiagnostic] = []
        var particleLayersWithValues: Set<Int> = []
        for definition in definitions where
            !duplicateTargets.contains(definition.target) {
            if let diagnostic = definition.authoredDiagnostic {
                authoredDiagnostics.append(diagnostic)
                continue
            }
            authoredValues[definition.target] = .init(
                value: definition.authoredValue,
                source: .authored
            )
            authoredValueLanes[definition.target] = definition.authoredValue
            if case let .particle(layerID, _) = definition.target { particleLayersWithValues.insert(layerID) }
            if let range = definition.userPropertyNumericRange {
                userPropertyNumericRanges[definition.target] = range
            }
            if definition.valueType == .vector3, let layerID = definition.target.transformLayerID {
                dynamicTransformLayerIDs.insert(layerID)
            }
        }

        for target in duplicateTargets {
            authoredDiagnostics.append(.init(
                code: .duplicateDefinition,
                target: target,
                source: .authored
            ))
        }
        self.definitionsByTarget = definitionsByTarget
        self.authoredValues = authoredValues
        self.authoredValueLanes = authoredValueLanes
        self.userPropertyNumericRanges = userPropertyNumericRanges
        self.dynamicTransformLayerIDs = dynamicTransformLayerIDs
        self.authoredDiagnostics = authoredDiagnostics
        self.particleLayersWithValues = particleLayersWithValues
    }
}

nonisolated struct SceneDynamicSnapshotResolution: Equatable, Sendable {
    let snapshot: SceneDynamicSnapshot
    let diagnostics: [SceneDynamicSnapshotDiagnostic]
}

nonisolated struct SceneDynamicSnapshotResolver {
    nonisolated static func prepare(
        definitions: [SceneDynamicTargetDefinition]
    ) -> SceneDynamicSnapshotDefinitionIndex {
        SceneDynamicSnapshotDefinitionIndex(definitions: definitions)
    }

    /// Resolves only the explicitly replaced targets against their prepared
    /// authored seeds. Unselected values, sources and authored metadata remain
    /// the accepted base. Lower-priority lanes must be supplied explicitly,
    /// since the winning value cannot reconstruct a lane hidden by SceneScript.
    nonisolated func resolveScoped(
        replacing targets: Set<SceneDynamicTarget>,
        index: SceneDynamicSnapshotDefinitionIndex,
        base: SceneDynamicSnapshot,
        userValues: [SceneDynamicTarget: SceneDynamicValue] = [:],
        timelineValues: [SceneDynamicTarget: SceneDynamicValue] = [:],
        sceneScriptValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
    ) -> SceneDynamicSnapshotResolution? {
        guard base.matchesPreparedSchema(index),
              targets.allSatisfy({ index.authoredValues[$0] != nil }),
              userValues.keys.allSatisfy(targets.contains),
              timelineValues.keys.allSatisfy(targets.contains),
              sceneScriptValues.keys.allSatisfy(targets.contains) else { return nil }

        var resolved = base.resolvedValuesForPreparation()
        var affectedTransformLayerIDs: Set<Int> = []
        for target in targets {
            resolved[target] = index.authoredValues[target]
            if let id = target.transformLayerID { affectedTransformLayerIDs.insert(id) }
        }
        var diagnostics: [SceneDynamicSnapshotDiagnostic] = []
        apply(userValues, source: .userProperty, definitions: index.definitionsByTarget,
              resolved: &resolved, diagnostics: &diagnostics)
        apply(timelineValues, source: .timeline, definitions: index.definitionsByTarget,
              resolved: &resolved, diagnostics: &diagnostics)
        apply(sceneScriptValues, source: .sceneScript, definitions: index.definitionsByTarget,
              resolved: &resolved, diagnostics: &diagnostics)

        var dynamicTransformLayerIDs = base.dynamicTransformLayerIDsForFrame
        if !affectedTransformLayerIDs.isEmpty {
            dynamicTransformLayerIDs.subtract(affectedTransformLayerIDs)
            dynamicTransformLayerIDs.formUnion(Self.dynamicTransformLayerIDs(
                in: resolved,
                candidates: index.dynamicTransformLayerIDs.intersection(affectedTransformLayerIDs)
            ))
        }
        return SceneDynamicSnapshotResolution(
            snapshot: base.replacingResolvedValues(
                frameIndex: base.frameIndex,
                generation: base.generation,
                values: resolved,
                dynamicTransformLayerIDs: dynamicTransformLayerIDs
            ),
            diagnostics: Self.orderedDiagnostics(diagnostics)
        )
    }

    nonisolated func resolve(
        frameIndex: UInt64,
        generation: UInt64,
        definitions: [SceneDynamicTargetDefinition],
        userValues: [SceneDynamicTarget: SceneDynamicValue] = [:],
        timelineValues: [SceneDynamicTarget: SceneDynamicValue] = [:],
        sceneScriptValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
    ) -> SceneDynamicSnapshotResolution {
        resolve(
            frameIndex: frameIndex,
            generation: generation,
            index: Self.prepare(definitions: definitions),
            userValues: userValues,
            timelineValues: timelineValues,
            sceneScriptValues: sceneScriptValues
        )
    }

    nonisolated func resolve(
        frameIndex: UInt64,
        generation: UInt64,
        index: SceneDynamicSnapshotDefinitionIndex,
        userValues: [SceneDynamicTarget: SceneDynamicValue] = [:],
        timelineValues: [SceneDynamicTarget: SceneDynamicValue] = [:],
        sceneScriptValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
    ) -> SceneDynamicSnapshotResolution {
        var diagnostics = index.authoredDiagnostics
        var resolved = index.authoredValues

        apply(
            userValues,
            source: .userProperty,
            definitions: index.definitionsByTarget,
            resolved: &resolved,
            diagnostics: &diagnostics
        )
        apply(
            timelineValues,
            source: .timeline,
            definitions: index.definitionsByTarget,
            resolved: &resolved,
            diagnostics: &diagnostics
        )
        apply(
            sceneScriptValues,
            source: .sceneScript,
            definitions: index.definitionsByTarget,
            resolved: &resolved,
            diagnostics: &diagnostics
        )

        let orderedDiagnostics = Self.orderedDiagnostics(diagnostics)
        return SceneDynamicSnapshotResolution(
            snapshot: SceneDynamicSnapshot(
                frameIndex: frameIndex,
                generation: generation,
                values: resolved,
                authoredValues: index.authoredValueLanes,
                userPropertyNumericRanges: index.userPropertyNumericRanges,
                dynamicTransformLayerIDs: Self.fullTransformLayerIDs(
                    in: resolved, candidates: index.dynamicTransformLayerIDs,
                    user: userValues, timeline: timelineValues, script: sceneScriptValues
                ),
                particleLayersWithValues: index.particleLayersWithValues
            ),
            diagnostics: orderedDiagnostics
        )
    }

    /// Applies same-frame Timeline commands and SceneScript results to a resolved
    /// authored/user/timeline snapshot.  This keeps the typed producer lane
    /// shared with VM input while avoiding a second pass over every authored
    /// definition on the ordinary frame path.  Validation and diagnostics for
    /// the new producer remain identical to the full resolver.
    nonisolated func resolve(
        frameIndex: UInt64,
        generation: UInt64,
        index: SceneDynamicSnapshotDefinitionIndex,
        base: SceneDynamicSnapshotResolution,
        timelineValues: [SceneDynamicTarget: SceneDynamicValue] = [:],
        sceneScriptValues: [SceneDynamicTarget: SceneDynamicValue],
        candidateDefinitions: [SceneDynamicTarget: SceneDynamicTargetDefinition] = [:]
    ) -> SceneDynamicSnapshotResolution {
        var diagnostics = base.diagnostics
        var resolved = base.snapshot.resolvedValuesForPreparation()
        apply(
            timelineValues,
            preservingHigherPriority: true,
            source: .timeline,
            definitions: index.definitionsByTarget,
            resolved: &resolved,
            diagnostics: &diagnostics
        )
        let addedDefinitions = apply(
            sceneScriptValues,
            source: .sceneScript,
            definitions: index.definitionsByTarget,
            resolved: &resolved,
            diagnostics: &diagnostics,
            candidateDefinitions: candidateDefinitions
        )
        var transformLayers = index.dynamicTransformLayerIDs
        for definition in addedDefinitions where definition.valueType == .vector3 {
            if let layerID = definition.target.transformLayerID { transformLayers.insert(layerID) }
        }
        let orderedDiagnostics = Self.orderedDiagnostics(diagnostics)
        return SceneDynamicSnapshotResolution(
            snapshot: base.snapshot.replacingResolvedValues(
                frameIndex: frameIndex,
                generation: generation,
                values: resolved,
                dynamicTransformLayerIDs: Self.dynamicTransformLayerIDs(
                    in: resolved,
                    candidates: transformLayers
                ),
                addedDefinitions: addedDefinitions
            ),
            diagnostics: orderedDiagnostics
        )
    }

    /// Only a full projection starts from authored seeds. When producers are
    /// sparse, inspect their final winners. Near parity a dense pass is cheaper.
    private nonisolated static func fullTransformLayerIDs(
        in resolved: [SceneDynamicTarget: SceneDynamicResolvedValue], candidates: Set<Int>,
        user: [SceneDynamicTarget: SceneDynamicValue],
        timeline: [SceneDynamicTarget: SceneDynamicValue],
        script: [SceneDynamicTarget: SceneDynamicValue]
    ) -> Set<Int> {
        guard !candidates.isEmpty else { return [] }
        guard user.count + timeline.count + script.count <= candidates.count / 2 else {
            return dynamicTransformLayerIDs(in: resolved, candidates: candidates)
        }
        var active: Set<Int> = []
        func collect(_ values: [SceneDynamicTarget: SceneDynamicValue]) {
            for target in values.keys {
                guard let id = target.transformLayerID, isDynamicVector3(resolved[target]) else { continue }
                active.insert(id)
            }
        }
        collect(user)
        collect(timeline)
        collect(script)
        return active
    }

    private nonisolated static func isDynamicVector3(_ resolved: SceneDynamicResolvedValue?) -> Bool {
        guard let resolved, resolved.source != .authored else { return false }
        return resolved.value.valueType == .vector3 && resolved.value.isFinite
    }

    private nonisolated static func dynamicTransformLayerIDs(
        in values: [SceneDynamicTarget: SceneDynamicResolvedValue],
        candidates: Set<Int>
    ) -> Set<Int> {
        candidates.filter { layerID in
            func hasDynamicValue(_ field: SceneDynamicLayerField) -> Bool {
                isDynamicVector3(values[.layer(layerID: layerID, field: field)])
            }
            return hasDynamicValue(.origin)
                || hasDynamicValue(.scale)
                || hasDynamicValue(.angles)
        }
    }

    /// Diagnostics are a product-side safety signal, but the ordinary valid
    /// frame has none. Preserve the existing deterministic ordering only when
    /// there is work to order, rather than sorting an empty/singleton array on
    /// every resolution.
    private nonisolated static func orderedDiagnostics(
        _ diagnostics: [SceneDynamicSnapshotDiagnostic]
    ) -> [SceneDynamicSnapshotDiagnostic] {
        guard diagnostics.count > 1 else { return diagnostics }
        return diagnostics.sorted {
            ($0.source.priority, $0.target.sortKey, $0.code.rawValue)
                < ($1.source.priority, $1.target.sortKey, $1.code.rawValue)
        }
    }

    @discardableResult
    private nonisolated func apply(
        _ values: [SceneDynamicTarget: SceneDynamicValue],
        preservingHigherPriority: Bool = false,
        source: SceneDynamicSource,
        definitions: [SceneDynamicTarget: SceneDynamicTargetDefinition],
        resolved: inout [SceneDynamicTarget: SceneDynamicResolvedValue],
        diagnostics: inout [SceneDynamicSnapshotDiagnostic],
        candidateDefinitions: [SceneDynamicTarget: SceneDynamicTargetDefinition] = [:]
    ) -> [SceneDynamicTargetDefinition] {
        var addedDefinitions: [SceneDynamicTargetDefinition] = []
        for (target, value) in values {
            var slot = resolved.index(forKey: target)
            if preservingHigherPriority, let slot,
               resolved.values[slot].source.priority > source.priority { continue }
            let definition: SceneDynamicTargetDefinition
            if let prepared = definitions[target] {
                guard slot != nil else { continue }
                definition = prepared
            } else if let candidate = candidateDefinitions[target] {
                if let diagnostic = candidate.authoredDiagnostic {
                    diagnostics.append(diagnostic)
                    continue
                }
                slot = nil // Never carry an index across candidate insertion.
                resolved[target] = .init(value: candidate.authoredValue, source: .authored)
                addedDefinitions.append(candidate)
                definition = candidate
            } else {
                diagnostics.append(.init(code: .unknownTarget, target: target, source: source))
                continue
            }
            guard value.valueType == definition.valueType else {
                diagnostics.append(.init(code: .valueTypeMismatch, target: target, source: source))
                continue
            }
            // Only a SceneScript Number may publish a non-finite value: the
            // official client applies NaN/-Infinity as invisible alpha and
            // +Infinity as opaque. Authored, user and Timeline lanes stay
            // strictly finite.
            guard value.isFinite
                    || source == .sceneScript && value.valueType == .scalar else {
                diagnostics.append(.init(code: .nonFiniteValue, target: target, source: source))
                continue
            }
            guard target.acceptsRepresentableValue(value) else {
                diagnostics.append(.init(code: .valueOutOfRange, target: target, source: source))
                continue
            }
            guard source != .userProperty
                    || definition.acceptsUserPropertyValue(value) else {
                diagnostics.append(.init(
                    code: .userPropertyValueOutOfRange,
                    target: target,
                    source: source
                ))
                continue
            }
            let winner = SceneDynamicResolvedValue(value: value, source: source)
            if let slot { resolved.values[slot] = winner }
            else { resolved[target] = winner }
        }
        return addedDefinitions
    }
}

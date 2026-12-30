import Foundation

/// Typed definitions and value projection for the existing topology transaction.
nonisolated extension SceneScriptDynamicLayerRuntime {
    static func overlayAuthoredTransforms(
        _ mutations: [SceneScriptLayerMutation],
        into values: inout [SceneDynamicTarget: SceneDynamicValue],
        cameraOriginInputLayerID: Int?
    ) {
        for mutation in mutations where !mutation.isDynamic && mutation.kind == .upsert {
            if mutation.fields.contains(.origin) {
                values[authoredTransformTarget(layerID: mutation.layerID, field: .origin,
                    cameraOriginInputLayerID: cameraOriginInputLayerID)] = .vector3(mutation.origin.x, mutation.origin.y, mutation.origin.z)
            }
            if mutation.fields.contains(.scale) {
                values[.layer(layerID: mutation.layerID, field: .scale)] = .vector3(mutation.scale.x, mutation.scale.y, mutation.scale.z)
            }
            if mutation.fields.contains(.angles) {
                values[.layer(layerID: mutation.layerID, field: .angles)] = .vector3(mutation.angles.x, mutation.angles.y, mutation.angles.z)
            }
        }
    }

    static func dynamicValues(
        from mutation: SceneScriptLayerMutation,
        isText: Bool,
        includesContent: Bool
    ) -> [(SceneDynamicTarget, SceneDynamicValue)] {
        let id = mutation.layerID
        var values: [(SceneDynamicTarget, SceneDynamicValue)] = [
            (.layer(layerID: id, field: .origin),
             .vector3(mutation.origin.x, mutation.origin.y, mutation.origin.z)),
            (.layer(layerID: id, field: .scale),
             .vector3(mutation.scale.x, mutation.scale.y, mutation.scale.z)),
            (.layer(layerID: id, field: .angles),
             .vector3(mutation.angles.x, mutation.angles.y, mutation.angles.z)),
            (.layer(layerID: id, field: .visibility), .bool(mutation.visible)),
            (.layer(layerID: id, field: .solid), .bool(mutation.solid)),
            (.layer(layerID: id, field: .alpha), .scalar(mutation.alpha)),
            (.layer(layerID: id, field: .color),
             .vector3(mutation.color.x, mutation.color.y, mutation.color.z))]
        if let perspective = mutation.perspective {
            values.append((.layer(layerID: id, field: .perspective), .bool(perspective)))
        }
        if let imageAlignment = mutation.imageAlignment {
            values.append((.layer(layerID: id, field: .imageAlignment), .string(imageAlignment)))
        }
        if isText {
            values.append((.text(layerID: id, field: .font), .string(SceneTextDescriptor.normalizedPath(mutation.font) ?? "")))
            values.append((.text(layerID: id, field: .pointSize), .scalar(mutation.pointSize)))
            values.append((.text(layerID: id, field: .color),
                           .vector3(mutation.color.x, mutation.color.y, mutation.color.z)))
            if includesContent {
                values.append((.text(layerID: id, field: .content), .string(mutation.text)))
            }
        }
        return values
    }

    static func staticCameraDefinitions(
        for camera: SceneRenderDescriptor.CameraDescriptor
    ) -> [SceneDynamicTargetDefinition] {
        let native = camera.orthoWidth == nil && camera.orthoHeight == nil
        let vectors: [(SceneDynamicCameraField, [Float])] = [
            (.eye, native ? camera.eye : [0, 0, 0]),
            (.center, native ? camera.center : [0, 0, -1]),
            (.up, native ? camera.up : [0, 1, 0])]
        var definitions = vectors.compactMap { field, value -> SceneDynamicTargetDefinition? in
            guard value.count == 3 else { return nil }
            return .init(target: .camera(field), valueType: .vector3,
                authoredValue: .vector3(Double(value[0]), Double(value[1]), Double(value[2])))
        }
        definitions.append(.init(target: .camera(.zoom), valueType: .scalar, authoredValue: .scalar(1)))
        return definitions
    }

    /// The ABI bridge has typed the provided members. Keep source ownership in
    /// the effects bundle; camera targets never acquire a synthetic layer ID.
    static func applyCameraCommand(
        _ command: SceneScriptCameraCommand,
        to values: inout [SceneDynamicTarget: SceneDynamicValue]
    ) {
        if command.fields.contains(.eye) {
            values[.camera(.eye)] = .vector3(command.eye.x, command.eye.y, command.eye.z)
        }
        if command.fields.contains(.center) {
            values[.camera(.center)] = .vector3(command.center.x, command.center.y, command.center.z)
        }
        if command.fields.contains(.up) {
            values[.camera(.up)] = .vector3(command.up.x, command.up.y, command.up.z)
        }
        if command.fields.contains(.zoom) { values[.camera(.zoom)] = .scalar(command.zoom) }
    }

    static func layerID(
        for target: SceneDynamicTarget, cameraOriginInputLayerID: Int? = nil
    ) -> Int? {
        switch target {
        case let .layer(layerID, _), let .text(layerID, _), let .effectVisibility(layerID, _),
             let .effectConstant(layerID, _, _, _), let .materialConstant(layerID, _, _, _),
             let .particle(layerID, _), let .scriptInstanceProperty(layerID, _):
            layerID
        case .camera(.origin):
            cameraOriginInputLayerID
        default:
            nil
        }
    }

    static func authoredTransformTarget(
        layerID: Int, field: SceneDynamicLayerField, cameraOriginInputLayerID: Int?
    ) -> SceneDynamicTarget {
        field == .origin && layerID == cameraOriginInputLayerID
            ? .camera(.origin) : .layer(layerID: layerID, field: field)
    }

    /// Resource and size are fixed at birth; current values live in the typed map.
    static func dynamicTopologyChanged(
        currentOrder: [Int],
        currentLayers: [Int: SceneRenderDescriptor.Layer],
        candidateOrder: [Int],
        candidateLayers: [Int: SceneRenderDescriptor.Layer]
    ) -> Bool {
        currentOrder != candidateOrder || currentLayers.keys != candidateLayers.keys
    }

    static func initialAuthoredDefinitions(
        for layer: SceneRenderDescriptor.Layer
    ) -> [SceneDynamicTargetDefinition] {
        [
            .layer(layerID: layer.id, field: .origin),
            .layer(layerID: layer.id, field: .scale),
            .layer(layerID: layer.id, field: .angles),
            .layer(layerID: layer.id, field: .visibility),
        ].compactMap { definition(for: $0, layer: layer) }
    }

    static func ensureDefinition(
        for target: SceneDynamicTarget,
        layer: SceneRenderDescriptor.Layer,
        cameraOriginInputLayerID: Int? = nil,
        order: inout [SceneDynamicTarget],
        definitions: inout [SceneDynamicTarget: SceneDynamicTargetDefinition]
    ) {
        guard definitions[target] == nil,
              let definition = definition(for: target, layer: layer,
                  cameraOriginInputLayerID: cameraOriginInputLayerID) else {
            return
        }
        definitions[target] = definition
        order.append(target)
    }

    static func definition(
        for target: SceneDynamicTarget,
        layer: SceneRenderDescriptor.Layer,
        cameraOriginInputLayerID: Int? = nil
    ) -> SceneDynamicTargetDefinition? {
        switch target {
        case let .particle(layerID, .alpha) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .scalar,
                  authoredValue: .scalar(layer.particleInstanceOverride?.alpha?.value?.scalarValue ?? 1))
        case let .particle(layerID, .rate) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .scalar,
                  authoredValue: .scalar(layer.particleInstanceOverride?.rate?.value?.scalarValue ?? 1))
        case let .particle(layerID, .count) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .scalar,
                  authoredValue: .scalar(layer.particleInstanceOverride?.count?.value?.scalarValue ?? 1))
        case let .particle(layerID, .size) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .scalar,
                  authoredValue: .scalar(layer.particleInstanceOverride?.size?.value?.scalarValue ?? 1))
        case let .particle(layerID, .speed) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .scalar,
                  authoredValue: .scalar(layer.particleInstanceOverride?.speed?.value?.scalarValue ?? 1))
        case let .particle(layerID, .lifetime) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .scalar,
                  authoredValue: .scalar(layer.particleInstanceOverride?.lifetime?.value?.scalarValue ?? 1))
        case let .particle(layerID, .brightness) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .scalar,
                  authoredValue: .scalar(layer.particleInstanceOverride?.brightness?.value?.scalarValue ?? 1))
        case let .particle(layerID, .normalizedColor) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .vector3,
                  authoredValue: particleVector(layer.particleInstanceOverride?.normalizedColor?.value, fallback: 1))
        case let .particle(layerID, .controlPoint(index)) where layerID == layer.id && layer.contentKind == "particle":
            .init(target: target, valueType: .vector3,
                  authoredValue: particleVector(layer.particleInstanceOverride?.controlPoints[index]?.value, fallback: 0))
        case let .effectVisibility(layerID, effectIndex)
            where layerID == layer.id && layer.effects.indices.contains(effectIndex):
            .init(target: target, valueType: .bool, authoredValue: .bool(layer.effects[effectIndex].visible ?? true))
        case let .layer(layerID, .alpha) where layerID == layer.id:
            .init(target: target, valueType: .scalar, authoredValue: .scalar(layer.alpha ?? 1))
        case let .layer(layerID, .color) where layerID == layer.id:
            .init(target: target, valueType: .vector3,
                  authoredValue: vector3(layer.colorRGB, fallback: [1, 1, 1]))
        case let .layer(layerID, .origin) where layerID == layer.id:
            .init(
                target: target, valueType: .vector3,
                authoredValue: vector3(layer.originXYZ, fallback: [0, 0, 0])
            )
        case .camera(.origin) where layer.id == cameraOriginInputLayerID:
            .init(target: target, valueType: .vector3,
                  authoredValue: vector3(layer.originXYZ, fallback: [0, 0, 0]))
        case let .layer(layerID, .scale) where layerID == layer.id:
            .init(
                target: target, valueType: .vector3,
                authoredValue: vector3(layer.scaleXYZ, fallback: [1, 1, 1])
            )
        case let .layer(layerID, .angles) where layerID == layer.id:
            .init(
                target: target, valueType: .vector3,
                authoredValue: vector3(layer.anglesXYZ, fallback: [0, 0, 0])
            )
        case let .layer(layerID, .imageAlignment) where layerID == layer.id && (layer.isImageRenderable || layer.textStyle != nil):
            .init(target: target, valueType: .string,
                  authoredValue: .string(layer.textStyle?.horizontalAlignment ?? layer.imageAlignment ?? "center"))
        case let .layer(layerID, .perspective) where layerID == layer.id:
            .init(target: target, valueType: .bool, authoredValue: .bool(layer.usesPerspective ?? false))
        case let .layer(layerID, .solid) where layerID == layer.id:
            .init(target: target, valueType: .bool, authoredValue: .bool(layer.solid ?? true))
        case let .layer(layerID, .visibility) where layerID == layer.id:
            .init(
                target: target, valueType: .bool,
                authoredValue: .bool(layer.visible ?? true)
            )
        case let .text(layerID, .content)
            where layerID == layer.id && layer.contentKind == "text"
                && layer.textStyle != nil:
            .init(
                target: target, valueType: .string,
                authoredValue: .string(layer.text ?? "")
            )
        case let .text(layerID, .font)
            where layerID == layer.id && layer.contentKind == "text"
                && layer.textStyle != nil:
            .init(
                target: target, valueType: .string,
                authoredValue: .string(layer.textStyle?.fontPath ?? "")
            )
        case let .text(layerID, .color) where layerID == layer.id && layer.contentKind == "text":
            .init(target: target, valueType: .vector3,
                  authoredValue: vector3(layer.textStyle?.colorRGB, fallback: [1, 1, 1]))
        case let .text(layerID, .pointSize)
            where layerID == layer.id && layer.contentKind == "text"
                && layer.textStyle != nil:
            .init(
                target: target, valueType: .scalar,
                authoredValue: .scalar(Double(layer.textStyle?.pointSize ?? 32))
            )
        default:
            nil
        }
    }

    private static func particleVector(_ value: SceneParticleNumericValue?, fallback: Double) -> SceneDynamicValue {
        guard case let .vector(v)? = value, v.count == 3 else { return .vector3(fallback, fallback, fallback) }
        return .vector3(v[0], v[1], v[2])
    }

    static func vector3(
        _ values: [Float]?,
        fallback: [Double]
    ) -> SceneDynamicValue {
        let resolved = values?.map(Double.init) ?? fallback
        let padded = (0..<3).map { index in
            index < resolved.count ? resolved[index] : fallback[index]
        }
        return .vector3(padded[0], padded[1], padded[2])
    }
}


extension SceneScriptLayerMutation {
    nonisolated var particleValues: [(SceneDynamicTarget, SceneDynamicValue)] {
        var values: [(SceneDynamicTarget, SceneDynamicValue)] = []
        func add(_ field: SceneDynamicParticleField, _ value: SceneDynamicValue) {
            values.append((.particle(layerID: layerID, field: field), value))
        }
        if fields.contains(.particleAlpha) { add(.alpha, .scalar(particle.alpha)) }
        if fields.contains(.particleRate) { add(.rate, .scalar(particle.rate)) }
        if fields.contains(.particleCount) { add(.count, .scalar(particle.count)) }
        if fields.contains(.particleSize) { add(.size, .scalar(particle.size)) }
        if fields.contains(.particleSpeed) { add(.speed, .scalar(particle.speed)) }
        if fields.contains(.particleLifetime) { add(.lifetime, .scalar(particle.lifetime)) }
        if fields.contains(.particleBrightness) { add(.brightness, .scalar(particle.brightness)) }
        if fields.contains(.particleColorn) {
            let (x, y, z) = particle.colorn
            add(.normalizedColor, .vector3(x, y, z))
        }
        if !fields.intersection(.particlePoints).isEmpty {
            for index in 0..<8 where fields.contains(.point(index)) {
                let point = particle[point: index]
                add(.controlPoint(index), .vector3(point.x, point.y, point.z))
            }
        }
        return values
    }
}

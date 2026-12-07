import Foundation

nonisolated extension ScenePropertyBindingCompiler {
    nonisolated static func map(
        _ binding: SceneUserPropertyBinding,
        propertyKind: SceneUserPropertyKind?
    ) -> (
        target: SceneDynamicTarget,
        valueType: SceneDynamicValueType,
        propertyKind: SceneUserPropertyKind
    )? {
        if binding.reference.isConditional,
           propertyKind == .combo {
            switch binding.target {
            case let .scriptProperty(layerID, path)
                where layerID >= 0 && !path.isEmpty:
                guard case .bool? = binding.fallbackValue else { return nil }
                return (.scriptInstanceProperty(layerID: layerID, path: path), .bool, .combo)
            case let .layerVisibility(layerID) where layerID >= 0:
                return (
                    .layer(layerID: layerID, field: .visibility),
                    .bool,
                    .combo
                )
            default:
                if binding.target.acceptsConditionalBoolean,
                   let mapped = map(binding.target), mapped.valueType == .bool {
                    return (mapped.target, .bool, .combo)
                }
            }
        }
        switch binding.target {
        case let .layerVisibility(layerID) where layerID >= 0:
            return (.layer(layerID: layerID, field: .visibility), .bool, .bool)
        case let .shaderValue(layerID, effectIndex, passIndex, name, _):
            guard layerID >= 0, effectIndex >= 0, passIndex >= 0,
                  validShaderValueName(name),
                  let shape = shaderValueShape(
                      fallback: binding.fallbackValue,
                      propertyKind: propertyKind
                  ) else { return nil }
            return (
                .effectConstant(
                    layerID: layerID,
                    effectIndex: effectIndex,
                    passIndex: passIndex,
                    name: name
                ),
                shape.valueType,
                shape.propertyKind
            )
        case let .materialShaderValue(layerID, passIndex, name, materialPath):
            guard layerID >= 0, passIndex >= 0,
                  validShaderValueName(name),
                  let shape = shaderValueShape(
                      fallback: binding.fallbackValue,
                      propertyKind: propertyKind
                  ) else { return nil }
            return (
                .materialConstant(
                    layerID: layerID,
                    passIndex: passIndex,
                    name: name,
                    materialPath: (materialPath ?? "").replacingOccurrences(of: "\\", with: "/").localizedLowercase
                ),
                shape.valueType,
                shape.propertyKind
            )
        case let .scriptProperty(layerID, path):
                guard layerID >= 0, !path.isEmpty,
                      let shape = scriptPropertyShape(
                          fallback: binding.fallbackValue,
                          propertyKind: propertyKind
                      ) else { return nil }
                return (
                    .scriptInstanceProperty(layerID: layerID, path: path),
                    shape.valueType,
                    shape.propertyKind
                )
        default:
            return map(binding.target)
        }
    }

    nonisolated static func map(
        _ target: SceneUserPropertyBindingTarget
    ) -> (
        target: SceneDynamicTarget,
        valueType: SceneDynamicValueType,
        propertyKind: SceneUserPropertyKind
    )? {
        switch target {
        case let .layerAlpha(layerID):
            (.layer(layerID: layerID, field: .alpha), .scalar, .slider)
        case let .layerBrightness(layerID):
            (.layer(layerID: layerID, field: .brightness), .scalar, .slider)
        case let .layerScale(layerID):
            (.layer(layerID: layerID, field: .scale), .vector3, .slider)
        case let .scriptedLayerTransform(layerID, field):
            (.layer(layerID: layerID, field: field == .origin ? .origin : .scale), .vector3, .slider)
        case .cameraPathZoom:
            (.camera(.zoom), .scalar, .slider)
        case let .puppetAnimationVisibility(layerID, animationLayerID):
            (
                ScenePuppetAnimationPropertyTarget.visibility(
                    layerID: layerID,
                    animationLayerID: animationLayerID
                ),
                .bool,
                .bool
            )
        case let .layerColor(layerID):
            (.layer(layerID: layerID, field: .color), .vector3, .color)
        case let .lightIntensity(layerID):
            (.layer(layerID: layerID, field: .intensity), .scalar, .slider)
        case let .lightRadius(layerID):
            (.layer(layerID: layerID, field: .radius), .scalar, .slider)
        case let .text(layerID, field):
            switch field {
            case .content:
                (.text(layerID: layerID, field: .content), .string, .textInput)
            case .pointSize:
                (.text(layerID: layerID, field: .pointSize), .scalar, .slider)
            case .maxWidth:
                (.text(layerID: layerID, field: .maxWidth), .scalar, .slider)
            case .color:
                (.text(layerID: layerID, field: .color), .vector3, .color)
            }
        case let .particle(layerID, field):
            switch field {
            case .alpha: particleScalar(layerID, .alpha)
            case .size: particleScalar(layerID, .size)
            case .lifetime: particleScalar(layerID, .lifetime)
            case .rate: particleScalar(layerID, .rate)
            case .speed: particleScalar(layerID, .speed)
            case .count: particleScalar(layerID, .count)
            case .brightness: particleScalar(layerID, .brightness)
            case .normalizedColor:
                (.particle(layerID: layerID, field: .normalizedColor), .vector3, .color)
            case .color: nil
            }
        case let .scene(field):
            switch field {
            case "zoom": (.camera(.generalZoom), .scalar, .slider)
            case "clearcolor": (.scene(.clearColor), .vector3, .color)
            case "bloom": (.scene(.bloomEnabled), .bool, .bool)
            case "bloomstrength": (.scene(.bloomStrength), .scalar, .slider)
            case "bloomthreshold": (.scene(.bloomThreshold), .scalar, .slider)
            case "bloomtint": (.scene(.bloomTint), .vector3, .color)
            case "bloomhdrstrength": (.scene(.bloomHDRStrength), .scalar, .slider)
            case "bloomhdrthreshold": (.scene(.bloomHDRThreshold), .scalar, .slider)
            case "bloomhdrscatter": (.scene(.bloomHDRScatter), .scalar, .slider)
            case "bloomhdrfeather": (.scene(.bloomHDRFeather), .scalar, .slider)
            case "bloomhdriterations": (.scene(.bloomHDRIterations), .scalar, .slider)
            default: nil
            }
        case let .camera(field):
            switch field.localizedLowercase {
            case "cameraparallax": cameraBoolean(.parallaxEnabled)
            case "cameraparallaxamount": cameraScalar(.parallaxAmount)
            case "cameraparallaxdelay": cameraScalar(.parallaxDelay)
            case "cameraparallaxmouseinfluence":
                cameraScalar(.parallaxMouseInfluence)
            case "camerashake": cameraBoolean(.shakeEnabled)
            case "camerashakeamplitude": cameraScalar(.shakeAmplitude)
            case "camerashakeroughness": cameraScalar(.shakeRoughness)
            case "camerashakespeed": cameraScalar(.shakeSpeed)
            default: nil
            }
        case let .soundVolume(layerID):
            (.layer(layerID: layerID, field: .volume), .scalar, .slider)
        case let .effectVisibility(layerID, effectIndex, _)
            where layerID >= 0 && effectIndex >= 0:
            (
                .effectVisibility(layerID: layerID, effectIndex: effectIndex),
                .bool,
                .bool
            )
        case .scriptProperty, .materialShaderValue:
            nil
        default:
            nil
        }
    }

    private nonisolated static func scriptPropertyShape(
        fallback: SceneUserPropertyValue?,
        propertyKind: SceneUserPropertyKind?
    ) -> (
        valueType: SceneDynamicValueType,
        propertyKind: SceneUserPropertyKind
    )? {
        switch (propertyKind, fallback) {
        case (.slider, .number), (.slider, .bool): (.scalar, .slider)
        case (.bool, .bool): (.bool, .bool)
        case (.color, .string): (.vector3, .color)
        case let (.color, .number(value)) where value.isFinite: (.vector3, .color)
        case (.textInput, .string): (.string, .textInput)
        case (.text, .string): (.string, .text)
        case (.combo, .string): (.string, .combo)
        case (.sceneTexture, .string): (.string, .sceneTexture)
        default: nil
        }
    }

    private nonisolated static func shaderValueShape(
        fallback: SceneUserPropertyValue?,
        propertyKind: SceneUserPropertyKind?
    ) -> (
        valueType: SceneDynamicValueType,
        propertyKind: SceneUserPropertyKind
    )? {
        switch (propertyKind, fallback) {
        case (_, .number), (.slider, _):
            (.scalar, .slider)
        case (.color, _):
            (.vector3, .color)
        case let (_, .string(rawValue)) where scalarShaderFallback(rawValue) != nil:
            (.scalar, .slider)
        case let (_, .string(rawValue)) where
            (try? ScenePropertyBindingProgram.parseNumericVector(rawValue, componentCount: 2).get()) != nil:
            // Color and Slider were resolved above. No remaining property
            // kind is a live Vec2 producer; preserve only the authored value.
            (.vector2, .color)
        case (_, .string):
            (.vector3, .color)
        default:
            nil
        }
    }

    private nonisolated static func validShaderValueName(_ name: String) -> Bool {
        !name.isEmpty
            && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func scalarShaderFallback(
        _ rawValue: String,
        allowsSingleComponent: Bool = true
    ) -> Double? {
        let components = rawValue.split(whereSeparator: \Character.isWhitespace)
        guard components.count == 2 || (allowsSingleComponent && components.count == 1),
              let first = Double(components[0]),
              first.isFinite else { return nil }
        guard components.count == 2 else { return first }
        guard let second = Double(components[1]),
              second.isFinite,
              first.bitPattern == second.bitPattern else { return nil }
        return first
    }

    private nonisolated static func particleScalar(
        _ layerID: Int,
        _ field: SceneDynamicParticleField
    ) -> (SceneDynamicTarget, SceneDynamicValueType, SceneUserPropertyKind) {
        (.particle(layerID: layerID, field: field), .scalar, .slider)
    }

    private nonisolated static func cameraBoolean(
        _ field: SceneDynamicCameraField
    ) -> (SceneDynamicTarget, SceneDynamicValueType, SceneUserPropertyKind) {
        (.camera(field), .bool, .bool)
    }

    private nonisolated static func cameraScalar(
        _ field: SceneDynamicCameraField
    ) -> (SceneDynamicTarget, SceneDynamicValueType, SceneUserPropertyKind) {
        (.camera(field), .scalar, .slider)
    }
}

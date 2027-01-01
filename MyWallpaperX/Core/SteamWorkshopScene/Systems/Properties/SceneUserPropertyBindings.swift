import Foundation

nonisolated enum SceneUserPropertyPathComponent: Codable, Equatable, Hashable {
    case key(String)
    case index(Int)
}

nonisolated struct SceneUserPropertyPath: Codable, Equatable, Hashable, CustomStringConvertible {
    let components: [SceneUserPropertyPathComponent]

    nonisolated var description: String {
        components.reduce("$") { path, component in
            switch component {
            case let .key(key): return path + "." + key
            case let .index(index): return path + "[\(index)]"
            }
        }
    }
}

nonisolated enum SceneUserPropertyBindingTarget: Codable, Equatable, Hashable {
    nonisolated enum TextField: String, Codable {
        case content
        case pointSize
        case maxWidth
        case color
    }

    nonisolated enum TransformField: String, Codable { case origin, scale }

    nonisolated enum ParticleField: String, Codable {
        case alpha, size, lifetime, rate, speed, count, color, normalizedColor, brightness
    }

    case layerVisibility(layerID: Int)
    case puppetAnimationVisibility(layerID: Int, animationLayerID: Int)
    case layerAlpha(layerID: Int)
    case layerBrightness(layerID: Int)
    case layerScale(layerID: Int)
    case scriptedLayerTransform(layerID: Int, field: TransformField)
    case layerColor(layerID: Int)
    case lightIntensity(layerID: Int)
    case lightRadius(layerID: Int)
    case effectVisibility(layerID: Int, effectIndex: Int, effectPath: String?)
    case scene(field: String)
    case camera(field: String)
    case cameraPathZoom(layerID: Int)
    case text(layerID: Int, field: TextField)
    case particle(layerID: Int, field: ParticleField)
    case soundVolume(layerID: Int)
    case shaderValue(
        layerID: Int,
        effectIndex: Int,
        passIndex: Int,
        name: String,
        effectPath: String?
    )
    case materialShaderValue(
        layerID: Int,
        passIndex: Int,
        name: String,
        materialPath: String?
    )
    case scriptProperty(layerID: Int, path: [String])
    case unsupported(reason: String)

    nonisolated var acceptsConditionalBoolean: Bool {
        switch self {
        case .layerVisibility, .puppetAnimationVisibility, .effectVisibility, .scriptProperty:
            return true
        case let .camera(field):
            return field == "cameraparallax" || field == "camerashake"
        case let .scene(field):
            return field == "bloom"
        case .layerAlpha, .layerBrightness, .layerScale, .scriptedLayerTransform, .layerColor,
             .lightIntensity, .lightRadius, .text, .cameraPathZoom,
             .particle, .soundVolume, .shaderValue, .materialShaderValue,
             .unsupported:
            return false
        }
    }

    nonisolated var isUnsupported: Bool {
        if case .unsupported = self { return true }
        return false
    }
}

nonisolated struct SceneUserPropertyBindingReference: Codable, Equatable, Hashable {
    let key: String
    let condition: SceneUserPropertyValue?

    nonisolated var isConditional: Bool { condition != nil }
}

nonisolated struct SceneUserPropertyBinding: Codable, Equatable, Hashable {
    let reference: SceneUserPropertyBindingReference
    let fallbackValue: SceneUserPropertyValue?
    let path: SceneUserPropertyPath
    let target: SceneUserPropertyBindingTarget
    var hasUnspecifiedEffectSeed: Bool? = nil

    nonisolated func preservesAuthoredVisibility(
        propertyKind: SceneUserPropertyKind?
    ) -> Bool {
        guard let propertyKind, propertyKind != .bool, !reference.isConditional,
              case .bool? = fallbackValue else { return false }
        switch target {
        case .layerVisibility, .puppetAnimationVisibility, .effectVisibility: return true
        default: return false
        }
    }
}

nonisolated struct SceneUserPropertyBindingDiagnostic: Codable, Equatable, Hashable {
    nonisolated enum Kind: String, Codable {
        case malformedUserReference
        case unsupportedTarget
        case unsupportedConditionalTarget
        case missingEffectiveValue
    }

    let kind: Kind
    let path: SceneUserPropertyPath
    let propertyKey: String?
    let message: String
}

nonisolated struct SceneUserPropertyBindingReport {
    let bindings: [SceneUserPropertyBinding]
    let diagnostics: [SceneUserPropertyBindingDiagnostic]

    nonisolated var conditionalBindingCount: Int {
        bindings.filter(\.reference.isConditional).count
    }

    nonisolated var unsupportedBindings: [SceneUserPropertyBinding] {
        bindings.filter(\.target.isUnsupported)
    }
}

/// Shared structural contract for a SceneScript property that delegates its
/// value to the existing user-property snapshot. It consumes the provider
/// fields independently of editor metadata; runtime codecs use the same
/// contract for dynamic providers.
nonisolated struct SceneScriptUserPropertyInputDefinition: Equatable, Sendable {
    let userPropertyKey: String
    let fallback: SceneJSONValue
    let condition: SceneUserPropertyValue?
}

nonisolated enum SceneScriptUserPropertyInputContract {
    private static let maximumProviderDepth = 16

    static func dynamicInput(
        _ value: SceneJSONValue
    ) -> SceneScriptUserPropertyInputDefinition? {
        dynamicInput(value, depth: 0)
    }

    private static func dynamicInput(
        _ value: SceneJSONValue,
        depth: Int
    ) -> SceneScriptUserPropertyInputDefinition? {
        guard depth < maximumProviderDepth else { return nil }
        guard case let .object(wrapper) = value,
              let rawFallback = wrapper["value"],
              let fallback = primitiveFallback(rawFallback, depth: depth),
              let user = wrapper["user"] else { return nil }
        switch user {
        case let .string(key):
            guard validName(key) else { return nil }
            return .init(
                userPropertyKey: key, fallback: fallback, condition: nil
            )
        case .object:
            guard let reference = SceneScriptDynamicProviderHostContract
                    .conditionalReference(user),
                  let condition = userPropertyValue(reference.condition),
                  case .bool = fallback else { return nil }
            return .init(
                userPropertyKey: reference.key,
                fallback: fallback,
                condition: condition
            )
        default:
            return nil
        }
    }

    /// Repeated editor rebinding can preserve an older provider wrapper as the
    /// new wrapper's fallback. The outer provider remains the sole live owner;
    /// only the terminal primitive is retained as its safe authored fallback.
    private static func primitiveFallback(
        _ value: SceneJSONValue,
        depth: Int
    ) -> SceneJSONValue? {
        var value = value
        while case let .object(wrapper) = value,
              (wrapper["user"] == nil || wrapper["user"] == .null),
              let nested = wrapper["value"] {
            value = nested
        }
        if isPrimitive(value) { return value }
        return dynamicInput(value, depth: depth + 1)?.fallback
    }

    static func validName(_ value: String) -> Bool {
        !value.isEmpty && value != "__proto__" && value.utf8.count <= 256
    }

    private static func isPrimitive(_ value: SceneJSONValue) -> Bool {
        switch value {
        case let .number(number): number.isFinite
        case .bool, .string: true
        default: false
        }
    }

    fileprivate static func userPropertyValue(
        _ value: SceneJSONValue
    ) -> SceneUserPropertyValue? {
        switch value {
        case let .number(number) where number.isFinite: .number(number)
        case let .bool(value): .bool(value)
        case let .string(value): .string(value)
        default: nil
        }
    }
}

nonisolated struct SceneUserPropertyResolution {
    let root: [String: Any]
    let bindingReport: SceneUserPropertyBindingReport
    let diagnostics: [SceneUserPropertyBindingDiagnostic]
    let resolvedBindingCount: Int
    /// Paths whose startup value was applied or whose legal unconditional
    /// reference retained its authored fallback. This is not a dynamic claim.
    var startupValuePaths: Set<SceneUserPropertyPath> = []
}

nonisolated struct SceneUserPropertyBindingParser {
    nonisolated func parse(root: [String: Any]) -> SceneUserPropertyBindingReport {
        scan(root: root, effectiveValues: nil).bindingReport
    }

    nonisolated func scan(
        root: [String: Any],
        effectiveValues: [String: SceneUserPropertyValue]?,
        propertyKinds: [String: SceneUserPropertyKind] = [:]
    ) -> SceneUserPropertyResolution {
        var bindings: [SceneUserPropertyBinding] = []
        var bindingDiagnostics: [SceneUserPropertyBindingDiagnostic] = []
        var resolutionDiagnostics: [SceneUserPropertyBindingDiagnostic] = []
        var resolvedCount = 0
        var startupValuePaths: Set<SceneUserPropertyPath> = []
        var path: [SceneUserPropertyPathComponent] = []

        // Return only edited containers so all untouched authored subtrees survive
        // unchanged. Keep reporting and startup resolution independent: a
        // provider fallback may contain value wrappers not exposed as writers.
        func visit(_ value: Any, reporting: Bool) -> Any? {
            if let dictionary = value as? [String: Any] {
                var prepared: (reference: SceneUserPropertyBindingReference, target: SceneUserPropertyBindingTarget)?
                var retainedVisibility = false
                var ownsProviderFallback = false
                if dictionary["user"] != nil {
                    switch reference(in: dictionary) {
                    case .success(nil): break
                    case let .failure(error):
                        if reporting {
                            bindingDiagnostics.append(.init(
                                kind: .malformedUserReference, path: .init(components: path), propertyKey: nil,
                                message: error == .invalidCondition ? String(localized: "The conditional binding value can’t be resolved.") : String(localized: "The user binding is missing a valid key.")
                            ))
                        }
                    case let .success(reference?):
                        let target = target(for: path, root: root)
                        prepared = (reference, target)
                        if reporting {
                            let binding = makeBinding(dictionary, path: .init(components: path),
                                reference: reference, target: target, diagnostics: &bindingDiagnostics)
                            bindings.append(binding.value)
                            ownsProviderFallback = binding.ownsProviderFallback
                            retainedVisibility = binding.value.preservesAuthoredVisibility(
                                propertyKind: propertyKinds[reference.key])
                        }
                    }
                }
                var updated: [String: Any]?
                for (key, child) in dictionary {
                    if Self.skipsInactiveParticleBrightness(key, under: path, root: root) { continue }
                    let reportChild = reporting && !(ownsProviderFallback && key == "value")
                    if !reportChild && effectiveValues == nil { continue }
                    path.append(.key(key))
                    let edit = visit(child, reporting: reportChild)
                    path.removeLast()
                    if let edit {
                        if updated == nil { updated = dictionary }
                        updated?[key] = edit
                    }
                }
                guard let effectiveValues, let (reference, target) = prepared,
                      !retainedVisibility else { return updated }
                // Scripted transforms read the effective value on their typed lane.
                if case .scriptedLayerTransform = target { return updated }
                let propertyPath = SceneUserPropertyPath(components: path)
                guard let effectiveValue = effectiveValues[reference.key] else {
                    if reference.condition == nil { startupValuePaths.insert(propertyPath) }
                    resolutionDiagnostics.append(.init(
                        kind: .missingEffectiveValue, path: propertyPath, propertyKey: reference.key,
                        message: String(localized: "The property has no definition or effective override; the wrapper default is kept.")
                    ))
                    return updated
                }
                if let condition = reference.condition {
                    guard target.acceptsConditionalBoolean else { return updated }
                    if updated == nil { updated = dictionary }
                    updated?["value"] = effectiveValue.matches(condition)
                } else {
                    if updated == nil { updated = dictionary }
                    updated?["value"] = effectiveValue.foundationValue
                }
                startupValuePaths.insert(propertyPath)
                resolvedCount += 1
                return updated
            }
            if let array = value as? [Any] {
                var updated: [Any]?
                for (index, child) in array.enumerated() {
                    path.append(.index(index))
                    let edit = visit(child, reporting: reporting)
                    path.removeLast()
                    if let edit {
                        if updated == nil { updated = array }
                        updated?[index] = edit
                    }
                }
                return updated
            }
            return nil
        }

        let resolved = visit(root, reporting: true) as? [String: Any] ?? root
        // Resolution follows source iteration for fallback diagnostics. Preserve
        // the parser's separate sorted-key preorder only on collected paths.
        func pathPrecedes(_ lhs: SceneUserPropertyPath, _ rhs: SceneUserPropertyPath) -> Bool {
            lhs.components.lexicographicallyPrecedes(rhs.components) { lhs, rhs in
                switch (lhs, rhs) {
                case let (.key(a), .key(b)): a < b
                case let (.index(a), .index(b)): a < b
                case (.key, .index): true
                case (.index, .key): false
                }
            }
        }
        bindings.sort { pathPrecedes($0.path, $1.path) }
        bindingDiagnostics.sort { pathPrecedes($0.path, $1.path) }
        return .init(root: resolved,
            bindingReport: .init(bindings: bindings, diagnostics: bindingDiagnostics),
            diagnostics: bindingDiagnostics + resolutionDiagnostics,
            resolvedBindingCount: resolvedCount, startupValuePaths: startupValuePaths)
    }

    nonisolated func reference(
        in dictionary: [String: Any]
    ) -> Result<SceneUserPropertyBindingReference?, ReferenceError> {
        guard let rawUser = dictionary["user"] else { return .success(nil) }
        if rawUser is NSNull { return .success(nil) }
        if let key = Self.trimmedString(rawUser as? String) {
            return .success(SceneUserPropertyBindingReference(key: key, condition: nil))
        }
        guard let object = rawUser as? [String: Any],
              let key = Self.trimmedString(object["name"] as? String) else {
            return .failure(.invalidShape)
        }
        guard let rawCondition = object["condition"], !(rawCondition is NSNull) else {
            return .success(SceneUserPropertyBindingReference(key: key, condition: nil))
        }
        guard let condition = SceneUserPropertyValue.parse(rawCondition) else {
            return .failure(.invalidCondition)
        }
        return .success(SceneUserPropertyBindingReference(key: key, condition: condition))
    }

    nonisolated func target(
        for components: [SceneUserPropertyPathComponent],
        root: [String: Any]
    ) -> SceneUserPropertyBindingTarget {
        if components.count == 2,
           Self.key(components[0]) == "general",
           Self.key(components[1]) == "zoom" {
            guard let general = root["general"] as? [String: Any],
                  let wrapper = general["zoom"] as? [String: Any],
                  Set(wrapper.keys) == ["user", "value"],
                  let projection = general["orthogonalprojection"] as? [String: Any],
                  let width = SceneUserPropertyValue.parse(projection["width"])?.numberValue,
                  let height = SceneUserPropertyValue.parse(projection["height"])?.numberValue,
                  width.isFinite, height.isFinite, width > 0, height > 0,
                  !(root["objects"] as? [[String: Any]] ?? []).contains(where: { $0["camera"] != nil }) else {
                return .unsupported(reason: String(localized: "Scene zoom has no separate 2D camera input or has a conflicting dynamic source"))
            }
            return .scene(field: "zoom")
        }
        if components.count == 2,
           Self.key(components[0]) == "general",
           Self.key(components[1]) == "clearcolor" {
            guard let general = root["general"] as? [String: Any],
                  let wrapper = general["clearcolor"] as? [String: Any],
                  wrapper["script"] == nil || wrapper["script"] is NSNull,
                  wrapper["animation"] == nil || wrapper["animation"] is NSNull else {
                return .unsupported(reason: String(localized: "The clear color has conflicting dynamic sources"))
            }
            return .scene(field: "clearcolor")
        }
        if components.count == 2,
           Self.key(components[0]) == "general",
           let field = Self.key(components[1]),
           ["bloom", "bloomstrength", "bloomthreshold", "bloomtint",
            "bloomhdrstrength", "bloomhdrthreshold", "bloomhdrscatter",
            "bloomhdrfeather", "bloomhdriterations"].contains(field) {
            return .scene(field: field)
        }
        if components.count == 2,
           Self.key(components[0]) == "general",
           let field = Self.key(components[1]),
           field.hasPrefix("camera") {
            return .camera(field: field)
        }
        if components.count == 2,
           Self.key(components[0]) == "camera",
           let field = Self.key(components[1]) {
            return .camera(field: field)
        }
        guard components.count >= 3,
              Self.key(components[0]) == "objects",
              let objectIndex = Self.index(components[1]),
              let object = Self.object(at: objectIndex, root: root),
              let layerID = Self.integer(object["id"]) else {
            return .unsupported(reason: String(localized: "Unrecognized binding path"))
        }
        if components.count == 3, Self.key(components[2]) == "visible" {
            return .layerVisibility(layerID: layerID)
        }
        if components.count == 5,
           Self.key(components[2]) == "animationlayers",
           let animationLayerIndex = Self.index(components[3]),
           Self.key(components[4]) == "visible",
           let animationLayers = object["animationlayers"] as? [[String: Any]],
           animationLayers.indices.contains(animationLayerIndex),
           let animationLayerID = Self.integer(animationLayers[animationLayerIndex]["id"]) {
            return .puppetAnimationVisibility(
                layerID: layerID,
                animationLayerID: animationLayerID
            )
        }
        if components.count == 3, Self.key(components[2]) == "alpha" {
            return .layerAlpha(layerID: layerID)
        }
        if components.count == 3, Self.key(components[2]) == "brightness" {
            guard object["image"] != nil, object["text"] == nil,
                  let wrapper = object["brightness"] as? [String: Any],
                  wrapper["script"] == nil || wrapper["script"] is NSNull,
                  wrapper["animation"] == nil || wrapper["animation"] is NSNull else {
                return .unsupported(reason: String(localized: "Image brightness has an unsupported host or a conflicting dynamic source"))
            }
            return .layerBrightness(layerID: layerID)
        }
        if components.count == 3, object["camera"] == nil,
           let field = Self.key(components[2]), let wrapper = object[field] as? [String: Any],
           let transform = SceneScriptDynamicProviderHostContract.namedObjectTransformField(field, wrapper: wrapper) {
            return .scriptedLayerTransform(layerID: layerID, field: transform)
        }
        if components.count == 3, Self.key(components[2]) == "scale" {
            return .layerScale(layerID: layerID)
        }
        if components.count == 3, Self.key(components[2]) == "zoom",
           object["camera"] != nil, object["path"] != nil,
           let wrapper = object["zoom"] as? [String: Any],
           Set(wrapper.keys) == ["user", "value"] {
            return .cameraPathZoom(layerID: layerID)
        }
        if components.count == 3,
           Self.key(components[2]) == "intensity",
           let light = (object["light"] as? String)?.localizedLowercase,
           ["ldirectional", "lpoint", "point", "lspot", "ltube"].contains(light) {
            return .lightIntensity(layerID: layerID)
        }
        if components.count == 3,
           Self.key(components[2]) == "radius",
           let light = (object["light"] as? String)?.localizedLowercase,
           ["lpoint", "point", "ltube"].contains(light) {
            return .lightRadius(layerID: layerID)
        }
        if components.count == 3,
           Self.key(components[2]) == "volume",
           object["sound"] != nil {
            return .soundVolume(layerID: layerID)
        }
        if components.count == 3,
           Self.key(components[2]) == "color",
           object["text"] == nil {
            return .layerColor(layerID: layerID)
        }
        if components.count == 4,
           Self.key(components[2]) == "instanceoverride",
           let field = Self.key(components[3]),
           let override = object["instanceoverride"] as? [String: Any],
           let wrapper = override[field] as? [String: Any] {
            guard wrapper["script"] == nil || wrapper["script"] is NSNull,
                  wrapper["animation"] == nil || wrapper["animation"] is NSNull else {
                return .unsupported(reason: String(localized: "The particle instance override has conflicting dynamic sources"))
            }
            switch field {
            case "alpha": return .particle(layerID: layerID, field: .alpha)
            case "size": return .particle(layerID: layerID, field: .size)
            case "lifetime": return .particle(layerID: layerID, field: .lifetime)
            case "rate": return .particle(layerID: layerID, field: .rate)
            case "speed": return .particle(layerID: layerID, field: .speed)
            case "count": return .particle(layerID: layerID, field: .count)
            case "brightness": return .particle(layerID: layerID, field: .brightness)
            case "color": return .particle(layerID: layerID, field: .color)
            case "colorn": return .particle(layerID: layerID, field: .normalizedColor)
            default: break
            }
        }
        if components.count == 5,
           Self.key(components[2]) == "effects",
           let effectIndex = Self.index(components[3]),
           Self.key(components[4]) == "visible" {
            return .effectVisibility(
                layerID: layerID,
                effectIndex: effectIndex,
                effectPath: Self.effect(at: effectIndex, object: object)?["file"] as? String
            )
        }
        if components.count == 8,
           Self.key(components[2]) == "effects",
           let effectIndex = Self.index(components[3]),
           Self.key(components[4]) == "passes",
           let passIndex = Self.index(components[5]),
           Self.key(components[6]) == "constantshadervalues",
           let name = Self.key(components[7]) {
            return .shaderValue(
                layerID: layerID,
                effectIndex: effectIndex,
                passIndex: passIndex,
                name: name,
                effectPath: Self.effect(at: effectIndex, object: object)?["file"] as? String
            )
        }
        if components.count == 3, object["text"] != nil {
            switch Self.key(components[2]) {
            case "text": return .text(layerID: layerID, field: .content)
            case "pointsize": return .text(layerID: layerID, field: .pointSize)
            case "maxwidth":
                guard object["text"] is String || object["text"] is [String: Any],
                      object["limitwidth"] as? Bool == true,
                      let wrapper = object["maxwidth"] as? [String: Any],
                      wrapper["script"] == nil || wrapper["script"] is NSNull,
                      wrapper["animation"] == nil || wrapper["animation"] is NSNull else {
                    return .unsupported(reason: String(localized: "Text width isn’t fixed and enabled, or it has conflicting dynamic sources"))
                }
                return .text(layerID: layerID, field: .maxWidth)
            case "color": return .text(layerID: layerID, field: .color)
            default: break
            }
        }
        if components.count >= 5,
           Self.key(components[components.count - 2]) == "scriptproperties",
           let propertyName = Self.key(components[components.count - 1]),
           SceneScriptUserPropertyInputContract.validName(propertyName),
           let wrapper = Self.value(
               at: Array(components.dropLast(2)),
               root: root
           ) as? [String: Any],
           let host = Self.sceneScriptHostKind(
               Array(components.dropLast(2)), object: object
           ),
           SceneScriptDynamicProviderHostContract.supports(
               wrapper,
               host: host
           ),
           let source = wrapper["script"] as? String,
           !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let properties = wrapper["scriptproperties"] as? [String: Any],
           let rawInput = properties[propertyName],
           let input = SceneJSONValue(jsonObject: rawInput),
           SceneScriptUserPropertyInputContract.dynamicInput(input) != nil {
            return .scriptProperty(
                layerID: layerID,
                path: SceneScriptPropertyTargetPath.encoded(components)
            )
        }
        return .unsupported(reason: String(localized: "The core layer hasn’t classified this binding target"))
    }

    nonisolated enum ReferenceError: Error {
        case invalidShape
        case invalidCondition
    }

    nonisolated static func skipsInactiveParticleBrightness(
        _ key: String, under path: [SceneUserPropertyPathComponent], root: [String: Any]
    ) -> Bool {
        guard key == "brightness", path.count == 3, path[0] == .key("objects"),
              index(path[1]) != nil, path[2] == .key("instanceoverride") else { return false }
        let general = root["general"] as? [String: Any]
        return !["hdr", "bloom"].allSatisfy { key in
            if let wrapper = general?[key] as? [String: Any] {
                return wrapper["value"] as? Bool == true || wrapper["user"] != nil
            }
            return general?[key] as? Bool == true
        }
    }

    private nonisolated func makeBinding(
        _ dictionary: [String: Any],
        path: SceneUserPropertyPath,
        reference: SceneUserPropertyBindingReference,
        target: SceneUserPropertyBindingTarget,
        diagnostics: inout [SceneUserPropertyBindingDiagnostic]
    ) -> (value: SceneUserPropertyBinding, ownsProviderFallback: Bool) {
        let fallbackValue: SceneUserPropertyValue?
        let ownsProviderFallback: Bool
        if case .scriptProperty = target,
           let rawInput = SceneJSONValue(jsonObject: dictionary),
           let input = SceneScriptUserPropertyInputContract.dynamicInput(rawInput),
           input.userPropertyKey == reference.key,
           input.condition == reference.condition {
            // The runtime input codec owns this exact nested-provider
            // contract too: outer key is live, terminal primitive is fallback.
            fallbackValue = SceneScriptUserPropertyInputContract.userPropertyValue(input.fallback)
            ownsProviderFallback = true
        } else {
            fallbackValue = SceneUserPropertyValue.parse(dictionary["value"])
            ownsProviderFallback = false
        }
        var binding = SceneUserPropertyBinding(
            reference: reference,
            fallbackValue: fallbackValue,
            path: path,
            target: target
        )
        if case .shaderValue = target, dictionary["user"] is String,
           dictionary["value"] == nil || dictionary["value"] is NSNull,
           dictionary["animation"] == nil, dictionary["script"] == nil,
           dictionary["scriptproperties"] == nil {
            binding.hasUnspecifiedEffectSeed = true
        }
        if case let .unsupported(reason) = target {
            diagnostics.append(.init(
                kind: .unsupportedTarget,
                path: path,
                propertyKey: reference.key,
                message: reason
            ))
        }
        if reference.isConditional, !target.acceptsConditionalBoolean {
            diagnostics.append(.init(
                kind: .unsupportedConditionalTarget,
                path: path,
                propertyKey: reference.key,
                message: String(localized: "Conditional bindings are evaluated only for Boolean targets such as visibility.")
            ))
        }
        return (binding, ownsProviderFallback)
    }

    private nonisolated static func object(
        at index: Int,
        root: [String: Any]
    ) -> [String: Any]? {
        guard let objects = root["objects"] as? [Any], objects.indices.contains(index) else { return nil }
        return objects[index] as? [String: Any]
    }

    private nonisolated static func effect(
        at index: Int,
        object: [String: Any]
    ) -> [String: Any]? {
        guard let effects = object["effects"] as? [Any], effects.indices.contains(index) else { return nil }
        return effects[index] as? [String: Any]
    }

    private nonisolated static func key(_ component: SceneUserPropertyPathComponent) -> String? {
        guard case let .key(value) = component else { return nil }
        return value
    }

    private nonisolated static func index(_ component: SceneUserPropertyPathComponent) -> Int? {
        guard case let .index(value) = component else { return nil }
        return value
    }

    private nonisolated static func integer(_ rawValue: Any?) -> Int? {
        SceneUserPropertyValue.parse(rawValue)?.numberValue.map(Int.init)
    }

    private nonisolated static func trimmedString(_ rawValue: String?) -> String? {
        guard let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private nonisolated static func value(
        at components: [SceneUserPropertyPathComponent],
        root: [String: Any]
    ) -> Any? {
        components.reduce(root as Any?) { value, component in
            switch component {
            case let .key(key):
                return (value as? [String: Any])?[key]
            case let .index(index):
                guard let values = value as? [Any], values.indices.contains(index) else {
                    return nil
                }
                return values[index]
            }
        }
    }

    private nonisolated static func sceneScriptHostKind(
        _ components: [SceneUserPropertyPathComponent], object: [String: Any]
    ) -> SceneScriptDynamicProviderHostContract.HostKind? {
        if components.count == 3,
           key(components[0]) == "objects", index(components[1]) != nil,
           let field = key(components[2]) {
            switch field {
            case "alpha": return .objectAlpha
            case "brightness", "fov": return .objectScalar
            case "radius":
                guard let light = (object["light"] as? String)?.localizedLowercase,
                      ["lpoint", "point", "ltube"].contains(light) else { return nil }
                return .objectScalar
            case "volume": return object["sound"] != nil ? .soundVolume : .objectScalar
            case "origin", "scale":
                return object["camera"] == nil ? .objectTransform : .objectVector
            case "angles", "color": return .objectVector
            case "backgroundcolor" where object["text"] != nil: return .objectVector
            case "visible": return .objectVisibility
            case "text": return .objectText
            default: return nil
            }
        }
        if components.count == 4,
           key(components[0]) == "objects", index(components[1]) != nil,
           key(components[2]) == "instanceoverride",
           let field = key(components[3]),
           ["alpha", "size", "lifetime", "rate", "speed", "count", "colorn"].contains(field) {
            return .particleValue
        }
        guard components.count == 8
            && key(components[0]) == "objects"
            && index(components[1]) != nil
            && key(components[2]) == "effects"
            && index(components[3]) != nil
            && key(components[4]) == "passes"
            && index(components[5]) != nil
            && key(components[6]) == "constantshadervalues"
            && key(components[7]) != nil else { return nil }
        return .passConstant
    }
}

/// Collision-free identity shared by property parsing and admitted SceneScript
/// owners. The encoded path is metadata only; current values stay in the one
/// surface-scoped property snapshot.
nonisolated enum SceneScriptPropertyTargetPath {
    static func encoded(
        _ components: [SceneUserPropertyPathComponent]
    ) -> [String] {
        components.map { component in
            switch component {
            case let .key(key): keyComponent(key)
            case let .index(index): indexComponent(index)
            }
        }
    }

    static func keyComponent(_ key: String) -> String {
        "k:\(key.utf8.count):\(key)"
    }

    static func indexComponent(_ index: Int) -> String {
        "i:\(index)"
    }
}

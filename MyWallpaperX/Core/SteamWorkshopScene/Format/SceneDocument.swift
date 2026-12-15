import Foundation
import CryptoKit

nonisolated struct SceneDocument {
    // Camera node from scene.json; defaults look along -Z with Y up.
    nonisolated struct CameraDescriptor: Codable {
        let eye: [Float]      // [x, y, z], default [0, 0, 0]
        let center: [Float]   // [x, y, z], default [0, 0, -1]
        let up: [Float]       // [x, y, z], default [0, 1, 0]
    }

    nonisolated struct SceneEffect: Identifiable {
        nonisolated struct Pass: Identifiable {
            let id: Int?
            /// Original authored pass object, retained beside the typed
            /// projection so future material/provider fields are not erased.
            let authoredValue: SceneJSONValue?
            let textures: [String]
            let textureSlots: [String?]
            let userTextureInputs: [SceneEffectTextureInput?]
            let combos: [String: Int]
            let constantShaderValues: [String: ShaderValue]
            let constantShaderValueKeys: [String]
        }

        let id: Int?
        let name: String?
        /// Original authored effect object, retained beside the typed
        /// projection for loss-preserving lowering and diagnostics.
        let authoredValue: SceneJSONValue?
        let file: String
        let visible: Bool?
        let passes: [Pass]
    }

    let sourcePath: String
    /// The authored document before user-property overrides are resolved.
    /// Typed fields below intentionally use the resolved projection, while
    /// this value remains available to later graph/provider consumers.
    let authoredRoot: SceneJSONValue
    let declaredVersion: SceneDeclaredInteger
    let camera: CameraDescriptor
    let general: GeneralDescriptor
    let objectCount: Int
    let effectCount: Int
    let referencedResourcePaths: [String]
    let objects: [SceneObject]
    let scriptBindings: [SceneScriptBindingIR]
    let scriptBindingDiagnostics: [SceneScriptBindingDiagnostic]
    let scriptSourceEvidence: [SceneScriptSourceEvidenceIR]
    let userPropertyResolution: SceneUserPropertyResolution
    /// Authored entry bytes, before property overrides or runtime projection.
    var sourceWitness: String? = nil
}

nonisolated extension SceneDocument {
    var materialInstancesByLayerID: [Int: SceneLayerMaterialInstance] {
        Dictionary(uniqueKeysWithValues: objects.compactMap { object in
            object.materialInstance.map { (object.id, $0) }
        })
    }
}

nonisolated struct SceneDocumentLoader {
    nonisolated enum LoadError: LocalizedError {
        case missingSceneJSON
        case invalidSceneJSON(String)
        case duplicateObjectIDs(String, [Int])

        var errorDescription: String? {
            switch self {
            case .missingSceneJSON:
                return String(localized: "No parsable scene.json found.")
            case let .invalidSceneJSON(path):
                return String(localized: "Couldn’t parse the Scene entry file: \(path)")
            case let .duplicateObjectIDs(path, ids):
                let values = ids.map(String.init).joined(separator: ", ")
                return String(localized: "The Scene entry contains duplicate object IDs (\(values)): \(path)")
            }
        }
    }

    nonisolated func load(
        from sourceURL: URL,
        propertyCatalog: SceneUserPropertyCatalog = .empty,
        propertyOverrides: [String: SceneUserPropertyValue] = [:]
    ) throws -> SceneDocument {
        let data = try Data(contentsOf: sourceURL)
        return try load(data: data, sourcePath: sourceURL.path,
            propertyCatalog: propertyCatalog, propertyOverrides: propertyOverrides)
    }

    nonisolated func load(
        data: Data,
        sourcePath: String,
        propertyCatalog: SceneUserPropertyCatalog = .empty,
        propertyOverrides: [String: SceneUserPropertyValue] = [:],
        usesHDRWorkingDomain: Bool = true
    ) throws -> SceneDocument {
        guard let sourceRoot = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LoadError.invalidSceneJSON(sourcePath)
        }
        // Script IR 必须读取作者原始 wrapper；property resolver 会按运行覆盖改写 `value`，
        // 不能让当前用户值冒充 authored fallback。
        let scriptBindings = SceneScriptBindingIRParser.parse(document: sourceRoot)
        let scriptSourceEvidence = SceneScriptSourceEvidenceCollector.collect(
            document: sourceRoot
        )
        let propertyResolution = SceneUserPropertyDocumentResolver().resolve(
            root: sourceRoot,
            catalog: propertyCatalog,
            overrides: propertyOverrides
        )
        let root = propertyResolution.root
        let general = Self.parseGeneral(
            root["general"] as? [String: Any],
            authoredRoot: sourceRoot["general"] as? [String: Any]
        )
        let missingParallaxDepth = general.authoredOrthographicProjectionActive == true
            ? "1 1" : nil
        let declaredTexturePropertyKeys = Set(propertyCatalog.definitions
            .filter { $0.kind == .sceneTexture }.map(\.key))

        let rawObjects = root["objects"] as? [[String: Any]] ?? []
        let authoredObjects = sourceRoot["objects"] as? [[String: Any]] ?? []
        // Match the authored index, not an ID or the compacted typed row order.
        var objectValues = [SceneJSONValue?](repeating: nil, count: authoredObjects.count)
        let declaredVersion = SceneDeclaredInteger.parse(root: sourceRoot, fieldName: "version")
        let usesLegacyParticleColor = (declaredVersion.integerValue ?? 0) < 5
        let hdrEnabled = general.hdrEnabled && usesHDRWorkingDomain
        let hdrParticleBrightness = hdrEnabled && general.bloomEnabled
        let objects = rawObjects.enumerated().compactMap { index, object in
            let parsed = Self.parseObject(
                object,
                authoredRoot: authoredObjects.indices.contains(index)
                    ? authoredObjects[index]
                    : object,
                hdrEnabled: hdrEnabled,
                hdrParticleBrightness: hdrParticleBrightness,
                usesLegacyParticleColor: usesLegacyParticleColor,
                missingParallaxDepth: missingParallaxDepth,
                declaredTexturePropertyKeys: declaredTexturePropertyKeys,
                startupMaterialScalarKeys: Set(["metallic", "roughness", "emissivecolor", "emissivebrightness", "reflectivity", "reflectivitydistance"].filter { key in
                    propertyResolution.startupValuePaths.contains(.init(components: [
                        .key("objects"), .index(index), .key("instance"),
                        .key("constantshadervalues"), .key(key)
                    ]))
                })
            )
            if authoredObjects.indices.contains(index) { objectValues[index] = parsed?.authoredValue }
            return parsed
        }
        let duplicateObjectIDs = Dictionary(grouping: objects, by: \.id)
            .compactMap { id, matches in matches.count > 1 ? id : nil }
            .sorted()
        guard duplicateObjectIDs.isEmpty else {
            throw LoadError.duplicateObjectIDs(sourcePath, duplicateObjectIDs)
        }
        let referencedPaths = Set(objects.flatMap { object in
            [object.imagePath, object.staticModelPath, object.particlePath]
                .compactMap { $0 }
                + (object.sound?.paths ?? [])
                + object.effectFiles + object.texturePaths
        })
        var authoredFields: [String: SceneJSONValue] = [:]
        for (key, rawValue) in sourceRoot {
            if key == "objects", !authoredObjects.isEmpty {
                let values = authoredObjects.indices.compactMap { objectValues[$0]
                    ?? SceneJSONValue(jsonObject: authoredObjects[$0]) }
                guard values.count == authoredObjects.count else { throw LoadError.invalidSceneJSON(sourcePath) }
                authoredFields[key] = .array(values)
            } else {
                guard let value = SceneJSONValue(jsonObject: rawValue) else { throw LoadError.invalidSceneJSON(sourcePath) }
                authoredFields[key] = value
            }
        }

        return SceneDocument(
            sourcePath: sourcePath,
            authoredRoot: .object(authoredFields),
            declaredVersion: declaredVersion,
            camera: Self.parseCamera(root["camera"] as? [String: Any]),
            general: general,
            objectCount: rawObjects.count,
            effectCount: objects.reduce(0) { $0 + $1.effectFiles.count },
            referencedResourcePaths: referencedPaths.sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            },
            objects: objects,
            scriptBindings: scriptBindings.bindings,
            scriptBindingDiagnostics: scriptBindings.diagnostics,
            scriptSourceEvidence: scriptSourceEvidence,
            userPropertyResolution: propertyResolution,
            sourceWitness: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        )
    }

    nonisolated private static func parseCamera(_ root: [String: Any]?) -> SceneDocument.CameraDescriptor {
        let eye = floatVector(root?["eye"]) ?? [0, 0, 0]
        let center = floatVector(root?["center"]) ?? [0, 0, -1]
        let up = floatVector(root?["up"]) ?? [0, 1, 0]
        return SceneDocument.CameraDescriptor(eye: eye, center: center, up: up)
    }

    private static func authoredChildren(in value: SceneJSONValue?, key: String, count: Int) -> [SceneJSONValue] {
        guard count > 0, case let .object(fields)? = value,
              case let .array(children)? = fields[key], children.count == count else { return [] }
        return children
    }

    nonisolated private static func parseObject(
        _ root: [String: Any],
        authoredRoot: [String: Any],
        hdrEnabled: Bool,
        hdrParticleBrightness: Bool,
        usesLegacyParticleColor: Bool,
        missingParallaxDepth: String?,
        declaredTexturePropertyKeys: Set<String>,
        startupMaterialScalarKeys: Set<String>
    ) -> SceneDocument.SceneObject? {
        guard let id = root["id"] as? Int else { return nil }
        let effects = root["effects"] as? [[String: Any]] ?? []
        let authoredEffects = authoredRoot["effects"] as? [[String: Any]] ?? []
        let authoredValue = SceneJSONValue(jsonObject: authoredRoot)
        let effectValues = authoredChildren(in: authoredValue, key: "effects", count: authoredEffects.count)
        let parsedEffects = effects.enumerated().compactMap { index, effect in
            Self.parseEffect(
                effect,
                authoredRoot: authoredEffects.indices.contains(index)
                    ? authoredEffects[index]
                    : effect,
                // The optional child exists only when the original effects array cast matched.
                authoredValue: effectValues.indices.contains(index) ? effectValues[index] : nil,
                declaredTexturePropertyKeys: declaredTexturePropertyKeys
            )
        }
        let effectFiles = parsedEffects.map(\.file)
        let texturePaths = effects.flatMap(Self.effectTexturePaths)
        let text = textValue(root["text"])
        let imagePath = normalizedPath(root["image"] as? String)
        let timelines = objectTimelines(root)
        let particleTimelines = particleTimelines(root["instanceoverride"])
        let dependencies = SceneObjectDependencies(rawValue: root["dependencies"])

        return SceneDocument.SceneObject(
            id: id,
            name: root["name"] as? String,
            authoredValue: authoredValue,
            cameraPath: SceneDocument.Scene2DCameraPathDefinition.parse(root),
            imagePath: imagePath,
            staticModelPath: normalizedPath(root["model"] as? String),
            modelShadowCastIntent: .parse(root["castshadow"]),
            particlePath: normalizedPath(root["particle"] as? String),
            sound: SceneDocument.SceneSoundLayerDefinition.parse(
                resolvedObject: root,
                authoredObject: authoredRoot
            ),
            pointLight: ScenePointLightDefinition.parse(root),
            spotLight: SceneSpotLightDefinition.parse(root),
            directionalLight: SceneDirectionalLightDefinition.parse(root),
            tubeLight: SceneTubeLightDefinition.parse(root),
            particleInstanceOverride: SceneParticleDefinitionParser().parseInstanceOverride(
                root["instanceoverride"], hdrBrightness: hdrParticleBrightness,
                usesLegacyColorTransfer: usesLegacyParticleColor
            ),
            materialInstance: SceneDocument.SceneLayerMaterialInstance.parse(
                root["instance"],
                authoredRaw: authoredRoot["instance"],
                declaredTexturePropertyKeys: declaredTexturePropertyKeys,
                startupScalarKeys: startupMaterialScalarKeys
            ),
            utilityLayer: SceneUtilityLayer.parse(imagePath: imagePath, object: root),
            shape: stringValue(root["shape"])?.lowercased(),
            dependencyLayerIDs: dependencies.flatLayerIDs,
            authoredDependencies: dependencies.authored,
            parentID: root["parent"] as? Int,
            attachmentName: stringValue(root["attachment"]).flatMap { $0.isEmpty ? nil : $0 },
            puppetAnimationLayers: ScenePuppetAnimationLayer.parse(root["animationlayers"]),
            solid: visibleValue(root["solid"]),
            visible: visibleValue(root["visible"]),
            alpha: doubleValue(root["alpha"]),
            displayScriptOwnership: .parse(authoredObject: authoredRoot),
            colorRGB: floatVector(root["color"]),
            colorBlendMode: root["colorBlendMode"] as? Int,
            clampUVs: visibleValue(root["clampuvs"]),
            noInterpolation: visibleValue(root["nointerpolation"]),
            brightness: doubleValue(root["brightness"]),
            imageAlignment: stringValue(root["alignment"]),
            origin: stringValue(root["origin"]),
            size: stringValue(root["size"]),
            scale: stringValue(root["scale"]),
            scaleHasScript: (authoredRoot["scale"] as? [String: Any])?["script"]
                is String,
            angles: stringValue(root["angles"]),
            originHasScript: (authoredRoot["origin"] as? [String: Any])?["script"]
                is String,
            anglesHasScript: (authoredRoot["angles"] as? [String: Any])?["script"]
                is String,
            // Only omission receives the bounded 2D default. Explicit invalid
            // declarations keep their local fallback; raw configuration stays authored.
            parallaxDepth: authoredRoot.keys.contains("parallaxDepth")
                ? stringValue(root["parallaxDepth"]) : missingParallaxDepth,
            disablesParallaxPropagation: visibleValue(root["disablepropagation"]) ?? false,
            usesPerspective: root["perspective"] as? Bool,
            text: text,
            textStyle: text == nil ? nil : SceneTextDescriptor.parse(root, hdrEnabled: hdrEnabled),
            scriptBindings: SceneScriptBindingDefinition.parseLayerProperties(in: root),
            textureAnimationScripts:
                SceneTextureAnimationScriptDefinition.parseLayerProperties(in: root),
            hasInlineScript: containsInlineScript(root),
            effects: parsedEffects,
            effectFiles: uniqueSorted(effectFiles),
            texturePaths: uniqueSorted(texturePaths),
            timelines: timelines.animations,
            timelineDiagnostics: timelines.diagnostics,
            particleTimelines: particleTimelines.animations,
            particleTimelineDiagnostics: particleTimelines.diagnostics
        )
    }

    nonisolated private static func parseEffect(
        _ root: [String: Any],
        authoredRoot: [String: Any],
        authoredValue retainedValue: SceneJSONValue?,
        declaredTexturePropertyKeys: Set<String>
    ) -> SceneDocument.SceneEffect? {
        guard let file = normalizedPath(root["file"] as? String) else { return nil }
        let authoredPasses = authoredRoot["passes"] as? [[String: Any]] ?? []
        let authoredValue = retainedValue ?? SceneJSONValue(jsonObject: authoredRoot)
        let passValues = authoredChildren(in: authoredValue, key: "passes", count: authoredPasses.count)
        let passes = (root["passes"] as? [[String: Any]] ?? []).enumerated().map { index, pass in
            let authoredPass = authoredPasses.indices.contains(index) ? authoredPasses[index] : pass
            return SceneDocument.SceneEffect.Pass(
                id: pass["id"] as? Int,
                authoredValue: passValues.indices.contains(index) ? passValues[index]
                    : SceneJSONValue(jsonObject: authoredPass),
                textures: texturePaths(in: pass),
                textureSlots: (pass["textures"] as? [Any] ?? []).map { normalizedPath($0 as? String) },
                userTextureInputs: (pass["usertextures"] as? [Any] ?? []).map {
                    SceneEffectTextureInput.parse($0,
                        declaredTexturePropertyKeys: declaredTexturePropertyKeys)
                },
                combos: pass["combos"] as? [String: Int] ?? [:],
                constantShaderValues: constantShaderValues(in: authoredPass),
                constantShaderValueKeys: constantShaderValueKeys(in: authoredPass)
            )
        }

        return SceneDocument.SceneEffect(
            id: root["id"] as? Int,
            name: root["name"] as? String,
            authoredValue: authoredValue,
            file: file,
            visible: visibleValue(root["visible"]),
            passes: passes
        )
    }

    nonisolated static func visibleValue(_ value: Any?) -> Bool? {
        if let bool = value as? Bool {
            return bool
        }
        if let keyed = value as? [String: Any] {
            return keyed["value"] as? Bool
        }
        return nil
    }

    nonisolated private static func doubleValue(_ value: Any?) -> Double? {
        if let double = value as? Double {
            return double
        }
        if let int = value as? Int {
            return Double(int)
        }
        if let keyed = value as? [String: Any] {
            return doubleValue(keyed["value"])
        }
        return nil
    }

    nonisolated private static func stringValue(_ value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        if let keyed = value as? [String: Any] {
            return keyed["value"] as? String
        }
        return nil
    }

    nonisolated private static func textValue(_ value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        if let keyed = value as? [String: Any] {
            return keyed["value"] as? String
        }
        return nil
    }

    nonisolated private static func containsInlineScript(_ value: Any?) -> Bool {
        if let keyed = value as? [String: Any],
           keyed["script"] is String {
            return true
        }
        if let array = value as? [Any] {
            return array.contains { containsInlineScript($0) }
        }
        if let keyed = value as? [String: Any] {
            return keyed.values.contains { containsInlineScript($0) }
        }
        return false
    }

    nonisolated private static func effectTexturePaths(in effect: [String: Any]) -> [String] {
        let passes = effect["passes"] as? [[String: Any]] ?? []
        return passes.flatMap { pass in
            guard let textures = pass["textures"] as? [Any] else { return [String]() }
            return textures.compactMap { normalizedPath($0 as? String) }
        }
    }

    nonisolated private static func texturePaths(in pass: [String: Any]) -> [String] {
        guard let textures = pass["textures"] as? [Any] else { return [] }
        return textures.compactMap { normalizedPath($0 as? String) }
    }

    nonisolated private static func constantShaderValueKeys(in pass: [String: Any]) -> [String] {
        guard let values = pass["constantshadervalues"] as? [String: Any] else { return [] }
        return uniqueSorted(Array(values.keys))
    }

    nonisolated private static func constantShaderValues(in pass: [String: Any]) -> [String: SceneDocument.ShaderValue] {
        guard let values = pass["constantshadervalues"] as? [String: Any] else { return [:] }
        return values.reduce(into: [String: SceneDocument.ShaderValue]()) { result, pair in
            result[pair.key] = shaderValue(from: pair.value)
        }
    }

    nonisolated static func shaderValue(from value: Any) -> SceneDocument.ShaderValue {
        if let keyed = value as? [String: Any] {
            var input = keyed["value"]
            if let nested = input as? [String: Any] {
                // Keep the Document's existing nested scalar/string input only.
                if let string = stringValue(nested) { input = string }
                else {
                    while let wrapper = input as? [String: Any] { input = wrapper["value"] }
                    if !(input is NSNumber) { input = nil }
                }
            }
            let projection = input.map(SceneDocument.ShaderValue.projection(from:))
            let timeline = SceneTimelineAnimationParser.parse(host: keyed)
            return SceneDocument.ShaderValue(
                rawValue: projection?.rawValue ?? "\(keyed)",
                valueKind: "binding",
                userBinding: keyed["user"] as? String,
                userValueKind: keyed["user"].flatMap(
                    SceneShaderUserValueKind.init(jsonObject:)
                ),
                components: projection?.components,
                timeline: timeline.animation,
                timelineDiagnostics: timeline.diagnostics.map(\.token),
                scriptSource: keyed["script"] as? String,
                scriptProperties: scriptProperties(keyed["scriptproperties"]),
                bindingKeys: uniqueSorted(Array(keyed.keys))
            )
        }
        let projection = SceneDocument.ShaderValue.projection(from: value)
        return SceneDocument.ShaderValue(
            rawValue: projection.rawValue,
            valueKind: projection.valueKind,
            userBinding: nil,
            components: projection.components
        )
    }

    nonisolated private static func scriptProperties(
        _ value: Any?
    ) -> [String: SceneJSONValue]? {
        guard let object = value as? [String: Any] else { return nil }
        var result: [String: SceneJSONValue] = [:]
        for (key, value) in object {
            guard let parsed = SceneJSONValue(jsonObject: value) else {
                return nil
            }
            result[key] = parsed
        }
        return result
    }

    nonisolated private static func normalizedPath(_ path: String?) -> String? {
        guard let path else { return nil }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        return normalized.isEmpty ? nil : normalized
    }

    nonisolated private static func uniqueSorted(_ values: [String]) -> [String] {
        Array(Set(values)).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }
}

import Foundation

nonisolated extension SceneDocument {
    /// Loss-preserving layer-level material instance authored on
    /// `objects[].instance`. Admission happens later: Format keeps slot order,
    /// unknown user-texture values and malformed collection shape so an
    /// unsupported override cannot silently fall back to a different material.
    nonisolated struct SceneLayerMaterialInstance: Codable, Equatable {
        let id: Int?
        let textureSlots: [String?]
        let userTextureInputs: [SceneEffectTextureInput?]
        let hasUserTextureOverride: Bool
        let rawValue: SceneJSONValue?
        let combos: [String: Int]
        let unknownKeys: [String]
        let isMalformed: Bool
        var scalarShaderValues: [String: ShaderValue]? = nil

        nonisolated static func parse(
            _ raw: Any?,
            authoredRaw: Any? = nil,
            declaredTexturePropertyKeys: Set<String> = [],
            startupScalarKeys: Set<String> = []
        ) -> Self? {
            guard let raw else { return nil }
            let authoredValue = authoredRaw ?? raw
            guard let root = raw as? [String: Any] else {
                return Self(
                    id: nil,
                    textureSlots: [],
                    userTextureInputs: [],
                    hasUserTextureOverride: false,
                    rawValue: SceneJSONValue(jsonObject: authoredValue),
                    combos: [:],
                    unknownKeys: [],
                    isMalformed: true
                )
            }
            let textureValues = root["textures"] as? [Any]
            let userTextureValues = root["usertextures"] as? [Any]
            let comboValues = root["combos"] as? [String: Int]
            let knownKeys = Set(["id", "textures", "usertextures", "combos", "constantshadervalues"])
            return Self(
                id: root["id"] as? Int,
                textureSlots: (textureValues ?? []).map { value in
                    guard let value = value as? String else { return nil }
                    let normalized = value.replacingOccurrences(of: "\\", with: "/")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return normalized.isEmpty ? nil : normalized
                },
                userTextureInputs: (userTextureValues ?? []).map {
                    SceneEffectTextureInput.parse($0,
                        declaredTexturePropertyKeys: declaredTexturePropertyKeys)
                },
                hasUserTextureOverride: root.keys.contains("usertextures"),
                // The parsed fields are the effective runtime projection, while
                // rawValue remains the exact authored instance before user
                // property resolution recursively replaces wrapper values.
                rawValue: SceneJSONValue(jsonObject: authoredValue),
                combos: comboValues ?? [:],
                unknownKeys: root.keys.filter { !knownKeys.contains($0) }.sorted(),
                isMalformed: (root.keys.contains("textures") && textureValues == nil)
                    || (root.keys.contains("usertextures") && userTextureValues == nil)
                    || (root.keys.contains("combos") && comboValues == nil)
                    || (root.keys.contains("id") && root["id"] as? Int == nil),
                scalarShaderValues: ["Alpha", "metallic", "roughness", "emissivecolor", "emissivebrightness", "reflectivity", "reflectivitydistance"].reduce(into: [:]) { values, key in
                    guard let declaration = root["constantshadervalues"] else { return }
                    if let constants = declaration as? [String: Any] {
                        guard let raw = constants[key] else { return }
                        var projected = raw
                        if startupScalarKeys.contains(key), var wrapper = raw as? [String: Any] {
                            wrapper.removeValue(forKey: "user")
                            projected = wrapper
                        }
                        values[key] = SceneDocumentLoader.shaderValue(from: projected)
                    } else {
                        values[key] = SceneDocumentLoader.shaderValue(from: NSNull())
                    }
                }
            )
        }
    }

    /// Loss-preserving authored Sound layer input. Product admission stays in
    /// `SceneSoundPlaybackProgram`; parsing does not silently erase unsupported
    /// multi-source, spatial, or delayed-playback forms.
    nonisolated struct SceneSoundLayerDefinition: Equatable {
        let paths: [String]
        let authoredPathCount: Int
        let playbackMode: String?
        let startsSilent: Bool?
        let muteInEditor: Bool?
        let volume: Double?
        let volumePropertyKey: String?
        let minimumTime: Double?
        let maximumTime: Double?
        let spatialization: Bool?
        let attenuation: Double?
        let minimumDistance: Double?

        nonisolated static func parse(
            resolvedObject: [String: Any],
            authoredObject: [String: Any]
        ) -> SceneSoundLayerDefinition? {
            guard resolvedObject.keys.contains("sound") else { return nil }
            let rawPaths: [Any]
            if let values = resolvedObject["sound"] as? [Any] {
                rawPaths = values
            } else if let value = resolvedObject["sound"] {
                rawPaths = [value]
            } else {
                rawPaths = []
            }
            let paths = rawPaths.compactMap { value -> String? in
                guard let string = value as? String else { return nil }
                let normalized = string.replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return normalized.isEmpty ? nil : normalized
            }
            let authoredVolume = authoredObject["volume"] as? [String: Any]
            return SceneSoundLayerDefinition(
                paths: paths,
                authoredPathCount: rawPaths.count,
                playbackMode: string(resolvedObject["playbackmode"]),
                startsSilent: boolean(resolvedObject["startsilent"]),
                muteInEditor: boolean(resolvedObject["muteineditor"]),
                volume: number(resolvedObject["volume"]),
                volumePropertyKey: nonEmptyString(authoredVolume?["user"]),
                minimumTime: number(resolvedObject["mintime"]),
                maximumTime: number(resolvedObject["maxtime"]),
                spatialization: boolean(resolvedObject["spatialization"]),
                attenuation: number(resolvedObject["attenuation"]),
                minimumDistance: number(resolvedObject["mindistance"])
            )
        }

        private nonisolated static func string(_ value: Any?) -> String? {
            if let value = value as? String { return value }
            if let wrapper = value as? [String: Any] { return string(wrapper["value"]) }
            return nil
        }

        private nonisolated static func nonEmptyString(_ value: Any?) -> String? {
            guard let value = string(value)?.trimmingCharacters(
                in: .whitespacesAndNewlines
            ), !value.isEmpty else { return nil }
            return value
        }

        private nonisolated static func boolean(_ value: Any?) -> Bool? {
            if let value = value as? Bool { return value }
            if let wrapper = value as? [String: Any] { return boolean(wrapper["value"]) }
            return nil
        }

        private nonisolated static func number(_ value: Any?) -> Double? {
            if let value = value as? Double { return value }
            if let value = value as? Int { return Double(value) }
            if let wrapper = value as? [String: Any] { return number(wrapper["value"]) }
            return nil
        }
    }

    /// 编辑器生成的 camera path record。它没有可绘制内容，`path` 是作者路径身份；
    /// 2D Timeline consumer 只在单一 default-camera record 上准入 bounded origin/zoom 组，
    /// native perspective scene 还会把同一 record 的 FOV 和 layer world frame 交给共享相机。
    nonisolated struct Scene2DCameraPathDefinition: Codable, Equatable {
        let camera: String
        let path: String
        let queueMode: String?
        let zoom: Double?
        let fov: Double?

        nonisolated static func parse(
            _ root: [String: Any]
        ) -> Scene2DCameraPathDefinition? {
            guard let camera = nonEmptyString(root["camera"]),
                  let path = nonEmptyString(root["path"]) else { return nil }
            return Scene2DCameraPathDefinition(
                camera: camera,
                path: path,
                queueMode: nonEmptyString(root["queuemode"])?.lowercased(),
                zoom: number(root["zoom"]),
                fov: number(root["fov"])
            )
        }

        private nonisolated static func nonEmptyString(_ value: Any?) -> String? {
            let string: String?
            if let value = value as? String {
                string = value
            } else {
                string = (value as? [String: Any])?["value"] as? String
            }
            guard let string else { return nil }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        private nonisolated static func number(_ value: Any?) -> Double? {
            if let value = value as? Double { return value }
            if let value = value as? Int { return Double(value) }
            if let wrapper = value as? [String: Any] { return number(wrapper["value"]) }
            return nil
        }
    }

    /// 挂在 layer 级宿主属性上的作者 Timeline。
    ///
    /// 另外两条通路不走这里：effect constant 上的 Timeline 由 `ShaderValue.timeline`
    /// 携带（宿主身份是 effectIndex/passIndex/name）；粒子 `instanceoverride.*` 上的
    /// Timeline 属于粒子通路，由下方
    /// `SceneParticleTimeline` 单独保真，不走 layer Timeline target。
    nonisolated struct SceneObjectTimeline: Codable, Equatable {
        /// 作者 JSON 中的宿主属性名，同时也是 target 身份的一部分。
        ///
        /// `maxwidth` 与 bounded 2D camera Combined `zoom` 已有 typed target；其余 zoom
        /// 形态仍只在 IR 保真，能否写回由 target 编译阶段判定并诊断，不在解析期假装
        /// 作者没写。
        nonisolated enum Host: String, CaseIterable, Codable {
            case alpha
            case origin
            case angles
            case scale
            case size
            case color
            case maxwidth
            case zoom
            case intensity
        }

        let host: Host
        let animation: SceneTimelineAnimation
    }

    /// Particle `instanceoverride.*` 上的作者 Timeline。
    ///
    /// position 与 angles 共用同一三 lane Timeline wire shape，但执行能力不同：
    /// position 可由现有 emitter origin 消费，angles 目前只保真到 typed snapshot。
    nonisolated struct SceneParticleTimeline: Codable, Equatable {
        nonisolated enum Field: String, Codable {
            case alpha
            case size
            case lifetime
            case rate
            case speed
            case count
            case normalizedColor
            case position
            case angles
        }

        let index: Int?
        let field: Field
        let animation: SceneTimelineAnimation

        nonisolated var hostLabel: String {
            switch field {
            case .alpha: "alpha"
            case .size: "size"
            case .lifetime: "lifetime"
            case .rate: "rate"
            case .speed: "speed"
            case .count: "count"
            case .normalizedColor: "colorn"
            case .position: "controlpoint\(index ?? -1)"
            case .angles: "controlpointangle\(index ?? -1)"
            }
        }
    }

    nonisolated struct SceneObject: Identifiable {
        let id: Int
        let name: String?
        /// Original authored object before user-property resolution.
        let authoredValue: SceneJSONValue?
        var cameraPath: Scene2DCameraPathDefinition? = nil
        let imagePath: String?
        /// Direct static 3D model authored at `objects[].model`. Puppet image
        /// meshes remain owned by the image/animation path and do not use this.
        var staticModelPath: String? = nil
        var modelShadowCastIntent: SceneShadowCastIntent = .omitted
        let particlePath: String?
        let sound: SceneSoundLayerDefinition?
        var pointLight: ScenePointLightDefinition? = nil
        var spotLight: SceneSpotLightDefinition? = nil
        var directionalLight: SceneDirectionalLightDefinition? = nil
        var tubeLight: SceneTubeLightDefinition? = nil
        let particleInstanceOverride: SceneParticleInstanceOverride?
        let materialInstance: SceneLayerMaterialInstance?
        let utilityLayer: SceneUtilityLayer?
        let shape: String?
        let dependencyLayerIDs: [Int]
        var authoredDependencies: [SceneObjectDependency] = []
        let parentID: Int?
        let attachmentName: String?
        let puppetAnimationLayers: [ScenePuppetAnimationLayer]
        var solid: Bool? = nil
        let visible: Bool?
        let alpha: Double?
        let displayScriptOwnership: SceneLayerDisplayScriptOwnership
        let colorRGB: [Float]?
        let colorBlendMode: Int?
        /// Per-layer sampler overrides. They remain distinct from TEX
        /// metadata because the same resource may be bound by layers with
        /// different authored policies.
        let clampUVs: Bool?
        let noInterpolation: Bool?
        // 作者 `brightness`：layer 颜色乘数，随包 `razer_bedroom` 的 wave layer 用 3.0/4.0
        // 做过曝发光，其余随包 object 都是 1.0。text 通道在 CoreText 栅格化阶段已消费同名
        // key（见 SceneTextDescriptor.brightness），所以这里保留原始声明而不折进 colorRGB。
        let brightness: Double?
        // IImageLayer 的 quad pivot；与 text 的 horizontal/vertical alignment 是两套合同。
        let imageAlignment: String?
        let origin: String?
        let size: String?
        let scale: String?
        var scaleHasScript: Bool? = nil
        let angles: String?
        var originHasScript: Bool? = nil
        var anglesHasScript: Bool? = nil
        let parallaxDepth: String?
        let disablesParallaxPropagation: Bool
        /// Explicit layer projection override. Omission inherits the scene's
        /// authored projection instead of being collapsed into `false`.
        var usesPerspective: Bool? = nil
        let text: String?
        let textStyle: SceneTextDescriptor?
        let scriptBindings: [SceneScriptBindingDefinition]
        let textureAnimationScripts: [SceneTextureAnimationScriptDefinition]
        let hasInlineScript: Bool
        let effects: [SceneEffect]
        let effectFiles: [String]
        let texturePaths: [String]
        /// 作者在 layer 级属性上声明的 Timeline，按 `Host.allCases` 顺序保存。
        let timelines: [SceneObjectTimeline]
        /// layer 级 Timeline fail-closed 的原因，形如 `alpha:unknownMode`。
        let timelineDiagnostics: [String]
        /// Particle instance Timeline，先 scalar，再按 CP index 排序。
        let particleTimelines: [SceneParticleTimeline]
        let particleTimelineDiagnostics: [String]
    }
}

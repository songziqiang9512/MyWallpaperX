import Foundation

/// Proves the input interface of a single-texture base material. Neutral
/// scalars lower to the image compositor; scrolling, non-neutral, host or
/// user-bound scalars retain the complete source Program and typed producers.
nonisolated enum SceneBaseMaterialColorModulationCompiler {
    nonisolated struct Binding: Sendable {
        let modelPath: String
        /// First authored reference supplies the shared material's context;
        /// all admitted references and dynamic instances consume this target.
        let sourceLayerID: Int
        let materialPath: String
        let colorKey: String
        let scriptSource: String?
        let scriptProperties: [String: SceneJSONValue]
        let authoredColor: SIMD3<Double>
        var colorUserPropertyKey: String? = nil
        var colorPropertyTarget: SceneDynamicTarget? {
            guard colorUserPropertyKey != nil else { return nil }
            return .materialConstant(layerID: sourceLayerID, passIndex: 0,
                name: colorKey, materialPath: materialPath)
        }
        var colorBindingPath: [SceneUserPropertyPathComponent] {
            [.key("materials"), .key(materialPath), .key("passes"), .index(0),
             .key("constantshadervalues"), .key(colorKey)]
        }
        var alphaKey: String? = nil
        var authoredAlpha: Float = 1
        var alphaUserPropertyKey: String? = nil
        var scalarUserPropertyKeys: [String: String] = [:]
        var canLowerToCompositor: Bool = true
        var authoredOnlyUniforms: Set<String> = []

        var alphaPropertyTarget: SceneDynamicTarget? {
            guard alphaUserPropertyKey != nil, let alphaKey else { return nil }
            return .materialConstant(layerID: sourceLayerID, passIndex: 0,
                name: alphaKey, materialPath: materialPath)
        }
    }

    static func compile(
        descriptor: SceneRenderDescriptor,
        shaderContracts: [SceneShaderContract],
        dynamicImageModelPaths: Set<String>,
        admittedLayerColorConsumerIDs: Set<Int>
    ) -> [Binding] {
        guard !shaderContracts.isEmpty else { return [] }
        let dynamicPaths = Set(dynamicImageModelPaths.map(normalized))
        guard !descriptor.modelMaterialLinks.isEmpty else {
#if DEBUG
            let modelPaths = dynamicPaths.union(descriptor.layers.compactMap(\.imagePath).map(normalized))
            for modelPath in modelPaths.sorted() { _ = reject(modelPath, "model-material-link") }
#endif
            return []
        }
        // Store positions so rejected models do not copy large layer values.
        var layersByModel: [String: [Int]] = [:]
        for (index, layer) in descriptor.layers.enumerated() {
            if let path = layer.imagePath { layersByModel[normalized(path), default: []].append(index) }
        }
        let modelPaths = dynamicPaths.union(layersByModel.keys)
        guard !modelPaths.isEmpty else { return [] }
        let linksByModel = Dictionary(grouping: descriptor.modelMaterialLinks) { normalized($0.modelPath) }
        let passesByMaterial = Dictionary(grouping: descriptor.materialPasses) { normalized($0.materialPath) }
        var contractsByShader: [String: [SceneShaderContract]]?
        return modelPaths.sorted().compactMap { modelPath in
            let hasDynamicImageDemand = dynamicPaths.contains(modelPath)
            // Keep the original path comparison separate from emitted identity.
            guard let links = linksByModel[normalized(modelPath)],
                  links.count == 1, let materialPath = links[0].materialPath else {
                return reject(modelPath, "model-material-link")
            }
            guard let passes = passesByMaterial[normalized(materialPath)], passes.count == 1 else {
                return reject(modelPath, "material-pass-count")
            }
            guard let result = binding(
                modelPath: modelPath,
                pass: passes[0],
                sourceLayers: {
                    (layersByModel[normalized(modelPath)] ?? []).map { descriptor.layers[$0] }
                },
                hasDynamicImageDemand: hasDynamicImageDemand,
                admittedLayerColorConsumerIDs: admittedLayerColorConsumerIDs,
                contractsForShader: { path in
                    if contractsByShader == nil {
                        contractsByShader = Dictionary(grouping: shaderContracts) { normalizedShader($0.identity) }
                    }
                    return contractsByShader?[normalizedShader(path)] ?? []
                }
            ), result.scriptSource == nil || hasDynamicImageDemand else { return nil }
            return result
        }
    }

    private static func binding(
        modelPath: String,
        pass: SceneRenderDescriptor.MaterialPassDescriptor,
        sourceLayers: () -> [SceneRenderDescriptor.Layer],
        hasDynamicImageDemand: Bool,
        admittedLayerColorConsumerIDs: Set<Int>,
        contractsForShader: (String) -> [SceneShaderContract]
    ) -> Binding? {
        guard
              pass.passIndex == 0,
              pass.userShaderValues.isEmpty,
              pass.textureSlots.count == 1,
              pass.textureSlots[0] != nil,
              pass.userTextureInputs.count <= 1,
              pass.userTextureInputs.allSatisfy({ $0 == nil }),
              normalizedState(pass.blending) == "translucent",
              normalizedState(pass.depthTest) == "disabled",
              normalizedState(pass.depthWrite) == "disabled",
              normalizedState(pass.cullMode) == "nocull",
              ["", "default"].contains(normalizedState(pass.alphaWriting)),
              let shaderPath = pass.shaderPath else {
            return reject(modelPath, "material-pass-shape")
        }

        let sourceLayers = sourceLayers()
        let hasHiddenSource = sourceLayers.contains { $0.visible == false }
        // Validate every consumer before selecting the authored context. A
        // filtered subset could silently skip the first reference or apply the
        // shared value to an unsupported sibling. No per-layer material copy.
        guard let sourceLayer = sourceLayers.first, !hasHiddenSource || hasDynamicImageDemand,
              sourceLayers.allSatisfy({ layer in
            if case .some = layer.utilityLayer { return false }
            return layer.contentKind == "image"
                && layer.puppetMeshPath == nil
                && layer.staticModelPath == nil
                && layer.staticBaseTexturePath == nil
                && layer.dependencyLayerIDs.isEmpty
                && layer.authoredDependencies.isEmpty
                && layer.parentID == nil
                && layer.childLayerIDs.isEmpty
        }) else {
            return reject(modelPath, "source-layer-consumer")
        }

        let contracts = contractsForShader(shaderPath)
        guard contracts.count == 1, let contract = contracts.first,
              contract.sourceKind == .authoredSource,
              contract.diagnostics.isEmpty else {
            return reject(modelPath, "shader-contract")
        }
        let readiness = Dictionary(uniqueKeysWithValues: (0 ..< 8).map {
            ($0, $0 == 0)
        })
        let prepared: SceneShaderPreparedProgram
        switch SceneAuthoredShaderPreparation.prepareShaderStages(
            contract: contract,
            compatibilityTarget: .windowsDX11ShaderModel4,
            combos: pass.combos,
            textureReadiness: readiness
        ) {
        case let .accepted(value): prepared = value
        case .notApplicable:
            return reject(modelPath, "shader-preparation-not-applicable")
        case let .rejected(failure):
            return reject(
                modelPath,
                "shader-preparation-\(failure.code.rawValue)"
                    + (failure.details.isEmpty
                        ? "" : "-\(failure.details.joined(separator: ","))")
            )
        }
        let sources = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
            vertex: prepared.vertex.source,
            fragment: prepared.fragment.source
        )
        guard let fact = SceneAuthoredShaderNeutralTextureTintAnalyzer.analyze(
            vertexSource: sources.vertex,
            fragmentSource: sources.fragment
        ), fact.textureSlot == 0 else {
            return reject(modelPath, "neutral-texture-tint-proof")
        }
        guard let samplers = try? SceneResolvedMaterialShaderSchema.activeSamplers(prepared),
              samplers.count == 1, let sampler = samplers[0], sampler.mode == .regular,
              !SceneResolvedMaterialShaderSchema.hasExplicitNonColorPurpose(sampler), !SceneResolvedMaterialShaderSchema.usesGraphInputMaterialAlias(sampler) else {
            return reject(modelPath, "sampler-color-contract")
        }
        let colorSampler = SceneResolvedMaterialShaderSchema.permitsSourceStraightColorProjection(sampler)
            ? sampler.withSourceProvenPurpose(.straightAlbedo) : sampler
        guard let asset = pass.textureSlots[0].flatMap(SceneVFSAssetPath.init),
              SceneResolvedMaterialShaderSchema.purpose(for: .asset(asset), sampler: colorSampler) == .straightAlbedo else {
            return reject(modelPath, "sampler-asset-purpose")
        }
        // Shape alone cannot prove an arbitrary mat4 is the quad's host MVP.
        // Keep matrix binding semantics in the shared schema authority.
        guard SceneResolvedMaterialHostUniformSchema.resolve(
            .init(name: fact.positionMatrixUniformName, stage: .vertex, type: .float4x4, offset: 0),
            activeTextureSlots: [0]
        ) == .modelViewProjection,
        let matrixSchema = SceneResolvedMaterialShaderSchema.uniqueActiveUniform(
            named: fact.positionMatrixUniformName, type: .float4x4, stage: .vertex, prepared: prepared
        ), matrixSchema.defaultValue == nil,
        matrixSchema.materialKeys.allSatisfy({ pass.constantShaderValues[$0] == nil }) else {
            return reject(modelPath, "position-matrix-binding")
        }
        let scrollValues = fact.scrollUniformNames.compactMap {
            scalarBinding(uniformName: $0, stage: .vertex, pass: pass, prepared: prepared)?.value
        }
        guard scrollValues.count == 2,
              let brightness = scalarBinding(
                uniformName: fact.brightnessUniformName,
                stage: .fragment,
                pass: pass,
                prepared: prepared,
                allowsUser: true
              ),
              let power = scalarBinding(
                uniformName: fact.powerUniformName,
                stage: .fragment,
                pass: pass,
                prepared: prepared,
                allowsUser: true
              ) else {
            return reject(modelPath, "scalar-values")
        }
        var scalarUserPropertyKeys: [String: String] = [:]
        for scalar in [brightness, power] {
            if let key = scalar.key, let userKey = scalar.userKey {
                scalarUserPropertyKeys[key] = userKey
            }
        }
        let canLowerToCompositor = scalarUserPropertyKeys.isEmpty
            && scrollValues.allSatisfy { $0 == 0 }
            && brightness.value.bitPattern == Double(1).bitPattern
            && power.value.bitPattern == Double(1).bitPattern
            // Annotation defaults prove the interface, not a constant writer.
            && SceneResolvedMaterialHostUniformSchema.resolve(
                .init(name: fact.brightnessUniformName, stage: .fragment, type: .float, offset: 0),
                activeTextureSlots: [0], hasEffectContext: false
            ) == nil
            && SceneResolvedMaterialHostUniformSchema.resolve(
                .init(name: fact.powerUniformName, stage: .fragment, type: .float, offset: 0),
                activeTextureSlots: [0], hasEffectContext: false
            ) == nil
            && fact.scrollUniformNames.allSatisfy({
                SceneResolvedMaterialHostUniformSchema.resolve(
                    .init(name: $0, stage: .vertex, type: .float, offset: 0),
                    activeTextureSlots: [0], hasEffectContext: false
                ) == nil
            })
        // The proven host MVP and unmodified quad/UV use each instance's
        // existing projection in the direct compositor. A complete source
        // Program still has its narrower, non-perspective preparation domain.
        guard canLowerToCompositor || sourceLayers.allSatisfy({
            $0.usesPerspective != true
        }) else { return reject(modelPath, "source-layer-consumer") }
        // A lowered tint needs the direct compositor consumer. A full source
        // Program publishes before each layer's independent effect suffix.
        guard !canLowerToCompositor || (!hasHiddenSource && sourceLayers.allSatisfy({
            $0.effects.isEmpty && admittedLayerColorConsumerIDs.contains($0.id)
        })) else { return reject(modelPath, "source-layer-consumer") }
        guard SceneResolvedMaterialHostUniformSchema.resolve(
            .init(name: fact.alphaUniformName, stage: .fragment, type: .float, offset: 0),
            activeTextureSlots: [0]
        ) == nil,
        let alpha = scalarBinding(
            uniformName: fact.alphaUniformName, stage: .fragment,
            pass: pass, prepared: prepared, allowsUser: true
        ), (0 ... 1).contains(alpha.value) else { return reject(modelPath, "alpha-binding") }
        guard let colorUniform = SceneResolvedMaterialShaderSchema
                .uniqueActiveUniform(
                    named: fact.tintUniformName,
                    type: .float3,
                    stage: .fragment,
                    prepared: prepared
                ) else {
            return reject(modelPath, "color-uniform-schema")
        }
        let colorValues = pass.constantShaderValues.filter {
            colorUniform.materialKeys.contains($0.key)
        }
        guard colorValues.count == 1, let colorEntry = colorValues.first else {
            return reject(modelPath, "color-binding-count")
        }
        let colorValue = colorEntry.value
        let hasScript = colorValue.scriptSource != nil
        let hasUser = colorValue.userBinding != nil
        var expectedKeys: [String] = []
        if hasScript || hasUser {
            expectedKeys.append("value")
            if hasScript { expectedKeys.append("script") }
            if colorValue.scriptProperties != nil { expectedKeys.append("scriptproperties") }
            if hasUser { expectedKeys.append("user") }
        }
        guard colorValue.bindingKeys.sorted() == expectedKeys.sorted(),
              hasUser ? colorValue.userValueKind == .string : colorValue.userValueKind == nil,
              colorValue.userBinding.map(SceneScriptUserPropertyInputContract.validName) != false,
              hasScript || colorValue.scriptProperties == nil,
              colorValue.timeline == nil, colorValue.timelineDiagnostics.isEmpty,
              let components = colorValue.components,
              components.count == 3,
              components.allSatisfy({ $0.isFinite && (0 ... 1).contains($0) })
        else { return reject(modelPath, "color-binding") }
        let tokens = colorValue.rawValue.split(whereSeparator: { $0.isWhitespace || $0 == "," })
        guard tokens.count == 3, zip(tokens, components).allSatisfy({ Double($0.0) == $0.1 })
        else { return reject(modelPath, "color-value") }
        return .init(
            modelPath: modelPath,
            sourceLayerID: sourceLayer.id,
            materialPath: normalized(pass.materialPath),
            colorKey: colorEntry.key,
            scriptSource: colorValue.scriptSource,
            scriptProperties: colorValue.scriptProperties ?? [:],
            authoredColor: .init(components[0], components[1], components[2]),
            colorUserPropertyKey: colorValue.userBinding,
            alphaKey: alpha.key, authoredAlpha: Float(alpha.value),
            alphaUserPropertyKey: alpha.userKey,
            scalarUserPropertyKeys: scalarUserPropertyKeys,
            canLowerToCompositor: canLowerToCompositor
        )
    }

    private static func reject(
        _ modelPath: String,
        _ reason: String
    ) -> Binding? {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains(
            "--mwx-debug-scene-evidence-dir"
        ) {
            NSLog(
                "MWX Scene base material color: model=%@ state=rejected reason=%@ fallback=authored-layer-color",
                modelPath,
                reason
            )
        }
#endif
        return nil
    }

    private static func scalarBinding(
        uniformName: String,
        stage: SceneShaderContract.StageKind,
        pass: SceneRenderDescriptor.MaterialPassDescriptor,
        prepared: SceneShaderPreparedProgram,
        allowsUser: Bool = false
    ) -> (key: String?, value: Double, userKey: String?)? {
        guard let schema = SceneResolvedMaterialShaderSchema.uniqueActiveUniform(
            named: uniformName, type: .float, stage: stage, prepared: prepared
        ) else { return nil }
        let authored = pass.constantShaderValues.filter { schema.materialKeys.contains($0.key) }
        guard !authored.isEmpty else {
            guard let fallback = schema.defaultValue,
                  fallback.componentBitPatterns.count == 1,
                  fallback.authoredBindingKeys.isEmpty else { return nil }
            let value = Double(bitPattern: fallback.componentBitPatterns[0])
            guard value.isFinite, Float(value).isFinite else { return nil }
            return (nil, value, nil)
        }
        guard authored.count == 1, let entry = authored.first else { return nil }
        let value = entry.value
        let tokens = value.rawValue.split(whereSeparator: { $0.isWhitespace || $0 == "," })
        guard tokens.count == 1, let scalar = Double(tokens[0]),
              scalar.isFinite, Float(scalar).isFinite, value.components == [scalar],
              value.scriptSource == nil, value.scriptProperties == nil,
              value.timeline == nil, value.timelineDiagnostics.isEmpty else { return nil }
        if value.bindingKeys.isEmpty {
            guard value.userValueKind == nil, value.userBinding == nil else { return nil }
            return (entry.key, scalar, nil)
        }
        guard allowsUser, value.bindingKeys.sorted() == ["user", "value"],
              value.userValueKind == .string, let key = value.userBinding,
              SceneScriptUserPropertyInputContract.validName(key),
              SceneResolvedMaterialHostUniformSchema.resolve(
                .init(name: uniformName, stage: stage, type: .float, offset: 0),
                activeTextureSlots: [0]
              ) == nil
        else { return nil }
        return (entry.key, scalar, key)
    }

    private static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedLowercase
    }

    private static func normalizedShader(_ path: String) -> String {
        var value = normalized(path)
        for suffix in [".vert", ".frag", ".json"] where value.hasSuffix(suffix) {
            value.removeLast(suffix.count)
            break
        }
        if value.hasPrefix("shaders/") {
            value.removeFirst("shaders/".count)
        }
        return value
    }

    private static func normalizedState(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedLowercase ?? ""
    }
}

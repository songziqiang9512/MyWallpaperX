import Foundation

nonisolated enum SceneBaseMaterialProviderBindingCompiler {
    /// Share the complete prepared proof only where its actual property producer
    /// and source consumer agree. Unsupported inputs cannot lower color alone.
    nonisolated static func admittedSourceMaterials(
        _ bindings: [SceneBaseMaterialColorModulationCompiler.Binding],
        descriptor: SceneRenderDescriptor,
        materialInstancesByLayerID: [Int: SceneDocument.SceneLayerMaterialInstance],
        propertyCompilation: ScenePropertyBindingCompilation,
        namedLayerIDs: Set<Int>
    ) -> [SceneBaseMaterialColorModulationCompiler.Binding] {
        let propertyProgram = propertyCompilation.program
        let targets = Set(propertyProgram.instructions.map(\.target))
        let missingProperties = Set(propertyCompilation.diagnostics.compactMap {
            $0.code == .missingPropertyDefinition ? $0.target : nil
        })
        func hasUserProducer(_ target: SceneDynamicTarget, key: String,
                             type: SceneDynamicValueType) -> Bool {
            let matches = propertyProgram.instructions.filter { $0.target == target }
            return matches.count == 1 && matches.first?.propertyKey == key
                && matches.first?.valueType == type
        }
        return bindings.compactMap { binding in
            var fact = binding
            let mayUseAuthored = !fact.canLowerToCompositor
            func usesAuthored(_ target: SceneDynamicTarget, as type: SceneDynamicValueType) -> Bool {
                mayUseAuthored && missingProperties.contains(target)
                    && propertyProgram.validation.definitionsByTarget[target]?.valueType == type
            }
            if fact.scriptSource != nil {
                guard let inputs = SceneScriptPropertyInputCodec.inputs(fact.scriptProperties),
                      SceneScriptPropertyInputCodec.liveConsumerTargets(
                        layerID: fact.sourceLayerID,
                        targetPath: SceneScriptPropertyTargetPath.encoded(fact.colorBindingPath),
                        inputs: inputs
                      ).isSubset(of: targets) else { return nil }
            }
            if let target = fact.colorPropertyTarget, let key = fact.colorUserPropertyKey {
                if usesAuthored(target, as: .vector3) { fact.authoredOnlyUniforms.insert(fact.colorKey) }
                else if !hasUserProducer(target, key: key, type: .vector3) { return nil }
            }
            if let target = fact.alphaPropertyTarget, let name = fact.alphaKey {
                if usesAuthored(target, as: .scalar) { fact.authoredOnlyUniforms.insert(name) }
                else {
                    guard targets.contains(target),
                          let range = propertyProgram.validation.definitionsByTarget[target]?.userPropertyNumericRange,
                          range.lowerBound >= 0, range.upperBound <= 1 else { return nil }
                }
            }
            for (name, key) in fact.scalarUserPropertyKeys {
                let target = SceneDynamicTarget.materialConstant(layerID: fact.sourceLayerID,
                    passIndex: 0, name: name, materialPath: fact.materialPath)
                if usesAuthored(target, as: .scalar) { fact.authoredOnlyUniforms.insert(name) }
                else if !hasUserProducer(target, key: key, type: .scalar) { return nil }
            }
            if !materialInstancesByLayerID.isEmpty || !namedLayerIDs.isEmpty {
                // Only an actual per-layer owner can block a shared model.
                guard !descriptor.layers.contains(where: {
                    (materialInstancesByLayerID[$0.id] != nil || namedLayerIDs.contains($0.id))
                        && $0.imagePath.map { normalized($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                            == fact.modelPath
                }) else { return nil }
            }
            return fact
        }
    }

    nonisolated static func compile(
        descriptor: SceneRenderDescriptor,
        materialInstancesByLayerID: [
            Int: SceneDocument.SceneLayerMaterialInstance
        ],
        scriptBindings: [SceneScriptBindingIR],
        materialPropertyTargets: Set<SceneDynamicTarget>,
        materialColorTargets: [String: SceneDynamicTarget] = [:],
        provenBindings: [SceneBaseMaterialColorModulationCompiler.Binding] = [],
        defaultScreenReflectionsEnabled: Bool = true
    ) -> SceneBaseMaterialProviderBindingProgram {
        _ = scriptBindings
        let provenModels = Set(provenBindings.map(\.modelPath))
        let loweredBindings = provenBindings.filter(\.canLowerToCompositor)
        let loweredModels = Set(loweredBindings.map(\.modelPath))
        let texturePropertyKeys = Set(descriptor.texturePropertyKeys)
        let passesByLayer = SceneMaterialPropertyBindingCompiler.imageMaterialPasses(descriptor: descriptor)
        var accepted: [Int: SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding] = [:]
        var rejected: [Int: String] = [:]

        for layer in descriptor.layers where layer.isImageRenderable {
            let materialPasses = passesByLayer[layer.id] ?? []
            var fallback: SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding.Fallback?
            let candidate: (
                source: SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding.Source,
                textureSlots: [String?],
                userTextureInputs: [SceneEffectTextureInput?]
            )?
            let instance = materialInstancesByLayerID[layer.id]
            let named = SceneNamedTextureReference.parse(instance?.textureSlots.first ?? nil)
            let usesDirectNamedSource = named != nil && layer.contentKind == "solid"
                && !materialPasses.contains { containsClaimedProvider($0.userTextureInputs,
                    texturePropertyKeys: texturePropertyKeys) }
            if let instance, instance.hasUserTextureOverride || usesDirectNamedSource {
                let instanceProviders = Set(claimedProviders(
                    instance.userTextureInputs,
                    texturePropertyKeys: texturePropertyKeys
                ))
                guard !instance.isMalformed, instance.unknownKeys.isEmpty else {
                    rejected[layer.id] = rejectionReason(
                        providers: instanceProviders,
                        suffix: "instance-shape-invalid"
                    )
                    continue
                }
                guard !instanceProviders.isEmpty
                    || (named != nil && instance.userTextureInputs.allSatisfy({ $0 == nil })) else { continue }
                guard instance.textureSlots.indices.contains(0),
                      let instanceFallback = instance.textureSlots[0],
                      resolveInstanceFallback(
                        instanceFallback,
                        layer: layer,
                        materialPasses: materialPasses,
                        named: named,
                        descriptor: descriptor,
                        materialInstancesByLayerID: materialInstancesByLayerID,
                        fallback: &fallback
                      ) else {
                    rejected[layer.id] = rejectionReason(
                        providers: instanceProviders,
                        suffix: "instance-fallback-mismatch"
                    )
                    continue
                }
                if fallback != nil {
                    guard instance.textureSlots.count == 1,
                          instance.combos.allSatisfy({
                            $0.key == "version" && (1...2).contains($0.value)
                          }) else {
                        rejected[layer.id] = rejectionReason(
                            providers: instanceProviders,
                            suffix: "instance-shape-unsupported"
                        )
                        continue
                    }
                }
                if instanceProviders.isEmpty, case let .named(reference) = fallback {
                    accepted[layer.id] = .init(layerID: layer.id, source: .layerInstance,
                        slotIndex: 0, provider: .named(reference))
                    continue
                }
                candidate = (
                    .layerInstance,
                    instance.textureSlots,
                    instance.userTextureInputs
                )
            } else {
                let claimedPasses = materialPasses.filter {
                    containsClaimedProvider(
                        $0.userTextureInputs,
                        texturePropertyKeys: texturePropertyKeys
                    )
                }
                guard claimedPasses.count <= 1 else {
                    let providers = Set(claimedPasses.flatMap {
                        claimedProviders(
                            $0.userTextureInputs,
                            texturePropertyKeys: texturePropertyKeys
                        )
                    })
                    rejected[layer.id] = providers.count == 1
                        ? "\(providers.first!.diagnosticPrefix)-multi-pass-unsupported"
                        : "base-material-provider-multi-pass-unsupported"
                    continue
                }
                guard let pass = claimedPasses.first else { continue }
                guard materialPasses.count == 1 else {
                    let provider = claimedProviders(
                        pass.userTextureInputs,
                        texturePropertyKeys: texturePropertyKeys
                    ).first
                    rejected[layer.id] = provider.map {
                        "\($0.diagnosticPrefix)-multi-pass-unsupported"
                    } ?? "base-material-provider-multi-pass-unsupported"
                    continue
                }
                candidate = (
                    .materialPass,
                    pass.textureSlots,
                    pass.userTextureInputs
                )
            }

            guard let candidate,
                  containsClaimedProvider(
                    candidate.userTextureInputs,
                    texturePropertyKeys: texturePropertyKeys
                  ) else {
                continue
            }
            let providers = Set(claimedProviders(
                candidate.userTextureInputs,
                texturePropertyKeys: texturePropertyKeys
            ))
            guard providers.count == 1, let provider = providers.first else {
                rejected[layer.id] = "base-material-provider-identity-conflict"
                continue
            }
            let occupied = candidate.userTextureInputs.indices.filter {
                candidate.userTextureInputs[$0] != nil
            }
            guard occupied == [0],
                  candidate.userTextureInputs[0]?.kind == provider.authoredKind,
                  candidate.userTextureInputs[0]?.value == provider.authoredName,
                  candidate.textureSlots.indices.contains(0),
                  candidate.textureSlots[0] != nil else {
                rejected[layer.id] =
                    "\(provider.diagnosticPrefix)-slot-shape-unsupported"
                continue
            }
            accepted[layer.id] = .init(
                layerID: layer.id,
                source: candidate.source,
                slotIndex: 0,
                provider: provider,
                fallback: fallback
            )
        }
        return .init(
            baseMaterialBindings: accepted,
            rejectedBaseMaterialReasons: rejected,
            lightingProfileByLayerID: SceneBaseMaterialLightingProfileCompiler
                .profiles(
                    descriptor: descriptor,
                    materialInstancesByLayerID: materialInstancesByLayerID,
                    materialPropertyTargets: materialPropertyTargets,
                    defaultScreenReflectionsEnabled: defaultScreenReflectionsEnabled
                ),
            sourceMaterialAlphaByLayerID: descriptor.layers.reduce(into: [:]) {
                result, layer in
                if let path = layer.imagePath,
                   provenModels.contains(normalized(path).trimmingCharacters(in: .whitespacesAndNewlines)) {
                    return
                }
                result[layer.id] = SceneMaterialPropertyBindingCompiler
                    .sourceMaterialAlpha(
                        layer: layer,
                        instance: materialInstancesByLayerID[layer.id],
                        passes: passesByLayer[layer.id] ?? [],
                        materialPropertyTargets: materialPropertyTargets
                    )
            },
            authoredMaterialColors: Dictionary(uniqueKeysWithValues: loweredBindings.map {
                ($0.modelPath, SIMD3<Float>($0.authoredColor))
            }),
            materialColorTargets: loweredBindings.reduce(into: materialColorTargets.filter {
                !provenModels.contains($0.key) || loweredModels.contains($0.key)
            }) { targets, fact in
                if let target = fact.colorPropertyTarget { targets[fact.modelPath] = target }
            },
            sourceMaterialAlphaByModel: Dictionary(uniqueKeysWithValues: loweredBindings.map { fact in
                let alpha: SceneBaseMaterialProviderBindingProgram.SourceMaterialAlpha
                if let target = fact.alphaPropertyTarget {
                    alpha = .property(target: target, fallback: fact.authoredAlpha)
                } else {
                    alpha = .constant(fact.authoredAlpha)
                }
                return (fact.modelPath, alpha)
            })
        )
    }

    private nonisolated static func containsClaimedProvider(
        _ inputs: [SceneEffectTextureInput?],
        texturePropertyKeys: Set<String>
    ) -> Bool {
        !claimedProviders(
            inputs,
            texturePropertyKeys: texturePropertyKeys
        ).isEmpty
    }

    private nonisolated static func claimedProviders(
        _ inputs: [SceneEffectTextureInput?],
        texturePropertyKeys: Set<String>
    ) -> [SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding.Provider] {
        inputs.compactMap { input in
            guard input?.kind != .userShortcut else { return nil }
            return switch input?.value {
            case SceneBaseMaterialProviderBindingProgram.currentIdentity:
                .current
            case SceneBaseMaterialProviderBindingProgram.previousIdentity:
                .previous
            case let value? where texturePropertyKeys.contains(value):
                SceneUserPropertyTextureIdentity(
                    propertyKey: value,
                    purpose: .premultipliedColor
                ).map {
                    SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding
                        .Provider.userProperty($0)
                }
            default:
                nil
            }
        }
    }

    private nonisolated static func resolveInstanceFallback(
        _ instanceFallback: String,
        layer: SceneRenderDescriptor.Layer,
        materialPasses: [SceneRenderDescriptor.MaterialPassDescriptor],
        named: SceneNamedTextureReference?,
        descriptor: SceneRenderDescriptor,
        materialInstancesByLayerID: [Int: SceneDocument.SceneLayerMaterialInstance],
        fallback: inout SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding.Fallback?
    ) -> Bool {
        var permitsAssetFallback = layer.proceduralSolidSource == .neutral
        if materialPasses.count == 1,
           let pass = materialPasses.first,
           pass.textureSlots.indices.contains(0),
           let loadedFallback = pass.textureSlots[0] {
            if normalized(instanceFallback) == normalized(loadedFallback) {
                if let named {
                    guard admitsNamedFallback(named, layer: layer, descriptor: descriptor,
                        materialInstancesByLayerID: materialInstancesByLayerID) else { return false }
                    fallback = .named(named)
                }
                return true
            }
            permitsAssetFallback = pass.textureSlots.count == 1
                && pass.shaderPath.map(SceneBuiltinShaderIdentity.isImage) == true
                && pass.combos.allSatisfy({ $0.key.lowercased() == "version" && (1...2).contains($0.value) })
                && pass.constantShaderValues.isEmpty && pass.userShaderValues.isEmpty
                && SceneVFSAssetPath(loadedFallback)
                    .map(SceneStockTextureSemanticRegistry.isNeutralColorCarrier) == true
        }
        // A solid instance may replace a built-in neutral default with its
        // authored fallback through the same asset-purpose path.
        guard permitsAssetFallback, layer.contentKind == "solid" else { return false }
        if let named {
            guard admitsNamedFallback(named, layer: layer, descriptor: descriptor,
                materialInstancesByLayerID: materialInstancesByLayerID) else { return false }
            fallback = .named(named)
            return true
        }
        guard let path = SceneVFSAssetPath(instanceFallback) else { return false }
        if SceneStockTextureSemanticRegistry.isNeutralColorCarrier(path) { return true }
        guard !path.value.hasPrefix("$"), !path.value.hasPrefix("_rt_"),
              SceneStockTextureSemanticRegistry.purpose(for: path) == nil else { return false }
        fallback = .asset(.init(path: path, purpose: .premultipliedColor))
        return true
    }

    private nonisolated static func admitsNamedFallback(
        _ named: SceneNamedTextureReference,
        layer: SceneRenderDescriptor.Layer,
        descriptor: SceneRenderDescriptor,
        materialInstancesByLayerID: [Int: SceneDocument.SceneLayerMaterialInstance]
    ) -> Bool {
        guard layer.contentKind == "solid",
              named.variant == .primary, named.providerLayerID != layer.id,
              layer.utilityLayer == nil, layer.puppetMeshPath == nil, layer.effects.isEmpty,
              layer.dependencyLayerIDs == [named.providerLayerID], layer.authoredDependencies.isEmpty,
              let provider = descriptor.layers.first(where: { $0.id == named.providerLayerID }),
              provider.isImageRenderable, provider.utilityLayer == nil, provider.puppetMeshPath == nil,
              provider.parentID == nil, provider.childLayerIDs.isEmpty, provider.effects.isEmpty,
              provider.dependencyLayerIDs.isEmpty, provider.authoredDependencies.isEmpty,
              materialInstancesByLayerID[provider.id] == nil
        else { return false }
        return true
    }

    private nonisolated static func rejectionReason(
        providers: Set<
            SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding.Provider
        >,
        suffix: String
    ) -> String {
        guard providers.count == 1, let provider = providers.first else {
            return "base-material-provider-\(suffix)"
        }
        return "\(provider.diagnosticPrefix)-\(suffix)"
    }

    private nonisolated static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").localizedLowercase
    }
}

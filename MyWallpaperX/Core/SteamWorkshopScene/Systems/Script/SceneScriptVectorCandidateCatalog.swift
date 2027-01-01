import Foundation

nonisolated extension SceneScriptVectorProgram {
    /// The load-time paint/particle projection only claims these targets.
    /// No resource discovery, material planning or prepared seed is needed yet.
    /// These targets cannot collide with a pass, material constant, or puppet owner.
    static func startupProjectionTargets(
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        timelineTargets: Set<SceneDynamicTarget>
    ) -> Set<SceneDynamicTarget> {
        var accepted: Set<SceneDynamicTarget> = []
        var duplicates: Set<SceneDynamicTarget> = []
        for (ordinal, binding) in scriptBindings.enumerated() where binding.owner.kind == .object {
            let candidate: SceneScriptVectorCandidate?
            switch binding.targetKey {
            case "visible":
                candidate = visibilityProjection(binding, authoredOrdinal: ordinal,
                    descriptor: descriptor, collectsImageReferences: false)
            case "colorn":
                candidate = objectVectorProjection(binding, authoredOrdinal: ordinal,
                    descriptor: descriptor, timelineTargets: timelineTargets)
            default: continue
            }
            if let target = candidate?.definition.target, !accepted.insert(target).inserted {
                duplicates.insert(target)
            }
        }
        return accepted.subtracting(duplicates)
    }

    static func project(
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        timelineTargets: Set<SceneDynamicTarget> = [],
        admittedLayerColorConsumerIDs: Set<Int> = [],
        shaderContracts: [SceneShaderContract] = [],
        excludedTargets: Set<SceneDynamicTarget> = [],
        preparedDescriptor: SceneRenderDescriptor? = nil
    ) -> SceneScriptVectorCandidateCatalog {
        let namedTextureDependencyLayerIDs =
            SceneNamedTextureDependencyReferenceAnalysis.participatingLayerIDs(
            in: descriptor.layers
        )
        let authoredCandidates = scriptBindings.enumerated().compactMap {
            authoredOrdinal, binding in
            projection(
                binding,
                authoredOrdinal: authoredOrdinal,
                descriptor: descriptor,
                timelineTargets: timelineTargets,
                admittedLayerColorConsumerIDs: admittedLayerColorConsumerIDs,
                namedTextureDependencyLayerIDs: namedTextureDependencyLayerIDs,
                preparedDescriptor: preparedDescriptor
            )
        }
        let projectedAuthored = SceneScriptVectorCandidateCatalog(
            candidates: authoredCandidates.filter { !excludedTargets.contains($0.definition.target) },
            materialBindings: []
        )
        let imageOwnerSources = SceneScriptQuickJSProgramCandidate.plannedOwnerSources(
            authoredDescriptor: descriptor, runtimeDescriptor: preparedDescriptor ?? descriptor,
            scriptBindings: scriptBindings, vectorProjection: projectedAuthored,
            plannedVectorTargets: projectedAuthored.targets,
            timelineTargets: timelineTargets, scalarExcludedTargets: excludedTargets,
            stringExcludedTargets: excludedTargets,
            excludedStandaloneCursorLayerIDs: Set(excludedTargets.union(projectedAuthored.duplicateTargets).compactMap {
                if case let .layer(id, .visibility) = $0 { return id }; return nil
            }), dynamicImageRequestsOnly: true
        )
        let dynamicModelPaths = Set(imageOwnerSources.flatMap {
            SceneScriptDynamicImageReferenceAnalysis.references(in: $0, descriptor: descriptor) ?? []
        }.map(\.modelPath))
        let materialBindings = SceneBaseMaterialColorModulationCompiler.compile(
            descriptor: descriptor,
            shaderContracts: shaderContracts,
            dynamicImageModelPaths: dynamicModelPaths,
            admittedLayerColorConsumerIDs: admittedLayerColorConsumerIDs
        )
        let materialCandidates = materialBindings.enumerated().compactMap {
            offset, binding in
            dynamicMaterialColorProjection(
                binding,
                authoredOrdinal: scriptBindings.count + offset
            )
        }
        let occupiedTargets = Set(
            (authoredCandidates + materialCandidates).map {
                $0.definition.target
            }
        )
        let modelSources = staticModelMaterialSources(descriptor)
        let staticModelMaterialCandidates = staticModelViewTintProjections(
            sources: modelSources,
            admittedLayerColorConsumerIDs: admittedLayerColorConsumerIDs,
            excluding: occupiedTargets,
            authoredOrdinalOffset:
                scriptBindings.count + materialCandidates.count
        )
        let modelValueCandidates = staticModelMaterialValueProjections(
            sources: modelSources,
            authoredOrdinalOffset: scriptBindings.count + materialCandidates.count
                + staticModelMaterialCandidates.count
        )
        return .init(candidates: (
            authoredCandidates + materialCandidates
                + staticModelMaterialCandidates + modelValueCandidates
        ).filter {
            !excludedTargets.contains($0.definition.target)
        }, materialBindings: materialBindings)
    }

    private struct StaticModelMaterialSources {
        struct Links {
            let valuePaths: [String]
            // Tint requires one physical link; duplicates and nil still count.
            let tintPath: String?
        }
        var layers: [(id: Int, model: String)] = []
        var links: [String: Links] = [:]
        var firstPasses: [String: SceneRenderDescriptor.MaterialPassDescriptor] = [:]
    }

    private static func staticModelMaterialSources(
        _ descriptor: SceneRenderDescriptor
    ) -> StaticModelMaterialSources {
        var sources = StaticModelMaterialSources()
        guard !descriptor.modelMaterialLinks.isEmpty, !descriptor.materialPasses.isEmpty else { return sources }
        sources.layers = descriptor.layers.compactMap { layer in
            layer.staticModelPath.map { (layer.id, normalizedMaterialPath($0)) }
        }
        let usedModels = Set(sources.layers.map(\.model))
        guard !usedModels.isEmpty else { return sources }
        var links: [String: [String?]] = [:]
        for link in descriptor.modelMaterialLinks {
            let model = normalizedMaterialPath(link.modelPath)
            guard usedModels.contains(model) else { continue }
            links[model, default: []].append(link.materialPath.map(normalizedMaterialPath))
        }
        var usedMaterials: Set<String> = []
        sources.links = links.mapValues { paths in
            let valuePaths = Set(paths.compactMap { $0 }).sorted()
            usedMaterials.formUnion(valuePaths)
            return .init(valuePaths: valuePaths, tintPath: paths.count == 1 ? paths[0] : nil)
        }
        guard !usedMaterials.isEmpty else { return sources }
        var ambiguous: Set<String> = []
        for pass in descriptor.materialPasses where pass.passIndex == 0 {
            let material = normalizedMaterialPath(pass.materialPath)
            guard usedMaterials.contains(material), !ambiguous.contains(material) else { continue }
            if sources.firstPasses.updateValue(pass, forKey: material) != nil {
                sources.firstPasses.removeValue(forKey: material)
                ambiguous.insert(material)
            }
        }
        return sources
    }

    /// External model materials already retain their authored value wrappers.
    /// Give each consumed field an ordinary per-layer VM owner and publish to
    /// the same material target used by properties and the model renderer.
    private static func staticModelMaterialValueProjections(
        sources: StaticModelMaterialSources,
        authoredOrdinalOffset: Int
    ) -> [SceneScriptVectorCandidate] {
        var candidates: [SceneScriptVectorCandidate] = []
        // Hidden model layers keep their owners; a peer may reveal them later.
        for layer in sources.layers {
            for material in sources.links[layer.model]?.valuePaths ?? [] {
                guard let pass = sources.firstPasses[material],
                      pass.staticModelMaterialBindings?.state != .rejected else { continue }
                let channels: [SceneStaticModelMaterialBindings.Channel] = [.alpha, .color, .brightness]
                var fields: [(name: String, type: SceneStaticModelMaterialBindings.ValueType)] = channels.compactMap { channel in
                    if let bindings = pass.staticModelMaterialBindings, bindings.state == .authored {
                        guard let binding = bindings.binding(for: channel), let key = binding.materialKey else { return nil }
                        return (key, binding.valueType)
                    }
                    return (channel.rawValue, channel == .color ? .vector3 : .scalar)
                }
                let claimedKeys = Set(fields.map(\.name))
                fields += [("emissivecolor", .vector3), ("emissivebrightness", .scalar)]
                    .filter { !claimedKeys.contains($0.0) }
                for (name, valueType) in fields {
                    guard let value = pass.constantShaderValues[name],
                          let source = value.scriptSource,
                          value.userBinding == nil,
                          value.userValueKind == nil || value.userValueKind == .null,
                          value.timeline == nil, value.timelineDiagnostics.isEmpty,
                          Set(value.bindingKeys).isSubset(of: ["script", "scriptproperties", "user", "value"]),
                          value.bindingKeys.contains("value"),
                          !value.bindingKeys.contains("scriptproperties") || value.scriptProperties != nil,
                          let inputs = SceneScriptPropertyInputCodec.inputs(value.scriptProperties ?? [:]),
                          let components = value.components,
                          components.count == (valueType == .vector3 ? 3 : 1),
                          components.allSatisfy({ $0.isFinite && Float($0).isFinite }) else { continue }
                    // The legacy numeric projection can drop malformed tokens.
                    // A new executable owner must account for the entire seed.
                    let tokens = value.rawValue.split(whereSeparator: { $0.isWhitespace || $0 == "," })
                    guard tokens.count == components.count,
                          zip(tokens, components).allSatisfy({ Double($0.0) == $0.1 }) else { continue }
                    let seed: SceneDynamicValue = valueType == .vector3
                        ? .vector3(components[0], components[1], components[2]) : .scalar(components[0])
                    candidates.append(.init(
                        authoredOrdinal: authoredOrdinalOffset + candidates.count,
                        source: source,
                        definition: .init(
                            target: .materialConstant(layerID: layer.id, passIndex: 0,
                                name: name, materialPath: material),
                            valueType: valueType == .vector3 ? .vector3 : .scalar,
                            authoredValue: seed
                        ),
                        properties: inputs,
                        livePropertyInputTargets: SceneScriptPropertyInputCodec.liveConsumerTargets(
                            layerID: layer.id,
                            targetPath: SceneScriptPropertyTargetPath.encoded([
                                .key("materials"), .key(material), .key("passes"), .index(0),
                                .key("constantshadervalues"), .key(name),
                            ]), inputs: inputs
                        ),
                        hasCurrentAnimation: false,
                        dynamicImageReferences: [],
                        requiresStatefulOwner: false,
                        evaluatesAfterSharedProviders: true,
                        dynamicMaterialModelPath: nil
                    ))
                }
            }
        }
        return candidates
    }

    /// A direct model's scripted back-facing tint is lowered into the existing
    /// layer-color dynamic slot only when that slot has no authored owner.
    /// The material field name selects the shared view-tint primitive; model,
    /// sample, path, and shader identity never select a visual algorithm.
    private static func staticModelViewTintProjections(
        sources: StaticModelMaterialSources,
        admittedLayerColorConsumerIDs: Set<Int>,
        excluding occupiedTargets: Set<SceneDynamicTarget>,
        authoredOrdinalOffset: Int
    ) -> [SceneScriptVectorCandidate] {
        var candidates: [SceneScriptVectorCandidate] = []
        for layer in sources.layers {
            let target = SceneDynamicTarget.layer(
                layerID: layer.id,
                field: .color
            )
            guard admittedLayerColorConsumerIDs.contains(layer.id),
                  !occupiedTargets.contains(target),
                  let materialPath = sources.links[layer.model]?.tintPath,
                  let pass = sources.firstPasses[materialPath],
                  let entry = pass.constantShaderValues.first(where: {
                    $0.key.localizedCaseInsensitiveCompare("tintback")
                        == .orderedSame
                  }),
                  entry.value.bindingKeys
                    == ["script", "scriptproperties", "value"],
                  entry.value.userValueKind == nil,
                  entry.value.timeline == nil,
                  entry.value.timelineDiagnostics.isEmpty,
                  let source = entry.value.scriptSource,
                  materialValueSource(source),
                  let properties = entry.value.scriptProperties,
                  let inputs = SceneScriptPropertyInputCodec.inputs(properties),
                  let components = entry.value.components,
                  components.count == 3,
                  components.allSatisfy({
                    $0.isFinite && (0 ... 1).contains($0)
                  }) else { continue }
            candidates.append(.init(
                authoredOrdinal: authoredOrdinalOffset + candidates.count,
                source: source,
                definition: .init(
                    target: target,
                    valueType: .vector3,
                    authoredValue: .vector3(
                        components[0], components[1], components[2]
                    )
                ),
                properties: inputs,
                livePropertyInputTargets: [],
                hasCurrentAnimation: false,
                dynamicImageReferences: [],
                requiresStatefulOwner: false,
                evaluatesAfterSharedProviders: false,
                dynamicMaterialModelPath: nil
            ))
        }
        return candidates
    }

    private static func normalizedMaterialPath(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedLowercase
    }

    private static func dynamicMaterialColorProjection(
        _ binding: SceneBaseMaterialColorModulationCompiler.Binding,
        authoredOrdinal: Int
    ) -> SceneScriptVectorCandidate? {
        guard let source = binding.scriptSource, materialValueSource(source) else { return nil }
        var properties: [String: SceneScriptPropertyInput] = [:]
        for entry in binding.scriptProperties {
            guard validName(entry.key),
                  let input = propertyInput(entry.value) else { return nil }
            properties[entry.key] = input
        }
        return .init(
            authoredOrdinal: authoredOrdinal,
            source: source,
            definition: .init(
                target: .materialConstant(
                    layerID: binding.sourceLayerID, passIndex: 0,
                    name: binding.colorKey, materialPath: binding.materialPath
                ),
                valueType: .vector3,
                authoredValue: .vector3(
                    binding.authoredColor.x,
                    binding.authoredColor.y,
                    binding.authoredColor.z
                )
            ),
            properties: properties,
            livePropertyInputTargets: SceneScriptPropertyInputCodec.liveConsumerTargets(
                layerID: binding.sourceLayerID,
                targetPath: SceneScriptPropertyTargetPath.encoded(binding.colorBindingPath),
                inputs: properties
            ),
            hasCurrentAnimation: false,
            dynamicImageReferences: [],
            requiresStatefulOwner: false,
            evaluatesAfterSharedProviders: false,
            dynamicMaterialModelPath: binding.modelPath,
            userPropertyInputKey: binding.colorUserPropertyKey
        )
    }

    private static func materialValueSource(_ source: String) -> Bool {
        guard source.utf8.count <= 65_536,
              source.range(
                of: #"(?m)(?<![A-Za-z0-9_$])export\s+function\s+(?:init|update)\s*\("#,
                options: .regularExpression
              ) != nil,
              !source.contains("\\u"), !source.contains("\\x") else {
            return false
        }
        let mutableDependencies = [
            "shared", "globalThis", "eval", "Function", "constructor",
            "thisLayer", "thisScene", "thisObject", "setTimeout",
            "setInterval", "requestAnimationFrame",
        ]
        return mutableDependencies.allSatisfy {
            !containsIdentifier($0, in: source)
        }
    }

    private static func projection(
        _ binding: SceneScriptBindingIR,
        authoredOrdinal: Int,
        descriptor: SceneRenderDescriptor,
        timelineTargets: Set<SceneDynamicTarget>,
        admittedLayerColorConsumerIDs: Set<Int>,
        namedTextureDependencyLayerIDs: Set<Int>,
        preparedDescriptor: SceneRenderDescriptor? = nil
    ) -> SceneScriptVectorCandidate? {
        if let candidate = puppetAnimationVisibilityProjection(
            binding, authoredOrdinal: authoredOrdinal, descriptor: descriptor
        ) { return candidate }
        if let candidate = visibilityProjection(
            binding,
            authoredOrdinal: authoredOrdinal,
            descriptor: descriptor
        ) {
            return candidate
        }
        if let candidate = effectVisibilityProjection(
            binding,
            authoredOrdinal: authoredOrdinal,
            descriptor: descriptor,
            preparedDescriptor: preparedDescriptor
        ) {
            return candidate
        }
        if let candidate = layerColorProjection(
            binding,
            authoredOrdinal: authoredOrdinal,
            descriptor: descriptor,
            admittedLayerColorConsumerIDs: admittedLayerColorConsumerIDs,
            namedTextureDependencyLayerIDs: namedTextureDependencyLayerIDs
        ) {
            return candidate
        }
        if let candidate = passVectorProjection(
            binding,
            authoredOrdinal: authoredOrdinal,
            descriptor: descriptor,
            timelineTargets: timelineTargets
        ) {
            return candidate
        }
        return objectVectorProjection(binding, authoredOrdinal: authoredOrdinal,
            descriptor: descriptor, timelineTargets: timelineTargets)
    }

    private static func objectVectorProjection(
        _ binding: SceneScriptBindingIR, authoredOrdinal: Int,
        descriptor: SceneRenderDescriptor, timelineTargets: Set<SceneDynamicTarget>
    ) -> SceneScriptVectorCandidate? {
        guard binding.owner.kind == .object,
              binding.valueType == .string,
              let sourceValue = binding.authoredValue?.stringValue,
              let authored = vector3(sourceValue),
              let objectIndex = binding.owner.objectIndex,
              let layerID = binding.owner.objectID,
              descriptor.layers.indices.contains(objectIndex) else { return nil }
        let layer = descriptor.layers[objectIndex]
        guard layer.id == layerID, layer.layerIndex == objectIndex else { return nil }
        let descriptorValue: [Float]?
        let target: SceneDynamicTarget
        let particleColor = binding.targetPath == [
            .key("objects"), .index(objectIndex), .key("instanceoverride"), .key("colorn"),
        ]
        if particleColor {
            guard binding.targetKey == "colorn", layer.contentKind == "particle",
                  let bound = layer.particleInstanceOverride?.normalizedColor,
                  bound.hasScript, bound.userPropertyKey == nil, !bound.hasAnimation,
                  case let .vector(values) = bound.value, values.count == 3 else { return nil }
            descriptorValue = values.map(Float.init)
            target = .particle(layerID: layerID, field: .normalizedColor)
        } else {
            guard binding.targetPath == [
                .key("objects"), .index(objectIndex), .key(binding.targetKey),
            ] else { return nil }
            switch binding.targetKey {
            case "origin":
                descriptorValue = layer.originXYZ
                if descriptor.camera.default2DOriginInputLayerID == layerID {
                    // The already admitted Combined Timeline keeps its sole clock/value.
                    // Mixed script/animation camera ownership is not a new profile here.
                    guard !timelineTargets.contains(.camera(.origin)) else { return nil }
                    target = .camera(.origin)
                } else {
                    target = .layer(layerID: layerID, field: .origin)
                }
            case "scale":
                descriptorValue = layer.scaleXYZ
                target = .layer(layerID: layerID, field: .scale)
            case "angles":
                descriptorValue = layer.anglesXYZ
                target = .layer(layerID: layerID, field: .angles)
            default:
                return nil
            }
        }
        let hasCurrentAnimation = timelineTargets.contains(target)
        let namedTransformInput = SceneUserPropertyBindingTarget.TransformField(rawValue: binding.targetKey) != nil
            && !particleColor && binding.userPropertyKey != nil
            && SceneScriptDynamicProviderHostContract.supports(keys: binding.wrapperKeys ?? [], host: .objectTransform)
        let validWrapper =
            namedTransformInput
            || (binding.wrapperKeys == ["script", "value"] && binding.properties.isEmpty)
            || SceneScriptDynamicProviderHostContract.supports(
                keys: binding.wrapperKeys ?? [],
                host: particleColor ? .particleValue : .objectVector
            )
            || (!particleColor && binding.wrapperKeys == ["animation", "script", "value"]
                && binding.properties.isEmpty && hasCurrentAnimation)
        guard validWrapper else { return nil }
        guard let descriptorValue, descriptorValue.count == 3,
              Float(authored.x).bitPattern == descriptorValue[0].bitPattern,
              Float(authored.y).bitPattern == descriptorValue[1].bitPattern,
              Float(authored.z).bitPattern == descriptorValue[2].bitPattern else {
            return nil
        }
        var properties: [String: SceneScriptPropertyInput] = [:]
        for entry in binding.properties {
            guard validName(entry.key),
                  let input = propertyInput(entry.value) else { return nil }
            properties[entry.key] = input
        }
        return .init(
            authoredOrdinal: authoredOrdinal,
            source: binding.source,
            definition: .init(
                target: target,
                valueType: .vector3,
                authoredValue: .vector3(authored.x, authored.y, authored.z)
            ),
            properties: properties,
            livePropertyInputTargets:
                SceneScriptPropertyInputCodec.liveConsumerTargets(
                    binding: binding,
                    inputs: properties
                ),
            hasCurrentAnimation: hasCurrentAnimation,
            dynamicImageReferences: [],
            requiresStatefulOwner: false,
            evaluatesAfterSharedProviders:
                properties.isEmpty
                    && sharedProviderProjectionSource(binding.source),
            dynamicMaterialModelPath: nil,
            userPropertyInputKey: namedTransformInput ? binding.userPropertyKey : nil,
            sourceLayerID: target == .camera(.origin) ? layerID : nil
        )
    }

    /// Object color scripts only become VM owners after launch planning has
    /// identified an existing typed consumer. Images and solids consume it in the
    /// one compositor; text consumes it while rerasterizing its canonical
    /// provider publication before any authored effect suffix executes.
    private static func layerColorProjection(
        _ binding: SceneScriptBindingIR,
        authoredOrdinal: Int,
        descriptor: SceneRenderDescriptor,
        admittedLayerColorConsumerIDs: Set<Int>,
        namedTextureDependencyLayerIDs: Set<Int>
    ) -> SceneScriptVectorCandidate? {
        let background = binding.targetKey == "backgroundcolor"
        guard binding.owner.kind == .object,
              background || binding.targetKey == "color",
              binding.valueType == .string,
              let sourceValue = binding.authoredValue?.stringValue,
              let authored = vector3(sourceValue),
              let objectIndex = binding.owner.objectIndex,
              let layerID = binding.owner.objectID,
              admittedLayerColorConsumerIDs.contains(layerID),
              descriptor.layers.indices.contains(objectIndex) else { return nil }
        let layer = descriptor.layers[objectIndex]
        let validWrapper =
            (binding.wrapperKeys == ["script", "value"]
                && binding.properties.isEmpty)
            || SceneScriptDynamicProviderHostContract.supports(
                keys: binding.wrapperKeys ?? [],
                host: .objectVector
            )
        guard validWrapper else { return nil }
        let target: SceneDynamicTarget
        if background && (layer.contentKind != "text" || layer.textStyle?.opaqueBackground != true) { return nil }
        switch layer.contentKind {
        case "solid":
            target = .layer(layerID: layerID, field: .color)
        case "image":
            guard layer.effects.isEmpty || layer.supportsUserPropertyImageSourceModulationConsumer else { return nil }
            target = .layer(layerID: layerID, field: .color)
        case "text":
            guard layer.text != nil, layer.textStyle != nil else { return nil }
            target = .text(layerID: layerID, field: background ? .backgroundColor : .color)
        case "spotLight":
            guard layer.spotLight != nil else { return nil }
            target = .layer(layerID: layerID, field: .color)
        case "directionalLight":
            guard layer.directionalLight != nil else { return nil }
            target = .layer(layerID: layerID, field: .color)
        case "tubeLight":
            guard layer.tubeLight != nil else { return nil }
            target = .layer(layerID: layerID, field: .color)
        default:
            return nil
        }
        guard layer.id == layerID,
              layer.layerIndex == objectIndex,
              layer.dependencyLayerIDs.isEmpty,
              layer.authoredDependencies.isEmpty,
              !namedTextureDependencyLayerIDs.contains(layerID),
              case nil = layer.utilityLayer,
              binding.targetPath == [
                  .key("objects"), .index(objectIndex), .key(binding.targetKey),
              ],
              let descriptorValue = background ? layer.textStyle?.backgroundColorRGB : layer.colorRGB,
              descriptorValue.count == 3,
              Float(authored.x).bitPattern == descriptorValue[0].bitPattern,
              Float(authored.y).bitPattern == descriptorValue[1].bitPattern,
              Float(authored.z).bitPattern == descriptorValue[2].bitPattern else {
            return nil
        }
        var properties: [String: SceneScriptPropertyInput] = [:]
        for entry in binding.properties {
            guard validName(entry.key),
                  let input = propertyInput(entry.value) else { return nil }
            properties[entry.key] = input
        }
        return .init(
            authoredOrdinal: authoredOrdinal,
            source: binding.source,
            definition: .init(
                target: target,
                valueType: .vector3,
                authoredValue: .vector3(authored.x, authored.y, authored.z)
            ),
            properties: properties,
            livePropertyInputTargets:
                SceneScriptPropertyInputCodec.liveConsumerTargets(
                    binding: binding,
                    inputs: properties
                ),
            hasCurrentAnimation: false,
            dynamicImageReferences: [],
            requiresStatefulOwner: false,
            evaluatesAfterSharedProviders: false,
            dynamicMaterialModelPath: nil
        )
    }

    /// Effect-level `visible` scripts (the stock media-thumbnail toggle family)
    /// drive the effect's activation, not the layer's. Handlers write
    /// `thisObject.visible`, which the C host stages for this effect-visibility
    /// target, so the owner needs the stateful construction for property-object
    /// access.
    /// Seed authority (D1): the guard deliberately reads the AUTHORED
    /// descriptor - the binding's seed must match the authored `visible`
    /// state, before any load projection (media matcher) flips the runtime
    /// state. The definition's seed reads the PREPARED descriptor when one is
    /// supplied - the frame snapshot's initial value must match the
    /// load-prepared state (hidden for matcher-flipped effects), while the
    /// script event lifecycle owns runtime values. Two distinct reads of two
    /// distinct descriptor states by design.
    private static func effectVisibilityProjection(
        _ binding: SceneScriptBindingIR,
        authoredOrdinal: Int,
        descriptor: SceneRenderDescriptor,
        preparedDescriptor: SceneRenderDescriptor? = nil
    ) -> SceneScriptVectorCandidate? {
        guard binding.owner.kind == .effect,
              binding.targetKey == "visible",
              binding.valueType == .boolean,
              binding.wrapperKeys == ["script", "value"],
              binding.properties.isEmpty,
              let effectIndex = binding.owner.effectIndex,
              let objectIndex = binding.owner.objectIndex,
              let layerID = binding.owner.objectID,
              binding.targetPath == [
                  .key("objects"), .index(objectIndex),
                  .key("effects"), .index(effectIndex), .key("visible"),
              ],
              descriptor.layers.indices.contains(objectIndex),
              descriptor.layers[objectIndex].id == layerID,
              descriptor.layers[objectIndex].layerIndex == objectIndex,
              descriptor.layers[objectIndex].effects.indices.contains(effectIndex)
        else { return nil }
        let effect = descriptor.layers[objectIndex].effects[effectIndex]
        guard effect.effectID == binding.owner.effectID,
              let authored = binding.authoredValue?.boolValue,
              (effect.visible ?? true) == authored else { return nil }
        // Prepared seed: same layer/effect identity in the prepared tree.
        // An identity mismatch falls back to the authored seed (fail-safe to
        // the pre-D1 behavior) instead of inventing a state.
        var preparedVisible = authored
        if let preparedDescriptor,
           preparedDescriptor.layers.indices.contains(objectIndex),
           preparedDescriptor.layers[objectIndex].id == layerID,
           preparedDescriptor.layers[objectIndex].layerIndex == objectIndex,
           preparedDescriptor.layers[objectIndex].effects.indices.contains(
               effectIndex
           ),
           preparedDescriptor.layers[objectIndex].effects[effectIndex]
               .effectID == effect.effectID {
            preparedVisible =
                preparedDescriptor.layers[objectIndex]
                .effects[effectIndex].visible ?? true
        }
        return .init(
            authoredOrdinal: authoredOrdinal,
            source: binding.source,
            definition: .init(
                target: .effectVisibility(
                    layerID: layerID,
                    effectIndex: effectIndex
                ),
                valueType: .bool,
                authoredValue: .bool(preparedVisible)
            ),
            properties: [:],
            livePropertyInputTargets: [],
            hasCurrentAnimation: false,
            dynamicImageReferences: [],
            requiresStatefulOwner: true,
            evaluatesAfterSharedProviders: false,
            dynamicMaterialModelPath: nil,
            effectVisibilityGetterSeed: authored
        )
    }

    /// A nested animation owner must never inherit the parent image's visible
    /// target or layer property object. Both ordinal and ID bind its metadata.
    private static func puppetAnimationVisibilityProjection(
        _ binding: SceneScriptBindingIR,
        authoredOrdinal: Int,
        descriptor: SceneRenderDescriptor
    ) -> SceneScriptVectorCandidate? {
        guard binding.targetKey == "visible",
              let authored = binding.authoredValue?.boolValue,
              let identity = SceneScriptPuppetAnimationBridge.preparedBindingIdentity(
                  binding, descriptor: descriptor),
              let animationID = identity.animationLayerID,
              let properties = SceneScriptPropertyInputCodec.inputs(binding.properties)
        else { return nil }
        let layerID = identity.layerID
        return .init(
            authoredOrdinal: authoredOrdinal, source: binding.source,
            definition: .init(target: ScenePuppetAnimationPropertyTarget.visibility(
                layerID: layerID, animationLayerID: animationID),
                valueType: .bool, authoredValue: .bool(authored)),
            properties: properties,
            livePropertyInputTargets: SceneScriptPropertyInputCodec.liveConsumerTargets(
                binding: binding, inputs: properties),
            hasCurrentAnimation: false, dynamicImageReferences: [],
            requiresStatefulOwner: true, evaluatesAfterSharedProviders: false,
            dynamicMaterialModelPath: nil,
            puppetAnimationIdentity: identity
        )
    }

    private static func visibilityProjection(
        _ binding: SceneScriptBindingIR,
        authoredOrdinal: Int,
        descriptor: SceneRenderDescriptor,
        collectsImageReferences: Bool = true
    ) -> SceneScriptVectorCandidate? {
        guard binding.owner.kind == .object,
              binding.targetKey == "visible",
              binding.valueType == .boolean,
              let authored = binding.authoredValue?.boolValue,
              let objectIndex = binding.owner.objectIndex,
              let layerID = binding.owner.objectID,
              descriptor.layers.indices.contains(objectIndex) else { return nil }
        let layer = descriptor.layers[objectIndex]
        guard layer.id == layerID,
              layer.layerIndex == objectIndex,
              binding.targetPath == [
                  .key("objects"), .index(objectIndex), .key("visible"),
              ] else { return nil }
        let validWrapper =
            (binding.wrapperKeys == ["script", "value"]
                && binding.properties.isEmpty)
            || SceneScriptDynamicProviderHostContract.supports(
                keys: binding.wrapperKeys ?? [],
                host: .objectVisibility
            )
        guard validWrapper else { return nil }
        var properties: [String: SceneScriptPropertyInput] = [:]
        for entry in binding.properties {
            guard validName(entry.key),
                  let input = propertyInput(entry.value) else { return nil }
            properties[entry.key] = input
        }
        return .init(
            authoredOrdinal: authoredOrdinal,
            source: binding.source,
            definition: .init(
                target: .layer(layerID: layerID, field: .visibility),
                valueType: .bool,
                authoredValue: .bool(authored)
            ),
            properties: properties,
            livePropertyInputTargets:
                SceneScriptPropertyInputCodec.liveConsumerTargets(
                    binding: binding,
                    inputs: properties
                ),
            hasCurrentAnimation: false,
            dynamicImageReferences: collectsImageReferences
                ? SceneScriptDynamicImageReferenceAnalysis.references(in: binding.source, descriptor: descriptor) ?? []
                : [],
            requiresStatefulOwner: true,
            evaluatesAfterSharedProviders: false,
            dynamicMaterialModelPath: nil,
            userPropertyInputKey: binding.userPropertyKey
        )
    }

    /// This is deliberately narrower than general Vec3 execution. It does not
    /// interpret a visual algorithm; it identifies only direct, side-effect-
    /// free `shared` component reads whose missing first value can become ready
    /// after an earlier/later authored producer commits. Anything with local
    /// state, calls, control flow or host writes keeps the normal fail-once
    /// owner policy.
    private static func sharedProviderProjectionSource(_ source: String) -> Bool {
        guard source.utf8.count <= 65_536,
              containsIdentifier("shared", in: source),
              !source.contains("\\u"), !source.contains("\\x") else {
            return false
        }
        var normalized = source
        let removablePatterns = [
            #"(?s)/\*.*?\*/"#,
            #"(?m)//[^\r\n]*"#,
            #"(?m)^\s*['\"]use strict['\"];?\s*$"#,
            #"(?m)^\s*export\s+let\s+__workshopId\s*=\s*['\"][^'\"]*['\"];?\s*$"#,
        ]
        for pattern in removablePatterns {
            normalized = normalized.replacingOccurrences(
                of: pattern,
                with: "",
                options: .regularExpression
            )
        }
        normalized = normalized.replacingOccurrences(
            of: #"\s+"#,
            with: "",
            options: .regularExpression
        )
        return normalized.range(
            of: #"^exportfunctionupdate\(value\)\{(?:value\.(?:x|y|z)=[+-]?shared(?:\.[A-Za-z_$][A-Za-z0-9_$]*)+;){1,3}returnvalue;?\}$"#,
            options: .regularExpression
        ) != nil
    }

    private static func containsIdentifier(
        _ identifier: String,
        in source: String
    ) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: identifier)
        return source.range(
            of: "(?<![A-Za-z0-9_$])\(escaped)(?![A-Za-z0-9_$])",
            options: .regularExpression
        ) != nil
    }

    private static func passVectorProjection(
        _ binding: SceneScriptBindingIR,
        authoredOrdinal: Int,
        descriptor: SceneRenderDescriptor,
        timelineTargets: Set<SceneDynamicTarget>
    ) -> SceneScriptVectorCandidate? {
        guard binding.owner.kind == .pass,
              binding.valueType == .string,
              let sourceValue = binding.authoredValue?.stringValue,
              let objectIndex = binding.owner.objectIndex,
              let layerID = binding.owner.objectID,
              let effectIndex = binding.owner.effectIndex,
              let passIndex = binding.owner.passIndex,
              descriptor.layers.indices.contains(objectIndex) else { return nil }
        let layer = descriptor.layers[objectIndex]
        guard layer.id == layerID, layer.layerIndex == objectIndex,
              layer.effects.indices.contains(effectIndex) else { return nil }
        let effect = layer.effects[effectIndex]
        guard effect.effectID == binding.owner.effectID,
              effect.passes.indices.contains(passIndex) else { return nil }
        let pass = effect.passes[passIndex]
        let name = binding.targetKey
        guard pass.passIndex == passIndex, pass.id == binding.owner.passID,
              !name.isEmpty,
              binding.targetPath == passConstantPath(
                  objectIndex: objectIndex, effectIndex: effectIndex,
                  passIndex: passIndex, name: name
              ),
              let descriptorValue = pass.constantShaderValues[name],
              descriptorValue.scriptSource == binding.source else {
            return nil
        }
        // A named property has already resolved the descriptor's current
        // value. Compare its retained input identity, not that current value
        // with the original fallback. Unbound wrappers still require exact
        // component agreement below.
        let namedPropertyInput = binding.userPropertyKey.map {
            !$0.isEmpty && $0 == descriptorValue.userBinding
                && descriptorValue.userValueKind == .string
                && binding.wrapperKeys == descriptorValue.bindingKeys
                && descriptorValue.components?.count == 3
                && descriptorValue.components?.allSatisfy(\.isFinite) == true
        } == true
        let definition: SceneDynamicTargetDefinition
        if let authored = vector2(sourceValue),
           descriptorValue.components?.count == 2,
           descriptorValue.components?[0].bitPattern == authored.x.bitPattern,
           descriptorValue.components?[1].bitPattern == authored.y.bitPattern {
            definition = .init(
                target: .effectConstant(
                    layerID: layerID, effectIndex: effectIndex,
                    passIndex: passIndex, name: name
                ),
                valueType: .vector2,
                authoredValue: .vector2(authored.x, authored.y)
            )
        } else if let authored = vector3(sourceValue),
                  descriptorValue.components?.count == 3,
                  namedPropertyInput || (
                    descriptorValue.components?[0].bitPattern == authored.x.bitPattern
                    && descriptorValue.components?[1].bitPattern == authored.y.bitPattern
                    && descriptorValue.components?[2].bitPattern == authored.z.bitPattern
                  ) {
            definition = .init(
                target: .effectConstant(
                    layerID: layerID, effectIndex: effectIndex,
                    passIndex: passIndex, name: name
                ),
                valueType: .vector3,
                authoredValue: .vector3(authored.x, authored.y, authored.z)
            )
        } else {
            return nil
        }
        let hasCurrentAnimation = timelineTargets.contains(definition.target)
        let validWrapper =
            (binding.wrapperKeys == ["animation", "script", "value"]
                && binding.properties.isEmpty
                && descriptorValue.userValueKind == nil
                && hasCurrentAnimation)
            || (binding.wrapperKeys == ["script", "value"]
                && binding.properties.isEmpty
                && descriptorValue.userValueKind == nil)
            || (SceneScriptDynamicProviderHostContract
                .supports(
                    keys: binding.wrapperKeys ?? [],
                    host: .passConstant
                )
                && (descriptorValue.userValueKind == nil
                    || descriptorValue.userValueKind == .null))
            || (binding.wrapperKeys == ["script", "user", "value"]
                && binding.properties.isEmpty
                && (descriptorValue.userValueKind == .null
                    || (namedPropertyInput && definition.valueType == .vector3)))
            || (binding.wrapperKeys == ["script", "scriptproperties", "user", "value"]
                && namedPropertyInput && definition.valueType == .vector3)
        guard validWrapper else { return nil }
        var properties: [String: SceneScriptPropertyInput] = [:]
        for entry in binding.properties {
            guard validName(entry.key),
                  let input = propertyInput(entry.value) else { return nil }
            properties[entry.key] = input
        }
        return .init(
            authoredOrdinal: authoredOrdinal,
            source: binding.source,
            definition: definition,
            properties: properties,
            livePropertyInputTargets:
                SceneScriptPropertyInputCodec.liveConsumerTargets(
                    binding: binding,
                    inputs: properties
                ),
            hasCurrentAnimation: hasCurrentAnimation,
            dynamicImageReferences: [],
            requiresStatefulOwner: false,
            evaluatesAfterSharedProviders: false,
            dynamicMaterialModelPath: nil,
            userPropertyInputKey: namedPropertyInput ? binding.userPropertyKey : nil
        )
    }

    static func passConstantPath(
        objectIndex: Int, effectIndex: Int, passIndex: Int, name: String
    ) -> [SceneScriptBindingPathComponent] {
        [
            .key("objects"), .index(objectIndex),
            .key("effects"), .index(effectIndex),
            .key("passes"), .index(passIndex),
            .key("constantshadervalues"), .key(name),
        ]
    }

    static func propertyInput(
        _ value: SceneJSONValue
    ) -> SceneScriptPropertyInput? {
        SceneScriptPropertyInputCodec.propertyInput(value)
    }

    static func vector3(_ value: String) -> SIMD3<Double>? {
        SceneScriptPropertyInputCodec.vector3(value)
    }

    static func vector2(_ value: String) -> SIMD2<Double>? {
        SceneScriptPropertyInputCodec.vector2(value)
    }

    static func validName(_ value: String) -> Bool {
        SceneScriptPropertyInputCodec.validName(value)
    }
}

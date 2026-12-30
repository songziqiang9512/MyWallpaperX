import Foundation

nonisolated struct SceneRenderDescriptor: Codable {
    nonisolated struct LightingDescriptor: Codable {
        let ambientColorRGB: [Float]?
        let skylightColorRGB: [Float]?
        var lightClasses: SceneDocument.GeneralDescriptor.LightClassesDescriptor = .init()
        var distanceFog: SceneDocument.GeneralDescriptor.DistanceFog? = nil
    }

    // Scene camera + ortho box derived from scene.json `camera` and
    // `general.orthogonalprojection`. eye/center/up are in world coords.
    // ortho dimensions define the view volume (centered on the camera in
    // view space). clearColor is the scene background (0..1 RGB).
    nonisolated struct CameraDescriptor: Codable {
        nonisolated struct ShakeDescriptor: Codable {
            let enabled: Bool?
            let amplitude: Float?
            let roughness: Float?
            let speed: Float?
        }

        let eye: [Float]
        let center: [Float]
        let up: [Float]
        let orthoWidth: Float?
        let orthoHeight: Float?
        /// Nil for descriptors predating preservation of the authored mode.
        var authoredOrthographicProjectionActive: Bool? = nil
        var bloom: SceneBloomConfiguration = .disabled
        var preservesSceneColorInSDR: Bool? = nil
        var fovDegrees: Float? = nil
        var perspectiveOverrideFOVDegrees: Float? = nil
        var generalZoom: Float? = nil
        /// Prepared source identity for the bounded default 2D camera inputs.
        var default2DInputLayerID: Int? = nil
        /// Only an admitted origin field transfers the source layer's origin lane.
        var default2DOriginInputLayerID: Int? = nil
        let nearZ: Float
        let farZ: Float
        let clearColor: [Float]   // [r, g, b]
        let clearEnabled: Bool
        let parallaxEnabled: Bool
        let parallaxAmount: Float
        let parallaxDelay: Float
        let parallaxMouseInfluence: Float
        let shake: ShakeDescriptor
    }

    let entryPath: String
    let camera: CameraDescriptor
    var lighting: LightingDescriptor? = nil
    var hdrEnabled: Bool = false
    var transparentSorting: Bool? = nil
    var generalTimelines: [SceneDocument.SceneGeneralTimeline]? = nil
    var generalTimelineDiagnostics: [String]? = nil

    nonisolated var colorTargetFormat: SceneGraphRenderTargetPlan.TextureFormat {
        hdrEnabled ? .rgba16f : .rgbaBackbuffer
    }
    var persistsSceneColor: Bool { hdrEnabled || camera.preservesSceneColorInSDR == true }
    var keepsSceneColorHistory: Bool { persistsSceneColor && !camera.clearEnabled }
    var layers: [Layer]
    let rootLayerIDs: [Int]
    let renderOrderLayerIDs: [Int]
    let renderOrderPolicy: String
    let modelMaterialLinks: [ModelMaterialLink]
    let materialPasses: [MaterialPassDescriptor]
    /// Launch-qualified model defaults reused by prepared dynamic image templates.
    var preparedImageMaterialStatesByModelPath: [String: SceneMaterialRenderState]? = nil
    let effectDefinitions: [SceneEffectDefinition]
#if DEBUG
    var effectDefinitionDiagnostics: [SceneEffectDefinitionDiagnostic] = []
#endif
    let shaderReferences: [String]
    let textureReferences: [String]
#if DEBUG
    var missingResources: [String] = []
    var builtInReferenceCount = 0
    var runtimeProvidedReferenceCount = 0
#endif
    let texturePropertyKeys: [String]
    /// Launch preparation includes dormant model templates as well as layers.
    nonisolated var requiresImageDepthAttachment: Bool {
        layers.contains {
            $0.utilityLayer?.framebufferSource != nil
                || $0.imageMaterialRenderState?.requiresDepthAttachment == true
        } || preparedImageMaterialStatesByModelPath?.values.contains {
            $0.requiresDepthAttachment
        } == true
    }

    /// Hidden authored layers can become visible; unadmitted dynamic models
    /// alone must not cause an unused terminal pipeline to be prepared.
    nonisolated var requiresImageAdditiveRGB: Bool {
        layers.contains { $0.imageMaterialRenderState?.supportsImageAdditiveRGB == true }
    }

    nonisolated var requiresImageNormalDepth: Bool {
        preparedImageMaterialStatesByModelPath?.values.contains(where: \.supportsImageNormalDepth) == true
    }
#if DEBUG
    var firstStageRendererGaps: [String] = []
#endif

#if DEBUG
    nonisolated var isResourceComplete: Bool {
        missingResources.isEmpty
    }
#endif
}

nonisolated struct SceneRenderDescriptorBuilder {
    nonisolated func build(
        project: SceneProject,
        sceneDocument: SceneDocument,
        assetCatalog: SceneAssetCatalog,
        resourceReferences: SceneResourceReferenceIndex? = nil,
        capabilityProfile: SceneCapabilityProfile? = nil,
        directStaticModelMaterialLinks: [
            SceneRenderDescriptor.ModelMaterialLink
        ] = [],
        usesHDRWorkingDomain: Bool = true,
        appliesBloom: Bool = true,
        checkCancellation: (() throws -> Void)? = nil
    ) rethrows -> SceneRenderDescriptor? {
        try checkCancellation?()
        // Keep the authored array as the object owner. Use compact indices for
        // parent and attachment lookups, and reject duplicate IDs in that same pass.
        let objects = sceneDocument.objects
        var objectIndices: [Int: Int] = [:]
        var rootLayerIDs: [Int] = []
        var renderOrderLayerIDs: [Int] = []
        var childIDsByParentID: [Int: [Int]] = [:]
        if !objects.isEmpty {
            objectIndices.reserveCapacity(objects.count)
            renderOrderLayerIDs.reserveCapacity(objects.count)
        }
        for (index, object) in objects.enumerated() {
            guard objectIndices.updateValue(index, forKey: object.id) == nil else { return nil }
            renderOrderLayerIDs.append(object.id)
            if let parentID = object.parentID {
                childIDsByParentID[parentID, default: []].append(object.id)
            } else {
                rootLayerIDs.append(object.id)
            }
        }
        let sortedChildIDs = childIDsByParentID.mapValues { $0.sorted() }
        let models = assetCatalog.models
        let modelIndicesByPath = Dictionary(uniqueKeysWithValues:
            models.indices.map { (models[$0].relativePath, $0) })
        var attachmentFramesByModel: [Int: [String: [Float]]] = [:]
        func parentAttachmentBindFrame(for object: SceneDocument.SceneObject) -> [Float]? {
            guard let name = object.attachmentName, let parentID = object.parentID,
                  let parentIndex = objectIndices[parentID], let path = objects[parentIndex].imagePath,
                  let modelIndex = modelIndicesByPath[path] else { return nil }
            if let frames = attachmentFramesByModel[modelIndex] { return frames[name] }
            let attachments = models[modelIndex].puppetAttachments
            guard !attachments.isEmpty else { return nil }
            let frames = Dictionary(uniqueKeysWithValues: attachments.lazy.filter(\.isNamedBinding).map {
                ($0.name, $0.sceneBindFrameColumnMajor)
            })
            attachmentFramesByModel[modelIndex] = frames
            return frames[name]
        }
        let solidModelPaths = Set(
            assetCatalog.models.filter(\.isSolidLayer).map { $0.relativePath.localizedLowercase }
        )
        let sourceModels = Dictionary(grouping: assetCatalog.models) {
            SceneModelResourceIdentity($0.relativePath).value
        }
        let sourceMaterials = Dictionary(grouping: assetCatalog.materials) {
            SceneModelResourceIdentity($0.relativePath).value
        }
        let imageMaterialFacts = preparedImageMaterialFacts(
            models: sourceModels, materials: sourceMaterials,
            shaderContracts: assetCatalog.shaderContracts)
        let preparesNativeImageState = sceneDocument.general.orthoWidth == nil
            && sceneDocument.general.orthoHeight == nil
            && sceneDocument.general.fovDegrees.map { $0.isFinite && $0 > 0 && $0 < 180 } == true
            && sceneDocument.general.nearZ.map { $0.isFinite && $0 > 0 } != false
            && sceneDocument.general.farZ.map {
                $0.isFinite && $0 > (sceneDocument.general.nearZ ?? 0.01)
            } != false
        let hasNativeWorldModel = !directStaticModelMaterialLinks.isEmpty
        let preparedModelStates = imageMaterialFacts.compactMapValues { fact in
            guard preparesNativeImageState || fact.state?.supportsImageAdditiveRGB == true
            else { return nil as SceneMaterialRenderState? }
            return fact.state
        }

        func ordinaryMipSource(forParentsOf object: SceneDocument.SceneObject) -> SceneRenderDescriptor.ColorMipSource? {
            var source = SceneRenderDescriptor.ColorMipSource.ordinary
            var child = object
            var visited: Set<Int> = [child.id]
            while let parentID = child.parentID {
                guard child.attachmentName == nil, visited.insert(parentID).inserted,
                      let parentIndex = objectIndices[parentID] else { return nil }
                let parent = objects[parentIndex]
                guard parent.effects.isEmpty else { return nil }
                switch contentKind(for: parent, solidModelPaths: solidModelPaths) {
                case "container":
                    break
                case "image":
                    guard let path = parent.imagePath, let index = modelIndicesByPath[path],
                          models[index].puppetPath == nil, parent.staticModelPath == nil,
                          parent.materialInstance == nil, parent.dependencyLayerIDs.isEmpty,
                          parent.authoredDependencies.isEmpty,
                          parent.shape == nil || parent.shape == "quad" else { return nil }
                    source = .projectedOrdinary
                default:
                    return nil
                }
                child = parent
            }
            return source
        }

        let hdrEnabled = sceneDocument.general.hdrEnabled && usesHDRWorkingDomain
        let suppressesHDRGain = sceneDocument.general.hdrEnabled && !hdrEnabled
        var descriptor = SceneRenderDescriptor(
            entryPath: project.entryPath,
            camera: cameraDescriptor(from: sceneDocument, hdrEnabled: hdrEnabled, appliesBloom: appliesBloom),
            lighting: .init(
                ambientColorRGB: sceneDocument.general.ambientColorRGB,
                skylightColorRGB: sceneDocument.general.skylightColorRGB,
                lightClasses: sceneDocument.general.lightClasses,
                distanceFog: sceneDocument.general.distanceFog
            ),
            hdrEnabled: hdrEnabled,
            transparentSorting: sceneDocument.general.transparentSorting,
            generalTimelines: sceneDocument.general.timelines,
            generalTimelineDiagnostics: sceneDocument.general.timelineDiagnostics,
            layers: objects.enumerated().map { index, object in
                let utilityLayer = object.utilityLayer ?? framebufferSourceUtility(
                    for: object, document: sceneDocument,
                    models: sourceModels, materials: sourceMaterials,
                    childIDsByParentID: sortedChildIDs,
                    objectIndices: objectIndices
                )
                let contentKind = utilityLayer?.kind.rawValue
                    ?? contentKind(for: object, solidModelPaths: solidModelPaths)
                let modelMetadata = object.imagePath.flatMap { modelIndicesByPath[$0] }.map { models[$0] }
                let puppetMeshPath = modelMetadata?.puppetPath
                var layer = SceneRenderDescriptor.Layer(
                    id: object.id,
                    layerIndex: index,
                    name: object.name,
                    initialConfiguration: object.authoredValue,
                    cameraPath: object.cameraPath,
                    contentKind: contentKind,
                    imagePath: object.imagePath,
                    staticBaseTexturePath: object.materialInstance.flatMap { instance in
                        guard !instance.isMalformed else { return nil }
                        if !instance.userTextureInputs.allSatisfy({ $0 == nil }) {
                            // No macOS shortcut icon producer is registered. An
                            // unbound ordinary solid keeps its authored albedo.
                            // Other providers and material shapes retain admission.
                            guard contentKind == "solid",
                                  puppetMeshPath == nil,
                                  instance.unknownKeys.isEmpty,
                                  instance.textureSlots.count == 1,
                                  instance.userTextureInputs.first??.kind == .userShortcut,
                                  instance.userTextureInputs.dropFirst().allSatisfy({ $0 == nil })
                            else { return nil }
                        }
                        return instance.textureSlots.first ?? nil
                    },
                    staticModelPath: object.staticModelPath,
                    modelShadowCastIntent: object.modelShadowCastIntent,
                    usesPerspective: object.usesPerspective,
                    particlePath: object.particlePath,
                    pointLight: object.pointLight,
                    spotLight: object.spotLight,
                    directionalLight: object.directionalLight,
                    tubeLight: object.tubeLight,
                    particleInstanceOverride: object.particleInstanceOverride,
                    utilityLayer: utilityLayer,
                    dependencyLayerIDs: object.dependencyLayerIDs,
                    authoredDependencies: object.authoredDependencies,
                    parentID: object.parentID,
                    childLayerIDs: sortedChildIDs[object.id] ?? [],
                    attachmentName: object.attachmentName,
                    parentAttachmentBindFrame: parentAttachmentBindFrame(for: object),
                    puppetAnimationLayers: object.puppetAnimationLayers,
                    solid: object.solid,
                    visible: object.visible,
                    alpha: object.alpha,
                    displayScriptOwnership: object.displayScriptOwnership,
                    colorRGB: padVector(object.colorRGB, length: 3, fill: 1),
                    colorBlendMode: object.colorBlendMode,
                    clampUVs: object.clampUVs,
                    noInterpolation: object.noInterpolation,
                    brightness: suppressesHDRGain ? nil : object.brightness,
                    imageAlignment: object.imageAlignment,
                    origin: object.origin,
                    size: object.size,
                    scale: object.scale,
                    scaleHasScript: object.scaleHasScript,
                    angles: object.angles,
                    originHasScript: object.originHasScript,
                    anglesHasScript: object.anglesHasScript,
                    originXYZ: padVector(parseVector(object.origin), length: 3, fill: 0),
                    sizeWH: layerSizeWH(
                        explicit: parseVector(object.size),
                        modelDeclared: modelMetadata?.declaredSizeWH
                    ),
                    scaleXYZ: padVector(parseVector(object.scale), length: 3, fill: 1),
                    anglesXYZ: padVector(parseVector(object.angles), length: 3, fill: 0),
                    parallaxDepthXY: padVector(parseVector(object.parallaxDepth), length: 2, fill: 0),
                    disablesParallaxPropagation: object.disablesParallaxPropagation,
                    timelines: object.timelines,
                    timelineDiagnostics: object.timelineDiagnostics,
                    particleTimelines: object.particleTimelines,
                    particleTimelineDiagnostics: object.particleTimelineDiagnostics,
                    modelCropOffsetXY: modelMetadata?.cropOffsetXY,
                    puppetMeshPath: puppetMeshPath,
                    text: object.text,
                    textStyle: object.textStyle,
                    scriptBindings: object.scriptBindings,
                    textureAnimationScripts: object.textureAnimationScripts,
                    hasInlineScript: object.hasInlineScript,
                    effects: effectDescriptors(from: object),
                    effectFiles: object.effectFiles,
                    texturePaths: object.texturePaths
                )
                let facts = object.imagePath.flatMap { imageMaterialFacts[SceneModelResourceIdentity($0).value] }
                layer.proceduralSolidSource = facts?.procedural
                let plainImage = layer.contentKind == "image" && object.materialInstance == nil
                if plainImage, let source = facts?.colorMipSource, utilityLayer == nil,
                   puppetMeshPath == nil, object.staticModelPath == nil,
                   layer.childLayerIDs.isEmpty || (layer.parentID == nil && layer.effects.isEmpty),
                   layer.dependencyLayerIDs.isEmpty, layer.authoredDependencies.isEmpty,
                   object.shape == nil || object.shape == "quad" {
                    switch source {
                    case .ordinary, .projectedOrdinary:
                        if layer.parentID == nil {
                            layer.colorMipSource = source
                        } else if layer.effects.isEmpty {
                            layer.colorMipSource = ordinaryMipSource(forParentsOf: object)
                        }
                    case .litCapture, .userPropertyFallback:
                        if layer.parentID == nil && layer.effects.isEmpty {
                            layer.colorMipSource = source
                        }
                    }
                }
                let acceptsMaterialState: Bool
                if facts?.state?.supportsImageNormalDepth == true {
                    acceptsMaterialState = preparesNativeImageState && layer.usesPerspective != false
                        && plainImage && layer.effects.isEmpty
                        && layer.dependencyLayerIDs.isEmpty && layer.authoredDependencies.isEmpty
                } else {
                    acceptsMaterialState = facts?.state?.supportsImageAdditiveRGB == true
                        ? plainImage : preparesNativeImageState
                }
                if acceptsMaterialState, layer.isImageRenderable, utilityLayer == nil,
                   puppetMeshPath == nil, object.staticModelPath == nil,
                   object.shape == nil || object.shape == "quad",
                   (object.colorBlendMode ?? 0) == 0,
                   object.materialInstance?.isMalformed != true,
                   object.materialInstance?.unknownKeys.isEmpty != false {
                    layer.imageMaterialRenderState = facts?.state
                }
                if preparesNativeImageState, contentKind == "text",
                   (layer.colorBlendMode ?? 0) == 0,
                   case let .object(fields)? = object.authoredValue {
                    let authoredDepthTest = fields["depthtest"]
                    layer.imageMaterialRenderState = .compileTextDepth(authoredDepthTest?.stringValue,
                        useReadOnlyDefault: hasNativeWorldModel && authoredDepthTest == nil)
                }
                return layer
            },
            rootLayerIDs: rootLayerIDs,
            renderOrderLayerIDs: renderOrderLayerIDs,
            renderOrderPolicy: "source-order",
            modelMaterialLinks: modelMaterialLinks(
                from: assetCatalog,
                proceduralSolids: imageMaterialFacts.compactMapValues { $0.procedural },
                directStaticModelMaterialLinks: directStaticModelMaterialLinks
            ),
            materialPasses: try materialPassDescriptors(
                from: assetCatalog,
                directStaticModelMaterialLinks: directStaticModelMaterialLinks,
                checkCancellation: checkCancellation
            ),
            preparedImageMaterialStatesByModelPath: preparesNativeImageState || !preparedModelStates.isEmpty
                ? preparedModelStates : nil,
            effectDefinitions: assetCatalog.effectDefinitions,
            shaderReferences: assetCatalog.shaderReferences,
            textureReferences: assetCatalog.textureReferences,
            texturePropertyKeys: project.userProperties.definitions.compactMap {
                $0.kind == .sceneTexture ? $0.key : nil
            }
        )
#if DEBUG
        descriptor.effectDefinitionDiagnostics = effectDefinitionDiagnostics(from: sceneDocument, catalog: assetCatalog)
        descriptor.missingResources = resourceReferences?.missingReferences ?? []
        descriptor.builtInReferenceCount = resourceReferences?.builtInReferenceCount ?? 0
        descriptor.runtimeProvidedReferenceCount = resourceReferences?.runtimeProvidedReferenceCount ?? 0
        descriptor.firstStageRendererGaps = capabilityProfile?.firstStageRendererGaps ?? []
#endif
        try checkCancellation?()
        return descriptor
    }

    /// Loaded model/material identity and the existing shader role qualify the
    /// quad once. Missing declarations remain distinct from explicit disabled.
    private nonisolated func preparedImageMaterialFacts(
        models: [String: [SceneAssetCatalog.ModelAsset]],
        materials: [String: [SceneAssetCatalog.MaterialAsset]],
        shaderContracts: [SceneShaderContract]
    ) -> [String: (state: SceneMaterialRenderState?, procedural: SceneMaterialRenderState.ProceduralSolidSource?,
                   colorMipSource: SceneRenderDescriptor.ColorMipSource?)] {
        let contracts = Dictionary(grouping: shaderContracts) { $0.identity.lowercased() }
        var facts: [String: (SceneMaterialRenderState?, SceneMaterialRenderState.ProceduralSolidSource?,
                             SceneRenderDescriptor.ColorMipSource?)] = [:]
        for (identity, matches) in models {
            guard matches.count == 1, let model = matches.first, model.puppetPath == nil else { continue }
            guard let materialPath = model.materialPath else {
                if model.isSolidLayer { facts[identity] = (nil, .neutral, nil) }
                continue
            }
            guard let matchingMaterials = materials[SceneModelResourceIdentity(materialPath).value],
                  matchingMaterials.count == 1, let material = matchingMaterials.first,
                  material.passes.count == 1, let pass = material.passes.first else { continue }
            let shader = pass.shader?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchingContracts = shader.flatMap { contracts[$0] } ?? []
            let contract = matchingContracts.count == 1 ? matchingContracts.first : nil
            let builtinImage = shader.map(SceneBuiltinShaderIdentity.isImage) == true
                && contract?.sourceKind == .hostBuiltin
            // A solid model already selects the procedural white source. Its
            // state-only stock material supplies no alternate source inputs.
            // Source-backed author shaders cannot acquire that neutral role.
            let stockSource = contract?.sourceGraph.map {
                $0.diagnostics.isEmpty && !$0.nodes.isEmpty
                    && $0.nodes.allSatisfy { $0.provenance == .stock }
            } ?? false
            let neutral = model.isSolidLayer && pass.textureSlots.isEmpty
                && pass.userTextureInputs.isEmpty && pass.constantShaderValues.isEmpty
                && pass.userShaderValues.isEmpty && pass.combos.isEmpty
                && (pass.shader == nil || builtinImage
                    || (shader.map(SceneBuiltinShaderIdentity.isNeutralSolid) == true && stockSource))
            let state = SceneMaterialRenderState.compile(
                blending: pass.blending, depthTest: pass.depthTest,
                depthWrite: pass.depthWrite, cullMode: pass.cullMode,
                alphaWriting: pass.alphaWriting)
            let input = pass.textureSlots.first.flatMap { $0 }.map {
                SceneModelResourceIdentity($0).value
            }
            let staticImageInput = !model.isSolidLayer && model.passthrough != true
                && input.map { !$0.isEmpty && !$0.hasPrefix("_rt_") && !$0.hasPrefix("$") } == true
            let hasNoUserInput = pass.userTextureInputs.allSatisfy { $0 == nil }
            let singleImageInput = staticImageInput && pass.textureSlots.count == 1
                && pass.constantShaderValues.isEmpty && pass.userShaderValues.isEmpty
            let plainImageInput = singleImageInput && hasNoUserInput
            let normalDepth = shader == "genericimage3" && stockSource && plainImageInput
                && pass.combos["FOG"] == 0 && pass.combos["LIGHTING"] == 0
                && pass.combos.allSatisfy { key, value in
                    value == 0 && (key == "FOG" || key == "LIGHTING" || key == "REFLECTION")
                } && state?.supportsImageNormalDepth == true
            if !builtinImage, contract?.sourceGraph != nil, state?.supportsImageAdditiveRGB == true {
                // Offscreen shading writes the source, RGB addition belongs to the terminal draw.
                facts[identity] = (state, nil, nil)
                continue
            }
            guard builtinImage || neutral || normalDepth else { continue }
            let additiveImage = builtinImage && shader == "genericimage2" && plainImageInput
                && pass.combos["VERSION"] == 2
                && pass.combos.allSatisfy {
                    ($0.key == "VERSION" && $0.value == 2)
                        || ($0.key == "LIGHTING" && $0.value == 0)
                }
            var colorMipSource: SceneRenderDescriptor.ColorMipSource?
            if builtinImage, staticImageInput, let state, state.blending == .translucent, !state.requiresDepthAttachment,
               state.alphaWriting == .unspecified || state.alphaWriting == .default {
                let versionKey = SceneBuiltinShaderIdentity.imageVersionComboKey(in: pass.combos)
                if singleImageInput, pass.combos.allSatisfy({ $0.key == versionKey || $0.value == 0 }) {
                    if hasNoUserInput { colorMipSource = .ordinary }
                    else if pass.userTextureInputs.first.flatMap({ $0 })?.kind == .property {
                        colorMipSource = .userPropertyFallback
                    }
                } else if hasNoUserInput, pass.combos["LIGHTING"] == 1 || pass.combos["REFLECTION"] == 1,
                          pass.textureSlots.dropFirst().enumerated().allSatisfy({ index, path in
                              guard let path, !path.isEmpty else { return true }
                              let identity = SceneModelResourceIdentity(path).value
                              return index < 2 && !identity.hasPrefix("_rt_") && !identity.hasPrefix("$")
                          }) {
                    colorMipSource = .litCapture
                }
            }
            facts[identity] = (
                state.flatMap {
                    if normalDepth { return $0 }
                    if $0.supportsImageTranslucent {
                        return $0.withoutDepthWrite
                    }
                    return additiveImage && $0.supportsImageAdditiveRGB ? $0 : nil
                },
                neutral ? .neutral : nil, colorMipSource)
        }
        return facts
    }

    nonisolated private func modelMaterialLinks(
        from assetCatalog: SceneAssetCatalog,
        proceduralSolids: [String: SceneMaterialRenderState.ProceduralSolidSource],
        directStaticModelMaterialLinks: [
            SceneRenderDescriptor.ModelMaterialLink
        ]
    ) -> [SceneRenderDescriptor.ModelMaterialLink] {
        var seen: Set<String> = []
        return (assetCatalog.models.map { model in
            SceneRenderDescriptor.ModelMaterialLink(
                modelPath: model.relativePath,
                materialPath: model.materialPath,
                proceduralSolidSource: proceduralSolids.isEmpty ? nil
                    : proceduralSolids[SceneModelResourceIdentity(model.relativePath).value]
            )
        } + directStaticModelMaterialLinks).filter { link in
            let identity = Self.linkPath(link.modelPath)
            let material = link.materialPath.map(Self.linkPath) ?? ""
            return seen.insert(identity + "\u{0}" + material).inserted
        }
    }

    // Unlike the model alias used for solids, link keys retain surrounding whitespace.
    private static func linkPath(_ path: String) -> String {
        guard path.utf8.contains(UInt8(ascii: "\\")) else { return path.localizedLowercase }
        return path.replacingOccurrences(of: "\\", with: "/").localizedLowercase
    }

    nonisolated private func materialPassDescriptors(
        from catalog: SceneAssetCatalog,
        directStaticModelMaterialLinks: [SceneRenderDescriptor.ModelMaterialLink],
        checkCancellation: (() throws -> Void)? = nil
    ) rethrows -> [SceneRenderDescriptor.MaterialPassDescriptor] {
        let directMaterials = Set(directStaticModelMaterialLinks.compactMap {
            $0.materialPath.map(Self.linkPath)
        })
        var modelMaterialCompiler = SceneStaticModelMaterialBindingCompiler(
            shaderContracts: directMaterials.isEmpty ? [] : catalog.shaderContracts
        )
        return try catalog.materials.flatMap { material in
            try checkCancellation?()
            return try material.passes.enumerated().map { index, pass in
                try checkCancellation?()
                var descriptor = SceneRenderDescriptor.MaterialPassDescriptor(
                    id: "\(material.relativePath)#\(index)",
                    materialPath: material.relativePath,
                    shaderPathIndependentSHA256: material.shaderPathIndependentSHA256,
                    passIndex: index,
                    shaderPath: pass.shader,
                    texturePaths: pass.textures,
                    textureSlots: pass.textureSlots,
                    userTextureInputs: pass.userTextureInputs,
                    combos: pass.combos,
                    constantShaderValues: pass.constantShaderValues,
                    userShaderValues: pass.userShaderValues,
                    blending: pass.blending,
                    depthTest: pass.depthTest,
                    depthWrite: pass.depthWrite,
                    cullMode: pass.cullMode,
                    alphaWriting: pass.alphaWriting
                )
#if DEBUG
                descriptor.materialRawSHA256 = material.rawSHA256
#endif
                if index == 0, !directMaterials.isEmpty, directMaterials.contains(Self.linkPath(material.relativePath)) {
                    descriptor.staticModelDefaultAlbedoAssetPath =
                        modelMaterialCompiler.defaultAlbedoAssetPath(pass: descriptor)
                    try checkCancellation?()
                    descriptor.staticModelMaterialBindings =
                        modelMaterialCompiler.compile(pass: descriptor)
                }
                try checkCancellation?()
                return descriptor
            }
        }
    }

    /// Loaded declarations nominate a source Program; no model or shader name
    /// selects a capture algorithm. Compilation still has to prove its inputs.
    nonisolated private func framebufferSourceUtility(
        for object: SceneDocument.SceneObject,
        document: SceneDocument,
        models: [String: [SceneAssetCatalog.ModelAsset]],
        materials: [String: [SceneAssetCatalog.MaterialAsset]],
        childIDsByParentID: [Int: [Int]],
        objectIndices: [Int: Int]
    ) -> SceneUtilityLayer? {
        guard object.id >= 0,
              document.general.authoredOrthographicProjectionActive == false,
              object.usesPerspective != false,
              object.utilityLayer == nil, object.materialInstance == nil,
              object.staticModelPath == nil, object.particlePath == nil,
              object.solid != true, object.attachmentName == nil,
              object.puppetAnimationLayers.isEmpty,
              object.shape == nil || object.shape == "quad",
              (object.colorBlendMode ?? 0) == 0,
              (childIDsByParentID[object.id] ?? []).isEmpty,
              object.effects.contains(where: { $0.visible != false }),
              let imagePath = object.imagePath,
              let modelMatches = models[SceneModelResourceIdentity(imagePath).value],
              modelMatches.count == 1, let model = modelMatches.first,
              model.passthrough == true, !model.isSolidLayer, model.puppetPath == nil,
              let materialPath = model.materialPath,
              let materialMatches = materials[SceneModelResourceIdentity(materialPath).value],
              materialMatches.count == 1, let material = materialMatches.first,
              material.passes.count == 1, let pass = material.passes.first,
              pass.shader?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              pass.textureSlots.count == 1, let source = pass.textureSlots.first ?? nil,
              case .typedFrameInput = SceneRenderTargetVocabulary.dispatch(authoredName: source),
              pass.userTextureInputs.allSatisfy({ $0 == nil }),
              pass.userShaderValues.isEmpty else { return nil }
        func normalized(_ value: String?) -> String? {
            value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        guard normalized(pass.blending) == "translucent",
              normalized(pass.depthTest) == "enabled",
              normalized(pass.depthWrite) == "disabled",
              normalized(pass.cullMode) == "nocull",
              pass.alphaWriting == nil || ["default", "enabled"].contains(normalized(pass.alphaWriting) ?? "")
        else { return nil }
        // Other explicit utility configuration has not been admitted for this
        // source profile. A transform parent does not create a group target.
        if case let .object(authored)? = object.authoredValue,
           authored["config"] != nil || authored["copybackground"] != nil { return nil }
        var parentID = object.parentID
        var visited: Set<Int> = [object.id]
        while let id = parentID {
            guard visited.insert(id).inserted,
                  let index = objectIndices[id] else { return nil }
            let parent = document.objects[index]
            guard parent.utilityLayer == nil else { return nil }
            parentID = parent.parentID
        }
        return .init(kind: .composition, copyBackground: true, passthrough: false,
                     framebufferSource: .init(materialPath: materialPath))
    }

    nonisolated private func contentKind(
        for object: SceneDocument.SceneObject,
        solidModelPaths: Set<String>
    ) -> String {
        if let utilityLayer = object.utilityLayer {
            return utilityLayer.kind.rawValue
        }
        let normalizedImagePath = object.imagePath?.localizedLowercase
        if normalizedImagePath == "models/util/solidlayer.json"
            || normalizedImagePath.map(solidModelPaths.contains) == true {
            return "solid"
        }
        if object.imagePath != nil {
            return "image"
        }
        if object.staticModelPath != nil {
            return "model"
        }
        if object.particlePath != nil {
            return "particle"
        }
        if object.pointLight != nil {
            return "pointLight"
        }
        if object.spotLight != nil {
            return "spotLight"
        }
        if object.directionalLight != nil {
            return "directionalLight"
        }
        if object.tubeLight != nil {
            return "tubeLight"
        }
        if object.text != nil {
            return "text"
        }
        if object.sound != nil {
            return "sound"
        }
        if object.shape == "quad" {
            return "quad"
        }
        return "container"
    }

    private nonisolated func authoredCameraInput(
        orthoWidth: Float?, orthoHeight: Float?,
        objects: [SceneDocument.SceneObject]
    ) -> (index: Int?, hasAuthoredPath: Bool) {
        func declaresCamera(_ object: SceneDocument.SceneObject) -> Bool {
            if case let .object(configuration)? = object.authoredValue {
                return configuration["camera"] != nil
            }
            return object.cameraPath != nil
        }
        // Any declaration rules out General. Only the first declaration can
        // still claim the path; another declaration would invalidate uniqueness.
        guard let index = objects.firstIndex(where: declaresCamera) else { return (nil, false) }
        let source = objects[index]
        guard let width = orthoWidth, let height = orthoHeight,
              width.isFinite, height.isFinite, width > 0, height > 0,
              source.id >= 0, let path = source.cameraPath,
              SceneDefault2DCameraInputProfile.matchesAuthoredPath(
                  path, authoredConfiguration: source.authoredValue),
              !objects[..<index].contains(where: { $0.cameraPath != nil }),
              !objects[(index + 1)...].contains(where: { $0.cameraPath != nil || declaresCamera($0) })
        else { return (nil, true) }
        return (index, true)
    }

    // Pulls camera + ortho box + clear color out of the parsed scene document.
    // Falls back to sane defaults when scene.json omits these (e.g. nearZ/farZ).
    nonisolated private func cameraDescriptor(
        from document: SceneDocument, hdrEnabled: Bool, appliesBloom: Bool
    ) -> SceneRenderDescriptor.CameraDescriptor {
        let cam = document.camera
        let gen = document.general
        let clear: [Float] = gen.clearColor ?? [0.7, 0.7, 0.7]
        var camera = SceneRenderDescriptor.CameraDescriptor(
            eye: cam.eye,
            center: cam.center,
            up: cam.up,
            orthoWidth: gen.orthoWidth,
            orthoHeight: gen.orthoHeight,
            authoredOrthographicProjectionActive: gen.authoredOrthographicProjectionActive,
            bloom: SceneBloomConfiguration(
                enabled: appliesBloom && gen.bloomEnabled,
                strength: gen.bloomStrength,
                threshold: gen.bloomThreshold,
                tint: SIMD3(
                    gen.bloomTint.count == 3 ? gen.bloomTint[0] : 1,
                    gen.bloomTint.count == 3 ? gen.bloomTint[1] : 1,
                    gen.bloomTint.count == 3 ? gen.bloomTint[2] : 1
                ),
                // Missing-field equivalence verified with own inputs against
                // official client 2.8.0.42; this is not display EDR selection.
                hdr: hdrEnabled ? .init(
                    strength: gen.bloomHDRStrength ?? 2,
                    threshold: gen.bloomHDRThreshold ?? 1,
                    scatter: gen.bloomHDRScatter ?? 1.619,
                    feather: gen.bloomHDRFeather ?? 0.1,
                    iterations: gen.bloomHDRIterations ?? 8
                ) : nil,
                suppressedByQuality: appliesBloom ? nil : true
            ),
            preservesSceneColorInSDR: gen.hdrEnabled && !hdrEnabled && !gen.clearEnabled ? true : nil,
            fovDegrees: gen.fovDegrees,
            perspectiveOverrideFOVDegrees:
                gen.perspectiveOverrideFOVDegrees,
            nearZ: gen.nearZ ?? 0.01,
            farZ: gen.farZ ?? 10_000,
            clearColor: clear,
            clearEnabled: gen.clearEnabled,
            parallaxEnabled: gen.cameraParallaxEnabled,
            parallaxAmount: gen.cameraParallaxAmount,
            parallaxDelay: gen.cameraParallaxDelay,
            parallaxMouseInfluence: gen.cameraParallaxMouseInfluence,
            shake: .init(
                enabled: gen.cameraShake.enabled,
                amplitude: gen.cameraShake.amplitude,
                roughness: gen.cameraShake.roughness,
                speed: gen.cameraShake.speed
            )
        )
        let authoredCamera = authoredCameraInput(
            orthoWidth: gen.orthoWidth, orthoHeight: gen.orthoHeight, objects: document.objects
        )
        // Any authored path, including a rejected one, excludes General zoom.
        if !authoredCamera.hasAuthoredPath,
           let width = gen.orthoWidth, let height = gen.orthoHeight,
           width.isFinite, height.isFinite, width > 0, height > 0,
           let zoom = gen.zoom, SceneDefault2DCameraInputProfile.acceptsZoom(Double(zoom)) {
            camera.generalZoom = zoom
        }
        if let index = authoredCamera.index {
            let source = document.objects[index]
            camera.default2DInputLayerID = source.id
            camera.default2DOriginInputLayerID = SceneDefault2DCameraInputProfile.originSourceLayerID(
                sourceLayerID: camera.default2DInputLayerID,
                authoredConfiguration: source.authoredValue,
                parsedOrigin: padVector(parseVector(source.origin), length: 3, fill: 0),
                nearZ: Double(camera.nearZ), farZ: Double(camera.farZ),
                timelines: source.timelines
            )
        }
        return camera
    }

    nonisolated private func parseVector(_ raw: String?) -> [Float]? {
        SceneDocumentLoader.floatVector(raw)
    }

    nonisolated private func padVector(_ vec: [Float]?, length: Int, fill: Float) -> [Float]? {
        guard let vec else { return nil }
        if vec.count >= length { return Array(vec.prefix(length)) }
        return vec + Array(repeating: fill, count: length - vec.count)
    }

    /// Explicit authored `size` wins; a model-referencing layer without one
    /// inherits the model's declared design size; anything else stays [0, 0]
    /// (the historical default for size-less layers).
    nonisolated private func layerSizeWH(
        explicit: [Float]?,
        modelDeclared: [Float]?
    ) -> [Float] {
        if let explicit, !explicit.isEmpty {
            return padVector(explicit, length: 2, fill: 0) ?? [0, 0]
        }
        guard let modelDeclared, modelDeclared.count == 2 else { return [0, 0] }
        return modelDeclared
    }

    nonisolated private func effectDescriptors(from object: SceneDocument.SceneObject) -> [SceneRenderDescriptor.EffectDescriptor] {
        object.effects.enumerated().map { index, effect in
            SceneRenderDescriptor.EffectDescriptor(
                id: "\(object.id)#effect#\(effect.id.map(String.init) ?? String(index))",
                effectID: effect.id,
                name: effect.name,
                file: effect.file,
                visible: effect.visible,
                passes: effect.passes.enumerated().map { passIndex, pass in
                    SceneRenderDescriptor.EffectDescriptor.PassDescriptor(
                        id: pass.id,
                        passIndex: passIndex,
                        texturePaths: pass.textures,
                        textureSlots: pass.textureSlots,
                        userTextureInputs: pass.userTextureInputs,
                        combos: pass.combos,
                        constantShaderValues: pass.constantShaderValues,
                        constantShaderValueKeys: pass.constantShaderValueKeys
                    )
                }
            )
        }
    }

#if DEBUG
    nonisolated private func effectDefinitionDiagnostics(
        from document: SceneDocument,
        catalog: SceneAssetCatalog
    ) -> [SceneEffectDefinitionDiagnostic] {
        let definitionsByPath = Dictionary(
            uniqueKeysWithValues: catalog.effectDefinitions.map {
                ($0.relativePath.localizedLowercase, $0)
            }
        )
        var diagnostics = catalog.effectDefinitionDiagnostics

        for object in document.objects {
            for (effectIndex, effect) in object.effects.enumerated() {
                let effectPath = effect.file.localizedLowercase
                guard let definition = definitionsByPath[effectPath] else {
                    diagnostics.append(.init(
                        code: .missingDefinition,
                        effectPath: effect.file,
                        layerID: object.id,
                        effectIndex: effectIndex,
                        detail: "Referenced effect definition was not found in the extracted asset graph."
                    ))
                    continue
                }
                guard !effect.passes.isEmpty,
                      effect.passes.count != definition.materialPassCount else { continue }
                diagnostics.append(.init(
                    code: .passCountMismatch,
                    effectPath: effect.file,
                    layerID: object.id,
                    effectIndex: effectIndex,
                    detail: "Instance passes \(effect.passes.count) do not match definition material passes \(definition.materialPassCount)."
                ))
            }
        }
        return diagnostics.sorted {
            ($0.effectPath, $0.layerID ?? -1, $0.effectIndex ?? -1, $0.code.rawValue)
                < ($1.effectPath, $1.layerID ?? -1, $1.effectIndex ?? -1, $1.code.rawValue)
        }
    }
#endif
}

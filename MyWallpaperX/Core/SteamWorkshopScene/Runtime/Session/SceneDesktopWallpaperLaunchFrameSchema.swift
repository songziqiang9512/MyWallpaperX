import Foundation
import Metal

/// Launch-stable inputs shared by every Scene surface during frame updates.
///
/// The values in this schema describe the producers and consumers that may
/// participate in a frame. Launch-stable producers are prepared once;
/// authored layer definitions use a small revisioned cache because script
/// topology may publish a new target after a successful frame.
nonisolated final class SceneDesktopWallpaperLaunchFrameSchema: @unchecked Sendable {
    /// One launch join publishes identical resource eligibility to C, Swift
    /// topology and the material consumer. A texture alone is insufficient.
    static func preparedResourceCatalog(
        descriptor: SceneRenderDescriptor, baseImages: ScenePreparedBaseImageResources,
        models: [SceneAssetCatalog.ModelAsset], requestedImageModels: Set<String>,
        retainsModelDefaultAliases: Bool, sourceMaterialModelPaths: Set<String>
    ) -> (templates: [String: SceneScriptPreparedResourceLayerTemplate],
          lightingProfiles: [String: SceneBaseMaterialLightingProfile]) {
        let autosizeByModel = Dictionary(uniqueKeysWithValues: models.map {
            ($0.relativePath.lowercased(), $0.autosize ?? false)
        })
        var templates: [String: SceneScriptPreparedResourceLayerTemplate] = [:]
        var profiles: [String: SceneBaseMaterialLightingProfile] = [:]
        for (key, resource) in baseImages.dynamicImageResources {
            let autosize = autosizeByModel[key] ?? false
            guard !autosize || resource.naturalSizeWH != nil,
                  resource.lightingProfile != nil || resource.imageMaterialRenderState?.supportsImageNormalDepth == true
                    || sourceMaterialModelPaths.contains(
                    SceneModelResourceIdentity(resource.modelPath).value) else { continue }
            templates[key] = .init(modelPath: resource.modelPath,
                renderSizeWH: resource.naturalSizeWH ?? resource.renderSizeWH, autosize: autosize,
                puppetMeshPath: resource.puppetMeshPath,
                imageMaterialRenderState: resource.imageMaterialRenderState,
                isVideo: { if case .video = resource.product { return true }; return false }())
            profiles[resource.modelPath] = resource.lightingProfile
        }
        var solidRequests = Set(requestedImageModels.map { SceneModelResourceIdentity($0).value })
        if retainsModelDefaultAliases {
            solidRequests.formUnion(descriptor.layers.lazy.filter { $0.proceduralSolidSource == .neutral }
                .compactMap { $0.imagePath.map { SceneModelResourceIdentity($0).value } })
        }
        if !solidRequests.isEmpty {
            for link in descriptor.modelMaterialLinks where link.proceduralSolidSource == .neutral {
                let identity = SceneModelResourceIdentity(link.modelPath).value
                let key = link.modelPath.lowercased()
                guard solidRequests.contains(identity), autosizeByModel[key] != true,
                      link.modelPath.utf8.count <= MWX_SCENE_QUICKJS_MAX_LAYER_ASSET_PATH else { continue }
                templates[key] = .init(modelPath: link.modelPath, renderSizeWH: [1, 1], kind: .solid,
                    imageMaterialRenderState: descriptor.preparedImageMaterialStatesByModelPath?[identity])
            }
        }
        // Empty clones carry no source effects, members, scripts or final texture.
        if (descriptor.camera.orthoHeight ?? 0) > 0 {
            for layer in descriptor.layers where layer.utilityLayer?.kind == .composition {
                guard let path = layer.imagePath else { continue }
                templates[path.lowercased()] = .init(
                    modelPath: path, renderSizeWH: [1, 1], kind: .composition)
            }
        }
        return (templates, profiles)
    }

    let dynamicLayerRuntime: SceneScriptDynamicLayerRuntime
    let scriptModelMaterials: [SceneScriptModelPipeline.Material]
    let utilitySourceRoutes: [Int: SceneUtilityLayerSourceRoute.Resolution]
    private(set) var sceneScriptStatefulTargets: Set<SceneDynamicTarget>
    let mediaFrameCoordinator: SceneScriptMediaFrameCoordinator
    /// Launch-frozen QuickJS layer catalog identity. The frame driver publishes
    /// the runtime descriptor every frame, so the schema verifies once at
    /// launch that it matches the catalog configured on the shared domain and
    /// then hands the domain's own signature back as an O(1) frame token.
    /// `nil` keeps the pre-existing per-frame revalidation for catalogs whose
    /// launch projections already differ.
    let sceneScriptLayerCatalogToken: String?
    private let launchDefinitions: [SceneDynamicTargetDefinition]
    private var preparedDynamicSchema: PreparedDynamicSchema?

    /// Only committed topology retirement withdraws a producer. Failed owners
    /// keep previous-current; pending and held frame snapshots remain intact.
    func retireStatefulTargets(_ targets: Set<SceneDynamicTarget>) {
        sceneScriptStatefulTargets.subtract(targets)
    }

    func registerStatefulTargets(_ targets: Set<SceneDynamicTarget>) {
        sceneScriptStatefulTargets.formUnion(targets)
    }

    var dynamicDefinitionIndex: SceneDynamicSnapshotDefinitionIndex {
        dynamicSchema.index
    }

    var dynamicDefinitionTargets: Set<SceneDynamicTarget> { dynamicSchema.targets }
    var dynamicTextFieldsByLayerID: [Int: Set<SceneDynamicTextField>] { dynamicSchema.textFields }
    var sceneScriptRuntimeFieldLayerIDs: Set<Int> { dynamicSchema.runtimeFieldLayerIDs }

    /// All consumers see the same committed definition revision. A pending
    /// layer mutation does not invalidate any part of the prepared schema.
    private var dynamicSchema: PreparedDynamicSchema {
        let revision = dynamicLayerRuntime.authoredDefinitionRevision
        if let preparedDynamicSchema, preparedDynamicSchema.revision == revision {
            return preparedDynamicSchema
        }
        let prepared = PreparedDynamicSchema(revision: revision, launch: launchDefinitions,
            authored: dynamicLayerRuntime.authoredLayerDefinitions)
        preparedDynamicSchema = prepared
        return prepared
    }

    private struct PreparedDynamicSchema {
        let revision: UInt64
        let index: SceneDynamicSnapshotDefinitionIndex
        let targets: Set<SceneDynamicTarget>
        let textFields: [Int: Set<SceneDynamicTextField>]
        let runtimeFieldLayerIDs: Set<Int>

        init(revision: UInt64, launch: [SceneDynamicTargetDefinition],
             authored: [SceneDynamicTargetDefinition]) {
            self.revision = revision
            // Keep all original launch definitions (including any duplicate
            // that its resolver must diagnose). Authored additions never shadow them.
            var definitions = launch
            var targets = Set(launch.map(\.target))
            for definition in authored where targets.insert(definition.target).inserted {
                definitions.append(definition)
            }
            var textFields: [Int: Set<SceneDynamicTextField>] = [:]
            var runtimeFieldLayerIDs: Set<Int> = []
            for target in targets {
                switch target {
                case let .text(layerID, field):
                    textFields[layerID, default: []].insert(field)
                    runtimeFieldLayerIDs.insert(layerID)
                case let .layer(layerID, .imageAlignment):
                    // The text store filters out image layers. Reflow even static
                    // text when a script changes its horizontal alignment.
                    textFields[layerID, default: []].insert(.content)
                    runtimeFieldLayerIDs.insert(layerID)
                case let .layer(layerID, _), let .effectVisibility(layerID, _):
                    runtimeFieldLayerIDs.insert(layerID)
                case .scene, .camera, .effectConstant,
                     .materialConstant, .particle, .scriptInstanceProperty:
                    break
                }
            }
            index = SceneDynamicSnapshotResolver.prepare(definitions: definitions)
            self.targets = targets
            self.textFields = textFields
            self.runtimeFieldLayerIDs = runtimeFieldLayerIDs
        }
    }

    init(
        runtimeInput: SceneRuntimeInput,
        propertyVectorScriptProgram: SceneScriptVectorProgram,
        sceneScriptFallbackDefinitions: [SceneDynamicTargetDefinition],
        sceneScriptScalarProgram: SceneScriptScalarProgram,
        sceneScriptStringProgram: SceneScriptStringProgram,
        sceneScriptOwnerLayerIDs: Set<Int>,
        preparedResourceLayerTemplates: [String: SceneScriptPreparedResourceLayerTemplate],
        scriptModelMaterials: [SceneScriptModelPipeline.Material] = [],
        effectScalars: [SceneDynamicTargetDefinition] = [],
        utilitySourceRoutes: [Int: SceneUtilityLayerSourceRoute.Resolution] = [:],
        preparedSoundVolumes: [Int: Double] = [:],
        timelineProgram: SceneTimelineProgram
    ) {
        mediaFrameCoordinator = .init(
            vectorProgram: propertyVectorScriptProgram,
            stringProgram: sceneScriptStringProgram,
            scalarProgram: sceneScriptScalarProgram
        )
        sceneScriptLayerCatalogToken = propertyVectorScriptProgram.domain?
            .matchingLaunchCatalogToken(for: runtimeInput.renderDescriptor)
        let templateFailures = sceneScriptStringProgram.configurePreparedTextTemplates(
            domain: propertyVectorScriptProgram.domain,
            descriptor: runtimeInput.renderDescriptor,
            propertyBindingProgram: runtimeInput.propertyBindingProgram
        )
        for (target, failure) in templateFailures {
#if DEBUG
            NSLog("MWX SceneScript VM: target=%@ preparation=text-template failure=%@ code=%@",
                  String(describing: target), String(describing: failure), failure.code)
#endif
        }
        let launchDefinitions = SceneDynamicDefinitionMerger.merge(
            propertyDefinitions: runtimeInput.propertyBindingProgram.definitions,
            timelineProgram: timelineProgram,
            additionalDefinitions: propertyVectorScriptProgram.definitions
                + sceneScriptFallbackDefinitions
                + sceneScriptScalarProgram.definitions
                + sceneScriptStringProgram.definitions
                + runtimeInput.scriptEffectVisibilityDefinitions
                + runtimeInput.default2DCameraDefinitions(
                    timelineTargets: Set(timelineProgram.bindings.map(\.target)))
        )
        var soundDefinitions: [Int: SceneDynamicTargetDefinition] = [:]
        for definition in launchDefinitions {
            guard case let .layer(layerID, .volume) = definition.target,
                  preparedSoundVolumes[layerID] != nil else { continue }
            soundDefinitions[layerID] = definition
        }
        for (layerID, volume) in preparedSoundVolumes where soundDefinitions[layerID] == nil {
            soundDefinitions[layerID] = .init(target: .layer(layerID: layerID, field: .volume),
                valueType: .scalar, authoredValue: .scalar(volume))
        }
        self.utilitySourceRoutes = utilitySourceRoutes
        self.scriptModelMaterials = scriptModelMaterials
        let dynamicLayerRuntime = SceneScriptDynamicLayerRuntime(
            descriptor: runtimeInput.renderDescriptor,
            authoredMutationLayerIDs: sceneScriptOwnerLayerIDs,
            perspectiveReplayRootIDs: Set(utilitySourceRoutes.values.lazy
                .filter(\.allowsPerspectiveReplay).map(\.triggerLayerID)),
            preparedResourceLayerTemplates: preparedResourceLayerTemplates,
            textTemplates: sceneScriptStringProgram.preparedTextTemplates,
            preparedHandleDefinitions: effectScalars + runtimeInput.renderDescriptor.layers.compactMap { soundDefinitions[$0.id] },
            layerOrderProjection: { [domain = propertyVectorScriptProgram.domain] identities in
                guard let domain else { return identities.isEmpty ? .success(nil) : .failure(.staleOwner) }
                return domain.projectPendingLayerOrder(accepting: identities)
            }
        )
        self.dynamicLayerRuntime = dynamicLayerRuntime
        self.launchDefinitions = launchDefinitions
        self.sceneScriptStatefulTargets = Set(
            propertyVectorScriptProgram.bindings.map(\.definition.target)
                + sceneScriptScalarProgram.bindings.map(\.target)
                + sceneScriptStringProgram.bindings.map(\.target)
        )
    }
}

nonisolated extension SceneScriptQuickJSDomain {
    func prepareModelMaterials(
        resolver: SceneTexturePathResolver, loader: SceneTextureLoader, device: MTLDevice,
        checkCancellation: (() throws -> Void)?
    ) throws -> [SceneScriptModelPipeline.Material] {
        let registrations = try SceneAssetCatalogLoader().scriptModelMaterials(
            registeredPaths: registeredModelMaterialPaths, resourceView: resolver.resourceView,
            checkCancellation: checkCancellation)
        registeredModelMaterialPaths.removeAll()
        var materials: [SceneScriptModelPipeline.Material] = []
        struct Variant: Hashable {
            let shader: String
            let combos: [String: Int]
        }
        var programs: [Variant: SceneScriptModelPipeline.Program] = [:]
        var attempted: Set<Variant> = []
        var registered: Set<String> = []
        for (path, pass) in registrations where registered.insert(path.lowercased()).inserted {
            var texture: SceneTextureCandidate?
            if let name = pass.textures.first {
                guard let file = resolver.resolveTextureFile(named: name),
                      case let .loaded(candidate) = try loader.loadCandidate(from: file, purpose: .straightAlbedo,
                        device: device, checkCancellation: checkCancellation), !candidate.isSpriteSheet else { continue }
                texture = candidate
            }
            guard mwx_scene_quickjs_domain_add_model_material(handle, path) == MWX_SCENE_QUICKJS_OK else { break }
            let key = Variant(shader: pass.shader ?? "", combos: pass.combos)
            if !key.shader.isEmpty, attempted.insert(key).inserted {
                do {
                    programs[key] = try SceneScriptModelPipeline.Program(shader: key.shader, combos: key.combos,
                        resources: resolver.resourceView, device: device, checkCancellation: checkCancellation)
                } catch {
                    try checkCancellation?()
#if DEBUG
                    NSLog("SceneScript mesh shader %@ unavailable: %@", key.shader, String(describing: error))
#endif
                }
            }
            materials.append(.init(texture: texture, vertexColor: pass.usesVertexColor,
                                   additive: pass.blending == "additive", program: programs[key]))
        }
        return materials
    }
}

nonisolated extension SceneRenderDescriptor {
    var writableEffectScalars: [SceneDynamicTargetDefinition] {
        var targets: [SceneDynamicTargetDefinition] = []
        for layer in layers {
            for (index, effect) in layer.effects.enumerated() {
                for pass in effect.passes {
                    for (name, value) in pass.constantShaderValues where value.components?.count == 1
                        && value.scriptSource == nil && value.timeline == nil && value.userBinding == nil {
                        guard let scalar = value.components?.first else { continue }
                        let target = SceneDynamicTarget.effectConstant(layerID: layer.id, effectIndex: index,
                                                                      passIndex: pass.passIndex, name: name)
                        targets.append(.init(target: target, valueType: .scalar, authoredValue: .scalar(scalar)))
                    }
                }
            }
        }
        return targets
    }
}

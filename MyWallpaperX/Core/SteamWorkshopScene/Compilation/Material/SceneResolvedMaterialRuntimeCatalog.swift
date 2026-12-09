import Foundation
import QuartzCore

/// Scene-lifetime catalog of executable material nodes. Templates and resource
/// demands are compiled only after graph condition/function admission succeeds.
nonisolated struct SceneResolvedMaterialRuntimeCatalog {
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias Template = SceneResolvedMaterialTemplate
    typealias Failure = SceneResolvedMaterialFailure
    typealias AdmissionCandidate =
        SceneResolvedMaterialExecutionCapabilityAdmission.Candidate

    typealias Key = SceneResolvedMaterialKey

    nonisolated struct SourceMaterialKey: Hashable {
        let layerID: Int
        let modelPath: String
        let materialPath: String
        let passIndex: Int

        var reportToken: String {
            "source:\(layerID):\(modelPath):\(materialPath):\(passIndex)"
        }
    }

    nonisolated enum DemandOwner: Hashable {
        case effect(Key)
        case sourceMaterial(SourceMaterialKey)

        var reportToken: String {
            switch self {
            case let .effect(key): key.reportToken
            case let .sourceMaterial(key): key.reportToken
            }
        }
    }

    nonisolated struct SourceMaterialEntry {
        nonisolated struct WithoutEnvironment {
            let template: Template
            let textureFormatSlots: Result<Set<Int>, Failure>
            let formatSeedSamplers: [Int: SceneResolvedMaterialShaderSchema.Sampler]
        }
        let key: SourceMaterialKey
        let entry: Entry
        var sharedModelPath: String? = nil
        var capturesMainTarget: Bool = false
        var formatSeedSamplers: [Int: SceneResolvedMaterialShaderSchema.Sampler] = [:]
        var withoutEnvironment: WithoutEnvironment? = nil
        var mayReadSceneEnvironment = false
    }

    nonisolated enum Entry {
        case template(Template, textureFormatSlots: Result<Set<Int>, Failure>)
        case failure(Failure)
    }

    nonisolated struct ResourceDemandIssue: Hashable {
        nonisolated enum Code: String {
            case samplerSchemaUnavailable = "sampler-schema-unavailable"
            case purposeUnproven = "texture-purpose-unproven"
        }

        nonisolated enum Reference: Hashable {
            case asset(SceneVFSAssetPath)
            case userProperty(String)
            case system(String)

            var kind: String {
                switch self {
                case .asset: "asset"
                case .userProperty: "user-property"
                case .system: "system"
                }
            }

            var reportValue: String {
                switch self {
                case let .asset(path): "asset:\(path.value)"
                case let .userProperty(key): "user-property:\(key)"
                case let .system(name): "system:\(name)"
                }
            }
        }

        let owner: DemandOwner
        var key: Key? {
            guard case let .effect(key) = owner else { return nil }
            return key
        }
        let slot: Int
        let reference: Reference
        let code: Code
    }

    typealias SystemProviderDemand = SceneSystemProviderTextureIdentity

    nonisolated private enum ResourceDemandAnalysis {
        case ready(
            textureFormatSlots: Set<Int>,
            samplers: [Int: Set<SceneResolvedMaterialShaderSchema.Sampler>],
            reachableSamplerSlots: Set<Int>
        )
        case failed(String, textureFormatSlots: Result<Set<Int>, Failure>)
    }

    nonisolated private final class ResourceDemandAnalysisCache: @unchecked Sendable {
        nonisolated private enum Entry {
            case preparing
            case ready(ResourceDemandAnalysis)
        }

        private let condition = NSCondition()
        private var entries: [SceneMaterialDemandAnalysisPersistentCache
            .ResourceDemandAnalysisKey: Entry] = [:]

        func result(
            for key: SceneMaterialDemandAnalysisPersistentCache
                .ResourceDemandAnalysisKey,
            prepare: () -> ResourceDemandAnalysis
        ) -> ResourceDemandAnalysis {
            condition.lock()
            while true {
                switch entries[key] {
                case let .ready(result):
                    condition.unlock()
                    return result
                case .preparing:
                    condition.wait()
                case nil:
                    entries[key] = .preparing
                    condition.unlock()
                    let result = prepare()
                    condition.lock()
                    entries[key] = .ready(result)
                    condition.broadcast()
                    condition.unlock()
                    return result
                }
            }
        }
    }

    nonisolated private struct CompilationOutcome {
        let key: Key
        let entry: Entry
        let assetDemands: Set<SceneAssetTextureIdentity>
        let userPropertyDemands: Set<SceneUserPropertyTextureIdentity>
        let systemProviderDemands: Set<SystemProviderDemand>
        let issues: Set<ResourceDemandIssue>
    }

    let entries: [Key: Entry]
    let sourceMaterialEntries: [Int: SourceMaterialEntry]
    let sourceMaterialTargetFormat: SceneGraphRenderTargetPlan.TextureFormat
    let capturedSourceFormats: [SceneVFSAssetPath: SceneTexturePathResolver.CapturedFormat]
    nonisolated enum AssetDemandOwner: Equatable {
        case effect(Graph.EffectKey)
        case independent
    }

    let assetDemandOwners: [SceneAssetTextureIdentity: AssetDemandOwner]
    var assetDemands: Set<SceneAssetTextureIdentity> { Set(assetDemandOwners.keys) }
    let userPropertyDemands: Set<SceneUserPropertyTextureIdentity>
    let systemProviderDemands: Set<SystemProviderDemand>
    let systemProviderDemandsByMaterial: [Key: Set<SystemProviderDemand>]
    let resourceDemandIssues: Set<ResourceDemandIssue>

    /// A template can become a completed source on any surface, even when the
    /// first device warmup fails. Shared-model declarations cover their aliases
    /// conservatively; this projection never chooses a runtime prototype.
    func sourceMaterialCandidateConsumerLayerIDs(in descriptor: SceneRenderDescriptor) -> Set<Int> {
        var consumers = Set<Int>()
        var sharedModels = Set<String>()
        for source in sourceMaterialEntries.values {
            guard !source.capturesMainTarget, case .template = source.entry else { continue }
            consumers.insert(source.key.layerID)
            if let model = source.sharedModelPath {
                sharedModels.insert(SceneModelResourceIdentity(model).value)
            }
        }
        for layer in descriptor.layers {
            if let model = layer.imagePath,
               sharedModels.contains(SceneModelResourceIdentity(model).value) {
                consumers.insert(layer.id)
            }
        }
        return consumers
    }

    init(
        descriptor: SceneRenderDescriptor,
        admissionCandidates: [AdmissionCandidate],
        shaderContracts: [SceneShaderContract],
        userPropertyProducers: Set<SceneDynamicUserPropertyProducer>,
        provenSceneScriptValueTargets: Set<SceneDynamicTarget> = [],
        materialInstancesByLayerID: [Int: SceneDocument.SceneLayerMaterialInstance] = [:],
        loweredSourceMaterialModelPaths: Set<String> = [],
        provenSourceMaterialBindings: [SceneBaseMaterialColorModulationCompiler.Binding] = [],
        captureSourceFormat: ((SceneVFSAssetPath) -> SceneTexturePathResolver.CapturedFormat?)? = nil,
        cancellationCheck: (() throws -> Void)? = nil
    ) throws {
        try cancellationCheck?()
        var records: [Key: [(graph: Graph, node: Graph.Node,
            scope: SceneResolvedMaterialTemplateCompiler.GraphScope)]] = [:]
        for candidate in admissionCandidates {
            try cancellationCheck?()
            guard case let .success(admitted) = candidate.result else { continue }
            for product in admitted.products {
                let scope = SceneResolvedMaterialTemplateCompiler.GraphScope(
                    effect: product.graph.effects[0], renderTargets: product.graph.renderTargets)
                for node in product.graph.nodes where node.kind == .material {
                    records[
                        Key(effect: node.effect, nodeIndex: node.nodeIndex),
                        default: []
                    ].append((product.graph, node, scope))
                }
            }
        }

        var compiled: [Key: Entry] = [:]
        var assetOwners: [SceneAssetTextureIdentity: AssetDemandOwner] = [:]
        var userDemands: Set<SceneUserPropertyTextureIdentity> = []
        var systemDemands: Set<SystemProviderDemand> = []
        var systemDemandsByMaterial: [Key: Set<SystemProviderDemand>] = [:]
        var demandIssues: Set<ResourceDemandIssue> = []
        var resolvedRecords: [Key: (
            node: Graph.Node,
            scope: SceneResolvedMaterialTemplateCompiler.GraphScope,
            material: SceneResolvedMaterialNode
        )] = [:]
        var authoredEffectComboNames: [Graph.EffectKey: Set<String>] = [:]
#if DEBUG
        let resolveStart = CACurrentMediaTime()
#endif
        for key in records.keys.sorted(by: Self.less) {
            try cancellationCheck?()
            guard let matches = records[key], matches.count == 1,
                  let record = matches.first else {
                compiled[key] = .failure(Failure(
                    phase: .graph,
                    code: .graphNodeInvalid,
                    details: ["duplicate-material-key", "count=\(records[key]?.count ?? 0)"]
                ))
                continue
            }
            let resolution = SceneAuthoredMaterialResolver.resolve(
                node: record.node,
                graph: record.graph,
                descriptor: descriptor
            )
            guard let material = resolution.node else {
                compiled[key] = .failure(Failure(
                    phase: .graph,
                    code: .graphNodeInvalid,
                    details: resolution.issues
                ))
                continue
            }
            authoredEffectComboNames[key.effect, default: []]
                .formUnion(material.combos.keys)
            guard resolution.issues.isEmpty else {
                compiled[key] = .failure(Failure(
                    phase: .graph,
                    code: .graphNodeInvalid,
                    details: resolution.issues
                ))
                continue
            }
            resolvedRecords[key] = (record.node, record.scope, material)
        }
#if DEBUG
        let resolveMs = (CACurrentMediaTime() - resolveStart) * 1000
#endif
        let pendingKeys = records.keys.sorted(by: Self.less).filter {
            compiled[$0] == nil && resolvedRecords[$0] != nil
        }
        let outcomesLock = NSLock()
        var preparationError: Error?
        var outcomes = Array<CompilationOutcome?>(
            repeating: nil,
            count: pendingKeys.count
        )
        let resourceDemandAnalyses = ResourceDemandAnalysisCache()
        DispatchQueue.concurrentPerform(iterations: pendingKeys.count) { index in
            do {
                try outcomesLock.withLock {
                    if let preparationError { throw preparationError }
                    try cancellationCheck?()
                }
                let key = pendingKeys[index]
                guard let record = resolvedRecords[key] else { return }
                let material = record.material
                let contracts = shaderContracts.filter {
                    Self.normalized($0.identity) == Self.normalized(material.shaderPath)
                }
                let outcome: CompilationOutcome
                guard contracts.count == 1, let contract = contracts.first else {
                    outcome = .init(
                        key: key,
                        entry: .failure(Failure(
                            phase: .shaderContract,
                            code: .shaderIdentityMismatch,
                            details: ["matching-contract-count=\(contracts.count)"]
                        )),
                        assetDemands: [],
                        userPropertyDemands: [],
                        systemProviderDemands: [],
                        issues: []
                    )
                    outcomesLock.withLock { outcomes[index] = outcome }
                    return
                }
                switch SceneResolvedMaterialTemplateCompiler.compile(
                    material: material,
                    node: record.node,
                    graphScope: record.scope,
                    shaderContract: contract,
                    inheritedInactiveCombos:
                        authoredEffectComboNames[key.effect, default: []]
                            .subtracting(material.combos.keys),
                    provenSceneScriptValueTargets: provenSceneScriptValueTargets,
                    compatibilityTarget: .windowsDX11ShaderModel4,
                    omitUnassignedSystemTexture: { slot, name in
                        SceneTextureProviderIdentity.mediaThumbnail(forSystemName: name) != nil
                            && SceneResolvedMaterialShaderSchema.unconditionalAssetDefault(
                                slot: slot, contract: contract, combos: material.combos, purpose: .preservedChannels
                            ) != nil
                    }
                ) {
                case let .failure(failure):
                    outcome = .init(
                        key: key,
                        entry: .failure(failure),
                        assetDemands: [],
                        userPropertyDemands: [],
                        systemProviderDemands: [],
                        issues: []
                    )
                case let .success(template):
                    var localDemands: Set<SceneAssetTextureIdentity> = []
                    var localUserDemands: Set<SceneUserPropertyTextureIdentity> = []
                    var localSystemDemands: Set<SystemProviderDemand> = []
                    var localIssues: Set<ResourceDemandIssue> = []
                    try cancellationCheck?()
                    let textureFormatSlots = Self.collectResourceDemands(
                        template,
                        owner: .effect(key),
                        implicitFramebufferIdentity: record.scope.effect.input,
                        demands: &localDemands,
                        userDemands: &localUserDemands,
                        systemDemands: &localSystemDemands,
                        issues: &localIssues,
                        analyses: resourceDemandAnalyses
                    ).formats
                    outcome = .init(
                        key: key,
                        entry: .template(template, textureFormatSlots: textureFormatSlots),
                        assetDemands: localDemands,
                        userPropertyDemands: localUserDemands,
                        systemProviderDemands: localSystemDemands,
                        issues: localIssues
                    )
                }
                outcomesLock.withLock { outcomes[index] = outcome }
            } catch {
                outcomesLock.withLock { if preparationError == nil { preparationError = error } }
            }
        }
        if let preparationError { throw preparationError }
        try cancellationCheck?()
        for outcome in outcomes.compactMap({ $0 }) {
            compiled[outcome.key] = outcome.entry
            let owner = AssetDemandOwner.effect(outcome.key.effect)
            for identity in outcome.assetDemands {
                let previous = assetOwners[identity] ?? owner
                assetOwners[identity] = previous == owner ? owner : .independent
            }
            userDemands.formUnion(outcome.userPropertyDemands)
            systemDemands.formUnion(outcome.systemProviderDemands)
            if !outcome.systemProviderDemands.isEmpty {
                systemDemandsByMaterial[outcome.key] = outcome.systemProviderDemands
            }
            demandIssues.formUnion(outcome.issues)
        }
#if DEBUG
        NSLog(
            "MWX LAUNCH-STAGE: catalog-detail materials=%d resolveMs=%.0f compileMs=%.0f",
            records.count,
            resolveMs,
            (CACurrentMediaTime() - resolveStart) * 1000 - resolveMs
        )
#endif
        sourceMaterialTargetFormat = descriptor.colorTargetFormat
        var sourceAssetDemands: Set<SceneAssetTextureIdentity> = []
        var captures: [SceneVFSAssetPath: SceneTexturePathResolver.CapturedFormat] = [:]
        sourceMaterialEntries = try Self.compileSourceMaterials(
            descriptor: descriptor, shaderContracts: shaderContracts,
            captureSourceFormat: captureSourceFormat,
            formatCaptures: &captures,
            instances: materialInstancesByLayerID,
            loweredModelPaths: loweredSourceMaterialModelPaths,
            provenBindings: provenSourceMaterialBindings,
            sceneScriptTargets: provenSceneScriptValueTargets,
            userPropertyProducers: userPropertyProducers,
            demands: &sourceAssetDemands, userDemands: &userDemands,
            systemDemands: &systemDemands, issues: &demandIssues,
            analyses: resourceDemandAnalyses,
            cancellationCheck: cancellationCheck
        )
        try cancellationCheck?()
        capturedSourceFormats = captures
        entries = compiled
        for identity in sourceAssetDemands { assetOwners[identity] = .independent }
        assetDemandOwners = assetOwners
        userPropertyDemands = userDemands
        systemProviderDemands = systemDemands
        systemProviderDemandsByMaterial = systemDemandsByMaterial
        resourceDemandIssues = demandIssues
    }

    func entry(for node: Graph.Node) -> Entry? {
        entries[Key(effect: node.effect, nodeIndex: node.nodeIndex)]
    }

    private static func compileSourceMaterials(
        descriptor: SceneRenderDescriptor,
        shaderContracts: [SceneShaderContract],
        captureSourceFormat: ((SceneVFSAssetPath) -> SceneTexturePathResolver.CapturedFormat?)?,
        formatCaptures: inout [SceneVFSAssetPath: SceneTexturePathResolver.CapturedFormat],
        instances: [Int: SceneDocument.SceneLayerMaterialInstance],
        loweredModelPaths: Set<String>,
        provenBindings: [SceneBaseMaterialColorModulationCompiler.Binding],
        sceneScriptTargets: Set<SceneDynamicTarget>,
        userPropertyProducers: Set<SceneDynamicUserPropertyProducer>,
        demands: inout Set<SceneAssetTextureIdentity>,
        userDemands: inout Set<SceneUserPropertyTextureIdentity>,
        systemDemands: inout Set<SystemProviderDemand>,
        issues: inout Set<ResourceDemandIssue>,
        analyses: ResourceDemandAnalysisCache,
        cancellationCheck: (() throws -> Void)?
    ) throws -> [Int: SourceMaterialEntry] {
        let links = Dictionary(grouping: descriptor.modelMaterialLinks) { normalized($0.modelPath) }
        let passes = Dictionary(grouping: descriptor.materialPasses) { normalized($0.materialPath) }
        let fullBindings = provenBindings.filter { !$0.canLowerToCompositor }
        let lightClasses = descriptor.lighting?.lightClasses ?? .init()
        let orthographicLightCounts = descriptor.camera.authoredOrthographicProjectionActive == true
            ? (point: lightClasses.pointCount, spot: lightClasses.spotCount)
            : nil
        var result: [Int: SourceMaterialEntry] = [:]
        var probedFormatAssets = Set<SceneVFSAssetPath>()
        var formatRequirementsByGraph: [String: Result<SceneResolvedMaterialShaderSchema.TextureFormatRequirements, Failure>] = [:]
        for layer in descriptor.layers where layer.contentKind == "image"
            || layer.utilityLayer?.framebufferSource != nil {
            try cancellationCheck?()
            // A puppet or static-model layer is consumed by its model/material
            // owner. Preparing it here only produced a shape failure for a
            // layer this catalog never serves, so skip it before any lookup.
            guard layer.puppetMeshPath == nil, layer.staticModelPath == nil,
                  layer.imageMaterialRenderState?.supportsImageNormalDepth != true else { continue }
            let capturesMainTarget = layer.utilityLayer?.framebufferSource != nil
            guard let modelPath = layer.imagePath,
                  capturesMainTarget || !loweredModelPaths.contains(normalized(modelPath)),
                  let matchingLinks = links[normalized(modelPath)],
                  matchingLinks.count == 1,
                  let materialPath = matchingLinks.first?.materialPath,
                  let materialPasses = passes[normalized(materialPath)],
                  capturesMainTarget || materialPasses.contains(where: { pass in
                      pass.shaderPath.map { !SceneBuiltinShaderIdentity.isImage($0) } ?? true
                  }) else { continue }
            let proof = capturesMainTarget ? nil : fullBindings.first { normalized($0.modelPath) == normalized(modelPath)
                && normalized($0.materialPath) == normalized(materialPath) }
            if let proof, proof.sourceLayerID != layer.id { continue }
            let key = SourceMaterialKey(layerID: layer.id, modelPath: modelPath,
                materialPath: materialPath, passIndex: materialPasses.first?.passIndex ?? 0)
            func reject(_ detail: String) -> SourceMaterialEntry {
                .init(key: key, entry: .failure(.init(phase: .graph,
                    code: .graphNodeInvalid, details: ["source-material-" + detail])),
                    capturesMainTarget: capturesMainTarget)
            }
            guard materialPasses.count == 1, let pass = materialPasses.first,
                  pass.passIndex == 0,
                  capturesMainTarget || layer.usesPerspective != true else {
                result[layer.id] = reject("shape-unsupported"); continue
            }
            if capturesMainTarget {
                guard layer.id >= 0,
                      let utility = layer.utilityLayer, utility.kind == .composition,
                      layer.contentKind == "composition", utility.copyBackground,
                      !utility.passthrough,
                      utility.framebufferSource.map({ normalized($0.materialPath) }) == normalized(materialPath),
                      descriptor.camera.authoredOrthographicProjectionActive == false,
                      layer.usesPerspective != false, layer.childLayerIDs.isEmpty,
                      layer.attachmentName == nil, (layer.colorBlendMode ?? 0) == 0,
                      layer.effects.contains(where: { $0.visible != false }) else {
                    result[layer.id] = reject("framebuffer-shape-unsupported"); continue
                }
            }
            // The existing slot-0 provider owner must not replace a completed
            // shader source. Admit those producers only with a full-slot plan.
            guard instances[layer.id] == nil, layer.staticBaseTexturePath == nil,
                  pass.userTextureInputs.allSatisfy({ $0 == nil }),
                  pass.constantShaderValues.allSatisfy({ name, value in
                      sourceUniformIsAdmitted(name: name, value: value, proof: proof,
                          sceneScriptTargets: sceneScriptTargets, userPropertyProducers: userPropertyProducers)
                  }) else {
                result[layer.id] = reject("dynamic-declaration-unsupported"); continue
            }
            let directUserTypes = SceneMaterialPropertyBindingCompiler.directUserValueTypes(
                for: pass, layerID: layer.id, producers: userPropertyProducers)
            let resolution = SceneAuthoredMaterialResolver.resolveSourceMaterial(
                material: pass, directUserShaderValues: pass.userShaderValues.filter { directUserTypes[$0.key] != nil })
            guard let material = resolution.node, resolution.issues.isEmpty else {
                result[layer.id] = reject("resolution:" + resolution.issues.joined(separator: ";")); continue
            }
            let bindsImageLayerColor = proof == nil && !capturesMainTarget
                && (layer.colorBlendMode ?? 0) == 0
                && material.renderState.blending?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() == "translucent"
            guard let state = sourceEvaluationState(material.renderState,
                    allowsTranslucentOverwrite: proof != nil || bindsImageLayerColor,
                    capturesMainTarget: capturesMainTarget) else {
                result[layer.id] = reject("render-state-unsupported"); continue
            }
            let contracts = shaderContracts.filter {
                normalized($0.identity) == normalized(material.shaderPath)
            }
            guard contracts.count == 1, let contract = contracts.first else {
                result[layer.id] = reject("shader-contract-count=\(contracts.count)"); continue
            }
            if bindsImageLayerColor, !contract.stages.contains(where: { stage in
                stage.declarations.contains { $0.kind == .uniform && $0.name == "g_Color4"
                    && $0.arraySuffix == nil && SceneAuthoredShaderValueType(authoredName: $0.type) == .float4 }
            }) {
                result[layer.id] = reject("render-state-unsupported"); continue
            }
            switch SceneResolvedMaterialTemplateCompiler.compileSourceMaterial(
                material: material, layerID: layer.id, materialPath: materialPath,
                passIndex: pass.passIndex, shaderContract: contract, renderState: state,
                authoredOnlyUniforms: proof?.authoredOnlyUniforms ?? [],
                directUserValueTypes: directUserTypes,
                bindsImageLayerColor: bindsImageLayerColor,
                orthographicLightCounts: capturesMainTarget ? nil : orthographicLightCounts,
                provenSceneScriptValueTargets: sceneScriptTargets
            ) {
            case let .failure(failure):
                result[layer.id] = .init(key: key, entry: .failure(failure),
                    capturesMainTarget: capturesMainTarget)
            case let .success(template):
                guard template.textureSlots.compactMap({ $0 }).allSatisfy({ slot in
                    slot.candidates.allSatisfy { candidate in
                        if capturesMainTarget {
                            guard slot.index == 0,
                                  case let .provider(.sceneBackground(consumerLayerID)) = candidate.reference
                            else { return false }
                            return consumerLayerID == layer.id
                        }
                        if case .asset = candidate.reference { return true }
                        return slot.index != 0 && candidate.reference == .provider(.sceneEnvironment)
                    }
                }) else {
                    result[layer.id] = reject("provider-unsupported"); continue
                }
                try cancellationCheck?()
                var formatRequirements: Result<SceneResolvedMaterialShaderSchema.TextureFormatRequirements, Failure>?
                if template.bindsImageLayerColor {
                    let graph = template.shaderContract.sourceGraphCacheSHA256
                    formatRequirements = formatRequirementsByGraph[graph]
                        ?? SceneResolvedMaterialShaderSchema.textureFormatRequirements(in: template)
                    formatRequirementsByGraph[graph] = formatRequirements
                }
                let sourceFormats = (try? formatRequirements?.get()).map { requirements in
                    SceneResolvedMaterialShaderSchema.sourceFormatFacts(
                        template, requirements: requirements) { path in
                            if let captureSourceFormat, probedFormatAssets.insert(path).inserted {
                                formatCaptures[path] = captureSourceFormat(path)
                            }
                            return formatCaptures[path].flatMap {
                                SceneShaderTextureFormat(rawValue: $0.rawFormat)
                            }
                        }
                } ?? [:]
                var sourceAssets: Set<SceneAssetTextureIdentity> = []
                var sourceProperties: Set<SceneUserPropertyTextureIdentity> = []
                var sourceProviders: Set<SystemProviderDemand> = []
                var sourceIssues: Set<ResourceDemandIssue> = []
                func collect(_ template: Template) throws -> ResourceDemands {
                    try cancellationCheck?()
                    return collectResourceDemands(template, owner: .sourceMaterial(key),
                        implicitFramebufferIdentity: nil, demands: &sourceAssets,
                        userDemands: &sourceProperties, systemDemands: &sourceProviders,
                        issues: &sourceIssues, analyses: analyses, formatSlots: formatRequirements?.map(\.slots),
                        sourceFormats: sourceFormats)
                }
                let demand = try collect(template)
                demands.formUnion(sourceAssets)
                userDemands.formUnion(sourceProperties)
                systemDemands.formUnion(sourceProviders)
                issues.formUnion(sourceIssues)
                var withoutEnvironment: SourceMaterialEntry.WithoutEnvironment?
                if demand.readsSceneEnvironment == true, let fallback = template.sourceWithoutReflection {
                    let primaryCounts = (sourceAssets.count, sourceProperties.count, sourceProviders.count)
                    let fallbackDemand = try collect(fallback)
                    // The alternate may use only resources requested by the primary path.
                    if fallbackDemand.readsSceneEnvironment == false,
                       primaryCounts == (sourceAssets.count, sourceProperties.count, sourceProviders.count) {
                        withoutEnvironment = .init(template: fallback, textureFormatSlots: fallbackDemand.formats,
                            formatSeedSamplers: fallbackDemand.formatSeedSamplers)
                    }
                }
                let outcome: (entry: Entry, mayReadSceneEnvironment: Bool) = if template.bindsImageLayerColor,
                   case let .failure(failure) = demand.formats {
                    (.failure(failure), false)
                } else {
                    (.template(template, textureFormatSlots: demand.formats),
                     demand.readsSceneEnvironment != false || template.hasAuthoredSceneEnvironmentCandidate)
                }
                result[layer.id] = .init(key: key, entry: outcome.entry,
                    sharedModelPath: proof.map { normalized($0.modelPath) },
                    capturesMainTarget: capturesMainTarget, formatSeedSamplers: demand.formatSeedSamplers,
                    withoutEnvironment: withoutEnvironment, mayReadSceneEnvironment: outcome.mayReadSceneEnvironment)
            }
        }
        return result
    }

    /// Only interface-proven material inputs may borrow the existing
    /// typed producers. Unknown dynamic fields keep the original rejection.
    private static func sourceUniformIsAdmitted(
        name: String, value: SceneDocument.ShaderValue,
        proof: SceneBaseMaterialColorModulationCompiler.Binding?,
        sceneScriptTargets: Set<SceneDynamicTarget>,
        userPropertyProducers: Set<SceneDynamicUserPropertyProducer>
    ) -> Bool {
        guard value.timeline == nil, value.timelineDiagnostics.isEmpty else { return false }
        if value.bindingKeys.isEmpty { return true }
        guard let proof else { return false }
        let target = SceneDynamicTarget.materialConstant(layerID: proof.sourceLayerID,
            passIndex: 0, name: name, materialPath: proof.materialPath)
        func hasUserProducer(_ key: String, _ type: SceneDynamicValueType) -> Bool {
            let matches = userPropertyProducers.filter { $0.target == target }
            return matches.count == 1 && matches.first?.propertyKey == key
                && matches.first?.valueType == type
        }
        if name == proof.colorKey {
            guard value.scriptSource == proof.scriptSource,
                  value.userBinding == proof.colorUserPropertyKey else { return false }
            var keys = ["value"]
            if proof.scriptSource != nil {
                keys.append("script")
                guard sceneScriptTargets.contains(target) else { return false }
            }
            if value.scriptProperties != nil { keys.append("scriptproperties") }
            if let key = proof.colorUserPropertyKey {
                keys.append("user")
                guard proof.authoredOnlyUniforms.contains(name) || hasUserProducer(key, .vector3)
                else { return false }
            }
            return value.bindingKeys.sorted() == keys.sorted()
        }
        guard let key = name == proof.alphaKey
                ? proof.alphaUserPropertyKey : proof.scalarUserPropertyKeys[name],
              value.bindingKeys.sorted() == ["user", "value"],
              value.userBinding == key, value.scriptSource == nil,
              value.scriptProperties == nil else { return false }
        return proof.authoredOnlyUniforms.contains(name) || hasUserProducer(key, .scalar)
    }

    /// Evaluation writes raw material output into a transparent source target;
    /// final layer blending is still owned by the compositor. Preserve raw
    /// declarations and reject conflicting explicit states instead of claiming
    /// that omitted authored blending/culling has a proven backend default.
    private static func sourceEvaluationState(
        _ raw: SceneResolvedMaterialNode.RenderState,
        allowsTranslucentOverwrite: Bool,
        capturesMainTarget: Bool = false
    ) -> SceneMaterialRenderState? {
        func allows(_ value: String?, _ expected: String) -> Bool {
            value == nil || value?.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() == expected
        }
        if capturesMainTarget {
            guard raw.blending != nil, allows(raw.blending, "translucent"),
                  raw.depthTest != nil, allows(raw.depthTest, "enabled"),
                  raw.depthWrite != nil, allows(raw.depthWrite, "disabled"),
                  raw.cullMode != nil, allows(raw.cullMode, "nocull"),
                  raw.alphaWriting == nil || allows(raw.alphaWriting, "default")
                    || allows(raw.alphaWriting, "enabled") else { return nil }
            // This pass evaluates raw color. Its declared read-only scene
            // depth is preserved by the role and consumed only at final replay.
            return .init(rawValues: .init(blending: raw.blending, depthTest: raw.depthTest,
                depthWrite: raw.depthWrite, cullMode: raw.cullMode, alphaWriting: raw.alphaWriting),
                blending: .normal, depthTest: .disabled, depthWrite: .disabled,
                cullMode: .noCull, alphaWriting: .enabled)
        }
        let provenRawOverwrite = allowsTranslucentOverwrite && allows(raw.blending, "translucent")
            && allows(raw.alphaWriting, "default")
        guard (allows(raw.blending, "normal") || provenRawOverwrite), allows(raw.depthTest, "disabled"),
              allows(raw.depthWrite, "disabled"), allows(raw.cullMode, "nocull"),
              raw.alphaWriting == nil || allows(raw.alphaWriting, "enabled") || provenRawOverwrite else { return nil }
        return .init(rawValues: .init(blending: raw.blending, depthTest: raw.depthTest,
            depthWrite: raw.depthWrite, cullMode: raw.cullMode, alphaWriting: raw.alphaWriting),
            blending: .normal, depthTest: .disabled, depthWrite: .disabled,
            cullMode: .noCull, alphaWriting: raw.alphaWriting == nil ? .unspecified : .enabled)
    }

    private typealias ResourceDemands = (
        formats: Result<Set<Int>, Failure>, formatSeedSamplers: [Int: SceneResolvedMaterialShaderSchema.Sampler],
        readsSceneEnvironment: Bool?
    )

    private static func collectResourceDemands(
        _ template: Template,
        owner: DemandOwner,
        implicitFramebufferIdentity: Graph.TextureIdentity?,
        demands: inout Set<SceneAssetTextureIdentity>,
        userDemands: inout Set<SceneUserPropertyTextureIdentity>,
        systemDemands: inout Set<SystemProviderDemand>,
        issues: inout Set<ResourceDemandIssue>,
        analyses: ResourceDemandAnalysisCache,
        formatSlots knownFormatSlots: Result<Set<Int>, Failure>? = nil,
        sourceFormats: [Int: SceneResolvedMaterialShaderSchema.SourceFormatFact] = [:]
    ) -> ResourceDemands {
        let analysisKey = SceneMaterialDemandAnalysisPersistentCache
            .ResourceDemandAnalysisKey(
            template: template,
            implicitFramebufferIdentity: implicitFramebufferIdentity,
            sourceFormats: sourceFormats
        )
        let analysis = analyses.result(for: analysisKey) {
            if let persisted = SceneMaterialDemandAnalysisPersistentCache
                .load(key: analysisKey) {
                return .ready(
                    textureFormatSlots: persisted.textureFormatSlots,
                    samplers: persisted.samplers,
                    reachableSamplerSlots: persisted.reachableSamplerSlots
                )
            }
            let formatSlots = knownFormatSlots ?? SceneResolvedMaterialShaderSchema.textureFormatSlots(in: template)
            do {
                let textureFormatSlots = try formatSlots.get()
                let seedSamplers = try SceneResolvedMaterialShaderSchema.unconditionalSamplers(template)
                var samplers = try SceneResolvedMaterialShaderSchema.reachableSamplers(
                    template,
                    textureFormatSlots: textureFormatSlots,
                    implicitFramebufferIdentity: implicitFramebufferIdentity,
                    sourceFormats: sourceFormats,
                    seedSamplers: seedSamplers
                )
                let reachableSamplerSlots = Set(samplers.keys)
                // Non-presence declarations participate before the fixed point. A
                // combo-bearing default is demanded only when a stable prepared
                // variant actually retains that sampler.
                for (slot, sampler) in seedSamplers
                    where sampler.readinessCombo == nil && samplers[slot] == nil {
                    samplers[slot, default: []].insert(sampler)
                }
                SceneMaterialDemandAnalysisPersistentCache.store(
                    textureFormatSlots: textureFormatSlots,
                    samplers: samplers,
                    reachableSamplerSlots: reachableSamplerSlots,
                    key: analysisKey
                )
                return .ready(
                    textureFormatSlots: textureFormatSlots,
                    samplers: samplers,
                    reachableSamplerSlots: reachableSamplerSlots
                )
            } catch {
                return .failed(String(describing: error), textureFormatSlots: formatSlots)
            }
        }
        let textureFormatSlots: Set<Int>
        let samplers: [Int: Set<SceneResolvedMaterialShaderSchema.Sampler>]
        let reachableSamplerSlots: Set<Int>
        switch analysis {
        case let .ready(formatSlots, reachable, activeSlots):
            textureFormatSlots = formatSlots
            samplers = reachable
            reachableSamplerSlots = activeSlots
        case let .failed(errorDescription, formatSlots):
            if template.bindsImageLayerColor {
                let failure = Failure(phase: .preparation, code: .shaderPreparationFailed, details: [errorDescription])
                return (formatSlots.flatMap { _ in .failure(failure) }, [:], nil)
            }
#if DEBUG
            print(
                "MWX resolved material sampler reachability rejection:"
                    + " owner=\(owner.reportToken)"
                    + " error=\(errorDescription)"
            )
#endif
            for slot in template.textureSlots.compactMap({ $0 }) {
                for projected in demandProjection(for: slot).candidates {
                    recordUnproven(
                        projected.candidate.reference,
                        owner: owner,
                        slot: slot.index,
                        code: .samplerSchemaUnavailable,
                        sampler: nil,
                        issues: &issues
                    )
                }
            }
            return (formatSlots, [:], nil)
        }
        let readsSceneEnvironment = template.effectContext == nil && reachableSamplerSlots.contains { slot in
            slot != 0 && samplers[slot]?.contains {
                SceneResolvedMaterialShaderSchema.sceneEnvironmentReference(
                    template: template, sampler: $0, slot: slot) != nil
            } == true
        }
        for slotIndex in 0 ..< 8 {
            let projection = demandProjection(
                for: template.textureSlots[slotIndex]
            )
            for projected in projection.candidates {
                guard let textureSlot = projection.slot else { continue }
                let reference = projected.candidate.reference
                guard let slotSamplers = samplers[slotIndex], !slotSamplers.isEmpty else {
                    // No reachable or bootstrap sampler consumes this slot.
                    continue
                }
                for sampler in slotSamplers {
                    guard let purpose = SceneResolvedMaterialTextureSlotPurpose
                        .fact(
                            in: textureSlot,
                            candidateOrdinal: projected.ordinal,
                            sampler: sampler
                        )?.purpose else {
                        if reachableSamplerSlots.contains(slotIndex) {
                            recordUnproven(
                                reference,
                                owner: owner,
                                slot: slotIndex,
                                code: .purposeUnproven,
                                sampler: sampler,
                                issues: &issues
                            )
                        }
                        continue
                    }
                    switch reference {
                    case let .asset(path):
                        demands.insert(.init(path: path, purpose: purpose))
                    case let .userProperty(request):
                        if let identity = SceneUserPropertyTextureIdentity(
                            propertyKey: request.key,
                            purpose: purpose
                        ) {
                            userDemands.insert(identity)
                        }
                    case let .provider(request):
                        if case let .system(name) = request {
                            systemDemands.insert(.init(name: name, purpose: purpose))
                        }
                    case .graph:
                        break
                    }
                }
            }
            guard projection.reachesDefault else { continue }
            for sampler in samplers[slotIndex] ?? [] {
                if reachableSamplerSlots.contains(slotIndex),
                   let checker = SceneResolvedMaterialShaderSchema.missingTextureFallback(
                       template: template, sampler: sampler, hasFormatCombo: textureFormatSlots.contains(slotIndex)
                   ) {
                    systemDemands.insert(checker)
                }
                if sampler.readinessCombo != nil {
                    guard !textureFormatSlots.contains(slotIndex),
                          SceneResolvedMaterialShaderSchema.presenceIndependentDefault(
                                template: template,
                                sampler: sampler,
                                slot: slotIndex
                            ) != nil else {
                        continue
                    }
                }
                guard case let .asset(path)? = sampler.defaultTexture else { continue }
                let reference = Template.TextureReference.asset(path)
                guard let purpose = SceneResolvedMaterialShaderSchema.purpose(for: reference, sampler: sampler) else {
                    if reachableSamplerSlots.contains(slotIndex) {
                        Self.diagnoseUnproven(
                            .asset(path), owner: owner, slot: sampler.slot,
                            code: .purposeUnproven, sampler: sampler
                        )
                        issues.insert(.init(
                            owner: owner, slot: sampler.slot,
                            reference: .asset(path), code: .purposeUnproven
                        ))
                    }
                    continue
                }
                demands.insert(.init(path: path, purpose: purpose))
            }
        }
        var formatSeeds: [Int: SceneResolvedMaterialShaderSchema.Sampler] = [:]
        for (slot, fact) in sourceFormats {
            guard case .texture = fact, let candidates = samplers[slot], candidates.count == 1 else { continue }
            formatSeeds[slot] = candidates.first
        }
        return (.success(textureFormatSlots), formatSeeds, readsSceneEnvironment)
    }

    private static func demandProjection(
        for slot: Template.TextureSlot?
    ) -> (
        slot: Template.TextureSlot?,
        candidates: [(ordinal: Int, candidate: Template.TextureCandidate)],
        reachesDefault: Bool
    ) {
        guard let slot else { return (nil, [], true) }
        var candidates: [(
            ordinal: Int,
            candidate: Template.TextureCandidate
        )] = []
        for ordinal in slot.candidates.indices.reversed() {
            let candidate = slot.candidates[ordinal]
            candidates.append((ordinal, candidate))
            if case .graph = candidate.reference {
                return (slot, candidates, false)
            }
            if case let .provider(provider) = candidate.reference {
                switch provider {
                case .namedLayerTarget, .sceneBackground, .sceneEnvironment:
                    return (slot, candidates, false)
                case .system:
                    break
                }
            }
        }
        return (slot, candidates, true)
    }

    private static func recordUnproven(
        _ reference: Template.TextureReference,
        owner: DemandOwner,
        slot: Int,
        code: ResourceDemandIssue.Code,
        sampler: SceneResolvedMaterialShaderSchema.Sampler?,
        issues: inout Set<ResourceDemandIssue>
    ) {
        let unresolved: ResourceDemandIssue.Reference
        switch reference {
        case let .asset(path):
            unresolved = .asset(path)
        case let .userProperty(request):
            unresolved = .userProperty(request.key)
        case let .provider(request):
            guard case let .system(name) = request else { return }
            unresolved = .system(name)
        case .graph:
            return
        }
        diagnoseUnproven(
            unresolved, owner: owner, slot: slot, code: code, sampler: sampler
        )
        issues.insert(.init(owner: owner, slot: slot, reference: unresolved, code: code))
    }

    private static func diagnoseUnproven(
        _ reference: ResourceDemandIssue.Reference,
        owner: DemandOwner,
        slot: Int,
        code: ResourceDemandIssue.Code,
        sampler: SceneResolvedMaterialShaderSchema.Sampler?
    ) {
#if DEBUG
        let samplerName = sampler?.name ?? "<missing>"
        let samplerMode = sampler.map { String(describing: $0.mode) } ?? "<missing>"
        let materialKey = sampler?.materialKey ?? "<none>"
        let defaultTexture = sampler.map { sampler in
            switch sampler.defaultTexture {
            case let .asset(path): "asset:\(path.value)"
            case let .internalTarget(name): "internal:\(name.authoredName)"
            case nil: "<none>"
            }
        } ?? "<missing>"
        print(
            "MWX resolved material resource demand rejection:"
                + " owner=\(owner.reportToken)"
                + " slot=\(slot) reference=\(reference.reportValue)"
                + " reason=\(code.rawValue)"
                + " sampler=\(samplerName) mode=\(samplerMode)"
                + " material=\(materialKey) default=\(defaultTexture)"
        )
#endif
    }

    private static func less(_ lhs: Key, _ rhs: Key) -> Bool {
        lhs.reportToken < rhs.reportToken
    }

    private static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").lowercased()
    }
}

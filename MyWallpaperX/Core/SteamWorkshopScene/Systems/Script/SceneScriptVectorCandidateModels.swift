import Foundation

nonisolated struct SceneScriptValueEvaluation: Equatable, Sendable {
    let value: SceneDynamicValue
    /// A no-update evaluation adopted its input rather than an authored value.
    /// Admission may rebase it onto the same Timeline preview.
    let valueFollowsInput: Bool
    let layerTopologyOwnerIdentity: UInt64?
    let materialFunctionMutations: [SceneScriptMaterialFunctionMutation]
    let animationMutations: [SceneTimelinePlaybackMutation]
    let cameraCommands: [SceneScriptCameraCommand]
    let layerMutations: [SceneScriptLayerMutation]
    let puppetBoneMutations: [SceneScriptPuppetBoneMutation]
    let particlePlaybackCommands: [SceneScriptParticlePlaybackCommand]
    let puppetAnimationCommands: [ScenePuppetAnimationCommand]
    let puppetAnimationCallbackRegistrations: Int
    let mediaPlaybackCommands: [SceneScriptMediaPlaybackCommand]
    let textureAnimationCommands:
        [SceneTextureAnimationCommand]

    init(
        value: SceneDynamicValue,
        materialFunctionMutations: [SceneScriptMaterialFunctionMutation],
        animationMutations: [SceneTimelinePlaybackMutation],
        layerMutations: [SceneScriptLayerMutation],
        puppetBoneMutations: [SceneScriptPuppetBoneMutation] = [],
        mediaPlaybackCommands: [SceneScriptMediaPlaybackCommand],
        textureAnimationCommands:
            [SceneTextureAnimationCommand],
        particlePlaybackCommands: [SceneScriptParticlePlaybackCommand] = [],
        puppetAnimationCommands: [ScenePuppetAnimationCommand] = [],
        puppetAnimationCallbackRegistrations: Int = 0,
        valueFollowsInput: Bool = false,
        layerTopologyOwnerIdentity: UInt64? = nil,
        cameraCommands: [SceneScriptCameraCommand] = []
    ) {
        self.layerTopologyOwnerIdentity = layerTopologyOwnerIdentity
        self.cameraCommands = cameraCommands
        self.puppetAnimationCommands = puppetAnimationCommands
        self.puppetAnimationCallbackRegistrations = puppetAnimationCallbackRegistrations
        self.particlePlaybackCommands = particlePlaybackCommands
        self.value = value
        self.valueFollowsInput = valueFollowsInput
        self.materialFunctionMutations = materialFunctionMutations
        self.animationMutations = animationMutations
        self.layerMutations = layerMutations
        self.puppetBoneMutations = puppetBoneMutations
        self.mediaPlaybackCommands = mediaPlaybackCommands
        self.textureAnimationCommands = textureAnimationCommands
    }
}

nonisolated struct SceneScriptVectorCandidate: Sendable {
    let authoredOrdinal: Int
    let source: String
    let definition: SceneDynamicTargetDefinition
    let properties: [String: SceneScriptPropertyInput]
    let livePropertyInputTargets: Set<SceneDynamicTarget>
    let hasCurrentAnimation: Bool
    let dynamicImageReferences: [SceneScriptDynamicImageReference]
    let requiresStatefulOwner: Bool
    /// A side-effect-free direct Vec3 projection may observe a `shared` key
    /// before its authored producer has published the first frame. Prepare
    /// these readers after effectful producers; return validation stays live.
    let evaluatesAfterSharedProviders: Bool
    /// Package-local image model whose proven neutral base-material tint is
    /// driven by this typed owner. Dynamic instances reuse the target value;
    /// the model path never selects an algorithm.
    let dynamicMaterialModelPath: String?
    /// A validated user-property input feeding this sole value producer.
    var userPropertyInputKey: String? = nil
    /// The binding's authored `visible` seed for effect-visibility owners:
    /// the C getter's read default before any staged write. Deliberately the
    /// binding seed, NOT the definition's prepared `authoredValue` (which
    /// carries the load-prepared state); nil on every other candidate kind.
    var effectVisibilityGetterSeed: Bool? = nil
    var puppetAnimationIdentity: ScenePuppetAnimationIdentity? = nil
    /// Authored owner identity when the canonical value target is camera-wide.
    var sourceLayerID: Int? = nil

    var allowsDynamicLayerSideEffects: Bool {
        requiresStatefulOwner || !dynamicImageReferences.isEmpty
    }
}

/// Side-effect-free projection of authored non-scalar typed bindings. Pass-owned
/// candidates are only metadata until resolved-material admission identifies
/// an actual consumer; projecting this catalog never evaluates JavaScript.
nonisolated struct SceneScriptVectorCandidateCatalog: Sendable {
    private let candidates: [SceneScriptVectorCandidate]
    private let candidateIndices: [SceneDynamicTarget: Int]
    let duplicateTargets: Set<SceneDynamicTarget>
    /// One prepared shader proof shared by material properties and source consumers.
    private(set) var materialBindings: [SceneBaseMaterialColorModulationCompiler.Binding]

    static let empty = Self(candidates: [])

    init(candidates: [SceneScriptVectorCandidate], materialBindings: [SceneBaseMaterialColorModulationCompiler.Binding] = []) {
        self.materialBindings = materialBindings
        self.candidates = candidates
        var indices: [SceneDynamicTarget: Int] = [:]
        var duplicates: Set<SceneDynamicTarget> = []
        for (index, candidate) in candidates.enumerated() {
            let target = candidate.definition.target
            guard !duplicates.contains(target) else { continue }
            if indices.updateValue(index, forKey: target) != nil {
                indices.removeValue(forKey: target)
                duplicates.insert(target)
            }
        }
        candidateIndices = indices
        duplicateTargets = duplicates
    }

    var uniqueCandidates: [SceneScriptVectorCandidate] {
        guard !duplicateTargets.isEmpty else { return candidates }
        return candidates.filter { !duplicateTargets.contains($0.definition.target) }
    }

    var targets: Set<SceneDynamicTarget> { Set(candidateIndices.keys) }

    var passTargets: Set<SceneDynamicTarget> {
        Set(candidateIndices.keys.filter {
            if case .effectConstant = $0 { return true }
            return false
        })
    }

    func consumesUserProperty(
        key: String, target: SceneDynamicTarget, valueType: SceneDynamicValueType?
    ) -> Bool {
        guard let index = candidateIndices[target] else { return false }
        let candidate = candidates[index]
        return candidate.userPropertyInputKey == key && candidate.definition.valueType == valueType
    }

    var nonPassTargets: Set<SceneDynamicTarget> {
        Set(candidateIndices.keys.filter {
            if case .effectConstant = $0 { return false }
            return true
        })
    }

    var animationTargets: Set<SceneDynamicTarget> {
        Set(uniqueCandidates.compactMap { candidate in
            candidate.hasCurrentAnimation ? candidate.definition.target : nil
        })
    }

    func replacingMaterialBindings(
        _ bindings: [SceneBaseMaterialColorModulationCompiler.Binding]
    ) -> Self {
        var copy = self
        copy.materialBindings = bindings
        return copy
    }

    func excludingTargets(
        _ targets: Set<SceneDynamicTarget>
    ) -> Self {
        guard !targets.isEmpty else { return self }
        return .init(candidates: candidates.filter {
            !targets.contains($0.definition.target)
        }, materialBindings: materialBindings)
    }

    var dynamicImageMaterialColorTargets: [String: SceneDynamicTarget] {
        let entries = uniqueCandidates.compactMap { candidate -> (
            String, SceneDynamicTarget
        )? in
            guard let path = candidate.dynamicMaterialModelPath else {
                return nil
            }
            return (path.lowercased(), candidate.definition.target)
        }
        let grouped = Dictionary(grouping: entries, by: \.0)
        return Dictionary(uniqueKeysWithValues: grouped.compactMap { path, values in
            guard values.count == 1, let target = values.first?.1 else {
                return nil
            }
            return (path, target)
        })
    }
}

nonisolated struct SceneScriptVectorPassCompilation: Sendable {
    let requestedTargets: Set<SceneDynamicTarget>
    let instantiatedTargets: Set<SceneDynamicTarget>
    let failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure]
    // Only an owner constructor/configuration failure can poison the shared
    // QuickJS domain. Identity/layer preflight failures stay in this domain.
    var requiresDomainReconstruction: Bool = false

    var failedTargets: Set<SceneDynamicTarget> { Set(failures.keys) }
    var deferredTargets: Set<SceneDynamicTarget> {
        requestedTargets.subtracting(instantiatedTargets).subtracting(failedTargets)
    }
}

nonisolated struct SceneScriptVectorProgramConstruction: @unchecked Sendable {
    let program: SceneScriptVectorProgram
    let requestedTargets: Set<SceneDynamicTarget>
    let instantiatedTargets: Set<SceneDynamicTarget>
    let failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure]
    // Only a started owner constructor can contaminate the shared domain.
    var requiresDomainReconstruction: Bool = false

    var deferredTargets: Set<SceneDynamicTarget> {
        requestedTargets.subtracting(instantiatedTargets).subtracting(failures.keys)
    }
}

nonisolated extension SceneScriptOwnerEffects {
    mutating func append(_ evaluation: SceneScriptValueEvaluation) {
        layerTopologyOwnerIdentity = evaluation.layerTopologyOwnerIdentity ?? layerTopologyOwnerIdentity
        materialFunctionMutations.append(contentsOf: evaluation.materialFunctionMutations)
        animationMutations.append(contentsOf: evaluation.animationMutations)
        cameraCommands.append(contentsOf: evaluation.cameraCommands)
        layerMutations.append(contentsOf: evaluation.layerMutations)
        mediaPlaybackCommands.append(contentsOf: evaluation.mediaPlaybackCommands)
        textureAnimationCommands.append(contentsOf: evaluation.textureAnimationCommands)
        particlePlaybackCommands.append(contentsOf: evaluation.particlePlaybackCommands)
        puppetBoneMutations.append(contentsOf: evaluation.puppetBoneMutations)
        puppetAnimationCommands.append(contentsOf: evaluation.puppetAnimationCommands)
        puppetAnimationCallbackRegistrations += evaluation.puppetAnimationCallbackRegistrations
    }

    mutating func append(_ mutations: SceneScriptMediaEventMutations) {
        materialFunctionMutations.append(contentsOf: mutations.materialFunctions)
        animationMutations.append(contentsOf: mutations.animations)
        cameraCommands.append(contentsOf: mutations.cameraCommands)
        layerMutations.append(contentsOf: mutations.layers)
        mediaPlaybackCommands.append(contentsOf: mutations.mediaPlaybackCommands)
        textureAnimationCommands.append(contentsOf: mutations.textureAnimationCommands)
        particlePlaybackCommands.append(contentsOf: mutations.particlePlaybackCommands)
        puppetBoneMutations.append(contentsOf: mutations.puppetBones)
        puppetAnimationCommands.append(contentsOf: mutations.puppetAnimationCommands)
        puppetAnimationCallbackRegistrations += mutations.puppetAnimationCallbackRegistrations
    }

}

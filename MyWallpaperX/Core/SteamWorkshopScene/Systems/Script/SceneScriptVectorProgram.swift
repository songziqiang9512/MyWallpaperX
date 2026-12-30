import Foundation
/// Generic typed vector VM route. Admission is based only on the
/// loss-preserving binding owner/path/type and descriptor identity. JavaScript
/// semantics remain owned by QuickJS; there is no source-shape interpreter.
nonisolated final class SceneScriptVectorProgram: @unchecked Sendable {
    private(set) var definitions: [SceneDynamicTargetDefinition]
    private(set) var bindings: [SceneScriptVectorBinding]
    private(set) var inputTargets: Set<SceneDynamicTarget>
    private(set) var inputValueTypes: Set<SceneDynamicValueType>
    private var bindingIndicesByTarget: [SceneDynamicTarget: Int] = [:]
    private var evaluationBindingIndices: [Int]
    let domain: SceneScriptQuickJSDomain?
    let generation: UInt64
    let cameraOriginInputLayerID: Int?
    private let userPropertyKinds: [String: SceneUserPropertyKind]
    private(set) var disabledTargets: Set<SceneDynamicTarget> = [] {
        didSet { if disabledTargets != oldValue { domain?.systemInputConsumersChanged = true } }
    }
    private var retiredTargets: Set<SceneDynamicTarget> = []
#if DEBUG
    private var reportedTargets: Set<SceneDynamicTarget> = []
#endif
#if DEBUG
    private var reportedAudioTargets: Set<SceneDynamicTarget> = []
#endif
#if DEBUG
    private var reportedAudioValueTargets: Set<SceneDynamicTarget> = []
#endif
    let frameLedger = SceneScriptProgramFrameLedger()
    private var cachedUserPropertiesJSONRevision: UInt64?
    private var cachedUserPropertiesJSON: String?
    private var scriptPropertiesJSONCache = SceneScriptPropertyInputJSONCache()
    var liveUserPropertyConsumerTargetsByKey: [String: Set<SceneDynamicTarget>] {
        let targets = Set(bindings.compactMap {
            $0.owner.handlesUserProperties ? $0.definition.target : nil
        })
        return Dictionary(uniqueKeysWithValues: userPropertyKinds.keys.map { ($0, targets) })
    }
    var activeLivePropertyInputTargets: Set<SceneDynamicTarget> {
        bindings.reduce(into: Set<SceneDynamicTarget>()) {
            if !disabledTargets.contains($1.definition.target) || $1.owner.canRetryUserPropertyCallback {
                $0.formUnion($1.livePropertyInputTargets)
            }
        }
    }
    private init(
        domain: SceneScriptQuickJSDomain?,
        cameraOriginInputLayerID: Int?,
        bindings: [SceneScriptVectorBinding],
        generation: UInt64,
        userPropertyDefinitions: [SceneUserPropertyDefinition]
    ) {
        self.domain = domain
        self.cameraOriginInputLayerID = cameraOriginInputLayerID
        self.bindings = bindings
        evaluationBindingIndices = Array(bindings.indices)
        self.generation = generation; definitions = bindings.map(\.definition)
        inputTargets = Set(bindings.map { $0.definition.target }); inputValueTypes = Set(bindings.map { $0.definition.valueType })
        bindingIndicesByTarget = Dictionary(uniqueKeysWithValues: bindings.enumerated().map { ($0.element.definition.target, $0.offset) })
        userPropertyKinds = Dictionary(
            uniqueKeysWithValues: userPropertyDefinitions.map { ($0.key, $0.kind) }
        )
    }
    static func compile(
        domain: SceneScriptQuickJSDomain?,
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        userPropertyDefinitions: [SceneUserPropertyDefinition],
        timelineTargets: Set<SceneDynamicTarget> = [],
        admittedLayerColorConsumerIDs: Set<Int> = [],
        excludedTargets: Set<SceneDynamicTarget> = [],
        generation: UInt64,
        budget: SceneScriptScalarBudget = .default,
        preparedDescriptor: SceneRenderDescriptor? = nil
    ) -> SceneScriptVectorProgram {
        let projection = project(
            descriptor: descriptor,
            scriptBindings: scriptBindings,
            timelineTargets: timelineTargets,
            admittedLayerColorConsumerIDs: admittedLayerColorConsumerIDs,
            excludedTargets: excludedTargets,
            preparedDescriptor: preparedDescriptor
        )
        let program = compileNonPass(
            domain: domain,
            descriptor: descriptor,
            projection: projection,
            userPropertyDefinitions: userPropertyDefinitions,
            generation: generation,
            budget: budget
        )
        _ = program.instantiatePassOwners(
            projection: projection,
            admittedTargets: projection.passTargets, descriptor: descriptor,
            budget: budget
        )
        return program
    }
    static func compileNonPass(
        domain: SceneScriptQuickJSDomain?,
        descriptor: SceneRenderDescriptor,
        projection: SceneScriptVectorCandidateCatalog,
        userPropertyDefinitions: [SceneUserPropertyDefinition],
        generation: UInt64,
        budget: SceneScriptScalarBudget = .default
    ) -> SceneScriptVectorProgram {
        compileNonPassCandidate(
            domain: domain,
            descriptor: descriptor,
            projection: projection,
            userPropertyDefinitions: userPropertyDefinitions,
            rejectedTargets: [],
            generation: generation,
            budget: budget
        ).program
    }
    static func compileNonPassCandidate(
        domain: SceneScriptQuickJSDomain?,
        descriptor: SceneRenderDescriptor,
        projection: SceneScriptVectorCandidateCatalog,
        userPropertyDefinitions: [SceneUserPropertyDefinition],
        rejectedTargets: Set<SceneDynamicTarget>,
        generation: UInt64,
        budget: SceneScriptScalarBudget = .default,
        constructionWork: SceneScriptConstructionWorkBudget? = nil
    ) -> SceneScriptVectorProgramConstruction {
        let requestedTargets = projection.nonPassTargets.subtracting(
            rejectedTargets
        )
        guard let domain else {
            let program = SceneScriptVectorProgram(
                domain: nil, cameraOriginInputLayerID: descriptor.camera.default2DOriginInputLayerID,
                bindings: [], generation: generation,
                userPropertyDefinitions: userPropertyDefinitions
            )
            let failure = SceneScriptScalarRuntimeFailure.invalidArgument(
                "QuickJS domain unavailable"
            )
            return .init(
                program: program,
                requestedTargets: requestedTargets,
                instantiatedTargets: [],
                failures: Dictionary(uniqueKeysWithValues:
                    requestedTargets.map { ($0, failure) }
                )
            )
        }
        do {
            try domain.configureLayerCatalog(descriptor)
        } catch {
            let failure = (error as? SceneScriptScalarRuntimeFailure)
                ?? .invalidArgument(String(describing: error))
            let program = SceneScriptVectorProgram(
                domain: nil, cameraOriginInputLayerID: descriptor.camera.default2DOriginInputLayerID,
                bindings: [], generation: generation,
                userPropertyDefinitions: userPropertyDefinitions
            )
            return .init(
                program: program,
                requestedTargets: requestedTargets,
                instantiatedTargets: [],
                failures: Dictionary(uniqueKeysWithValues:
                    requestedTargets.map { ($0, failure) }
                )
            )
        }
        let program = SceneScriptVectorProgram(
            domain: domain, cameraOriginInputLayerID: descriptor.camera.default2DOriginInputLayerID,
            bindings: [],
            generation: generation,
            userPropertyDefinitions: userPropertyDefinitions
        )
        let construction = program.instantiateCandidates(
            projection.uniqueCandidates.filter {
                requestedTargets.contains($0.definition.target)
            }, descriptor: descriptor,
            budget: budget, constructionWork: constructionWork
        )
        let instantiatedTargets = Set(program.definitions.map(\.target))
            .intersection(requestedTargets)
        return .init(
            program: program,
            requestedTargets: requestedTargets,
            instantiatedTargets: instantiatedTargets,
            failures: construction.failures,
            requiresDomainReconstruction: construction.requiresDomainReconstruction
        )
    }
    @discardableResult
    func instantiatePassOwners(
        projection: SceneScriptVectorCandidateCatalog,
        admittedTargets: Set<SceneDynamicTarget>,
        descriptor: SceneRenderDescriptor,
        budget: SceneScriptScalarBudget = .default,
        constructionWork: SceneScriptConstructionWorkBudget? = nil
    ) -> SceneScriptVectorPassCompilation {
        let requestedTargets = admittedTargets.intersection(projection.passTargets)
        let candidates = projection.uniqueCandidates.filter {
            requestedTargets.contains($0.definition.target)
        }
        let construction = instantiateCandidates(
            candidates, descriptor: descriptor,
            budget: budget,
            constructionWork: constructionWork
        )
        let failedTargets = Set(construction.failures.keys)
        let instantiatedTargets = requestedTargets.subtracting(failedTargets)
            .intersection(Set(definitions.map(\.target)))
        return .init(
            requestedTargets: requestedTargets,
            instantiatedTargets: instantiatedTargets,
            failures: construction.failures,
            requiresDomainReconstruction: construction.requiresDomainReconstruction
        )
    }
    private func instantiateCandidates(
        _ candidates: [SceneScriptVectorCandidate],
        descriptor: SceneRenderDescriptor,
        budget: SceneScriptScalarBudget,
        constructionWork: SceneScriptConstructionWorkBudget? = nil
    ) -> (
        failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure],
        requiresDomainReconstruction: Bool
    ) {
        let existingTargets = Set(definitions.map(\.target))
        var failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure] = [:]
        var requiresDomainReconstruction = false
        guard let domain else {
            return (
                Dictionary(uniqueKeysWithValues: candidates.map {
                    ($0.definition.target, .invalidArgument("QuickJS domain unavailable"))
                }),
                false
            )
        }
        for candidate in candidates
        where !existingTargets.contains(candidate.definition.target) {
            let target = candidate.definition.target
            guard let layerID = candidate.sourceLayerID ?? SceneScriptLayerMutationBridge.layerID(for: target),
                  candidate.sourceLayerID == nil
                    || (target == .camera(.origin) && descriptor.camera.default2DOriginInputLayerID == layerID),
                  let layer = descriptor.layers.first(where: { $0.id == layerID }) else {
                failures[target] = .invalidArgument(
                    "SceneScript owner layer identity unavailable"
                )
                continue
            }
            guard !candidate.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                failures[target] = .invalidSource
                continue
            }
            if target == .camera(.origin) {
                guard case let .vector3(x, y, z) = candidate.definition.authoredValue,
                      SceneDefault2DCameraInputProfile.acceptsOrigin([x, y, z],
                        nearZ: Double(descriptor.camera.nearZ),
                        farZ: Double(descriptor.camera.farZ)) else {
                    failures[target] = .invalidArgument("invalid default 2D camera origin seed")
                    continue
                }
            }
            let owner: SceneScriptValueOwner
            do {
                owner = try SceneScriptValueOwner(
                      domain: domain,
                      source: candidate.source,
                      target: target,
                      valueType: candidate.definition.valueType,
                      sourceLayerID: candidate.sourceLayerID,
                      cameraOriginDepthRange: target == .camera(.origin)
                        ? Double(descriptor.camera.nearZ)...Double(descriptor.camera.farZ) : nil,
                      effectNames: layer.effects.map(\.name),
                      hasCurrentAnimation: candidate.hasCurrentAnimation,
                      puppetAnimationIdentity: candidate.puppetAnimationIdentity,
                      allowsStatefulLayerSideEffects:
                        candidate.requiresStatefulOwner,
                      effectVisibilityGetterSeed:
                        candidate.effectVisibilityGetterSeed,
                      generation: generation,
                      budget: budget,
                      constructionWork: constructionWork
                )
            } catch let failure as SceneScriptScalarRuntimeFailure {
                failures[target] = failure
                requiresDomainReconstruction = true
                break
            } catch {
                failures[target] = .invalidArgument(String(describing: error))
                requiresDomainReconstruction = true
                break
            }
            bindings.append(.init(
                authoredOrdinal: candidate.authoredOrdinal,
                definition: candidate.definition,
                properties: SceneScriptPropertyInputCodec.preparing(
                    candidate.properties, kinds: userPropertyKinds
                ),
                livePropertyInputTargets: candidate.livePropertyInputTargets
                    .union(owner.handlesUserProperties || candidate.userPropertyInputKey != nil ? [target] : []),
                hasCurrentAnimation: candidate.hasCurrentAnimation,
                handlesMediaThumbnail: owner.handlesMediaThumbnail,
                handlesMediaPlayback: owner.handlesMediaPlayback,
                handlesMediaProperties: owner.handlesMediaProperties,
                handlesMediaTimeline: owner.handlesMediaTimeline,
                dynamicImageReferences: candidate.dynamicImageReferences,
                requiresStatefulOwner: candidate.requiresStatefulOwner,
                evaluatesAfterSharedProviders:
                    candidate.evaluatesAfterSharedProviders,
                owner: owner
            ))
            bindingIndicesByTarget[target] = bindings.count - 1
        }
        definitions = bindings.map(\.definition)
        // Owners are installed after empty-domain construction and again
        // after material pass admission. Freeze the actual admitted inputs,
        // not the empty construction seed; ordinary frames only read these.
        inputTargets = Set(definitions.map(\.target))
        inputValueTypes = Set(definitions.map(\.valueType))
        evaluationBindingIndices = bindings.indices.filter {
            !bindings[$0].evaluatesAfterSharedProviders
        } + bindings.indices.filter {
            bindings[$0].evaluatesAfterSharedProviders
        }
        return (failures, requiresDomainReconstruction)
    }
    func disableFailedInitialization(_ target: SceneDynamicTarget) {
        disabledTargets.insert(target)
    }

    func evaluate(
        inputs: [SceneDynamicTarget: SceneDynamicValue],
        effectivePropertyValues: [String: SceneUserPropertyValue],
        frame: SceneScriptFrameInput,
        propertyRevision: UInt64? = nil,
        targetFilter: SceneDynamicTarget? = nil,
        excludedTargets: Set<SceneDynamicTarget> = [],
        mediaThumbnailEvent: SceneScriptMediaThumbnailEventInput? = nil,
        mediaPlaybackEvent: SceneScriptMediaPlaybackEventInput? = nil,
        mediaPropertiesEvent: SceneScriptMediaPropertiesEventInput? = nil,
        mediaTimelineEvent: SceneScriptMediaTimelineEventInput? = nil,
        observedMediaEvents: SceneScriptObservedMediaFrameEvents? = nil,
        audioSpectrum: SceneAudioSpectrumSnapshot = .silent,
        interruptBudget: UInt64? = nil,
        userPropertiesJSON: String? = nil,
        priorVisibilityValues: [SceneDynamicTarget: Bool] = [:]
    ) -> SceneScriptVectorFrameResult {
        var currentInputs = inputs
        let observedMediaEvent = observedMediaEvents?.thumbnail ?? frameLedger.observedMediaThumbnailEvent.observe(mediaThumbnailEvent); let observedPlaybackEvent = observedMediaEvents?.playback ?? frameLedger.observedMediaPlaybackEvent.observe(mediaPlaybackEvent); let observedPropertiesEvent = observedMediaEvents?.properties ?? frameLedger.observedMediaPropertiesEvent.observe(mediaPropertiesEvent); let observedTimelineEvent = observedMediaEvents?.timeline ?? frameLedger.observedMediaTimelineEvent.observe(mediaTimelineEvent)
        let userJSON = userPropertiesJSON ?? SceneScriptPropertyInputCodec
            .userPropertiesJSON(
                values: effectivePropertyValues,
                kinds: userPropertyKinds
            )
        var values: [SceneDynamicTarget: SceneDynamicValue] = [:]
        var timelineInputTargets: Set<SceneDynamicTarget> = []
        var failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure] = [:]
        var materialFunctionMutations: [SceneScriptMaterialFunctionMutation] = []
        var animationMutations: [SceneTimelinePlaybackMutation] = []
        var layerMutations: [SceneScriptLayerMutation] = []
        var puppetBoneMutations: [SceneScriptPuppetBoneMutation] = []
        var puppetAnimationCommands: [ScenePuppetAnimationCommand] = []
        var mediaPlaybackCommands: [SceneScriptMediaPlaybackCommand] = []
        var videoCommandTargets: Set<SceneDynamicTarget> = []
        var ownerEffects: [SceneScriptOwnerEffects] = []
        let selectedBindingIndices: [Int]
        if let targetFilter, let index = bindingIndicesByTarget[targetFilter] {
            selectedBindingIndices = [index]
        } else if targetFilter != nil {
            selectedBindingIndices = []
        } else {
            selectedBindingIndices = evaluationBindingIndices
        }
        for bindingIndex in selectedBindingIndices {
            let binding = bindings[bindingIndex]
            let target = binding.definition.target
            if excludedTargets.contains(target) { continue }
            let retryingUserProperties = disabledTargets.contains(target)
            if retryingUserProperties {
                guard binding.owner.canRetryUserPropertyCallback(at: propertyRevision) else { continue }
            }
            guard let input = currentInputs[target],
                  input.valueType == binding.definition.valueType,
                  let propertiesJSON = scriptPropertiesJSONCache.value(
                      for: target,
                      inputs: binding.properties,
                      effectiveValues: effectivePropertyValues,
                      revision: propertyRevision
                  ) else { continue }
            // A property revision is an event only for an exported callback.
            // Value hooks still read the current snapshot through userJSON.
            let changedUserPropertiesJSON = binding.owner.handlesUserProperties
                ? frameLedger.appliedUserProperties.changedJSON(
                    for: target, current: effectivePropertyValues,
                    kinds: userPropertyKinds, revision: propertyRevision,
                    preparedCurrentJSON: userJSON,
                    previousAttempt: binding.owner.retryUserPropertyValues,
                    pendingKeys: binding.owner.pendingUserPropertyRecoveryKeys
                ) : nil
            if retryingUserProperties {
                guard changedUserPropertiesJSON != nil,
                      binding.owner.retryUserPropertyCallback(propertyRevision: propertyRevision) else { continue }
                disabledTargets.remove(target)
            }
            let pendingPlaybackEvent = observedPlaybackEvent.flatMap { event in
                binding.handlesMediaPlayback && event.generation
                    > frameLedger.consumedMediaPlaybackGenerations[target, default: 0]
                    ? event : nil
            }
            let pendingMediaEvent = observedMediaEvent.flatMap { event in
                binding.handlesMediaThumbnail && event.generation
                    > frameLedger.consumedMediaThumbnailGenerations[target, default: 0]
                    ? event : nil
            }
            let pendingPropertiesEvent = observedPropertiesEvent.flatMap { event in
                binding.handlesMediaProperties && event.generation
                    > frameLedger.consumedMediaPropertiesGenerations[target, default: 0]
                    ? event : nil
            }
            let pendingTimelineEvent = observedTimelineEvent.flatMap { event in
                binding.handlesMediaTimeline && event.generation
                    > frameLedger.consumedMediaTimelineGenerations[target, default: 0]
                    ? event : nil
            }
            // A shared buffer stays live even when its registering script has no update callback.
            if binding.owner.hasAudioRegistration {
                switch binding.owner.refreshAudio(audioSpectrum) {
                case .success:
#if DEBUG
                    if audioSpectrum.generation > 0, !audioSpectrum.isSilent,
                       reportedAudioTargets.insert(target).inserted {
                        let peak = [
                            audioSpectrum.left.max() ?? 0,
                            audioSpectrum.right.max() ?? 0,
                            audioSpectrum.left32.max() ?? 0,
                            audioSpectrum.right32.max() ?? 0,
                            audioSpectrum.left64.max() ?? 0,
                            audioSpectrum.right64.max() ?? 0,
                        ].max() ?? 0
                        NSLog(
                            "MWX SceneScript VM: target=%@ event=audioBuffersUpdated generation=%llu silent=%@ peak=%.9g route=generic-only",
                            String(describing: target),
                            audioSpectrum.generation,
                            audioSpectrum.isSilent ? "true" : "false",
                            peak
                        )
                    }
#else
                    break
#endif
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            // Idle event owners keep their callback lifetime without entering a passthrough update.
            if changedUserPropertiesJSON == nil,
               pendingPlaybackEvent == nil, pendingMediaEvent == nil,
               pendingPropertiesEvent == nil, pendingTimelineEvent == nil,
               !binding.owner.requiresFrameEvaluation(for: frame) && !binding.hasCurrentAnimation {
                continue
            }
            var callbackMaterialMutations: [SceneScriptMaterialFunctionMutation] = []
            var callbackAnimationMutations: [SceneTimelinePlaybackMutation] = []
            var callbackCameraCommands: [SceneScriptCameraCommand] = []
            var callbackLayerMutations: [SceneScriptLayerMutation] = []
            var initializationLayerMutations: [SceneScriptLayerMutation] = []
            var callbackParticlePlaybackCommands: [SceneScriptParticlePlaybackCommand] = []
            var callbackMediaPlaybackCommands: [SceneScriptMediaPlaybackCommand] = []
            var callbackTextureAnimationCommands:
                [SceneTextureAnimationCommand] = []
            var callbackPuppetBoneMutations: [SceneScriptPuppetBoneMutation] = []
            var callbackPuppetAnimationCommands: [ScenePuppetAnimationCommand] = []
            var callbackPuppetAnimationCallbackRegistrations = 0
            var playbackMutationCount = 0
            var propertiesLayerMutationCount = 0
            var thumbnailMutationCount = 0
            var evaluationInput = input
            let initializesValue = binding.owner.needsInitialization
            if changedUserPropertiesJSON != nil || pendingPlaybackEvent != nil
                || pendingMediaEvent != nil || pendingPropertiesEvent != nil
                || pendingTimelineEvent != nil {
                switch binding.owner.initializeIfNeeded(
                    input: input,
                    frame: frame,
                    scriptPropertiesJSON: propertiesJSON,
                    userPropertiesJSON: userJSON,
                    expectedGeneration: generation,
                    interruptBudget: interruptBudget
                ) {
                case let .success(initialization):
                    if let initialization {
                        evaluationInput = initialization.value
                        callbackMaterialMutations.append(
                            contentsOf: initialization.materialFunctionMutations
                        )
                        callbackAnimationMutations.append(
                            contentsOf: initialization.animationMutations
                        )
                        initializationLayerMutations.append(
                            contentsOf: initialization.layerMutations
                        )
                        callbackMediaPlaybackCommands.append(
                            contentsOf: initialization.mediaPlaybackCommands
                        )
                        callbackTextureAnimationCommands.append(
                            contentsOf: initialization.textureAnimationCommands
                        )
                        callbackParticlePlaybackCommands.append(contentsOf: initialization.particlePlaybackCommands)
                        callbackPuppetAnimationCommands.append(contentsOf: initialization.puppetAnimationCommands)
                        callbackCameraCommands.append(contentsOf: initialization.cameraCommands)
                        callbackPuppetAnimationCallbackRegistrations += initialization.puppetAnimationCallbackRegistrations
                    }
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            if let changedUserPropertiesJSON {
                switch binding.owner.dispatchUserProperties(
                    changedPropertiesJSON: changedUserPropertiesJSON,
                    scriptPropertiesJSON: propertiesJSON,
                    frame: frame,
                    userPropertiesJSON: userJSON,
                    interruptBudget: interruptBudget,
                    propertyRevision: propertyRevision,
                    effectivePropertyValues: effectivePropertyValues
                ) {
                case let .success(eventMutations):
                    callbackMaterialMutations.append(
                        contentsOf: eventMutations.materialFunctions
                    )
                    callbackAnimationMutations.append(
                        contentsOf: eventMutations.animations
                    )
                    callbackLayerMutations.append(contentsOf: eventMutations.layers)
                    callbackMediaPlaybackCommands.append(
                        contentsOf: eventMutations.mediaPlaybackCommands
                    )
                    callbackTextureAnimationCommands.append(
                        contentsOf: eventMutations.textureAnimationCommands
                    )
                    callbackParticlePlaybackCommands.append(contentsOf: eventMutations.particlePlaybackCommands)
                    callbackPuppetAnimationCommands.append(contentsOf: eventMutations.puppetAnimationCommands)
                    callbackCameraCommands.append(contentsOf: eventMutations.cameraCommands)
                    callbackPuppetAnimationCallbackRegistrations += eventMutations.puppetAnimationCallbackRegistrations
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            if binding.definition.valueType == .bool,
               !callbackMaterialMutations.isEmpty
                    || !callbackAnimationMutations.isEmpty {
                failures[target] = .invalidArgument(
                    "Boolean value owner produced out-of-cohort callback mutations"
                )
                disabledTargets.insert(target)
                binding.owner.discardLayerMutations()
                continue
            }
            if let pendingPlaybackEvent {
                switch binding.owner.dispatchMediaPlayback(
                    pendingPlaybackEvent,
                    frame: frame,
                    userPropertiesJSON: userJSON,
                    interruptBudget: interruptBudget
                ) {
                case let .success(eventMutations):
                    playbackMutationCount = eventMutations.materialFunctions.count
                        + eventMutations.animations.count
                    callbackMaterialMutations.append(
                        contentsOf: eventMutations.materialFunctions
                    )
                    callbackAnimationMutations.append(
                        contentsOf: eventMutations.animations
                    )
                    callbackLayerMutations.append(contentsOf: eventMutations.layers)
                    callbackMediaPlaybackCommands.append(
                        contentsOf: eventMutations.mediaPlaybackCommands
                    )
                    callbackTextureAnimationCommands.append(
                        contentsOf: eventMutations.textureAnimationCommands
                    )
                    callbackParticlePlaybackCommands.append(contentsOf: eventMutations.particlePlaybackCommands)
                    callbackPuppetAnimationCommands.append(contentsOf: eventMutations.puppetAnimationCommands)
                    callbackCameraCommands.append(contentsOf: eventMutations.cameraCommands)
                    callbackPuppetAnimationCallbackRegistrations += eventMutations.puppetAnimationCallbackRegistrations
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            if let pendingPropertiesEvent {
                switch binding.owner.dispatchMediaProperties(
                    pendingPropertiesEvent,
                    frame: frame,
                    userPropertiesJSON: userJSON,
                    interruptBudget: interruptBudget
                ) {
                case let .success(eventMutations):
                    propertiesLayerMutationCount = eventMutations.layers.count
                    callbackMaterialMutations.append(
                        contentsOf: eventMutations.materialFunctions
                    )
                    callbackAnimationMutations.append(
                        contentsOf: eventMutations.animations
                    )
                    callbackLayerMutations.append(contentsOf: eventMutations.layers)
                    callbackMediaPlaybackCommands.append(
                        contentsOf: eventMutations.mediaPlaybackCommands
                    )
                    callbackTextureAnimationCommands.append(
                        contentsOf: eventMutations.textureAnimationCommands
                    )
                    callbackParticlePlaybackCommands.append(contentsOf: eventMutations.particlePlaybackCommands)
                    callbackPuppetAnimationCommands.append(contentsOf: eventMutations.puppetAnimationCommands)
                    callbackCameraCommands.append(contentsOf: eventMutations.cameraCommands)
                    callbackPuppetAnimationCallbackRegistrations += eventMutations.puppetAnimationCallbackRegistrations
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            if let pendingMediaEvent {
                switch binding.owner.dispatchMediaThumbnail(
                    pendingMediaEvent,
                    frame: frame,
                    userPropertiesJSON: userJSON,
                    interruptBudget: interruptBudget
                ) {
                case let .success(eventMutations):
                    thumbnailMutationCount = eventMutations.materialFunctions.count
                        + eventMutations.animations.count
                    callbackMaterialMutations.append(
                        contentsOf: eventMutations.materialFunctions
                    )
                    callbackAnimationMutations.append(
                        contentsOf: eventMutations.animations
                    )
                    callbackLayerMutations.append(contentsOf: eventMutations.layers)
                    callbackMediaPlaybackCommands.append(
                        contentsOf: eventMutations.mediaPlaybackCommands
                    )
                    callbackTextureAnimationCommands.append(
                        contentsOf: eventMutations.textureAnimationCommands
                    )
                    callbackParticlePlaybackCommands.append(contentsOf: eventMutations.particlePlaybackCommands)
                    callbackPuppetAnimationCommands.append(contentsOf: eventMutations.puppetAnimationCommands)
                    callbackCameraCommands.append(contentsOf: eventMutations.cameraCommands)
                    callbackPuppetAnimationCallbackRegistrations += eventMutations.puppetAnimationCallbackRegistrations
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            if let pendingTimelineEvent {
                switch binding.owner.dispatchMediaTimeline(
                    pendingTimelineEvent,
                    frame: frame,
                    userPropertiesJSON: userJSON,
                    interruptBudget: interruptBudget
                ) {
                case let .success(eventMutations):
                    callbackMaterialMutations.append(
                        contentsOf: eventMutations.materialFunctions
                    )
                    callbackAnimationMutations.append(
                        contentsOf: eventMutations.animations
                    )
                    callbackLayerMutations.append(contentsOf: eventMutations.layers)
                    callbackMediaPlaybackCommands.append(
                        contentsOf: eventMutations.mediaPlaybackCommands
                    )
                    callbackTextureAnimationCommands.append(
                        contentsOf: eventMutations.textureAnimationCommands
                    )
                    callbackParticlePlaybackCommands.append(contentsOf: eventMutations.particlePlaybackCommands)
                    callbackPuppetAnimationCommands.append(contentsOf: eventMutations.puppetAnimationCommands)
                    callbackCameraCommands.append(contentsOf: eventMutations.cameraCommands)
                    callbackPuppetAnimationCallbackRegistrations += eventMutations.puppetAnimationCallbackRegistrations
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            let priorCallbackAuthoredMutations = callbackLayerMutations
            if binding.definition.valueType == .bool, !callbackLayerMutations.isEmpty {
                switch binding.owner.validateBooleanFrame(
                    value: evaluationInput, mutations: callbackLayerMutations
                ) {
                case let .success(resolved):
                    evaluationInput = resolved.value
                    callbackLayerMutations = resolved.mutations
                case let .failure(failure):
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner { disabledTargets.insert(target) }
                    binding.owner.discardLayerMutations()
                    continue
                }
            }
            switch binding.owner.evaluate(
                input: evaluationInput,
                frame: frame,
                scriptPropertiesJSON: propertiesJSON,
                userPropertiesJSON: userJSON,
                expectedGeneration: generation,
                interruptBudget: interruptBudget,
                priorCallbackAuthoredMutations: priorCallbackAuthoredMutations,
                priorVisibilityValue: priorVisibilityValues[target]
            ) {
            case let .success(evaluation):
                callbackLayerMutations.insert(
                    contentsOf: initializationLayerMutations,
                    at: callbackLayerMutations.startIndex
                )
                callbackLayerMutations.append(contentsOf: evaluation.layerMutations)
                callbackLayerMutations = SceneScriptLayerMutation.coalescing(
                    callbackLayerMutations
                )
                var value = evaluation.value
                if case let .layer(layerID, .visibility) = target,
                   callbackLayerMutations.contains(where: { $0.kind == .destroy && $0.layerID == layerID }) {
                    value = .bool(false)
                }
                if case let .failure(failure) = binding.owner.commitStorage() {
                    failures[target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(target)
                    }
                    binding.owner.discardLayerMutations()
                    continue
                }
                if let pendingPlaybackEvent {
                    frameLedger.consumedMediaPlaybackGenerations[target] =
                        pendingPlaybackEvent.generation
                }
                if let pendingMediaEvent {
                    frameLedger.consumedMediaThumbnailGenerations[target] =
                        pendingMediaEvent.generation
                }
                if let pendingPropertiesEvent {
                    frameLedger.consumedMediaPropertiesGenerations[target] =
                        pendingPropertiesEvent.generation
                }
                if let pendingTimelineEvent {
                    frameLedger.consumedMediaTimelineGenerations[target] =
                        pendingTimelineEvent.generation
                }
                frameLedger.appliedUserProperties.record(
                    effectivePropertyValues, revision: propertyRevision,
                    for: target
                )
                callbackMaterialMutations.append(
                    contentsOf: evaluation.materialFunctionMutations
                )
                callbackAnimationMutations.append(
                    contentsOf: evaluation.animationMutations
                )
                callbackPuppetBoneMutations.append(contentsOf: evaluation.puppetBoneMutations)
                callbackMediaPlaybackCommands.append(contentsOf: evaluation.mediaPlaybackCommands)
                callbackTextureAnimationCommands.append(
                    contentsOf: evaluation.textureAnimationCommands
                )
                callbackParticlePlaybackCommands.append(contentsOf: evaluation.particlePlaybackCommands)
                callbackPuppetAnimationCommands.append(contentsOf: evaluation.puppetAnimationCommands)
                callbackCameraCommands.append(contentsOf: evaluation.cameraCommands)
                callbackPuppetAnimationCallbackRegistrations += evaluation.puppetAnimationCallbackRegistrations
                let effects = SceneScriptOwnerEffects(
                    ownerTarget: target,
                    sourceLayerID: target == .camera(.origin) ? binding.owner.layerID : nil,
                    materialFunctionMutations: callbackMaterialMutations,
                    animationMutations: callbackAnimationMutations,
                    layerMutations: callbackLayerMutations,
                    mediaPlaybackCommands: callbackMediaPlaybackCommands,
                    textureAnimationCommands:
                        callbackTextureAnimationCommands,
                    puppetBoneMutations: callbackPuppetBoneMutations,
                    particlePlaybackCommands: callbackParticlePlaybackCommands,
                    puppetAnimationCommands: callbackPuppetAnimationCommands,
                    puppetAnimationCallbackRegistrations: callbackPuppetAnimationCallbackRegistrations,
                    layerTopologyOwnerIdentity: binding.owner.pendingLayerTopologyIdentity,
                    cameraCommands: callbackCameraCommands
                )
                if !effects.isEmpty { ownerEffects.append(effects) }
                let isLayerTransform: Bool = switch target {
                case .layer(_, .origin), .layer(_, .scale), .layer(_, .angles): true
                default: false
                }
                if !isLayerTransform || (binding.hasCurrentAnimation && evaluation.valueFollowsInput && !initializesValue) { values[target] = value }
                if targetFilter == nil {
                    SceneScriptDynamicLayerRuntime.overlayAuthoredTransforms(callbackLayerMutations,
                        into: &currentInputs,
                        cameraOriginInputLayerID: cameraOriginInputLayerID)
                }
                if binding.hasCurrentAnimation, evaluation.valueFollowsInput, !initializesValue {
                    timelineInputTargets.insert(target)
                }
                materialFunctionMutations.append(
                    contentsOf: callbackMaterialMutations
                )
                animationMutations.append(contentsOf: callbackAnimationMutations)
                layerMutations.append(contentsOf: callbackLayerMutations)
                puppetBoneMutations.append(contentsOf: callbackPuppetBoneMutations)
                puppetAnimationCommands.append(contentsOf: callbackPuppetAnimationCommands)
                mediaPlaybackCommands.append(contentsOf: callbackMediaPlaybackCommands)
                if !callbackMediaPlaybackCommands.isEmpty {
                    videoCommandTargets.insert(target)
                }
                if pendingMediaEvent != nil {
#if DEBUG
                NSLog(
                        "MWX SceneScript VM: target=%@ event=mediaThumbnailChanged generation=%llu hasThumbnail=%@ primary=%.9g,%.9g,%.9g secondary=%.9g,%.9g,%.9g tertiary=%.9g,%.9g,%.9g text=%.9g,%.9g,%.9g highContrast=%.9g,%.9g,%.9g output=%@ mutations=%d route=generic-only fallback=none",
                        String(describing: target),
                        pendingMediaEvent?.generation ?? 0,
                        pendingMediaEvent?.hasThumbnail == true ? "true" : "false",
                        pendingMediaEvent?.primaryColor.x ?? 0,
                        pendingMediaEvent?.primaryColor.y ?? 0,
                        pendingMediaEvent?.primaryColor.z ?? 0,
                        pendingMediaEvent?.secondaryColor.x ?? 0,
                        pendingMediaEvent?.secondaryColor.y ?? 0,
                        pendingMediaEvent?.secondaryColor.z ?? 0,
                        pendingMediaEvent?.tertiaryColor.x ?? 0,
                        pendingMediaEvent?.tertiaryColor.y ?? 0,
                        pendingMediaEvent?.tertiaryColor.z ?? 0,
                        pendingMediaEvent?.textColor.x ?? 0,
                        pendingMediaEvent?.textColor.y ?? 0,
                        pendingMediaEvent?.textColor.z ?? 0,
                        pendingMediaEvent?.highContrastColor.x ?? 0,
                        pendingMediaEvent?.highContrastColor.y ?? 0,
                        pendingMediaEvent?.highContrastColor.z ?? 0,
                        String(describing: value),
                        thumbnailMutationCount
                    )
#endif
                }
                if pendingPlaybackEvent != nil {
#if DEBUG
                NSLog(
                        "MWX SceneScript VM: target=%@ event=mediaPlaybackChanged generation=%llu state=%d mutations=%d route=generic-only",
                        String(describing: target),
                        pendingPlaybackEvent?.generation ?? 0,
                        pendingPlaybackEvent?.state ?? -1,
                        playbackMutationCount
                    )
#endif
                }
                if let pendingPropertiesEvent {
#if DEBUG
                    SceneScriptMediaRuntimeDiagnostics.logProperties(
                        target: target,
                        event: pendingPropertiesEvent,
                        layerMutationCount: propertiesLayerMutationCount
                    )
#endif
                }
                if let pendingTimelineEvent {
#if DEBUG
                    SceneScriptMediaRuntimeDiagnostics.logTimeline(
                        target: target, event: pendingTimelineEvent
                    )
#endif
                }
#if DEBUG
                if reportedTargets.insert(target).inserted {
                NSLog(
                        "MWX SceneScript VM: target=%@ callback=completed type=%@ input=%@ output=%@ audio=%@ audioGeneration=%llu route=generic-only",
                        String(describing: target),
                        binding.definition.valueType.rawValue,
                        String(describing: input),
                        String(describing: value),
                        binding.owner.hasAudioRegistration ? "true" : "false",
                        audioSpectrum.generation
                    )
                }
#endif
#if DEBUG
                if binding.owner.hasAudioRegistration,
                   audioSpectrum.generation > 0, !audioSpectrum.isSilent,
                   reportedAudioValueTargets.insert(target).inserted {
                   NSLog(
                        "MWX SceneScript VM: target=%@ callback=audioValuePublished type=%@ generation=%llu input=%@ output=%@ route=generic-only",
                        String(describing: target),
                        binding.definition.valueType.rawValue,
                        audioSpectrum.generation,
                        String(describing: input),
                        String(describing: value)
                    )
                }
#endif
            case let .failure(failure):
                failures[target] = failure
                if failure.permanentlyDisablesOwner {
                    disabledTargets.insert(target)
                }
                binding.owner.discardLayerMutations()
            }
        }
        for binding in bindings where failures[binding.definition.target] != nil {
            binding.owner.discardStorage()
            binding.owner.discardLayerMutations()
        }
        return .init(
            values: values,
            failures: failures,
            materialFunctionMutations: materialFunctionMutations,
            animationMutations: animationMutations,
            layerMutations: layerMutations,
            mediaPlaybackCommands: mediaPlaybackCommands,
            videoCommandTargets: videoCommandTargets,
            ownerEffects: ownerEffects,
            puppetBoneMutations: puppetBoneMutations,
            puppetAnimationCommands: puppetAnimationCommands,
            timelineInputTargets: timelineInputTargets
        )
    }
    func userPropertiesJSON(
        effectiveValues: [String: SceneUserPropertyValue],
        revision: UInt64
    ) -> String {
        if let cached = cachedUserPropertiesJSON,
           cachedUserPropertiesJSONRevision == revision {
            return cached
        }
        let encoded = SceneScriptPropertyInputCodec.userPropertiesJSON(
            values: effectiveValues,
            kinds: userPropertyKinds
        )
        cachedUserPropertiesJSON = encoded
        cachedUserPropertiesJSONRevision = revision
        return encoded
    }

    /// Retirement is permanent and follows the accepted topology commit.
    func retire(
        layerIDs: Set<Int>,
        frame: SceneScriptFrameInput,
        effectivePropertyValues: [String: SceneUserPropertyValue] = [:],
        userPropertiesJSON: String
    ) -> [SceneScriptOwnerTeardownOutcome] {
        guard bindings.contains(where: {
            guard let layerID = $0.owner.layerID else { return false }
            return layerIDs.contains(layerID) && !retiredTargets.contains($0.definition.target)
        }) else { return [] }
        return SceneScriptOwnerLifecycleBridge.retire(
            owners: bindings.map(\.owner), layerIDs: layerIDs, frame: frame,
            propertiesByTarget: Dictionary(uniqueKeysWithValues: bindings.map {
                ($0.definition.target, $0.properties)
            }), effectivePropertyValues: effectivePropertyValues,
            userPropertiesJSON: userPropertiesJSON,
            disabledTargets: &disabledTargets, retiredTargets: &retiredTargets
        )
    }

    func timerFrameStateSnapshot() -> SceneScriptProgramTimerFrameState { .init(snapshots: bindings.map { $0.owner.timerFrameSnapshot() }) }
    func restoreTimerFrameState(_ state: SceneScriptProgramTimerFrameState) { zip(bindings, state.snapshots).forEach { if !retiredTargets.contains($0.0.definition.target) { $0.0.owner.restoreTimerFrame($0.1) } } }
    func discardTimerFrameState(_ state: SceneScriptProgramTimerFrameState) { zip(bindings, state.snapshots).forEach { $0.0.owner.discardTimerFrame($0.1) } }

    func finalizeLayerMutations(
        committing: Bool,
        rejectedOwnerTargets: Set<SceneDynamicTarget> = []
    ) {
        bindings.forEach { binding in
            let target = binding.definition.target
            let rejected = rejectedOwnerTargets.contains(target)
            if committing && !rejected && !disabledTargets.contains(target) {
                binding.owner.commitLayerMutations()
            } else {
                binding.owner.discardLayerMutations()
            }
        }
    }

}

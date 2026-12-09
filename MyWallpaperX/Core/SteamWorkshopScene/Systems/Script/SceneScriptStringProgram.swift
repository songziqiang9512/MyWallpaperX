import Foundation

nonisolated struct SceneScriptStringFrameResult: Equatable, Sendable {
    let values: [SceneDynamicTarget: SceneDynamicValue]
    let failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure]
    let materialFunctionMutations: [SceneScriptMaterialFunctionMutation]
    let animationMutations: [SceneTimelinePlaybackMutation]
    let layerMutations: [SceneScriptLayerMutation]
    let ownerEffects: [SceneScriptOwnerEffects]

    init(
        values: [SceneDynamicTarget: SceneDynamicValue],
        failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure],
        materialFunctionMutations: [SceneScriptMaterialFunctionMutation],
        animationMutations: [SceneTimelinePlaybackMutation],
        layerMutations: [SceneScriptLayerMutation],
        ownerEffects: [SceneScriptOwnerEffects] = []
    ) {
        self.values = values
        self.failures = failures
        self.materialFunctionMutations = materialFunctionMutations
        self.animationMutations = animationMutations
        self.layerMutations = layerMutations
        self.ownerEffects = ownerEffects
    }
}

nonisolated struct SceneScriptStringProgramConstruction: @unchecked Sendable {
    let program: SceneScriptStringProgram
    let requestedTargets: Set<SceneDynamicTarget>
    let instantiatedTargets: Set<SceneDynamicTarget>
    let failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure]
    // Property preflight failures do not poison the QuickJS domain.
    var requiresDomainReconstruction: Bool = false

    var deferredTargets: Set<SceneDynamicTarget> {
        requestedTargets.subtracting(instantiatedTargets).subtracting(failures.keys)
    }
}

/// Generic string-valued SceneScript owners. The authored text wrapper owns
/// both value-returning updates and event-only mutations of the same layer;
/// output still publishes through the shared typed snapshot and compositor.
nonisolated final class SceneScriptStringProgram: SceneScriptValueOwnerProgramRetirement, @unchecked Sendable {
    var definitions: [SceneDynamicTargetDefinition]
    var bindings: [SceneScriptValueOwner]
    var inputTargets: Set<SceneDynamicTarget>
    let inputValueTypes: Set<SceneDynamicValueType>
    var bindingIndicesByTarget: [SceneDynamicTarget: Int]
    let generation: UInt64
    private let authoredOrdinals: [SceneDynamicTarget: Int]
    var propertyInputsByTarget:
        [SceneDynamicTarget: [String: SceneScriptPropertyInput]]
    var livePropertyInputTargetsByTarget:
        [SceneDynamicTarget: Set<SceneDynamicTarget>]
    private let userPropertyKinds: [String: SceneUserPropertyKind]
    var liveUserPropertyConsumerTargetsByKey:
        [String: Set<SceneDynamicTarget>]
    var livePropertyInputTargets: Set<SceneDynamicTarget>
    var disabledTargets: Set<SceneDynamicTarget> = [] {
        didSet { if disabledTargets != oldValue { bindings.first?.noteSystemInputConsumersChanged() } }
    }
    var retiredTargets: Set<SceneDynamicTarget> = []
#if DEBUG
    private var reportedTargets: Set<SceneDynamicTarget> = []
#endif
    let frameLedger = SceneScriptProgramFrameLedger()
    var scriptPropertiesJSONCache = SceneScriptPropertyInputJSONCache()

    // Derived projections of the domain's prepared catalog. C remains the
    // wrapper/bytecode authority; Swift retains typed inputs and owner policy.
    var preparedTextTemplates: [UInt64: SceneScriptPreparedTextTemplate] = [:]
    var preparedTextTemplateDomain: SceneScriptQuickJSDomain?
    var preparedTextTemplateInputRevision: UInt64?

    var hasAudioConsumers: Bool {
        bindings.contains { !disabledTargets.contains($0.target) && $0.hasAudioRegistration }
    }

    var activeLivePropertyInputTargets: Set<SceneDynamicTarget> {
        bindings.reduce(into: Set<SceneDynamicTarget>()) { result, owner in
            if !disabledTargets.contains(owner.target) || owner.canRetryUserPropertyCallback {
                result.formUnion(livePropertyInputTargetsByTarget[owner.target] ?? [])
            }
        }
    }

    static func compile(
        domain: SceneScriptQuickJSDomain?,
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        timelineTargets: Set<SceneDynamicTarget> = [],
        excludedTargets: Set<SceneDynamicTarget> = [],
        userPropertyDefinitions: [SceneUserPropertyDefinition] = [],
        generation: UInt64,
        budget: SceneScriptScalarBudget = .default
    ) -> SceneScriptStringProgram {
        guard let domain else {
            return SceneScriptStringProgram(
                bindings: [], authoredValues: [:], propertyInputsByTarget: [:],
                livePropertyInputTargetsByTarget: [:], livePropertyInputTargets: [],
                userPropertyDefinitions: userPropertyDefinitions,
                generation: generation
            )
        }
        return compileCandidate(
            domain: domain,
            descriptor: descriptor,
            scriptBindings: scriptBindings,
            timelineTargets: timelineTargets,
            excludedTargets: excludedTargets,
            rejectedTargets: [],
            userPropertyDefinitions: userPropertyDefinitions,
            generation: generation,
            budget: budget
        ).program
    }

    static func compileCandidate(
        domain: SceneScriptQuickJSDomain,
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        timelineTargets: Set<SceneDynamicTarget> = [],
        excludedTargets: Set<SceneDynamicTarget> = [],
        rejectedTargets: Set<SceneDynamicTarget>,
        userPropertyDefinitions: [SceneUserPropertyDefinition] = [],
        generation: UInt64,
        budget: SceneScriptScalarBudget = .default,
        constructionWork: SceneScriptConstructionWorkBudget? = nil
    ) -> SceneScriptStringProgramConstruction {
        let candidates = scriptBindings.enumerated().compactMap {
            authoredOrdinal, binding -> (
            Int, SceneScriptBindingIR, SceneDynamicTarget, String, [String?],
            [String: SceneScriptPropertyInput]
        )? in
            guard let projection = projection(binding, descriptor: descriptor),
                  !excludedTargets.contains(projection.target) else { return nil }
            return (
                authoredOrdinal, binding, projection.target,
                projection.authored, projection.effects, projection.properties
            )
        }
        let counts = Dictionary(grouping: candidates, by: { $0.2 }).mapValues(\.count)
        let requestedTargets = Set(candidates.compactMap { candidate in
            counts[candidate.2] == 1 ? candidate.2 : nil
        }).subtracting(rejectedTargets)
        var owners: [SceneScriptValueOwner] = []
        var propertyInputsByTarget:
            [SceneDynamicTarget: [String: SceneScriptPropertyInput]] = [:]
        var livePropertyInputTargetsByTarget:
            [SceneDynamicTarget: Set<SceneDynamicTarget>] = [:]
        var livePropertyInputTargets: Set<SceneDynamicTarget> = []
        var failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure] = [:]
        var requiresDomainReconstruction = false
        for candidate in candidates {
            let (_, binding, target, _, effects, properties) = candidate
            guard requestedTargets.contains(target) else { continue }
            guard !binding.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                failures[target] = .invalidSource
                continue
            }
            do {
                guard SceneScriptPropertyInputCodec.scriptPropertiesJSON(
                    properties, effectiveValues: [:]
                ) != nil else {
                    failures[target] = .invalidArgument(
                        "SceneScript properties unavailable"
                    )
                    continue
                }
                owners.append(try SceneScriptValueOwner(
                    domain: domain,
                    source: binding.source,
                    target: target,
                    valueType: .string,
                    effectNames: effects,
                    hasCurrentAnimation: timelineTargets.contains(target),
                    generation: generation,
                    budget: budget,
                    constructionWork: constructionWork
                ))
                propertyInputsByTarget[target] = properties
                let inputTargets = SceneScriptPropertyInputCodec.liveConsumerTargets(
                    binding: binding,
                    inputs: properties
                )
                livePropertyInputTargetsByTarget[target] = inputTargets
                livePropertyInputTargets.formUnion(inputTargets)
            } catch let failure as SceneScriptScalarRuntimeFailure {
                failures[target] = failure
                requiresDomainReconstruction = true
                break
            } catch {
                failures[target] = .invalidArgument(String(describing: error))
                requiresDomainReconstruction = true
                break
            }
        }
        let authoredValues = candidates.reduce(
            into: [SceneDynamicTarget: String]()
        ) { values, candidate in
            if values[candidate.2] == nil { values[candidate.2] = candidate.3 }
        }
        let authoredOrdinals = candidates.reduce(
            into: [SceneDynamicTarget: Int]()
        ) { values, candidate in
            if requestedTargets.contains(candidate.2) {
                values[candidate.2] = candidate.0
            }
        }
        let program = SceneScriptStringProgram(
            bindings: owners,
            authoredValues: authoredValues,
            authoredOrdinals: authoredOrdinals,
            propertyInputsByTarget: propertyInputsByTarget,
            livePropertyInputTargetsByTarget: livePropertyInputTargetsByTarget,
            livePropertyInputTargets: livePropertyInputTargets,
            userPropertyDefinitions: userPropertyDefinitions,
            generation: generation
        )
        return .init(
            program: program,
            requestedTargets: requestedTargets,
            instantiatedTargets: Set(program.definitions.map(\.target)),
            failures: failures,
            requiresDomainReconstruction: requiresDomainReconstruction
        )
    }

    static func projectedTargets(
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        excludedTargets: Set<SceneDynamicTarget> = []
    ) -> Set<SceneDynamicTarget> {
        Set(projectedDefinitions(
            descriptor: descriptor,
            scriptBindings: scriptBindings,
            excludedTargets: excludedTargets
        ).map(\.target))
    }

    static func projectedDefinitions(
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        excludedTargets: Set<SceneDynamicTarget> = []
    ) -> [SceneDynamicTargetDefinition] {
        let candidates = scriptBindings.compactMap {
            projection($0, descriptor: descriptor)
        }.filter { !excludedTargets.contains($0.target) }
        let counts = Dictionary(grouping: candidates, by: \.target)
            .mapValues(\.count)
        return candidates.compactMap { candidate in
            guard counts[candidate.target] == 1 else { return nil }
            return .init(
                target: candidate.target,
                valueType: .string,
                authoredValue: .string(candidate.authored)
            )
        }
    }

    static func projectedOwnerSources(
        descriptor: SceneRenderDescriptor,
        scriptBindings: [SceneScriptBindingIR],
        excludedTargets: Set<SceneDynamicTarget> = []
    ) -> [String] {
        let candidates = scriptBindings.compactMap { binding ->
            (source: String, target: SceneDynamicTarget)? in
            guard let projection = projection(binding, descriptor: descriptor),
                  !excludedTargets.contains(projection.target) else { return nil }
            return (binding.source, projection.target)
        }
        let counts = Dictionary(grouping: candidates, by: \.target)
            .mapValues(\.count)
        return candidates.compactMap { candidate in
            counts[candidate.target] == 1 ? candidate.source : nil
        }
    }

    private init(
        bindings: [SceneScriptValueOwner],
        authoredValues: [SceneDynamicTarget: String],
        authoredOrdinals: [SceneDynamicTarget: Int] = [:],
        propertyInputsByTarget:
            [SceneDynamicTarget: [String: SceneScriptPropertyInput]],
        livePropertyInputTargetsByTarget:
            [SceneDynamicTarget: Set<SceneDynamicTarget>] = [:],
        livePropertyInputTargets: Set<SceneDynamicTarget> = [],
        userPropertyDefinitions: [SceneUserPropertyDefinition] = [],
        generation: UInt64
    ) {
        self.bindings = bindings
        inputTargets = Set(bindings.map(\.target))
        inputValueTypes = [.string]
        bindingIndicesByTarget = Dictionary(uniqueKeysWithValues: bindings.enumerated().map {
            ($0.element.target, $0.offset)
        })
        self.authoredOrdinals = authoredOrdinals
        let propertyKinds = Dictionary(
            uniqueKeysWithValues: userPropertyDefinitions.map { ($0.key, $0.kind) }
        )
        self.propertyInputsByTarget = propertyInputsByTarget.mapValues {
            SceneScriptPropertyInputCodec.preparing($0, kinds: propertyKinds)
        }
        userPropertyKinds = propertyKinds
        let eventOwnerTargets = Set(
            bindings.compactMap { $0.handlesUserProperties ? $0.target : nil }
        )
        liveUserPropertyConsumerTargetsByKey = Dictionary(
            uniqueKeysWithValues: userPropertyDefinitions.map {
                ($0.key, eventOwnerTargets)
            }
        )
        var mergedTargetsByOwner = livePropertyInputTargetsByTarget
        for target in eventOwnerTargets {
            mergedTargetsByOwner[target, default: []].insert(target)
        }
        self.livePropertyInputTargetsByTarget = mergedTargetsByOwner
        self.livePropertyInputTargets = livePropertyInputTargets
            .union(eventOwnerTargets)
        self.generation = generation
        definitions = bindings.compactMap { owner in
            authoredValues[owner.target].map {
                .init(target: owner.target, valueType: .string, authoredValue: .string($0))
            }
        }
    }

    var cursorOwnerRegistrations: [SceneScriptCursorOwnerRegistration] {
        zip(bindings, definitions).compactMap { owner, definition in
            guard !disabledTargets.contains(owner.target), !owner.exportedCursorEvents.isEmpty,
                  let layerID = SceneScriptLayerMutationBridge.layerID(for: owner.target) else { return nil }
            return .init(
                layerID: layerID, authoredOrdinal: authoredOrdinals[owner.target, default: 0],
                target: owner.target, seedValue: definition.authoredValue, owner: owner,
                scriptProperties: propertyInputsByTarget[owner.target] ?? [:]
            )
        }
    }

    var initializationOwners: [(registration: SceneScriptMediaOwnerRegistration,
        owner: SceneScriptValueOwner, properties: [String: SceneScriptPropertyInput])] {
        bindings.compactMap { owner in
            guard !disabledTargets.contains(owner.target), owner.needsInitialization,
                  let ordinal = authoredOrdinals[owner.target] else { return nil }
            return (.init(authoredOrdinal: ordinal, target: owner.target, family: .string),
                owner, propertyInputsByTarget[owner.target] ?? [:])
        }
    }

    func disableFailedInitialization(_ target: SceneDynamicTarget) {
        disabledTargets.insert(target)
    }

    var mediaOwnerRegistrations: [SceneScriptMediaOwnerRegistration] {
        bindings.compactMap { binding in
            guard !disabledTargets.contains(binding.target), binding.handlesMediaPlayback
                    || binding.handlesMediaProperties
                    || binding.handlesMediaThumbnail
                    || binding.handlesMediaTimeline,
                  let authoredOrdinal = authoredOrdinals[binding.target] else {
                return nil
            }
            return .init(
                authoredOrdinal: authoredOrdinal,
                target: binding.target,
                family: .string
            )
        }
    }

    func evaluate(
        inputs: [SceneDynamicTarget: SceneDynamicValue],
        effectivePropertyValues: [String: SceneUserPropertyValue] = [:],
        propertyRevision: UInt64? = nil,
        targetFilter: SceneDynamicTarget? = nil,
        excludedTargets: Set<SceneDynamicTarget> = [],
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String = "{}",
        preparedCurrentJSON: String? = nil,
        mediaThumbnailEvent: SceneScriptMediaThumbnailEventInput? = nil,
        mediaPlaybackEvent: SceneScriptMediaPlaybackEventInput? = nil,
        mediaPropertiesEvent: SceneScriptMediaPropertiesEventInput? = nil,
        mediaTimelineEvent: SceneScriptMediaTimelineEventInput? = nil,
        observedMediaEvents: SceneScriptObservedMediaFrameEvents? = nil,
        audioSpectrum: SceneAudioSpectrumSnapshot = .silent,
        interruptBudget: UInt64? = nil
    ) -> SceneScriptStringFrameResult {
        let observedThumbnail = observedMediaEvents?.thumbnail ?? frameLedger.observedMediaThumbnailEvent.observe(mediaThumbnailEvent); let observedPlayback = observedMediaEvents?.playback ?? frameLedger.observedMediaPlaybackEvent.observe(mediaPlaybackEvent); let observedProperties = observedMediaEvents?.properties ?? frameLedger.observedMediaPropertiesEvent.observe(mediaPropertiesEvent); let observedTimeline = observedMediaEvents?.timeline ?? frameLedger.observedMediaTimelineEvent.observe(mediaTimelineEvent)
        var values: [SceneDynamicTarget: SceneDynamicValue] = [:]
        var failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure] = [:]
        var materialFunctions: [SceneScriptMaterialFunctionMutation] = []
        var animations: [SceneTimelinePlaybackMutation] = []
        var layerMutations: [SceneScriptLayerMutation] = []
        var ownerEffects: [SceneScriptOwnerEffects] = []
        let selectedBindings: ArraySlice<SceneScriptValueOwner>
        if let targetFilter, let index = bindingIndicesByTarget[targetFilter] {
            selectedBindings = bindings[index...index]
        } else if targetFilter != nil {
            selectedBindings = bindings[0..<0]
        } else {
            selectedBindings = bindings[...]
        }
        for binding in selectedBindings {
            if excludedTargets.contains(binding.target) { continue }
            let retryingUserProperties = disabledTargets.contains(binding.target)
            if retryingUserProperties {
                guard binding.canRetryUserPropertyCallback(at: propertyRevision) else { continue }
            }
            guard let input = inputs[binding.target],
                  case let .string(inputString) = input else { continue }
            guard let propertyInputs = propertyInputsByTarget[binding.target],
                  let propertiesJSON = scriptPropertiesJSONCache.value(
                      for: binding.target,
                      inputs: propertyInputs,
                      effectiveValues: effectivePropertyValues,
                      revision: propertyRevision
                  ) else {
                failures[binding.target] = .invalidArgument(
                    "SceneScript properties unavailable"
                )
                continue
            }
            let changedUserPropertiesJSON = binding.handlesUserProperties
                ? frameLedger.appliedUserProperties.changedJSON(
                    for: binding.target, current: effectivePropertyValues,
                    kinds: userPropertyKinds, revision: propertyRevision,
                    preparedCurrentJSON: preparedCurrentJSON,
                    previousAttempt: binding.retryUserPropertyValues,
                    pendingKeys: binding.pendingUserPropertyRecoveryKeys
                ) : nil
            if retryingUserProperties {
                guard changedUserPropertiesJSON != nil,
                      binding.retryUserPropertyCallback(propertyRevision: propertyRevision) else { continue }
                disabledTargets.remove(binding.target)
            }
            var current = inputString
            let playback = observedPlayback.flatMap { event in
                binding.handlesMediaPlayback && event.generation
                    > frameLedger.consumedMediaPlaybackGenerations[binding.target, default: 0]
                    ? event : nil
            }
            let properties = observedProperties.flatMap { event in
                binding.handlesMediaProperties && event.generation
                    > frameLedger.consumedMediaPropertiesGenerations[binding.target, default: 0]
                    ? event : nil
            }
            let thumbnail = observedThumbnail.flatMap { event in
                binding.handlesMediaThumbnail && event.generation
                    > frameLedger.consumedMediaThumbnailGenerations[binding.target, default: 0]
                    ? event : nil
            }
            let timeline = observedTimeline.flatMap { event in
                binding.handlesMediaTimeline && event.generation
                    > frameLedger.consumedMediaTimelineGenerations[binding.target, default: 0]
                    ? event : nil
            }
            let hasPendingCallback = changedUserPropertiesJSON != nil
                || playback != nil || properties != nil || thumbnail != nil
                || timeline != nil
            guard hasPendingCallback || binding.requiresFrameEvaluation(for: frame) else {
                continue
            }
            if binding.hasAudioRegistration {
                switch binding.refreshAudio(audioSpectrum) {
                case .success: break
                case let .failure(failure):
                    failures[binding.target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(binding.target)
                    }
                    binding.discardLayerMutations()
                    continue
                }
            }
            var effects = SceneScriptOwnerEffects(
                ownerTarget: binding.target, materialFunctionMutations: [],
                animationMutations: [], layerMutations: [], mediaPlaybackCommands: []
            )
            if changedUserPropertiesJSON != nil || playback != nil
                || properties != nil || thumbnail != nil
                || timeline != nil {
                switch binding.initializeIfNeeded(
                    input: .string(current),
                    frame: frame,
                    scriptPropertiesJSON: propertiesJSON,
                    userPropertiesJSON: userPropertiesJSON,
                    expectedGeneration: generation,
                    interruptBudget: interruptBudget
                ) {
                case let .success(initialization):
                    if let initialization {
                        guard case let .string(initialized) = initialization.value else {
                            // Data-shaped bad-return: fail the frame and let a
                            // later frame retry, consistent with the retry
                            // contract.
                            failures[binding.target] = .badReturn(
                                "string initialization returned a non-string value"
                            )
                            binding.discardLayerMutations()
                            continue
                        }
                        current = initialized
                        effects.append(initialization)
                    }
                case let .failure(failure):
                    failures[binding.target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(binding.target)
                    }
                    binding.discardLayerMutations()
                    continue
                }
            }
            if let changedUserPropertiesJSON, !dispatch(
                binding.dispatchUserProperties(
                    changedPropertiesJSON: changedUserPropertiesJSON,
                    scriptPropertiesJSON: propertiesJSON,
                    frame: frame,
                    userPropertiesJSON: userPropertiesJSON,
                    interruptBudget: interruptBudget,
                    propertyRevision: propertyRevision,
                    effectivePropertyValues: effectivePropertyValues
                ),
                binding: binding,
                effects: &effects,
                failures: &failures
            ) {
                continue
            }
            if let playback, !dispatch(
                binding.dispatchMediaPlayback(
                    playback, frame: frame, userPropertiesJSON: userPropertiesJSON,
                    interruptBudget: interruptBudget
                ),
                binding: binding,
                effects: &effects,
                failures: &failures
            ) {
                continue
            }
            if let properties, !dispatch(
                binding.dispatchMediaProperties(
                    properties, frame: frame, userPropertiesJSON: userPropertiesJSON,
                    interruptBudget: interruptBudget
                ),
                binding: binding,
                effects: &effects,
                failures: &failures
            ) {
                continue
            }
            if let thumbnail, !dispatch(
                binding.dispatchMediaThumbnail(
                    thumbnail, frame: frame,
                    userPropertiesJSON: userPropertiesJSON,
                    interruptBudget: interruptBudget
                ),
                binding: binding,
                effects: &effects,
                failures: &failures
            ) {
                continue
            }
            if let timeline, !dispatch(
                binding.dispatchMediaTimeline(
                    timeline, frame: frame, userPropertiesJSON: userPropertiesJSON,
                    interruptBudget: interruptBudget
                ),
                binding: binding,
                effects: &effects,
                failures: &failures
            ) {
                continue
            }
            switch binding.evaluate(
                input: .string(current),
                frame: frame,
                scriptPropertiesJSON: propertiesJSON,
                userPropertiesJSON: userPropertiesJSON,
                expectedGeneration: generation,
                interruptBudget: interruptBudget
            ) {
            case let .success(evaluation):
                if case let .failure(failure) = binding.commitStorage() {
                    failures[binding.target] = failure
                    if failure.permanentlyDisablesOwner {
                        disabledTargets.insert(binding.target)
                    }
                    binding.discardLayerMutations()
                    continue
                }
                if let playback {
                    frameLedger.consumedMediaPlaybackGenerations[binding.target] =
                        playback.generation
                }
                if let properties {
                    frameLedger.consumedMediaPropertiesGenerations[binding.target] =
                        properties.generation
                }
                if let timeline {
                    frameLedger.consumedMediaTimelineGenerations[binding.target] =
                        timeline.generation
                }
                if let thumbnail {
                    frameLedger.consumedMediaThumbnailGenerations[binding.target] =
                        thumbnail.generation
                }
                if changedUserPropertiesJSON != nil {
                    frameLedger.appliedUserProperties.record(
                        effectivePropertyValues, revision: propertyRevision,
                        for: binding.target
                    )
                }
                effects.append(evaluation)
                effects.layerMutations = SceneScriptLayerMutation.coalescing(effects.layerMutations)
                if !effects.isEmpty { ownerEffects.append(effects) }
                values[binding.target] = evaluation.value
                materialFunctions.append(contentsOf: effects.materialFunctionMutations)
                animations.append(contentsOf: effects.animationMutations)
                layerMutations.append(contentsOf: effects.layerMutations)
                if let properties,
                   case let .string(output) = evaluation.value {
#if DEBUG
                    NSLog(
                        "MWX SceneScript VM: target=%@ event=mediaPropertiesChanged generation=%llu titleUTF8Bytes=%d artistUTF8Bytes=%d subTitleUTF8Bytes=%d albumTitleUTF8Bytes=%d albumArtistUTF8Bytes=%d genresUTF8Bytes=%d contentTypeUTF8Bytes=%d outputUTF8Bytes=%d route=generic-only",
                        String(describing: binding.target), properties.generation,
                        properties.title.utf8.count, properties.artist.utf8.count,
                        properties.subTitle.utf8.count,
                        properties.albumTitle.utf8.count,
                        properties.albumArtist.utf8.count,
                        properties.genres.utf8.count,
                        properties.contentType.utf8.count,
                        output.utf8.count
                    )
#endif
                }
                if let timeline {
#if DEBUG
                    SceneScriptMediaRuntimeDiagnostics.logTimeline(
                        target: binding.target, event: timeline
                    )
#endif
                }
#if DEBUG
                if reportedTargets.insert(binding.target).inserted,
                   case let .string(output) = evaluation.value {
                    NSLog(
                        "MWX SceneScript VM: target=%@ callback=completed inputUTF8Bytes=%d outputUTF8Bytes=%d route=generic-only",
                        String(describing: binding.target), current.utf8.count,
                        output.utf8.count
                    )
                }
#endif
            case let .failure(failure):
                failures[binding.target] = failure
                if failure.permanentlyDisablesOwner {
                    disabledTargets.insert(binding.target)
                }
                binding.discardLayerMutations()
            }
        }
        for binding in bindings where failures[binding.target] != nil {
            binding.discardStorage()
            binding.discardLayerMutations()
        }
        return .init(
            values: values,
            failures: failures,
            materialFunctionMutations: materialFunctions,
            animationMutations: animations,
            layerMutations: layerMutations,
            ownerEffects: ownerEffects
        )
    }


    func invalidate() { bindings.forEach { $0.invalidate() } }

    func observeMediaEvents(_ events: SceneScriptMediaFrameEvents) -> SceneScriptObservedMediaFrameEvents { frameLedger.observeMediaEvents(events) }
    func frameStateSnapshot() -> SceneScriptProgramFrameState { frameLedger.snapshot() }
    func restoreFrameState(
        _ state: SceneScriptProgramFrameState,
        rejectedOwnerTargets: Set<SceneDynamicTarget>? = nil
    ) {
        frameLedger.restore(state, rejectedOwnerTargets: rejectedOwnerTargets)
        frameLedger.retain(targets: Set(bindings.map(\.target)))
    }

    func timerFrameStateSnapshot() -> SceneScriptProgramTimerFrameState {
        .init(snapshots: bindings.map { $0.timerFrameSnapshot() }, capturedValueOwners: bindings)
    }

    func restoreTimerFrameState(_ state: SceneScriptProgramTimerFrameState) {
        for (owner, snapshot) in zip(state.capturedValueOwners ?? bindings, state.snapshots) {
            guard !retiredTargets.contains(owner.target),
                  let index = bindingIndicesByTarget[owner.target],
                  bindings[index] === owner else { continue }
            owner.restoreTimerFrame(snapshot)
        }
    }

    func discardTimerFrameState(_ state: SceneScriptProgramTimerFrameState) {
        zip(state.capturedValueOwners ?? bindings, state.snapshots).forEach {
            $0.0.discardTimerFrame($0.1)
        }
    }

    /// Reuse the shared teardown and retry authority. Only quiescent dynamic
    /// owners leave the launch program; captured timer frames pin their native
    /// lifetime until those exact snapshots have been discarded.
    func retire(
        layerIDs: Set<Int>, frame: SceneScriptFrameInput,
        effectivePropertyValues: [String: SceneUserPropertyValue] = [:],
        userPropertiesJSON: String
    ) -> [SceneScriptOwnerTeardownOutcome] {
        let outcomes = SceneScriptOwnerLifecycleBridge.retire(
            owners: bindings, layerIDs: layerIDs, frame: frame,
            propertiesByTarget: propertyInputsByTarget,
            effectivePropertyValues: effectivePropertyValues,
            userPropertiesJSON: userPropertiesJSON,
            disabledTargets: &disabledTargets, retiredTargets: &retiredTargets
        )
        let removed = Set(bindings.compactMap { owner in
            guard let layerID = owner.layerID else { return nil as SceneDynamicTarget? }
            return layerID < 0 && retiredTargets.contains(owner.target) ? owner.target : nil
        })
        guard !removed.isEmpty else { return outcomes }
        bindings.removeAll { removed.contains($0.target) }
        definitions.removeAll { removed.contains($0.target) }
        bindingIndicesByTarget = Dictionary(uniqueKeysWithValues: bindings.enumerated().map {
            ($0.element.target, $0.offset)
        })
        inputTargets.subtract(removed)
        for target in removed {
            propertyInputsByTarget.removeValue(forKey: target)
            livePropertyInputTargetsByTarget.removeValue(forKey: target)
        }
        for key in liveUserPropertyConsumerTargetsByKey.keys {
            liveUserPropertyConsumerTargetsByKey[key]?.subtract(removed)
        }
        livePropertyInputTargets = livePropertyInputTargetsByTarget.values.reduce(into: []) {
            $0.formUnion($1)
        }
        disabledTargets.subtract(removed)
        retiredTargets.subtract(removed)
#if DEBUG
        reportedTargets.subtract(removed)
#endif
        scriptPropertiesJSONCache.remove(targets: removed)
        frameLedger.remove(targets: removed)
        return outcomes
    }

    func finalizeLayerMutations(
        committing: Bool,
        rejectedOwnerTargets: Set<SceneDynamicTarget> = []
    ) {
        bindings.forEach { binding in
            let rejected = rejectedOwnerTargets.contains(binding.target)
            if committing && !rejected && !disabledTargets.contains(binding.target) {
                binding.commitLayerMutations()
            } else {
                binding.discardLayerMutations()
            }
        }
    }

    func teardown(
        frame: SceneScriptFrameInput,
        effectivePropertyValues: [String: SceneUserPropertyValue] = [:],
        userPropertiesJSON: String
    ) -> [SceneScriptOwnerTeardownOutcome] {
        bindings.map { binding in
            let propertiesJSON = propertyInputsByTarget[binding.target].flatMap {
                SceneScriptPropertyInputCodec.scriptPropertiesJSON(
                    $0,
                    effectiveValues: effectivePropertyValues
                )
            }
            return binding.teardown(
                frame: frame,
                scriptPropertiesJSON: propertiesJSON
                    ?? SceneScriptPropertyInputCodec.scriptPropertiesJSON(
                        propertyInputsByTarget[binding.target] ?? [:], effectiveValues: [:]
                    ) ?? "",
                userPropertiesJSON: userPropertiesJSON
            )
        }
    }

    private func dispatch(
        _ result: Result<SceneScriptMediaEventMutations, SceneScriptScalarRuntimeFailure>,
        binding: SceneScriptValueOwner,
        effects: inout SceneScriptOwnerEffects,
        failures: inout [SceneDynamicTarget: SceneScriptScalarRuntimeFailure]
    ) -> Bool {
        switch result {
        case let .success(mutations):
            effects.append(mutations)
            return true
        case let .failure(failure):
            failures[binding.target] = failure
            if failure.permanentlyDisablesOwner {
                disabledTargets.insert(binding.target)
            }
            binding.discardLayerMutations()
            return false
        }
    }

    private static func projection(
        _ binding: SceneScriptBindingIR,
        descriptor: SceneRenderDescriptor
    ) -> (
        target: SceneDynamicTarget,
        authored: String,
        effects: [String?],
        properties: [String: SceneScriptPropertyInput]
    )? {
        guard binding.owner.kind == .object,
              binding.valueType == .string,
              let objectIndex = binding.owner.objectIndex,
              let layerID = binding.owner.objectID,
              descriptor.layers.indices.contains(objectIndex) else { return nil }
        let layer = descriptor.layers[objectIndex]
        guard layer.id == layerID,
              layer.layerIndex == objectIndex,
              layer.contentKind == "text",
              binding.targetKey == "text",
              binding.targetPath == [
                  .key("objects"), .index(objectIndex), .key("text"),
              ],
              SceneScriptDynamicProviderHostContract.supports(
                  keys: binding.wrapperKeys ?? [],
                  host: .objectText
              ),
              case let .string(authored)? = binding.authoredValue,
              layer.text == authored,
              let properties = SceneScriptPropertyInputCodec.inputs(
                  binding.properties
              ) else { return nil }
        return (
            .text(layerID: layerID, field: .content),
            authored,
            layer.effects.map(\.name),
            properties
        )
    }
}

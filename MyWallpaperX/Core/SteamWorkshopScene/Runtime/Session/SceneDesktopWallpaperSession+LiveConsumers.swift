import Foundation

extension SceneDesktopWallpaperSession {
    func preparedCallbackPropertyKeys(
        definitions: [SceneUserPropertyDefinition]
    ) -> Set<String> {
        guard let context = launchContext, !surfaces.isEmpty,
              Set(surfaces.keys) == preparedSurfaceIDs,
              context.sceneScriptScalarProgram.generation == context.propertyVectorScriptProgram.generation,
              context.sceneScriptStringProgram.generation == context.propertyVectorScriptProgram.generation,
              surfaces.values.allSatisfy({
                  $0.scriptGeneration == context.propertyVectorScriptProgram.generation
              }) else { return [] }
        let state = context.liveState
        let unavailable = unavailableLiveConsumerTargets(in: context)
        let retiredCallbacks = retiredPropertyCallbackTargets(
            in: context, propertyKeys: Set(definitions.map(\.key)))
        let rebuild = state.program.rebuildRequiredKeys
        let instructions = state.program.instructionsByPropertyKey
        let conditionalKeys = state.preparedConditionalAtlasPropertyKeys
        return Set(Dictionary(grouping: definitions, by: \.key).compactMap { key, definitions in
            let targets = state.scriptUserPropertyConsumerTargetsByKey[key]?
                .subtracting(retiredCallbacks) ?? []
            guard definitions.count == 1, let definition = definitions.first,
                  !targets.isEmpty || conditionalKeys.contains(key),
                  !rebuild.contains(key),
                  targets.union((instructions[key] ?? []).map(\.target)).allSatisfy({
                      state.activeConsumerTargets.contains($0) && !unavailable.contains($0)
                  }),
                  let current = state.effectiveValues[key], let fallback = definition.defaultValue
            else { return nil }
            switch (definition.kind, fallback, current) {
            case (.bool, .bool, .bool), (.slider, .number, .number),
                 (.color, .string, .string), (.textInput, .string, .string):
                return key
            case (.combo, .string, .string), (.combo, .number, .number), (.combo, .bool, .bool):
                return key
            default:
                return nil
            }
        })
    }

    func preparedParticleLayers(in context: SceneDesktopWallpaperLaunchContext) -> Set<Int> {
        guard !context.particleLayerIDs.isEmpty, surfaces.count == preparedSurfaceIDs.count,
              let (firstID, first) = surfaces.first, preparedSurfaceIDs.contains(firstID),
              first.scriptGeneration == context.propertyVectorScriptProgram.generation,
              let playback = first.particlePlayback else { return [] }
        var ready = context.particleLayerIDs.intersection(playback.preparedLayerIDs)
        for (id, surface) in surfaces where id != firstID {
            guard !ready.isEmpty, preparedSurfaceIDs.contains(id),
                  surface.scriptGeneration == first.scriptGeneration,
                  let playback = surface.particlePlayback else { return [] }
            ready.formIntersection(playback.preparedLayerIDs)
        }
        return ready
    }

    func layerVisibilityResourcesPrepared(
        layerID: Int, requirements: [Int: Set<Int>],
        particleLayerIDs: Set<Int>, preparedParticles: Set<Int>
    ) -> Bool {
        if let required = requirements[layerID] { return required.isSubset(of: preparedParticles) }
        return !particleLayerIDs.contains(layerID) || preparedParticles.contains(layerID)
    }

    func unavailableLiveConsumerTargets(
        in context: SceneDesktopWallpaperLaunchContext
    ) -> Set<SceneDynamicTarget> {
        let ready = context.particleVisibilityRequirements.isEmpty ? [] : preparedParticleLayers(in: context)
        let particleTargets = context.particleVisibilityRequirements.compactMap { layerID, required in
            required.isSubset(of: ready) ? nil : SceneDynamicTarget.layer(layerID: layerID, field: .visibility)
        }
        return SceneDesktopWallpaperHost.unavailableLiveScriptPropertyTargets(in: context)
            .union(particleTargets)
            .union(unavailableDirectModelAnimationTargets(in: context))
    }

    private func unavailableDirectModelAnimationTargets(
        in context: SceneDesktopWallpaperLaunchContext
    ) -> Set<SceneDynamicTarget> {
        let candidates = context.preparedDeviceResources.staticModels
            .preparedDirectModelAnimationVisibilityTargets
        guard !candidates.isEmpty else { return [] }
        guard !surfaces.isEmpty, Set(surfaces.keys) == preparedSurfaceIDs else {
            return candidates
        }
        let destroyed = context.sceneScriptDynamicLayerRuntime.snapshot().destroyedAuthoredLayerIDs
        let retired = candidates.filter { target in
            guard case let .scriptInstanceProperty(layerID, _) = target else { return false }
            return destroyed.contains(layerID)
        }
        return surfaces.values.reduce(into: retired) { unavailable, surface in
            guard surface.scriptGeneration == context.propertyVectorScriptProgram.generation else {
                unavailable.formUnion(candidates)
                return
            }
            unavailable.formUnion(candidates.subtracting(surface
                .preparedDirectModelAnimationVisibilityTargets))
        }
    }

    /// Only committed authored deletions end launch-registered callbacks.
    /// This does not retire their prepared value inputs or retryable peers.
    func retiredPropertyCallbackTargets(
        in context: SceneDesktopWallpaperLaunchContext,
        propertyKeys: Set<String>
    ) -> Set<SceneDynamicTarget> {
        let destroyed = context.sceneScriptDynamicLayerRuntime.snapshot().destroyedAuthoredLayerIDs
        guard !destroyed.isEmpty else { return [] }
        return propertyKeys.reduce(into: []) { result, key in
            for target in context.liveState.scriptUserPropertyConsumerTargetsByKey[key] ?? [] {
                if let layerID = SceneScriptLayerMutationBridge.layerID(for: target),
                   destroyed.contains(layerID) { result.insert(target) }
            }
        }
    }

    @discardableResult
    func applyUserPropertyValue(
        _ value: SceneUserPropertyValue,
        forPropertyKey propertyKey: String,
        recordID: String?
    ) -> Bool {
        applyUserPropertyValues(
            [propertyKey: value],
            changedPropertyKeys: [propertyKey],
            recordID: recordID
        )
    }

    @discardableResult
    func applyUserPropertyValues(
        _ replacements: [String: SceneUserPropertyValue],
        changedPropertyKeys: Set<String>,
        recordID: String?
    ) -> Bool {
        guard var context = launchContext,
              context.recordID == recordID else {
            return false
        }
        var candidateLiveState = context.liveState
        let unavailableTargets = unavailableLiveConsumerTargets(in: context)
        let retiredCallbacks = retiredPropertyCallbackTargets(
            in: context, propertyKeys: changedPropertyKeys)
        guard candidateLiveState.apply(
            replacements: replacements,
            changedPropertyKeys: changedPropertyKeys,
            unavailableConsumerTargets: unavailableTargets,
            retiredScriptCallbackTargets: retiredCallbacks
        ) else {
#if DEBUG
            logLivePropertyRejection(keys: changedPropertyKeys, state: context.liveState,
                unavailable: unavailableTargets, retiredCallbacks: retiredCallbacks,
                reason: "value-or-consumer-admission")
#endif
            return false
        }
        let pending = pendingDeferredLayerVisibilityUpdate
        if candidateLiveState.revision == context.liveState.revision,
           pending?.changedPropertyKeys.isDisjoint(with: changedPropertyKeys) != false {
            return true
        }
        guard soundPlaybackRegistry?.canApply(
            userValues: candidateLiveState.userValues
        ) != false else {
#if DEBUG
            logLivePropertyRejection(keys: changedPropertyKeys, state: context.liveState,
                unavailable: unavailableTargets, retiredCallbacks: retiredCallbacks,
                reason: "sound-input-admission")
#endif
            return false
        }
        var deferredLayerIDs = deferredLayerVisibilitySelection(
            in: context,
            userValues: candidateLiveState.userValues,
            changedPropertyKeys: changedPropertyKeys
        )
        let resources = context.preparedDeviceResources.baseImages
        var conditionalSelections = resources.conditionalSelections(
            values: candidateLiveState.effectiveValues, changedKeys: changedPropertyKeys)
        var acceptedReplacements = replacements
        var acceptedKeys = changedPropertyKeys
        let mergesPending = pending.map {
            !deferredLayerIDs.isEmpty
                || !conditionalSelections.isEmpty
                || !$0.changedPropertyKeys.isDisjoint(with: changedPropertyKeys)
        } ?? false
        if mergesPending, let pending {
            // Independent edits that need no resource stay immediate. Edits
            // sharing this transaction preserve all accepted pending keys;
            // the latest replacement (including removal) wins for each key.
            acceptedReplacements = pending.replacements
            acceptedKeys.formUnion(pending.changedPropertyKeys)
            for key in changedPropertyKeys {
                acceptedReplacements[key] = replacements[key]
            }
            candidateLiveState = context.liveState
            guard candidateLiveState.apply(
                replacements: acceptedReplacements,
                changedPropertyKeys: acceptedKeys,
                unavailableConsumerTargets: unavailableTargets,
                retiredScriptCallbackTargets: retiredPropertyCallbackTargets(
                    in: context, propertyKeys: acceptedKeys)
            ), soundPlaybackRegistry?.canApply(
                userValues: candidateLiveState.userValues
            ) != false else {
                return false
            }
            deferredLayerIDs = deferredLayerVisibilitySelection(
                in: context,
                userValues: candidateLiveState.userValues,
                changedPropertyKeys: acceptedKeys
            )
            conditionalSelections = resources.conditionalSelections(
                values: candidateLiveState.effectiveValues, changedKeys: acceptedKeys)
        }
        if !deferredLayerIDs.isEmpty || !conditionalSelections.isEmpty {
            guard nextDeferredPropertyGeneration < UInt64.max - 1 else {
                return false
            }
            nextDeferredPropertyGeneration += 1
            let generation = nextDeferredPropertyGeneration
            if !conditionalSelections.isEmpty || pending?.hasConditionalAtlases == true {
                resources.requestConditionalAtlases(conditionalSelections, generation: generation)
            }
            for layerID in deferredLayerIDs.sorted() {
                resources.requestDeferredBaseImage(
                    layerID: layerID,
                    requestGeneration: generation
                )
            }
            if let superseded = pendingDeferredLayerVisibilityUpdate {
#if DEBUG
                logDeferredLayerVisibilityTransition(
                    generation: superseded.generation,
                    layerIDs: superseded.layerIDs,
                    state: "superseded"
                )
#endif
            }
            pendingDeferredLayerVisibilityUpdate = .init(
                generation: generation,
                replacements: acceptedReplacements,
                changedPropertyKeys: acceptedKeys,
                layerIDs: deferredLayerIDs,
                hasConditionalAtlases: !conditionalSelections.isEmpty,
                recordID: recordID
            )
#if DEBUG
            logDeferredLayerVisibilityTransition(
                generation: generation,
                layerIDs: deferredLayerIDs,
                state: "pending"
            )
#endif
            if conditionalSelections.isEmpty { promotePendingDeferredLayerVisibilityIfReady() }
            return true
        }
        let changesValues = candidateLiveState.revision != context.liveState.revision
        if changesValues, !refreshPausedSoundProperties(in: context, candidate: candidateLiveState,
            changedPropertyKeys: acceptedKeys) { return false }
        if mergesPending, let pending {
            if pending.hasConditionalAtlases {
                resources.finishConditionalAtlases(generation: pending.generation, commit: false)
            }
#if DEBUG
            logDeferredLayerVisibilityTransition(
                generation: pending.generation,
                layerIDs: pending.layerIDs,
                state: "superseded"
            )
#endif
            pendingDeferredLayerVisibilityUpdate = nil
        }
        guard changesValues else { return true }
        let previousUserValues = context.liveState.userValues
        reseedNamedMaterialInputs(in: context, candidate: candidateLiveState)
        context.liveState = candidateLiveState
        if let soundPlaybackRegistry, soundPlaybackRegistry.hasSources {
            soundPlaybackRegistry.apply(userValues: candidateLiveState.userValues,
                committedSnapshot: evaluationTransaction.committedSnapshot,
                committedHandleVolumeLayerIDs: context.sceneScriptDynamicLayerRuntime.committedHandleVolumeLayerIDs)
        }
        launchContext = context
        refreshPausedBloom(previousUserValues: previousUserValues, in: context)
        return true
    }

    private func reseedNamedMaterialInputs(
        in context: SceneDesktopWallpaperLaunchContext,
        candidate: ScenePropertyLiveUpdateState
    ) {
        let targets = Set(candidate.program.instructions.compactMap { instruction -> SceneDynamicTarget? in
            let target = instruction.target
            guard case .effectConstant = target,
                  context.sceneScriptStatefulTargets.contains(target),
                  context.liveState.userValues[target] != candidate.userValues[target]
            else { return nil }
            return target
        })
        guard !targets.isEmpty,
              let pending = evaluationTransaction.prepareScoped(
                  replacing: targets, index: context.dynamicDefinitionIndex,
                  userValues: candidate.userValues.filter { targets.contains($0.key) })
        else { return }
        commitSceneDynamicEvaluation(pending)
    }

    func deferredLayerVisibilitySelection(
        in context: SceneDesktopWallpaperLaunchContext,
        userValues: [SceneDynamicTarget: SceneDynamicValue],
        changedPropertyKeys: Set<String>
    ) -> Set<Int> {
        let deferredLayerIDs = context.preparedDeviceResources.baseImages.deferredLayerIDs
        guard !deferredLayerIDs.isEmpty else { return [] }
        let instructions = context.liveState.program.instructionsByPropertyKey
        var selected: Set<Int> = []
        for key in changedPropertyKeys {
            for instruction in instructions[key] ?? [] where instruction.condition != nil {
                guard case let .layer(layerID, .visibility) = instruction.target,
                      deferredLayerIDs.contains(layerID),
                      case .bool(true)? = userValues[instruction.target] else { continue }
                selected.insert(layerID)
            }
        }
        return selected
    }

    func promotePendingDeferredLayerVisibilityIfReady() {
        guard let pending = pendingDeferredLayerVisibilityUpdate,
              var context = launchContext,
              context.recordID == pending.recordID else { return }
        let resources = context.preparedDeviceResources.baseImages
        var failure: String?
        var allReady = true
        func observe(_ status: SceneDeferredBaseImageStatus) {
            if status != .ready { allReady = false }
            if failure == nil, case let .failed(code) = status { failure = code }
        }
        for layerID in pending.layerIDs {
            observe(resources.deferredStatus(for: layerID))
        }
        if pending.hasConditionalAtlases {
            observe(resources.conditionalStatus(generation: pending.generation))
        }
        if let failure {
            if pending.hasConditionalAtlases {
                resources.finishConditionalAtlases(generation: pending.generation, commit: false)
            }
            pendingDeferredLayerVisibilityUpdate = nil
#if DEBUG
            logDeferredLayerVisibilityTransition(
                generation: pending.generation,
                layerIDs: pending.layerIDs,
                state: "failed:\(failure)"
            )
#endif
            return
        }
        guard allReady, !surfaces.isEmpty else {
            return
        }
        var adoptedSurfaces: [Surface] = []
        for surface in surfaces.values {
            guard pending.layerIDs.allSatisfy({
                surface.metalView.adoptPreparedDeferredBaseImage(layerID: $0)
            }) else {
                surface.metalView.discardPreparedDeferredBaseImages(
                    layerIDs: pending.layerIDs
                )
                adoptedSurfaces.forEach {
                    $0.metalView.discardPreparedDeferredBaseImages(
                        layerIDs: pending.layerIDs
                    )
                }
                return
            }
            adoptedSurfaces.append(surface)
        }

        var candidateLiveState = context.liveState
        guard candidateLiveState.apply(
            replacements: pending.replacements,
            changedPropertyKeys: pending.changedPropertyKeys,
            unavailableConsumerTargets: unavailableLiveConsumerTargets(in: context),
            retiredScriptCallbackTargets: retiredPropertyCallbackTargets(
                in: context, propertyKeys: pending.changedPropertyKeys)
        ), soundPlaybackRegistry?.canApply(
            userValues: candidateLiveState.userValues
        ) != false, refreshPausedSoundProperties(in: context, candidate: candidateLiveState,
            changedPropertyKeys: pending.changedPropertyKeys) else {
            adoptedSurfaces.forEach {
                $0.metalView.discardPreparedDeferredBaseImages(
                    layerIDs: pending.layerIDs
                )
            }
            if pending.hasConditionalAtlases {
                resources.finishConditionalAtlases(generation: pending.generation, commit: false)
            }
            pendingDeferredLayerVisibilityUpdate = nil
#if DEBUG
            logDeferredLayerVisibilityTransition(
                generation: pending.generation,
                layerIDs: pending.layerIDs,
                state: "failed:commit-validation"
            )
#endif
            return
        }
        let previousUserValues = context.liveState.userValues
        reseedNamedMaterialInputs(in: context, candidate: candidateLiveState)
        context.liveState = candidateLiveState
        if pending.hasConditionalAtlases {
            let updates = resources.finishConditionalAtlases(generation: pending.generation, commit: true)
            context.materialAssetCatalog.replaceConditionalAssets(updates.assets)
            for surface in adoptedSurfaces { surface.metalView.replacePreparedBaseImages(updates.baseImages) }
        }
        if let soundPlaybackRegistry, soundPlaybackRegistry.hasSources {
            soundPlaybackRegistry.apply(userValues: candidateLiveState.userValues,
                committedSnapshot: evaluationTransaction.committedSnapshot,
                committedHandleVolumeLayerIDs: context.sceneScriptDynamicLayerRuntime.committedHandleVolumeLayerIDs)
        }
        adoptedSurfaces.forEach {
            $0.metalView.commitPreparedDeferredBaseImages(
                layerIDs: pending.layerIDs
            )
        }
        launchContext = context
        guard pendingDeferredLayerVisibilityUpdate?.generation
                == pending.generation else { return }
        pendingDeferredLayerVisibilityUpdate = nil
        if !pending.layerIDs.isEmpty { promoteAutomaticTextures() }
        refreshPausedBloom(previousUserValues: previousUserValues, in: context)
#if DEBUG
        logDeferredLayerVisibilityTransition(
            generation: pending.generation,
            layerIDs: pending.layerIDs,
            state: "committed"
        )
#endif
    }
#if DEBUG
    private func logLivePropertyRejection(
        keys: Set<String>, state: ScenePropertyLiveUpdateState,
        unavailable: Set<SceneDynamicTarget>, retiredCallbacks: Set<SceneDynamicTarget>, reason: String
    ) {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow else { return }
        let targets = Set(state.program.instructions.lazy.filter {
            keys.contains($0.propertyKey)
        }.map(\.target)).union(keys.reduce(into: Set<SceneDynamicTarget>()) { result, key in
            result.formUnion(state.scriptUserPropertyConsumerTargetsByKey[key] ?? [])
        }.subtracting(retiredCallbacks))
        NSLog("MWX live property rejection: reason=%@ keys=%@ revision=%llu inactive=%@ unavailable=%@",
            reason, keys.sorted().joined(separator: ","), state.revision,
            targets.subtracting(state.activeConsumerTargets).map { String(describing: $0) }.sorted().joined(separator: ";"),
            targets.intersection(unavailable).map { String(describing: $0) }.sorted().joined(separator: ";"))
    }
#endif
#if DEBUG
    func logDeferredLayerVisibilityTransition(
        generation: UInt64,
        layerIDs: Set<Int>,
        state: String
    ) {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow else { return }
        NSLog(
            "MWX deferred property transition: schema=deferred-property-transition-v1 generation=%llu layers=%@ state=%@",
            generation,
            layerIDs.sorted().map(String.init).joined(separator: ","),
            state
        )
    }
#endif

}

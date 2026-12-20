import Foundation
import Metal

nonisolated extension SceneResolvedMaterialSubmissionCoordinator {
    func namedGraphHistory(retaining providers: Set<Int>) -> [Int: SceneNamedGraphOutput] {
        lock.lock()
        defer { lock.unlock() }
        if providers.isEmpty {
            if !completedNamedGraphOutputs.isEmpty { completedNamedGraphOutputs.removeAll() }
        } else if completedNamedGraphOutputs.keys.contains(where: { !providers.contains($0) }) {
            completedNamedGraphOutputs = completedNamedGraphOutputs.filter { providers.contains($0.key) }
        }
        return completedNamedGraphOutputs
    }

    func discardNamedGraphHistory(for providerLayerID: Int) {
        lock.lock()
        completedNamedGraphOutputs.removeValue(forKey: providerLayerID)
        lock.unlock()
    }

    func stageNamedGraphOutput(_ output: SceneNamedGraphOutput, providerLayerID: Int,
                               commandBuffer: MTLCommandBuffer) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard output.frameEpoch == frame?.textureRegistrySnapshot.frameEpoch,
              let transaction = preparedLedgerByLayerID[providerLayerID],
              let ledger = activeByID[transaction],
              ledger.phase == .encoded, ledger.commandBuffer === commandBuffer
        else { return false }
        preparedNamedGraphOutputs[providerLayerID] = output
        return true
    }

    var shouldDeferFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !submissionQueueAcceptsFrameLocked()
    }

    func notifyWhenFrameAdmissionOpens(_ wake: @escaping () -> Void) {
        lock.lock()
        if submissionQueueAcceptsFrameLocked() {
            lock.unlock()
            wake()
        } else {
            frameAdmissionWake = wake
            lock.unlock()
        }
    }

    func beginFrame(
        textureSnapshot: SceneFrameTextureRegistrySnapshot,
        dynamicSnapshot: SceneDynamicSnapshot,
        frameInputs: SceneAuthoredShaderFrameInputs
    ) {
        var emission = Emission()
        lock.lock()
        if frameIsActive || !activeTransactions.isEmpty || preparedSceneColor != nil || preparedDisplayScratch != nil {
            emission = failActiveFrameLocked(reason: "frame-reentered-before-end")
        }
        frameIsActive = true
        frameSealed = false
        framePreparationComplete = false
        preparedLedgerByLayerID.removeAll(keepingCapacity: true)
        frameLocalFallbacks.removeAll(keepingCapacity: true)
        let waits = !submissionQueueAcceptsFrameLocked()
        frameRequiresDrop = waits
        frameWaitsForPendingSubmission = waits
        frameClaimed = 0
        frameEncoded = 0
        frameFailures = 0
        frameDeferred = waits ? 1 : 0
        switch SceneResolvedMaterialFrameSnapshot.validated(
            textureSnapshot: textureSnapshot,
            dynamicSnapshot: dynamicSnapshot,
            frameInputs: frameInputs
        ) {
        case let .success(value):
            frame = value
            frameFailure = nil
        case let .failure(failure):
            frame = nil
            frameFailure = failure
        }
        lock.unlock()
        emit(emission)
    }

    /// Called when the surface adopts topology, before opening its next render.
    /// Encoded ledgers keep their inputs; only future history promotion retires.
    func retireHistory(layerIDs: Set<Int>) {
        lock.lock()
        defer { lock.unlock() }
        assert(!frameIsActive && activeTransactions.isEmpty)
        for layerID in layerIDs {
            completedNamedGraphOutputs.removeValue(forKey: layerID)
            for index in pendingSubmissions.indices {
                pendingSubmissions[index].namedGraphOutputs.removeValue(forKey: layerID)
            }
        }
        var retiredPins: [SceneGraphRenderTargetResidencyPin] = []
        func keepingLiveTails(_ tails: [Graph.EffectKey: Tail]) -> [Graph.EffectKey: Tail] {
            tails.filter { effect, tail in
                guard layerIDs.contains(effect.layerID) else { return true }
                if let pin = tail.historyPin { retiredPins.append(pin) }
                return false
            }
        }
        committedTails = keepingLiveTails(committedTails)
        for index in pendingSubmissions.indices {
            pendingSubmissions[index].finalTails = keepingLiveTails(
                pendingSubmissions[index].finalTails)
        }
        restoreScheduledTailsLocked()
        if pendingSubmissions.isEmpty {
            releasePins(retiredPins)
        } else {
            pendingSubmissions[pendingSubmissions.count - 1]
                .retiredHistoryPins.append(contentsOf: retiredPins)
        }
    }

    /// Ends the surface runtime before its pool is reset. In-flight ledgers and
    /// retired committed history stay pinned until their terminal callback.
    func invalidate(reason: SceneGraphExecutionResetReason) {
#if DEBUG
        SceneGPUStageTimestampHook.invalidateCoordinator(
            UInt(bitPattern: ObjectIdentifier(self)), reason: reason.rawValue)
#endif
        lock.lock()
        frameAdmissionWake = nil
        var emission = Emission()
        if !activeTransactions.isEmpty || preparedSceneColor != nil || preparedDisplayScratch != nil {
            emission.append(failActiveFrameLocked(reason: reason.rawValue))
        }
        let pendingIDs = Set(pendingSubmissions.flatMap(\.ledgerIDs))
        for identity in activeByID.keys.sorted() where !pendingIDs.contains(identity) {
            emission.append(terminalizeLedgerLocked(
                identity,
                as: .failed(reasonCode: reason.rawValue, gpu: nil)
            ))
        }
        completedSceneColor?.persistenceReservation?.lease.retention?.release()
        completedSceneColor = nil
        completedNamedGraphOutputs.removeAll()
        preparedNamedGraphOutputs.removeAll()
        let committedPins = committedTails.values.compactMap(\.historyPin)
        if pendingSubmissions.isEmpty {
            releasePins(committedPins)
        } else {
            let retirementIndex = pendingSubmissions.index(
                before: pendingSubmissions.endIndex
            )
            if pendingSubmissions[retirementIndex].cancellationReason == nil {
                pendingSubmissions[retirementIndex].cancellationReason = reason.rawValue
            }
            pendingSubmissions[retirementIndex].retiredHistoryPins.append(contentsOf: committedPins)
            for index in pendingSubmissions.indices {
                if pendingSubmissions[index].cancellationReason == nil {
                    pendingSubmissions[index].cancellationReason = reason.rawValue
                }
            }
        }
        committedTails.removeAll(keepingCapacity: false)
        scheduledTails.removeAll(keepingCapacity: false)
        activeTransactions.removeAll(keepingCapacity: false)
        preparedLedgerByLayerID.removeAll(keepingCapacity: false)
        frameLocalFallbacks.removeAll(keepingCapacity: false)
        frame = nil
        frameFailure = nil
        frameIsActive = false
        frameSealed = false
        frameRequiresDrop = false
        frameWaitsForPendingSubmission = false
        framePreparationComplete = false
        frameClaimed = 0
        frameEncoded = 0
        frameFailures = 0
        frameDeferred = 0
#if DEBUG
        resetReasonByGeneration.removeAll(keepingCapacity: false)
#endif
        invalidateEpochLocked()
        _ = advanceResetLocked(reason: reason)
        switch reason {
        case .surfaceStop, .sceneSwitch:
            break
        default:
#if DEBUG
            emission.diagnostics.append("runtime-invalidated-\(reason.rawValue)")
#endif

        }
        lock.unlock()
        emit(emission)
    }

    func failActiveFrameLocked(reason: String) -> Emission {
        failActiveFrameRespectingGPUOwnershipLocked(reason: reason)
    }

    func claimedFailureLocked(reason: String) -> Emission {
        frameFailures += 1
        guard !frameRequiresDrop else { return .init() }
        return failActiveFrameLocked(reason: reason)
    }

    func invalidateEpochLocked() {
#if DEBUG
        SceneGPUStageTimestampHook.invalidateCoordinator(
            UInt(bitPattern: ObjectIdentifier(self)), reason: "execution-epoch-invalidated")
#endif
        guard executionEpoch < UInt64.max else {
            terminalFailureReason = "execution-epoch-overflow"
            return
        }
        executionEpoch += 1
    }

    @discardableResult
    func advanceResetLocked(reason: SceneGraphExecutionResetReason) -> Bool {
#if DEBUG
        SceneGPUStageTimestampHook.invalidateCoordinator(
            UInt(bitPattern: ObjectIdentifier(self)), reason: reason.rawValue)
#endif
        guard resetGeneration < UInt64.max else {
            terminalFailureReason = "reset-generation-overflow"
            return false
        }
        resetGeneration += 1
#if DEBUG
        resetReasonByGeneration[resetGeneration] = reason
        if resetReasonByGeneration.count > 64,
           let oldest = resetReasonByGeneration.keys.min() {
            resetReasonByGeneration.removeValue(forKey: oldest)
        }
#endif
        guard executor?.reset() != false else {
            terminalFailureReason = "executor-reset-generation-overflow"
            return false
        }
        return true
    }

    @discardableResult
    func endFrame() -> [String] {
        var emission = Emission()
        lock.lock()
        if !frameSealed && (!activeTransactions.isEmpty || preparedSceneColor != nil || preparedDisplayScratch != nil) {
            frameFailures += 1
            emission = failActiveFrameLocked(reason: "frame-ended-before-seal")
        }
        let reportLine: String?
        if capturesExecutionObservations {
            let pendingCount = pendingSubmissions.reduce(0) {
                $0 + $1.ledgerIDs.count
            }
            let line = "resolved material runtime audit: schema=scene-graph-executor-v1"
                + " claimed=\(frameClaimed) encoded=\(frameEncoded)"
                + " failures=\(frameFailures) deferred=\(frameDeferred)"
                + " pending=\(pendingCount) gpuEncoded=\(frameEncoded)"
                + " localFallbacks=\(frameLocalFallbacks.count)"
            if line != lastReportSignature {
                lastReportSignature = line
                reportLine = line
            } else {
                reportLine = nil
            }
        } else {
            reportLine = nil
        }
        frame = nil
        frameFailure = nil
        frameIsActive = false
        frameSealed = false
        frameRequiresDrop = false
        frameWaitsForPendingSubmission = false
        framePreparationComplete = false
        preparedLedgerByLayerID.removeAll(keepingCapacity: true)
        frameLocalFallbacks.removeAll(keepingCapacity: true)
        preparedNamedGraphOutputs.removeAll(keepingCapacity: true)
        lock.unlock()
        emit(emission)
        if let reportLine { logSink(reportLine) }
        return reportLine.map { [$0] } ?? []
    }

    func historyPinMatches(
        _ pin: SceneGraphRenderTargetResidencyPin?,
        effect: Graph.EffectKey,
        tokens: Set<State.PhysicalToken>?,
        generation: UInt64?
    ) -> Bool {
        guard let tokens, !tokens.isEmpty else { return pin == nil }
        guard let pin, let generation,
              pin.generation == generation,
              case let .history(pinEffect, pinTokens) = pin.purpose else {
            return false
        }
        return pinEffect == effect && pinTokens.isSuperset(of: tokens)
    }

    func tailsAreValid(_ tails: [Graph.EffectKey: Tail]) -> Bool {
        tails.allSatisfy { effect, tail in
            let state = tail.state
            let identities = state.historyClosureIdentities
            guard resourcesMatchMapping(
                tail.persistentResources, mapping: state.logicalMapping,
                allocationGeneration: state.allocationGeneration
            ) else { return false }
            // A tail must cover the history closure; other readable
            // resources still need valid receipts without becoming pinned history.
            var tokens = Set<State.PhysicalToken>()
            for identity in identities {
                guard let version = state.logicalMapping[identity],
                      version.contentGeneration > 0 else { return false }
                tokens.insert(version.token)
            }
            return historyPinMatches(
                tail.historyPin,
                effect: effect,
                tokens: tokens.isEmpty ? nil : tokens,
                generation: state.allocationGeneration
            )
        }
    }

    func transitionResourcesAreValid(
        _ value: SceneResolvedMaterialGraphExecutor.PreparedStage
    ) -> Bool {
        let transaction = value.transition.transaction
        let next = value.transition.nextState
        guard resourcesMatchMapping(
            value.frameResources,
            mapping: transaction.mappingAfter,
            allocationGeneration: transaction.allocationGeneration
        ), resourcesMatchMapping(
            value.persistentResources,
            mapping: next.logicalMapping,
            allocationGeneration: next.allocationGeneration
        ), value.persistentResources.count == next.historyClosureIdentities.count,
           next.historyClosureIdentities.allSatisfy({
               value.persistentResources[$0] != nil
           }),
           physicalMapping(next) == transaction.mappingAfter.mapValues(\.token),
           SceneGraphRenderTargetLease.graphSamplingMatches(
               value.effectOutputResource,
               expectedSampling: .linearClamp
           ),
           value.effectOutputResource.publication.requestIdentity
                == .graph(value.pairStep.outputIdentity),
           value.effectOutputResource.resourceGeneration > 0,
           value.effectOutputResource.publication.contentGeneration
                == value.effectOutputResource.resourceGeneration,
           case let .provider(.graph(generation, token)) =
                value.effectOutputResource.publication.candidate.identity,
           generation == transaction.allocationGeneration,
           !transaction.mappingAfter.values.contains(where: {
               $0.token.rawValue == token
           }) else { return false }
        return true
    }

    func resourcesMatchMapping(
        _ resources: [Graph.TextureIdentity: SceneFrameTextureResource],
        mapping: [Graph.TextureIdentity: State.VersionedResource],
        allocationGeneration: UInt64?
    ) -> Bool {
        guard let allocationGeneration else { return false }
        var readableCount = 0
        for (identity, versioned) in mapping where versioned.contentGeneration > 0 {
            readableCount += 1
            guard let resource = resources[identity],
                  SceneGraphRenderTargetLease.graphSamplingMatches(
                      resource, descriptor: versioned.descriptor
                  ),
                  resource.publication.requestIdentity == .graph(identity),
                  resource.resourceGeneration == versioned.contentGeneration,
                  resource.publication.contentGeneration == versioned.contentGeneration,
                  case let .provider(.graph(generation, token)) =
                      resource.publication.candidate.identity,
                  generation == allocationGeneration,
                  token == versioned.token.rawValue else { return false }
        }
        // Each readable mapping key matched one distinct resource.
        // Count equality also rejects resources absent from that mapping.
        return readableCount == resources.count
    }

    func mappingGenerationLocked(previous: Tail?, next: State) -> UInt64? {
        guard let previous else { return 1 }
        let changed = previous.state.allocationGeneration != next.allocationGeneration
            || physicalMapping(previous.state) != physicalMapping(next)
        guard changed else { return previous.mappingGeneration }
        guard previous.mappingGeneration < UInt64.max else { return nil }
        return previous.mappingGeneration + 1
    }

    func lifecycleIsValidLocked(
        previous: State?,
        next: State,
        transaction: State.Transaction,
        historyRehydrateCopyCount: Int,
        historyContentDiscarded: Bool
    ) -> Bool {
        guard historyRehydrateCopyCount >= 0,
              !(historyContentDiscarded && historyRehydrateCopyCount > 0)
        else { return false }
        guard let previous else { return historyRehydrateCopyCount == 0 }
        if previous.effectGeneration != transaction.effectGeneration
            || previous.resetGeneration != transaction.resetGeneration { return true }
        guard previous.allocationGeneration != transaction.allocationGeneration else {
            return historyRehydrateCopyCount == 0 && !historyContentDiscarded
        }
        if !previous.hasSameCompletePlan(as: next) { return true }
        if historyRehydrateCopyCount > 0 {
            let readableHistoryCount = previous.logicalMapping.reduce(into: 0) {
                count, entry in
                if previous.historyClosureIdentities.contains(entry.key),
                   entry.value.contentGeneration > 0 {
                    count += 1
                }
            }
            return !historyContentDiscarded
                && !previous.historyClosureIdentities.isEmpty
                && previous.historyClosureIdentities == next.historyClosureIdentities
                && historyRehydrateCopyCount == readableHistoryCount
        }
        // A history identity restored by an author copy and read from the
        // still-pinned previous generation needs no rehydrate copy.
        if !historyContentDiscarded,
           !previous.historyClosureIdentities.isEmpty,
           previous.historyClosureIdentities == next.historyClosureIdentities {
            var restored: Set<State.Identity> = []
            var initialized: Set<State.Identity> = []
            for intent in transaction.intents {
                switch intent {
                case let .copy(_, _, _, _, target, _):
                    restored.insert(target)
                case let .initialize(identity, _, _):
                    initialized.insert(identity)
                default:
                    break
                }
            }
            if restored.isSuperset(of: next.historyClosureIdentities),
               initialized.isDisjoint(with: next.historyClosureIdentities) {
                return true
            }
        }
        return !historyContentDiscarded
            && previous.historyClosureIdentities.isEmpty
            && next.historyClosureIdentities.isEmpty
    }

#if DEBUG
    func resetReasonLocked(
        previous: State?,
        next: State,
        transaction: State.Transaction,
        historyRehydrateCopyCount: Int,
        historyContentDiscarded: Bool
    ) -> (valid: Bool, reason: SceneGraphExecutionResetReason?) {
        guard lifecycleIsValidLocked(
            previous: previous, next: next, transaction: transaction,
            historyRehydrateCopyCount: historyRehydrateCopyCount,
            historyContentDiscarded: historyContentDiscarded
        ) else { return (false, nil) }
        guard let previous else {
            return (true, resetReasonByGeneration[transaction.resetGeneration] ?? .initial)
        }
        if previous.effectGeneration != transaction.effectGeneration {
            return (true, .effectReparse)
        }
        if previous.resetGeneration != transaction.resetGeneration {
            return (true, resetReasonByGeneration[transaction.resetGeneration] ?? .executorInvalidation)
        }
        guard previous.allocationGeneration != transaction.allocationGeneration else {
            return (true, nil)
        }
        if !previous.hasSameCompletePlan(as: next) { return (true, .allocationReprepare) }
        return (true, historyRehydrateCopyCount > 0 ? .historyCopyOnWrite : .allocationRebind)
    }
#endif

    func physicalMapping(
        _ state: State
    ) -> [Graph.TextureIdentity: State.PhysicalToken] {
        state.logicalMapping.mapValues(\.token)
    }

    func historyPinIdentities<S: Sequence>(
        in tails: S
    ) -> Set<ObjectIdentifier> where S.Element == Tail {
        Set(tails.compactMap(\.historyPin).map(ObjectIdentifier.init))
    }

    func releasePins<S: Sequence>(
        _ pins: S,
        retaining retained: Set<ObjectIdentifier> = []
    ) where S.Element == SceneGraphRenderTargetResidencyPin {
        var released = Set<ObjectIdentifier>()
        for pin in pins {
            let identity = ObjectIdentifier(pin)
            guard !retained.contains(identity),
                  released.insert(identity).inserted else { continue }
            pin.release()
        }
    }

    func emit(_ emission: Emission) {
        emission.reflectionSnapshotPublications.forEach { $0() }
#if DEBUG
        guard capturesExecutionObservations else { return }
        emission.observations.forEach { _ = telemetry?.record($0) }
        emission.diagnostics.forEach {
            logSink("MWX DEBUG SCENE: schema=1 axis=graph-execution diagnostic=\($0)")
        }
    #endif
    }
}

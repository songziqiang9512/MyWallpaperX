import Foundation
import Metal

nonisolated extension SceneResolvedMaterialSubmissionCoordinator {
    nonisolated struct PreparedFrameCandidate {
        let layerID: Int
        let capabilityToken:
            SceneResolvedMaterialExecutionCapabilityCatalog.Token
        let prepared: SceneResolvedMaterialGraphExecutor.PreparedGraph
        let sourceTextureUse: SceneTextureUse.Binding?
        let preparedDependencyEffects: [SceneDependencyEffectInput]
        let preparedDependencyUnavailability:
            Bridge.FrameInputs.DependencyUnavailability?
        let commandBuffer: MTLCommandBuffer
        let committedBaseTails: [Graph.EffectKey: Tail]
        let preparationContext: PreparationContext?
        let blueprint: CandidateBlueprint
        let targets: ScenePreparedPersistentGraphTargets
    }

    func framePreparationFailureLocked(
        _: [PreparedFrameCandidate],
        reason: String
    ) -> Emission {
        frameFailures += 1
        frameRequiresDrop = true
        framePreparationComplete = false
        preparedLedgerByLayerID.removeAll(keepingCapacity: true)
        pruneCommandBufferRecordsLocked()
#if DEBUG
        return .init(observations: [], diagnostics: [reason])
#else
        return .init()
#endif
    }

    func candidateIsCommitReadyLocked(
        targets: ScenePreparedPersistentGraphTargets,
        prepared: SceneResolvedMaterialGraphExecutor.PreparedGraph,
        blueprint: CandidateBlueprint
    ) -> Bool {
        let executedCount = prepared.stages.count
        if let placementEffect = prepared.placementTailEffect {
            guard targets.leases.indices.contains(executedCount),
                  targets.leases[executedCount].table.plan.output.effect == placementEffect
            else { return false }
        } else if targets.leases.count != executedCount {
            return false
        }
        guard let generation = prepared.stages.first?.transition.transaction.allocationGeneration,
              blueprint.states.count == executedCount,
              blueprint.resources.count == executedCount,
              blueprint.mappingGenerations.count == executedCount,
              targets.leases.allSatisfy({ $0.generation == generation })
        else { return false }

        // Equal sizes and unique keys with successful lookups prove complete
        // membership without constructing six temporary sets.
        var seen = Set<Graph.EffectKey>()
        seen.reserveCapacity(executedCount)
        var histories = 0
        for value in prepared.stages {
            let effect = value.effect
            guard seen.insert(effect).inserted,
                  value.transition.transaction.allocationGeneration == generation,
                  let state = blueprint.states[effect],
                  let resources = blueprint.resources[effect],
                  blueprint.mappingGenerations[effect] != nil,
                  state.allocationGeneration == generation else { return false }
            let identities = state.historyClosureIdentities
            guard resources.count == identities.count else { return false }
            let expectedTokens = prepared.historyTokensByEffect[effect]
            if let expectedTokens {
                guard !expectedTokens.isEmpty, !value.discardedPersistentTargetState else { return false }
                histories += 1
            }
            var tokens = Set<State.PhysicalToken>()
            for identity in identities {
                guard resources[identity] != nil else { return false }
                if let token = state.logicalMapping[identity]?.token { tokens.insert(token) }
            }
            guard tokens == (expectedTokens ?? []) else { return false }
            if value.discardedPersistentTargetState {
                guard (value.effectLocalFailureReasonCode != nil
                        || value.effectLocalActivationBypassReasonCode != nil),
                      !value.graph.renderTargets.isEmpty,
                      value.transition.transaction.intents.isEmpty,
                      value.transition.transaction.mappingBefore.isEmpty,
                      value.transition.transaction.mappingAfter.isEmpty,
                      value.transition.nextState.historyClosureIdentities.isEmpty,
                      value.frameResources.isEmpty,
                      value.persistentResources.isEmpty
                else { return false }
            }
        }
        return histories == prepared.historyTokensByEffect.count
    }

    func provisionalCandidateTailsLocked(
        blueprint: CandidateBlueprint,
        startingAt base: [Graph.EffectKey: Tail],
        prepared: SceneResolvedMaterialGraphExecutor.PreparedGraph
    ) -> [Graph.EffectKey: Tail]? {
        var tails = base
        return updateCandidateTailsLocked(&tails, blueprint: blueprint, prepared: prepared, commit: nil)
            ? tails : nil
    }

    func committedCandidateTailsLocked(
        blueprint: CandidateBlueprint,
        startingAt base: [Graph.EffectKey: Tail],
        commit: Commit,
        prepared: SceneResolvedMaterialGraphExecutor.PreparedGraph
    ) -> [Graph.EffectKey: Tail] {
        var tails = base
        _ = updateCandidateTailsLocked(&tails, blueprint: blueprint, prepared: prepared, commit: commit)
        return tails
    }

    // An incomplete effect invalidates preparation; completion keeps its
    // previous tail. Only completion can provide a history pin.
    private func updateCandidateTailsLocked(
        _ tails: inout [Graph.EffectKey: Tail],
        blueprint: CandidateBlueprint,
        prepared: SceneResolvedMaterialGraphExecutor.PreparedGraph,
        commit: Commit?
    ) -> Bool {
        for value in prepared.stages {
            let effect = value.effect
            guard let state = blueprint.states[effect],
                  let resources = blueprint.resources[effect],
                  let mapping = blueprint.mappingGenerations[effect]
            else {
                if commit == nil { return false }
                continue
            }
            if state.historyClosureIdentities.isEmpty {
                tails.removeValue(forKey: effect)
            } else {
                tails[effect] = .init(
                    state: state,
                    persistentResources: resources,
                    historyPin: commit?.historyPinsByEffect[effect],
                    mappingGeneration: mapping
                )
            }
        }
        return true
    }

    /// Installed before the first allocation commit or encoded command. Metal
    /// forbids adding completion handlers after command-buffer `commit()`.
    func observeCommandBufferLocked(_ commandBuffer: MTLCommandBuffer) -> Bool {
        guard commandBuffer.status == .notEnqueued else { return false }
        let identity = ObjectIdentifier(commandBuffer)
        if let current = commandBufferRecords[identity] {
            return current.buffer === commandBuffer
        }
        guard nextCommandBufferObservationID < UInt64.max else { return false }
        nextCommandBufferObservationID += 1
        let observationID = nextCommandBufferObservationID
        commandBufferRecords[identity] = .init(
            observationID: observationID,
            buffer: commandBuffer,
            terminalStatus: nil
        )
        commandBuffer.addCompletedHandler { [self] buffer in
            let status: SceneGraphExecutionGPUCompletionStatus =
                buffer.status == .completed && buffer.error == nil
                    ? .completed : .failed
            // Metal may invoke this block while an unsubmitted buffer is
            // being destroyed. Carry only the immutable registration identity.
            Task { @MainActor [self] in
                self.completeCommandBuffer(identity: identity, observationID: observationID, status: status)
            }
        }
        return true
    }

    /// All ledgers in one authored frame are required to share one buffer. The
    /// aggregate fallback keeps every candidate pinned if corrupted state ever
    /// exposes more than one in-flight buffer. A `.notEnqueued` buffer is owned
    /// by the current synchronous render call and is abandoned when sealing
    /// fails; only an already-submitted buffer may defer terminal release.
    func failActiveFrameRespectingGPUOwnershipLocked(
        reason: String
    ) -> Emission {
        frameRequiresDrop = true
        cancelPreparedSceneColorLocked()
        var emission = Emission()
        let identities = activeTransactions
        let bufferIdentities = Set(identities.compactMap {
            activeByID[$0].map { ObjectIdentifier($0.commandBuffer) }
        })
        var pendingBuffers = Set<ObjectIdentifier>()
        for identity in bufferIdentities {
            guard let record = commandBufferRecords[identity] else {
                let buffer = identities.compactMap { activeByID[$0] }
                    .first { ObjectIdentifier($0.commandBuffer) == identity }?
                    .commandBuffer
                if let buffer, buffer.status != .notEnqueued,
                   buffer.status != .completed, buffer.status != .error {
                    terminalFailureReason = "command-buffer-observer-missing"
                    pendingBuffers.insert(identity)
                }
                continue
            }
            if record.terminalStatus == nil,
               record.buffer.status != .notEnqueued,
               record.buffer.status != .completed,
               record.buffer.status != .error {
                pendingBuffers.insert(identity)
            }
        }

        if pendingBuffers.isEmpty {
            for identity in identities {
                let bufferID = activeByID[identity].map {
                    ObjectIdentifier($0.commandBuffer)
                }
                let gpu = bufferID.flatMap {
                    commandBufferRecords[$0]?.terminalStatus
                } == .failed ? SceneGraphExecutionGPUCompletionStatus.failed : nil
                emission.append(terminalizeLedgerLocked(
                    identity,
                    as: .failed(reasonCode: reason, gpu: gpu)
                ))
            }
        } else {
            let submissionID: UInt64
            if nextSubmissionID < UInt64.max {
                nextSubmissionID += 1
                submissionID = nextSubmissionID
            } else {
                terminalFailureReason = "submission-id-overflow"
#if DEBUG
                emission.diagnostics.append("submission-id-overflow")
#endif

                submissionID = .max
            }
            for identity in identities {
                activeByID[identity]?.phase = .sealed
                activeByID[identity]?.submissionID = submissionID
            }
            pendingSubmissions.append(.init(
                identity: submissionID,
                ledgerIDs: identities,
                commandBufferIdentities: pendingBuffers,
                finalTails: committedTails,
                gpuStatus: nil,
                cancellationReason: reason,
                retiredHistoryPins: []
            ))
        }

        if frameSealed {
            for index in pendingSubmissions.indices
            where pendingSubmissions[index].cancellationReason == nil {
                pendingSubmissions[index].cancellationReason = reason
            }
        }
        activeTransactions.removeAll(keepingCapacity: true)
        preparedLedgerByLayerID.removeAll(keepingCapacity: true)
        framePreparationComplete = false
        restoreScheduledTailsLocked()
        invalidateEpochLocked()
        pruneCommandBufferRecordsLocked()
#if DEBUG
        emission.diagnostics.append(reason)
#endif

        return emission
    }

    /// Consumes the prepared terminal Program rather than claiming that its
    /// internal graph texture was sampled by the main compositor.
    func drawTerminalMaterialReplay(
        _ ticket: Bridge.ExecutionTicket,
        mainPass: SceneMainPassEncoder
    ) -> Bridge.TerminalMaterialReplayOutcome {
        lock.lock()
        func fail(_ reason: String) -> Bridge.TerminalMaterialReplayOutcome {
            var emission = Emission()
            if frameIsActive {
                frameFailures += 1
                emission = failActiveFrameLocked(reason: reason)
            }
            lock.unlock()
            emit(emission)
            return .failed(reasonCode: reason)
        }
        guard terminalFailureReason == nil, frameIsActive,
              framePreparationComplete, !frameSealed, !frameRequiresDrop,
              frameFailure == nil, ticket.epoch == executionEpoch,
              var ledger = activeByID[ticket.identity],
              ledger.epoch == ticket.epoch,
              activeTransactions.contains(ticket.identity) else {
            return fail("terminal-material-replay-ticket-missing")
        }
        guard !ledger.ticketConsumed else {
            return fail("terminal-material-replay-ticket-reused")
        }
        guard ledger.claimConsumed, ledger.phase == .encoded,
              ledger.candidateTails != nil,
              ticket.finalTextureIdentity == ObjectIdentifier(ledger.prepared.finalTexture),
              ticket.finalContent == ledger.prepared.compositionContent,
              ticket.placementTailEffect == ledger.prepared.placementTailEffect,
              ticket.hasTerminalMaterialReplay == (ledger.prepared.terminalMaterialReplay != nil),
              ticket.terminalReplayBlendMode == ledger.prepared.terminalMaterialReplay?.role.terminalReplayBlendMode,
              ticket.terminalReadsCurrentAttachment == (ledger.prepared.terminalMaterialReplay?.role.readsCurrentAttachment == true) else {
            return fail("terminal-material-replay-ticket-mismatch")
        }
        guard ticket.hasTerminalMaterialReplay else {
            lock.unlock()
            return .notApplicable
        }
        // Local passthrough diagnostics do not revoke a prepared terminal draw.
        // The graph owner already preserves its input across failed suffix stages.
        guard let executor,
              capabilities.resolve(ledger.capabilityToken)?.supportsTerminalMaterialReplay == true,
              (ticket.finalContent == .color(.resolved(.opaque))
                || ticket.finalContent == .color(.resolved(.premultipliedAlpha))
                || ticket.finalContent == .color(.resolved(.straightAlpha))),
              ticket.consumesExternalPrimaryDependency
                == !ledger.preparedDependencyEffects.isEmpty,
              ledger.commandBuffer.status == .notEnqueued,
              mainPass.belongs(to: ledger.commandBuffer) else {
            return fail("terminal-material-replay-target-rejected")
        }
        // Claim the one-shot receipt before appending commands. Encoding
        // failure drops this frame; the compositor must not paint a fallback
        // over a potentially partial main-target write.
        ledger.ticketConsumed = true
        activeByID[ticket.identity] = ledger
        guard executor.encodeTerminalReplay(
            ledger.prepared,
            mainPass: mainPass,
            commandBuffer: ledger.commandBuffer
        ) else {
            return fail("terminal-material-replay-encode-failed")
        }
        ledger.outputConsumed = true
        ledger.compositorConsumed = true
        ledger.phase = .outputConsumed
        activeByID[ticket.identity] = ledger
        scheduledTails = ledger.candidateTails ?? scheduledTails
        lock.unlock()
        return .consumed
    }

    func markComposite(
        _ ticket: Bridge.ExecutionTicket,
        texture: MTLTexture,
        consumed: Bool
    ) -> Bridge.CompositeOutcome {
        markFinalOutput(
            ticket,
            texture: texture,
            consumed: consumed,
            compositor: true,
            reasonPrefix: "final-composite"
        )
    }

    func markNamedPublication(
        _ ticket: Bridge.ExecutionTicket,
        texture: MTLTexture,
        published: Bool
    ) -> Bridge.CompositeOutcome {
        markFinalOutput(
            ticket,
            texture: texture,
            consumed: published,
            compositor: false,
            reasonPrefix: "named-publication"
        )
    }

    func markOutputReady(
        _ ticket: Bridge.ExecutionTicket,
        texture: MTLTexture
    ) -> Bridge.CompositeOutcome {
        guard case let .color(.resolved(representation)) = ticket.finalContent,
              representation != .independentAlphaSignal else {
            return .failed(reasonCode: "offscreen-output-color-unavailable")
        }
        return markFinalOutput(ticket, texture: texture, consumed: true,
            compositor: false, reasonPrefix: "offscreen-output")
    }

    /// Terminates one already encoded named-provider transaction without
    /// publishing its candidate output or advancing its history.  The encoded
    /// resources remain pinned through the shared command-buffer completion,
    /// while later independent transactions are rebased on the last scheduled
    /// tails.  This is the post-encode counterpart of the prepared dependency
    /// rejection path and is intentionally restricted to the typed ordinary
    /// named-publication miss.
    func discardNamedPublicationOutputLocally(
        _ ticket: Bridge.ExecutionTicket,
        texture: MTLTexture,
        reasonCode: String
    ) -> Bridge.CompositeOutcome {
        guard reasonCode == "named-provider-publication-unavailable" else {
            return .failed(reasonCode: "named-publication-local-reason-rejected")
        }
#if DEBUG
        var diagnostic: String?
#endif
        lock.lock()
        guard terminalFailureReason == nil, frameIsActive,
              framePreparationComplete, !frameRequiresDrop,
              frameFailure == nil,
              let ledgerIndex = activeTransactions.firstIndex(
                  of: ticket.identity
              ),
              var ledger = activeByID[ticket.identity],
              ledger.epoch == ticket.epoch,
              ledger.phase == .encoded,
              !ledger.ticketConsumed,
              !ticket.hasTerminalMaterialReplay,
              ledger.prepared.terminalMaterialReplay == nil,
              ticket.finalTextureIdentity == ObjectIdentifier(texture),
              texture === ledger.prepared.finalTexture,
              ledger.candidateTails != nil,
              ledger.commandBuffer.status == .notEnqueued,
              frameLocalFallbacks[ledger.layerID] == nil,
              activeTransactions[..<ledgerIndex].allSatisfy({
                  activeByID[$0]?.phase == .outputConsumed
              }),
              activeTransactions[
                  activeTransactions.index(after: ledgerIndex)...
              ].allSatisfy({
                  activeByID[$0]?.phase == .allocationCommitted
              }) else {
            lock.unlock()
            return .failed(
                reasonCode: "named-publication-local-discard-rejected"
            )
        }

        let successorIDs = Array(
            activeTransactions[
                activeTransactions.index(after: ledgerIndex)...
            ]
        )
        var rebasedTails = scheduledTails
        var rebasedByIdentity: [UInt64: [Graph.EffectKey: Tail]] = [:]
        for successorID in successorIDs {
            guard let successor = activeByID[successorID],
                  let blueprint = successor.blueprint,
                  let commit = successor.commit else {
                lock.unlock()
                return .failed(
                    reasonCode: "named-publication-successor-rebase-rejected"
                )
            }
            rebasedTails = committedCandidateTailsLocked(
                blueprint: blueprint,
                startingAt: rebasedTails,
                commit: commit,
                prepared: successor.prepared
            )
            guard tailsAreValid(rebasedTails) else {
                lock.unlock()
                return .failed(
                    reasonCode: "named-publication-successor-tail-rejected"
                )
            }
            rebasedByIdentity[successorID] = rebasedTails
        }

        ledger.ticketConsumed = true
        ledger.outputConsumed = true
        ledger.compositorConsumed = false
        ledger.localOutputFailureReasonCode = reasonCode
        ledger.phase = .outputConsumed
        activeByID[ticket.identity] = ledger
        preparedLedgerByLayerID.removeValue(forKey: ledger.layerID)
        frameLocalFallbacks[ledger.layerID] = reasonCode
        for successorID in successorIDs {
            activeByID[successorID]?.candidateTails =
                rebasedByIdentity[successorID]
        }
#if DEBUG
        diagnostic = "named-publication-local-discard layer=\(ledger.layerID)"
            + " reason=\(reasonCode)"
#endif
        lock.unlock()
#if DEBUG
        if let diagnostic { logSink(diagnostic) }
#endif
        return .consumed
    }

    private func markFinalOutput(
        _ ticket: Bridge.ExecutionTicket,
        texture: MTLTexture,
        consumed: Bool,
        compositor: Bool,
        reasonPrefix: String
    ) -> Bridge.CompositeOutcome {
        var emission = Emission()
        lock.lock()
        guard ticket.epoch == executionEpoch,
              var ledger = activeByID[ticket.identity],
              ledger.epoch == ticket.epoch,
              activeTransactions.contains(ticket.identity) else {
            let reason = "\(reasonPrefix)-ticket-missing"
            if frameIsActive {
                frameFailures += 1
                emission = failActiveFrameLocked(reason: reason)
            }
            lock.unlock()
            emit(emission)
            return .failed(reasonCode: reason)
        }
        let completesOffscreenOutput = compositor && ledger.ticketConsumed
            && ledger.phase == .outputConsumed && !ledger.compositorConsumed
            && ledger.localOutputFailureReasonCode == nil
        guard !ledger.ticketConsumed || completesOffscreenOutput else {
            let reason = "\(reasonPrefix)-ticket-reused"
            frameFailures += 1
            emission = failActiveFrameLocked(reason: reason)
            lock.unlock()
            emit(emission)
            return .failed(reasonCode: reason)
        }
        guard !ticket.hasTerminalMaterialReplay,
              ledger.prepared.terminalMaterialReplay == nil else {
            let reason = "\(reasonPrefix)-terminal-replay-receipt-required"
            frameFailures += 1
            emission = failActiveFrameLocked(reason: reason)
            lock.unlock()
            emit(emission)
            return .failed(reasonCode: reason)
        }
        ledger.ticketConsumed = true
        activeByID[ticket.identity] = ledger
        guard ticket.finalTextureIdentity == ObjectIdentifier(texture),
              texture === ledger.prepared.finalTexture,
              (ledger.phase == .encoded || completesOffscreenOutput),
              ledger.candidateTails != nil else {
            let reason = "\(reasonPrefix)-texture-mismatch"
            frameFailures += 1
            emission = failActiveFrameLocked(reason: reason)
            lock.unlock()
            emit(emission)
            return .failed(reasonCode: reason)
        }
        guard consumed, ledger.commandBuffer.status == .notEnqueued else {
            let reason = consumed
                ? "transaction-armed-after-submit"
                : "\(reasonPrefix)-failed"
            frameFailures += 1
            emission = failActiveFrameLocked(reason: reason)
            lock.unlock()
            emit(emission)
            return .failed(reasonCode: reason)
        }
        ledger.outputConsumed = true
        ledger.compositorConsumed = compositor
        ledger.phase = .outputConsumed
        activeByID[ticket.identity] = ledger
        // Named supply already advanced this ledger's history. A later authored
        // composite must not replace tails containing its executed successors.
        if !completesOffscreenOutput {
            scheduledTails = ledger.candidateTails ?? scheduledTails
        }
        lock.unlock()
        return .consumed
    }

    @discardableResult
    func sealFrame(on commandBuffer: MTLCommandBuffer) -> Bool {
        var emission = Emission()
        lock.lock()
#if DEBUG
        if frameIsActive, let frameIndex = debugRejectFrameOnce,
           frame?.frameIndex == frameIndex,
           commandBuffer.status == .notEnqueued {
            debugRejectFrameOnce = nil
            debugFrameRecoveryProbe = (frameIndex, "retry")
            frameFailures += 1
            emission = failActiveFrameLocked(reason: "debug-evidence-frame-seal-rejected")
            lock.unlock()
            emit(emission)
            logSink("MWX DEBUG SCENE: phase=frame-seal-fault state=rejected frame=\(frameIndex) submitted=false")
            return false
        }
#endif
#if DEBUG
        let recordsDebugRecovery = debugFrameRecoveryProbe?.frameIndex == frame?.frameIndex
            && debugFrameRecoveryProbe != nil
#endif
        guard frameIsActive, terminalFailureReason == nil,
              frameFailure == nil, frameFailures == 0,
              !frameRequiresDrop else {
            if frameIsActive, !activeTransactions.isEmpty {
                emission = failActiveFrameLocked(
                    reason: "frame-invalidated-before-seal"
                )
            }
            lock.unlock()
            emit(emission)
            return false
        }
        guard submissionQueueAcceptsFrameLocked(),
              commandBuffer.status == .notEnqueued else {
            frameFailures += 1
            emission = failActiveFrameLocked(
                reason: "frame-seal-invariant-failed"
            )
            lock.unlock()
            emit(emission)
            return false
        }
        guard !activeTransactions.isEmpty || preparedSceneColor != nil || preparedDisplayScratch != nil else {
            frameSealed = true
            lock.unlock()
#if DEBUG
            if recordsDebugRecovery { debugObserveRejectedFrameRecovery(on: commandBuffer) }
#endif
            return true
        }
        let commandBufferIdentity = ObjectIdentifier(commandBuffer)
        guard preparedDisplayScratch.map({ $0.commandBufferID == commandBufferIdentity }) != false,
              preparedSceneColor.map({ $0.commandBufferID == commandBufferIdentity && $0.terminalOutputMarked }) != false,
              let observedBuffer = commandBufferRecords[commandBufferIdentity],
              observedBuffer.buffer === commandBuffer,
              activeTransactions.allSatisfy({ identity in
            guard let ledger = activeByID[identity],
                  let blueprint = ledger.blueprint else { return false }
            return ledger.phase == .outputConsumed
                && ledger.commandBuffer === commandBuffer
                && Set(blueprint.mappingGenerations.keys)
                    == Set(ledger.prepared.stages.map(\.effect))
        }), tailsAreValid(scheduledTails) else {
            frameFailures += 1
            emission = failActiveFrameLocked(
                reason: "frame-success-blueprint-rejected"
            )
            lock.unlock()
            emit(emission)
            return false
        }
        guard nextSubmissionID < UInt64.max else {
            frameFailures += 1
            terminalFailureReason = "submission-id-overflow"
            emission = failActiveFrameLocked(reason: "submission-id-overflow")
            lock.unlock()
            emit(emission)
            return false
        }
        nextSubmissionID += 1
        let submissionID = nextSubmissionID
        let ledgerIDs = activeTransactions
        for identity in ledgerIDs {
            activeByID[identity]?.phase = .sealed
            activeByID[identity]?.submissionID = submissionID
        }
        pendingSubmissions.append(.init(
            identity: submissionID,
            ledgerIDs: ledgerIDs,
            commandBufferIdentities: [commandBufferIdentity],
            finalTails: scheduledTails,
            gpuStatus: nil,
            cancellationReason: nil,
            retiredHistoryPins: [],
            sceneColor: preparedSceneColor,
            displayScratchPin: preparedDisplayScratch?.pin,
            namedGraphOutputs: preparedNamedGraphOutputs
        ))
        preparedSceneColor = nil
        preparedDisplayScratch = nil
        preparedNamedGraphOutputs.removeAll(keepingCapacity: true)
        activeTransactions.removeAll(keepingCapacity: true)
        frameSealed = true
        lock.unlock()
#if DEBUG
        if recordsDebugRecovery { debugObserveRejectedFrameRecovery(on: commandBuffer) }
#endif
        return true
    }
#if DEBUG
    private func debugObserveRejectedFrameRecovery(on commandBuffer: MTLCommandBuffer) {
        lock.lock()
        guard frameIsActive, frameSealed,
              let probe = debugFrameRecoveryProbe,
              frame?.frameIndex == probe.frameIndex else {
            lock.unlock()
            return
        }
        debugFrameRecoveryProbe = probe.phase == "retry" && probe.frameIndex < UInt64.max
            ? (probe.frameIndex + 1, "next-frame") : nil
        lock.unlock()
        logSink("MWX DEBUG SCENE: phase=frame-seal-fault state=\(probe.phase)-sealed frame=\(probe.frameIndex)")
        commandBuffer.addCompletedHandler { [logSink] buffer in
            logSink("MWX DEBUG SCENE: phase=frame-seal-fault state=\(probe.phase)-completed frame=\(probe.frameIndex) gpu=\(buffer.status == .completed ? "completed" : "failed")")
        }
    }
#endif
}

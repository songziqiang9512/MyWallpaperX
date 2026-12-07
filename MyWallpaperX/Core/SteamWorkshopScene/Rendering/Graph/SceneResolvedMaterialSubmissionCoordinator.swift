import Foundation
import Metal

/// Owns the atomic boundary from a prepared graph candidate through GPU
/// completion. Only the terminalizer removes a prepared ledger.
nonisolated final class SceneResolvedMaterialSubmissionCoordinator: @unchecked Sendable {
    typealias Bridge = SceneResolvedMaterialRuntimeBridge
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias State = SceneGraphExecutionState
    typealias LogSink = Bridge.LogSink
    typealias Commit = ScenePreparedPersistentGraphTargets.Commit

    static let maximumTransactionsPerSubmission = 1_024
    static let maximumPendingSubmissions =
        SceneResolvedMaterialInFlightCapacity.maximumSubmissions
    nonisolated struct Tail {
        let state: State
        /// Exactly the readable history closure; pair and scratch resources
        /// never survive GPU completion in a tail.
        let persistentResources: [Graph.TextureIdentity: SceneFrameTextureResource]
        let historyPin: SceneGraphRenderTargetResidencyPin?
        let mappingGeneration: UInt64
    }

    nonisolated struct CandidateBlueprint {
        let states: [Graph.EffectKey: State]
        let resources: [
            Graph.EffectKey: [Graph.TextureIdentity: SceneFrameTextureResource]
        ]
        let mappingGenerations: [Graph.EffectKey: UInt64]
#if DEBUG
        var resetReasons: [Graph.EffectKey: SceneGraphExecutionResetReason] = [:]
#endif
    }

    nonisolated enum LedgerPhase: Int {
        case prepared, allocationCommitted, encoded, outputConsumed, sealed
    }

    nonisolated struct PreparationContext {
        let request: Bridge.FramePreparationRequest
        let targets: ScenePreparedPersistentGraphTargets
        let previousTails: [Graph.EffectKey: Tail]
        let pool: SceneOffscreenTexturePool
        let executionTrace: SceneEffectExecutionFrameTrace?
    }

    nonisolated struct PreparedLedger {
        let identity, epoch, frameIndex: UInt64
        let layerID: Int
        let capabilityToken:
            SceneResolvedMaterialExecutionCapabilityCatalog.Token
        var prepared: SceneResolvedMaterialGraphExecutor.PreparedGraph
        let sourceTextureUse: SceneTextureUse.Binding?
        var preparedDependencyEffects: [SceneDependencyEffectInput]
        let preparedDependencyUnavailability:
            Bridge.FrameInputs.DependencyUnavailability?
        let commandBuffer: MTLCommandBuffer
        let committedBaseTails: [Graph.EffectKey: Tail]
        var preparationContext: PreparationContext?
        var blueprint: CandidateBlueprint?
        var candidateTails: [Graph.EffectKey: Tail]?
        var commit: Commit?
        var phase: LedgerPhase = .prepared
        var claimConsumed = false
        var ticketConsumed = false
        var outputConsumed = false
        var compositorConsumed = false
        var localOutputFailureReasonCode: String?
        var submissionID: UInt64?
    }

    nonisolated struct PendingSubmission {
        let identity: UInt64
        let ledgerIDs: [UInt64]
        let commandBufferIdentities: Set<ObjectIdentifier>
        var finalTails: [Graph.EffectKey: Tail]
        var gpuStatus: SceneGraphExecutionGPUCompletionStatus?
        var cancellationReason: String?
        var retiredHistoryPins: [SceneGraphRenderTargetResidencyPin]
        var sceneColor: SceneColorReservation? = nil
        var displayScratchPin: SceneGraphRenderTargetResidencyPin? = nil
        var namedGraphOutputs: [Int: SceneNamedGraphOutput] = [:]
    }

    nonisolated struct CommandBufferRecord {
        let observationID: UInt64
        let sourceObservationID = UUID()
        let buffer: MTLCommandBuffer
        var terminalStatus: SceneGraphExecutionGPUCompletionStatus?
    }

    nonisolated struct Emission {
        var reflectionSnapshotPublications: [() -> Void] = []
#if DEBUG
        var observations: [SceneGraphExecutionObservation] = []
        var diagnostics: [String] = []
#endif

        mutating func append(_ other: Self) {
            reflectionSnapshotPublications.append(contentsOf: other.reflectionSnapshotPublications)
#if DEBUG
            observations.append(contentsOf: other.observations)
            diagnostics.append(contentsOf: other.diagnostics)

        #endif
        }
    }

    let executor: SceneResolvedMaterialGraphExecutor?
    let capabilities: SceneResolvedMaterialExecutionCapabilityCatalog
    /// M2.3 Patch C：ClaimedExecution 按 token 缓存。catalog init 后零
    /// mutation、整体替换，token 内嵌 ownerID——缓存随 coordinator 实例
    /// 生存即正确，无失效需求。独立锁：resolvedClaim 公共路径不在
    /// coordinator 主锁内。
    let claimExecutionCacheLock = NSLock()
    var claimExecutionByToken: [SceneResolvedMaterialExecutionCapabilityCatalog.Token: Bridge.ClaimedExecution] = [:]
#if DEBUG
    let telemetry: SceneGraphExecutionTelemetry?
#endif
#if DEBUG
    let logSink: LogSink
#else
    var logSink: LogSink { { _ in } }
#endif
#if DEBUG
    let capturesExecutionObservations: Bool
#else
    var capturesExecutionObservations: Bool { false }
#endif
    let lock = NSLock()
    /// Scopes transaction and allocation counters to this coordinator lifetime.
    /// It is deliberately independent from replaceable physical texture pools.
    let runtimeInstanceIdentity = UUID().uuidString.lowercased()

    var frame: SceneResolvedMaterialFrameSnapshot?
    var frameFailure: SceneResolvedMaterialFailure?
    var frameIsActive = false
    var frameSealed = false
    var frameRequiresDrop = false
    var frameWaitsForPendingSubmission = false
    var completedSceneColor: CompletedSceneColor?
    var preparedSceneColor: SceneColorReservation?
    var preparedDisplayScratch: (commandBufferID: ObjectIdentifier, pin: SceneGraphRenderTargetResidencyPin)?
    var completedNamedGraphOutputs: [Int: SceneNamedGraphOutput] = [:]
    var preparedNamedGraphOutputs: [Int: SceneNamedGraphOutput] = [:]
    var committedTails: [Graph.EffectKey: Tail] = [:]
    var scheduledTails: [Graph.EffectKey: Tail] = [:]
    var activeByID: [UInt64: PreparedLedger] = [:]
    /// Ordered ledgers belonging to the currently open command-buffer frame.
    var activeTransactions: [UInt64] = []
    var preparedLedgerByLayerID: [Int: UInt64] = [:]
    var frameLocalFallbacks: [Int: String] = [:]
    var framePreparationComplete = false
    var pendingSubmissions: [PendingSubmission] = []
    var frameAdmissionWake: (() -> Void)?
    var commandBufferRecords: [ObjectIdentifier: CommandBufferRecord] = [:]
    var nextTransactionID: UInt64 = 0
    var nextSubmissionID: UInt64 = 0
    // Never reset: a cancelled buffer's callback may arrive after reuse.
    var nextCommandBufferObservationID: UInt64 = 0
    var executionEpoch: UInt64 = 1
    var effectGeneration: UInt64 = 1
    var resetGeneration: UInt64 = 1
#if DEBUG
    var resetReasonByGeneration: [UInt64: SceneGraphExecutionResetReason] = [:]
#endif
    var terminalFailureReason: String?
    var frameClaimed = 0
    var frameEncoded = 0
    var frameFailures = 0
    var frameDeferred = 0
    var lastReportSignature: String?
    var lastLocalFallbackSignature: String?
#if DEBUG
    // Evidence-only, surface-scoped and consumed before returning failure so
    // retrying the same host frame index cannot inject indefinitely.
    var debugRejectFrameOnce: UInt64? = {
        guard ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-evidence-dir"),
              let raw = ProcessInfo.processInfo.environment["MWX_SCENE_DEBUG_REJECT_FRAME_ONCE"],
              let frameIndex = UInt64(raw) else { return nil }
        return frameIndex
    }()
    var debugFrameRecoveryProbe: (frameIndex: UInt64, phase: String)?
#endif

    init(
        device: MTLDevice,
        capabilities: SceneResolvedMaterialExecutionCapabilityCatalog,
        terminalSamples: Int = 1,
        capturesExecutionObservations: Bool = true,
        logSink: @escaping LogSink
    ) {
        self.capabilities = capabilities
        executor = .init(
            device: device,
            capabilities: capabilities,
            terminalSamples: terminalSamples,
            capturesExecutionDiagnostics: capturesExecutionObservations
        )
#if DEBUG
        telemetry = capturesExecutionObservations
            ? .init(logSink: logSink)
            : nil
#endif
#if DEBUG
        self.logSink = logSink
        self.capturesExecutionObservations = capturesExecutionObservations
#endif
    }

    func installFrameLocalFallbacks(_ fallbacks: [Int: String]) -> Bool {
        let allowedReasons: Set<String> = [
            "function-invocation-unknown-effect",
            "function-invocation-unknown-function",
            "frame-target-plan-rejected",
            "frame-target-plan-unsupported-target-descriptor",
            "layer-source-not-ready",
        ]
        var diagnostic: String?
        lock.lock()
        guard frameIsActive, let frame, !framePreparationComplete,
              !frameRequiresDrop, frameFailure == nil,
              frameLocalFallbacks.isEmpty,
              fallbacks.allSatisfy({ layerID, reasonCode in
                  guard let claim = capabilities.claim(layerID: layerID),
                        capabilities.resolve(claim.token) != nil else { return false }
                  return allowedReasons.contains(reasonCode)
              }) else {
            lock.unlock()
            return false
        }
        frameLocalFallbacks = fallbacks
        if capturesExecutionObservations {
            let entries = fallbacks.keys.sorted().compactMap { layerID in
                fallbacks[layerID].map { "\(layerID):\($0)" }
            }.joined(separator: ",")
            let signature = "count=\(fallbacks.count) entries=\(entries)"
            if !fallbacks.isEmpty, signature != lastLocalFallbackSignature {
                lastLocalFallbackSignature = signature
                diagnostic = "layer-local-fallback \(signature)"
                    + " frame=\(frame.frameIndex)"
            }
        }
        lock.unlock()
        if let diagnostic {
#if DEBUG
            logSink(
                "MWX DEBUG SCENE: schema=1 axis=graph-execution diagnostic=\(diagnostic)"
            )
#endif

        }
        return true
    }

    /// A rollback suffix keeps every predecessor allocation pinned until all
    /// dependent command buffers reach a terminal callback. No new frame may
    /// derive state from that suffix even when nominal capacity remains.
    func submissionQueueAcceptsFrameLocked() -> Bool {
        !pendingSubmissions.contains(where: { $0.sceneColor?.intent == .persistence || !$0.namedGraphOutputs.isEmpty })
            && pendingSubmissions.count < Self.maximumPendingSubmissions
            && pendingSubmissions.allSatisfy {
                $0.cancellationReason == nil && $0.finalTails.isEmpty
            }
    }

    func restoreScheduledTailsLocked() {
        scheduledTails = pendingSubmissions.last(where: {
            $0.cancellationReason == nil
        })?.finalTails ?? committedTails
    }

    func prepareFrame(
        _ requests: [Bridge.FramePreparationRequest],
        pool: SceneOffscreenTexturePool?,
        commandBuffer: MTLCommandBuffer,
        resourceBundle: SceneResolvedMaterialFrameResourceBundle? = nil,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil,
        executionTrace: SceneEffectExecutionFrameTrace? = nil
    ) -> Bridge.FramePreparationResult {
        // Move ownership before locking. A later bundle cancel or second take
        // cannot cancel the possession executing this frame preparation.
        let resourcePossession = resourceBundle?.take()
        defer { resourcePossession?.admission.cancel() }
        var emission = Emission()
        lock.lock()
        guard terminalFailureReason == nil, frameIsActive,
              !frameRequiresDrop, !frameWaitsForPendingSubmission,
              frameFailure == nil, let frame,
              !framePreparationComplete,
              activeTransactions.isEmpty,
              preparedLedgerByLayerID.isEmpty else {
            let reason = terminalFailureReason ?? (frameRequiresDrop
                ? "frame-command-buffer-invalidated" : "frame-envelope-invalid")
            emission = framePreparationFailureLocked([], reason: reason)
            lock.unlock()
            emit(emission)
            return .rejected(reasonCode: reason)
        }
        guard resourceBundle == nil || resourcePossession?.isValidForFramePreparation(
            coordinator: self, frame: frame, plans: requests.map(\.targetPlan),
            pool: pool, commandBuffer: commandBuffer) == true else {
            let reason = "frame-resource-bundle-mismatch"
            emission = framePreparationFailureLocked([], reason: reason)
            lock.unlock()
            emit(emission)
            return .rejected(reasonCode: reason)
        }
        guard commandBuffer.status == .notEnqueued,
              requests.count <= Self.maximumTransactionsPerSubmission,
              Set(requests.map { $0.claim.layerID }).count == requests.count,
              Set(requests.map { $0.claim.token }).count == requests.count,
              nextTransactionID <= UInt64.max - UInt64(requests.count) else {
            let reason = commandBuffer.status == .notEnqueued
                ? "frame-preparation-capacity" : "transaction-armed-after-submit"
            emission = framePreparationFailureLocked([], reason: reason)
            lock.unlock()
            emit(emission)
            return .rejected(reasonCode: reason)
        }
        guard !requests.isEmpty else {
            framePreparationComplete = true
            lock.unlock()
            return .ready
        }
        guard let executor, let pool else {
            let reason = executor == nil
                ? "graph-executor-unavailable" : "frame-target-pool-unavailable"
            emission = framePreparationFailureLocked([], reason: reason)
            lock.unlock()
            emit(emission)
            return .rejected(reasonCode: reason)
        }
        guard observeCommandBufferLocked(commandBuffer) else {
            let reason = "command-buffer-observer-install-rejected"
            emission = framePreparationFailureLocked([], reason: reason)
            lock.unlock()
            emit(emission)
            return .rejected(reasonCode: reason)
        }
#if DEBUG
        if let observation = commandBufferRecords[ObjectIdentifier(commandBuffer)] {
            SceneGPUStageTimestampHook.coordinator(commandBuffer,
                ownerIdentity: UInt(bitPattern: ObjectIdentifier(self)),
                observationID: observation.observationID, resetGeneration: resetGeneration,
                effectGeneration: effectGeneration,
                executionEpoch: executionEpoch,
                frameEpoch: frame.textureRegistrySnapshot.frameEpoch)
        }
#endif

        guard requests.allSatisfy({ request in
            let claim = request.claim
            guard request.targetPlan.token == claim.token,
                  request.targetPlan.allocation.graphPlan.key.layerID
                    == claim.layerID,
                  let capability = capabilities.resolve(claim.token),
                  capability.layerID == claim.layerID,
                  capability.pairPlan.layerID == claim.layerID,
                  capability.effectSubjectsAreConserved,
                  (claim.dependencyOwnership.isAggregate
                    ? request.frameInputs.dependencyUnavailability == nil
                        && dependencyEffectsReservationMatches(
                            request.frameInputs.dependencyEffects,
                            ownership: claim.dependencyOwnership,
                            frameEpoch:
                                frame.textureRegistrySnapshot.frameEpoch
                        )
                    : request.frameInputs.dependencyEffects.count <= 1
                        && dependencyReservationMatches(
                            request.frameInputs.dependencyEffects.first,
                            unavailability:
                                request.frameInputs.dependencyUnavailability,
                            ownership: claim.dependencyOwnership
                        )), sceneBackgroundReservationMatches(
                      request.sceneBackgroundResource,
                      requirement: claim.sceneBackgroundRequirement,
                      frameEpoch: frame.textureRegistrySnapshot.frameEpoch
                  ) else { return false }
            return true
        }) else {
            let reason = "frame-preparation-request-ownership-mismatch"
            emission = framePreparationFailureLocked([], reason: reason)
            lock.unlock()
            emit(emission)
            return .rejected(reasonCode: reason)
        }
        let targetAllocations = requests.map { $0.targetPlan.allocation }
#if DEBUG
        performanceTelemetry?.beginStage("admit-target-pool")
#endif

        let preparedTargets: [ScenePreparedPersistentGraphTargets]
        if let resourcePossession {
            preparedTargets = resourcePossession.targets
        } else {
            switch pool.preflightPersistentGraphTargets(targetAllocations) {
            case .ready:
                break
            case .temporarilyBlocked:
                let reason = "frame-target-plan-temporarily-blocked"
                emission = framePreparationFailureLocked([], reason: reason)
                lock.unlock()
                emit(emission)
                return .rejected(reasonCode: reason)
            case let .rejected(reasonCode):
                emission = framePreparationFailureLocked([], reason: reasonCode)
                lock.unlock()
                emit(emission)
                return .rejected(reasonCode: reasonCode)
            }
            guard let allocated = pool.preparePreflightedPersistentGraphTargets(
                framePlans: targetAllocations
            ) else {
#if DEBUG
                performanceTelemetry?.endStage("admit-target-pool")
#endif

                let reason = "frame-target-plan-allocation-failed"
                emission = framePreparationFailureLocked([], reason: reason)
                lock.unlock()
                emit(emission)
                return .rejected(reasonCode: reason)
            }
            preparedTargets = allocated
        }

#if DEBUG
        performanceTelemetry?.endStage("admit-target-pool")
#endif

        var candidates: [PreparedFrameCandidate] = []
        var candidateInputIndices: [Int] = []
        var provisionalTails = scheduledTails
        var externallyConsumedProviderLayerIDs = Set<Int>()
        for request in requests {
            switch request.claim.dependencyOwnership {
            case let .externalPrimary(binding):
                externallyConsumedProviderLayerIDs.insert(binding.providerLayerID)
            case let .externalAggregate(aggregate):
                for binding in aggregate.bindings {
                    externallyConsumedProviderLayerIDs.insert(binding.providerLayerID)
                }
            default:
                break
            }
        }
        for index in requests.indices {
            let request = requests[index]
            let claim = request.claim
            let targets = preparedTargets[index]
            // Named targets keep their physical reservation. Direct graph
            // copies inherit provider content; geometry rerasterizes that
            // content into the reservation's PMA representation.
            var preparedDependencyEffects = request.frameInputs.dependencyEffects
            let preparedDependencyUnavailability =
                request.frameInputs.dependencyUnavailability
            switch claim.dependencyOwnership {
            case let .externalPrimary(binding):
                if let input = preparedDependencyEffects.first,
                   input.producerFrameEpoch != input.frameEpoch { break }
                let providerCandidates = candidates.filter {
                    $0.layerID == binding.providerLayerID
                }
                guard providerCandidates.count <= 1 else {
                    let reason = "prepared-provider-output-ambiguous"
                    emission = framePreparationFailureLocked(
                        candidates, reason: reason
                    )
                    lock.unlock()
                    emit(emission)
                    return .rejected(reasonCode: reason)
                }
                if preparedDependencyUnavailability != nil {
                    guard preparedDependencyEffects.isEmpty,
                          providerCandidates.isEmpty else {
                        let reason = "prepared-provider-unavailability-mismatch"
                        emission = framePreparationFailureLocked(
                            candidates, reason: reason
                        )
                        lock.unlock()
                        emit(emission)
                        return .rejected(reasonCode: reason)
                    }
                } else if let provider = providerCandidates.first {
                    guard preparedDependencyEffects.count == 1,
                          preparedDependencyEffects[0].providerLayerID
                              == provider.layerID else {
                        let reason = "prepared-provider-input-mismatch"
                        emission = framePreparationFailureLocked(
                            candidates, reason: reason
                        )
                        lock.unlock()
                        emit(emission)
                        return .rejected(reasonCode: reason)
                    }
                    if binding.kind != .geometryLayer {
                        preparedDependencyEffects[0] =
                            preparedDependencyEffects[0].withContent(
                                provider.prepared.finalResource.publication
                                    .candidate.content
                            )
                    }
                }
            case let .externalAggregate(aggregate):
                preparedDependencyEffects = preparedDependencyEffects.map { input in
                    guard input.producerFrameEpoch == input.frameEpoch,
                          let binding = aggregate.bindings.first(where: {
                        $0.slot == input.slot
                    }), binding.kind != .geometryLayer,
                          let provider = candidates.first(where: {
                        $0.layerID == input.providerLayerID
                    }) else { return input }
                    return input.withContent(
                        provider.prepared.finalResource.publication.candidate
                            .content
                    )
                }
            case .none, .graphInternal:
                break
            }
            let previousTails = Dictionary(uniqueKeysWithValues:
                claim.pairPlan.effects.compactMap { step in
                    provisionalTails[step.effect].map { (step.effect, $0) }
                })
            let preparationContext = PreparationContext(
                request: request, targets: targets, previousTails: previousTails,
                pool: pool, executionTrace: executionTrace
            )
#if DEBUG
            performanceTelemetry?.beginStage("admit-executor-prepare")
#endif

            let result = prepareGraph(
                preparationContext, dependencyEffects: preparedDependencyEffects,
                executor: executor, frame: frame, commandBuffer: commandBuffer
            )
#if DEBUG
            performanceTelemetry?.endStage("admit-executor-prepare")
#endif

            guard case let .success(prepared) = result else {
                let reason: String
                switch result {
                case let .failure(failure):
                    if failure == .graphStructureRejected {
                        reason = "graph-preflight-\(failure.rawValue)"
                            + "-layer-\(claim.layerID)"
                    } else {
                        reason = "graph-preflight-\(failure.rawValue)"
                    }
                    let hasCapturedMainSource: Bool
                    if case .capturedMainTargetTexture = claim.sourceRoute {
                        hasCapturedMainSource = true
                    } else {
                        hasCapturedMainSource = false
                    }
                    if failure.isColorContractVisualRejection,
                       hasCapturedMainSource,
                       claim.dependencyOwnership == .none,
                       !externallyConsumedProviderLayerIDs.contains(claim.layerID) {
                        let fallbackReason =
                            "captured-main-color-contract-unproven"
                        frameLocalFallbacks[claim.layerID] = fallbackReason
                        if capturesExecutionObservations {
                            let entries = frameLocalFallbacks.keys.sorted()
                                .compactMap { layerID in
                                    frameLocalFallbacks[layerID].map {
                                        "\(layerID):\($0)"
                                    }
                                }.joined(separator: ",")
                            let signature = "count=\(frameLocalFallbacks.count)"
                                + " entries=\(entries)"
                            if signature != lastLocalFallbackSignature {
                                lastLocalFallbackSignature = signature
#if DEBUG
                                emission.diagnostics.append(
                                    "layer-local-fallback \(signature)"
                                        + " frame=\(frame.frameIndex)"
                                        + " preflight=\(failure.rawValue)"
                                )
#endif

                            }
                        }
                        continue
                    }
                case .success:
                    reason = "graph-preflight-result-invariant"
                }
                emission = framePreparationFailureLocked(
                    candidates, reason: reason
                )
                lock.unlock()
                emit(emission)
                return .rejected(reasonCode: reason)
            }
            guard let blueprint = candidateBlueprintLocked(
                for: prepared,
                startingAt: previousTails
            ), candidateIsCommitReadyLocked(
                targets: targets,
                prepared: prepared,
                blueprint: blueprint
            ), let tails = provisionalCandidateTailsLocked(
                blueprint: blueprint,
                startingAt: provisionalTails,
                prepared: prepared
            ) else {
                let reason = "persistent-allocation-commit-rejected"
                emission = framePreparationFailureLocked(
                    candidates, reason: reason
                )
                lock.unlock()
                emit(emission)
                return .rejected(reasonCode: reason)
            }
            candidateInputIndices.append(index)
            candidates.append(.init(
                layerID: claim.layerID,
                capabilityToken: claim.token,
                prepared: prepared,
                sourceTextureUse: request.sourceTextureUse,
                preparedDependencyEffects: preparedDependencyEffects,
                preparedDependencyUnavailability:
                    preparedDependencyUnavailability,
                commandBuffer: commandBuffer,
                committedBaseTails: committedTails,
                preparationContext: preparedDependencyEffects.isEmpty ? nil : preparationContext,
                blueprint: blueprint,
                targets: targets
            ))
            provisionalTails = tails
        }

        // Observation only: splits the post-loop commit path out of
        // admit-prepare-frame so the remaining loop work can be located.
#if DEBUG
        performanceTelemetry?.beginStage("admit-frame-commit")
#endif

#if DEBUG
        defer { performanceTelemetry?.endStage("admit-frame-commit") }
#endif

        let commits: [Commit]
        if let resourcePossession {
            guard let committed = resourcePossession.admission.finalize(
                selectedInputIndices: candidateInputIndices,
                historyTokensByTarget: candidates.map { $0.prepared.historyTokensByEffect },
                discardedHistoryEffectsByTarget: candidates.map { candidate in
                    Set(candidate.prepared.stages.compactMap { stage in
                        stage.discardedPersistentTargetState ? stage.effect : nil
                    })
                }, commandBuffer: commandBuffer
            ) else {
                let reason = "persistent-allocation-commit-rejected"
                emission = framePreparationFailureLocked(candidates, reason: reason)
                lock.unlock()
                emit(emission)
                return .rejected(reasonCode: reason)
            }
            commits = committed
        } else if candidates.isEmpty {
            commits = []
        } else {
            guard let committed = pool.commitAndPinPersistentGraphTargets(
                candidates.map(\.targets),
                historyTokensByTarget: candidates.map {
                    $0.prepared.historyTokensByEffect
                },
                discardedHistoryEffectsByTarget: candidates.map { candidate in
                    Set(candidate.prepared.stages.compactMap { stage in
                        stage.discardedPersistentTargetState ? stage.effect : nil
                    })
                },
                commandBuffer: commandBuffer
            ) else {
                let reason = "persistent-allocation-commit-rejected"
                emission = framePreparationFailureLocked(
                    candidates, reason: reason
                )
                lock.unlock()
                emit(emission)
                return .rejected(reasonCode: reason)
            }
            commits = committed
        }

        let firstIdentity = nextTransactionID + 1
        nextTransactionID += UInt64(candidates.count)
        var candidateTails = scheduledTails
        for (offset, pair) in zip(candidates, commits).enumerated() {
            let (candidate, commit) = pair
            candidateTails = committedCandidateTailsLocked(
                blueprint: candidate.blueprint,
                startingAt: candidateTails,
                commit: commit,
                prepared: candidate.prepared
            )
            let identity = firstIdentity + UInt64(offset)
#if DEBUG
            if let executionTrace, executionTrace.isCompositionSelected {
                executionTrace.recordComposition(.init(kind: "graph-transaction", layerID: candidate.layerID,
                    access: "transaction-identity", outcome: "prepared",
                    details: ["runtimeInstanceIdentity": runtimeInstanceIdentity,
                        "transactionID": String(identity), "executionEpoch": String(executionEpoch)]))
            }
#endif
            activeByID[identity] = .init(
                identity: identity,
                epoch: executionEpoch,
                frameIndex: frame.frameIndex,
                layerID: candidate.layerID,
                capabilityToken: candidate.capabilityToken,
                prepared: candidate.prepared,
                sourceTextureUse: candidate.sourceTextureUse,
                preparedDependencyEffects: candidate.preparedDependencyEffects,
                preparedDependencyUnavailability:
                    candidate.preparedDependencyUnavailability,
                commandBuffer: candidate.commandBuffer,
                committedBaseTails: candidate.committedBaseTails,
                preparationContext: candidate.preparationContext,
                blueprint: candidate.blueprint,
                candidateTails: candidateTails,
                commit: commit,
                phase: .allocationCommitted
            )
            activeTransactions.append(identity)
            preparedLedgerByLayerID[candidate.layerID] = identity
        }
        framePreparationComplete = true
        lock.unlock()
        emit(emission)
        return .ready
    }

    func preparedOutputTexturesByLayerID() -> [Int: MTLTexture]? {
        lock.lock()
        defer { lock.unlock() }
        guard frameIsActive, framePreparationComplete,
              !frameRequiresDrop, frameFailure == nil else { return nil }
        var result: [Int: MTLTexture] = [:]
        for identity in activeTransactions {
            guard let ledger = activeByID[identity],
                  ledger.phase == .allocationCommitted else { return nil }
            // Keep the prefix private to its placement terminal.
            if ledger.prepared.placementTailEffect != nil { continue }
            guard result.updateValue(
                      ledger.prepared.finalTexture,
                      forKey: ledger.layerID
                  ) == nil else {
                return nil
            }
        }
        return result
    }

}

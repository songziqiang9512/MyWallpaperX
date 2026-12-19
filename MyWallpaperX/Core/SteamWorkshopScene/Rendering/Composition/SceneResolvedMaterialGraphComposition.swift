import Metal
import simd

nonisolated struct SceneResolvedMaterialFrameTargetPlan {
    let token: SceneResolvedMaterialExecutionCapabilityCatalog.Token
    let allocation: ScenePersistentGraphTargetFramePlan
    let consumesExternalPrimaryDependency: Bool
    var nextScreenCapture: Int?
    /// Resolved once during frame preflight from the prepared geometry source.
    /// Only transparent direct-draw products carry this compositor placement.
    let directDrawOutputModelViewProjection: simd_float4x4?
    let directDrawGeometry: SceneDirectDrawOutputGeometry.Resolved?

    init(
        token: SceneResolvedMaterialExecutionCapabilityCatalog.Token,
        allocation: ScenePersistentGraphTargetFramePlan,
        consumesExternalPrimaryDependency: Bool = false,
        directDrawOutputModelViewProjection: simd_float4x4? = nil,
        directDrawGeometry: SceneDirectDrawOutputGeometry.Resolved? = nil
    ) {
        self.token = token
        self.allocation = allocation
        self.consumesExternalPrimaryDependency =
            consumesExternalPrimaryDependency
        self.directDrawOutputModelViewProjection =
            directDrawGeometry?.outputModelViewProjection ?? directDrawOutputModelViewProjection
        self.directDrawGeometry = directDrawGeometry
    }
}

nonisolated extension SceneResolvedMaterialSubmissionCoordinator {
    // The next prepared transaction must be the next authored draw too. Both
    // outputs must overwrite the background, including the final blend.
    func forwardScreenColor(_ ticket: Bridge.ExecutionTicket, texture: MTLTexture,
                            main: MTLTexture, to layerID: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let id = preparedLedgerByLayerID[layerID], id == ticket.identity + 1,
              var next = activeByID[id], next.phase == .allocationCommitted,
              next.prepared.terminalMaterialReplay == nil,
              next.prepared.compositionContent == .color(.resolved(.opaque)),
              case var .resource(capture) = next.prepared.sourceCommand,
              capture.replaceScreenCapture(main: main, with: texture) else { return false }
        next.prepared.sourceCommand = capture.writtenTexture === texture ? nil : .resource(capture)
        activeByID[id] = next
        return true
    }
}

/// The compositor-facing claim handshake. Only a static `notMigrated` result may
/// remain unclaimed; every capability-owned failure stays closed.
nonisolated enum SceneResolvedMaterialGraphComposition {
    nonisolated enum FramePreflightResult {
        case ready(
            plans: [Int: SceneResolvedMaterialFrameTargetPlan],
            preparationSchedule: SceneDependencyRenderPlan.PreparationSchedule,
            localFallbacks: [Int: String],
            preferredPlans: [Int: SceneResolvedMaterialFrameTargetPlan],
            preparationRequests: [
                SceneResolvedMaterialRuntimeBridge.FramePreparationRequest
            ]
        )
        case rejected(reasonCode: String)
    }

    nonisolated enum Result {
        case encoded(
            texture: MTLTexture,
            ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket
        )
        case failed
    }

    static func executeClaimed(
        runtime: SceneResolvedMaterialRuntimeBridge,
        claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution,
        request: SceneImageLayerDrawRequest,
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> Result {
        executeClaimed(
            runtime: runtime,
            claim: claim,
            framePlan: request.resolvedMaterialFrameTargetPlan,
            layerID: request.layer.id,
            dependencyEffects: request.dependencyEffects,
            mainPass: mainPass,
            executionTrace: executionTrace,
            executionOrigin: executionOrigin
        )
    }

    static func executeClaimed(
        runtime: SceneResolvedMaterialRuntimeBridge,
        claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution,
        framePlan: SceneResolvedMaterialFrameTargetPlan?,
        layerID: Int,
        dependencyEffects: [SceneDependencyEffectInput] = [],
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> Result {
        guard let framePlan,
              framePlan.token == claim.token,
              framePlan.allocation.graphPlan.key.layerID == claim.layerID else {
            runtime.recordClaimedFailure(
                reasonCode: "frame-target-plan-consumption-failed"
            )
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: layerID,
                origin: executionOrigin,
                operation: "layer-graph-target-allocation",
                outcome: .failed(reasonCode: "frame-plan-unavailable")
            )
#endif

            return .failed
        }
        let execute: (
            MTLTexture?, MTLCommandBuffer
        ) -> SceneResolvedMaterialRuntimeBridge.ExecutionResult = {
            sceneBackgroundTexture, commandBuffer in
            runtime.executeClaimed(
                claim: claim,
                dependencyEffects: dependencyEffects,
                sceneBackgroundTexture: sceneBackgroundTexture,
                commandBuffer: commandBuffer
            )
        }
        let result: SceneResolvedMaterialRuntimeBridge.ExecutionResult
        if claim.sceneBackgroundRequirement != nil {
            guard let backgroundResult = mainPass.withReadableTarget({
                mainTarget, commandBuffer in
                execute(mainTarget, commandBuffer)
            }) else {
                runtime.recordClaimedFailure(
                    reasonCode: "scene-background-main-target-unavailable"
                )
                return .failed
            }
            result = backgroundResult
        } else {
            result = mainPass.encodeOffscreen { commandBuffer in
                execute(nil, commandBuffer)
            }
        }
        switch result {
        case let .encoded(texture, ticket):
            // M2 Patch A：evidence subjects 构造（catalog 解析 + 锁）仅在
            // 诊断 trace 存在时执行；正常播放 trace 为 nil，整段跳过。
#if DEBUG
            if let executionTrace {
                for subject in runtime.executionEvidenceSubjects(for: claim) {
                    if let tail = ticket.placementTailEffect,
                       subject.key.effectIndex >= tail.effectIndex { continue }
                    let outcome: SceneEffectCPUInvocationOutcome
                    switch runtime.executionEvidenceOutcome(
                        for: subject,
                        claim: claim,
                        ticket: ticket
                    ) {
                    case .encodedOutput:
                        outcome = .encodedOutput
                    case let .failed(reasonCode):
                        outcome = .failed(reasonCode: reasonCode)
                    }
                    executionTrace.recordExact(
                        identity: .init(
                            layerID: subject.key.layerID,
                            effectIndex: subject.key.effectIndex,
                            descriptorID: subject.key.descriptorID
                        ),
                        origin: executionOrigin,
                        family: runtime.executionEvidenceFamily(for: subject.key)
                            ?? subject.family,
                        backend: "resolved-material-graph",
                        outcome: outcome
                    )
                }
            }
#endif
            return .encoded(texture: texture, ticket: ticket)
        case let .failed(reasonCode):
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: layerID,
                origin: executionOrigin,
                operation: "unified-graph-executor",
                outcome: .failed(reasonCode: reasonCode)
            )
#endif

            return .failed
        }
    }

}

nonisolated enum SceneResolvedMaterialClaimRoute {
    case unclaimed
    case localFallback(reasonCode: String)
    case rejected(reasonCode: String)
    case claimed(SceneResolvedMaterialRuntimeBridge.ClaimedExecution)

    var execution: SceneResolvedMaterialRuntimeBridge.ClaimedExecution? {
        guard case let .claimed(value) = self else { return nil }
        return value
    }

    var isRejected: Bool {
        guard case .rejected = self else { return false }
        return true
    }

    var allowsLayerSourcePassthrough: Bool {
        switch self {
        case .unclaimed:
            return true
        case .localFallback, .rejected, .claimed:
            return false
        }
    }
}

nonisolated extension SceneImageLayerCompositor {
    func drawResolvedDirectDrawQuad(
        layer: SceneRenderDescriptor.Layer,
        alpha: Float,
        framePlan: SceneResolvedMaterialFrameTargetPlan,
        pipeline: SceneImageLayerPipeline,
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace?
    ) -> Bool {
        guard layer.contentKind == "quad",
              (layer.colorBlendMode ?? 0) == 0,
              let resolvedMaterialRuntime else {
            return false
        }
        let claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution
        switch resolvedMaterialRuntime.claim(layerID: layer.id) {
        case .notMigrated:
            return false
        case let .rejected(reasonCode):
            resolvedMaterialRuntime.recordClaimedFailure(reasonCode: reasonCode)
            return false
        case let .claimed(value):
            claim = value
        }
        guard claim.sourceRoute == .transparentDirectDraw,
              case .authoredCanvasDirectDraw = claim.frameInputContract
                .emittedOutputGeometrySource,
              framePlan.token == claim.token,
              let modelViewProjection =
                framePlan.directDrawOutputModelViewProjection else {
            resolvedMaterialRuntime.recordClaimedFailure(
                reasonCode: "direct-draw-claim-route-invalid"
            )
            return false
        }
        let executed = executeResolvedMaterialClaim(
            runtime: resolvedMaterialRuntime,
            claim: claim,
            framePlan: framePlan,
            layerID: layer.id,
            dependencyEffects: [],
            mainPass: mainPass,
            executionTrace: executionTrace,
            executionOrigin: .quad
        )
        let texture: MTLTexture
        let ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket
        switch executed {
        case let .encoded(value, executionTicket):
            texture = value
            ticket = executionTicket
        case .failed:
            return false
        }
        guard case let .color(.resolved(representation)) = ticket.finalContent,
              representation != .independentAlphaSignal else { return false }
        let uniforms = makeFragmentUniforms(
            values: .init(time: 0, alpha: alpha, cursorUV: .zero),
            textureFrame: .identity,
            tint: SIMD3<Float>(repeating: 1),
            dependencyBlendMode: nil,
            sourceRepresentation: representation
        )
        let composited = SceneImageLayerMainPassRenderer.draw(
            texture: texture,
            mvp: modelViewProjection,
            uniforms: uniforms,
            dependencyTexture: nil,
            layer: layer,
            pipeline: pipeline,
            colorBlendPipeline: nil,
            mainPass: mainPass
        )
        return consumeResolvedMaterialComposite(
            ticket,
            texture: texture,
            consumed: composited,
            layerID: layer.id,
            executionTrace: executionTrace,
            executionOrigin: .quad
        ) && composited
    }

    func prepareResolvedMaterialFrame(
        _ requests: [SceneResolvedMaterialRuntimeBridge.FramePreparationRequest],
        pool: SceneOffscreenTexturePool?,
        commandBuffer: MTLCommandBuffer,
        resourceBundle: SceneResolvedMaterialFrameResourceBundle? = nil,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil,
        executionTrace: SceneEffectExecutionFrameTrace? = nil
    ) -> SceneResolvedMaterialRuntimeBridge.FramePreparationResult {
        guard let resolvedMaterialRuntime else {
            return requests.isEmpty
                ? .ready : .rejected(reasonCode: "resolved-runtime-unavailable")
        }
        return resolvedMaterialRuntime.prepareFrame(
            requests,
            pool: pool,
            commandBuffer: commandBuffer,
            resourceBundle: resourceBundle,
            performanceTelemetry: performanceTelemetry,
            executionTrace: executionTrace
        )
    }

    func preparedResolvedMaterialOutputTexturesByLayerID() -> [Int: MTLTexture]? {
        resolvedMaterialRuntime?.preparedOutputTexturesByLayerID()
    }

    func preparedResolvedMaterialExternalDependencySlots(
        layerID: Int
    ) -> Set<SceneEffectPassSlot>? {
        resolvedMaterialRuntime?.preparedExternalDependencySlots(
            layerID: layerID
        )
    }

    func preflightResolvedMaterialClaim(
        layerID: Int
    ) -> SceneResolvedMaterialClaimRoute {
        guard let resolvedMaterialRuntime else { return .unclaimed }
        switch resolvedMaterialRuntime.preflightClaim(layerID: layerID) {
        case .notMigrated:
            return .unclaimed
        case let .rejected(reasonCode):
            if reasonCode == "material-generic-owner-revoked" {
                return .unclaimed
            }
            return .rejected(reasonCode: reasonCode)
        case let .claimed(claim):
            return .claimed(claim)
        }
    }

    func resolvedMaterialClaim(
        for request: SceneImageLayerDrawRequest
    ) -> SceneResolvedMaterialClaimRoute {
        resolvedMaterialClaim(layerID: request.layer.id)
    }

    func resolvedMaterialClaim(
        layerID: Int
    ) -> SceneResolvedMaterialClaimRoute {
        guard let resolvedMaterialRuntime else { return .unclaimed }
        switch resolvedMaterialRuntime.claim(layerID: layerID) {
        case .notMigrated:
            return .unclaimed
        case let .rejected(reasonCode):
            if reasonCode == "function-invocation-unknown-effect"
                || reasonCode == "function-invocation-unknown-function"
                || reasonCode == "captured-main-color-contract-unproven"
                || reasonCode == "layer-source-not-ready"
                || reasonCode == SceneResolvedMaterialRuntimeBridge.FrameInputs
                    .DependencyUnavailability.providerSourceUnavailable.rawValue
                || ScenePersistentGraphTargetPlanningFailure
                    .isLocalFallbackReasonCode(reasonCode) {
                return .localFallback(reasonCode: reasonCode)
            }
            if reasonCode == "material-generic-owner-revoked" {
                return .rejected(reasonCode: reasonCode)
            }
            resolvedMaterialRuntime.recordClaimedFailure(reasonCode: reasonCode)
            return .rejected(reasonCode: reasonCode)
        case let .claimed(claim):
            return .claimed(claim)
        }
    }

    func rejectResolvedMaterialClaim(
        _ claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution?,
        reasonCode: String
    ) -> Bool {
        if claim != nil {
            resolvedMaterialRuntime?.recordClaimedFailure(reasonCode: reasonCode)
        }
        return false
    }

    func consumeResolvedMaterialTerminalReplay(
        _ ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket,
        mainPass: SceneMainPassEncoder,
        layerID: Int,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> Bool {
        guard let resolvedMaterialRuntime else { return false }
        let reason: String
        switch resolvedMaterialRuntime.drawTerminalMaterialReplay(
            ticket, mainPass: mainPass
        ) {
        case .consumed:
#if DEBUG
            if let effect = ticket.placementTailEffect, let executionTrace,
               let family = resolvedMaterialRuntime.executionEvidenceFamily(for: effect) {
                executionTrace.recordExact(identity: .init(layerID: effect.layerID,
                    effectIndex: effect.effectIndex, descriptorID: effect.descriptorID),
                    origin: executionOrigin,
                    family: family,
                    backend: "resolved-material-graph", outcome: .encodedOutput)
            }
            if let executionTrace, executionTrace.isCompositionSelected {
                executionTrace.recordComposition(.init(kind: "tail-consume", layerID: layerID,
                    target: mainPass.compositionTarget, access: "terminal-material-replay", outcome: "terminal-consumed",
                    details: ["transactionID": String(ticket.identity), "executionEpoch": String(ticket.epoch)]))
            }
            executionTrace?.recordRouteOperation(
                layerID: layerID,
                origin: executionOrigin,
                operation: "terminal-material-replay",
                outcome: .encoded
            )
#endif

            return true
        case .notApplicable:
            reason = "terminal-material-replay-unprepared"
        case let .failed(reasonCode):
            reason = reasonCode
        }
#if DEBUG
        executionTrace?.recordRouteOperation(
            layerID: layerID,
            origin: executionOrigin,
            operation: "terminal-material-replay",
            outcome: .failed(reasonCode: reason)
        )
#endif

        return false
    }

    func consumeResolvedMaterialComposite(
        _ ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket,
        texture: MTLTexture,
        consumed: Bool,
        layerID: Int,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> Bool {
        guard let resolvedMaterialRuntime else { return false }
        switch resolvedMaterialRuntime.markComposite(
            ticket,
            texture: texture,
            consumed: consumed
        ) {
        case .consumed:
#if DEBUG
            if let executionTrace, executionTrace.isCompositionSelected {
                executionTrace.recordComposition(.init(kind: "tail-consume", layerID: layerID,
                    source: .init(texture, role: "graph-output"), access: "output-texture-composite", outcome: "terminal-consumed",
                    details: ["transactionID": String(ticket.identity), "executionEpoch": String(ticket.epoch)]))
            }
#endif
            return true
        case let .failed(reasonCode):
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: layerID,
                origin: executionOrigin,
                operation: "final-composite",
                outcome: .failed(reasonCode: reasonCode)
            )
#endif

            return false
        }
    }

    func consumeResolvedMaterialNamedPublication(
        _ ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket,
        texture: MTLTexture,
        published: Bool,
        layerID: Int,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> Bool {
        guard let resolvedMaterialRuntime else { return false }
        switch resolvedMaterialRuntime.markNamedPublication(
            ticket,
            texture: texture,
            published: published
        ) {
        case .consumed:
#if DEBUG
            if let executionTrace, executionTrace.isCompositionSelected {
                executionTrace.recordComposition(.init(kind: "tail-consume", layerID: layerID,
                    source: .init(texture, role: "graph-output"), access: "named-publication-only", outcome: "terminal-consumed",
                    details: ["transactionID": String(ticket.identity), "executionEpoch": String(ticket.epoch)]))
            }
#endif
            return true
        case let .failed(reasonCode):
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: layerID,
                origin: executionOrigin,
                operation: "named-provider-publication",
                outcome: .failed(reasonCode: reasonCode)
            )
#endif

            return false
        }
    }

    func resolveResolvedMaterialPublicationMiss(
        _ ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket,
        texture: MTLTexture,
        reasonCode: String,
        preservesVisibleComposite: Bool = false,
        layerID: Int,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> Bool {
        guard let resolvedMaterialRuntime else { return false }
        // A visible color result still owns its authored main output when
        // the independent named publication is unavailable.
        let result = preservesVisibleComposite
            ? resolvedMaterialRuntime.markOutputReady(ticket, texture: texture)
            : resolvedMaterialRuntime.discardNamedPublicationOutputLocally(
                ticket, texture: texture, reasonCode: "named-provider-publication-unavailable")
        switch result {
        case .consumed:
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: layerID,
                origin: executionOrigin,
                operation: "named-provider-publication",
                outcome: .failed(reasonCode: reasonCode)
            )
#endif

            return true
        case let .failed(reasonCode):
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: layerID,
                origin: executionOrigin,
                operation: "named-provider-publication",
                outcome: .failed(reasonCode: reasonCode)
            )
#endif

            return false
        }
    }

    func recordResolvedMaterialFramePreflightFailure(_ reasonCode: String) {
        resolvedMaterialRuntime?.recordClaimedFailure(reasonCode: reasonCode)
    }

    func installResolvedMaterialFrameLocalFallbacks(
        _ fallbacks: [Int: String]
    ) -> Bool {
        resolvedMaterialRuntime?.installFrameLocalFallbacks(fallbacks)
            ?? fallbacks.isEmpty
    }

    func deferResolvedMaterialFrame() -> Bool {
        resolvedMaterialRuntime?.deferPreparedFrame() ?? true
    }

    func resolvedMaterialAssetStates(
        timing: SceneFrameTiming, dynamicValues: SceneDynamicSnapshot
    ) -> [
        SceneAssetTextureIdentity: SceneTextureProviderState
    ] {
        resolvedMaterialRuntime?.resolvedAssetStates(
            timing: timing, dynamicValues: dynamicValues
        ) ?? [:]
    }

    func commitResolvedMaterialAssetFrame() {
        resolvedMaterialRuntime?.commitResolvedAssetFrame()
    }

    func discardResolvedMaterialAssetFrame() {
        resolvedMaterialRuntime?.discardResolvedAssetFrame()
    }

    func resolvedMaterialSystemProviderBlocks(
        _ states: [SceneSystemProviderTextureIdentity: SceneTextureProviderState]
    ) -> [
        SceneSystemProviderTextureIdentity: SceneFrameTextureRegistry.ProviderStatus
    ] {
        resolvedMaterialRuntime?.systemProviderBlocks(for: states) ?? [:]
    }

    func beginResolvedMaterialFrame(
        textureSnapshot: SceneFrameTextureRegistrySnapshot,
        dynamicSnapshot: SceneDynamicSnapshot,
        frameInputs: SceneAuthoredShaderFrameInputs
    ) {
        resolvedMaterialRuntime?.beginFrame(
            textureSnapshot: textureSnapshot,
            dynamicSnapshot: dynamicSnapshot,
            frameInputs: frameInputs
        )
    }

    func cancelUnsubmittedResolvedMaterialFrame(on commandBuffer: MTLCommandBuffer) {
        resolvedMaterialRuntime?.cancelUnsubmittedFrame(on: commandBuffer)
    }

    func endResolvedMaterialFrame(on commandBuffer: MTLCommandBuffer) -> Bool {
        defer { resolvedMaterialRuntime?.endFrame() }
        return resolvedMaterialRuntime?.sealFrame(on: commandBuffer) ?? true
    }
}

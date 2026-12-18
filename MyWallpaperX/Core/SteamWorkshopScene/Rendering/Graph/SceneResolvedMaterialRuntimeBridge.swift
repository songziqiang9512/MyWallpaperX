import Foundation
import Metal
import simd

/// Surface-scoped facade for the resolved-material graph runtime. The
/// submission coordinator owns all mutable frame/GPU state; this type only
/// exposes the renderer and provider-facing contract.
nonisolated final class SceneResolvedMaterialRuntimeBridge {
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias State = SceneGraphExecutionState
    typealias LogSink = @Sendable (String) -> Void
    typealias ExactEffectSubject =
        SceneResolvedMaterialExecutionCapabilityCatalog.ExactEffectSubject

    nonisolated struct ClaimedExecution {
        let layerID: Int
        let admittedGraphs: [Graph]
        let clearFunctionsByEffect: [Graph.EffectKey: SceneGraphClearFunctionRegistry]
        let pairPlan: SceneLayerFullFramePairPlan
        let dependencyOwnership: SceneResolvedMaterialDependencyOwnership
        let sourceRoute: SceneResolvedMaterialAdmittedLayer.SourceRoute
        let sceneBackgroundRequirement:
            SceneResolvedMaterialExecutionCapabilityCatalog.SceneBackgroundRequirement?
        let frameInputContract:
            SceneResolvedMaterialExecutionCapabilityCatalog.FrameInputContract
        let supportsTerminalMaterialReplay: Bool
        let supportsPlacementSpaceTerminalReplay: Bool
        let supportsSourceSizedSolidEffects: Bool
        let hasNonUnitFramebufferScale: Bool
        let usesOnlyWorkingTargets: Bool
        let token: SceneResolvedMaterialExecutionCapabilityCatalog.Token

        fileprivate init(
            layerID: Int,
            admittedGraphs: [Graph],
            clearFunctionsByEffect: [Graph.EffectKey: SceneGraphClearFunctionRegistry],
            pairPlan: SceneLayerFullFramePairPlan,
            dependencyOwnership: SceneResolvedMaterialDependencyOwnership,
            sourceRoute: SceneResolvedMaterialAdmittedLayer.SourceRoute,
            sceneBackgroundRequirement:
                SceneResolvedMaterialExecutionCapabilityCatalog.SceneBackgroundRequirement? = nil,
            frameInputContract:
                SceneResolvedMaterialExecutionCapabilityCatalog.FrameInputContract,
            supportsTerminalMaterialReplay: Bool = false,
            supportsPlacementSpaceTerminalReplay: Bool = false,
            supportsSourceSizedSolidEffects: Bool = false,
            token: SceneResolvedMaterialExecutionCapabilityCatalog.Token
        ) {
            self.layerID = layerID
            self.admittedGraphs = admittedGraphs
            self.clearFunctionsByEffect = clearFunctionsByEffect
            self.pairPlan = pairPlan
            self.dependencyOwnership = dependencyOwnership
            self.sourceRoute = sourceRoute
            self.sceneBackgroundRequirement = sceneBackgroundRequirement
            self.frameInputContract = frameInputContract
            self.supportsTerminalMaterialReplay = supportsTerminalMaterialReplay
            self.supportsPlacementSpaceTerminalReplay = supportsPlacementSpaceTerminalReplay
            self.supportsSourceSizedSolidEffects = supportsSourceSizedSolidEffects
            self.usesOnlyWorkingTargets = admittedGraphs.allSatisfy { $0.renderTargets.isEmpty }
            self.hasNonUnitFramebufferScale = sourceRoute == .capturedMainTargetTexture
                && admittedGraphs.contains { graph in
                    graph.renderTargets.contains {
                        $0.extent.kind == .scale && $0.extent.scale != 1
                    }
                }
            self.token = token
        }
    }

    nonisolated enum Claim {
        case notMigrated
        case rejected(reasonCode: String)
        case claimed(ClaimedExecution)
    }

    nonisolated struct ExecutionTicket: Hashable {
        nonisolated struct EffectFailure: Hashable {
            let layerID: Int
            let effectIndex: Int
            let descriptorID: String
            let reasonCode: String
        }

        let identity, epoch: UInt64
        let finalTextureIdentity: ObjectIdentifier
        let finalContent: SceneTextureContent
        let consumesExternalPrimaryDependency: Bool
        let effectFailures: [EffectFailure]
        let hasTerminalMaterialReplay: Bool
        let terminalReplayBlendMode: Int?
        let terminalReadsCurrentAttachment: Bool
        let placementTailEffect: SceneAuthoredEffectRenderPlan.EffectKey?
        let sourceTextureUse: SceneTextureUse.Binding?

        init(identity: UInt64, epoch: UInt64,
             finalTextureIdentity: ObjectIdentifier,
             finalContent: SceneTextureContent,
             consumesExternalPrimaryDependency: Bool,
             effectFailures: [EffectFailure],
             hasTerminalMaterialReplay: Bool = false,
             terminalReplayBlendMode: Int = 0,
             terminalReadsCurrentAttachment: Bool = false,
             placementTailEffect: SceneAuthoredEffectRenderPlan.EffectKey? = nil,
             sourceTextureUse: SceneTextureUse.Binding? = nil) {
            self.identity = identity
            self.epoch = epoch
            self.finalTextureIdentity = finalTextureIdentity
            self.finalContent = finalContent
            self.consumesExternalPrimaryDependency = consumesExternalPrimaryDependency
            self.effectFailures = effectFailures
            self.hasTerminalMaterialReplay = hasTerminalMaterialReplay
            self.terminalReplayBlendMode = hasTerminalMaterialReplay ? terminalReplayBlendMode : nil
            self.terminalReadsCurrentAttachment = hasTerminalMaterialReplay && terminalReadsCurrentAttachment
            self.placementTailEffect = placementTailEffect
            self.sourceTextureUse = sourceTextureUse
        }
    }

    nonisolated enum ExecutionResult {
        case encoded(texture: MTLTexture, ticket: ExecutionTicket)
        case failed(reasonCode: String)
    }

    nonisolated enum CompositeOutcome {
        case consumed
        case failed(reasonCode: String)
    }

    nonisolated enum TerminalMaterialReplayOutcome {
        case notApplicable
        case consumed
        case failed(reasonCode: String)
    }

    nonisolated struct FramePreparationRequest {
        let claim: ClaimedExecution
        var targetPlan: SceneResolvedMaterialFrameTargetPlan
        let materialFunctionInvocations:
            [SceneGraphMaterialFunctionInvocationRequest]
        let sceneBackgroundResource: SceneFrameTextureResource?
        let sourceTexture: MTLTexture?
        let sourceTextureUse: SceneTextureUse.Binding?
        let sourceUniforms: SceneLayerFragmentUniforms?
        let framebufferSourceMaterial: FramebufferSourceMaterial?
        let sourcePipeline: SceneImageLayerPipeline
        /// Lit base-capture payload for a claimed layer whose launch
        /// lighting profile enabled built-in lighting. nil keeps the
        /// executor on the unlit `sourcePipeline` capture — including every
        /// failure path that resolved no lit payload this frame.
        let sourceLighting: SceneBaseMaterialLitCapturePayload?
        let terminalReplayTarget: MTLTexture?
        let terminalReplayBlendMode: Int
        let terminalReplayIsOptional: Bool
        let frameInputs: FrameInputs

        init(
            claim: ClaimedExecution,
            targetPlan: SceneResolvedMaterialFrameTargetPlan,
            materialFunctionInvocations:
                [SceneGraphMaterialFunctionInvocationRequest] = [],
            sceneBackgroundResource: SceneFrameTextureResource? = nil,
            sourceTexture: MTLTexture?,
            sourceTextureUse: SceneTextureUse.Binding? = nil,
            sourceUniforms: SceneLayerFragmentUniforms?,
            sourcePipeline: SceneImageLayerPipeline,
            framebufferSourceMaterial: FramebufferSourceMaterial? = nil,
            sourceLighting: SceneBaseMaterialLitCapturePayload? = nil,
            terminalReplayTarget: MTLTexture? = nil,
            terminalReplayBlendMode: Int = 0,
            terminalReplayIsOptional: Bool = false,
            frameInputs: FrameInputs
        ) {
            self.claim = claim
            self.targetPlan = targetPlan
            self.materialFunctionInvocations = materialFunctionInvocations
            self.sceneBackgroundResource = sceneBackgroundResource
            self.sourceTexture = sourceTexture
            self.sourceTextureUse = sourceTextureUse
            self.sourceUniforms = sourceUniforms
            self.framebufferSourceMaterial = framebufferSourceMaterial
            self.sourcePipeline = sourcePipeline
            self.sourceLighting = sourceLighting
            self.terminalReplayTarget = terminalReplayTarget
            self.terminalReplayBlendMode = terminalReplayBlendMode
            self.terminalReplayIsOptional = terminalReplayIsOptional
            self.frameInputs = frameInputs
        }
    }

    nonisolated struct FrameInputs {
        nonisolated enum DependencyUnavailability: String, Hashable {
            case providerSourceUnavailable =
                "external-primary-provider-source-unavailable"
        }

        let dynamicValues: SceneDynamicSnapshot
        let cursorUV: SIMD2<Float>
        let previousCursorUV: SIMD2<Float>
        let pointerIsInside: Bool
        let previousPointerIsInside: Bool
        let pointerMovement: Float
        let primaryButtonIsDown: Bool
        let layerModelMatrix: simd_float4x4
        /// The emitted output card used by forward/effect-model projection.
        /// This remains the actual placement MVP and is intentionally not
        /// derived back from the pointer-facing inverse convention below.
        let effectOutputModelViewProjection: simd_float4x4
        /// Same emitted unit card before camera projection, when known.
        let effectUnitModelMatrix: simd_float4x4?
        /// Attachment-space placement used only by terminal material replay.
        /// Effect projection and lighting retain the world-space output above.
        let terminalReplayModelViewProjection: simd_float4x4?
        let effectTextureProjectionMatrixInverse: simd_float4x4
        let effectDrawAlpha: Float
        let effectDrawColor: SIMD3<Float>
        let frameTime: Float
        let time: Float
        let audioSpectrum: SceneAudioSpectrumSnapshot
        /// Ordered external dependency inputs for the consumer: a one-element
        /// vector for a single-provider owner, the authored slot order for a
        /// multi-provider aggregate, and empty when there is no dependency.
        var dependencyEffects: [SceneDependencyEffectInput]
        let directDrawGeometry: SceneDirectDrawOutputGeometry.Resolved?
        let directDrawSourceMaterialKey: SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey?
        var vertexCoordinates: SceneShaderQuadCoordinates { directDrawGeometry?.coordinates ?? .unit }
        var vertexInputSize: CGSize? { directDrawGeometry?.vertexInputSize }
        var dependencyUnavailability: DependencyUnavailability? = nil
        var puppetAtlasSurface: ScenePuppetAtlasSurface?
        var stageActivationDecisions: [Graph.EffectKey:
            SceneResolvedMaterialStageActivationPolicy.Decision] = [:]

        init(
            dynamicValues: SceneDynamicSnapshot,
            cursorUV: SIMD2<Float>,
            previousCursorUV: SIMD2<Float>,
            pointerIsInside: Bool,
            previousPointerIsInside: Bool,
            pointerMovement: Float,
            primaryButtonIsDown: Bool,
            layerModelMatrix: simd_float4x4,
            effectOutputModelViewProjection: simd_float4x4,
            effectUnitModelMatrix: simd_float4x4? = nil,
            terminalReplayModelViewProjection: simd_float4x4? = nil,
            effectTextureProjectionMatrixInverse: simd_float4x4,
            effectDrawAlpha: Float = 1,
            effectDrawColor: SIMD3<Float> = .init(repeating: 1),
            frameTime: Float,
            time: Float,
            audioSpectrum: SceneAudioSpectrumSnapshot,
            dependencyEffects: [SceneDependencyEffectInput] = [],
            dependencyUnavailability: DependencyUnavailability? = nil,
            directDrawGeometry: SceneDirectDrawOutputGeometry.Resolved? = nil,
            directDrawSourceMaterialKey: SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey? = nil
        ) {
            self.dynamicValues = dynamicValues
            self.cursorUV = cursorUV
            self.previousCursorUV = previousCursorUV
            self.pointerIsInside = pointerIsInside
            self.previousPointerIsInside = previousPointerIsInside
            self.pointerMovement = pointerMovement
            self.primaryButtonIsDown = primaryButtonIsDown
            self.layerModelMatrix = layerModelMatrix
            self.effectOutputModelViewProjection =
                effectOutputModelViewProjection
            self.effectUnitModelMatrix = effectUnitModelMatrix
            self.terminalReplayModelViewProjection = terminalReplayModelViewProjection
            self.effectTextureProjectionMatrixInverse = effectTextureProjectionMatrixInverse
            self.effectDrawAlpha = effectDrawAlpha
            self.effectDrawColor = effectDrawColor
            self.frameTime = frameTime
            self.time = time
            self.audioSpectrum = audioSpectrum
            self.dependencyEffects = dependencyEffects
            self.dependencyUnavailability = dependencyUnavailability
            self.directDrawGeometry = directDrawGeometry
            self.directDrawSourceMaterialKey = directDrawSourceMaterialKey
        }

        func withDependencyEffects(_ effects: [SceneDependencyEffectInput]) -> Self {
            var result = self
            result.dependencyEffects = effects
            return result
        }
    }

    nonisolated enum FramePreparationResult {
        case ready
        case rejected(reasonCode: String)
    }

    let userPropertyDemands: Set<SceneUserPropertyTextureIdentity>
    let systemProviderDemands: Set<SceneSystemProviderTextureIdentity>
    private let orderedSystemProviderDemands: [SceneSystemProviderTextureIdentity]
    private let capabilities: SceneResolvedMaterialExecutionCapabilityCatalog

    var visibilityOwnedLayerIDs: Set<Int> {
        capabilities.visibilityOwnedLayerIDs
    }
    private let assetProvider: SceneMaterialAssetTextureCatalog.FrameProvider
    private var assetVideoSources: [SceneAssetTextureIdentity: SceneVideoTextureSource] = [:]
    private var orderedAssetVideoIdentities: [SceneAssetTextureIdentity] = []
    private var assetVideoVisibilityTargets: [SceneAssetTextureIdentity: SceneDynamicTarget] = [:]
    let submissions: SceneResolvedMaterialSubmissionCoordinator
    var sourceMaterials: [Int: PreparedSourceMaterial] = [:] {
        didSet {
            let shared = Dictionary(grouping: sourceMaterials.compactMap { id, material in
                material.sharedModelPath.map { (path: $0, id: id) }
            }, by: \.path)
            sourceMaterialPrototypeByModel = shared.compactMapValues {
                $0.count == 1 ? $0.first?.id : nil
            }
            for (id, material) in sourceMaterials {
                guard let path = material.scriptModelPath else { continue }
                sourceMaterialPrototypeByModel[path] = min(sourceMaterialPrototypeByModel[path] ?? id, id)
            }
            hasSourceMaterialSceneEnvironmentConsumer = sourceMaterials.values.contains(where: \.requiresSceneEnvironment)
            sourceDirectLightSlots = sourceMaterials.values.reduce(into: (point: 0, spot: 0)) { slots, material in
                slots.point = max(slots.point, material.directLightSlots.point)
                slots.spot = max(slots.spot, material.directLightSlots.spot)
            }
        }
    }
    private(set) var sourceMaterialPrototypeByModel: [String: Int] = [:]
    private(set) var hasSourceMaterialSceneEnvironmentConsumer = false
    private(set) var sourceDirectLightSlots: (point: Int, spot: Int) = (0, 0)
    let visibleExecutionRootLayerIDs: Set<Int>
#if DEBUG
    private let executionEvidenceLock = NSLock()
    private var executionEvidenceByKey: [Graph.EffectKey: String] = [:]
    private var executionEvidenceIssues: [String: Int] = [:]

    nonisolated enum ExecutionEvidenceOutcome {
        case encodedOutput
        case failed(reasonCode: String)
    }

#endif

    init(
        userPropertyDemands: Set<SceneUserPropertyTextureIdentity>,
        systemProviderDemands: Set<SceneSystemProviderTextureIdentity>,
        capabilities: SceneResolvedMaterialExecutionCapabilityCatalog,
        assets: SceneMaterialAssetTextureCatalog,
        device: MTLDevice,
        terminalSamples: Int = 1,
        visibleExecutionRootLayerIDs: Set<Int> = [],
        capturesExecutionObservations: Bool = true,
        logSink: @escaping LogSink = {
#if DEBUG
        NSLog("%@", $0)
#endif
 }
    ) {
        self.userPropertyDemands = userPropertyDemands
        self.systemProviderDemands = systemProviderDemands
        self.orderedSystemProviderDemands = systemProviderDemands.sorted(by: {
            $0.reportToken < $1.reportToken
        })
        self.capabilities = capabilities
        assetProvider = assets.makeFrameProvider()
        submissions = .init(
            device: device,
            capabilities: capabilities,
            terminalSamples: terminalSamples,
            capturesExecutionObservations: capturesExecutionObservations,
            logSink: logSink
        )
        self.visibleExecutionRootLayerIDs = visibleExecutionRootLayerIDs
    }

    func resolvedAssetStates(
        timing: SceneFrameTiming, dynamicValues: SceneDynamicSnapshot
    ) -> [SceneAssetTextureIdentity: SceneTextureProviderState] {
        var states = assetProvider.states(sceneTime: timing.sceneTime)
        for identity in orderedAssetVideoIdentities {
            guard let source = assetVideoSources[identity] else {
                states[identity] = .unavailable
                continue
            }
            let visible: Bool? = assetVideoVisibilityTargets[identity].flatMap { target in
                if case let .bool(value)? = dynamicValues[target]?.value { return value }
                return nil
            }
            let frame = MainActor.assumeIsolated {
                source.prepareFrame(for: timing, effectVisibility: visible)
            }
            if visible == false { continue }
            guard let frame else {
                states[identity] = MainActor.assumeIsolated {
                    source.initialFrameReadiness(preparedFrame: nil)
                } == .unavailable ? .unavailable : .pending
                continue
            }
            if let publication = frame.assetPublication(for: identity),
               publication.isComplete {
                states[identity] = .ready(publication)
            } else {
                states[identity] = .unavailable
            }
        }
        return states
    }

    /// Activation binds registry-owned decoders to prepared logical requests.
    /// The bridge does not own a player, media clock or video transaction.
    func installAssetVideoSources(
        _ sources: [SceneAssetTextureIdentity: SceneVideoTextureSource],
        declaredIdentities: Set<SceneAssetTextureIdentity>,
        visibilityTargets: [SceneAssetTextureIdentity: SceneDynamicTarget]
    ) {
        assetVideoSources = sources
        orderedAssetVideoIdentities = declaredIdentities.sorted { $0.reportToken < $1.reportToken }
        assetVideoVisibilityTargets = visibilityTargets
    }

    func commitResolvedAssetFrame() {
        assetProvider.commitFrame()
    }

    func discardResolvedAssetFrame() {
        assetProvider.discardFrame()
    }

    var shouldDeferFrame: Bool { submissions.shouldDeferFrame }

    func reserveDisplayScratch(pool: SceneOffscreenTexturePool, width: Int, height: Int,
                               commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        submissions.reserveDisplayScratch(pool: pool, width: width, height: height,
                                          commandBuffer: commandBuffer)
    }

    func markSceneColorOutput(on commandBuffer: MTLCommandBuffer, mapped: Bool,
                              renderUse: SceneFrameRenderUse?) -> Bool {
        submissions.markSceneColorOutput(on: commandBuffer, mapped: mapped, renderUse: renderUse)
    }

    func reserveSceneColor(pool: SceneOffscreenTexturePool, width: Int, height: Int,
                           frameIndex: UInt64, commandBuffer: MTLCommandBuffer,
                           intent: SceneOffscreenTexturePool.SceneColorIntent = .persistence,
                           waitingForHistory: (() -> Void)? = nil)
        -> SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation? {
        submissions.reserveSceneColor(pool: pool, width: width, height: height,
            frameIndex: frameIndex, commandBuffer: commandBuffer, intent: intent, waitingForHistory: waitingForHistory)
    }

    func markSceneColorSnapshot(on commandBuffer: MTLCommandBuffer, onPublished: (() -> Void)? = nil) -> Bool {
        submissions.markSceneColorSnapshot(on: commandBuffer, onPublished: onPublished)
    }

    func detachPreparedSceneColorSnapshot(on commandBuffer: MTLCommandBuffer) -> Bool {
        submissions.detachPreparedSceneColorSnapshot(on: commandBuffer)
    }

    var runtimeDispositionSubjects: [ExactEffectSubject] {
        capabilities.runtimeDispositionOwnerships.flatMap(\.subjects)
    }

    var executionLayerIDs: Set<Int> {
        capabilities.executionLayerIDs
    }

    var privateLayerAlphaPreservingIDs: Set<Int> {
        capabilities.privateLayerAlphaPreservingIDs
    }

    func resolveStageActivations(
        claim: ClaimedExecution, frameInputs: inout FrameInputs
    ) -> (excluded: Set<SceneEffectPassSlot>, allInactive: Bool) {
        guard let capability = capabilities.resolve(claim.token) else { return ([], false) }
        var excluded = Set<SceneEffectPassSlot>()
        var allInactive = !capability.stages.isEmpty
        for stage in capability.stages {
            guard let activation = stage.execution.activationPolicy,
                  let effect = stage.product.graph.effects.first?.key else {
                if case .initiallyInactivePassthrough = stage.execution { continue }
                allInactive = false
                continue
            }
            let decision = activation.evaluate(dynamicValues: frameInputs.dynamicValues,
                pointerIsInside: frameInputs.pointerIsInside)
            frameInputs.stageActivationDecisions[effect] = decision
            if case .active = decision { allInactive = false; continue }
            guard stage.supportsEffectEntryPassthrough else { allInactive = false; continue }
            if case .rejected = decision { allInactive = false }
            excluded.formUnion(stage.preEncodeVisualFailureSlots ?? [])
        }
        return (excluded, allInactive)
    }

    var preparedNamedInputBindingsByConsumerLayerID:
        [Int: [SceneDependencyRenderPlan.Binding]] {
        capabilities.preparedNamedInputBindingsByConsumerLayerID
    }

    var mayKeepCapturedSceneColorHistory: Bool { capabilities.mayKeepCapturedSceneColorHistory }

    func requiresSceneEnvironment(layerID: Int) -> Bool {
        capabilities.requiresSceneEnvironment(layerID: layerID)
    }

    var sceneBackgroundLayerIDs: Set<Int> {
        capabilities.sceneBackgroundLayerIDs
    }

    func userPropertyDemands(
        including declaredPropertyKeys: [String]
    ) -> Set<SceneUserPropertyTextureIdentity> {
        userPropertyDemands.union(declaredPropertyKeys.compactMap {
            SceneUserPropertyTextureIdentity(
                propertyKey: $0,
                purpose: .premultipliedColor
            )
        })
    }

    func systemProviderBlocks(
        for states: [SceneSystemProviderTextureIdentity: SceneTextureProviderState]
    ) -> [
        SceneSystemProviderTextureIdentity: SceneFrameTextureRegistry.ProviderStatus
    ] {
        var blocks: [
            SceneSystemProviderTextureIdentity: SceneFrameTextureRegistry.ProviderStatus
        ] = [:]
        for identity in orderedSystemProviderDemands {
            guard let state = states[identity] else {
                blocks[identity] = .unavailable
                continue
            }
            switch state {
            case .ready:
                break
            case .absent:
                blocks[identity] = .absent
            case .pending:
                blocks[identity] = .pending
            case .unavailable:
                blocks[identity] = .unavailable
            }
        }
        return blocks
    }

    func beginFrame(
        textureSnapshot: SceneFrameTextureRegistrySnapshot,
        dynamicSnapshot: SceneDynamicSnapshot,
        frameInputs: SceneAuthoredShaderFrameInputs
    ) {
        submissions.beginFrame(
            textureSnapshot: textureSnapshot,
            dynamicSnapshot: dynamicSnapshot,
            frameInputs: frameInputs
        )
    }

    func claim(
        layerID: Int
    ) -> Claim {
        submissions.claim(layerID: layerID)
    }

    func preflightClaim(
        layerID: Int
    ) -> Claim {
        submissions.preflightClaim(layerID: layerID)
    }

    func recordClaimedFailure(reasonCode: String) {
        submissions.recordClaimedFailure(reasonCode: reasonCode)
    }

    func installFrameLocalFallbacks(_ fallbacks: [Int: String]) -> Bool {
        submissions.installFrameLocalFallbacks(fallbacks)
    }

    func deferPreparedFrame() -> Bool {
        submissions.deferPreparedFrame()
    }

    /// Installs the static disposition projection after effect resources have
    /// been loaded.  It is used only to label successful runtime evidence; it
    /// never changes capability admission or claim state.
#if DEBUG
    func installExecutionEvidence(_ subjects: [ExactEffectSubject]) {
        executionEvidenceLock.lock()
        defer { executionEvidenceLock.unlock() }
        var installed: [Graph.EffectKey: String] = [:]
        for (key, values) in Dictionary(grouping: subjects, by: \.key) {
            guard values.count == 1, let subject = values.first else {
                executionEvidenceIssues["duplicate-key", default: 0] += 1
                continue
            }
            guard !subject.family.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty else {
                executionEvidenceIssues["empty-family", default: 0] += 1
                continue
            }
            installed[key] = subject.family
        }
        executionEvidenceByKey = installed
    }

    func executionEvidenceFamily(for key: Graph.EffectKey) -> String? {
        executionEvidenceLock.lock()
        defer { executionEvidenceLock.unlock() }
        return executionEvidenceByKey[key]
    }

    func executionEvidenceSubjects(
        for claim: ClaimedExecution
    ) -> [ExactEffectSubject] {
        guard let runtimeClaim = capabilities.resolve(claim.token) else { return [] }
        executionEvidenceLock.lock()
        defer { executionEvidenceLock.unlock() }
        return runtimeClaim.stages.compactMap { stage in
            guard let subject = stage.subject,
                  let family = executionEvidenceByKey[subject.key] else {
                return nil
            }
            return .init(key: subject.key, family: family)
        }
    }

    func executionEvidenceOutcome(
        for subject: ExactEffectSubject,
        claim: ClaimedExecution,
        ticket: ExecutionTicket
    ) -> ExecutionEvidenceOutcome {
        guard let runtimeClaim = capabilities.resolve(claim.token),
              let stage = runtimeClaim.stages.first(where: {
                  $0.subject?.key == subject.key
              }) else { return .encodedOutput }
        let dynamicReason = ticket.effectFailures.first {
            $0.layerID == subject.key.layerID
                && $0.effectIndex == subject.key.effectIndex
                && $0.descriptorID == subject.key.descriptorID
        }?.reasonCode
        guard let reason = dynamicReason ?? stage.execution.visualFailureReasonCode else {
            return .encodedOutput
        }
        return .failed(
            reasonCode: "effect-local-passthrough-\(reason)"
        )
    }

    var executionEvidenceReportLines: [String] {
        executionEvidenceLock.lock()
        defer { executionEvidenceLock.unlock() }
        var lines = [
            "resolved material execution evidence: schema=effect-graph-disposition-v1"
                + " subjects=\(executionEvidenceByKey.count)"
        ]
        lines += executionEvidenceIssues.keys.sorted().map {
            "resolved material execution evidence issue: \($0)"
                + " count=\(executionEvidenceIssues[$0] ?? 0)"
        }
        return lines
    }

#endif

    func executeClaimed(
        claim: ClaimedExecution,
        dependencyEffects: [SceneDependencyEffectInput] = [],
        sceneBackgroundTexture: MTLTexture? = nil,
        commandBuffer: MTLCommandBuffer
    ) -> ExecutionResult {
        submissions.executeClaimed(
            claim: claim,
            dependencyEffects: dependencyEffects,
            sceneBackgroundTexture: sceneBackgroundTexture,
            commandBuffer: commandBuffer
        )
    }

    func prepareFrameResourceBundle(
        plans: [SceneResolvedMaterialFrameTargetPlan],
        pool: SceneOffscreenTexturePool,
        commandBuffer: MTLCommandBuffer
    ) -> SceneResolvedMaterialFrameResourceBundle.PreparationResult {
        submissions.prepareFrameResourceBundle(
            plans: plans,
            pool: pool,
            commandBuffer: commandBuffer
        )
    }

    func overlayPreparedSceneEnvironment(
        from snapshot: SceneFrameTextureRegistrySnapshot
    ) -> Bool {
        submissions.overlayPreparedSceneEnvironment(from: snapshot)
    }

    func prepareFrame(
        _ requests: [FramePreparationRequest],
        pool: SceneOffscreenTexturePool?,
        commandBuffer: MTLCommandBuffer,
        resourceBundle: SceneResolvedMaterialFrameResourceBundle? = nil,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil,
        executionTrace: SceneEffectExecutionFrameTrace? = nil
    ) -> FramePreparationResult {
        submissions.prepareFrame(
            requests,
            pool: pool,
            commandBuffer: commandBuffer,
            resourceBundle: resourceBundle,
            performanceTelemetry: performanceTelemetry,
            executionTrace: executionTrace
        )
    }

    func preparedOutputTexturesByLayerID() -> [Int: MTLTexture]? {
        submissions.preparedOutputTexturesByLayerID()
    }

    func preparedExternalDependencySlots(layerID: Int) -> Set<SceneEffectPassSlot>? {
        submissions.preparedExternalDependencySlots(layerID: layerID)
    }

    func markComposite(
        _ ticket: ExecutionTicket,
        texture: MTLTexture,
        consumed: Bool
    ) -> CompositeOutcome {
        submissions.markComposite(
            ticket,
            texture: texture,
            consumed: consumed
        )
    }

    func outputForComposite(
        layerID: Int,
        commandBuffer: MTLCommandBuffer
    ) -> ExecutionResult? {
        submissions.outputForComposite(layerID: layerID, commandBuffer: commandBuffer)
    }

    func markOutputReady(
        _ ticket: ExecutionTicket,
        texture: MTLTexture
    ) -> CompositeOutcome {
        submissions.markOutputReady(ticket, texture: texture)
    }

    func drawTerminalMaterialReplay(
        _ ticket: ExecutionTicket,
        mainPass: SceneMainPassEncoder
    ) -> TerminalMaterialReplayOutcome {
        submissions.drawTerminalMaterialReplay(ticket, mainPass: mainPass)
    }

    func markNamedPublication(
        _ ticket: ExecutionTicket,
        texture: MTLTexture,
        published: Bool
    ) -> CompositeOutcome {
        submissions.markNamedPublication(
            ticket,
            texture: texture,
            published: published
        )
    }

    func discardNamedPublicationOutputLocally(
        _ ticket: ExecutionTicket,
        texture: MTLTexture,
        reasonCode: String
    ) -> CompositeOutcome {
        submissions.discardNamedPublicationOutputLocally(
            ticket,
            texture: texture,
            reasonCode: reasonCode
        )
    }

    @discardableResult
    func sealFrame(on commandBuffer: MTLCommandBuffer) -> Bool {
        submissions.sealFrame(on: commandBuffer)
    }

    func cancelUnsubmittedFrame(on commandBuffer: MTLCommandBuffer) {
        submissions.cancelUnsubmittedFrame(on: commandBuffer)
    }

    @discardableResult
    func endFrame() -> [String] {
        submissions.endFrame()
    }

    func invalidate(reason: SceneGraphExecutionResetReason) {
        submissions.invalidate(reason: reason)
    }
}

nonisolated extension SceneResolvedMaterialSubmissionCoordinator {
    /// M2.3 Patch C：ClaimedExecution 按 capability token 缓存（独立
    /// NSLock；catalog 不可变，缓存随实例生存即正确）。消除每 claimed
    /// 层每帧 2 次（preflight+claim）的 graph 数组 map + 字典重建。
    private func cachedClaimedExecution(
        token: SceneResolvedMaterialExecutionCapabilityCatalog.Token,
        layerID: Int,
        capability: SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability
    ) -> Bridge.ClaimedExecution {
        claimExecutionCacheLock.lock()
        defer { claimExecutionCacheLock.unlock() }
        if let cached = claimExecutionByToken[token] {
            return cached
        }
        let execution = Bridge.ClaimedExecution(
            layerID: layerID,
            admittedGraphs: capability.admittedProducts.map(\.graph),
            clearFunctionsByEffect: Dictionary(uniqueKeysWithValues: capability.admittedProducts.compactMap {
                guard let effect = $0.graph.effects.first?.key else { return nil }
                return (effect, $0.clearFunctions)
            }),
            pairPlan: capability.pairPlan,
            dependencyOwnership: capability.dependencyOwnership,
            sourceRoute: capability.sourceRoute,
            sceneBackgroundRequirement: capability.sceneBackgroundRequirement,
            frameInputContract: capability.frameInputContract,
            supportsTerminalMaterialReplay: capability.supportsTerminalMaterialReplay,
            supportsPlacementSpaceTerminalReplay: capability.supportsPlacementSpaceTerminalReplay,
            supportsSourceSizedSolidEffects: capability.supportsSourceSizedSolidEffects,
            token: token
        )
        claimExecutionByToken[token] = execution
        return execution
    }

    func claim(layerID: Int) -> Bridge.Claim {
        resolvedClaim(
            layerID: layerID,
            recordsClaim: true
        )
    }

    func preflightClaim(layerID: Int) -> Bridge.Claim {
        resolvedClaim(
            layerID: layerID,
            recordsClaim: false
        )
    }

    private func resolvedClaim(
        layerID: Int,
        recordsClaim: Bool
    ) -> Bridge.Claim {
        guard let claim = capabilities.claim(layerID: layerID) else {
            if let reasonCode = capabilities.productAuthorityRejectionReason(
                layerID: layerID
            ) {
                return .rejected(reasonCode: reasonCode)
            }
            return .notMigrated
        }
        guard let capability = capabilities.resolve(claim.token),
              capability.layerID == layerID,
              capability.pairPlan.layerID == layerID,
              capability.effectSubjectsAreConserved else {
            return .rejected(reasonCode: "execution-capability-token-invalid")
        }
        let execution = cachedClaimedExecution(
            token: claim.token,
            layerID: layerID,
            capability: capability
        )
        guard recordsClaim else { return .claimed(execution) }

        lock.lock()
        if let reasonCode = frameLocalFallbacks[layerID] {
            lock.unlock()
            // The existing claim contract remains rejected until the compositor
            // explicitly recognizes this bounded local fallback reason.
            return .rejected(reasonCode: reasonCode)
        }
        guard frameIsActive, framePreparationComplete,
              !frameRequiresDrop, frameFailure == nil,
              let identity = preparedLedgerByLayerID[layerID],
              var ledger = activeByID[identity],
              ledger.layerID == layerID,
              ledger.capabilityToken == claim.token,
              ledger.phase == .allocationCommitted,
              !ledger.claimConsumed else {
            lock.unlock()
            return .rejected(reasonCode: "frame-candidate-not-prepared")
        }
        ledger.claimConsumed = true
        activeByID[identity] = ledger
        frameClaimed += 1
        lock.unlock()
        return .claimed(execution)
    }

    func recordClaimedFailure(reasonCode: String) {
        var emission = Emission()
        lock.lock()
        if frameIsActive {
            emission = claimedFailureLocked(
                reason: reasonCode.isEmpty
                    ? "claimed-execution-failed" : reasonCode
            )
        }
        lock.unlock()
        emit(emission)
    }
}

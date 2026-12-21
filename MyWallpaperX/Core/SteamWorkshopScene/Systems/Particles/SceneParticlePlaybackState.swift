import Foundation
import Metal
import simd

nonisolated final class SceneParticlePlaybackState {
    private nonisolated static let realtimeSimulationStep: TimeInterval = 1.0 / 60.0

    let lifecycleIdentity = UUID()
    var pipelineVariants: SceneParticlePipelineVariant.Preparation { runtime.pipelineVariants }
    var hasPreparedOrdinaryColor: Bool { runtime.hasPreparedOrdinaryColor }
    var hasPreparedReducedColor: Bool { runtime.hasPreparedReducedColor }
    private let runtime: SceneParticleRuntime
    private let hasTurbulence: Bool
    var preparedLayerIDs: Dictionary<Int, Int>.Keys { runtime.layerIndices.keys }
    var pointerControlPointDemands: Set<Int> {
        runtime.pointerControlPointDemands
    }
    private(set) var batches: [SceneParticleDrawBatch]
    /// Resource admission history. Empty batches are valid and do not prove
    /// that a layer produced particles or reached the GPU.
#if DEBUG
    private(set) var stickyBatchLayerIDs: Set<Int> = []
    /// Nonempty batches in committed host frames, retained across dormant
    /// periods. This is producer evidence, not GPU completion or visibility.
    private(set) var committedNonemptyBatchLayerIDs: Set<Int> = []
    private var reportedAudioEvaluationIdentities:
        Set<SceneParticleRuntimeAudioEvaluationIdentity> = []
    private var reportedComponentObservationIdentities:
        Set<SceneParticleRuntimeComponentObservationIdentity>? =
            SceneParticleDefinitionParser.componentObservationEnabled ? [] : nil
    private var didReportComponentObservationTruncation = false
#endif
    private var didTeardown = false
    var hasAudioConsumer: Bool { runtime.hasAudioConsumer }
    var lifecycleSnapshot: SceneParticleRuntimeLifecycleSnapshot {
        runtime.lifecycleSnapshot
    }

    init(
        descriptor: SceneRenderDescriptor,
        preparedAssets: SceneParticleAssetGraph,
        device: MTLDevice,
        textureLoader: SceneTextureLoader = SceneTextureLoader(),
        layerImage: SceneParticleLayerImageEmitterCompilation = .empty,
        colorMipSelection: SceneOrdinaryImageMipSelection? = nil,
        automaticColors: [Int: SceneParticleAutomaticColor] = [:],
        preparedParticleVisibilityLayerIDs: Set<Int> = [],
        initialDynamicValues: SceneDynamicSnapshot = .empty(frameIndex: 0),
        initialPlayback: [Int: SceneParticlePlaybackSnapshot] = [:],
        initialAudioInput: SceneParticleAudioInput = .silent,
        initialSceneTime: Double = 0,
        destroyedAuthoredLayerIDs: Set<Int> = [],
        rootPrewarmBatch: SceneParticleRuntime.RootPrewarmBatch? = nil,
        shouldCancelPrewarm: (@Sendable () -> Bool)? = nil
    ) {
        let layersByID = Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) })
        let authoredWorldFrames = SceneLayerWorldFrameResolver.compute(descriptor: descriptor, byID: layersByID)
        let initialWorldFrames = SceneLayerDynamicWorldFrameResolver.resolve(
            descriptor: descriptor, byID: layersByID, snapshot: initialDynamicValues, staticFrames: authoredWorldFrames
        )
        let runtime = SceneParticleRuntime(
            descriptor: descriptor,
            preparedAssets: preparedAssets,
            device: device,
            textureLoader: textureLoader,
            layerImage: layerImage,
            colorMipSelection: colorMipSelection,
            automaticColors: automaticColors,
            preparedParticleVisibilityLayerIDs:
                preparedParticleVisibilityLayerIDs,
            initialDynamicValues: initialDynamicValues,
            authoredWorldFrames: authoredWorldFrames, initialWorldFrames: initialWorldFrames,
            initialPlayback: initialPlayback,
            initialAudioInput: initialAudioInput, initialSceneTime: initialSceneTime,
            destroyedAuthoredLayerIDs: destroyedAuthoredLayerIDs,
            rootPrewarmBatch: rootPrewarmBatch,
            shouldCancelPrewarm: shouldCancelPrewarm
        )
        self.runtime = runtime
        self.hasTurbulence = preparedAssets.assetsByPath.values.contains { asset in
            asset.definition.operators.contains { $0.kind == .turbulence }
        }
        self.batches = runtime.advance(
            by: 0, timing: .init(sceneTime: initialSceneTime), dynamicValues: initialDynamicValues,
            audioInput: initialAudioInput, layerWorldFrames: initialWorldFrames
        )
#if DEBUG
        stickyBatchLayerIDs.formUnion(self.batches.map(\.layerID))
#endif
    }

    func replaceAutomaticColors(_ updates: [Int: SceneParticleAutomaticColor]) -> Bool {
        guard !didTeardown, runtime.replaceAutomaticColors(updates) else { return false }
        _ = batches.replaceAutomaticColors(updates)
        return true
    }

    func playbackLiveCount(charging: (UInt64) throws -> Void) throws -> Int {
        try runtime.playbackLiveCount(charging: charging)
    }
    var playbackSimulators: [(Int, SceneParticleSimulator)] { didTeardown ? [] : runtime.playbackSimulators }
    func playbackVisibility(layerID: Int, dynamicValues: SceneDynamicSnapshot)
        -> SceneParticlePlaybackVisibility? {
        runtime.playbackVisibility(layerID: layerID, dynamicValues: dynamicValues)
    }
    func installPlaybackCandidate(layerID: Int, state: SceneParticleSimulator.FrameSnapshot,
                                  visibility: SceneParticlePlaybackVisibility?) {
        runtime.installPlaybackCandidate(layerID: layerID, state: state, visibility: visibility)
    }
    func emissionContext(layerID: Int, sceneTime: Double, dynamicValues: SceneDynamicSnapshot,
                         pointerLocalPosition: SIMD3<Double>?, audio: SceneParticleAudioInput,
                         worldFrame: simd_float4x4?) throws -> SceneParticleSimulator.EmissionContext {
        guard !didTeardown else { throw SceneParticleEmissionFailure.unavailable }
        return try runtime.emissionContext(layerID: layerID, sceneTime: sceneTime, dynamicValues: dynamicValues,
            pointerLocalPosition: pointerLocalPosition, audio: audio, worldFrame: worldFrame)
    }
    func clearStoppedPlaybackCaches(_ layerIDs: Set<Int>) {
        guard !layerIDs.isEmpty else { return }
        runtime.clearStoppedPlaybackCaches(layerIDs)
        batches.removeAll { layerIDs.contains($0.layerID) }
    }

    func playbackObservation(layerID: Int) -> SceneParticlePlaybackObservation? {
        runtime.playbackObservation(layerID: layerID)
    }

    func validatePlaybackTransitions(_ transitions: [SceneParticlePlaybackTransition]) -> Bool {
        !didTeardown && runtime.validatePlaybackTransitions(transitions)
    }

    func applyPlaybackTransitions(_ transitions: [SceneParticlePlaybackTransition]) {
        let stopped = Set(transitions.compactMap { transition -> Int? in
            guard transition.action == .stop,
                  let current = runtime.playbackObservation(layerID: transition.layerID),
                  transition.revision > current.revision else { return nil }
            return transition.layerID
        })
        runtime.applyPlaybackTransitions(transitions)
        if !stopped.isEmpty { batches.removeAll { stopped.contains($0.layerID) } }
    }

    /// A prepared surface joins current intent without replaying absent commands.
    func adoptPlayback(_ states: [Int: SceneParticlePlaybackSnapshot]) {
        runtime.adoptPlayback(states)
        clearStoppedPlaybackCaches(Set(states.compactMap { $0.value.intent == .stopped ? $0.key : nil }))
    }

    func advance(
        by simulationFrameDelta: TimeInterval, sceneTime: Double = 0,
        rawFrameDelta: TimeInterval? = nil,
        renderFrameInterval: TimeInterval? = nil,
        dynamicValues: SceneDynamicSnapshot = .empty(frameIndex: 0),
        pointerLocalPositions: [Int: SIMD3<Double>] = [:],
        audioSpectrum: SceneAudioSpectrumSnapshot = .silent,
        layerWorldFrames: [Int: simd_float4x4] = [:]
    ) -> [SceneParticleDrawBatch] {
        guard !didTeardown else { return [] }
        // The simulator returns a new batch array, never this buffer's capacity.
        batches = []
        let frameDelta = rawFrameDelta ?? simulationFrameDelta
        let forceFactor = hasTurbulence && frameDelta > 0.025 ? pow(0.025 / frameDelta, 0.7) : 1
        batches = runtime.advance(
            by: Self.boundedRealtimeSimulationDelta(simulationFrameDelta, renderFrameInterval: renderFrameInterval),
            timing: .init(sceneTime: sceneTime, turbulenceForceFactor: forceFactor),
            dynamicValues: dynamicValues,
            pointerLocalPositions: pointerLocalPositions,
            audioInput: SceneParticleAudioInput(
                left: audioSpectrum.left,
                right: audioSpectrum.right,
                generation: audioSpectrum.generation
            ),
            layerWorldFrames: layerWorldFrames
        )
#if DEBUG
        stickyBatchLayerIDs.formUnion(batches.map(\.layerID))
        for batch in batches where !batch.instances.isEmpty {
            committedNonemptyBatchLayerIDs.insert(batch.layerID)
        }
        publishCommittedAudioEvaluationObservations()
        publishCommittedComponentObservations()
#endif
        return batches
    }

#if DEBUG
    nonisolated struct DebugParticleSnapshot: Encodable {
        let id: String
        let position: [Double]
        let velocity: [Double]
        let color: [Double]
        let alpha: Double
        let size: Double
        let rotation: [Double]
        let angularVelocity: [Double]
        let age: Double
        let lifetime: Double
        let initialColor: [Double]
        let initialAlpha: Double
        let initialSize: Double
        let vortexRadius: Double?

        init(_ particle: SceneParticleState) {
            id = String(particle.id)
            position = Self.vector(particle.position)
            velocity = Self.vector(particle.velocity)
            color = Self.vector(particle.color)
            alpha = particle.alpha
            size = particle.size
            rotation = Self.vector(particle.rotation)
            angularVelocity = Self.vector(particle.angularVelocity)
            age = particle.age
            lifetime = particle.lifetime
            initialColor = Self.vector(particle.initialColor)
            initialAlpha = particle.initialAlpha
            initialSize = particle.initialSize
            vortexRadius = particle.vortexRadius
        }

        static func vector(_ value: SIMD3<Double>) -> [Double] { [value.x, value.y, value.z] }
    }

    nonisolated struct DebugSimulatorSnapshot: Encodable {
        let simulatorIdentity: String
        let simulationTime: Double
        let playbackIntent: Int32
        let playbackRevision: UInt64
        let randomState: String
        let accumulator: Double
        let nextParticleID: String
        let emitters: [SceneParticleEmitterState.DebugSnapshot]
        let particles: [DebugParticleSnapshot]
        let normalizedLives: [Double]
        let dynamicControlPoints: [String: [Double]]
        let dynamicControlPointAngles: [String: [Double]]

        init(_ simulator: SceneParticleSimulator, frame: SceneParticleSimulator.FrameSnapshot) {
            simulatorIdentity = String(UInt(bitPattern: ObjectIdentifier(simulator)))
            simulationTime = frame.simulationTime
            playbackIntent = frame.playback.intent.rawValue
            playbackRevision = frame.playback.revision
            randomState = String(frame.random.state)
            accumulator = frame.accumulator
            nextParticleID = String(frame.nextParticleID)
            emitters = frame.emitters.map(\.debugSnapshot)
            particles = frame.particles.map(DebugParticleSnapshot.init)
            normalizedLives = frame.normalizedLives
            dynamicControlPoints = Dictionary(uniqueKeysWithValues: frame.dynamicControlPoints.map {
                (String($0.key), DebugParticleSnapshot.vector($0.value))
            })
            dynamicControlPointAngles = Dictionary(uniqueKeysWithValues: frame.dynamicControlPointAngles.map {
                (String($0.key), DebugParticleSnapshot.vector($0.value))
            })
        }
    }

    nonisolated struct DebugChildSnapshot: Encodable {
        let systemID: String
        let templateIndex: Int
        let depth: Int
        let spawnScopeID: String?
        let parentParticleID: String?
        let isWorldSpace: Bool
        let origin: [Double]
        let particleOrigins: [String: [Double]]
        let frame: DebugSimulatorSnapshot

        init(_ system: SceneParticleChildRuntime.FrameSnapshot.SystemSnapshot) {
            systemID = String(system.id)
            templateIndex = system.templateIndex
            depth = system.depth
            spawnScopeID = system.spawnScopeID.map(String.init)
            parentParticleID = system.parentParticleID.map(String.init)
            isWorldSpace = system.isWorldSpace
            origin = DebugParticleSnapshot.vector(system.origin)
            particleOrigins = Dictionary(uniqueKeysWithValues: system.particleOrigins.map {
                (String($0.key), DebugParticleSnapshot.vector($0.value))
            })
            frame = DebugSimulatorSnapshot(system.simulator, frame: system.simulatorFrame)
        }
    }

    nonisolated struct DebugLayerSnapshot: Encodable {
        let layerID: Int
        let root: DebugSimulatorSnapshot?
        let children: [DebugChildSnapshot]
        let childNextSeed: String?
        let childNextSystemID: String?
    }

    func debugLayerSnapshots() -> [DebugLayerSnapshot] {
        runtime.layers.map { layer in
            let child = layer.childRuntime?.frameSnapshot()
            return DebugLayerSnapshot(layerID: layer.layerID,
                root: layer.rootRender.map { DebugSimulatorSnapshot($0.simulator, frame: $0.simulator.frameSnapshot()) },
                children: child?.systems.map(DebugChildSnapshot.init) ?? [],
                childNextSeed: child.map { String($0.nextSeed) },
                childNextSystemID: child.map { String($0.nextSystemID) })
        }
    }

    private func publishCommittedComponentObservations() {
        guard reportedComponentObservationIdentities != nil else { return }
        for observation in runtime.consumeComponentObservations() {
            let identity = SceneParticleRuntimeComponentObservationIdentity(observation)
            guard reportedComponentObservationIdentities?.contains(identity) == false else { continue }
            let reportingTruncation = (reportedComponentObservationIdentities?.count ?? 0) >= 8192
            if reportingTruncation {
                guard !didReportComponentObservationTruncation else { continue }
                didReportComponentObservationTruncation = true
            } else {
                reportedComponentObservationIdentities?.insert(identity)
            }
            let value = observation.evaluation
            var payload: [String: Any] = [
                "schemaVersion": 1, "layerID": observation.layerID,
                "particlePath": observation.particlePath,
                "childTemplateIndex": observation.childTemplateIndex as Any? ?? NSNull(),
                "childSystemID": observation.childSystemID as Any? ?? NSNull(),
                "childParticlePath": observation.childParticlePath as Any? ?? NSNull(),
                "category": value.category, "componentIndex": value.componentIndex,
                "kind": value.kind, "stage": value.stage, "reason": value.reason,
                "origin": value.origin, "simulationTime": value.simulationTime,
                "particleID": value.particleID as Any? ?? NSNull(),
                "observationScope": "first-fact-per-template",
                "instanceWitness": "unknown", "finalContribution": "unknown"
            ]
            if reportingTruncation {
                payload["category"] = "observation"
                payload["componentIndex"] = -1
                payload["stage"] = "truncated"
                payload["reason"] = "playback-first-fact-capacity-8192"
            }
            do {
                let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
                NSLog("MWX SCENE PARTICLE COMPONENT OBSERVATION: %@", String(decoding: data, as: UTF8.self))
            } catch {
                NSLog("MWX particle component observation serialization failed: %@", String(describing: error))
            }
        }
    }

    private func publishCommittedAudioEvaluationObservations() {
        for observation in runtime.consumeAudioEvaluationObservations() {
            let evaluation = observation.evaluation
            let identity = SceneParticleRuntimeAudioEvaluationIdentity(
                layerID: observation.layerID,
                particlePath: observation.particlePath,
                componentKind: evaluation.componentKind,
                componentIndex: evaluation.componentIndex
            )
            guard reportedAudioEvaluationIdentities.insert(identity).inserted else {
                continue
            }
            let encodedPath = Data(observation.particlePath.utf8).base64EncodedString()
            NSLog(
                "MWX particle audio: consumer=particle-component layer=%d "
                    + "pathBase64=%@ component=%@ index=%d generation=%llu "
                    + "channel=%d frequencyStart=%d frequencyEnd=%d "
                    + "selectedNonZero=%d route=generic-only",
                observation.layerID,
                encodedPath,
                evaluation.componentKind.rawValue,
                evaluation.componentIndex,
                evaluation.generation,
                evaluation.channel,
                evaluation.frequencyStart,
                evaluation.frequencyEnd,
                evaluation.selectedNonZeroInputCount
            )
        }
    }
#endif

    /// Slow render cadences need their full normal interval. A single extra
    /// fixed step covers jitter while keeping overdue simulation debt bounded.
    nonisolated static func boundedRealtimeSimulationDelta(
        _ simulationFrameDelta: TimeInterval, renderFrameInterval: TimeInterval? = nil
    ) -> TimeInterval {
        guard simulationFrameDelta.isFinite else { return 0 }
        let step = realtimeSimulationStep
        let maximumDelta = max(2 * step, (renderFrameInterval ?? step) + step)
        return min(max(simulationFrameDelta, 0), maximumDelta)
    }

    func retire(layerIDs: Set<Int>) {
        let retired = layerIDs.filter { runtime.layerIndices[$0] != nil }
        guard !retired.isEmpty else { return }
        runtime.retire(layerIDs: retired)
        batches.removeAll { retired.contains($0.layerID) }
    }

    /// Returns one observation for the only successful active -> terminated
    /// transition. Repeated host teardown is deliberately idempotent.
    func teardown(reason: String) -> SceneParticlePlaybackTeardownObservation? {
        guard !didTeardown else { return nil }
        didTeardown = true
        let observation = SceneParticlePlaybackTeardownObservation(
            lifecycleIdentity: lifecycleIdentity,
            reason: reason,
            snapshotBeforeTeardown: runtime.lifecycleSnapshot,
            batchCountBeforeTeardown: batches.count
        )
        batches.removeAll(keepingCapacity: false)
        runtime.teardown()
        return observation
    }

#if DEBUG
    func loadReportLines(descriptor: SceneRenderDescriptor) -> [String] {
        let particleLayers = descriptor.layers.filter { $0.contentKind == "particle" }
        var visibleIDs = SceneLayerVisibility.visibleLayerIDs(in: descriptor)
        // Admission is checked against the same effective visibility as advance.
        for layer in runtime.layers {
            if layer.wasVisible == false { visibleIDs.remove(layer.layerID) }
            if layer.wasVisible == true { visibleIDs.insert(layer.layerID) }
        }
        let visibleLayers = particleLayers.filter { visibleIDs.contains($0.id) }
        let renderableLayers = visibleLayers.filter {
            $0.particleInstanceOverride?.alpha?.isStaticZeroScalar != true
        }
        let batchesByID = Dictionary(grouping: batches, by: \.layerID)
        var lines = [
            "particle authored: \(particleLayers.count)",
            "particle visible: \(visibleLayers.count)",
            "particle lifecycle: id=\(lifecycleIdentity.uuidString) state=active "
                + "layers=\(lifecycleSnapshot.activeLayerCount)"
        ]

        for layer in particleLayers {
            let name = layer.name ?? "(unnamed)"
            guard visibleIDs.contains(layer.id) else {
                lines.append("particle layer \(layer.id) \"\(name)\": skipped hidden")
                continue
            }
            guard layer.particleInstanceOverride?.alpha?.isStaticZeroScalar != true else {
                lines.append("particle layer \(layer.id) \"\(name)\": skipped transparent")
                continue
            }
            guard let batch = batchesByID[layer.id]?.first else {
                lines.append("particle layer \(layer.id) \"\(name)\": unavailable")
                continue
            }
            lines.append(
                "particle layer \(layer.id) \"\(name)\": OK \(batch.texture.width)x\(batch.texture.height) "
                    + "blend=\(batch.renderState.blendMode.rawValue) "
                    + "initial=\(batch.instances.count) perspective=\(batch.usesPerspective) "
                    + "refract=\(batch.refraction != nil)"
            )
        }
        for summary in runtime.childRuntimeSummaries {
            lines.append("particle child runtime \(summary)")
        }
        for value in runtime.diagnostics {
            lines.append(
                "particle diagnostic \(value.kind.rawValue) layer=\(value.layerID.map(String.init) ?? "nil") "
                    + "path=\(value.particlePath) detail=\(value.detail ?? "")"
            )
        }
        lines.append(Self.loadedSummaryLine(
            batchLayerIDs: batches.map(\.layerID),
            visibleLayerCount: renderableLayers.count
        ))
        lines.append(
            "particle sticky loaded: \(stickyBatchLayerIDs.count) / \(renderableLayers.count)"
        )
        lines.append(
            "particle current nonempty: layers=\(Set(batches.filter { !$0.instances.isEmpty }.map(\.layerID)).sorted())"
        )
        lines.append(
            "particle committed nonempty: layers=\(committedNonemptyBatchLayerIDs.sorted())"
        )
        lines.append(
            "particle refract loaded: \(Set(batches.filter { $0.refraction != nil }.map(\.layerID)).count)"
        )
        lines.append("particle initial live: \(batches.reduce(0) { $0 + $1.instances.count })")
        lines.append("particle skipped hidden: \(particleLayers.count - visibleLayers.count)")
        lines.append("particle skipped transparent: \(visibleLayers.count - renderableLayers.count)")
        return lines
    }

    nonisolated static func loadedSummaryLine(
        batchLayerIDs: [Int],
        visibleLayerCount: Int
    ) -> String {
        "particle loaded: \(Set(batchLayerIDs).count) / \(visibleLayerCount)"
    }
#endif
}

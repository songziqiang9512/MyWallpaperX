import Foundation

/// One mutable simulator owns one persistent authored particle-system instance.
///
/// Keep this as reference identity: layer and child runtime containers are value
/// records that are frequently traversed or copied while retaining the same live
/// system. Making the simulator itself a value copied its particle buffers through
/// those records and forced Array COW checks throughout every operator hot path.
nonisolated final class SceneParticleSimulator: @unchecked Sendable {

    private(set) var playback = SceneParticlePlaybackSnapshot()
    let playbackHasWork: Bool?

    let fixedTimeStep: Double
    let maximumParticleCount: Int
#if DEBUG
    private(set) var diagnostics: [SceneParticleSimulationDiagnostic]
    var componentObservation: SceneParticleComponentObservationState?
#endif
    var particles = SceneParticleBuffer()
    /// Birth-state samples whose complete authored lifetime fell inside the
    /// current display callback. They remain lifecycle-dead and event-visible;
    /// Sprite assembly alone may render the sample once before the next advance.
    private var transientRenderBirths: [SceneParticleState] = []
    private(set) var birthEvents: [SceneParticleState] = []
    private(set) var deathEvents: [SceneParticleState] = []
    /// True only inside init-time warmUp; live advance never sets it.
    private var isPrewarming = false
    private(set) var simulationTime = 0.0
    let definition: SceneParticleDefinition
    let instanceOverride: SceneParticleInstanceOverride?
    private(set) var activeInstanceOverride: SceneParticleInstanceOverride? {
        didSet {
            let color = activeInstanceOverride?.color?.value
            if color != oldValue?.color?.value
                || (color == nil && activeInstanceOverride?.normalizedColor?.value != oldValue?.normalizedColor?.value) {
                prepareInstanceColor()
            }
        }
    }
    var birthColorSeed = SIMD3<Double>(repeating: 1)
    private let maximumEmissionDuration: Double?
    /// Read completion from the same emitter state that schedules births.
    /// This also survives frame rollback without a second child deadline.
    var hasFinishedEmission: Bool {
        for index in emitters.indices where !emitters[index].hasFinishedEmission(
            plan: emitterSpawnPlans[index], maximumEmissionDuration: maximumEmissionDuration
        ) { return false }
        return true
    }

    private let layerImageEmissionMap: SceneParticleLayerImageEmissionMap?
    private let worldSpaceFrame: SceneParticleWorldSpaceFrame?
    let rootWorldTranslation: SceneParticleRootWorldTranslationPlan?
    private let hasWorldSpaceMovement: Bool
    /// Immutable operator admission and turbulence data prepared with the definition.
    /// Dynamic audio and speed values are still read on every frame.
    let operatorAudioExecutionAdmission: [Bool]
    /// Launch-stable operator normalization and declaration plans.  Keep all
    /// frame-varying inputs (audio, overrides, particle age/position) live in
    /// the execution helpers.
    var operatorExecutionPlans: [SceneParticleOperatorExecutionPlan]
    let needsWorldControlPointFrame: Bool
    var controlPointFrame: SceneParticleControlPointFrame?
    let maintainsVortexRadius: Bool
    /// Launch-stable control-point identity lookup. Dynamic pointer and
    /// SceneScript values still arrive through `dynamicControlPoints`; only
    /// the authored identity metadata is indexed once for the particle hot
    /// path.
    let controlPointsByID: [Int: SceneParticleControlPoint]
    /// The definition-wide identity/uniqueness gate is immutable. Retain its
    /// result beside the lookup so invalid authored control-point catalogs
    /// fail closed without rescanning for every emitted particle.
    let controlPointSourcesAreValid: Bool
    /// Launch-stable scalar/vector/color initializer projections. Turbulence,
    /// event values and control-point values stay frame-local in their consumers.
    var initializerExecutionPlans: [SceneParticleInitializerExecutionPlan]
    let authoredColorInitializers: [(offset: Int, source: SceneParticleColorInitializerSource)]
    let authoredColorChanges: [(offset: Int, source: SceneParticleColorChangeSource)]
    let authoredColorReference: SIMD3<Double>?
    /// Launch-stable emitter vectors, ranges and admission results. Dynamic
    /// control-point/instance values and random state remain frame-local.
    private let emitterSpawnPlans: [SceneParticleEmitterSpawnPlan]
    private let updatesContinuousEmissionByFrame: Bool
    /// Only these operators own per-particle oscillation cache entries. Keeping
    /// the indices prepared avoids scanning every operator for each death.
    private let positionOscillationOperatorIndices: [Int]
    /// Per-step initial-value reset is only observable for attributes some
    /// operator writes; other attributes already stay at their birth value.
    private let operatorResetsAlpha: Bool
    private let operatorResetsSize: Bool
    private let operatorResetsColor: Bool
    let simulationSeed: UInt64
    private var emitters: [SceneParticleEmitterState]
    var random: SceneParticleRandomGenerator
    private var accumulator = 0.0
    private var nextParticleID: UInt64 = 0
    private(set) var explicitBirthEventStart: Int?
    let explicitInitializerWork: UInt64?
    var normalizedLives: [Double] = []
    var dynamicControlPoints: [Int: SIMD3<Double>] = [:]
    /// The frame gravity conversion and world-space birth directions run
    /// through for the current advance: the caller's per-frame resolution of
    /// the layer's live world transform, falling back to the launch frame.
    var activeWorldSpaceFrame: SceneParticleWorldSpaceFrame?
    var dynamicControlPointAngles: [Int: SIMD3<Double>] = [:]
    var audioInput = SceneParticleAudioInput.silent
#if DEBUG
    /// Sticky per-system identities suppress repeated telemetry after the first
    /// non-silent evaluation. Both this set and its pending events participate
    /// in the existing particle frame transaction, so rejected frames cannot
    /// publish or consume execution evidence.
    var observedNonSilentAudioComponents:
        Set<SceneParticleAudioComponentIdentity> = []
    var pendingAudioEvaluationObservations:
        [SceneParticleAudioEvaluationObservation] = []
#endif
    var eventValueContext: SceneParticleEventValueContext
    private var stepSnapshotRecorder: SceneParticleStepSnapshotRecorder?
    var controlPointConstraintHistory: [SceneParticleControlPointConstraintHistory]
    var positionOscillationCache: [SceneParticleOscillationCacheKey: SceneParticlePositionOscillation] = [:]

    nonisolated init(
        definition: SceneParticleDefinition,
        instanceOverride: SceneParticleInstanceOverride? = nil,
        initialDynamicInstanceOverride: SceneParticleInstanceOverride? = nil,
        initialDynamicControlPoints: [Int: SIMD3<Double>] = [:],
        initialDynamicControlPointAngles: [Int: SIMD3<Double>] = [:],
        initialPlayback: SceneParticlePlaybackSnapshot = .init(),
        childrenPrepared: Bool = false,
        initialAudioInput: SceneParticleAudioInput = .silent,
        initialTiming: SceneParticleFrameTiming = .init(),
        sceneIsOrthographic: Bool = true,
        seed: UInt64 = 0,
        fixedTimeStep: Double = 1.0 / 60.0,
        particleBudget: Int? = nil,
        prewarmStepBudget: Int? = 240,
        shouldCancelPrewarm: (() -> Bool)? = nil,
        maximumEmissionDuration: Double? = nil,
        layerImageEmissionMap: SceneParticleLayerImageEmissionMap? = nil,
        worldSpaceFrame: SceneParticleWorldSpaceFrame? = nil,
        rootWorldTranslation: SceneParticleRootWorldTranslationPlan? = nil,
        controlPointForceEnvironment: SceneParticleControlPointForceEnvironment = .unavailable,
        controlPointFrame: SceneParticleControlPointFrame? = nil,
        collisionBoundsFrame: SceneParticleCollisionBoundsFrame? = nil,
        initialControlPointParticleSpace: SceneParticleControlPointParticleSpace? = nil,
        stepSnapshotPolicies: [SceneParticleStepSnapshotPolicy] = [],
        allowsContinuousFrameUpdate: Bool = false,
        hasChildStreamOrigin: Bool = false,
        eventValueContext: SceneParticleEventValueContext = .unavailable,
        defersInitialWarmup: Bool = false
    ) {
        self.playback = initialPlayback
        self.playbackHasWork = definition.children.isEmpty || childrenPrepared ? definition.preparedPlaybackWork(
            instanceOverride: instanceOverride, hasLayerImageMap: layerImageEmissionMap != nil
        ) : nil
        self.definition = definition
        self.instanceOverride = instanceOverride
        self.activeInstanceOverride = initialDynamicInstanceOverride ?? instanceOverride
        self.dynamicControlPoints = initialDynamicControlPoints
        self.dynamicControlPointAngles = initialDynamicControlPointAngles
        self.audioInput = initialAudioInput
        self.maximumEmissionDuration = maximumEmissionDuration
        self.layerImageEmissionMap = layerImageEmissionMap
        self.worldSpaceFrame = worldSpaceFrame
        self.rootWorldTranslation = rootWorldTranslation
        self.eventValueContext = eventValueContext
        self.hasWorldSpaceMovement = definition.operators.contains(
            where: \.isWorldSpaceMovement
        )
        operatorAudioExecutionAdmission = definition.operators.map {
            !$0.audioResponse.isEnabled || $0.hasBoundedAudioResponse
        }
        operatorExecutionPlans = definition.operators.map {
            SceneParticleOperatorExecutionPlan(
                $0,
                definition: definition, sceneIsOrthographic: sceneIsOrthographic,
                controlPointForceEnvironment: controlPointForceEnvironment
            )
        }
        self.controlPointFrame = controlPointFrame
        maintainsVortexRadius = operatorExecutionPlans.contains { $0.vortex?.pinsOriginRadius == true }
        var controlPointsByID: [Int: SceneParticleControlPoint] = [:]
        var controlPointIdentities: Set<Int> = []
        var controlPointSourcesAreValid = true
        for point in definition.controlPoints {
            guard let id = point.id, (0 ... 7).contains(id),
                  controlPointIdentities.insert(id).inserted else {
                controlPointSourcesAreValid = false
                continue
            }
            controlPointsByID[id] = point
        }
        self.controlPointsByID = controlPointsByID
        self.controlPointSourcesAreValid = controlPointSourcesAreValid
        initializerExecutionPlans = definition.initializers.map {
            SceneParticleInitializerExecutionPlan($0, definition: definition)
        }
        authoredColorInitializers = definition.flags.disablesColorOverrides ? [] : initializerExecutionPlans.enumerated().compactMap {
            guard let source = SceneParticleColorInitializerSource($0.element) else { return nil }
            return ($0.offset, source)
        }
        let tintsColorChanges = authoredColorInitializers.isEmpty && !definition.flags.disablesColorOverrides
        // Explicit emission only budgets a root candidate, without child fan-out.
        explicitInitializerWork = definition.children.isEmpty ? Self.explicitInitializerWork(plans: initializerExecutionPlans) : nil
        var pointConsumers = definition.emitters.compactMap { definition.emitterControlPointSource(for: $0) }
        for plan in initializerExecutionPlans {
            if case let .positionBetweenControlPoints(between?) = plan {
                pointConsumers.append(contentsOf: [between.controlPointStart, between.controlPointEnd])
            }
        }
        var needsConstraintHistory = false
        var colorChanges: [(offset: Int, source: SceneParticleColorChangeSource)] = []
        for (index, plan) in operatorExecutionPlans.enumerated() {
            if tintsColorChanges, operatorAudioExecutionAdmission[index], let change = plan.colorChange {
                colorChanges.append((index, SceneParticleColorChangeSource(change)))
            }
            if let maintain = plan.maintainControlPointDistance {
                pointConsumers.append(contentsOf: [maintain.start, maintain.end])
                needsConstraintHistory = true
            }
            if case let .controlPointRadius(radius?) = definition.operators[index].kind {
                pointConsumers.append(radius.controlPoint)
                needsConstraintHistory = true
            }
        }
        authoredColorChanges = colorChanges
        authoredColorReference = authoredColorInitializers.last?.source.colorReference ?? colorChanges.first?.source.startHSV
        needsWorldControlPointFrame = operatorExecutionPlans.contains { $0.controlPointForce?.sourceSpace == .world }
            || pointConsumers.contains { (controlPointsByID[$0]?.rawFlags ?? 0) & 2 != 0 }
        controlPointConstraintHistory = needsConstraintHistory
            ? Array(repeating: .unavailable, count: definition.operators.count) : []
        let emitterPlans = definition.emitters.map(SceneParticleEmitterSpawnPlan.init)
        emitterSpawnPlans = emitterPlans
        updatesContinuousEmissionByFrame = if allowsContinuousFrameUpdate, stepSnapshotPolicies.isEmpty,
           emitterPlans.count == 1, let emitter = emitterPlans.first,
           case .disabled = emitter.initialDelayAdmission, case .disabled = emitter.periodicEmissionAdmission,
           (emitter.rate ?? 5) > 0, (emitter.instantaneousCount ?? 0) == 0, !emitter.limitsToOnePerFrame,
           emitter.durationLimit(fallback: maximumEmissionDuration) == nil {
            definition.operators.allSatisfy {
                switch $0.kind {
                case .movement, .controlPointAttract, .alphaFade, .alphaChange, .sizeChange, .colorChange: true
                default: false
                }
            }
        } else { false }
        positionOscillationOperatorIndices = definition.operators.indices.filter {
            definition.operators[$0].kind == .oscillatePosition
        }
        var resetsAlpha = false
        var resetsSize = false
        var resetsColor = false
        for operatorValue in definition.operators {
            switch operatorValue.kind {
            case .alphaFade, .alphaChange, .oscillateAlpha:
                resetsAlpha = true
            case let .remapValue(.scalar(plan)?):
                if case .opacity = plan.consumer { resetsAlpha = true }
            case .sizeChange, .oscillateSize:
                resetsSize = true
            case .colorChange, .inheritEventValue:
                resetsColor = true
            case .movement, .angularMovement, .oscillatePosition,
                 .controlPointAttract, .controlPointRadius,
                 .maintainControlPointDistance, .turbulence, .boids, .vortex,
                 .capVelocity, .remapValue, .reduceMovement, .collisionPlane,
                 .collisionSphere, .collisionBounds, .unsupported:
                break
            }
        }
        operatorResetsAlpha = resetsAlpha
        operatorResetsSize = resetsSize
        operatorResetsColor = resetsColor
        self.stepSnapshotRecorder = stepSnapshotPolicies.isEmpty ? nil
            : SceneParticleStepSnapshotRecorder(policies: stepSnapshotPolicies)
        self.simulationSeed = seed
        self.fixedTimeStep = fixedTimeStep.isFinite && fixedTimeStep > 0 ? fixedTimeStep : 1.0 / 60.0
        let authoredMaximum = min(max(definition.maximumCount ?? 1, 0), 20_000)
        maximumParticleCount = min(authoredMaximum, max(particleBudget ?? authoredMaximum, 0))
#if DEBUG
        componentObservation = definition.componentObservationSources.map {
            SceneParticleComponentObservationState(sources: $0)
        }
        componentObservation?.origin = "prewarm"
        diagnostics = SceneParticleSimulationMath.diagnostics(
            definition, instanceOverride, eventValueContext: eventValueContext,
            controlPointForceEnvironment: controlPointForceEnvironment
        )
#endif
        emitters = definition.emitters.indices.map {
            SceneParticleEmitterState(seed: seed, emitterIndex: $0)
        }
        random = SceneParticleRandomGenerator(state: seed)
        prepareInstanceColor()
        // Prewarmed world-space systems use the launch frame in the same emit/apply path as advance.
        activeWorldSpaceFrame = worldSpaceFrame
        if !defersInitialWarmup {
            completeInitialWarmup(timing: initialTiming, stepBudget: prewarmStepBudget,
                                  controlPointParticleSpace: initialControlPointParticleSpace,
                                  collisionBoundsFrame: collisionBoundsFrame,
                                  hasChildStreamOrigin: hasChildStreamOrigin, shouldCancel: shouldCancelPrewarm)
        }
    }

    func completeInitialWarmup(
        timing: SceneParticleFrameTiming, stepBudget: Int? = nil,
        controlPointParticleSpace: SceneParticleControlPointParticleSpace? = nil,
        collisionBoundsFrame: SceneParticleCollisionBoundsFrame?,
        hasChildStreamOrigin: Bool = false, shouldCancel: (() -> Bool)?
    ) {
        warmUp(duration: definition.startTime ?? 0, stepBudget: stepBudget, timing: timing,
               controlPointParticleSpace: controlPointParticleSpace,
               collisionBoundsFrame: collisionBoundsFrame,
               hasChildStreamOrigin: hasChildStreamOrigin,
               shouldCancel: shouldCancel)
#if DEBUG
        componentObservation?.origin = "live"
#endif
        birthEvents.removeAll(keepingCapacity: true)
        deathEvents.removeAll(keepingCapacity: true)
    }

    func applyPlaybackTransition(_ transition: SceneParticlePlaybackTransition) {
        guard transition.revision > playback.revision else { return }
        switch transition.action {
        case .play:
            if playback.intent == .stopped || hasFinishedEmission {
                for index in emitters.indices { emitters[index].rearm() }
            }
            playback.intent = .playing
        case .emit: break // Birth is installed only from the validated candidate.
        case .pause: playback.intent = .paused
        case .stop:
            playback.intent = .stopped
            for index in emitters.indices { emitters[index].rearm() }
            discardPopulationForPlayback()
        }
        playback.revision = transition.revision
    }

    /// Revision can advance through emits while this surface is still preparing.
    func adoptPlayback(_ state: SceneParticlePlaybackSnapshot) {
        if state.intent == .stopped || (state.intent == .playing && playback.intent == .stopped) {
            for index in emitters.indices { emitters[index].rearm() }
        }
        playback = state
        if state.intent == .stopped { discardPopulationForPlayback() }
    }

    /// Completed emitters and author pause/stop intent survive visibility changes.
    func restartPopulationForVisibility() {
        for index in emitters.indices where playback.intent == .playing && !emitters[index].hasFinishedEmission(
            plan: emitterSpawnPlans[index], maximumEmissionDuration: maximumEmissionDuration
        ) { emitters[index].rearm() }
        discardPopulationForPlayback()
    }

    nonisolated func advance(
        by duration: Double,
        timing: SceneParticleFrameTiming = .init(),
        dynamicControlPoints: [Int: SIMD3<Double>] = [:],
        dynamicControlPointAngles: [Int: SIMD3<Double>] = [:],
        dynamicInstanceOverride: SceneParticleInstanceOverride? = nil,
        audioInput: SceneParticleAudioInput = .silent,
        worldSpaceFrameOverride: SceneParticleWorldSpaceFrame? = nil,
        controlPointFrame: SceneParticleControlPointFrame? = nil,
        collisionBoundsFrame: SceneParticleCollisionBoundsFrame? = nil,
        controlPointParticleSpace: SceneParticleControlPointParticleSpace? = nil,
        hasChildStreamOrigin: Bool = false,
        allowsEmission: Bool = true
    ) {
        let intent = playback.intent
        if !allowsEmission { playback.intent = .paused }
        defer { playback.intent = intent }
        transientRenderBirths.removeAll(keepingCapacity: true)
        self.dynamicControlPoints = dynamicControlPoints
        self.dynamicControlPointAngles = dynamicControlPointAngles
        activeInstanceOverride = dynamicInstanceOverride ?? instanceOverride
        self.audioInput = audioInput
        activeWorldSpaceFrame = worldSpaceFrameOverride ?? worldSpaceFrame
        self.controlPointFrame = controlPointFrame
        guard duration.isFinite, duration > 0 else { return }
        let birthEventStart = explicitBirthEventStart ?? birthEvents.count
        explicitBirthEventStart = nil
        let deathEventStart = deathEvents.count
        let rate = max(0, overrideScalar(activeInstanceOverride?.rate))
        if updatesContinuousEmissionByFrame {
            step(by: duration * rate, timing: timing, rate: rate,
                 controlPointParticleSpace: controlPointParticleSpace,
                 collisionBoundsFrame: collisionBoundsFrame, hasChildStreamOrigin: hasChildStreamOrigin,
                 updatesByFrame: true)
        } else {
            for index in emitters.indices { emitters[index].beginFrame() }
            accumulator += duration
            let simulationStep = fixedTimeStep * rate
            while accumulator + 1e-12 >= fixedTimeStep {
                step(by: simulationStep, timing: timing, rate: rate,
                     controlPointParticleSpace: controlPointParticleSpace,
                     collisionBoundsFrame: collisionBoundsFrame, hasChildStreamOrigin: hasChildStreamOrigin)
                accumulator -= fixedTimeStep
            }
            if accumulator < 0 { accumulator = 0 }
        }
        publishTransientRenderBirths(
            birthEventStart: birthEventStart,
            deathEventStart: deathEventStart
        )
    }

    /// Returns the authored-order Sprite sample set for the current display
    /// call. Ordinary samples share live storage; materialization and sorting
    /// only happen when a particle was born and died entirely between callbacks.
    nonisolated func renderParticlesForCurrentAdvance() -> ArraySlice<SceneParticleState> {
        guard !transientRenderBirths.isEmpty else { return particles.liveParticles }
        var result = Array(particles)
        result.reserveCapacity(particles.count + transientRenderBirths.count)
        result.append(contentsOf: transientRenderBirths)
        result.sort { $0.id < $1.id }
        return result[...]
    }

    /// Current-callback diagnostic used by lifecycle/performance validation.
    /// Zero means the ordinary persistent render path stayed active.
    nonisolated var transientRenderSampleCount: Int {
        transientRenderBirths.count
    }

    nonisolated func consumeBirthEvents() -> [SceneParticleState] {
        defer { birthEvents.removeAll(keepingCapacity: true); explicitBirthEventStart = nil }
        return birthEvents
    }

    nonisolated func consumeDeathEvents() -> [SceneParticleState] {
        defer { deathEvents.removeAll(keepingCapacity: true) }
        return deathEvents
    }

    nonisolated func consumeStepSnapshots() -> [SceneParticleStepSnapshotPolicy: [SceneParticleStepSnapshot]] {
        stepSnapshotRecorder?.consume(particles: particles) ?? [:]
    }

    /// Captures mutable simulation state before a frame is admitted. The
    /// runtime keeps immutable definition/operator data shared; only the
    /// frame-varying state is copied and can be restored on host rejection.
    nonisolated func frameSnapshot() -> FrameSnapshot {
        var snapshot = FrameSnapshot(
            playback: playback,
            particles: particles,
            transientRenderBirths: transientRenderBirths,
            birthEvents: birthEvents,
            deathEvents: deathEvents,
            simulationTime: simulationTime,
            activeInstanceOverride: activeInstanceOverride,
            activeWorldSpaceFrame: activeWorldSpaceFrame,
            controlPointFrame: controlPointFrame,
            explicitBirthEventStart: explicitBirthEventStart,
            emitters: emitters,
            random: random,
            accumulator: accumulator,
            nextParticleID: nextParticleID,
            normalizedLives: normalizedLives,
            dynamicControlPoints: dynamicControlPoints,
            dynamicControlPointAngles: dynamicControlPointAngles,
            audioInput: audioInput,
            eventValueContext: eventValueContext,
            stepSnapshotRecorder: stepSnapshotRecorder,
            positionOscillationCache: positionOscillationCache,
            controlPointConstraintHistory: controlPointConstraintHistory
        )
#if DEBUG
        snapshot.diagnostics = diagnostics
        snapshot.observedNonSilentAudioComponents = observedNonSilentAudioComponents
        snapshot.pendingAudioEvaluationObservations = pendingAudioEvaluationObservations
        snapshot.componentObservation = componentObservation
#endif
        return snapshot
    }

    nonisolated func restoreFrame(_ snapshot: FrameSnapshot) {
        playback = snapshot.playback
        particles = snapshot.particles
        transientRenderBirths = snapshot.transientRenderBirths
        birthEvents = snapshot.birthEvents
        deathEvents = snapshot.deathEvents
        simulationTime = snapshot.simulationTime
        activeInstanceOverride = snapshot.activeInstanceOverride
        activeWorldSpaceFrame = snapshot.activeWorldSpaceFrame
        controlPointFrame = snapshot.controlPointFrame
        explicitBirthEventStart = snapshot.explicitBirthEventStart
        emitters = snapshot.emitters
        random = snapshot.random
        accumulator = snapshot.accumulator
        nextParticleID = snapshot.nextParticleID
        normalizedLives = snapshot.normalizedLives
        dynamicControlPoints = snapshot.dynamicControlPoints
        dynamicControlPointAngles = snapshot.dynamicControlPointAngles
        audioInput = snapshot.audioInput
#if DEBUG
        diagnostics = snapshot.diagnostics
        observedNonSilentAudioComponents = snapshot.observedNonSilentAudioComponents
        pendingAudioEvaluationObservations = snapshot.pendingAudioEvaluationObservations
        componentObservation = snapshot.componentObservation
#endif
        eventValueContext = snapshot.eventValueContext
        stepSnapshotRecorder = snapshot.stepSnapshotRecorder
        positionOscillationCache = snapshot.positionOscillationCache
        controlPointConstraintHistory = snapshot.controlPointConstraintHistory
    }

    private nonisolated func publishTransientRenderBirths(
        birthEventStart: Int,
        deathEventStart: Int
    ) {
        guard birthEventStart < birthEvents.count,
              deathEventStart < deathEvents.count
        else { return }
        let birthRange = birthEventStart ..< birthEvents.count
        for death in deathEvents[deathEventStart...] {
            guard let birth = birthEvent(in: birthRange, matching: death.id) else {
                continue
            }
            transientRenderBirths.append(birth)
        }
    }

    /// Birth identities are globally monotonic, so the current-callback suffix
    /// is ordered even when deaths from multiple fixed steps are not. Binary
    /// search keeps the no-intersection steady-state path allocation-free; the
    /// transient array only grows after a real same-callback match.
    private nonisolated func birthEvent(
        in range: Range<Int>,
        matching identity: UInt64
    ) -> SceneParticleState? {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            let candidate = birthEvents[middle]
            if candidate.id < identity {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        guard lower < range.upperBound, birthEvents[lower].id == identity else {
            return nil
        }
        return birthEvents[lower]
    }

    nonisolated func updateFollowEventValues(_ values: SceneParticleEventValues) {
        guard case .follow = eventValueContext else { return }
        eventValueContext = .follow(values)
    }

    private nonisolated func warmUp(
        duration: Double, stepBudget: Int?, timing: SceneParticleFrameTiming,
        controlPointParticleSpace: SceneParticleControlPointParticleSpace?,
        collisionBoundsFrame: SceneParticleCollisionBoundsFrame?,
        hasChildStreamOrigin: Bool,
        shouldCancel: (() -> Bool)?
    ) {
        guard duration != 0 else { return }
        let requestedSteps = (duration / fixedTimeStep).rounded(.up)
        guard duration.isFinite, duration > 0, requestedSteps.isFinite,
              requestedSteps < Double(Int.max) else {
#if DEBUG
            diagnostics.append(.init(kind: .prewarmInvalidDuration, componentName: nil))
#endif
            return
        }
        // Roots complete on the worker; ordinary child construction keeps its step bound.
        let requestedCount = Int(requestedSteps)
        let count = stepBudget.map { min(requestedCount, max($0, 0)) }
            ?? requestedCount
        var completedSteps = 0
        var remaining = duration
#if DEBUG
        var cancelled = false
#endif
        isPrewarming = true
        defer { isPrewarming = false }
        let rate = max(0, overrideScalar(activeInstanceOverride?.rate))
        for _ in 0..<count {
            if shouldCancel?() == true {
#if DEBUG
                cancelled = true
#endif
                break
            }
            for index in emitters.indices { emitters[index].beginFrame() }
            let slice = min(fixedTimeStep, remaining)
            guard slice > 0 else { break }
            step(by: slice, timing: timing, rate: rate,
                 controlPointParticleSpace: controlPointParticleSpace,
                 collisionBoundsFrame: collisionBoundsFrame, hasChildStreamOrigin: hasChildStreamOrigin)
            completedSteps += 1
            // These events have never been replayed to children after warmup.
            // Drain per step so a long, short-lived emitter cannot retain its
            // entire prehistory. The bounded trail recorder remains intact.
            birthEvents.removeAll(keepingCapacity: true)
            deathEvents.removeAll(keepingCapacity: true)
            remaining -= slice
        }
#if DEBUG
        if completedSteps < requestedCount {
            diagnostics.append(.init(
                kind: .prewarmBudgetExceeded,
                componentName: "requested=\(duration),simulated=\(simulationTime),steps=\(completedSteps)"
                    + (cancelled ? ",cancelled=true" : "")
            ))
        }
#endif
    }

    private nonisolated func step(
        by duration: Double, timing: SceneParticleFrameTiming, rate: Double,
        controlPointParticleSpace: SceneParticleControlPointParticleSpace?,
        collisionBoundsFrame: SceneParticleCollisionBoundsFrame?, hasChildStreamOrigin: Bool,
        updatesByFrame: Bool = false
    ) {
        guard duration != 0 else { return }
        guard duration.isFinite, Float(simulationTime + duration).isFinite else {
#if DEBUG
            let diagnostic = SceneParticleSimulationDiagnostic(
                kind: .invalidSimulationTime, componentName: "rate"
            )
            if !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
#endif
            return
        }
        if updatesByFrame { retireExpiredParticles(advancingAgeBy: duration) }
        let existingParticleIDUpperBound = nextParticleID
        if playback.intent == .playing {
            let emitterWorldFrame = controlPointParticleSpace == nil ? activeWorldSpaceFrame : nil
            for index in definition.emitters.indices {
                emit(index: index, duration: duration, sceneTime: timing.sceneTime, rate: rate,
                     worldSpaceFrame: emitterWorldFrame, hasChildStreamOrigin: hasChildStreamOrigin)
            }
        }
        let countDelta = particles.count - normalizedLives.count
        if countDelta > 0 {
            normalizedLives.reserveCapacity(particles.count)
            normalizedLives.append(contentsOf: repeatElement(0, count: countDelta))
        } else if countDelta < 0 {
            normalizedLives.removeLast(-countDelta)
        }
        let resetsAlpha = operatorResetsAlpha
        let resetsSize = operatorResetsSize
        let resetsColor = operatorResetsColor
        normalizedLives.withUnsafeMutableBufferPointer { lives in
            particles.withUnsafeMutableBufferPointer { buffer in
                for index in buffer.indices {
                    if resetsAlpha { buffer[index].alpha = buffer[index].initialAlpha }
                    if resetsSize { buffer[index].size = buffer[index].initialSize }
                    if resetsColor { buffer[index].color = buffer[index].initialColor }
                    // Newborns can move on their birth step while remaining at age zero.
                    if !updatesByFrame && buffer[index].id < existingParticleIDUpperBound {
                        buffer[index].age += duration
                    }
                    lives[index] = min(max(
                        buffer[index].age / max(buffer[index].lifetime, 1e-12), 0
                    ), 1)
                }
            }
        }
        for operatorIndex in definition.operators.indices {
            apply(operatorIndex: operatorIndex, duration: duration, timing: timing, rate: rate,
                  existingParticleIDUpperBound: existingParticleIDUpperBound,
                  controlPointParticleSpace: controlPointParticleSpace,
                  collisionBoundsFrame: collisionBoundsFrame, recordsTrail: stepSnapshotRecorder != nil,
                  movesBeforeDrag: updatesByFrame)
        }
        if !updatesByFrame { retireExpiredParticles(advancingAgeBy: 0) }
        simulationTime += duration
        stepSnapshotRecorder?.record(duration: duration, particles: particles)
    }

    private nonisolated func retireExpiredParticles(advancingAgeBy ageAdvance: Double) {
        // A leading range of deaths can be removed in bulk. If a later
        // death splits the survivors, move the visited range only once.
        var leadingDeaths = 0
        var writeIndex: Int?
        let tracksOscillation = !positionOscillationOperatorIndices.isEmpty
        // The payload sample is 265 bytes (272-byte stride); copying it per
        // particle per step dominates the scan. Only deaths with a consumer
        // need the copy, and warmup produces no event consumer at all.
        let needsDeathPayload = !isPrewarming || tracksOscillation
        particles.withUnsafeMutableBufferPointer { buffer in
            for readIndex in buffer.indices {
                if ageAdvance > 0 { buffer[readIndex].age += ageAdvance }
                if buffer[readIndex].age + 1e-12 >= buffer[readIndex].lifetime {
                    if needsDeathPayload {
                        let particle = buffer[readIndex]
                        if tracksOscillation {
                            for operatorIndex in positionOscillationOperatorIndices {
                                positionOscillationCache.removeValue(forKey: .init(
                                    particleID: particle.id, operatorIndex: operatorIndex
                                ))
                            }
                        }
                        if !isPrewarming { deathEvents.append(particle) }
                    }
                    if readIndex == leadingDeaths {
                        leadingDeaths += 1
                    } else if writeIndex == nil {
                        let visitedSurvivors = readIndex - leadingDeaths
                        if leadingDeaths > 0 {
                            for index in 0..<visitedSurvivors {
                                buffer[index] = buffer[index + leadingDeaths]
                            }
                        }
                        writeIndex = visitedSurvivors
                    }
                } else if let destination = writeIndex {
                    buffer[destination] = buffer[readIndex]
                    writeIndex = destination + 1
                }
            }
        }
        if let survivorCount = writeIndex {
            particles.removeLast(particles.count - survivorCount)
        } else if leadingDeaths > 0 {
            particles.removeLeading(leadingDeaths)
        }
    }

    private nonisolated func emit(
        index: Int, duration: Double, sceneTime: Double, rate: Double,
        worldSpaceFrame: SceneParticleWorldSpaceFrame?, hasChildStreamOrigin: Bool
    ) {
        let emitter = definition.emitters[index]
#if DEBUG
        componentObservation?.record("emitter", index, "attempted", reason: "natural-emission-dispatch", time: simulationTime)
#endif
        if case .unsupported = emitter.kind {
#if DEBUG
            componentObservation?.record("emitter", index, "unsupported", reason: "unknown-emitter-kind", time: simulationTime)
#endif
            return
        }
        let spawnPlan = emitterSpawnPlans[index]
        guard let emitterFrame = definition.emitterControlPointFrame(
            for: emitter, instanceOverride: activeInstanceOverride,
            dynamicControlPoints: dynamicControlPoints,
            dynamicControlPointAngles: dynamicControlPointAngles,
            controlPointsByID: controlPointsByID,
            controlPointSourcesAreValid: controlPointSourcesAreValid,
            preparedOrigin: spawnPlan.origin, controlPointFrame: controlPointFrame,
            worldSpaceFrame: worldSpaceFrame, hasChildStreamOrigin: hasChildStreamOrigin
        ) else {
#if DEBUG
            componentObservation?.record("emitter", index, "unavailable", reason: "control-point-frame-unavailable", time: simulationTime)
#endif
            return
        }
        guard let audioScale = emissionAudioScale(
            for: spawnPlan, emitterIndex: index
        ) else {
#if DEBUG
            componentObservation?.record("emitter", index, "unavailable", reason: "audio-response-plan-unavailable", time: simulationTime)
#endif
            return
        }
        // A scaled step may span many random windows. Reject before advancing
        // this emitter's schedule or RNG; at most 1024 full windows plus the
        // currently partial window can be visited by an accepted step.
        if case let .supported(periodic) = spawnPlan.periodicEmissionAdmission,
           duration > min(periodic.minimumDuration, periodic.minimumDelay) * 1024 {
#if DEBUG
            let diagnostic = SceneParticleSimulationDiagnostic(
                kind: .invalidEmitterState, componentName: "periodic-budget:\(index)"
            )
            if !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
            componentObservation?.record("emitter", index, "rejected", reason: "periodic-window-budget", time: simulationTime)
#endif
            return
        }
        let countScale = effectiveCountOverride
        let count: Int
        switch emitters[index].scheduledEmissionCount(
            plan: spawnPlan, stepDuration: duration,
            maximumEmissionDuration: maximumEmissionDuration,
            countScale: countScale, audioScale: audioScale,
            maximumCount: maximumParticleCount
        ) {
        case .inactive:
#if DEBUG
            componentObservation?.record("emitter", index, "unknown", reason: "schedule-inactive-or-unavailable", time: simulationTime)
#endif
            return
        case .invalidAccumulator:
#if DEBUG
            let diagnostic = SceneParticleSimulationDiagnostic(
                kind: .invalidEmitterState, componentName: "emission:\(index)"
            )
            if !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
            componentObservation?.record("emitter", index, "rejected", reason: "nonfinite-emission-accumulator", time: simulationTime)
#endif
            return
        case let .count(requested):
            count = min(requested, maximumParticleCount - particles.count)
        }
#if DEBUG
        componentObservation?.record("emitter", index, "evaluated", reason: "scheduled-count-evaluated", time: simulationTime)
        if count == 0 { componentObservation?.record("emitter", index, "not-triggered", reason: "zero-admitted-count", time: simulationTime) }
#endif
        let worldSpeedBasis = emitterFrame.usesWorldSphereBasis && !hasWorldSpaceMovement ? worldSpaceFrame : nil
        for _ in 0..<count {
            if let particle = makeParticle(
                emitter, spawnPlan: spawnPlan, frame: emitterFrame, sceneTime: sceneTime, rate: rate,
                worldSpeedBasis: worldSpeedBasis
            ) {
                appendBirth(particle)
#if DEBUG
                componentObservation?.record("emitter", index, "accepted-birth", reason: "natural-birth-appended", time: simulationTime, particleID: particle.id)
#endif
            } else {
#if DEBUG
                componentObservation?.record("emitter", index, "rejected", reason: "birth-construction-rejected", time: simulationTime)
#endif
            }
        }
    }

    func appendBirth(_ particle: SceneParticleState) {
        particles.append(particle)
        if !isPrewarming { birthEvents.append(particle) }
    }

    func emitExplicitly(count: Int, context: EmissionContext,
                        chargeWork: (UInt64) throws -> Void) throws {
#if DEBUG
        let observationOrigin = componentObservation?.origin
        componentObservation?.origin = "explicit"
        defer { if let observationOrigin { componentObservation?.origin = observationOrigin } }
        componentObservation?.record("emitter", 0, "attempted", reason: "explicit-emission-command", time: simulationTime)
#endif
        guard (0...1024).contains(count), playbackHasWork != nil,
              let initializerWork = explicitInitializerWork else { throw SceneParticleEmissionFailure.unavailable }
        guard count <= maximumParticleCount - particles.count else { throw SceneParticleEmissionFailure.budgetExceeded }
        guard UInt64(count) <= UInt64.max - nextParticleID else { throw SceneParticleEmissionFailure.staleIdentity }
        guard count > 0 else { return }
        dynamicControlPoints = context.controlPoints
        dynamicControlPointAngles = context.controlPointAngles
        activeInstanceOverride = context.instanceOverride ?? instanceOverride
        audioInput = context.audio
        activeWorldSpaceFrame = context.worldFrame ?? worldSpaceFrame
        controlPointFrame = context.controlPointFrame
        if explicitBirthEventStart == nil { explicitBirthEventStart = birthEvents.count }
        let rate = max(0, overrideScalar(activeInstanceOverride?.rate))
        // A burst has one total count. Rotate its remainder across emitters
        // using the birth ID and resolve each participating control frame once.
        let emitterCount = emitterSpawnPlans.count
        guard emitterCount > 0 else { throw SceneParticleEmissionFailure.unavailable }
        let start = Int(nextParticleID % UInt64(emitterCount))
        for offset in 0..<min(count, emitterCount) {
            let index = (start + offset) % emitterCount
            let emitter = definition.emitters[index]
            guard let frame = definition.emitterControlPointFrame(
                    for: emitter, instanceOverride: activeInstanceOverride,
                    dynamicControlPoints: dynamicControlPoints,
                    dynamicControlPointAngles: dynamicControlPointAngles,
                    controlPointsByID: controlPointsByID,
                    controlPointSourcesAreValid: controlPointSourcesAreValid,
                    preparedOrigin: emitterSpawnPlans[index].origin, controlPointFrame: controlPointFrame,
                    worldSpaceFrame: activeWorldSpaceFrame) else {
                throw SceneParticleEmissionFailure.unavailable
            }
            for _ in stride(from: offset, to: count, by: emitterCount) {
                try chargeWork(1 + 8 + initializerWork)
                guard let particle = makeParticle(emitter, spawnPlan: emitterSpawnPlans[index], frame: frame,
                    sceneTime: context.sceneTime, rate: rate, strict: true) else {
                    throw SceneParticleEmissionFailure.unavailable
                }
                appendBirth(particle)
#if DEBUG
                componentObservation?.record("emitter", index, "accepted-birth", reason: "explicit-birth-appended", time: simulationTime, particleID: particle.id)
#endif
            }
        }
    }

    private nonisolated func makeParticle(
        _ emitter: SceneParticleEmitter,
        spawnPlan: SceneParticleEmitterSpawnPlan,
        frame: SceneParticleEmitterControlPointFrame,
        sceneTime: Double, rate: Double,
        worldSpeedBasis: SceneParticleWorldSpaceFrame? = nil,
        strict: Bool = false
    ) -> SceneParticleState? {
        guard spawnPlan.hasValidShapeInputs,
              let speedMinimum = spawnPlan.speedMinimum,
              let speedMaximum = spawnPlan.speedMaximum else { return nil }
        var velocity = SIMD3<Double>.zero
        let relative: SIMD3<Double>
        let launchVector: SIMD3<Double>
        switch emitter.kind {
        case .sphereRandom:
            (relative, launchVector) = randomSphereBirth(spawnPlan)
        case .boxRandom:
            relative = randomBoxOffset(spawnPlan)
            launchVector = relative
        case .layerImage:
            guard let point = layerImageEmissionMap?.sample(using: &random) else { return nil }
            relative = point
            launchVector = point
        case .unsupported:
            return nil
        }
        let position = frame.position(for: relative)
        let speed = random.value(speedMinimum, speedMaximum)
        if speed != 0 {
            let localLength = SceneParticleSimulationMath.length(launchVector)
            if localLength > 1e-12 {
                let length = worldSpeedBasis.map {
                    SceneParticleSimulationMath.length($0.worldParticleDirection(launchVector))
                } ?? localLength
                velocity += launchVector / length * speed
            }
        }

        var particle = SceneParticleState(
            id: nextParticleID, position: position, velocity: velocity,
            color: birthColorSeed, alpha: 1, size: 1,
            rotation: .zero, angularVelocity: .zero, age: 0, lifetime: 1,
            initialColor: SIMD3(repeating: 1), initialAlpha: 1, initialSize: 1
        )
        nextParticleID &+= 1
        guard applyInitializers(to: &particle, sceneTime: sceneTime, rate: rate, strict: strict,
                                emitterControlPointOrigin: frame.controlPointOrigin) else { return nil }
        particle.velocity = frame.direction(for: particle.velocity)
        applyInstanceOverride(to: &particle)
        if hasWorldSpaceMovement, let activeWorldSpaceFrame {
            particle.velocity = activeWorldSpaceFrame.localDirection(particle.velocity)
        }
        if rootWorldTranslation != nil, let activeWorldSpaceFrame {
            particle.position += activeWorldSpaceFrame.birthPositionOffset
        }
        particle.initialColor = particle.color
        particle.initialAlpha = particle.alpha
        particle.initialSize = particle.size
        return particle.lifetime > 0 && acceptsBirthResult(particle) ? particle : nil
    }

    /// Validate the multiplied birth state before retaining it or narrowing to
    /// the Float GPU ABI. A bad new particle must not poison existing peers.
    private nonisolated func acceptsBirthResult(_ particle: SceneParticleState) -> Bool {
        if Float(particle.lifetime).isFinite && Float(particle.size).isFinite
            && Float(particle.alpha).isFinite
            && SceneParticleSimulationMath.isGPUFinite(particle.color)
            && SceneParticleSimulationMath.isGPUFinite(particle.position)
            && SceneParticleSimulationMath.isGPUFinite(particle.velocity)
            && SceneParticleSimulationMath.isGPUFinite(particle.rotation)
            && SceneParticleSimulationMath.isGPUFinite(particle.angularVelocity) {
            return true
        }
#if DEBUG
        let diagnostic = SceneParticleSimulationDiagnostic(
            kind: .invalidEmitterState, componentName: "particle-initialization"
        )
        if !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
#endif
        return false
    }

    /// Reject only this particle's unsafe operator result, before either half
    /// of the integration is committed or narrowed to the GPU's Float ABI.
    @inline(__always)
    nonisolated func acceptsMotionResult(
        _ velocity: SIMD3<Double>, _ position: SIMD3<Double>, component: String
    ) -> Bool {
        if SceneParticleSimulationMath.isGPUFinite(velocity)
            && SceneParticleSimulationMath.isGPUFinite(position) {
            return true
        }
#if DEBUG
        let diagnostic = SceneParticleSimulationDiagnostic(
            kind: .invalidOperatorState, componentName: component
        )
        if !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
        if let index = componentObservation?.activeOperatorIndex {
            componentObservation?.record("operator", index, "rejected", reason: "nonfinite-motion-result", time: simulationTime)
        }
#endif
        return false
    }

}

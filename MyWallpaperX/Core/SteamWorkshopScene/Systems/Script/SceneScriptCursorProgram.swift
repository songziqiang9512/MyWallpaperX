import Foundation

/// Executes authored cursor callbacks against the shared scene VM. Hit
/// testing remains a typed host responsibility; JavaScript receives immutable
/// world/local positions and can only publish through existing mutation paths.
nonisolated final class SceneScriptCursorProgram: @unchecked Sendable {
    let bindings: [SceneScriptCursorBinding]
    private let generation: UInt64
    private var previousHits: [Int: SceneScriptCursorHit] = [:]
    private var capturedHits: [Int: SceneScriptCursorHit] = [:]
    private var previousPointerPosition: SIMD2<Float>?
    private var previousPrimaryButtonIsDown = false
    private var capturedSurfaceID: UInt32?
    private var previousSurfaceID: UInt32?
    private var previousSurface: SceneScriptSurfaceInput?
    private var disabledTargets: Set<SceneDynamicTarget> = [] {
        didSet { if disabledTargets != oldValue { systemInputConsumersChanged = true } }
    }
    var systemInputConsumersChanged = false
    private var retiredTargets: Set<SceneDynamicTarget> = []
    private var scriptPropertiesJSONCache = SceneScriptPropertyInputJSONCache()
    private var pendingEvents: [SceneScriptCursorPendingEvent] = []
    private var candidateEvents: [SceneScriptCursorPendingEvent] = []
    private var candidateFailures: Set<SceneDynamicTarget> = []
    private var hasCandidateDispatch = false
    // A normal 512-sample input batch can expand to several callbacks per
    // owner. Leave room for that burst and bound retained retry work as well.
    private static let maximumEventsPerOwner = 4096
    private static let maximumPendingEvents = 16_384

    private(set) var ownerLayerIDs: Set<Int>
    private(set) var ownerTargets: Set<SceneDynamicTarget>
    /// Layer hit state is shared, owner state is per target: several typed
    /// owners can live on one layer, so layer lookup must not scan them all.
    private let bindingsByLayer: [Int: [SceneScriptCursorBinding]]
    private let bindingsByTarget: [SceneDynamicTarget: SceneScriptCursorBinding]
    var capturedOwnerLayerIDs: Set<Int> { Set(capturedHits.keys) }
    var ownerCount: Int { ownerTargets.subtracting(disabledTargets).count }
    var hasAudioConsumers: Bool { hasAudioConsumers(excludingTargets: []) }

    func hasActiveOwners(excludingTargets: Set<SceneDynamicTarget>) -> Bool {
        !ownerTargets.subtracting(disabledTargets).isSubset(of: excludingTargets)
    }

    func hasAudioConsumers(excludingTargets: Set<SceneDynamicTarget>) -> Bool {
        bindings.contains { !disabledTargets.contains($0.ownerTarget)
            && !excludingTargets.contains($0.ownerTarget) && $0.owner.hasAudioRegistration }
    }

    func edgeStateSnapshot() -> SceneScriptCursorEdgeState {
        .init(
            previousHits: previousHits,
            capturedHits: capturedHits,
            previousPointerPosition: previousPointerPosition,
            previousPrimaryButtonIsDown: previousPrimaryButtonIsDown,
            pendingEvents: pendingEvents,
            capturedSurfaceID: capturedSurfaceID,
            previousSurfaceID: previousSurfaceID,
            previousSurface: previousSurface
        )
    }

    func restoreEdgeState(_ state: SceneScriptCursorEdgeState) {
        previousHits = state.previousHits.filter { ownerLayerIDs.contains($0.key) }
        capturedHits = state.capturedHits.filter { ownerLayerIDs.contains($0.key) }
        previousPointerPosition = state.previousPointerPosition
        previousPrimaryButtonIsDown = state.previousPrimaryButtonIsDown
        pendingEvents = state.pendingEvents.filter { !disabledTargets.contains($0.ownerTarget) }
        capturedSurfaceID = state.capturedSurfaceID
        previousSurfaceID = state.previousSurfaceID
        previousSurface = state.previousSurface
        clearCandidateEvents()
    }

    func retireSurfaceInputs(_ surfaceIDs: Set<UInt32>) {
        if let capturedSurfaceID, surfaceIDs.contains(capturedSurfaceID) {
            capturedHits = [:]
            self.capturedSurfaceID = nil
        }
        if let previousSurfaceID, surfaceIDs.contains(previousSurfaceID) {
            previousHits = [:]
            previousPointerPosition = nil
            self.previousSurfaceID = nil
            previousSurface = nil
        }
        // A removed screen does not release the physical button.
        pendingEvents.removeAll { $0.surfaceID.map(surfaceIDs.contains) == true }
    }

    func retirePrimaryButtonStream() {
        previousPrimaryButtonIsDown = false
        capturedHits = [:]
        capturedSurfaceID = nil
    }

    func timerFrameStateSnapshot() -> SceneScriptProgramTimerFrameState { .init(snapshots: bindings.map { $0.owner.timerFrameSnapshot() }) }
    func restoreTimerFrameState(_ state: SceneScriptProgramTimerFrameState) { zip(bindings, state.snapshots).forEach { if !retiredTargets.contains($0.0.ownerTarget) { $0.0.owner.restoreTimerFrame($0.1) } } }
    func discardTimerFrameState(_ state: SceneScriptProgramTimerFrameState) { zip(bindings, state.snapshots).forEach { $0.0.owner.discardTimerFrame($0.1) } }

    init(
        bindings: [SceneScriptCursorBinding],
        generation: UInt64
    ) {
        self.bindings = bindings
        self.ownerLayerIDs = Set(bindings.map(\.layerID))
        self.ownerTargets = Set(bindings.map(\.ownerTarget))
        self.bindingsByLayer = Dictionary(grouping: bindings, by: \.layerID)
        self.bindingsByTarget = Dictionary(uniqueKeysWithValues: bindings.map { ($0.ownerTarget, $0) })
        self.generation = generation
    }

    func dispatch(
        batch: SceneScriptCursorFrameBatch,
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String,
        effectivePropertyValues: [String: SceneUserPropertyValue] = [:],
        propertyRevision: UInt64? = nil,
        audioSpectrum: SceneAudioSpectrumSnapshot = .silent,
        userShortcutDispatch: SceneScriptUserShortcutDispatch? = nil,
        interruptBudget: UInt64? = nil,
        initializationFailures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure] = [:]
    ) -> SceneScriptCursorFrameResult {
        hasCandidateDispatch = true
        candidateFailures.removeAll(keepingCapacity: true)
        candidateEvents = pendingEvents.filter { !disabledTargets.contains($0.ownerTarget) }
        defer {
            bindings.forEach {
                $0.owner.clearAuthoredLayerReadBaselines()
            }
        }
        if batch.overflowed {
            // Rebase incomplete raw input, but preserve older complete events.
            // None were attempted here, so this dispatch confirms nothing.
            clearCandidateEvents()
            if let latest = batch.samples.last {
                synchronize(
                    hits: latest.hits,
                    pointerPosition: latest.pointerPosition,
                    primaryButtonIsDown: latest.primaryButtonIsDown,
                    surfaceID: latest.surfaceID,
                    surface: latest.surface
                )
            } else {
                synchronize(
                    hits: [:], pointerPosition: nil,
                    primaryButtonIsDown: false
                )
            }
        }
        var failures = initializationFailures.filter { bindingsByTarget[$0.key] != nil }
        for (target, failure) in failures where failure.permanentlyDisablesOwner {
            disabledTargets.insert(target)
        }
        func hasActiveBinding(layerID: Int) -> Bool {
            (bindingsByLayer[layerID] ?? []).contains { binding in
                !disabledTargets.contains(binding.ownerTarget)
            }
        }
        func removeCaptureIfOrphaned(layerID: Int) {
            if !hasActiveBinding(layerID: layerID) {
                capturedHits.removeValue(forKey: layerID)
            }
        }
        for binding in bindings where binding.owner.hasAudioRegistration
            && !disabledTargets.contains(binding.ownerTarget) {
            guard case let .failure(failure) = binding.owner.refreshAudio(audioSpectrum) else { continue }
            failures[binding.ownerTarget] = failure
            binding.owner.discardLayerMutations()
            if failure.permanentlyDisablesOwner {
                disabledTargets.insert(binding.ownerTarget)
            }
            removeCaptureIfOrphaned(layerID: binding.layerID)
        }
        var materialFunctions: [(
            ownerTarget: SceneDynamicTarget,
            mutation: SceneScriptMaterialFunctionMutation
        )] = []
        var animations: [(
            ownerTarget: SceneDynamicTarget,
            mutation: SceneTimelinePlaybackMutation
        )] = []
        var cameras: [(ownerTarget: SceneDynamicTarget, command: SceneScriptCameraCommand)] = []
        var puppetBones: [(
            ownerTarget: SceneDynamicTarget,
            mutation: SceneScriptPuppetBoneMutation
        )] = []
        var puppetAnimations: [(ownerTarget: SceneDynamicTarget, command: ScenePuppetAnimationCommand)] = []
        var puppetRegistrations: [SceneDynamicTarget: Int] = [:]
        var particles: [(ownerTarget: SceneDynamicTarget, command: SceneScriptParticlePlaybackCommand)] = []
        var textureAnimations: [(
            ownerTarget: SceneDynamicTarget,
            command: SceneTextureAnimationCommand
        )] = []
        var videos: [(
            ownerTarget: SceneDynamicTarget,
            command: SceneScriptMediaPlaybackCommand
        )] = []
        var layers: [(
            ownerTarget: SceneDynamicTarget,
            mutation: SceneScriptLayerMutation
        )] = []
        var authoredMutationIndices: [
            SceneScriptCursorAuthoredMutationKey: Int
        ] = [:]
        var modelMutationIndices: [UInt64: Int] = [:]
        func discardCandidates(ownerTarget: SceneDynamicTarget) {
            cameras.removeAll { $0.ownerTarget == ownerTarget }
            materialFunctions.removeAll { $0.ownerTarget == ownerTarget }
            animations.removeAll { $0.ownerTarget == ownerTarget }
            layers.removeAll { $0.ownerTarget == ownerTarget }
            puppetBones.removeAll { $0.ownerTarget == ownerTarget }
            puppetAnimations.removeAll { $0.ownerTarget == ownerTarget }
            puppetRegistrations.removeValue(forKey: ownerTarget)
            textureAnimations.removeAll { $0.ownerTarget == ownerTarget }
            videos.removeAll { $0.ownerTarget == ownerTarget }
            particles.removeAll { $0.ownerTarget == ownerTarget }
            authoredMutationIndices = [:]
            modelMutationIndices = [:]
            for (index, candidate) in layers.enumerated() {
                if let identity = candidate.mutation.modelUpdateIdentity {
                    modelMutationIndices[identity] = index
                } else if !candidate.mutation.isDynamic, candidate.mutation.kind == .upsert {
                    authoredMutationIndices[.init(ownerTarget: candidate.ownerTarget,
                        targetLayerID: candidate.mutation.layerID)] = index
                }
            }
        }
        func appendOwnerMutations(
            ownerTarget: SceneDynamicTarget,
            materialFunctions ownerMaterialFunctions: [SceneScriptMaterialFunctionMutation],
            animations ownerAnimations: [SceneTimelinePlaybackMutation],
            layers ownerLayers: [SceneScriptLayerMutation],
            puppetBones ownerPuppetBones: [SceneScriptPuppetBoneMutation],
            puppetAnimations ownerPuppetAnimations: [ScenePuppetAnimationCommand],
            puppetRegistrations ownerPuppetRegistrations: Int,
            videos ownerVideos: [SceneScriptMediaPlaybackCommand],
            textureAnimations ownerTextureAnimations: [SceneTextureAnimationCommand],
            particles ownerParticles: [SceneScriptParticlePlaybackCommand],
            cameraCommands: [SceneScriptCameraCommand]
        ) {
            cameras.append(contentsOf: cameraCommands.map { (ownerTarget, $0) })
            videos.append(contentsOf: ownerVideos.map { (ownerTarget, $0) })
            particles.append(contentsOf: ownerParticles.map { (ownerTarget, $0) })
            puppetBones.append(contentsOf:
                ownerPuppetBones.map { (ownerTarget, $0) }
            )
            puppetAnimations.append(contentsOf: ownerPuppetAnimations.map { (ownerTarget, $0) })
            if ownerPuppetRegistrations > 0 {
                puppetRegistrations[ownerTarget, default: 0] += ownerPuppetRegistrations
            }
            textureAnimations.append(contentsOf:
                ownerTextureAnimations.map { (ownerTarget, $0) }
            )
            materialFunctions.append(contentsOf:
                ownerMaterialFunctions.map { (ownerTarget, $0) }
            )
            animations.append(contentsOf:
                ownerAnimations.map { (ownerTarget, $0) }
            )
            for mutation in ownerLayers {
                if let identity = mutation.modelUpdateIdentity {
                    if let index = modelMutationIndices[identity] {
                        layers[index].mutation = layers[index].mutation.merging(with: mutation)
                    } else {
                        modelMutationIndices[identity] = layers.count
                        layers.append((ownerTarget, mutation))
                    }
                    continue
                }
                guard !mutation.isDynamic, mutation.kind == .upsert else {
                    layers.append((ownerTarget, mutation))
                    continue
                }
                let key = SceneScriptCursorAuthoredMutationKey(
                    ownerTarget: ownerTarget,
                    targetLayerID: mutation.layerID
                )
                if let index = authoredMutationIndices[key] {
                    layers[index].mutation = layers[index].mutation.merging(with: mutation)
                } else {
                    authoredMutationIndices[key] = layers.count
                    layers.append((ownerTarget, mutation))
                }
            }
        }
        // Cursor events are dispatched ahead of the frame evaluation, but a
        // borrowed owner's authored `init` belongs to that evaluation. Running
        // it here keeps the authored order (init before every other callback)
        // without moving the cursor/update ordering; the later evaluation finds
        // the owner initialized and adds nothing.
        func prepareOwner(
            binding: SceneScriptCursorBinding,
            callbackFrame: SceneScriptFrameInput
        ) -> Bool {
            let ownerTarget = binding.ownerTarget
            guard failures[ownerTarget] == nil,
                  !disabledTargets.contains(ownerTarget) else { return false }
            guard binding.owner.needsInitialization else { return true }
            guard let seedValue = binding.ownerSeedValue else {
                // Only a borrowed owner carries the authored seed, and its
                // construction already refuses an owner that would need the
                // frame evaluation. Reaching this means a future admission
                // change reintroduced the ordering gap, so fail closed.
                failures[ownerTarget] = .invalidArgument(
                    "SceneScript cursor owner initialization seed unavailable"
                )
                binding.owner.discardLayerMutations()
                disabledTargets.insert(ownerTarget)
                removeCaptureIfOrphaned(layerID: binding.layerID)
                return false
            }
            guard let propertiesJSON = scriptPropertiesJSONCache.value(
                for: binding.owner.target,
                inputs: binding.scriptProperties,
                effectiveValues: effectivePropertyValues,
                revision: propertyRevision
            ) else { return true }
            switch binding.owner.initializeIfNeeded(
                input: seedValue,
                frame: callbackFrame,
                scriptPropertiesJSON: propertiesJSON,
                userPropertiesJSON: userPropertiesJSON,
                expectedGeneration: generation,
                interruptBudget: interruptBudget,
                retainsValueForNextUpdate: true
            ) {
            case let .success(initialization):
                guard let initialization else { return true }
                appendOwnerMutations(
                    ownerTarget: ownerTarget,
                    materialFunctions: initialization.materialFunctionMutations,
                    animations: initialization.animationMutations,
                    layers: initialization.layerMutations,
                    puppetBones: initialization.puppetBoneMutations,
                    puppetAnimations: initialization.puppetAnimationCommands,
                    puppetRegistrations: initialization.puppetAnimationCallbackRegistrations,
                    videos: initialization.mediaPlaybackCommands,
                    textureAnimations: initialization.textureAnimationCommands,
                    particles: initialization.particlePlaybackCommands,
                    cameraCommands: initialization.cameraCommands
                )
                return true
            case let .failure(failure):
                discardCandidates(ownerTarget: ownerTarget)
                binding.owner.discardLayerMutations()
                failures[ownerTarget] = failure
                if failure.permanentlyDisablesOwner {
                    disabledTargets.insert(ownerTarget)
                }
                removeCaptureIfOrphaned(layerID: binding.layerID)
                return false
            }
        }
        func emit(
            _ kind: SceneScriptCursorEventKind,
            binding: SceneScriptCursorBinding,
            hit: SceneScriptCursorHit,
            callbackFrame: SceneScriptFrameInput,
            captureActive: Bool,
            currentHit: Bool,
            nativeShortcutGesture: ScenePlaybackShortcutGesture?
        ) {
            let ownerTarget = binding.ownerTarget
            guard failures[ownerTarget] == nil, binding.events.contains(kind),
                  !disabledTargets.contains(ownerTarget) else { return }
            guard prepareOwner(binding: binding, callbackFrame: callbackFrame)
            else { return }
            guard let propertiesJSON = scriptPropertiesJSONCache.value(
                for: binding.owner.target,
                inputs: binding.scriptProperties,
                effectiveValues: effectivePropertyValues,
                revision: propertyRevision
            ) else {
                discardCandidates(ownerTarget: ownerTarget)
                binding.owner.discardLayerMutations()
                failures[ownerTarget] = .invalidArgument(
                    "SceneScript cursor script properties unavailable"
                )
                removeCaptureIfOrphaned(layerID: binding.layerID)
                return
            }
            let event = SceneScriptCursorEventInput(
                kind: kind,
                layerID: binding.layerID,
                worldPosition: hit.worldPosition,
                localPosition: hit.localPosition
            )
            switch binding.owner.dispatchCursor(
                event, frame: callbackFrame,
                scriptPropertiesJSON: propertiesJSON,
                userPropertiesJSON: userPropertiesJSON,
                authoredLayerBaselines: layers.compactMap { candidate in
                    guard candidate.ownerTarget == ownerTarget,
                          !candidate.mutation.isDynamic,
                          candidate.mutation.kind == .upsert else { return nil }
                    return candidate.mutation
                },
                nativeShortcutGesture: nativeShortcutGesture,
                userShortcutDispatch: userShortcutDispatch,
                interruptBudget: interruptBudget
            ) {
            case let .success(mutations):
                appendOwnerMutations(
                    ownerTarget: ownerTarget,
                    materialFunctions: mutations.materialFunctions,
                    animations: mutations.animations,
                    layers: mutations.layers,
                    puppetBones: mutations.puppetBones,
                    puppetAnimations: mutations.puppetAnimationCommands,
                    puppetRegistrations: mutations.puppetAnimationCallbackRegistrations,
                    videos: mutations.mediaPlaybackCommands,
                    textureAnimations: mutations.textureAnimationCommands,
                    particles: mutations.particlePlaybackCommands,
                    cameraCommands: mutations.cameraCommands
                )
                for mutation in mutations.layers
                    where mutation.fields.contains(.origin) {
#if DEBUG
                    NSLog(
                        "MWX SceneScript VM: layerID=%d event=%@ mutation=origin value=%.6f,%.6f,%.6f route=generic-only",
                        mutation.layerID, kind.callbackName,
                        mutation.origin.x, mutation.origin.y, mutation.origin.z
                    )
#endif
                }
#if DEBUG
                NSLog(
                    "MWX SceneScript VM: layerID=%d event=%@ captureActive=%d currentHit=%d local=%.6f,%.6f,%.6f route=generic-only",
                    binding.layerID, kind.callbackName,
                    captureActive ? 1 : 0, currentHit ? 1 : 0,
                    hit.localPosition.x, hit.localPosition.y,
                    hit.localPosition.z
                )
#endif
            case let .failure(failure):
                discardCandidates(ownerTarget: ownerTarget)
                // Cursor callbacks borrow the vector owner's C transaction;
                // an extraction/identity failure must not remain commit-able
                // when the vector pass runs later in the same frame.
                binding.owner.discardLayerMutations()
                failures[ownerTarget] = failure
                if failure.permanentlyDisablesOwner {
                    disabledTargets.insert(ownerTarget)
                }
                removeCaptureIfOrphaned(layerID: binding.layerID)
            }
        }
        // Borrowed owners advance in their value Program. Standalone owners
        // use the same cadence to run timers and screen-size events.
        for binding in bindings where binding.ownsOwner
            && !disabledTargets.contains(binding.ownerTarget)
            && failures[binding.ownerTarget] == nil
            && binding.owner.requiresFrameEvaluation(for: frame) {
            let ownerTarget = binding.ownerTarget
            let evaluation: Result<SceneScriptValueEvaluation, SceneScriptScalarRuntimeFailure>
            if let propertiesJSON = scriptPropertiesJSONCache.value(
                for: binding.owner.target,
                inputs: binding.scriptProperties,
                effectiveValues: effectivePropertyValues,
                revision: propertyRevision
            ) {
                evaluation = binding.owner.evaluate(
                    input: .vector3(0, 0, 0),
                    frame: frame,
                    scriptPropertiesJSON: propertiesJSON,
                    userPropertiesJSON: userPropertiesJSON,
                    expectedGeneration: generation,
                    interruptBudget: interruptBudget
                )
            } else {
                evaluation = .failure(.invalidArgument(
                    "SceneScript cursor script properties unavailable"
                ))
            }
            switch evaluation {
            case let .success(mutations):
                // This owner has no value producer. Only its existing typed
                // side effects join the cursor owner bundle.
                appendOwnerMutations(
                    ownerTarget: ownerTarget,
                    materialFunctions: mutations.materialFunctionMutations,
                    animations: mutations.animationMutations,
                    layers: mutations.layerMutations,
                    puppetBones: mutations.puppetBoneMutations,
                    puppetAnimations: mutations.puppetAnimationCommands,
                    puppetRegistrations: mutations.puppetAnimationCallbackRegistrations,
                    videos: mutations.mediaPlaybackCommands,
                    textureAnimations: mutations.textureAnimationCommands,
                        particles: mutations.particlePlaybackCommands,
                        cameraCommands: mutations.cameraCommands
                )
            case let .failure(failure):
                discardCandidates(ownerTarget: ownerTarget)
                binding.owner.discardLayerMutations()
                failures[ownerTarget] = failure
                if failure.permanentlyDisablesOwner {
                    disabledTargets.insert(ownerTarget)
                }
                removeCaptureIfOrphaned(layerID: binding.layerID)
            }
        }
        var eventCounts = candidateEvents.reduce(into: [SceneDynamicTarget: Int]()) {
            $0[$1.ownerTarget, default: 0] += 1
        }
        func record(
            _ kind: SceneScriptCursorEventKind,
            binding: SceneScriptCursorBinding,
            hit: SceneScriptCursorHit,
            callbackFrame: SceneScriptFrameInput,
            surfaceID: UInt32?,
            captureActive: Bool,
            currentHit: Bool,
            nativeShortcutGesture: ScenePlaybackShortcutGesture? = nil
        ) {
            let target = binding.ownerTarget
            guard binding.events.contains(kind), !disabledTargets.contains(target) else { return }
            guard eventCounts[target, default: 0] < Self.maximumEventsPerOwner,
                  candidateEvents.count < Self.maximumPendingEvents else {
                failures[target] = .mutationOverflow("SceneScript cursor pending event budget exceeded")
                disabledTargets.insert(target)
                binding.owner.invalidate()
                candidateEvents.removeAll { $0.ownerTarget == target }
                binding.owner.discardLayerMutations()
                removeCaptureIfOrphaned(layerID: binding.layerID)
                return
            }
            candidateEvents.append(.init(ownerTarget: target, kind: kind, hit: hit,
                surface: callbackFrame.surface, surfaceID: surfaceID,
                captureActive: captureActive, currentHit: currentHit,
                nativeShortcutGesture: nativeShortcutGesture))
            eventCounts[target, default: 0] += 1
        }
        // Recognize the entire input batch before executing callbacks. A
        // recoverable enter/down failure must not erase later up/click edges.
        for sample in batch.samples where !batch.overflowed {
            if let capturedSurfaceID, sample.surfaceID != capturedSurfaceID {
                capturedHits = [:]
                self.capturedSurfaceID = nil
            }
            let callbackFrame = SceneScriptFrameInput(
                replacingSurfaceOf: frame,
                with: sample.surface
            )
            let changedSurface = sample.surfaceID != previousSurfaceID
            let pressed = sample.primaryButtonIsDown
                && !previousPrimaryButtonIsDown
            let released = !sample.primaryButtonIsDown
                && previousPrimaryButtonIsDown
            let moved = sample.pointerPosition != nil
                && previousPointerPosition != nil
                && (sample.pointerPosition != previousPointerPosition || changedSurface)
            let hasInput = !previousHits.isEmpty || !sample.hits.isEmpty || !capturedHits.isEmpty
            let candidates = hasInput ? bindings : []
            // Hover stays shared. Only the foremost draggable layer acquires a drag,
            // including all of its owners until release outside its hit rectangle.
            let dragLayer = pressed ? candidates.last {
                sample.hits[$0.layerID] != nil && $0.events.contains(.down)
                    && $0.events.contains(.move) && !disabledTargets.contains($0.ownerTarget)
            }?.layerID : nil
            for binding in candidates where !disabledTargets.contains(binding.ownerTarget) {
                // Retiring a layer disables every binding on it. Read this active
                // binding's hit directly; filter retained hits after budget failures.
                let wasHit = previousHits.keys.contains(binding.layerID)
                let currentHit = sample.hits[binding.layerID]
                if wasHit, changedSurface || currentHit == nil,
                   let hit = previousHits[binding.layerID] {
                    record(
                        .leave, binding: binding, hit: hit,
                        callbackFrame: changedSurface ? .init(
                            replacingSurfaceOf: frame,
                            with: sample.leavingSurface ?? previousSurface
                        ) : callbackFrame,
                        surfaceID: previousSurfaceID,
                        captureActive: capturedHits.keys.contains(binding.layerID),
                        currentHit: false
                    )
                }
                if let hit = currentHit, changedSurface || !wasHit {
                    record(
                        .enter, binding: binding, hit: hit,
                        callbackFrame: callbackFrame,
                        surfaceID: sample.surfaceID,
                        captureActive: capturedHits.keys.contains(binding.layerID),
                        currentHit: true
                    )
                }
                if pressed, let hit = currentHit,
                   dragLayer == nil || dragLayer == binding.layerID
                    || bindingsByLayer[binding.layerID]?.contains(where: {
                        $0.events.contains(.down) && $0.events.contains(.move)
                    }) != true {
                    record(
                        .down, binding: binding, hit: hit,
                        callbackFrame: callbackFrame,
                        surfaceID: sample.surfaceID,
                        captureActive: false, currentHit: true,
                        nativeShortcutGesture: sample.nativeShortcutGesture
                    )
                    if hasActiveBinding(layerID: binding.layerID) {
                        capturedHits[binding.layerID] = hit
                    }
                }
                let captured = capturedHits.keys.contains(binding.layerID)
                let moveHit = captured
                    ? sample.ownerProjections[binding.layerID]
                    : currentHit
                if moved, let hit = moveHit {
                    record(
                        .move, binding: binding, hit: hit,
                        callbackFrame: callbackFrame,
                        surfaceID: sample.surfaceID,
                        captureActive: captured,
                        currentHit: currentHit != nil
                    )
                    if captured, hasActiveBinding(layerID: binding.layerID) {
                        capturedHits[binding.layerID] = hit
                    }
                }
                if released, let captured = capturedHits[binding.layerID] {
                    let releaseHit = sample.ownerProjections[binding.layerID]
                        ?? captured
                    record(
                        .up, binding: binding, hit: releaseHit,
                        callbackFrame: callbackFrame,
                        surfaceID: sample.surfaceID,
                        captureActive: true,
                        currentHit: currentHit != nil,
                        nativeShortcutGesture: sample.nativeShortcutGesture
                    )
                    if currentHit != nil {
                        record(
                            .click, binding: binding, hit: releaseHit,
                            callbackFrame: callbackFrame,
                            surfaceID: sample.surfaceID,
                            captureActive: true, currentHit: true,
                            nativeShortcutGesture: sample.nativeShortcutGesture
                        )
                    }
                }
            }
            if pressed, !capturedHits.isEmpty { capturedSurfaceID = sample.surfaceID }
            if released { capturedHits = [:] }
            if capturedHits.isEmpty { capturedSurfaceID = nil }
            previousSurfaceID = sample.surfaceID
            previousSurface = sample.surface
            previousPointerPosition = sample.pointerPosition
            previousPrimaryButtonIsDown = sample.primaryButtonIsDown
            previousHits = sample.hits.filter {
                ownerLayerIDs.contains($0.key) && hasActiveBinding(layerID: $0.key)
            }
        }
        for event in candidateEvents {
            guard let binding = bindingsByTarget[event.ownerTarget] else { continue }
            emit(event.kind, binding: binding, hit: event.hit,
                callbackFrame: .init(replacingSurfaceOf: frame, with: event.surface),
                captureActive: event.captureActive, currentHit: event.currentHit,
                nativeShortcutGesture: event.nativeShortcutGesture)
        }
        for binding in bindings where !disabledTargets.contains(binding.ownerTarget) {
            if case let .failure(failure) = binding.owner.commitStorage() {
                discardCandidates(ownerTarget: binding.ownerTarget)
                // A borrowed cursor binding shares its vector owner's C
                // layer transaction.  Cursor runs before the vector pass;
                // discard immediately so a later vector finalizer cannot
                // commit a cursor callback that failed storage publication.
                binding.owner.discardLayerMutations()
                failures[binding.ownerTarget] = failure
                if failure.permanentlyDisablesOwner {
                    disabledTargets.insert(binding.ownerTarget)
                }
                removeCaptureIfOrphaned(layerID: binding.layerID)
            }
        }
        for binding in bindings where failures[binding.ownerTarget] != nil {
            binding.owner.discardStorage()
        }
        candidateFailures = Set(failures.keys)
        let ownerEffects = bindings.compactMap { binding in
            let effects = SceneScriptOwnerEffects(
                ownerTarget: binding.owner.target,
                sourceLayerID: binding.owner.target == .camera(.origin) ? binding.owner.layerID : nil,
                materialFunctionMutations: materialFunctions.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.mutation : nil
                },
                animationMutations: animations.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.mutation : nil
                },
                layerMutations: layers.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.mutation : nil
                },
                mediaPlaybackCommands: videos.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.command : nil
                },
                textureAnimationCommands: textureAnimations.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.command : nil
                },
                puppetBoneMutations: puppetBones.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.mutation : nil
                },
                particlePlaybackCommands: particles.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.command : nil
                },
                puppetAnimationCommands: puppetAnimations.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.command : nil
                },
                puppetAnimationCallbackRegistrations: puppetRegistrations[binding.ownerTarget, default: 0],
                layerTopologyOwnerIdentity: binding.owner.pendingLayerTopologyIdentity,
                cameraCommands: cameras.compactMap {
                    $0.ownerTarget == binding.ownerTarget ? $0.command : nil
                }
            )
            return effects.isEmpty ? nil : effects
        }
        return .init(
            failures: failures,
            materialFunctionMutations: materialFunctions.map { $0.mutation },
            animationMutations: animations.map { $0.mutation },
            layerMutations: layers.map { $0.mutation },
            inputBatchOverflowed: batch.overflowed,
            ownerEffects: ownerEffects
        )
    }

    private func synchronize(
        hits: [Int: SceneScriptCursorHit],
        pointerPosition: SIMD2<Float>?,
        primaryButtonIsDown: Bool,
        surfaceID: UInt32? = nil,
        surface: SceneScriptSurfaceInput? = nil
    ) {
        previousHits = hits.filter { entry in
            ownerLayerIDs.contains(entry.key)
                && (bindingsByLayer[entry.key] ?? []).contains { binding in
                    !disabledTargets.contains(binding.ownerTarget)
                }
        }
        previousPointerPosition = pointerPosition
        previousPrimaryButtonIsDown = primaryButtonIsDown
        capturedHits = [:]
        capturedSurfaceID = nil
        previousSurfaceID = surfaceID
        previousSurface = surface
    }

    func finalizeLayerMutations(
        committing: Bool,
        rejectedOwnerTargets: Set<SceneDynamicTarget> = []
    ) {
        if committing && hasCandidateDispatch {
            let rejected = rejectedOwnerTargets.union(candidateFailures)
            pendingEvents = candidateEvents.filter {
                rejected.contains($0.ownerTarget) && !disabledTargets.contains($0.ownerTarget)
            }
        } else {
            pendingEvents.removeAll { disabledTargets.contains($0.ownerTarget) }
        }
        clearCandidateEvents()
        // Event confirmation covers borrowed owners too. Their C transaction
        // is still finalized exactly once by the vector program below the Host.
        bindings.forEach { binding in
            guard binding.ownsOwner else { return }
            let target = binding.owner.target
            let rejected = rejectedOwnerTargets.contains(target)
            if committing && !rejected && !disabledTargets.contains(target) {
                binding.owner.commitLayerMutations()
            } else {
                binding.owner.discardLayerMutations()
            }
        }
    }

    private func clearCandidateEvents() {
        candidateEvents.removeAll(keepingCapacity: true)
        candidateFailures.removeAll(keepingCapacity: true)
        hasCandidateDispatch = false
    }

    func invalidate() {
        bindings.filter(\.ownsOwner).forEach { $0.owner.invalidate() }
        previousHits = [:]
        capturedHits = [:]
        capturedSurfaceID = nil
        previousSurfaceID = nil
        previousSurface = nil
        previousPointerPosition = nil
        previousPrimaryButtonIsDown = false
        pendingEvents.removeAll(keepingCapacity: true)
        clearCandidateEvents()
    }

    /// Borrowed cursor bindings only lose registration; their value Program
    /// owns teardown. Standalone cursor owners are retired here exactly once.
    func retire(
        layerIDs: Set<Int>,
        frame: SceneScriptFrameInput,
        effectivePropertyValues: [String: SceneUserPropertyValue] = [:],
        userPropertiesJSON: String
    ) -> [SceneScriptOwnerTeardownOutcome] {
        var outcomes: [SceneScriptOwnerTeardownOutcome] = []
        for binding in bindings where layerIDs.contains(binding.layerID)
            && !retiredTargets.contains(binding.ownerTarget) {
            disabledTargets.insert(binding.ownerTarget)
            ownerTargets.remove(binding.ownerTarget)
            if binding.ownsOwner {
                let outcome = binding.owner.teardown(
                    frame: frame,
                    scriptPropertiesJSON: SceneScriptPropertyInputCodec.scriptPropertiesJSON(
                        binding.scriptProperties, effectiveValues: effectivePropertyValues
                    ) ?? "{}",
                    userPropertiesJSON: userPropertiesJSON
                )
                outcomes.append(outcome)
                if outcome.snapshot.isQuiescent { retiredTargets.insert(binding.ownerTarget) }
            } else {
                retiredTargets.insert(binding.ownerTarget)
            }
        }
        ownerLayerIDs.subtract(layerIDs)
        previousHits = previousHits.filter { !layerIDs.contains($0.key) }
        capturedHits = capturedHits.filter { !layerIDs.contains($0.key) }
        pendingEvents.removeAll { disabledTargets.contains($0.ownerTarget) }
        candidateEvents.removeAll { disabledTargets.contains($0.ownerTarget) }
        candidateFailures.subtract(disabledTargets)
        return outcomes
    }

    func teardown(
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String
    ) -> [SceneScriptOwnerTeardownOutcome] {
        let outcomes = bindings.filter(\.ownsOwner).map {
            $0.owner.teardown(
                frame: frame,
                scriptPropertiesJSON: "",
                userPropertiesJSON: userPropertiesJSON
            )
        }
        previousHits = [:]
        capturedHits = [:]
        capturedSurfaceID = nil
        previousSurfaceID = nil
        previousSurface = nil
        previousPointerPosition = nil
        previousPrimaryButtonIsDown = false
        pendingEvents.removeAll(keepingCapacity: true)
        clearCandidateEvents()
        return outcomes
    }

    static func exportedEvents(
        _ owner: SceneScriptValueOwner
    ) -> Set<SceneScriptCursorEventKind> {
        owner.exportedCursorEvents
    }

}

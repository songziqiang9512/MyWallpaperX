import Foundation

nonisolated final class SceneScriptValueOwner: @unchecked Sendable {
    let target: SceneDynamicTarget
    /// Scene owners have no layer; layer and camera owners retain their real source identity.
    let layerID: Int?
    let generation: UInt64
    let puppetAnimationIdentity: ScenePuppetAnimationIdentity?
    let hasAudioRegistration: Bool
    let handlesMediaThumbnail: Bool
    let handlesMediaPlayback: Bool
    let handlesMediaProperties: Bool
    let handlesMediaTimeline: Bool
    let handlesUserProperties: Bool
    let exportedCursorEvents: Set<SceneScriptCursorEventKind>
    let handle: OpaquePointer
    private let domain: SceneScriptQuickJSDomain
    private let budget: SceneScriptScalarBudget
    private let valueType: SceneDynamicValueType
    private let cameraOriginDepthRange: ClosedRange<Double>?
    let allowsDynamicLayerSideEffects: Bool
    private let allowsStatefulLayerSideEffects: Bool
    private let handlesInit: Bool
    private let handlesUpdate: Bool
    private var pendingInitializationValue: SceneDynamicValue?
    private var initializationValueConsumed = false
    private var lastAudioGeneration: UInt64?
    private var pendingCursorEvaluation = false
    private var lastUserPropertyAttemptRevision: UInt64?
    private(set) var retryUserPropertyValues: [String: SceneUserPropertyValue]?
    private(set) var pendingUserPropertyRecoveryKeys: Set<String> = []

    private var authoredTransformField: UInt32 {
        switch target {
        case .layer(_, .origin): SceneScriptLayerMutation.Fields.origin.rawValue
        case .layer(_, .scale): SceneScriptLayerMutation.Fields.scale.rawValue
        case .layer(_, .angles): SceneScriptLayerMutation.Fields.angles.rawValue
        default: 0
        }
    }

    func noteSystemInputConsumersChanged() {
        domain.systemInputConsumersChanged = true
    }

    var pendingLayerTopologyIdentity: UInt64? {
        let identity = mwx_scene_quickjs_owner_pending_layer_topology_identity(handle)
        return identity == 0 ? nil : identity
    }
    /// Event-only owners sleep until a callback stages their own value.
    /// Publish it through the ordinary typed evaluation; initialization and
    /// timers keep their existing scheduling and shared commit boundary.
    var requiresFrameEvaluation: Bool {
        handlesUpdate || needsInitialization || pendingCursorEvaluation
            || (pendingInitializationValue != nil && !initializationValueConsumed)
            || mwx_scene_quickjs_owner_has_staged_effect_visibility(handle)
            || mwx_scene_quickjs_owner_active_timer_count(handle) > 0
            || mwx_scene_quickjs_owner_has_pending_puppet_animation_end(handle)
            || mwx_scene_quickjs_owner_has_pending_animation_events(handle)
    }

    func requiresFrameEvaluation(for frame: SceneScriptFrameInput) -> Bool {
        if requiresFrameEvaluation { return true }
        guard let size = frame.resizeViewport?.screen else { return false }
        return mwx_scene_quickjs_owner_needs_screen_resize(handle, size.x, size.y)
    }

    /// Authored `init` runs once, before any other authored callback. A route
    /// that dispatches events ahead of the frame evaluation has to complete it
    /// first, or the callback would read pre-`init` state.
    var needsInitialization: Bool { handlesInit && !mwx_scene_quickjs_owner_is_initialized(handle) }

    /// Takes the value an out-of-band `init` published, for the next `update`.
    private func consumePendingInitializationValue() -> SceneDynamicValue? {
        guard !initializationValueConsumed, let pendingInitializationValue else { return nil }
        initializationValueConsumed = true
        return pendingInitializationValue
    }

    /// Both compiled owners and already initialized C children enter this one
    /// Swift lifetime. Adopting a child never mutates its VM namespace or state.
    init(
        domain: SceneScriptQuickJSDomain, handle: OpaquePointer,
        target: SceneDynamicTarget, layerID: Int?,
        valueType: SceneDynamicValueType, generation: UInt64,
        budget: SceneScriptScalarBudget,
        cameraOriginDepthRange: ClosedRange<Double>? = nil,
        puppetAnimationIdentity: ScenePuppetAnimationIdentity? = nil,
        allowsDynamicLayerSideEffects: Bool = false,
        allowsStatefulLayerSideEffects: Bool = false,
        exports: SceneScriptValueOwnerExports
    ) {
        self.domain = domain
        self.handle = handle
        self.target = target
        self.layerID = layerID
        self.valueType = valueType
        self.cameraOriginDepthRange = cameraOriginDepthRange
        self.generation = generation
        self.budget = budget
        self.puppetAnimationIdentity = puppetAnimationIdentity
        self.allowsDynamicLayerSideEffects = allowsDynamicLayerSideEffects || allowsStatefulLayerSideEffects
        self.allowsStatefulLayerSideEffects = allowsStatefulLayerSideEffects
        hasAudioRegistration = exports.hasAudioRegistration
        handlesMediaThumbnail = exports.handlesMediaThumbnail
        handlesMediaPlayback = exports.handlesMediaPlayback
        handlesMediaProperties = exports.handlesMediaProperties
        handlesMediaTimeline = exports.handlesMediaTimeline
        handlesUserProperties = exports.handlesUserProperties
        handlesInit = exports.handlesInit
        handlesUpdate = exports.handlesUpdate
        exportedCursorEvents = exports.exportedCursorEvents
    }

    /// C transfers one committed handle; the caller retains ownership on error.
    convenience init(
        adoptingPreparedTextClone handle: OpaquePointer, layerID: Int,
        templateOwner: SceneScriptValueOwner
    ) throws {
        guard layerID < 0 else { throw SceneScriptScalarRuntimeFailure.staleOwner }
        let exports = try SceneScriptValueOwnerExports.read(owner: handle)
        guard exports.supportsPreparedTextClone else {
            throw SceneScriptScalarRuntimeFailure.invalidArgument("unwired prepared text clone exports")
        }
        self.init(
            domain: templateOwner.domain, handle: handle,
            target: .text(layerID: layerID, field: .content), layerID: layerID,
            valueType: .string, generation: templateOwner.generation,
            budget: templateOwner.budget,
            allowsDynamicLayerSideEffects: templateOwner.allowsDynamicLayerSideEffects,
            allowsStatefulLayerSideEffects: templateOwner.allowsStatefulLayerSideEffects,
            exports: exports
        )
    }

    var supportsPreparedTextClone: Bool {
        valueType == .string && !hasAudioRegistration
            && !handlesMediaThumbnail && !handlesMediaPlayback
            && !handlesMediaProperties && !handlesMediaTimeline
            && exportedCursorEvents.isEmpty
    }

    deinit { mwx_scene_quickjs_owner_destroy(handle) }

    func refreshAudio(
        _ snapshot: SceneAudioSpectrumSnapshot
    ) -> Result<Void, SceneScriptScalarRuntimeFailure> {
        guard lastAudioGeneration != snapshot.generation else {
            return .success(())
        }
        var diagnostic = [CChar](repeating: 0, count: 512)
        let result = SceneScriptAudioHost.refresh(
            owner: handle,
            ownerGeneration: generation,
            snapshot: snapshot,
            diagnostic: &diagnostic
        )
        if case .success = result {
            lastAudioGeneration = snapshot.generation
        }
        return result
    }

    func initializeIfNeeded(
        input: SceneDynamicValue,
        frame: SceneScriptFrameInput,
        scriptPropertiesJSON: String,
        userPropertiesJSON: String,
        expectedGeneration: UInt64,
        interruptBudget: UInt64?,
        retainsValueForNextUpdate: Bool = false,
        propertyRefresh: Bool = false,
        usesCurrentTransformReadBaseline: Bool = false
    ) -> Result<SceneScriptValueEvaluation?, SceneScriptScalarRuntimeFailure> {
        guard input.valueType == valueType,
              Self.acceptsScriptScalarValue(input, for: target),
              frame.timeOfDay.isFinite, (0...1).contains(frame.timeOfDay),
              frame.frameTime.isFinite, frame.frameTime >= 0,
              frame.runtime.isFinite, frame.runtime >= 0 else {
            return .failure(.invalidArgument("invalid typed initialization input"))
        }
        guard expectedGeneration == generation else { return .failure(.staleOwner) }
        let scriptInput = sceneScriptInput(input)
        let readBaseline = usesCurrentTransformReadBaseline ? transformReadBaseline(scriptInput) : nil
        if let readBaseline,
           let failure = configureAuthoredLayerReadBaselines([readBaseline]) {
            return .failure(failure)
        }
        defer {
            if readBaseline != nil { clearAuthoredLayerReadBaselines() }
        }
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        var frameInput = frame.quickJSValue
        var didInitialize: UInt32 = 0
        var diagnostic = [CChar](repeating: 0, count: 512)
        var result: MWXSceneQuickJSResult
        let publishedValue: SceneDynamicValue
        switch scriptInput {
        case .scalar, .bool:
            let inputValue: Double
            if case let .scalar(value) = scriptInput { inputValue = value }
            else if case let .bool(value) = scriptInput { inputValue = value ? 1 : 0 }
            else { preconditionFailure("primitive initialization input changed") }
            var output = 0.0
            result = scriptPropertiesJSON.withCString { properties in
                userPropertiesJSON.withCString { userProperties in
                    mwx_scene_quickjs_owner_initialize_primitive_with_properties_mode(
                        handle, expectedGeneration, inputValue, valueType == .bool ? 1 : 0,
                        propertyRefresh ? 1 : 0,
                        &frameInput, properties, scriptPropertiesJSON.utf8.count,
                        userProperties, userPropertiesJSON.utf8.count,
                        &output, &didInitialize, &diagnostic, diagnostic.count
                    )
                }
            }
            publishedValue = valueType == .bool ? .bool(output != 0) : .scalar(output)
        case let .string(value):
            (result, publishedValue) = callString(
                value, initializing: true, expectedGeneration: expectedGeneration,
                frame: &frameInput, scriptPropertiesJSON: scriptPropertiesJSON,
                userPropertiesJSON: userPropertiesJSON,
                didInitialize: &didInitialize, diagnostic: &diagnostic
            )
        case .vector2, .vector3:
            let source: [Double]
            switch scriptInput {
            case let .vector2(x, y): source = [x, y]
            case let .vector3(x, y, z): source = [x, y, z]
            default: preconditionFailure("typed initialization input changed")
            }
            var output = [Double](repeating: 0, count: source.count)
            result = source.withUnsafeBufferPointer { sourceBuffer in
                output.withUnsafeMutableBufferPointer { outputBuffer in
                    scriptPropertiesJSON.withCString { properties in
                        userPropertiesJSON.withCString { userProperties in
                            mwx_scene_quickjs_owner_initialize_vector(
                                handle, expectedGeneration, sourceBuffer.baseAddress,
                                UInt32(source.count), &frameInput,
                                properties, scriptPropertiesJSON.utf8.count,
                                userProperties, userPropertiesJSON.utf8.count,
                                outputBuffer.baseAddress, &didInitialize,
                                &diagnostic, diagnostic.count
                            )
                        }
                    }
                }
            }
            let transformField = authoredTransformField
            if result == MWX_SCENE_QUICKJS_OK, didInitialize != 0, transformField != 0 {
                result = output.withUnsafeMutableBufferPointer { value in
                    mwx_scene_quickjs_owner_record_transform_return(
                        handle, transformField, value.baseAddress, &diagnostic, diagnostic.count)
                }
            }
            publishedValue = runtimeValue(
                valueType == .vector2
                    ? .vector2(output[0], output[1])
                    : .vector3(output[0], output[1], output[2])
            )
        default:
            return .failure(.invalidArgument("invalid typed initialization input"))
        }
        guard result == MWX_SCENE_QUICKJS_OK else {
            discardLayerMutations()
            return .failure(Self.failure(result, diagnostic))
        }
        guard didInitialize != 0 else { return .success(nil) }
        let callbackMutations: SceneScriptMediaEventMutations
        switch SceneScriptMediaEventBridge.mutations(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target, layerID: layerID
        ) {
        case let .success(value): callbackMutations = value
        case let .failure(failure):
            discardLayerMutations()
            return .failure(failure)
        }
        let evaluation = validatedEvaluation(
            value: publishedValue,
            mutations: callbackMutations
        )
        // A route that ran this `init` ahead of the frame evaluation (cursor)
        // carries its value across, so the first `update` still receives it.
        if retainsValueForNextUpdate, authoredTransformField == 0,
           case let .success(value) = evaluation {
            pendingInitializationValue = value.value
        }
        return evaluation.map(Optional.some)
    }

    func evaluate(
        input: SceneDynamicValue,
        frame: SceneScriptFrameInput,
        scriptPropertiesJSON: String,
        userPropertiesJSON: String,
        expectedGeneration: UInt64,
        interruptBudget: UInt64?,
        propertyRefresh: Bool = false,
        priorCallbackAuthoredMutations: [SceneScriptLayerMutation] = [],
        priorVisibilityValue: Bool? = nil
    ) -> Result<SceneScriptValueEvaluation, SceneScriptScalarRuntimeFailure> {
        guard input.valueType == valueType,
              Self.acceptsScriptScalarValue(input, for: target),
              frame.timeOfDay.isFinite, (0...1).contains(frame.timeOfDay),
              frame.frameTime.isFinite, frame.frameTime >= 0,
              frame.runtime.isFinite, frame.runtime >= 0 else {
            return .failure(.invalidArgument("invalid typed vector input"))
        }
        guard expectedGeneration == generation else { return .failure(.staleOwner) }
        let initializesValue = needsInitialization
        let pendingValue = consumePendingInitializationValue()
        let readBaseline = visibilityReadBaseline(
            initializationValue: pendingValue,
            priorCallbackAuthoredMutations: priorCallbackAuthoredMutations,
            priorVisibilityValue: priorVisibilityValue
        )
        if let readBaseline,
           let failure = configureAuthoredLayerReadBaselines([readBaseline]) {
            return .failure(failure)
        }
        defer {
            if readBaseline != nil { clearAuthoredLayerReadBaselines() }
        }
        let scriptInput = sceneScriptInput(readBaseline.map { .bool($0.visible) } ?? pendingValue ?? input)
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        var frameInput = frame.quickJSValue
        var diagnostic = [CChar](repeating: 0, count: 512)
        var result: MWXSceneQuickJSResult
        let publishedValue: SceneDynamicValue
        var valueFollowsInput = false
        var eventValueProduced: UInt32 = 0
        switch scriptInput {
        case let .scalar(value):
            var output = 0.0
            let returnedValueField: UInt32 = if case .layer(_, .alpha) = target {
                SceneScriptLayerMutation.Fields.alpha.rawValue
            } else { 0 }
            result = scriptPropertiesJSON.withCString { properties in
                userPropertiesJSON.withCString { userProperties in
                    mwx_scene_quickjs_owner_update_primitive_with_properties_mode(
                        handle, expectedGeneration, value, 0, propertyRefresh ? 1 : 0,
                        returnedValueField, &frameInput,
                        properties, scriptPropertiesJSON.utf8.count,
                        userProperties, userPropertiesJSON.utf8.count,
                        &output, &diagnostic, diagnostic.count, &eventValueProduced
                    )
                }
            }
            if result == MWX_SCENE_QUICKJS_OK, !handlesUpdate, eventValueProduced == 0 {
                switch scalarValueWithoutUpdate(input: output, expectedGeneration: expectedGeneration) {
                case let .success(projection):
                    output = projection.value
                    valueFollowsInput = projection.followsInput
                        && !initializesValue && pendingValue == nil
                case let .failure(failure):
                    discardLayerMutations()
                    return .failure(failure)
                }
            }
            publishedValue = .scalar(output)
        case let .bool(value):
            var output = 0.0
            result = scriptPropertiesJSON.withCString { properties in
                userPropertiesJSON.withCString { userProperties in
                    mwx_scene_quickjs_owner_update_primitive_with_properties_mode(
                        handle, expectedGeneration, value ? 1 : 0, 1,
                        propertyRefresh ? 1 : 0, 0, &frameInput,
                        properties, scriptPropertiesJSON.utf8.count,
                        userProperties, userPropertiesJSON.utf8.count,
                        &output, &diagnostic, diagnostic.count, &eventValueProduced
                    )
                }
            }
            if result == MWX_SCENE_QUICKJS_OK, output != 0 && output != 1 {
                discardLayerMutations()
                return .failure(.badReturn("invalid Boolean output"))
            }
            publishedValue = .bool(output != 0)
        case let .string(value):
            var didInitialize: UInt32 = 0
            (result, publishedValue) = callString(
                value, initializing: false, expectedGeneration: expectedGeneration,
                frame: &frameInput, scriptPropertiesJSON: scriptPropertiesJSON,
                userPropertiesJSON: userPropertiesJSON,
                didInitialize: &didInitialize, diagnostic: &diagnostic
            )
        case .vector2, .vector3:
            let transformField = authoredTransformField
            let source: [Double]
            switch scriptInput {
            case let .vector2(x, y): source = [x, y]
            case let .vector3(x, y, z): source = [x, y, z]
            default: preconditionFailure("typed vector input changed")
            }
            var output = [Double](repeating: 0, count: source.count)
            result = source.withUnsafeBufferPointer { sourceBuffer in
                output.withUnsafeMutableBufferPointer { outputBuffer in
                    scriptPropertiesJSON.withCString { properties in
                        userPropertiesJSON.withCString { userProperties in
                            mwx_scene_quickjs_owner_update_vector(
                                handle, expectedGeneration, sourceBuffer.baseAddress,
                                UInt32(source.count), transformField, &frameInput,
                                properties, scriptPropertiesJSON.utf8.count,
                                userProperties, userPropertiesJSON.utf8.count,
                                outputBuffer.baseAddress,
                                &diagnostic, diagnostic.count, &eventValueProduced
                            )
                        }
                    }
                }
            }
            valueFollowsInput = !handlesUpdate && !initializesValue && pendingValue == nil && eventValueProduced == 0
            if result == MWX_SCENE_QUICKJS_OK, transformField != 0, !valueFollowsInput {
                result = output.withUnsafeMutableBufferPointer { value in
                    mwx_scene_quickjs_owner_record_transform_return(
                        handle, transformField, value.baseAddress, &diagnostic, diagnostic.count)
                }
            }
            publishedValue = runtimeValue(
                valueType == .vector2
                    ? .vector2(output[0], output[1])
                    : .vector3(output[0], output[1], output[2])
            )
        default:
            return .failure(.invalidArgument("invalid typed SceneScript input"))
        }
        guard result == MWX_SCENE_QUICKJS_OK else {
            discardLayerMutations()
            return .failure(Self.failure(result, diagnostic))
        }
        let callbackMutations: SceneScriptMediaEventMutations
        switch SceneScriptMediaEventBridge.mutations(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target, layerID: layerID
        ) {
        case let .success(value): callbackMutations = value
        case let .failure(failure):
            discardLayerMutations()
            return .failure(failure)
        }
        return validatedEvaluation(
            value: publishedValue,
            mutations: callbackMutations,
            valueFollowsInput: valueFollowsInput
        )
    }

    private func transformReadBaseline(_ scriptInput: SceneDynamicValue) -> SceneScriptLayerMutation? {
        let field = SceneScriptLayerMutation.Fields(rawValue: authoredTransformField)
        guard !field.isEmpty, let layerID, case let .vector3(x, y, z) = scriptInput else { return nil }
        let value = SIMD3(x, y, z)
        return .init(kind: .upsert, isDynamic: false, fields: field,
            layerID: layerID, orderIndex: 0, visible: true, alpha: 1,
            origin: field == .origin ? value : .zero,
            scale: field == .scale ? value : .init(repeating: 1),
            angles: field == .angles ? value : .zero,
            color: .init(repeating: 1), pointSize: 0, text: "", font: "", assetPath: nil)
    }

    private func visibilityReadBaseline(
        initializationValue: SceneDynamicValue?,
        priorCallbackAuthoredMutations: [SceneScriptLayerMutation],
        priorVisibilityValue: Bool?
    ) -> SceneScriptLayerMutation? {
        guard case let .layer(layerID, .visibility) = target else { return nil }
        if let latest = priorCallbackAuthoredMutations.last(where: {
            $0.kind == .upsert && !$0.isDynamic && $0.layerID == layerID
                && $0.fields.contains(.visibility)
        }) {
            return latest.selectingAuthoredFields(.visibility)
        }
        guard let visible = priorVisibilityValue ?? initializationValue?.boolValue else { return nil }
        return .init(kind: .upsert, isDynamic: false, fields: .visibility,
            layerID: layerID, orderIndex: 0, visible: visible, alpha: 1,
            origin: .zero, scale: .init(repeating: 1), angles: .zero,
            color: .init(repeating: 1), pointSize: 0,
            text: "", font: "", assetPath: nil)
    }

    private func validatedEvaluation(
        value publishedValue: SceneDynamicValue,
        mutations: SceneScriptMediaEventMutations,
        valueFollowsInput: Bool = false
    ) -> Result<SceneScriptValueEvaluation, SceneScriptScalarRuntimeFailure> {
        guard Self.acceptsScriptScalarValue(publishedValue, for: target) else {
            discardLayerMutations()
            return .failure(.badReturn("invalid scalar output"))
        }
        if target == .camera(.origin) {
            guard case let .vector3(x, y, z) = publishedValue,
                  let range = cameraOriginDepthRange,
                  SceneDefault2DCameraInputProfile.acceptsOrigin([x, y, z],
                    nearZ: range.lowerBound, farZ: range.upperBound) else {
                discardLayerMutations()
                return .failure(.badReturn("invalid default 2D camera origin"))
            }
        }
        let publishedLayerMutations: [SceneScriptLayerMutation]
        let resolvedValue: SceneDynamicValue
        if valueType == .bool {
            guard mutations.materialFunctions.isEmpty,
                  (mutations.animations.isEmpty && mutations.cameraCommands.isEmpty)
                    || allowsStatefulLayerSideEffects else {
                discardLayerMutations()
                return .failure(.invalidArgument(
                    "Boolean value owner produced out-of-cohort mutations"
                ))
            }
            switch validateBooleanFrame(
                value: publishedValue,
                mutations: mutations.layers
            ) {
            case let .success(resolved):
                resolvedValue = resolved.value
                publishedLayerMutations = resolved.mutations
            case let .failure(failure):
                discardLayerMutations()
                return .failure(failure)
            }
        } else {
            resolvedValue = publishedValue
            publishedLayerMutations = mutations.layers
        }
        return .success(.init(
            value: resolvedValue,
            materialFunctionMutations: mutations.materialFunctions,
            animationMutations: mutations.animations,
            layerMutations: publishedLayerMutations,
            puppetBoneMutations: mutations.puppetBones,
            mediaPlaybackCommands: mutations.mediaPlaybackCommands,
            textureAnimationCommands: mutations.textureAnimationCommands,
            particlePlaybackCommands: mutations.particlePlaybackCommands,
            puppetAnimationCommands: mutations.puppetAnimationCommands,
            puppetAnimationCallbackRegistrations: mutations.puppetAnimationCallbackRegistrations,
            valueFollowsInput: valueFollowsInput,
            layerTopologyOwnerIdentity: pendingLayerTopologyIdentity,
            cameraCommands: mutations.cameraCommands
        ))
    }

    func validateBooleanFrame(
        value publishedValue: SceneDynamicValue,
        mutations: [SceneScriptLayerMutation]
    ) -> Result<
        (value: SceneDynamicValue, mutations: [SceneScriptLayerMutation]),
        SceneScriptScalarRuntimeFailure
    > {
        if puppetAnimationIdentity != nil {
            guard mutations.isEmpty, case .bool = publishedValue else {
                return .failure(.invalidArgument("Puppet visibility owner produced out-of-cohort layer mutations"))
            }
            return .success((publishedValue, []))
        }
        if case .effectVisibility = target {
            // The effect value and the owner's layer journal have separate
            // consumers, unlike a layer visibility setter that can replace its return.
            return .success((publishedValue, mutations))
        }
        return SceneScriptBooleanVisibilityValidation.validate(
            valueType: valueType,
            target: target,
            allowsLayerSideEffects: allowsDynamicLayerSideEffects,
            retainsVisibilityMutation: !handlesUpdate,
            value: publishedValue,
            mutations: mutations
        )
    }

    private func sceneScriptInput(
        _ value: SceneDynamicValue
    ) -> SceneDynamicValue {
        guard case .layer(_, .angles) = target,
              case let .vector3(x, y, z) = value else { return value }
        return .vector3(
            SceneScriptAngleUnits.degrees(fromRadians: x),
            SceneScriptAngleUnits.degrees(fromRadians: y),
            SceneScriptAngleUnits.degrees(fromRadians: z)
        )
    }

    private func runtimeValue(
        _ value: SceneDynamicValue
    ) -> SceneDynamicValue {
        guard case .layer(_, .angles) = target,
              case let .vector3(x, y, z) = value else { return value }
        return .vector3(
            SceneScriptAngleUnits.radians(fromDegrees: x),
            SceneScriptAngleUnits.radians(fromDegrees: y),
            SceneScriptAngleUnits.radians(fromDegrees: z)
        )
    }

    func dispatchMediaThumbnail(
        _ event: SceneScriptMediaThumbnailEventInput,
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String,
        interruptBudget: UInt64? = nil
    ) -> Result<SceneScriptMediaEventMutations, SceneScriptScalarRuntimeFailure> {
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        return SceneScriptMediaEventBridge.dispatchThumbnail(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target,
            layerID: layerID,
            ownerGeneration: generation,
            event: event,
            frame: frame,
            userPropertiesJSON: userPropertiesJSON
        )
    }

    func dispatchMediaPlayback(
        _ event: SceneScriptMediaPlaybackEventInput,
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String,
        interruptBudget: UInt64? = nil
    ) -> Result<SceneScriptMediaEventMutations, SceneScriptScalarRuntimeFailure> {
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        return SceneScriptMediaEventBridge.dispatchPlayback(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target,
            layerID: layerID,
            ownerGeneration: generation,
            event: event,
            frame: frame,
            userPropertiesJSON: userPropertiesJSON
        )
    }

    func dispatchMediaProperties(
        _ event: SceneScriptMediaPropertiesEventInput,
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String,
        interruptBudget: UInt64? = nil
    ) -> Result<SceneScriptMediaEventMutations, SceneScriptScalarRuntimeFailure> {
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        return SceneScriptMediaEventBridge.dispatchProperties(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target, layerID: layerID,
            ownerGeneration: generation, event: event, frame: frame,
            userPropertiesJSON: userPropertiesJSON
        )
    }

    func dispatchMediaTimeline(
        _ event: SceneScriptMediaTimelineEventInput,
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String,
        interruptBudget: UInt64? = nil
    ) -> Result<SceneScriptMediaEventMutations, SceneScriptScalarRuntimeFailure> {
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        return SceneScriptMediaEventBridge.dispatchTimeline(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target, layerID: layerID,
            ownerGeneration: generation, event: event, frame: frame,
            userPropertiesJSON: userPropertiesJSON
        )
    }

    var canRetryUserPropertyCallback: Bool {
        retryUserPropertyValues != nil && lastUserPropertyAttemptRevision != nil
            && mwx_scene_quickjs_owner_can_retry_user_properties(handle)
    }

    func canRetryUserPropertyCallback(at propertyRevision: UInt64?) -> Bool {
        guard canRetryUserPropertyCallback, let propertyRevision, let lastUserPropertyAttemptRevision,
              propertyRevision > lastUserPropertyAttemptRevision else { return false }
        return true
    }

    func retryUserPropertyCallback(propertyRevision: UInt64?) -> Bool {
        guard canRetryUserPropertyCallback(at: propertyRevision) else { return false }
        return mwx_scene_quickjs_owner_retry_user_properties(handle, generation)
    }

    func dispatchUserProperties(
        changedPropertiesJSON: String,
        scriptPropertiesJSON: String,
        frame: SceneScriptFrameInput,
        userPropertiesJSON: String,
        interruptBudget: UInt64? = nil,
        propertyRevision: UInt64? = nil,
        effectivePropertyValues: [String: SceneUserPropertyValue]? = nil,
        propertyRefresh: Bool = false
    ) -> Result<SceneScriptMediaEventMutations, SceneScriptScalarRuntimeFailure> {
        lastUserPropertyAttemptRevision = propertyRevision
        if let previous = retryUserPropertyValues, let current = effectivePropertyValues {
            pendingUserPropertyRecoveryKeys.formUnion(Set(previous.keys).union(current.keys).filter {
                previous[$0] != current[$0]
            })
        }
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        let result = SceneScriptMediaEventBridge.dispatchUserProperties(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target,
            layerID: layerID,
            ownerGeneration: generation,
            changedPropertiesJSON: changedPropertiesJSON,
            scriptPropertiesJSON: scriptPropertiesJSON,
            frame: frame,
            userPropertiesJSON: userPropertiesJSON,
            propertyRefresh: propertyRefresh
        )
        if propertyRevision != nil, mwx_scene_quickjs_owner_can_retry_user_properties(handle) {
            retryUserPropertyValues = effectivePropertyValues
        }
        return result
    }

    func dispatchCursor(
        _ event: SceneScriptCursorEventInput,
        frame: SceneScriptFrameInput,
        scriptPropertiesJSON: String,
        userPropertiesJSON: String,
        authoredLayerBaselines: [SceneScriptLayerMutation] = [],
        nativeShortcutGesture: ScenePlaybackShortcutGesture? = nil,
        userShortcutDispatch: SceneScriptUserShortcutDispatch? = nil,
        interruptBudget: UInt64? = nil
    ) -> Result<SceneScriptMediaEventMutations, SceneScriptScalarRuntimeFailure> {
        guard layerID == event.layerID else {
            return .failure(.invalidArgument("cursor owner identity mismatch"))
        }
        if let failure = configureAuthoredLayerReadBaselines(
            authoredLayerBaselines
        ) {
            return .failure(failure)
        }
        defer { clearAuthoredLayerReadBaselines() }
        domain.resetBudget(interruptBudget ?? budget.interruptBudget)
        return SceneScriptUserShortcutBridge.withScope(
            owner: handle, gesture: nativeShortcutGesture, dispatch: userShortcutDispatch
        ) { SceneScriptMediaEventBridge.dispatchCursor(
            owner: handle,
            namedAnimationTargets: domain.namedAnimationTargets ?? [],
            target: target,
            ownerGeneration: generation,
            event: event,
            frame: frame,
            scriptPropertiesJSON: scriptPropertiesJSON,
            userPropertiesJSON: userPropertiesJSON
        ) }.flatMap { mutations in
            if valueType == .scalar { pendingCursorEvaluation = true }
            guard case .effectVisibility = target else {
                return .success(mutations)
            }
            // Validate the same effect-owner cohort as init/update. This
            // event has no return value; its staged Bool is consumed by the
            // ordinary value evaluation before the shared frame commit.
            return validatedEvaluation(
                value: .bool(false), mutations: mutations
            ).map { _ in mutations }
        }
    }

    func invalidate() {
        domain.discardStorage(owner: handle)
        mwx_scene_quickjs_owner_invalidate(handle)
    }

    func commitLayerMutations() {
        pendingCursorEvaluation = false
        retryUserPropertyValues = nil
        pendingUserPropertyRecoveryKeys.removeAll(keepingCapacity: true)
        SceneScriptLayerMutationBridge.commit(owner: handle)
        if initializationValueConsumed { pendingInitializationValue = nil }
        initializationValueConsumed = false
    }

    func discardLayerMutations() {
        pendingCursorEvaluation = false
        SceneScriptLayerMutationBridge.discard(owner: handle)
        // Keep a previously committed cursor value until its consumption is
        // accepted. A rejected first init has no committed value to retain.
        if !mwx_scene_quickjs_owner_is_initialized(handle) {
            pendingInitializationValue = nil
        }
        initializationValueConsumed = false
    }

    func commitStorage() -> Result<Void, SceneScriptScalarRuntimeFailure> {
        let result = domain.commitStorage(owner: handle, target: target)
        if case .failure = result {
            discardLayerMutations()
        }
        return result
    }

    func discardStorage() {
        domain.discardStorage(owner: handle)
    }

    func timerFrameSnapshot() -> OpaquePointer? {
        mwx_scene_quickjs_owner_timer_snapshot(handle)
    }

    func restoreTimerFrame(_ snapshot: OpaquePointer?) {
        guard let snapshot else { return }
        _ = mwx_scene_quickjs_owner_timer_restore(handle, snapshot)
    }

    func discardTimerFrame(_ snapshot: OpaquePointer?) {
        guard let snapshot else { return }
        mwx_scene_quickjs_owner_timer_snapshot_destroy(snapshot, handle)
    }

    func teardown(
        frame: SceneScriptFrameInput,
        scriptPropertiesJSON: String,
        userPropertiesJSON: String
    ) -> SceneScriptOwnerTeardownOutcome {
        domain.resetBudget(budget.interruptBudget)
        return SceneScriptOwnerLifecycleBridge.teardown(
            owner: handle,
            generation: generation,
            frame: frame,
            scriptPropertiesJSON: scriptPropertiesJSON,
            userPropertiesJSON: userPropertiesJSON
        )
    }

    /// Authored, user, Timeline, document and setter values stay strictly
    /// finite; only a SceneScript property return may publish non-finite.
    static func acceptsScalar(_ value: Double, for target: SceneDynamicTarget) -> Bool {
        guard value.isFinite else { return false }
        return acceptsScalarDomain(value, for: target)
    }

    /// A SceneScript Number may be non-finite: the official client applies
    /// NaN/-Infinity as invisible alpha and +Infinity as opaque. Target
    /// domains still apply, and every ordinary consumer maps or rejects the
    /// remaining non-finite value locally.
    private static func acceptsScalarDomain(
        _ value: Double, for target: SceneDynamicTarget
    ) -> Bool {
        if case .particle = target { return value.isFinite }
        if target == .camera(.generalZoom) {
            return SceneDynamicCameraField.generalZoom.userPropertyScalarRange?.contains(value) == true
        }
        if ScenePuppetAnimationPropertyTarget.field(for: target) == .rate {
            return ScenePuppetAnimationCommand.acceptsScalarControl(value)
        }
        if case .layer(_, .fov) = target {
            return SceneDynamicLayerField.acceptsFOV(value)
        }
        if case .layer(_, .intensity) = target {
            return value >= 0 && value <= Double(Float.greatestFiniteMagnitude)
        }
        if case .layer(_, .radius) = target {
            return SceneDynamicLayerField.acceptsLightRadius(value)
        }
        if case .layer(_, .brightness) = target {
            return value.isFinite && Float(max(0, value)).isFinite
        }
        if case .layer(_, .volume) = target {
            return (0 ... 1).contains(value)
        }
        if target == .scene(.bloomStrength) { return Float(value).isFinite }
        if case .materialConstant = target {
            return Float(value).isFinite
        }
        return true
    }

    private static func acceptsScriptScalarValue(
        _ value: SceneDynamicValue, for target: SceneDynamicTarget
    ) -> Bool {
        guard case let .scalar(number) = value else { return true }
        return acceptsScalarDomain(number, for: target)
    }

    /// The existing no-update value projection also serves sleeping owners.
    /// Bound data properties stay finite; unbound input keeps Script Number
    /// semantics. No callback, timer or journal runs.
    func scalarValueWithoutUpdate(
        input: Double, expectedGeneration: UInt64
    ) -> Result<(value: Double, followsInput: Bool), SceneScriptScalarRuntimeFailure> {
        guard expectedGeneration == generation else { return .failure(.staleOwner) }
        guard valueType == .scalar, !handlesUpdate else {
            return .failure(.invalidArgument("invalid no-update scalar owner"))
        }
        return boundScalarValue().flatMap { bound in
            let value = bound ?? input
            guard Self.acceptsScalarDomain(value, for: target) else {
                return .failure(.badReturn("invalid bound scalar output"))
            }
            return .success((value, bound == nil))
        }
    }

    private func boundScalarValue() -> Result<Double?, SceneScriptScalarRuntimeFailure> {
        guard case let .effectConstant(_, _, _, name) = target,
              !name.isEmpty, name.utf8.count <= 256, !name.contains("\0") else {
            return .success(nil)
        }
        var value = 0.0
        var present: UInt32 = 0
        var diagnostic = [CChar](repeating: 0, count: 512)
        let result = name.withCString {
            mwx_scene_quickjs_owner_read_bound_scalar(
                handle, generation, $0, name.utf8.count,
                &value, &present, &diagnostic, diagnostic.count
            )
        }
        guard result == MWX_SCENE_QUICKJS_OK else {
            return .failure(Self.failure(result, diagnostic))
        }
        return .success(present == 0 ? nil : value)
    }

    static func failure(
        _ raw: MWXSceneQuickJSResult,
        _ buffer: [CChar]
    ) -> SceneScriptScalarRuntimeFailure {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let diagnostic = String(decoding: bytes, as: UTF8.self)
        return switch raw {
        case MWX_SCENE_QUICKJS_COMPILE_ERROR: .compile(diagnostic)
        case MWX_SCENE_QUICKJS_EXCEPTION: .exception(diagnostic)
        case MWX_SCENE_QUICKJS_INIT_EXCEPTION: .initializationException(diagnostic)
        case MWX_SCENE_QUICKJS_BUDGET_EXCEEDED: .budgetExceeded(diagnostic)
        case MWX_SCENE_QUICKJS_MEMORY_EXCEEDED: .memoryExceeded(diagnostic)
        case MWX_SCENE_QUICKJS_BAD_RETURN: .badReturn(diagnostic)
        case MWX_SCENE_QUICKJS_DISABLED: .disabled(diagnostic)
        case MWX_SCENE_QUICKJS_STALE_OWNER: .staleOwner
        case MWX_SCENE_QUICKJS_MUTATION_OVERFLOW: .mutationOverflow(diagnostic)
        default: .invalidArgument(diagnostic)
        }
    }
}

private nonisolated extension SceneDynamicValue {
    var boolValue: Bool? {
        guard case let .bool(value) = self else { return nil }
        return value
    }
}

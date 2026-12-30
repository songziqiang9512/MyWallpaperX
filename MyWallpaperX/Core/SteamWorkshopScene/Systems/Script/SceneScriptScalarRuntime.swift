import Foundation

private nonisolated final class SceneScriptQuickJSCancellationCheckBox:
    @unchecked Sendable {
    let check: @Sendable () throws -> Void
    init(check: @escaping @Sendable () throws -> Void) { self.check = check }
}
private nonisolated func sceneScriptQuickJSCancellationCheck(
    _ opaque: UnsafeMutableRawPointer?
) -> CInt {
    guard let opaque else { return 0 }
    let box = Unmanaged<SceneScriptQuickJSCancellationCheckBox>
        .fromOpaque(opaque).takeUnretainedValue()
    do { try box.check(); return 0 } catch { return 1 }
}
private nonisolated func sceneScriptQuickJSAssetPathIdentity(
    _ path: UnsafePointer<CChar>?, _ length: Int
) -> UnsafeMutablePointer<CChar>? {
    guard let path, length > 0 else { return nil }
    let bytes = UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self)
    // Encode Swift String equality as a stable byte key at the original ABI.
    let identity = String(decoding: UnsafeBufferPointer(start: bytes, count: length),
                          as: UTF8.self).lowercased().precomposedStringWithCanonicalMapping
    return identity.withCString { strdup($0) }
}
nonisolated struct SceneScriptScalarBudget: Equatable, Sendable {
    let heapBytes: Int
    let stackBytes: Int
    let interruptBudget: UInt64
    let maximumNativeTransientBytes: Int
    let maximumOwnerSourceBytes: Int
    let maximumCandidateSourceBytes: Int

    init(
        heapBytes: Int,
        stackBytes: Int,
        interruptBudget: UInt64,
        maximumOwnerSourceBytes: Int,
        maximumCandidateSourceBytes: Int,
        maximumNativeTransientBytes: Int? = nil
    ) {
        self.heapBytes = heapBytes
        self.stackBytes = stackBytes
        self.interruptBudget = interruptBudget
        self.maximumOwnerSourceBytes = maximumOwnerSourceBytes
        self.maximumCandidateSourceBytes = maximumCandidateSourceBytes
        // Custom budgets retain their existing heap-to-native relationship.
        // The product default sets the independent native cap explicitly.
        self.maximumNativeTransientBytes = maximumNativeTransientBytes ?? heapBytes
    }

    static let `default` = SceneScriptScalarBudget(
        heapBytes: 32 * 1024 * 1024,
        stackBytes: 512 * 1024,
        interruptBudget: 100_000,
        maximumOwnerSourceBytes: 2 * 1024 * 1024,
        maximumCandidateSourceBytes: 2 * 1024 * 1024,
        maximumNativeTransientBytes: 16 * 1024 * 1024
    )

    /// UTF-8 source is charged once per projected owner. Identical source text
    /// used by distinct owners is charged repeatedly because each owner causes
    /// independent module construction; retry work has a separate candidate cap.
    func candidateSourceFailure(
        _ sources: [String]
    ) -> SceneScriptScalarRuntimeFailure? {
        guard maximumOwnerSourceBytes > 0,
              maximumCandidateSourceBytes > 0 else {
            return .budgetExceeded("SceneScript candidate source budget is invalid")
        }
        var aggregateBytes = 0
        for source in sources {
            let sourceBytes = source.utf8.count
            guard sourceBytes <= maximumOwnerSourceBytes else {
                return .budgetExceeded(
                    "SceneScript owner source exceeds UTF-8 byte budget"
                )
            }
            let (nextBytes, overflow) = aggregateBytes.addingReportingOverflow(
                sourceBytes
            )
            guard !overflow, nextBytes <= maximumCandidateSourceBytes else {
                return .budgetExceeded(
                    "SceneScript candidate aggregate source exceeds UTF-8 byte budget"
                )
            }
            aggregateBytes = nextBytes
        }
        return nil
    }
}

nonisolated final class SceneScriptQuickJSDomain: @unchecked Sendable {

    static func handleFailure(
        _ raw: MWXSceneQuickJSResult,
        _ buffer: [CChar]
    ) -> SceneScriptScalarRuntimeFailure {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let diagnostic = String(decoding: bytes, as: UTF8.self)
        return switch raw {
        case MWX_SCENE_QUICKJS_MEMORY_EXCEEDED: .memoryExceeded(diagnostic)
        case MWX_SCENE_QUICKJS_MUTATION_OVERFLOW: .mutationOverflow(diagnostic)
        case MWX_SCENE_QUICKJS_STALE_OWNER: .staleOwner
        case MWX_SCENE_QUICKJS_DISABLED: .disabled(diagnostic)
        default: .invalidArgument(diagnostic)
        }
    }

    let handle: OpaquePointer
    let budget: SceneScriptScalarBudget
    var storageSession: SceneScriptLocalStorageSession? = nil
    var puppetAnimationSourceRuntime: AnyObject?
    var systemInputConsumersChanged = false
    var particleEmissionBoundary: ((OpaquePointer, Bool) -> Void)?
    var particleEmissionHost: ((OpaquePointer, MWXSceneQuickJSParticlePlaybackCommand) throws -> SceneParticlePlaybackObservation)?

    var namedAnimationTargets: [SceneDynamicTarget]?
    var animationIndicesByTarget: [SceneDynamicTarget: (target: UInt32, playback: UInt32)] = [:]
    var animationRateLookup: ((SceneDynamicTarget) -> Double?)?
    var layerCatalogSignature: String?
    var dynamicImageAvailableModelPaths: [String] = []
    var dynamicImageRequestedModelPaths: Set<String> = []
    var registeredModelMaterialPaths: Set<String> = []
    var retainsModelDefaultAliases = false
    var preparedResourceLayerCatalog: [String: SceneScriptPreparedResourceLayerTemplate]?
    var layerSnapshotGeneration: UInt64 = 0
    var layerWorldTransformProjection:
        SceneScriptLayerWorldTransformProjection?
    var committedDynamicWorldTransformLayerIDs: Set<Int> = []
    var rollbackDynamicWorldTransformLayerIDs: Set<Int>?
    private var constructionBoundaryCheck: (@Sendable () throws -> Void)?
    private var constructionCancellationOpaque: UnsafeMutableRawPointer?
    init(budget: SceneScriptScalarBudget = .default) throws {
        self.budget = budget
        var diagnostic = [CChar](repeating: 0, count: 512)
        guard let handle = mwx_scene_quickjs_domain_create(
            budget.heapBytes, budget.stackBytes, budget.interruptBudget,
            &diagnostic, diagnostic.count
        ) else {
            throw SceneScriptScalarRuntimeFailure.invalidArgument(
                Self.diagnostic(diagnostic)
            )
        }
        guard mwx_scene_quickjs_domain_set_asset_path_normalizer(
            handle, sceneScriptQuickJSAssetPathIdentity
        ) == MWX_SCENE_QUICKJS_OK else {
            mwx_scene_quickjs_domain_destroy(handle)
            throw SceneScriptScalarRuntimeFailure.invalidArgument(
                "SceneScript asset identity normalization unavailable"
            )
        }
        self.handle = handle
    }
    deinit {
        endParticlePlaybackFrame()
        clearConstructionBoundaryCheck()
        var diagnostic = [CChar](repeating: 0, count: 1)
        _ = mwx_scene_quickjs_domain_configure_storage(
            handle, nil, nil, &diagnostic, diagnostic.count
        )
        mwx_scene_quickjs_domain_destroy(handle)
    }
    func projectPendingLayerOrder(accepting owners: Set<UInt64>)
        -> Result<[Int]?, SceneScriptScalarRuntimeFailure> {
        guard mwx_scene_quickjs_domain_has_pending_layer_topology(handle) != 0 else {
            return owners.isEmpty ? .success(nil) : .failure(.staleOwner)
        }
        guard owners.count <= 4096 else { return .failure(.mutationOverflow("layer topology owner budget exceeded")) }
        var order = [Int64](repeating: 0, count: 4096)
        let identities = Array(owners)
        var count: UInt32 = 0
        let result = identities.withUnsafeBufferPointer { ids in
            order.withUnsafeMutableBufferPointer { output in
                mwx_scene_quickjs_domain_project_pending_layer_order(handle,
                    ids.baseAddress, UInt32(ids.count), output.baseAddress,
                    UInt32(output.count), &count)
            }
        }
        guard result == MWX_SCENE_QUICKJS_OK, count <= 4096 else {
            return .failure(.invalidArgument("pending layer order projection is invalid"))
        }
        let projected = order.prefix(Int(count))
        guard projected.allSatisfy({ (-9_007_199_254_740_991...9_007_199_254_740_991).contains($0) }),
              Set(projected).count == projected.count else {
            return .failure(.invalidArgument("pending layer order identity is invalid"))
        }
        return .success(projected.map(Int.init))
    }
    func resetBudget(_ interruptBudget: UInt64) {
        mwx_scene_quickjs_domain_reset_budget(handle, interruptBudget)
    }
    func adoptCurrentThread() { mwx_scene_quickjs_domain_adopt_current_thread(handle) }
    func discardCommittedLayerSnapshot() {
        guard mwx_scene_quickjs_domain_rollback_layer_snapshot(handle) else { return }
        if layerSnapshotGeneration > 0 { layerSnapshotGeneration -= 1 }
        if let rollbackDynamicWorldTransformLayerIDs {
            committedDynamicWorldTransformLayerIDs =
                rollbackDynamicWorldTransformLayerIDs
        }
        rollbackDynamicWorldTransformLayerIDs = nil
    }
    func finalizeCommittedLayerSnapshot() {
        mwx_scene_quickjs_domain_finalize_layer_snapshot(handle)
        rollbackDynamicWorldTransformLayerIDs = nil
    }
    func installConstructionBoundaryCheck(
        _ check: @escaping @Sendable () throws -> Void
    ) {
        clearConstructionBoundaryCheck()
        constructionBoundaryCheck = check
        let box = SceneScriptQuickJSCancellationCheckBox(check: check)
        let opaque = Unmanaged.passRetained(box).toOpaque()
        constructionCancellationOpaque = opaque
        mwx_scene_quickjs_domain_set_cancellation_check(
            handle, sceneScriptQuickJSCancellationCheck, opaque
        )
    }
    func clearConstructionBoundaryCheck() {
        mwx_scene_quickjs_domain_set_cancellation_check(handle, nil, nil)
        if let constructionCancellationOpaque {
            Unmanaged<SceneScriptQuickJSCancellationCheckBox>
                .fromOpaque(constructionCancellationOpaque).release()
        }
        constructionCancellationOpaque = nil
        constructionBoundaryCheck = nil
    }
    func checkConstructionBoundary() throws { try constructionBoundaryCheck?() }
    private static func diagnostic(_ buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

}

nonisolated enum SceneScriptScalarRuntimeFailure: Error, Equatable, Sendable {
    case invalidSource
    case compile(String)
    case exception(String)
    case initializationException(String)
    case budgetExceeded(String)
    case memoryExceeded(String)
    case badReturn(String)
    case disabled(String)
    case staleOwner
    case invalidArgument(String)
    case mutationOverflow(String)

    var code: String {
        switch self {
        case .invalidSource: "invalid-source"
        case .compile: "compile-error"
        case .exception: "exception"
        case .initializationException: "init-exception"
        case .budgetExceeded: "budget-exceeded"
        case .memoryExceeded: "memory-exceeded"
        case .badReturn: "bad-return"
        case .disabled: "disabled"
        case .staleOwner: "stale-owner"
        case .invalidArgument: "invalid-argument"
        case .mutationOverflow: "mutation-overflow"
        }
    }

    /// Invalid returns can recover with later inputs. A failed init is already
    /// terminal in the C owner; its later callbacks remain independently usable.
    var permanentlyDisablesOwner: Bool {
        switch self {
        case .badReturn, .initializationException: false
        default: true
        }
    }
}

nonisolated struct SceneScriptFrameInput: Equatable, Sendable {
    nonisolated struct ResizeViewport: Equatable, Sendable {
        let canvas: SIMD2<Double>
        let screen: SIMD2<Double>
    }

    let timeOfDay: Double
    let wallTimeMilliseconds: Double
    let frameTime: TimeInterval
    let runtime: TimeInterval
    let surface: SceneScriptSurfaceInput?
    let resizeViewport: ResizeViewport?

    init(
        timing: SceneFrameTiming,
        timeZone: TimeZone = .current,
        surface: SceneScriptSurfaceInput? = nil,
        resizeViewport: ResizeViewport? = nil
    ) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents(
            [.hour, .minute, .second, .nanosecond],
            from: timing.wallDate
        )
        let seconds = Double(components.hour ?? 0) * 3_600
            + Double(components.minute ?? 0) * 60
            + Double(components.second ?? 0)
            + Double(components.nanosecond ?? 0) / 1_000_000_000
        timeOfDay = min(max(seconds / 86_400, 0), 1)
        wallTimeMilliseconds = (timing.wallDate.timeIntervalSince1970 * 1_000)
            .rounded(.towardZero)
        frameTime = max(timing.simulationFrameTime, 0)
        runtime = max(timing.sceneTime, 0)
        self.surface = surface
        self.resizeViewport = resizeViewport
    }
    init(replacingSurfaceOf frame: SceneScriptFrameInput, with surface: SceneScriptSurfaceInput?) {
        timeOfDay = frame.timeOfDay
        wallTimeMilliseconds = frame.wallTimeMilliseconds
        frameTime = frame.frameTime
        runtime = frame.runtime
        self.surface = surface
        resizeViewport = frame.resizeViewport
    }
    var quickJSValue: MWXSceneQuickJSFrameInput {
        MWXSceneQuickJSFrameInput(
            time_of_day: timeOfDay,
            frame_time: frameTime,
            runtime: runtime,
            has_surface_input: surface == nil ? 0 : 1,
            canvas_width: surface?.canvasSize.x ?? 0,
            canvas_height: surface?.canvasSize.y ?? 0,
            screen_width: surface?.screenSize.x ?? 0,
            screen_height: surface?.screenSize.y ?? 0,
            cursor_world_x: surface?.cursorWorldPosition.x ?? 0,
            cursor_world_y: surface?.cursorWorldPosition.y ?? 0,
            cursor_world_z: surface?.cursorWorldPosition.z ?? 0,
            cursor_screen_x: surface?.cursorScreenPosition.x ?? 0,
            cursor_screen_y: surface?.cursorScreenPosition.y ?? 0,
            cursor_left_down: surface?.cursorLeftDown == true ? 1 : 0,
            wall_time_milliseconds: wallTimeMilliseconds,
            resize_screen_width: resizeViewport?.screen.x ?? 0,
            resize_screen_height: resizeViewport?.screen.y ?? 0,
            resize_canvas_width: resizeViewport?.canvas.x ?? 0,
            resize_canvas_height: resizeViewport?.canvas.y ?? 0
        )
    }
}

nonisolated struct SceneScriptSurfaceInput: Equatable, Sendable {
    let canvasSize: SIMD2<Double>
    let screenSize: SIMD2<Double>
    let cursorWorldPosition: SIMD3<Double>
    let cursorScreenPosition: SIMD2<Double>
    let cursorLeftDown: Bool
}

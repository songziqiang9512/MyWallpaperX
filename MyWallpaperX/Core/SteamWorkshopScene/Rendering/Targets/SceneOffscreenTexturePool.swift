import Foundation
import Metal

nonisolated extension SceneResolvedMaterialInFlightCapacity {
    static func admitsNewSubmission(
        _ entries: some Sequence<SceneOffscreenTextureAllocationCache.Entry>,
        graphKey: SceneLayerGraphTargetPlan.Key
    ) -> Bool {
        admitsNewSubmission(entries.lazy.compactMap { entry in
            guard case .layerGraph(let graph) = entry.allocation,
                  graph.plan.key == graphKey else { return nil }
            return entry.submissionPins.count
        })
    }

    static func admitsNewAllocation(
        _ allocations: some Sequence<SceneOffscreenTextureAllocationCache.Allocation>,
        graphKey: SceneLayerGraphTargetPlan.Key,
        replacingGenerations: Set<UInt64>
    ) -> Bool {
        var unmatched = replacingGenerations
        let retainedCount = allocations.reduce(into: 0) { count, allocation in
            guard case .layerGraph(let graph) = allocation,
                  graph.plan.key == graphKey else { return }
            if unmatched.remove(graph.generation) == nil { count += 1 }
        }
        return unmatched.isEmpty && retainedCount < maximumSubmissions
    }
}

nonisolated final class SceneOffscreenTexturePool {
    /// A neutral source-copy target used by structural composition. Effect
    /// stages never receive this surface; they use persistent graph targets.
    nonisolated struct CompositionTarget {
        let texture: MTLTexture
        let pin: SceneGraphRenderTargetResidencyPin?
    }

    nonisolated struct SharedGraphPair {
        let first: MTLTexture
        let second: MTLTexture
    }

    let device: MTLDevice
    let pixelFormat: MTLPixelFormat

    var backbufferFormat: SceneGraphRenderTargetPlan.TextureFormat {
        pixelFormat == .rgba16Float ? .rgba16f : .rgbaBackbuffer
    }
    typealias AllocationCache = SceneOffscreenTextureAllocationCache
    typealias CacheKey = AllocationCache.Key
    typealias Allocation = AllocationCache.Allocation
    typealias Candidate = AllocationCache.Candidate

    let maxDimension: Int
    let residentByteBudget: Int
    let allocationCache: AllocationCache
    let residencyDomainID = UUID()

    var residentAllocationCount: Int { allocationCache.residentAllocationCount }
    var residentTextureCount: Int { allocationCache.residentTextureCount }
    var residentByteCost: Int { allocationCache.residentByteCost }

    init(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        // Apple GPU family limits are 16384; 8192 lets enlarged authored
        // scales (e.g. close-up characters) capture without an upscale
        // while the resident byte budget still gates total memory.
        maxDimension: Int = 8192,
        residentByteBudget: Int? = nil
    ) {
        self.device = device
        self.pixelFormat = pixelFormat
        self.maxDimension = max(maxDimension, 1)
        let normalizedBudget = max(
            residentByteBudget ?? Self.automaticResidentByteBudget(
                recommendedMaxWorkingSetSize: device.recommendedMaxWorkingSetSize
            ),
            0
        )
        self.residentByteBudget = normalizedBudget
        allocationCache = .init(byteBudget: normalizedBudget)
    }

    /// Chooses a conservative logical allocation ceiling for graph targets
    /// from Metal's approximate total working-set guidance. No memory is
    /// reserved until a frame plan actually needs it.
    static func automaticResidentByteBudget(
        recommendedMaxWorkingSetSize: UInt64
    ) -> Int {
        SceneOffscreenTextureResidentBudgetPolicy.automatic(
            recommendedMaxWorkingSetSize: recommendedMaxWorkingSetSize
        )
    }

    nonisolated enum CompositionUse { case shared, terminalResolve, colorSuffix }

    func compositionTarget(
        width requestedWidth: Int,
        height requestedHeight: Int,
        commandBuffer: MTLCommandBuffer?,
        extentPolicy: SceneFullFrameExtentPolicy = .standard,
        textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)? = nil,
        use: CompositionUse = .shared
    ) -> CompositionTarget? {
        guard let (width, height) = SceneOffscreenResolutionPolicy.resolvedDimensions(
            width: requestedWidth, height: requestedHeight,
            hardLimit: maxDimension, policy: extentPolicy) else { return nil }
        let key: CacheKey = switch use {
        case .shared: .composition(width: width, height: height)
        case .terminalResolve: .terminalResolve
        case .colorSuffix: .colorSuffix
        }
        func pinCurrent() -> CompositionTarget? {
            allocationCache.locked {
                guard var entry = allocationCache.residents[.current(key)],
                      entry.permitsFrameTextureReuse(on: commandBuffer),
                      case .composition(let texture, let identity) = entry.allocation,
                      texture.width == width, texture.height == height else { return nil }
                var pin: SceneGraphRenderTargetResidencyPin?
                if let commandBuffer {
                    let pinID = UUID()
                    entry.submissionPins[pinID] = .init(orderingContext: .init(commandBuffer: commandBuffer))
                    allocationCache.residents[.current(key)] = entry
                    allocationCache.revision = UUID()
                    pin = .init(identity: pinID, purpose: .submission,
                        generation: identity.generation, cache: allocationCache)
                }
                return CompositionTarget(texture: texture, pin: pin)
            }
        }
        if let current = pinCurrent() { return current }
        guard let texture = allocateCompositionTexture(key: key, width: width, height: height,
            label: "SceneCompositionSource \(width)x\(height)", textureFactory: textureFactory),
              let current = pinCurrent(), current.texture === texture else { return nil }
        return current
    }

    nonisolated struct PinnedTexture {
        let texture: MTLTexture
        let pin: SceneGraphRenderTargetResidencyPin
    }

    /// Stage all actual textures before changing residency. Completion/reset can
    /// change the revision while Metal allocates; that aborts the whole group.
    func reserveCompositionTargets(
        dimensions: [(width: Int, height: Int)], commandBuffer: MTLCommandBuffer,
        textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)? = nil
    ) -> [PinnedTexture]? {
        reserveFrameTextures(requests: dimensions.lazy.map { (.composition, $0.width, $0.height) },
            commandBuffer: commandBuffer, textureFactory: textureFactory).map { Array($0.values) }
    }

    func reserveEnvironment(
        width: Int, height: Int, commandBuffer: MTLCommandBuffer, cleared: Bool = false,
        textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)? = nil
    ) -> PinnedTexture? {
        reserveFrameTextures(requests: [(.environment(cleared: cleared), width, height)],
            commandBuffer: commandBuffer, textureFactory: textureFactory)?.values.first
    }

    func reserveModelShadow(slot: Int, width: Int, height: Int, commandBuffer: MTLCommandBuffer,
                            textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)? = nil) -> PinnedTexture? {
        reserveFrameTextures(requests: [(.shadow(slot), width, height)],
            commandBuffer: commandBuffer, textureFactory: textureFactory)?.values.first
    }

    /// Preserve fallback storage during recovery; successful desired cohorts
    /// still follow the normal residency budget and eviction policy.
    func reserveModelShadows(
        dimensions: [(slot: Int, width: Int, height: Int)],
        fallbackDimensions: [(slot: Int, width: Int, height: Int)] = [], commandBuffer: MTLCommandBuffer,
        textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)? = nil
    ) -> [Int: PinnedTexture]? {
        guard let targets = reserveFrameTextures(
            requests: dimensions.lazy.map { (.shadow($0.slot), $0.width, $0.height) },
            commandBuffer: commandBuffer, textureFactory: textureFactory,
            recoveryProtectedKeys: Set(fallbackDimensions.lazy.map {
                CacheKey.modelShadow(slot: $0.slot, width: $0.width, height: $0.height)
            })) else { return nil }
        var result: [Int: PinnedTexture] = [:]
        for (slot, width, height) in dimensions {
            result[slot] = targets[.modelShadow(slot: slot, width: width, height: height)]
        }
        return result
    }

    func reserveModelCameraDepth(
        width: Int, height: Int, commandBuffer: MTLCommandBuffer
    ) -> PinnedTexture? {
        reserveFrameTextures(requests: [(.modelCameraDepth, width, height)],
            commandBuffer: commandBuffer, textureFactory: nil)?.values.first
    }

    /// Coverage storage remains isolated across parts and sampling domains.
    /// Reusing storage does not preserve a prepared mask's content.
    /// The draw consumer owns completion/cancellation of the returned pin.
    func reservePuppetClipping(
        layerID: Int, clipID: Int, domain: UUID, width: Int, height: Int,
        commandBuffer: MTLCommandBuffer,
        textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)? = nil
    ) -> PinnedTexture? {
        reserveFrameTextures(requests: [(.puppetClipping(layerID: layerID, clipID: clipID, domain: domain), width, height)],
            commandBuffer: commandBuffer, textureFactory: textureFactory)?.values.first
    }

    func reserveSourceMaterial(
        layerID: Int, width: Int, height: Int, commandBuffer: MTLCommandBuffer
    ) -> PinnedTexture? {
        reserveFrameTextures(requests: [(.sourceMaterial(layerID), width, height)],
            commandBuffer: commandBuffer, textureFactory: nil)?.values.first
    }

    func colorTargetCharges(width: Int, height: Int) -> (pool: Int, device: Int)? {
        guard let pooled = byteCost(width: width, height: height) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat,
            width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .renderTarget]
        return (pooled, device.heapTextureSizeAndAlign(descriptor: descriptor).size)
    }

    func reserveTerminalInput(
        layerID: Int, slot: Int, width: Int, height: Int,
        commandBuffer: MTLCommandBuffer
    ) -> PinnedTexture? {
        reserveFrameTextures(requests: [(.terminalInput(layerID: layerID, slot: slot), width, height)],
            commandBuffer: commandBuffer, textureFactory: nil)?.values.first
    }

    nonisolated private enum FrameTextureKind {
        case composition, environment(cleared: Bool), shadow(Int), modelCameraDepth, sourceMaterial(Int)
        case terminalInput(layerID: Int, slot: Int)
        case puppetClipping(layerID: Int, clipID: Int, domain: UUID)
    }

    private func reserveFrameTextures(
        requests: some Collection<(kind: FrameTextureKind, width: Int, height: Int)>,
        commandBuffer: MTLCommandBuffer, textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)?,
        recoveryProtectedKeys: Set<CacheKey> = []
    ) -> [CacheKey: PinnedTexture]? {
        if requests.isEmpty { return [:] }
        var keys: Set<CacheKey> = []
        var descriptors: [CacheKey: MTLTextureDescriptor] = [:]
        var costs: [CacheKey: Int] = [:]
        for (kind, width, height) in requests {
            let format: MTLPixelFormat, bytesPerPixel: Int
            switch kind {
            case .shadow, .modelCameraDepth:
                format = .depth32Float; bytesPerPixel = 4
            case .environment(let cleared):
                format = cleared ? .r8Unorm : pixelFormat
                bytesPerPixel = cleared ? 1 : backbufferFormat.logicalBytesPerPixel
            case .composition, .sourceMaterial, .terminalInput:
                format = pixelFormat; bytesPerPixel = backbufferFormat.logicalBytesPerPixel
            case .puppetClipping: format = .r8Unorm; bytesPerPixel = 1
            }
            let key: CacheKey = switch kind {
            case .composition: .composition(width: width, height: height)
            case let .sourceMaterial(layerID): .sourceMaterial(layerID: layerID, width: width, height: height)
            case let .terminalInput(layerID, slot):
                .terminalInput(layerID: layerID, slot: slot, width: width, height: height)
            case .environment(let cleared): .environment(width: width, height: height, cleared: cleared)
            case .shadow(let slot): .modelShadow(slot: slot, width: width, height: height)
            case .modelCameraDepth: .modelCameraDepth(width: width, height: height)
            case let .puppetClipping(layerID, clipID, domain):
                .puppetClipping(layerID: layerID, clipID: clipID, domain: domain,
                    width: width, height: height)
            }
            if !keys.insert(key).inserted { continue }
            guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .renderTarget]
            if case let .environment(cleared) = kind {
                descriptor.mipmapLevelCount = SceneEnvironmentMipChain.levelCount(width: width, height: height)
                if cleared {
                    descriptor.usage = .shaderRead
                    descriptor.swizzle = .init(red: .zero, green: .zero, blue: .zero, alpha: .one)
                }
            }
            guard let cost = byteCost(width: width, height: height,
                levels: descriptor.mipmapLevelCount, bytesPerPixel: bytesPerPixel) else { return nil }
            descriptors[key] = descriptor; costs[key] = cost
        }
        let planned: (revision: UUID, missing: Set<CacheKey>)? = allocationCache.locked {
            var proposed = allocationCache.residents
            var missing: Set<CacheKey> = []
            var incoming = 0
            for key in keys {
                if let entry = proposed[.current(key)] {
                    if case .environment(_, _, true) = key {
                        if !entry.isResetInvalidated { continue }
                    } else if entry.permitsFrameTextureReuse(on: commandBuffer) {
                        continue
                    }
                }
                missing.insert(key)
                if let previous = proposed.removeValue(forKey: .current(key)), previous.isPinned {
                    proposed[.retired(previous.allocation.generation)] = previous
                }
                let (next, overflow) = incoming.addingReportingOverflow(costs[key]!)
                guard !overflow else { return nil }
                incoming = next
            }
            guard allocationCache.evictToFit(&proposed, incomingCost: incoming, protected: keys) else { return nil }
            return (allocationCache.revision, missing)
        }
        guard var planned else { return nil }
        let allocate = textureFactory ?? { [device] in
            device.makeSceneTexture(descriptor: $0)
        }
        var reclaimedIdle = false
        var candidates: [Candidate] = []
        for key in planned.missing {
            let descriptor = descriptors[key]!
            var texture = allocate(descriptor)
            if texture == nil, !reclaimedIdle {
                reclaimedIdle = true
                guard let revision = allocationCache.reclaimIdleAllocations(
                    expectedRevision: planned.revision, protectedKeys: keys.union(recoveryProtectedKeys))
                else { return nil }
                planned.revision = revision
                texture = allocate(descriptor)
            }
            guard let texture,
                  let identity = allocationCache.issuePhysicalIdentity(textures: [texture]) else { return nil }
            candidates.append(.init(key: key, allocation: .composition(texture, identity), byteCost: costs[key]!))
        }
        return allocationCache.locked {
            guard allocationCache.revision == planned.revision else { return nil }
            let staged: AllocationCache.Staged
            if candidates.isEmpty {
                staged = (allocationCache.residents, allocationCache.accessCounter)
            } else {
                guard let value = allocationCache.stageCandidates(candidates, protectedKeys: keys) else { return nil }
                staged = value
            }
            var values = staged.values
            var result: [CacheKey: PinnedTexture] = [:]
            for key in keys {
                guard var entry = values[.current(key)],
                      case let .composition(texture, identity) = entry.allocation else { return nil }
                let id = UUID()
                entry.submissionPins[id] = .init(orderingContext: .init(commandBuffer: commandBuffer))
                values[.current(key)] = entry
                result[key] = .init(texture: texture, pin: .init(identity: id, purpose: .submission,
                    generation: identity.generation, cache: allocationCache))
            }
            allocationCache.apply((values, staged.access))
            return result
        }
    }

    /// D1 composition-group target. The allocation is keyed by the logical
    /// group (its root layer) and the extent, so simultaneous groups each
    /// own isolated storage; the format follows the pool's backbuffer color
    /// contract and the caller clears transparently each frame. Content is
    /// never preserved across frames — history retention stays explicit
    /// graph-target territory.
    func compositionGroupTarget(
        layerID: Int,
        width requestedWidth: Int,
        height requestedHeight: Int,
        commandBuffer: MTLCommandBuffer,
        textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)? = nil
    ) -> (texture: MTLTexture, pin: SceneGraphRenderTargetResidencyPin)? {
        guard let (width, height) = SceneOffscreenResolutionPolicy.resolvedDimensions(
            width: requestedWidth,
            height: requestedHeight,
            hardLimit: maxDimension,
            policy: .exactInputExtent
        ) else { return nil }
        let key = CacheKey.compositionGroup(
            layerID: layerID,
            width: width,
            height: height
        )
        func pinCurrent() -> (MTLTexture, SceneGraphRenderTargetResidencyPin)? {
            allocationCache.locked {
                guard var entry = allocationCache.residents[.current(key)],
                      !entry.isResetInvalidated,
                      entry.submissionPins.values.allSatisfy({
                          $0.orderingContext?.accepts(commandBuffer) == true
                      }),
                      case .composition(let texture, let identity) = entry.allocation
                else { return nil }
                let pinID = UUID()
                entry.submissionPins[pinID] = .init(orderingContext:
                    .init(commandBuffer: commandBuffer))
                allocationCache.residents[.current(key)] = entry
                allocationCache.revision = UUID()
                return (texture, .init(identity: pinID, purpose: .submission,
                    generation: identity.generation, cache: allocationCache))
            }
        }
        if let current = pinCurrent() { return current }
        guard let texture = allocateCompositionTexture(key: key, width: width, height: height,
            label: "SceneCompositionGroup \(layerID) \(width)x\(height)", textureFactory: textureFactory),
              let current = pinCurrent(), current.0 === texture else { return nil }
        return current
    }

    /// Standalone sources and groups share one allocation boundary. Completion
    /// may release unrelated pins while Metal allocates; only reset or a change
    /// to this key makes a successful candidate stale. Pinning follows commit.
    private func allocateCompositionTexture(
        key: CacheKey, width: Int, height: Int, label: String,
        textureFactory: ((MTLTextureDescriptor) -> MTLTexture?)?
    ) -> MTLTexture? {
        guard let byteCost = byteCost(width: width, height: height, textureCount: 1),
              byteCost <= residentByteBudget else { return nil }
        let mayEvict = !key.isOptionalResolve
        let protected: Set<CacheKey> = [key]
        guard let original = allocationCache.locked({
            () -> (revision: UUID, epoch: UUID, generation: UInt64?)? in
            var proposed = allocationCache.residents
            if let previous = proposed.removeValue(forKey: .current(key)), previous.isPinned {
                proposed[.retired(previous.allocation.generation)] = previous
            }
            guard allocationCache.evictToFit(&proposed, incomingCost: byteCost,
                protected: protected, mayEvict: mayEvict) else { return nil }
            return (allocationCache.revision, allocationCache.resetEpoch,
                    allocationCache.residents[.current(key)]?.allocation.generation)
        }) else { return nil }
        var expectedRevision = original.revision
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat,
            width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let allocate = textureFactory ?? { [device] in
            device.makeSceneTexture(descriptor: $0)
        }
        var texture = allocate(descriptor)
        if texture == nil {
            guard mayEvict, let revision = allocationCache.reclaimIdleAllocations(
                expectedRevision: expectedRevision, protectedKeys: protected)
            else { return nil }
            expectedRevision = revision
            texture = allocate(descriptor)
        }
        guard let texture,
              let identity = allocationCache.issuePhysicalIdentity(textures: [texture])
        else { return nil }
        texture.label = label
        let candidate = Candidate(key: key, allocation: .composition(texture, identity), byteCost: byteCost)
        return allocationCache.locked {
            guard allocationCache.resetEpoch == original.epoch,
                  allocationCache.residents[.current(key)]?.allocation.generation
                    == original.generation,
                  let staged = allocationCache.stageCandidates([candidate], protectedKeys: protected, mayEvict: mayEvict)
            else { return nil }
            allocationCache.apply(staged)
            return texture
        }
    }

    func persistentTargetPlans(
        admittedGraphs: [SceneAuthoredEffectRenderPlan],
        materialFunctionTargetsByEffect: [SceneAuthoredEffectRenderPlan.EffectKey: Set<SceneAuthoredEffectRenderPlan.TextureIdentity>] = [:],
        pairPlan: SceneLayerFullFramePairPlan,
        extentPolicy: SceneFullFrameExtentPolicy = .standard,
        requestedWidth: Int,
        requestedHeight: Int
    ) -> (plans: [SceneGraphRenderTargetPlan], makeInputsDigests: [Int], width: Int, height: Int)? {
        guard case let .success(value) = persistentTargetPlansResult(
            admittedGraphs: admittedGraphs,
            materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
            pairPlan: pairPlan,
            extentPolicy: extentPolicy,
            requestedWidth: requestedWidth,
            requestedHeight: requestedHeight
        ) else { return nil }
        return value
    }

    /// M4.1：persistentTargetPlansResult 的内容键身份。capability token
    /// 值等价于 owner+capability+layer（catalog 不可变）——图集合随
    /// capabilityID 不变；capability 换代自动换键。
    nonisolated struct PersistentPlansMemoIdentity: Hashable {
        let capabilityToken: SceneResolvedMaterialExecutionCapabilityCatalog.Token
        let layerID: Int
    }

    nonisolated private struct PersistentPlansMemoKey: Hashable {
        let identity: PersistentPlansMemoIdentity
        /// 缺口 5b 候选 A：原始 extent policy 纳入 memo 键——规划档位
        /// 变更时旧条目不可能命中新计划（M4.1 键覆盖全部输入）。
        let extentPolicy: SceneFullFrameExtentPolicy
        let width: Int
        let height: Int
        let usesProjectFramebufferScale: Bool
        let materialFunctionTargets: [SceneAuthoredEffectRenderPlan.EffectKey: Set<SceneAuthoredEffectRenderPlan.TextureIdentity>]
    }

    nonisolated private struct PersistentPlansMemoValue {
        let plans: [SceneGraphRenderTargetPlan]
        let makeInputsDigests: [Int]
        let width: Int
        let height: Int
        let scaledFramebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase?
        // Requested pair storage is part of this original memo. A shared
        // request may retain its successful owned fallback, as before.
        var layerPlans: [SceneLayerGraphTargetPlan.FullFramePairStorage: SceneLayerGraphTargetPlan] = [:]
    }

    private var persistentPlansMemo: [PersistentPlansMemoKey: PersistentPlansMemoValue] = [:]

    func persistentTargetPlansResult(
        admittedGraphs: [SceneAuthoredEffectRenderPlan],
        materialFunctionTargetsByEffect: [SceneAuthoredEffectRenderPlan.EffectKey: Set<SceneAuthoredEffectRenderPlan.TextureIdentity>] = [:],
        pairPlan: SceneLayerFullFramePairPlan,
        extentPolicy: SceneFullFrameExtentPolicy = .standard,
        requestedWidth: Int,
        requestedHeight: Int,
        scaledFramebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase? = nil,
        plansMemoIdentity: PersistentPlansMemoIdentity? = nil
    ) -> Result<(
        plans: [SceneGraphRenderTargetPlan],
        makeInputsDigests: [Int],
        width: Int,
        height: Int
    ), ScenePersistentGraphTargetPlanningFailure> {
        guard !admittedGraphs.isEmpty,
              admittedGraphs.count == pairPlan.effects.count,
              admittedGraphs.allSatisfy({ $0.layerID == pairPlan.layerID }) else {
            return .failure(.invalidRequest)
        }
        // All chain members share one exact or proportionally bounded grid.
        guard let size = SceneOffscreenResolutionPolicy.resolvedDimensions(
            width: requestedWidth,
            height: requestedHeight,
            hardLimit: maxDimension,
            policy: SceneOffscreenResolutionPolicy.chainPlanningPolicy(
                extentPolicy
            )
        ) else { return .failure(.invalidExtent) }
        // M4.1：make 为纯函数，键覆盖全部输入；命中即跳过逐层 make
        // （帧路径 adm 段 25.5ms 主项）。capability 换代自动换键；
        // reset() 清空；失败结果不缓存（保持重试语义）。
        if let plansMemoIdentity {
            let memoKey = PersistentPlansMemoKey(
                identity: plansMemoIdentity,
                extentPolicy: extentPolicy,
                width: size.0,
                height: size.1,
                usesProjectFramebufferScale: scaledFramebufferBase?.maximumTargetDimension != nil,
                materialFunctionTargets: materialFunctionTargetsByEffect
            )
            if let cached = persistentPlansMemo[memoKey],
               cached.scaledFramebufferBase == scaledFramebufferBase {
                return .success(
                    (plans: cached.plans,
                     makeInputsDigests: cached.makeInputsDigests,
                     width: cached.width,
                     height: cached.height)
                )
            }
            let derived = persistentTargetPlans(
                admittedGraphs: admittedGraphs,
                materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
                pairPlan: pairPlan,
                size: size,
                scaledFramebufferBase: scaledFramebufferBase
            )
            guard case let .success(value) = derived else { return derived }
            persistentPlansMemo[memoKey] = .init(
                plans: value.plans, makeInputsDigests: value.makeInputsDigests,
                width: value.width, height: value.height,
                scaledFramebufferBase: scaledFramebufferBase
            )
            return .success(
                (plans: value.plans,
                 makeInputsDigests: value.makeInputsDigests,
                 width: value.width,
                 height: value.height)
            )
        }
        return persistentTargetPlans(
            admittedGraphs: admittedGraphs,
            materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
            pairPlan: pairPlan,
            size: size,
            scaledFramebufferBase: scaledFramebufferBase
        )
    }

    func persistentLayerTargetPlanResult(
        admittedGraphs: [SceneAuthoredEffectRenderPlan],
        materialFunctionTargetsByEffect: [SceneAuthoredEffectRenderPlan.EffectKey: Set<SceneAuthoredEffectRenderPlan.TextureIdentity>],
        pairPlan: SceneLayerFullFramePairPlan,
        extentPolicy: SceneFullFrameExtentPolicy,
        requestedWidth: Int, requestedHeight: Int,
        scaledFramebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase? = nil,
        usesSharedFullFrameWorkingPair: Bool,
        plansMemoIdentity: PersistentPlansMemoIdentity?
    ) -> Result<SceneLayerGraphTargetPlan, ScenePersistentGraphTargetPlanningFailure> {
        let prepared: (plans: [SceneGraphRenderTargetPlan], makeInputsDigests: [Int], width: Int, height: Int)
        switch persistentTargetPlansResult(
            admittedGraphs: admittedGraphs,
            materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
            pairPlan: pairPlan, extentPolicy: extentPolicy,
            requestedWidth: requestedWidth, requestedHeight: requestedHeight,
            scaledFramebufferBase: scaledFramebufferBase,
            plansMemoIdentity: plansMemoIdentity
        ) {
        case let .success(value): prepared = value
        case let .failure(failure): return .failure(failure)
        }
        let requestedStorage: SceneLayerGraphTargetPlan.FullFramePairStorage =
            usesSharedFullFrameWorkingPair ? .shared : .owned
        let memoKey = plansMemoIdentity.map {
            PersistentPlansMemoKey(identity: $0, extentPolicy: extentPolicy,
                width: prepared.width, height: prepared.height,
                usesProjectFramebufferScale: scaledFramebufferBase?.maximumTargetDimension != nil,
                materialFunctionTargets: materialFunctionTargetsByEffect)
        }
        if let memoKey, let cached = persistentPlansMemo[memoKey]?.layerPlans[requestedStorage] {
            return .success(cached)
        }
        // The pool's device, format, hard limit and budget are immutable. The
        // existing capability token binds graph/pair topology; the memo key
        // covers extent, function targets and requested pair storage.
        let storages: [SceneLayerGraphTargetPlan.FullFramePairStorage] =
            usesSharedFullFrameWorkingPair ? [.shared, .owned] : [.owned]
        var lastFailure = SceneLayerGraphTargetPlan.Failure.invalidPlan
        for storage in storages {
            switch SceneLayerGraphTargetPlan.make(
                plans: prepared.plans, pairPlan: pairPlan, byteBudget: residentByteBudget,
                pairStorage: storage, makeInputsDigests: prepared.makeInputsDigests,
                admittedGraphs: admittedGraphs,
                materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
                capabilityID: plansMemoIdentity?.capabilityToken.capabilityID
            ) {
            case let .success(plan):
                if let memoKey { persistentPlansMemo[memoKey]?.layerPlans[requestedStorage] = plan }
                return .success(plan)
            case let .failure(failure): lastFailure = failure
            }
        }
        return .failure(.layerTargetPlan(lastFailure))
    }

    /// make 的纯推导体（无状态；memo 未命中时执行）。
    private func persistentTargetPlans(
        admittedGraphs: [SceneAuthoredEffectRenderPlan],
        materialFunctionTargetsByEffect: [SceneAuthoredEffectRenderPlan.EffectKey: Set<SceneAuthoredEffectRenderPlan.TextureIdentity>],
        pairPlan: SceneLayerFullFramePairPlan,
        size: (width: Int, height: Int),
        scaledFramebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase?
    ) -> Result<(
        plans: [SceneGraphRenderTargetPlan],
        makeInputsDigests: [Int],
        width: Int,
        height: Int
    ), ScenePersistentGraphTargetPlanningFailure> {
        let boundedFramebufferBase = scaledFramebufferBase.flatMap { base -> SceneGraphRenderTargetPlan.ScaledFramebufferBase? in
            if base.maximumTargetDimension != nil { return base }
            let (width, height) = SceneOffscreenResolutionPolicy.limitedDimensions(
                width: base.width, height: base.height,
                maximumDimension: SceneOffscreenResolutionPolicy.maximumDimension(
                    hardLimit: maxDimension, policy: .standard
                )
            )
            return (width, height) == size ? nil : .init(width: width, height: height)
        }
        var plans: [SceneGraphRenderTargetPlan] = []
        plans.reserveCapacity(admittedGraphs.count)
        var makeInputsDigests: [Int] = []
        makeInputsDigests.reserveCapacity(admittedGraphs.count)
        for (index, values) in zip(admittedGraphs, pairPlan.effects).enumerated() {
            let (graph, pairStep) = values
            let inputRole: SceneAuthoredEffectInputRole = index == 0
                ? .layerSource : .priorEffectOutput
            let targets = materialFunctionTargetsByEffect[pairStep.effect] ?? []
            let planResult = SceneGraphRenderTargetPlan.make(
                graph: graph,
                inputRole: inputRole,
                inputWidth: size.width,
                inputHeight: size.height,
                scaledFramebufferBase: boundedFramebufferBase,
                materialFunctionTargets: targets,
                backbufferFormat: backbufferFormat
            )
            let plan: SceneGraphRenderTargetPlan
            switch planResult {
            case let .success(value): plan = value
            case let .failure(failure): return .failure(.graphTargetPlan(failure))
            }
            makeInputsDigests.append(SceneGraphRenderTargetPlan.makeInputsDigest(
                inputRole: inputRole,
                inputWidth: size.width,
                inputHeight: size.height,
                scaledFramebufferBase: plan.scaledFramebufferBase,
                materialFunctionTargets: targets,
                backbufferFormat: backbufferFormat
            ))
            guard graph.effects.first?.key == pairStep.effect else {
                return .failure(.graphTargetIdentityMismatch)
            }
            guard plan.inputRole == inputRole,
                  plan.input == pairStep.inputIdentity,
                  plan.output == pairStep.outputIdentity else {
                return .failure(.graphTargetIdentityMismatch)
            }
            plans.append(plan)
        }
        return .success((
            plans: plans,
            makeInputsDigests: makeInputsDigests,
            width: size.width,
            height: size.height
        ))
    }

    func retireOversizedModelShadows(faceLimit: Int, pointAtlasWidthLimit: Int) {
        allocationCache.retireCurrent {
            guard case let .modelShadow(_, width, height) = $0 else { return false }
            return width > (width == height ? faceLimit : pointAtlasWidthLimit)
        }
    }

    func retirePointVolumeDepth() -> Bool {
        allocationCache.retireCurrent {
            if case .modelCameraDepth = $0 { return true }
            return false
        }
    }

    func reset() {
        allocationCache.reset()
        persistentPlansMemo.removeAll(keepingCapacity: true)
    }

    func byteCost(width: Int, height: Int, textureCount: Int = 1, levels: Int = 1,
                  bytesPerPixel: Int? = nil) -> Int? {
        let pixelBytes = bytesPerPixel ?? backbufferFormat.logicalBytesPerPixel
        var cost = 0, w = width, h = height
        for _ in 0..<levels {
            let (pixels, pixelOverflow) = w.multipliedReportingOverflow(by: h)
            let (level, byteOverflow) = pixels.multipliedReportingOverflow(by: pixelBytes)
            let (next, overflow) = cost.addingReportingOverflow(level)
            guard !pixelOverflow, !byteOverflow, !overflow else { return nil }
            cost = next
            w = max(1, w / 2)
            h = max(1, h / 2)
        }
        let (total, overflow) = cost.multipliedReportingOverflow(by: textureCount)
        return overflow ? nil : total
    }

}

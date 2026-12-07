import Foundation
import Metal

nonisolated struct SceneGraphCommandQueueOrderingContext {
    let commandBuffer: MTLCommandBuffer
    var isPending: Bool { commandBuffer.status == .notEnqueued }

    func accepts(_ actual: MTLCommandBuffer?) -> Bool {
        guard let actual else { return false }
        return actual === commandBuffer && isPending
    }
}

nonisolated struct SceneOffscreenTextureAllocationCandidate {
    let key: SceneOffscreenTextureAllocationCache.Key
    let allocation: SceneOffscreenTextureAllocationCache.Allocation
    let byteCost: Int

    var keyMatchesAllocation: Bool {
        switch (key, allocation) {
        case let (.composition(width, height), .composition(texture, _)),
             let (.sourceMaterial(_, width, height), .composition(texture, _)),
             let (.terminalInput(_, _, width, height), .composition(texture, _)):
            texture.width == width && texture.height == height && texture.mipmapLevelCount == 1
        case (.terminalResolve, .composition(let texture, _)), (.colorSuffix, .composition(let texture, _)):
            texture.mipmapLevelCount == 1
        case let (.modelShadow(_, width, height), .composition(texture, _)),
             let (.modelCameraDepth(width, height), .composition(texture, _)):
            texture.width == width && texture.height == height
                && texture.pixelFormat == .depth32Float && texture.mipmapLevelCount == 1
                && texture.usage.contains([.shaderRead, .renderTarget])
        case let (.puppetClipping(_, _, _, width, height), .composition(texture, _)):
            texture.width == width && texture.height == height
                && texture.pixelFormat == .r8Unorm && texture.mipmapLevelCount == 1
                && texture.textureType == .type2D && texture.sampleCount == 1
                && texture.storageMode == .private
                && texture.usage.contains([.shaderRead, .renderTarget])
        case let (.environment(width, height, _), .composition(texture, _)):
            texture.width == width && texture.height == height
        case let (.compositionGroup(_, width, height), .composition(texture, _)):
            texture.width == width && texture.height == height
        case let (.sceneColor(width, height, pixelFormat, intent), .sceneColor(targets)):
            targets.intent == intent
                && targets.first.width == width && targets.first.height == height
                && targets.first.pixelFormat == pixelFormat
                && targets.second.width == width && targets.second.height == height
                && targets.second.pixelFormat == pixelFormat
                && targets.first.mipmapLevelCount == intent.mipLevelCount(width: width, height: height)
                && targets.second.mipmapLevelCount == targets.first.mipmapLevelCount
                && (intent.needsDisplayScratch(pixelFormat: pixelFormat) ? targets.display.map {
                    $0.width == width && $0.height == height
                        && $0.pixelFormat == pixelFormat && $0.mipmapLevelCount == 1
                } == true : targets.display == nil)
        case (.sharedGraphPair, .sharedGraphPair): true
        case (.graph(let effect), .graph(let lease)):
            lease.table.plan.output.effect == effect
        default: false
        }
    }
}

nonisolated extension SceneOffscreenTextureAllocationCache {
    nonisolated struct SharedPair {
        let key: Key
        let pair: SceneOffscreenTexturePool.SharedGraphPair
        let identity: PhysicalIdentity
    }

    func currentSharedPairLocked(
        for plan: SceneLayerGraphTargetPlan,
        values: [ResidentKey: Entry]
    ) -> SharedPair? {
        guard let dimensions = plan.sharedPairDimensions else { return nil }
        let key = Key.sharedGraphPair(
            width: dimensions.width,
            height: dimensions.height
        )
        guard let entry = values[.current(key)],
              !entry.isResetInvalidated,
              case .sharedGraphPair(let pair, let identity) = entry.allocation else {
            return nil
        }
        return .init(key: key, pair: pair, identity: identity)
    }

    func sharedPairMatches(
        _ pair: SharedPair?,
        allocation: SceneLayerGraphTargetAllocation
    ) -> Bool {
        guard allocation.plan.pairStorage == .shared else { return pair == nil }
        return pair?.identity.generation == allocation.fullFramePairGeneration
    }

    func reservationStillMatches(
        _ original: GraphReservation,
        _ refreshed: GraphReservation
    ) -> Bool {
        original.resetEpoch == refreshed.resetEpoch
            && original.historySeedGeneration == refreshed.historySeedGeneration
            && original.replacedCurrentGeneration == refreshed.replacedCurrentGeneration
            && original.consumedRetiredGeneration == refreshed.consumedRetiredGeneration
            && original.cachedAllocation?.generation
                == refreshed.cachedAllocation?.generation
            && original.reusableAllocation?.generation
                == refreshed.reusableAllocation?.generation
            && original.sharedPair?.key == refreshed.sharedPair?.key
            && original.sharedPair?.identity.generation
                == refreshed.sharedPair?.identity.generation
    }

    func makeCommit(
        _ value: (
            graph: SceneLayerGraphTargetAllocation,
            submission: UUID,
            history: [EffectKey: UUID],
            tokens: [EffectKey: Set<Token>],
            sharedPair: (generation: UInt64, submission: UUID)?
        )
    ) -> ScenePreparedPersistentGraphTargets.Commit {
        let submission = SceneGraphRenderTargetResidencyPin(
            identity: value.submission,
            purpose: .submission,
            generation: value.graph.generation,
            cache: self
        )
        let history = Dictionary(uniqueKeysWithValues: value.tokens.map {
            effect, tokens in
            (effect, SceneGraphRenderTargetResidencyPin(
                identity: value.history[effect]!,
                purpose: .history(effect, tokens),
                generation: value.graph.generation,
                cache: self
            ))
        })
        let sharedPair = value.sharedPair.map {
            SceneGraphRenderTargetResidencyPin(
                identity: $0.submission,
                purpose: .submission,
                generation: $0.generation,
                cache: self
            )
        }
        return .init(
            leases: value.graph.leases,
            submissionPin: submission,
            historyPinsByEffect: history,
            sharedPairPin: sharedPair
        )
    }
}

nonisolated extension SceneOffscreenTextureAllocationCache.Entry {
    func permitsFrameTextureReuse(on commandBuffer: MTLCommandBuffer?) -> Bool {
        guard case .composition(let texture, _) = allocation,
              !isResetInvalidated, preparationPins.isEmpty,
              historyPins.isEmpty, sceneColorPins.isEmpty else { return false }
        guard !submissionPins.isEmpty else { return true }
        guard let commandBuffer, commandBuffer.status == .notEnqueued else { return false }
        let queue = commandBuffer.commandQueue
        let tracked = texture.hazardTrackingMode == .tracked
        return submissionPins.values.allSatisfy { pin in
            guard let previous = pin.orderingContext?.commandBuffer else { return false }
            return previous === commandBuffer
                || tracked && SceneCommandBufferOrdering.isEnqueued(previous, on: queue)
        }
    }

    func permitsSharedPairReuse(
        orderingContext: SceneGraphCommandQueueOrderingContext?
    ) -> Bool {
        guard case .sharedGraphPair = allocation,
              preparationPins.isEmpty, !isResetInvalidated else { return false }
        guard !submissionPins.isEmpty else { return true }
        guard let orderingContext, orderingContext.isPending else { return false }
        let current = orderingContext.commandBuffer
        return submissionPins.values.allSatisfy { pin in
            guard let prior = pin.orderingContext else { return false }
            let previous = prior.commandBuffer
            if current === previous { return true }
            return SceneCommandBufferOrdering.isEnqueued(previous, on: current.commandQueue)
        }
    }
}

nonisolated extension SceneOffscreenTexturePool {
    func requiredSharedPairKeys(
        for plans: [ScenePersistentGraphTargetFramePlan]
    ) -> Set<SceneOffscreenTextureAllocationCache.Key>? {
        var keys = Set<SceneOffscreenTextureAllocationCache.Key>()
        for framePlan in plans where framePlan.graphPlan.pairStorage == .shared {
            guard let dimensions = framePlan.graphPlan.sharedPairDimensions else {
                return nil
            }
            keys.insert(.sharedGraphPair(
                width: dimensions.width,
                height: dimensions.height
            ))
        }
        return keys
    }

    func ensureSharedPairs(
        _ keys: Set<SceneOffscreenTextureAllocationCache.Key>,
        recoveryBatch: SceneGraphAllocationRecoveryBatch? = nil
    ) -> Bool {
        let recoveryBatch = recoveryBatch ?? .init(cache: allocationCache, protectedKeys: keys)
        guard !keys.isEmpty else { return recoveryBatch.hasCurrentEpoch }
        let sortedKeys = keys.sorted(by: { lhs, rhs in
            switch (lhs, rhs) {
            case let (.sharedGraphPair(lw, lh), .sharedGraphPair(rw, rh)):
                return (lw, lh) < (rw, rh)
            default:
                return false
            }
        })
        var candidates: [SceneOffscreenTextureAllocationCache.Candidate] = []
        for key in sortedKeys {
            guard case .sharedGraphPair(let width, let height) = key else {
                return false
            }
            guard allocationCache.allocation(for: key) == nil else { continue }
            guard let candidate = sharedPairCandidate(
                width: width, height: height, recoveryBatch: recoveryBatch
            ) else { return false }
            candidates.append(candidate)
        }
        return recoveryBatch.commitSharedPairs(
            candidates,
            requiredKeys: keys
        )
    }

}

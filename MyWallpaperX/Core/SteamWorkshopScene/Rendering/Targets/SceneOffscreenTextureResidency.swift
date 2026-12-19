import Foundation
import Metal

nonisolated final class ScenePreparedPersistentGraphTargets {
    typealias EffectKey = SceneAuthoredEffectRenderPlan.EffectKey
    typealias Token = SceneGraphExecutionState.PhysicalToken

    nonisolated struct HistoryRehydrateCopy {
        let sourceToken: Token
        let sourceTexture: MTLTexture
        let targetToken: Token
        let targetTexture: MTLTexture
    }
    nonisolated struct Commit {
        let leases: [SceneGraphRenderTargetLease]
        let submissionPin: SceneGraphRenderTargetResidencyPin
        let historyPinsByEffect: [EffectKey: SceneGraphRenderTargetResidencyPin]
        let sharedPairPin: SceneGraphRenderTargetResidencyPin?

        func releaseAll() {
            submissionPin.release()
            historyPinsByEffect.values.forEach { $0.release() }
            sharedPairPin?.release()
        }
    }
    nonisolated struct CommitRequest {
        let cache: SceneOffscreenTextureAllocationCache
        let candidate: SceneOffscreenTextureAllocationCache.Candidate
        let reservation: SceneOffscreenTextureAllocationCache.GraphReservation
        let historyTokensByEffect: [EffectKey: Set<Token>]
        /// Effects whose launch-time visual fallback discarded every planned
        /// history target before encode. They retain no history pin.
        let discardedHistoryEffects: Set<EffectKey>
        let commandBuffer: MTLCommandBuffer?
    }

    nonisolated struct AdmissionInput {
        let historyRehydrateCopiesByEffect: [EffectKey: [HistoryRehydrateCopy]]
        let cache: SceneOffscreenTextureAllocationCache
        let candidate: SceneOffscreenTextureAllocationCache.Candidate
        let reservation: SceneOffscreenTextureAllocationCache.GraphReservation
    }

    func takeAdmissionInput() -> AdmissionInput? {
        lock.lock()
        defer { lock.unlock() }
        guard isAvailable else { return nil }
        isAvailable = false
        return .init(historyRehydrateCopiesByEffect: historyRehydrateCopiesByEffect,
            cache: cache, candidate: candidate, reservation: reservation)
    }

    let leases: [SceneGraphRenderTargetLease]
    let historyRehydrateCopiesByEffect: [EffectKey: [HistoryRehydrateCopy]]
    private let cache: SceneOffscreenTextureAllocationCache
    private let candidate: SceneOffscreenTextureAllocationCache.Candidate
    private let reservation: SceneOffscreenTextureAllocationCache.GraphReservation
    private let lock = NSLock()
    private var isAvailable = true

    init(
        leases: [SceneGraphRenderTargetLease],
        historyRehydrateCopiesByEffect: [EffectKey: [HistoryRehydrateCopy]],
        cache: SceneOffscreenTextureAllocationCache,
        candidate: SceneOffscreenTextureAllocationCache.Candidate,
        reservation: SceneOffscreenTextureAllocationCache.GraphReservation
    ) {
        self.leases = leases
        self.historyRehydrateCopiesByEffect = historyRehydrateCopiesByEffect
        self.cache = cache
        self.candidate = candidate
        self.reservation = reservation
    }

    func takeCommitRequest(
        historyTokensByEffect: [EffectKey: Set<Token>],
        discardedHistoryEffects: Set<EffectKey> = [],
        commandBuffer: MTLCommandBuffer?
    ) -> CommitRequest? {
        lock.lock()
        guard isAvailable else { lock.unlock(); return nil }
        isAvailable = false
        lock.unlock()
        return .init(
            cache: cache, candidate: candidate, reservation: reservation,
            historyTokensByEffect: historyTokensByEffect,
            discardedHistoryEffects: discardedHistoryEffects,
            commandBuffer: commandBuffer
        )
    }

    func commitAndPin(
        historyTokensByEffect: [EffectKey: Set<Token>],
        discardedHistoryEffects: Set<EffectKey> = [],
        commandBuffer: MTLCommandBuffer? = nil
    ) -> Commit? {
        guard let request = takeCommitRequest(
            historyTokensByEffect: historyTokensByEffect,
            discardedHistoryEffects: discardedHistoryEffects,
            commandBuffer: commandBuffer
        ) else { return nil }
        return cache.commitAndPin([request])?.first
    }
}

nonisolated final class SceneGraphRenderTargetResidencyPin: @unchecked Sendable {
    typealias EffectKey = SceneAuthoredEffectRenderPlan.EffectKey
    typealias Token = SceneGraphExecutionState.PhysicalToken

    nonisolated enum Purpose: Hashable {
        case submission
        case sceneColor
        case history(EffectKey, Set<Token>)
    }

    let purpose: Purpose
    let generation: UInt64
    var effect: EffectKey? {
        guard case .history(let effect, _) = purpose else { return nil }
        return effect
    }

    private let identity: UUID
    private let cache: SceneOffscreenTextureAllocationCache
    private let lock = NSLock()
    private var active = true

    init(
        identity: UUID,
        purpose: Purpose,
        generation: UInt64,
        cache: SceneOffscreenTextureAllocationCache
    ) {
        self.identity = identity
        self.purpose = purpose
        self.generation = generation
        self.cache = cache
    }

    func release() {
        lock.lock()
        guard active else { lock.unlock(); return }
        active = false
        lock.unlock()
        cache.releasePin(identity: identity)
    }

    deinit { release() }
}

nonisolated struct SceneGraphHistoryResidency {
    typealias EffectKey = SceneAuthoredEffectRenderPlan.EffectKey
    typealias Token = SceneGraphExecutionState.PhysicalToken

    nonisolated struct Binding {
        let texture: MTLTexture
        let byteCost: Int
        let slot: Int
    }

    let plan: SceneLayerGraphTargetPlan
    let generation: UInt64
    let bindings: [Token: Binding]
    let tokensByEffect: [EffectKey: Set<Token>]

    var textureCount: Int { bindings.count }
    var byteCost: Int { bindings.values.reduce(0) { $0 + $1.byteCost } }

    var seed: SceneGraphHistorySeed {
        if bindings.isEmpty {
            return .init(generation: generation, texturesBySlot: [:],
                         tokensBySlot: [:], tokensByEffect: tokensByEffect)
        }
        if bindings.count == 1, let (token, binding) = bindings.first {
            return .init(generation: generation, texturesBySlot: [binding.slot: binding.texture],
                         tokensBySlot: [binding.slot: token], tokensByEffect: tokensByEffect)
        }
        var textures: [Int: MTLTexture] = [:]
        var tokens: [Int: Token] = [:]
        textures.reserveCapacity(bindings.count)
        tokens.reserveCapacity(bindings.count)
        for (token, binding) in bindings {
            precondition(tokens.updateValue(token, forKey: binding.slot) == nil)
            textures[binding.slot] = binding.texture
        }
        return .init(generation: generation, texturesBySlot: textures,
                     tokensBySlot: tokens, tokensByEffect: tokensByEffect)
    }

    static func project(_ bindings: [Token: Binding], onto tokens: Set<Token>) -> [Token: Binding]? {
        if tokens.isEmpty { return [:] }
        if tokens.count == bindings.count {
            return tokens.allSatisfy { bindings[$0] != nil } ? bindings : nil
        }
        guard tokens.count < bindings.count else { return nil }
        var retained: [Token: Binding] = [:]
        retained.reserveCapacity(tokens.count)
        for token in tokens {
            guard let binding = bindings[token] else { return nil }
            retained[token] = binding
        }
        return retained
    }

    func retaining(tokens: Set<Token>) -> Self? {
        guard let retained = Self.project(bindings, onto: tokens) else { return nil }
        let effects = tokens.isEmpty ? [:] : tokensByEffect.compactMapValues { value -> Set<Token>? in
            let intersection = value.intersection(tokens)
            return intersection.isEmpty ? nil : intersection
        }
        return .init(plan: plan, generation: generation, bindings: retained, tokensByEffect: effects)
    }

    /// Pair extent changes do not invalidate fixed-size authored history FBOs.
    /// Any changed history descriptor keeps the old pin resident but prevents
    /// that generation from becoming a rehydrate seed.
    func isCompatible(with candidate: SceneLayerGraphTargetPlan) -> Bool {
        // GraphTargetPlan.make fixes a unique, ordered stage for each
        // key effect and dense, immutable slot IDs. Reuse those relations
        // instead of rebuilding dictionaries in the residency hot path.
        guard plan.key == candidate.key,
              plan.stages.count == candidate.stages.count else { return false }
        var eligibleCount = 0
        for slot in candidate.slots {
            guard let effect = slot.historyEffect else { continue }
            guard tokensByEffect[effect] != nil else { return false }
            eligibleCount += 1
        }
        guard eligibleCount == bindings.count else { return false }
        var usedSlots: Set<Int> = []
        usedSlots.reserveCapacity(eligibleCount)
        var matchedEffects = 0
        for (old, new) in zip(plan.stages, candidate.stages) {
            guard let effect = new.plan.output.effect, let tokens = tokensByEffect[effect] else { continue }
            guard !tokens.isEmpty, old.plan.output.effect == effect,
                  matchesHistory(old: old, new: new),
                  tokens.count == new.historyClosureIdentities.count else { return false }
            matchedEffects += 1
            for token in tokens {
                guard let id = bindings[token]?.slot, candidate.slots.indices.contains(id),
                      plan.slots.indices.contains(id), usedSlots.insert(id).inserted,
                      plan.slots[id].historyEffect == effect, candidate.slots[id].historyEffect == effect,
                      plan.slots[id].descriptor == candidate.slots[id].descriptor
                else { return false }
            }
        }
        // Each token must name the right effect's unique slot, so the same
        // token cannot satisfy two effects or disappear from either plan.
        return matchedEffects == tokensByEffect.count && usedSlots.count == bindings.count
    }

    private func matchesHistory(
        old: SceneLayerGraphTargetPlan.Stage, new: SceneLayerGraphTargetPlan.Stage
    ) -> Bool {
        guard old.pairStep == new.pairStep, old.plan.input == new.plan.input,
              old.plan.output == new.plan.output, old.plan.inputRole == new.plan.inputRole,
              old.plan.commands == new.plan.commands,
              old.historyClosureIdentities == new.historyClosureIdentities else { return false }
        // Plan requires unique logical identities. Walk its two authored
        // arrays in parallel when ordinal order matches; reordered targets
        // retain the original identity-based compatibility path.
        if old.plan.logicalTargets.elementsEqual(new.plan.logicalTargets, by: { $0.identity == $1.identity }) {
            for (lhs, rhs) in zip(old.plan.logicalTargets, new.plan.logicalTargets)
                where old.historyClosureIdentities.contains(lhs.identity) {
                guard lhs == rhs, old.slotByIdentity[lhs.identity] == new.slotByIdentity[lhs.identity]
                else { return false }
            }
            return true
        }
        let oldTargets = Dictionary(uniqueKeysWithValues: old.plan.logicalTargets.map { ($0.identity, $0) })
        let newTargets = Dictionary(uniqueKeysWithValues: new.plan.logicalTargets.map { ($0.identity, $0) })
        return old.historyClosureIdentities.allSatisfy {
            oldTargets[$0] == newTargets[$0] && old.slotByIdentity[$0] == new.slotByIdentity[$0]
        }
    }
}

nonisolated struct SceneGraphHistorySeed {
    typealias EffectKey = SceneAuthoredEffectRenderPlan.EffectKey
    typealias Token = SceneGraphExecutionState.PhysicalToken
    let generation: UInt64
    let texturesBySlot: [Int: MTLTexture]
    let tokensBySlot: [Int: Token]
    let tokensByEffect: [EffectKey: Set<Token>]
}

nonisolated struct SceneLayerGraphTargetAllocation {
    typealias EffectKey = SceneAuthoredEffectRenderPlan.EffectKey
    typealias Token = SceneGraphExecutionState.PhysicalToken

    let plan: SceneLayerGraphTargetPlan
    let leases: [SceneGraphRenderTargetLease]
    let texturesBySlot: [Int: MTLTexture]
    let tokenBySlot: [Int: Token]
    let generation: UInt64
    let fullFramePairGeneration: UInt64
    let historyEligibleTokensByEffect: [EffectKey: Set<Token>]
    let requiredHistoryTokenCountByEffect: [EffectKey: Int]
    private let bindings: [Token: SceneGraphHistoryResidency.Binding]

    var textureCount: Int {
        plan.pairStorage == .shared ? max(texturesBySlot.count - 2, 0)
            : texturesBySlot.count
    }

    static func make(
        plan: SceneLayerGraphTargetPlan,
        leases: [SceneGraphRenderTargetLease],
        texturesBySlot: [Int: MTLTexture],
        generation: UInt64,
        tokenBySlot: [Int: Token],
        fullFramePairGeneration: UInt64? = nil
    ) -> Self? {
        let pairGeneration = fullFramePairGeneration ?? generation
        guard generation > 0,
              pairGeneration > 0,
              leases.count == plan.stages.count,
              leases.allSatisfy({ $0.generation == generation }),
              leases.allSatisfy({
                  ($0.fullFramePairStorage == .shared)
                    == (plan.pairStorage == .shared)
              }),
              leases.allSatisfy({
                  $0.fullFramePairGeneration == pairGeneration
              }),
              texturesBySlot.count == plan.slots.count,
              tokenBySlot.count == plan.slots.count,
              Set(tokenBySlot.values).count == tokenBySlot.count else { return nil }
        var bindings: [Token: SceneGraphHistoryResidency.Binding] = [:]
        bindings.reserveCapacity(plan.slots.count)
        var eligible: [EffectKey: Set<Token>] = [:]
        for slot in plan.slots {
            guard let texture = texturesBySlot[slot.id],
                  let token = tokenBySlot[slot.id],
                  let bytes = byteCost(slot.descriptor) else { return nil }
            bindings[token] = .init(texture: texture, byteCost: bytes, slot: slot.id)
            if let effect = slot.historyEffect {
                eligible[effect, default: []].insert(token)
            }
        }
        var required: [EffectKey: Int] = [:]
        for stage in plan.stages {
            guard let effect = stage.plan.output.effect else { return nil }
            if !stage.historyClosureIdentities.isEmpty {
                required[effect] = stage.historyClosureIdentities.count
            }
        }
        guard Set(required.keys) == plan.historyEffects,
              required.allSatisfy({ eligible[$0.key, default: []].count == $0.value }) else {
            return nil
        }
        return .init(
            plan: plan,
            leases: leases,
            texturesBySlot: texturesBySlot,
            tokenBySlot: tokenBySlot,
            generation: generation,
            fullFramePairGeneration: pairGeneration,
            historyEligibleTokensByEffect: eligible,
            requiredHistoryTokenCountByEffect: required,
            bindings: bindings
        )
    }

    func validatedHistoryTokens(
        _ requested: [EffectKey: Set<Token>],
        discarding discardedEffects: Set<EffectKey> = []
    ) -> Set<Token>? {
        guard discardedEffects.allSatisfy({ requiredHistoryTokenCountByEffect[$0] != nil }),
              requested.count == requiredHistoryTokenCountByEffect.count - discardedEffects.count
        else { return nil }
        var union = Set<Token>()
        for (effect, count) in requiredHistoryTokenCountByEffect {
            if discardedEffects.contains(effect) { continue }
            guard let tokens = requested[effect], tokens.count == count else { return nil }
            let eligible = historyEligibleTokensByEffect[effect, default: []]
            for token in tokens {
                guard eligible.contains(token), union.insert(token).inserted else { return nil }
            }
        }
        return union
    }

    func historyResidency(
        tokensByEffect: [EffectKey: Set<Token>]
    ) -> SceneGraphHistoryResidency? {
        let tokens = tokensByEffect.values.reduce(into: Set<Token>()) {
            $0.formUnion($1)
        }
        guard let projected = SceneGraphHistoryResidency.project(bindings, onto: tokens) else { return nil }
        return .init(plan: plan, generation: generation, bindings: projected, tokensByEffect: tokensByEffect)
    }

    private static func byteCost(
        _ descriptor: SceneLayerGraphTargetPlan.Descriptor
    ) -> Int? {
        let (pixels, pixelOverflow) = descriptor.extent.width
            .multipliedReportingOverflow(by: descriptor.extent.height)
        guard !pixelOverflow else { return nil }
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(
            by: descriptor.format.logicalBytesPerPixel
        )
        return byteOverflow ? nil : bytes
    }
}

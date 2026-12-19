import Foundation
import Metal

/// A one-use cache-managed preparation handle. Selection contains original input indices;
/// history/discard arrays align with the selected inputs, in original order.
/// The cache lock is the sole authority for inputs/consume/cancel/deinit.
nonisolated final class SceneGraphPreparationHandle {
    typealias Prepared = ScenePreparedPersistentGraphTargets
    fileprivate let cache: SceneOffscreenTextureAllocationCache
    fileprivate let identity: UUID
    fileprivate let epoch: UUID
    fileprivate var inputs: [Prepared.AdmissionInput]?

    fileprivate init(cache: SceneOffscreenTextureAllocationCache, identity: UUID,
                     epoch: UUID, inputs: [Prepared.AdmissionInput]) {
        self.cache = cache
        self.identity = identity
        self.epoch = epoch
        self.inputs = inputs
    }

    func finalize(
        selectedInputIndices: [Int]? = nil,
        historyTokensByTarget: [[Prepared.EffectKey: Set<Prepared.Token>]],
        discardedHistoryEffectsByTarget: [Set<Prepared.EffectKey>]? = nil,
        commandBuffer: MTLCommandBuffer? = nil
    ) -> [Prepared.Commit]? {
        cache.finalizePreparation(self, selectedInputIndices: selectedInputIndices,
            historyTokensByTarget: historyTokensByTarget,
            discardedHistoryEffectsByTarget: discardedHistoryEffectsByTarget,
            commandBuffer: commandBuffer)
    }

    func cancel() { cache.cancelPreparation(self) }
    deinit { cache.cancelPreparation(self) }
}

nonisolated extension SceneOffscreenTextureAllocationCache {
    /// Consumes prepared inputs without making any history decision. Failure
    /// terminates already-taken inputs, exactly as a failed one-shot commit does.
    func admitPreparedTargets(
        _ targets: [ScenePreparedPersistentGraphTargets]
    ) -> SceneGraphPreparationHandle? {
        var inputs: [ScenePreparedPersistentGraphTargets.AdmissionInput] = []
        for target in targets {
            guard let input = target.takeAdmissionInput() else { return nil }
            inputs.append(input)
        }
        return locked {
            guard !inputs.isEmpty else { return nil }
            var requestedKeys = Set<Key>()
            requestedKeys.reserveCapacity(inputs.count)
            for input in inputs {
                guard input.cache === self, requestedKeys.insert(input.candidate.key).inserted
                else { return nil }
            }
            let identity = UUID()
            let admission = GraphResidencyView.includingGenerations(residents)
            var fresh: [Candidate] = []
            for input in inputs {
                let candidate = input.candidate, original = input.reservation
                guard original.resetEpoch == resetEpoch,
                      original.orderingContext?.isPending != false,
                      case .layerGraph(let graph) = candidate.allocation,
                      candidate.key == .layerGraph(graph.plan.key),
                      candidate.byteCost == graph.plan.residentByteCost,
                      candidate.byteCost >= 0,
                      sharedPairMatches(original.sharedPair, allocation: graph),
                      let refreshed = reserveGraphLocked(plan: graph.plan,
                        orderingContext: original.orderingContext, view: admission.view),
                      reservationStillMatches(original, refreshed) else { return nil }
                if let cached = original.cachedAllocation {
                    guard cached.generation == graph.generation,
                          cached.plan == graph.plan,
                          graph.texturesBySlot.allSatisfy({ slot, texture in
                              cached.texturesBySlot[slot] === texture
                          }) else { return nil }
                } else if let reusable = original.reusableAllocation {
                    let retired = original.consumedRetiredGeneration.flatMap { residents[.retired($0)] }
                    guard Self.retiredMatches(retired, reservation: original, candidate: graph),
                          graph.plan.slots.allSatisfy({ slot in
                              if graph.plan.pairStorage == .shared,
                                 case .fullFrame = slot.kind { return true }
                              return reusable.texturesBySlot[slot.id]
                                  === graph.texturesBySlot[slot.id]
                          }) else { return nil }
                } else {
                    guard !admission.generations.contains(generation: graph.generation) else { return nil }
                    fresh.append(candidate)
                }
            }
            // Perform only the original cache's legal idle replacement/demotion
            // in a local view. No graph/history publication occurs here.
            var next = residents
            var residencyChanged = false
            for input in inputs {
                let original = input.reservation
                guard original.cachedAllocation == nil else { continue }
                if let generation = original.replacedCurrentGeneration {
                    let key = ResidentKey.current(input.candidate.key)
                    guard let old = next[key], old.allocation.generation == generation,
                          old.preparationPins.isEmpty, !old.isResetInvalidated else { return nil }
                    if old.submissionPins.isEmpty && old.sceneColorPins.isEmpty {
                        next.removeValue(forKey: key)
                        residencyChanged = true
                        if let history = old.historyOnlyEntry(),
                           case .history(let value) = history.allocation {
                            next[.history(value.plan.key, generation)] = history
                        }
                    }
                }
                if original.reusableAllocation == nil,
                   let generation = original.consumedRetiredGeneration {
                    guard let old = next[.retired(generation)], !old.isPinned,
                          !old.isResetInvalidated else { return nil }
                    next.removeValue(forKey: .retired(generation))
                    residencyChanged = true
                }
            }
            let rebasedAdmission = residencyChanged
                ? GraphResidencyView.includingGenerations(next) : admission
            var rebased: [ScenePreparedPersistentGraphTargets.AdmissionInput] = []
            var protected = Set<UInt64>()
            for input in inputs {
                guard case .layerGraph(let graph) = input.candidate.allocation,
                      let reservation = reserveGraphLocked(plan: graph.plan,
                        orderingContext: input.reservation.orderingContext, view: rebasedAdmission.view),
                      preparationResourcesMatch(input, refreshed: reservation, graph: graph)
                else { return nil }
                // This reservation comes from the actual post-demotion view;
                // never edit a generation or stamp a newer revision onto the old one.
                rebased.append(.init(historyRehydrateCopiesByEffect: input.historyRehydrateCopiesByEffect,
                    cache: self, candidate: input.candidate, reservation: reservation))
                protected.formUnion([
                    reservation.cachedAllocation?.generation,
                    reservation.reusableAllocation?.generation,
                    reservation.sharedPair?.identity.generation,
                    reservation.historySeedGeneration,
                    reservation.replacedCurrentGeneration,
                    reservation.consumedRetiredGeneration
                ].compactMap { $0 })
            }
            for generation in protected {
                guard let key = rebasedAdmission.generations.uniqueKey(forGeneration: generation),
                      let entry = next[key],
                      entry.allocation.generation == generation,
                      !entry.isResetInvalidated,
                      entry.preparationPins.isEmpty else { return nil }
                next[key]?.preparationPins.insert(identity)
            }
            var access = accessCounter
            for candidate in fresh {
                guard case .layerGraph(let graph) = candidate.allocation else { return nil }
                let (increment, overflow) = access.addingReportingOverflow(1)
                guard !overflow else { return nil }
                access = increment
                next[.pending(identity, graph.plan.key)] = Entry(
                    allocation: candidate.allocation, byteCost: candidate.byteCost,
                    preparationPins: [identity], lastAccess: access)
            }
            guard evictToFit(&next, incomingCost: 0,
                protected: requestedKeys) else { return nil }
            apply((next, access))
            return .init(cache: self, identity: identity, epoch: resetEpoch, inputs: rebased)
        }
    }

    /// The candidate is already materialized. Only disposable cache residency
    /// may change: its actual source seed, cached/reused storage and shared pair
    /// must still be exactly the resources for which the allocator made leases.
    private func preparationResourcesMatch(
        _ input: ScenePreparedPersistentGraphTargets.AdmissionInput,
        refreshed: GraphReservation, graph: SceneLayerGraphTargetAllocation
    ) -> Bool {
        let old = input.reservation
        guard old.resetEpoch == refreshed.resetEpoch,
              old.cachedAllocation?.generation == refreshed.cachedAllocation?.generation,
              old.reusableAllocation?.generation == refreshed.reusableAllocation?.generation,
              old.historySeedGeneration == refreshed.historySeedGeneration,
              old.sharedPair?.key == refreshed.sharedPair?.key,
              old.sharedPair?.identity.generation == refreshed.sharedPair?.identity.generation,
              sharedPairMatches(refreshed.sharedPair, allocation: graph) else { return false }
        if let pair = refreshed.sharedPair {
            guard pair.pair.first === old.sharedPair?.pair.first,
                  pair.pair.second === old.sharedPair?.pair.second,
                  graph.texturesBySlot[graph.plan.fullFramePair.zeroSlot] === pair.pair.first,
                  graph.texturesBySlot[graph.plan.fullFramePair.oneSlot] === pair.pair.second else { return false }
        }
        switch (old.historySeed, refreshed.historySeed) {
        case (nil, nil): break
        case let (before?, after?):
            guard before.generation == after.generation,
                  before.tokensByEffect == after.tokensByEffect,
                  before.tokensBySlot == after.tokensBySlot,
                  before.texturesBySlot.count == after.texturesBySlot.count,
                  before.texturesBySlot.allSatisfy({ slot, texture in
                      after.texturesBySlot[slot] === texture
                  }) else { return false }
        default: return false
        }
        guard let expected = ScenePersistentGraphTargetAllocator.rehydrateCopies(
            seed: refreshed.historySeed, allocation: graph
        ) else { return false }
        return Self.historyCopiesMatch(expected, input.historyRehydrateCopiesByEffect)
    }

    static func historyCopiesMatch(
        _ expected: [EffectKey: [ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy]],
        _ actual: [EffectKey: [ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy]]
    ) -> Bool {
        guard expected.count == actual.count else { return false }
        for (effect, copies) in expected {
            guard let supplied = actual[effect], copies.count == supplied.count else { return false }
            if copies.isEmpty { continue }
            if copies.count == 1 {
                guard sameCopy(copies[0], supplied[0]) else { return false }
                continue
            }
            guard Set(supplied.map(\.sourceToken)).count == supplied.count,
                  copies.allSatisfy({ copy in supplied.contains { sameCopy(copy, $0) } })
            else { return false }
        }
        return true
    }

    private static func sameCopy(
        _ lhs: ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy,
        _ rhs: ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy
    ) -> Bool {
        lhs.sourceToken == rhs.sourceToken && lhs.targetToken == rhs.targetToken
            && lhs.sourceTexture === rhs.sourceTexture && lhs.targetTexture === rhs.targetTexture
    }

    /// Produce the same membership view used for resolver release, without
    /// sorting or making a second set after validating the authored order.
    static func preparedSelection(_ indices: [Int], in valid: Range<Int>) -> Set<Int>? {
        guard !indices.isEmpty else { return [] }
        var selected: Set<Int> = []
        selected.reserveCapacity(indices.count)
        var previous: Int?
        for index in indices {
            guard valid.contains(index), previous.map({ $0 < index }) ?? true else { return nil }
            selected.insert(index)
            previous = index
        }
        return selected
    }

    fileprivate func finalizePreparation(
        _ handle: SceneGraphPreparationHandle,
        selectedInputIndices: [Int]?,
        historyTokensByTarget: [[EffectKey: Set<Token>]],
        discardedHistoryEffectsByTarget: [Set<EffectKey>]?,
        commandBuffer: MTLCommandBuffer?
    ) -> [ScenePreparedPersistentGraphTargets.Commit]? {
        locked {
            guard handle.cache === self, let inputs = handle.inputs else { return nil }
            let selected = selectedInputIndices ?? Array(inputs.indices)
            guard handle.epoch == resetEpoch,
                  let selectedMembership = Self.preparedSelection(selected, in: inputs.indices),
                  historyTokensByTarget.count == selected.count,
                  discardedHistoryEffectsByTarget == nil
                    || discardedHistoryEffectsByTarget?.count == selected.count,
                  let view = preparationWorkingViewLocked(handle, inputs: inputs,
                    selected: selectedMembership)
            else { cancelPreparationLocked(handle); return nil }
            if selected.isEmpty {
                // Legitimate all-local-fallback: no graph/history publication.
                // The same locked view removes pending and normalizes released pins.
                apply((view, accessCounter))
                handle.inputs = nil
                return []
            }
            let requests = selected.enumerated().map { index, inputIndex in
                let input = inputs[inputIndex]
                return ScenePreparedPersistentGraphTargets.CommitRequest(
                    cache: self, candidate: input.candidate, reservation: input.reservation,
                    historyTokensByEffect: historyTokensByTarget[index],
                    discardedHistoryEffects: discardedHistoryEffectsByTarget?[index] ?? [],
                    commandBuffer: commandBuffer)
            }
            guard let staged = stageGraphCommitLocked(requests, values: view,
                forceReservationRefresh: true)
            else { cancelPreparationLocked(handle); return nil }
            // No unlock or publicly visible release/reacquire window. The sole
            // commit core converts real pending storage to current storage.
            apply(staged.residency)
            handle.inputs = nil
            return staged.pins.map(makeCommit)
        }
    }

    private func preparationWorkingViewLocked(
        _ handle: SceneGraphPreparationHandle,
        inputs: [ScenePreparedPersistentGraphTargets.AdmissionInput],
        selected: Set<Int>
    ) -> [ResidentKey: Entry]? {
        var view = residents
        var protected = Set<UInt64>()
        // Every selected input already contributes to protected below.
        // Record a second set only when some inputs may be skipped.
        var selectedDependencies: Set<UInt64>? = selected.count == inputs.count ? nil : []
        for (index, input) in inputs.enumerated() {
            let original = input.reservation
            let dependencies = [
                original.cachedAllocation?.generation, original.reusableAllocation?.generation,
                original.sharedPair?.identity.generation, original.historySeedGeneration,
                original.replacedCurrentGeneration, original.consumedRetiredGeneration
            ].compactMap { $0 }
            protected.formUnion(dependencies)
            if selectedDependencies != nil, selected.contains(index) {
                selectedDependencies?.formUnion(dependencies)
            }
            if original.cachedAllocation == nil && original.reusableAllocation == nil {
                guard case .layerGraph(let graph) = input.candidate.allocation,
                      let entry = view.removeValue(forKey: .pending(handle.identity, graph.plan.key)),
                      entry.allocation.generation == graph.generation,
                      entry.byteCost == input.candidate.byteCost,
                      entry.preparationPins == [handle.identity],
                      !entry.isResetInvalidated else { return nil }
            }
        }
        // Keep tiny cohorts on direct lookup. Larger fixed-location
        // cohorts can index once while this lock and working view are held.
        var keys: [UInt64: ResidentKey]?
        if protected.count > 3, selectedDependencies == nil || selectedDependencies == protected {
            var index: [UInt64: ResidentKey] = [:]
            index.reserveCapacity(protected.count)
            for (key, entry) in view {
                let generation = entry.allocation.generation
                guard protected.contains(generation) else { continue }
                guard index.updateValue(key, forKey: generation) == nil else { return nil }
            }
            keys = index
        }
        for generation in protected {
            var match: ResidentKey?
            if let keys {
                match = keys[generation]
            } else {
                for (key, entry) in view where entry.allocation.generation == generation {
                    guard match == nil else { return nil }
                    match = key
                }
            }
            guard let key = match, var entry = view[key], !entry.isResetInvalidated,
                  entry.preparationPins.remove(handle.identity) != nil else { return nil }
            if selectedDependencies?.contains(generation) ?? true {
                // The selected refresh still sees its original location.
                view[key] = entry
            } else {
                // An omitted seed may have lost its last external pin and
                // can move or disappear. Therefore look up in the live view.
                view.removeValue(forKey: key)
                storeAfterPinRelease(entry, key: key, into: &view)
            }
        }
        // A retained dependency outside this exact complete set is a bug, not
        // permission to silently strip another resident's preparation marker.
        guard !view.values.contains(where: { $0.preparationPins.contains(handle.identity) })
        else { return nil }
        return view
    }

    fileprivate func cancelPreparation(_ handle: SceneGraphPreparationHandle) {
        locked { cancelPreparationLocked(handle) }
    }

    private func cancelPreparationLocked(_ handle: SceneGraphPreparationHandle) {
        guard handle.cache === self, handle.inputs != nil else { return }
        for key in Array(residents.keys) {
            guard var entry = residents[key], entry.preparationPins.remove(handle.identity) != nil
            else { continue }
            residents.removeValue(forKey: key)
            if case .pending(let identity, _) = key, identity == handle.identity {
                // Pending storage has never been encoded and has no public pins.
                continue
            }
            storeAfterPinRelease(entry, key: key, into: &residents)
        }
        handle.inputs = nil
        revision = UUID()
    }
}

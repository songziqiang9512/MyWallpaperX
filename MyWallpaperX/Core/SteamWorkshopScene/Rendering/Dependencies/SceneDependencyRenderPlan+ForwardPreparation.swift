import Foundation

nonisolated extension SceneDependencyRenderPlan {
    nonisolated final class SourcePreparationPlan {
        let preparationLayerIDs: [Int]
        let authoredLayerIDs: [Int]
        let positions: [Int: Int]
        let graphs: Set<Int>
        let bindingsByConsumer: [Int: [Binding]]
        let dependencyOrder: [Int]
        let ownCuts: [Int: Int]
        let fixedSourceLayerIDs: Set<Int>
        let executionRoots: Set<Int>
        let directProviders: [Int: (layerID: Int, needsShadowPrepass: Bool)]
        let baseMaterialProviderLayerIDs: Set<Int>
        let previousCandidatesByConsumerLayerID: [Int: Set<Int>]

        init(authoredLayerIDs: [Int], positions: [Int: Int], graphs: Set<Int>,
             bindingsByConsumer: [Int: [Binding]], dependencyOrder: [Int],
             ownCuts: [Int: Int], fixedSourceLayerIDs: Set<Int>,
             executionRoots: Set<Int>, directProviders: [Int: (layerID: Int, needsShadowPrepass: Bool)],
             previousCandidatesByConsumerLayerID: [Int: Set<Int>]) {
            self.preparationLayerIDs = dependencyOrder.filter { graphs.contains($0) }
            self.authoredLayerIDs = authoredLayerIDs
            self.positions = positions
            self.graphs = graphs
            self.bindingsByConsumer = bindingsByConsumer
            self.dependencyOrder = dependencyOrder
            self.ownCuts = ownCuts
            self.fixedSourceLayerIDs = fixedSourceLayerIDs
            self.executionRoots = executionRoots
            self.directProviders = directProviders
            self.baseMaterialProviderLayerIDs = Set(directProviders.values.lazy
                .filter { !$0.needsShadowPrepass }.map(\.layerID))
            self.previousCandidatesByConsumerLayerID = previousCandidatesByConsumerLayerID
        }

        func preparationSchedule(
            excludingSlotsByConsumerLayerID excluded: [Int: Set<SceneEffectPassSlot>] = [:]
        ) -> PreparationSchedule {
            var providersByConsumer: [Int: Set<Int>] = [:]
            var activePreviousProviders: [Int: Set<Int>] = [:]
            for (consumer, bindings) in bindingsByConsumer {
                let previousCandidates = previousCandidatesByConsumerLayerID[consumer]
                for binding in bindings where !binding.referenceSlots.allSatisfy({
                    excluded[consumer]?.contains($0) == true
                }) {
                    let provider = binding.providerLayerID
                    if previousCandidates?.contains(provider) == true {
                        activePreviousProviders[consumer, default: []].insert(provider)
                    } else {
                        providersByConsumer[consumer, default: []].insert(provider)
                    }
                }
            }
            var bounds: [Int: Int] = [:]
            for layerID in dependencyOrder {
                let ownCut = ownCuts[layerID]!
                if fixedSourceLayerIDs.contains(layerID) {
                    bounds[layerID] = ownCut
                    continue
                }
                var ready = -1
                if graphs.contains(layerID) {
                    for provider in providersByConsumer[layerID] ?? [] {
                        ready = max(ready, bounds[provider]!)
                    }
                    if ready >= 0 && !ready.isMultiple(of: 2) { ready += 1 }
                    if executionRoots.contains(layerID) { ready = min(ready, ownCut) }
                }
                bounds[layerID] = ready
            }
            var cuts: [Int: Int] = [:]
#if DEBUG
            var namedTargetRequests = Set<Int>()
#endif
            func request(_ provider: Int, by requestedCut: Int) {
#if DEBUG
                namedTargetRequests.insert(provider)
#endif
                guard let bound = bounds[provider], let ownCut = ownCuts[provider] else { return }
                var need = requestedCut
                if graphs.contains(provider), !fixedSourceLayerIDs.contains(provider),
                   need >= 0 && !need.isMultiple(of: 2) { need -= 1 }
                guard need >= bound else { return }
                let cut: Int
                if fixedSourceLayerIDs.contains(provider) {
                    cut = ownCut
                } else {
                    let atNeed = max(bound, min(ownCut, need))
                    cut = atNeed < ownCut && bound == -1 ? -1 : atNeed
                }
                cuts[provider] = min(cuts[provider] ?? cut, cut)
            }
            var previousProvidersByConsumerLayerID: [Int: Set<Int>] = [:]
            var previousProviderLayerIDs: Set<Int> = []
            func requestDependencies(for consumer: Int, at cut: Int) {
                for provider in providersByConsumer[consumer] ?? [] { request(provider, by: cut) }
                guard let previous = activePreviousProviders[consumer] else { return }
                previousProvidersByConsumerLayerID[consumer] = previous
                previousProviderLayerIDs.formUnion(previous)
#if DEBUG
                namedTargetRequests.formUnion(previous)
#endif
                // A missing completed read cannot prevent this frame from
                // writing the provider's next output at its authored cut.
                for provider in previous { cuts[provider] = ownCuts[provider]! }
            }
            for layerID in graphs.intersection(executionRoots) {
                cuts[layerID] = ownCuts[layerID]!
            }
            for consumer in executionRoots where !graphs.contains(consumer) {
                guard let position = positions[consumer] else { continue }
                let cut = ownCuts[consumer] ?? position * 2
                requestDependencies(for: consumer, at: cut)
            }
            for (consumer, provider) in directProviders {
                if provider.needsShadowPrepass { request(provider.layerID, by: -1) }
                request(provider.layerID, by: positions[consumer]! * 2)
            }
            for consumer in dependencyOrder.reversed() where graphs.contains(consumer) {
                guard let cut = cuts[consumer] else { continue }
                requestDependencies(for: consumer, at: cut)
            }
            let ordered = dependencyOrder.enumerated().compactMap { rank, layerID in
                cuts[layerID].map { (layerID: layerID, cut: $0, rank: rank) }
            }.sorted { ($0.cut, $0.rank) < ($1.cut, $1.rank) }
            var preparation: [Int] = []
            var prepass: [Int] = []
            var before: [Int: [Int]] = [:]
            var scheduledGraphs = Set<Int>()
            var authoredRawProviders = Set<Int>()
            for (layerID, cut, _) in ordered {
                let isGraph = graphs.contains(layerID)
                if isGraph { preparation.append(layerID) }
                if cut == ownCuts[layerID] {
                    if !isGraph { authoredRawProviders.insert(layerID) }
                    continue
                }
                if isGraph { scheduledGraphs.insert(layerID) }
                if cut == -1 { prepass.append(layerID) }
                else { before[authoredLayerIDs[cut / 2], default: []].append(layerID) }
            }
            let schedule = PreparationSchedule(preparationLayerIDs: preparation,
                prepassProviderLayerIDs: prepass, providersBeforeLayerID: before,
                scheduledGraphProviderLayerIDs: scheduledGraphs,
                authoredRawProviderLayerIDs: authoredRawProviders,
                previousProvidersByConsumerLayerID: previousProvidersByConsumerLayerID,
                previousProviderLayerIDs: previousProviderLayerIDs)
#if DEBUG
            var observed = schedule
            observed.observedNamedTargetRequests = namedTargetRequests
            return observed
#else
            return schedule
#endif
        }
    }

    nonisolated func sourcePreparationPlan(
        authoredLayerIDs: [Int], availableExecutionLayerIDs: Set<Int>,
        visibleRootLayerIDs: Set<Int>, activeStaticModelConsumerLayerIDs: Set<Int>,
        replacedBaseMaterialNamedConsumers: Set<Int> = [],
        sourceAfterLayerIDByLayerID: [Int: Int],
        previousEligibleProviderLayerIDs: Set<Int> = [],
        previousIneligibleConsumerLayerIDs: Set<Int> = []
    ) -> SourcePreparationPlan? {
        let positions = Dictionary(
            authoredLayerIDs.enumerated().lazy.map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first })
        guard positions.count == authoredLayerIDs.count else { return nil }
        let graphs = availableExecutionLayerIDs.intersection(positions.keys)
        let rawProviders = requiredProviderLayerIDs.subtracting(graphs)
            .subtracting(cyclicLayerIDs).intersection(positions.keys)
        let available = graphs.union(rawProviders)
        let modelConsumers = Set(staticModelBindingsByConsumerLayerID.keys)
        let executionRoots = visibleRootLayerIDs.subtracting(modelConsumers)
            .union(visibleRootLayerIDs.intersection(activeStaticModelConsumerLayerIDs)
                .intersection(modelConsumers))
        var bindingsByConsumer: [Int: [Binding]] = [:]
        for (consumer, binding) in bindingsByConsumerLayerID
        where available.contains(binding.providerLayerID)
            && !cyclicLayerIDs.contains(binding.providerLayerID) {
            bindingsByConsumer[consumer, default: []].append(binding)
        }
        for (consumer, aggregate) in multiProviderAggregatesByConsumerLayerID {
            bindingsByConsumer[consumer, default: []].append(contentsOf: aggregate.bindings.filter {
                available.contains($0.providerLayerID) && !cyclicLayerIDs.contains($0.providerLayerID)
            })
        }
        var directProviders: [Int: (layerID: Int, needsShadowPrepass: Bool)] = [:]
        for consumer in activeStaticModelConsumerLayerIDs.intersection(visibleRootLayerIDs) {
            if let binding = staticModelBindingsByConsumerLayerID[consumer],
               positions[consumer] != nil, available.contains(binding.providerLayerID) {
                directProviders[consumer] = (binding.providerLayerID, true)
            }
        }
        for (consumer, source) in baseMaterialNamedSources
        where executionRoots.contains(consumer) && positions[consumer] != nil
            && !replacedBaseMaterialNamedConsumers.contains(consumer)
            && available.contains(source.providerLayerID) {
            directProviders[consumer] = (source.providerLayerID, false)
        }
        var needed = graphs.intersection(executionRoots)
        for consumer in executionRoots where !graphs.contains(consumer) {
            needed.formUnion((bindingsByConsumer[consumer] ?? []).map(\.providerLayerID))
        }
        needed.formUnion(directProviders.values.map(\.layerID))
        var pending = Array(needed)
        while let consumer = pending.popLast() {
            guard graphs.contains(consumer) else { continue }
            for binding in bindingsByConsumer[consumer] ?? [] {
                if needed.insert(binding.providerLayerID).inserted { pending.append(binding.providerLayerID) }
            }
        }
        bindingsByConsumer = bindingsByConsumer.mapValues { bindings in
            bindings.filter { needed.contains($0.providerLayerID) }
        }
        var remaining: [Int: Int] = [:]
        var consumersByProvider: [Int: Set<Int>] = [:]
        for consumer in needed.intersection(graphs) {
            for binding in bindingsByConsumer[consumer] ?? []
            where consumersByProvider[binding.providerLayerID, default: []].insert(consumer).inserted {
                remaining[consumer, default: 0] += 1
            }
        }
        // Ready providers can unlock an earlier authored consumer. A FIFO
        // would change the order of independent captures at the same cut.
        var ready = AuthoredReadyLayers()
        for layerID in needed where remaining[layerID] == nil {
            ready.insert(positions[layerID]!)
        }
        var order: [Int] = []
        while let position = ready.popFirst() {
            let layerID = authoredLayerIDs[position]
            order.append(layerID)
            for consumer in consumersByProvider[layerID] ?? [] {
                remaining[consumer, default: 0] -= 1
                if remaining[consumer] == 0 { ready.insert(positions[consumer]!) }
            }
        }
        guard order.count == needed.count else { return nil }
        var ownCuts: [Int: Int] = [:]
        for layerID in Set(order).union(executionRoots.intersection(positions.keys)) {
            if let trigger = sourceAfterLayerIDByLayerID[layerID] {
                guard let position = positions[trigger] else { return nil }
                ownCuts[layerID] = position * 2 + 1
            } else { ownCuts[layerID] = positions[layerID]! * 2 }
        }
        let previousProviders = previousEligibleProviderLayerIDs.intersection(graphs).subtracting(executionRoots)
        var previousCandidatesByConsumerLayerID: [Int: Set<Int>] = [:]
        if !previousProviders.isEmpty {
            for (consumer, bindings) in bindingsByConsumer
            where graphs.contains(consumer) && !previousIneligibleConsumerLayerIDs.contains(consumer) {
                guard let consumerCut = ownCuts[consumer] else { continue }
                for binding in bindings {
                    let provider = binding.providerLayerID
                    guard previousProviders.contains(provider),
                          sourceAfterLayerIDByLayerID[provider] != nil,
                          let providerCut = ownCuts[provider], consumerCut < providerCut else { continue }
                    previousCandidatesByConsumerLayerID[consumer, default: []].insert(provider)
                }
            }
        }
        return SourcePreparationPlan(authoredLayerIDs: authoredLayerIDs,
            positions: positions, graphs: graphs, bindingsByConsumer: bindingsByConsumer,
            dependencyOrder: order, ownCuts: ownCuts,
            fixedSourceLayerIDs: Set(sourceAfterLayerIDByLayerID.keys),
            executionRoots: executionRoots, directProviders: directProviders,
            previousCandidatesByConsumerLayerID: previousCandidatesByConsumerLayerID)
    }
    /// Min-heap of authored indices scoped to one schedule reconstruction.
    nonisolated private struct AuthoredReadyLayers {
        private var ranks: [Int] = []

        mutating func insert(_ rank: Int) {
            ranks.append(rank)
            var child = ranks.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard ranks[parent] > rank else { break }
                ranks.swapAt(parent, child)
                child = parent
            }
        }

        mutating func popFirst() -> Int? {
            guard let last = ranks.popLast() else { return nil }
            guard !ranks.isEmpty else { return last }
            let first = ranks[0]
            ranks[0] = last
            var parent = 0
            while parent < ranks.count / 2 {
                var child = parent * 2 + 1
                if child + 1 < ranks.count && ranks[child + 1] < ranks[child] { child += 1 }
                guard ranks[child] < last else { break }
                ranks.swapAt(parent, child)
                parent = child
            }
            return first
        }
    }

}

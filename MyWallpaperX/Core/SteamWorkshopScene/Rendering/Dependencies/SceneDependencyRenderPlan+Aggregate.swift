import Foundation

nonisolated extension SceneDependencyRenderPlan {
    nonisolated func blocksStaticLayerSourcePassthrough(for layerID: Int) -> Bool {
        staticLayerSourcePassthroughBlockedLayerIDs.contains(layerID)
    }

    /// A forward graph runs before any authored compositor layer. It may use
    /// its own layer source, static assets, frame inputs and primary named
    /// inputs from upstreams that the same dependency plan schedules
    /// first. The main target and secondary targets retain authored-order
    /// dependencies and are rejected here.
    nonisolated static func providerGraphIsAuthoredOrderIndependent(
        _ layer: SceneRenderDescriptor.Layer
    ) -> Bool {
        let references = SceneDependencyGraphAnalysis.references(in: [layer])
        guard let activeDependencies = activeDependencyProviderLayerIDs(
            layer: layer,
            references: references
        ) else { return false }
        if activeDependencies.isEmpty {
            guard references.isEmpty else { return false }
        } else {
            guard references.allSatisfy({
                $0.consumerLayerID == layer.id
                    && activeDependencies.contains($0.providerLayerID)
                    && $0.variant == .primary
            }) else { return false }
        }
        func allows(_ path: String) -> Bool {
            guard path.caseInsensitiveCompare("_rt_FullFrameBuffer") != .orderedSame else { return false }
            guard let named = SceneNamedTextureReference.parse(path) else { return true }
            return activeDependencies.contains(named.providerLayerID) && named.variant == .primary
        }
        for effect in layer.effects where effect.visible != false {
            for pass in effect.passes {
                guard pass.texturePaths.allSatisfy(allows) else { return false }
                for case let path? in pass.textureSlots where !allows(path) { return false }
            }
        }
        return true
    }
    /// Reconstructs the descriptor's authored effect/pass/slot order for the
    /// references that survived visibility and optional-input admission. The
    /// slot identity itself carries no authored ordinal, so effect IDs cannot
    /// safely stand in for this ordering when they are arbitrary strings.
    nonisolated static func authoredReferenceOrder(
        for layer: SceneRenderDescriptor.Layer,
        references: [Reference]
    ) -> [Reference]? {
        guard !references.isEmpty else { return [] }
        var remaining = Dictionary(grouping: references, by: \.slot)
        var ordered: [Reference] = []
        ordered.reserveCapacity(references.count)
        // The first matching author position owns the complete bucket,
        // preserving the input order of multiple providers at that slot.
        for effect in layer.effects {
            for pass in effect.passes {
                for slotIndex in pass.textureSlots.indices {
                    let slot = SceneEffectPassSlot(
                        effectID: effect.id, passIndex: pass.passIndex, slotIndex: slotIndex
                    )
                    guard let matches = remaining.removeValue(forKey: slot) else { continue }
                    ordered.append(contentsOf: matches)
                    if remaining.isEmpty { return ordered }
                }
            }
        }
        return nil
    }

    /// Prepares a publication carrier; the selected Program owns actual reads.
    nonisolated static func potentialProgramInputBinding(
        for reference: Reference,
        layer: SceneRenderDescriptor.Layer,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        order: [Int: Int],
        visibleLayerIDs: Set<Int>
    ) -> Binding? {
        guard reference.consumerLayerID == layer.id,
              reference.providerLayerID != layer.id,
              reference.variant == .primary,
              let provider = layersByID[reference.providerLayerID],
              provider.authoredDependencies.isEmpty,
              let providerOrder = order[provider.id],
              let consumerOrder = order[layer.id],
              providerOrder != consumerOrder else { return nil }
        let hasEffects = provider.effects.contains { $0.visible != false }
        let kind: Binding.Kind
        if provider.puppetMeshPath != nil {
            guard provider.contentKind == "image", hasNoUtilityLayer(provider) else { return nil }
            kind = .geometryLayer
        } else if isImageOrTextCompositeProvider(provider) {
            kind = .imageLayerBlend
        } else if isVisibleGraphOutputProvider(provider, visibleLayerIDs: visibleLayerIDs) {
            kind = .visibleImageGraphOutput
        } else if provider.contentKind == "solid", hasNoUtilityLayer(provider),
                  provider.dependencyLayerIDs.isEmpty,
                  provider.visible == false || hasEffects {
            kind = .solidLayer
        } else if let utility = provider.utilityLayer, provider.contentKind == utility.kind.rawValue,
                  utility.kind == .composition || (utility.kind == .fullscreen
                    && provider.parentID == nil && visibleLayerIDs.contains(provider.id) && hasEffects) {
            kind = .resolvedMaterial
        } else {
            return nil
        }
        guard kind == .imageLayerBlend || kind == .visibleImageGraphOutput
                || provider.childLayerIDs.isEmpty else { return nil }
        let forward = providerOrder > consumerOrder
        if forward {
            let independentRawSource = provider.effects.isEmpty
                && provider.dependencyLayerIDs.isEmpty
                && provider.utilityLayer?.copyBackground != true
            let graphCandidate = hasEffects && provider.utilityLayer == nil
            let compositionGraphCandidate = hasEffects && provider.parentID == nil
                && provider.utilityLayer?.kind == .composition
                && provider.utilityLayer?.framebufferSource == nil
                && (provider.utilityLayer?.copyBackground == true || !visibleLayerIDs.contains(provider.id))
            guard independentRawSource || graphCandidate || compositionGraphCandidate
            else { return nil }
        }
        return Binding(consumerLayerID: layer.id, providerLayerID: provider.id,
                       slot: reference.slot, blendMode: 0, kind: kind,
                       requiresForwardCapture: forward,
                       requiresResolvedMaterialProgram: true)
    }

    /// Checks one nested provider's complete active dependency owner. A
    /// dependency-free provider is a terminal source; a one-provider legacy
    /// binding or a previously admitted aggregate must exactly cover every
    /// active provider ID. Unknown IDs, self edges and cyclic nodes remain
    /// rejected before any target reservation or graph execution is created.
    nonisolated static func providerDependenciesAreAdmitted(
        providerID: Int,
        activeDependencies: Set<Int>,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        cyclicLayerIDs: Set<Int>,
        legacyBindings: [Int: Binding],
        admittedAggregates: [Int: MultiProviderAggregate]
    ) -> Bool {
        guard !cyclicLayerIDs.contains(providerID),
              activeDependencies.allSatisfy({ dependencyID in
                  dependencyID != providerID
                      && layersByID[dependencyID] != nil
                      && !cyclicLayerIDs.contains(dependencyID)
              }) else { return false }
        guard !activeDependencies.isEmpty else { return true }
        if let aggregate = admittedAggregates[providerID] {
            return aggregate.providerLayerIDs == activeDependencies
        }
        guard let binding = legacyBindings[providerID] else { return false }
        return binding.providerLayerID != providerID
            && activeDependencies == [binding.providerLayerID]
    }

    nonisolated static func resolvedMaterialReference(
        in visibleEffects: [SceneRenderDescriptor.EffectDescriptor],
        references: [Reference]
    ) -> Reference? {
        guard let reference = references.first,
              reference.slot.slotIndex == 1,
              references.allSatisfy({ candidate in
                  candidate.consumerLayerID == reference.consumerLayerID
                      && candidate.providerLayerID == reference.providerLayerID
                      && candidate.variant == reference.variant
                      && candidate.slot.slotIndex == 1
              }) else { return nil }

        for candidate in references {
            let effects = visibleEffects.filter { $0.id == candidate.slot.effectID }
            guard effects.count == 1, let effect = effects.first else { return nil }
            let passes = effect.passes.filter {
                $0.passIndex == candidate.slot.passIndex
            }
            guard passes.count == 1, let pass = passes.first else { return nil }
            let userTextureAllowsNamedFallback =
                SceneNamedTextureDependencyReferenceAnalysis
                    .userTextureAllowsNamedFallback(
                        slotIndex: candidate.slot.slotIndex,
                        pass: pass
                    )
            // Authored constants and combos select shader semantics only;
            // the admitted MaterialProgram owns them. The dependency binding
            // keeps proving the structural carrier: exact slot path, single
            // provider/variant, and no user-texture override on the slot.
            guard pass.textureSlots.indices.contains(candidate.slot.slotIndex),
                  let path = pass.textureSlots[candidate.slot.slotIndex],
                  SceneNamedTextureReference.parse(path) == .init(
                      providerLayerID: candidate.providerLayerID,
                      variant: candidate.variant
                  ),
                  userTextureAllowsNamedFallback else {
                return nil
            }
        }
        return reference
    }

    /// Bounded structural carrier for one hidden static solid publication.
    /// Effect path, combo values and authored constants belong to shader and
    /// MaterialProgram admission; they never select this dependency owner.
    nonisolated static func singleSlot3SolidLayerReference(
        layer: SceneRenderDescriptor.Layer,
        visibleEffects: [SceneRenderDescriptor.EffectDescriptor],
        references: [Reference]
    ) -> Reference? {
        guard supportsStructuralUtilityConsumer(layer),
              visibleEffects.count == 1,
              let effect = visibleEffects.first,
              effect.passes.count == 1,
              let pass = effect.passes.first,
              pass.passIndex == 0,
              pass.textureSlots.count == 4,
              pass.textureSlots[0...2].allSatisfy({ $0 == nil }),
              let path = pass.textureSlots[3],
              pass.texturePaths == [path],
              (!pass.userTextureInputs.indices.contains(3)
                  || pass.userTextureInputs[3] == nil),
              references.count == 1,
              let reference = references.first,
              reference.slot.effectID == effect.id,
              reference.slot.passIndex == 0,
              reference.slot.slotIndex == 3,
              layer.dependencyLayerIDs == [reference.providerLayerID] else {
            return nil
        }
        return reference
    }


    /// Shape probe for the deferred multi-provider composition atom. This
    /// carries no provider ownership or execution behavior.
    nonisolated static func isMultiProviderUtilityCandidate(
        layer: SceneRenderDescriptor.Layer,
        references: [Reference]
    ) -> Bool {
        guard layer.utilityLayer?.kind == .composition,
              layer.contentKind == "composition",
              layer.childLayerIDs.isEmpty else { return false }
        let activeReferences = references.filter { reference in
            guard let effect = layer.effects.first(where: {
                $0.id == reference.slot.effectID
            }) else { return false }
            return effect.visible != false
        }
        let providerIDs = Set(activeReferences.compactMap { reference in
            reference.providerLayerID == layer.id
                ? nil : reference.providerLayerID
        })
        return activeReferences.count >= 2 && providerIDs.count > 1
    }

    nonisolated static func isMultiProviderAggregateCandidate(
        layer: SceneRenderDescriptor.Layer,
        references: [Reference]
    ) -> Bool {
        guard layer.authoredDependencies.isEmpty,
              hasNoUtilityLayer(layer) || supportsStructuralUtilityConsumer(layer)
        else { return false }
        return references.filter { reference in
            reference.providerLayerID != layer.id
                && layer.effects.first(where: { $0.id == reference.slot.effectID })?
                    .visible != false
        }.count >= 2
    }

}

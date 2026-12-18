import Foundation

/// Loss-preserving named-texture references shared by dependency planning and
/// owner admission. A layer participating on either side of one of these
/// references already belongs to the graph target/publication lifecycle.
nonisolated enum SceneNamedTextureDependencyReferenceAnalysis {
    nonisolated struct Reference: Hashable {
        let consumerLayerID: Int
        let providerLayerID: Int
        let slot: SceneEffectPassSlot
        let variant: SceneNamedTextureReference.Variant
    }

    private nonisolated enum Scope {
        case activeDirect, allDirect, potential, all
    }

    nonisolated static func references(
        in layers: [SceneRenderDescriptor.Layer],
        includingInactiveEffects: Bool = false
    ) -> [Reference] {
        references(in: layers, scope: includingInactiveEffects ? .allDirect : .activeDirect)
    }

    /// Optional texture fallbacks and initially inactive direct references use
    /// one candidate path. Only prepared consumers may grant capture authority.
    nonisolated static func potentialNamedReferences(
        in layers: [SceneRenderDescriptor.Layer]
    ) -> [Reference] {
        references(in: layers, scope: .potential)
    }

    /// Cold dependency compilation needs both classifications. Walk each
    /// authored slot once; the two output cohorts still preserve their order.
    nonisolated static func preparationReferences<Result>(
        in layers: [SceneRenderDescriptor.Layer],
        project: (Reference) -> Result
    ) -> (direct: [Result], potential: [Result]) {
        var direct: [Result] = []
        var potential: [Result] = []
        visit(in: layers, scope: .all) { consumer, effect, pass, slot, reference, isPotential in
            let entry = project(Reference(consumerLayerID: consumer, providerLayerID: reference.providerLayerID,
                slot: .init(effectID: effect, passIndex: pass, slotIndex: slot), variant: reference.variant))
            if isPotential { potential.append(entry) }
            else { direct.append(entry) }
        }
        return (direct, potential)
    }

    private nonisolated static func references(
        in layers: [SceneRenderDescriptor.Layer],
        scope: Scope
    ) -> [Reference] {
        var result: [Reference] = []
        visit(in: layers, scope: scope) { consumer, effect, pass, slot, reference, _ in
            result.append(.init(consumerLayerID: consumer, providerLayerID: reference.providerLayerID,
                slot: .init(effectID: effect, passIndex: pass, slotIndex: slot), variant: reference.variant))
        }
        return result
    }

    nonisolated static func participatingLayerIDs(
        in layers: [SceneRenderDescriptor.Layer],
        includingPotential: Bool = false
    ) -> Set<Int> {
        var result = Set<Int>()
        visit(in: layers, scope: includingPotential ? .all : .activeDirect) { consumer, _, _, _, reference, _ in
            result.insert(consumer)
            result.insert(reference.providerLayerID)
        }
        return result
    }

    nonisolated static func providerLayerIDs(in layers: [SceneRenderDescriptor.Layer]) -> Set<Int> {
        var result = Set<Int>()
        visit(in: layers, scope: .all) { _, _, _, _, reference, _ in result.insert(reference.providerLayerID) }
        return result
    }

    private nonisolated static func visit(
        in layers: [SceneRenderDescriptor.Layer],
        scope: Scope,
        _ accept: (Int, String, Int, Int, SceneNamedTextureReference, Bool) -> Void
    ) {
        for layer in layers {
            for effect in layer.effects {
                let inactive = effect.visible == false
                if scope == .activeDirect && inactive { continue }
                for pass in effect.passes {
                    for (slot, path) in pass.textureSlots.enumerated() {
                        guard let path else { continue }
                        let isPotential: Bool
                        if pass.userTextureInputs.indices.contains(slot), pass.userTextureInputs[slot] != nil {
                            guard scope == .all || scope == .potential,
                                  userTextureAllowsNamedFallback(slotIndex: slot, pass: pass) else { continue }
                            isPotential = true
                        } else {
                            if scope == .potential && !inactive { continue }
                            isPotential = inactive
                        }
                        guard let reference = SceneNamedTextureReference.parse(path) else { continue }
                        accept(layer.id, effect.id, pass.passIndex, slot, reference, isPotential)
                    }
                }
            }
        }
    }

    /// An exact typed optional producer may publish `absent`, which authorizes
    /// the shared frame selector to continue to a lower authored named target.
    /// Path and unknown user-texture kinds retain terminal-shadowing behavior.
    nonisolated static func userTextureAllowsNamedFallback(
        slotIndex: Int,
        pass: SceneRenderDescriptor.EffectDescriptor.PassDescriptor
    ) -> Bool {
        guard pass.userTextureInputs.indices.contains(slotIndex),
              let input = pass.userTextureInputs[slotIndex] else { return true }
        return (input.kind == .system || input.kind == .property) && !input.value.isEmpty
    }
}

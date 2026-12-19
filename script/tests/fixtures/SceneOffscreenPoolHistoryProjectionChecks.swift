import Foundation
import Metal

extension Harness {
    static func historyCompatibilityRoutes(_ device: MTLDevice) -> [String: Bool] {
        typealias Layer = SceneLayerGraphTargetPlan
        typealias Token = SceneGraphExecutionState.PhysicalToken
        let fixture = historySwapFixture(
            effectIndex: 106, extent: .init(kind: .absolute, first: 16, second: 16)
        )
        let builtin = pairPlan([fixture])
        let original = targetPlans([fixture], width: 64, height: 64)[0]
        func graphPlan(width: Int) -> Layer {
            guard case let .success(plan) = Layer.make(
                plans: targetPlans([fixture], width: width, height: width),
                pairPlan: builtin, byteBudget: 100_000, makeInputsDigests: []
            ) else { fatalError("history plan") }
            return plan
        }
        let plan = graphPlan(width: 64), pairResize = graphPlan(width: 32)
        let effect = original.output.effect!
        let historicalSlots = plan.slots.filter { $0.historyEffect == effect }
        let tokens = historicalSlots.map { Token(rawValue: "history-\($0.id)") }
        let map = Dictionary(uniqueKeysWithValues: zip(tokens, historicalSlots.map(\.id)))
        guard let texture = device.makeTexture(descriptor: .texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false
        )) else { return ["compatibilityFixtureTexture": false] }
        func residency(_ slots: [Token:Int], _ effects: [Graph.EffectKey:Set<Token>]) -> SceneGraphHistoryResidency {
            .init(plan: plan, generation: 1, bindings: slots.mapValues {
                .init(texture: texture, byteCost: 4, slot: $0)
            }, tokensByEffect: effects)
        }
        var alias = map
        alias[tokens[0]] = map[tokens[1]]
        var borrowedPair = map
        borrowedPair[tokens[0]] = plan.fullFramePair.zeroSlot
        var impossible = map
        impossible[tokens[0]] = Int.max
        let keySet = [effect: Set(tokens)]
        let mismatch = Graph.EffectKey(layerID: effect.layerID, effectIndex: effect.effectIndex,
            descriptorID: "unrelated")
        let complete = residency(map, keySet)
        let subset = complete.retaining(tokens: [tokens[0]])
        let rebuilt = complete.retaining(tokens: Set(tokens))
        let expectedSlots = Dictionary(uniqueKeysWithValues: map.map { ($0.value, $0.key) })
        let empty = complete.retaining(tokens: [])
        return [
            "sameSlotsDespitePairResize": complete.isCompatible(with: pairResize),
            "projectionKeepsTextureAndSlot": subset?.seed.texturesBySlot[historicalSlots[0].id] === texture
                && subset?.seed.tokensBySlot[historicalSlots[0].id] == tokens[0]
                && subset?.seed.tokensByEffect[effect] == [tokens[0]]
                && subset?.textureCount == 1 && subset?.byteCost == 4,
            "fullProjectionKeepsAllSlotBindings": rebuilt?.seed.tokensBySlot == expectedSlots
                && rebuilt?.byteCost == 4 * tokens.count,
            "emptyProjectionReleasesAllOwnership": empty?.textureCount == 0 && empty?.byteCost == 0
                && empty?.seed.tokensByEffect.isEmpty == true,
            "projectionRejectsUnownedToken": complete.retaining(tokens: [.init(rawValue: "unowned")]) == nil,
            "duplicateSlotRejected": !residency(alias,keySet).isCompatible(with: pairResize),
            "borrowedPairRejected": !residency(borrowedPair,keySet).isCompatible(with: pairResize),
            "slotPastTableRejected": !residency(impossible,keySet).isCompatible(with: pairResize),
            "missingTokenRejected": !residency(map,[effect:Set(tokens.dropLast())]).isCompatible(with: pairResize),
            "extraEffectRejected": !residency(map,[effect:Set(tokens),mismatch:[]]).isCompatible(with: pairResize),
        ]
    }
}

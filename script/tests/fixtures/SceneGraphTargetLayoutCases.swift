
extension Harness {
    static func layerLayoutChecks() -> [String: Bool] {
        typealias Layout = SceneLayerGraphTargetPlan
        var previous = Graph.TextureIdentity.layerSource(layerID: layerID)
        var pairs: [Pair.EffectStep] = []
        var plans: [Plan] = []
        var requested: [Graph.TextureIdentity] = []
        for stage in 0...5 {
            let effect = Graph.EffectKey(layerID: layerID, effectIndex: stage, descriptorID: "layout-\(stage)")
            let output = identity(.effectOutput, effect: effect)
            let name = stage == 1 ? "different-target" : (stage == 5 ? "e\u{301}" : "é")
            let authored = identity(.framebuffer, effect: effect, name: name)
            let member: Pair.Member = stage.isMultiple(of: 2) ? .zero : .one
            pairs.append(.init(effect: effect, inputIdentity: previous, outputIdentity: output,
                               inputMember: member, outputMember: member.opposite,
                               composeTransitionCount: 0, fullFrameOutputWriteCount: 1, nodes: []))
            plans.append(Plan.testingPlan(
                layerID: layerID, input: previous, output: output,
                inputRole: stage == 0 ? .layerSource : .priorEffectOutput,
                inputExtent: .init(width: 100, height: 50),
                logicalTargets: [.init(
                    identity: authored, extent: .init(width: 32, height: 16),
                    format: stage == 2 ? .r8 : .rgba8888, addressMode: .clampToEdge,
                    isUnique: stage == 3,
                    lifetime: .init(firstWriteNodeIndex: 4, lastWriteNodeIndex: 4,
                                    firstReadNodeIndex: stage == 4 ? 3 : 5,
                                    lastReadNodeIndex: stage == 4 ? 3 : 5,
                                    requiresHistorySeed: stage == 4),
                    initialClear: nil
                )]))
            requested.append(authored)
            previous = output
        }
        let pair = Pair(layerID: layerID, baseCaptureIdentity: input, baseCaptureMember: .zero,
                        transitionCount: plans.count, effects: pairs, terminalMember: .zero,
                        terminalOutputIdentity: previous)
        guard case let .success(owned) = Layout.make(
            plans: plans, pairPlan: pair, byteBudget: .max, makeInputsDigests: []
        ), case let .success(shared) = Layout.make(
            plans: plans, pairPlan: pair, byteBudget: .max, pairStorage: .shared, makeInputsDigests: []
        ) else { return ["targetPlanBuilt": false] }
        let slots = zip(owned.stages, requested).map { $0.0.slotByIdentity[$0.1] }
        let seeded = plans[4]
        let other = identity(.framebuffer, effect: seeded.output.effect, name: "other")
        let copy = Plan.testingPlan(
            layerID: layerID, input: seeded.input, output: seeded.output, inputExtent: seeded.inputExtent,
            logicalTargets: seeded.logicalTargets,
            commands: [.init(nodeIndex: 99, kind: .copy, source: requested[4], target: other)]
        )
        let unseeded = plans[0]
        let badSwap = Plan.testingPlan(
            layerID: layerID, input: unseeded.input, output: unseeded.output, inputExtent: unseeded.inputExtent,
            logicalTargets: unseeded.logicalTargets,
            commands: [.init(nodeIndex: 128, kind: .swap, source: requested[0], target: other)]
        )
        return [
            "ordinaryReuseAcrossGaps": slots[0] == 2 && slots[5] == slots[0] && owned.slots.count == 7,
            "differentDescriptorNeverReuses": slots[1] == 3 && slots[2] == 4,
            "privateHistoryAndUnique": slots[3] == 5 && slots[4] == 6
                && owned.historyEffects == [seeded.output.effect!] && owned.historyByteCost == 32 * 16 * 4,
            "sharedOnlyRemovesPairCost": shared.residentByteCost == owned.residentByteCost - 100 * 50 * 4 * 2
                && shared.slots == owned.slots && shared.stages == owned.stages,
            "copyOnlyKeepsSeed": State.historyClosure(in: copy) == [requested[4]],
            "badSwapWithoutSeedsRejects": State.historyClosure(in: badSwap) == nil,
        ]
    }
}

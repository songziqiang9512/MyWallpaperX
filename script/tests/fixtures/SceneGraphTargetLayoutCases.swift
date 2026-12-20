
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


// The production layout, revision simulation and capacity are compiled here.
// Physical history rehydrate leases live in the separate real Metal fixture.
struct SceneGraphHistoryResidency {
    let plan: SceneLayerGraphTargetPlan
    let byteCost: Int
    func isCompatible(with candidate: SceneLayerGraphTargetPlan) -> Bool { candidate == plan }
}

extension Harness {
    static func preflightRetirementChecks() -> [String: Bool] {
        typealias Preflight = SceneOffscreenTextureFramePreflight
        typealias Layout = SceneLayerGraphTargetPlan
        let effect = Graph.EffectKey(layerID: layerID, effectIndex: 0, descriptorID: "preflight")
        let output = identity(.effectOutput, effect: effect)
        let pair = Pair(layerID: layerID, baseCaptureIdentity: input, baseCaptureMember: .zero,
            transitionCount: 1, effects: [
                .init(effect: effect, inputIdentity: input, outputIdentity: output,
                      inputMember: .zero, outputMember: .zero, composeTransitionCount: 0,
                      fullFrameOutputWriteCount: 1, nodes: [])
            ], terminalMember: .zero, terminalOutputIdentity: output)
        func make(_ size: Int) -> Layout? {
            let plan = Plan.testingPlan(layerID: layerID, input: input, output: output,
                inputExtent: .init(width: size, height: size), logicalTargets: [])
            return try? Layout.make(plans: [plan], pairPlan: pair, byteBudget: .max,
                                    makeInputsDigests: []).get()
        }
        guard let exact = make(32), let alternate = make(16), exact.key == alternate.key,
              exact != alternate else { return ["fixturePlansValid": false] }
        func row(_ id: Int, _ access: UInt64, plan: Layout, pins: Int = 0,
                 historyPins: Int = 0, reset: Bool = false,
                 location: Preflight.Location = .retired) -> Preflight.Resident {
            .init(id: id, location: location, graphPlan: plan, history: nil,
                  demotedHistory: nil, byteCost: plan.residentByteCost,
                  submissionPinCount: pins, historyPinCount: historyPins,
                  permitsOrderedReuse: false, isResetInvalidated: reset,
                  lastAccess: access, existedBeforeFrame: true, requiredByFrame: false)
        }
        let cheap = row(10, 1, plan: alternate)
        let older = row(3, 9, plan: exact)
        let newer = row(9, 10, plan: exact)
        let equal = row(8, 9, plan: exact)
        let blocked = row(20, 0, plan: exact, pins: .max, location: .currentGraph(exact.key))
        return [
            "matchingRetiredBeforeCheaperNonmatching":
                Preflight.oldestRetired(in: [cheap, newer], for: exact)?.id == newer.id,
            "equalRecencyUsesOriginalIDOrder":
                Preflight.oldestRetired(in: [equal, older, newer], for: exact)?.id == older.id,
            "sameRankRetainsFirstRow":
                firstEqualRankRetired(cheap, exact: exact),
            "pinnedAndResetTargetsStayResident":
                Preflight.oldestRetired(in: [row(0, 0, plan: exact, pins: 1),
                    row(1, 0, plan: exact, historyPins: 1), row(2, 0, plan: exact, reset: true), cheap],
                    for: exact)?.id == cheap.id,
            "overflowSafePinCount":
                Preflight.evaluate(plans: [exact], residents: [blocked],
                    byteBudget: exact.residentByteCost * 2) == .temporarilyBlocked,
            "ambiguousCurrentWinsOverCapacity":
                Preflight.evaluate(plans: [exact], residents: [blocked, row(60, 1, plan: exact,
                    location: .currentGraph(exact.key))], byteBudget: exact.residentByteCost * 3)
                    == .rejected(reasonCode: "frame-target-current-ambiguous"),
            "residentExtremaKeepOverflowAndInvalidPrecedence":
                Preflight.evaluate(plans: [exact], residents: [row(-8, 1, plan: exact),
                    row(.max, 2, plan: alternate), row(-4, 0, plan: exact)],
                    byteBudget: exact.residentByteCost * 4)
                    == .rejected(reasonCode: "frame-target-identity-overflow")
                && Preflight.evaluate(plans: [exact], residents: [row(-8, 1, plan: exact),
                    row(-4, .max, plan: alternate), row(-6, 0, plan: exact)],
                    byteBudget: exact.residentByteCost * 4)
                    == .rejected(reasonCode: "frame-target-identity-overflow")
                && Preflight.evaluate(plans: [exact], residents: [row(.max, .max, plan: exact),
                    row(-6, 0, plan: exact, historyPins: -1)],
                    byteBudget: exact.residentByteCost * 4)
                    == .rejected(reasonCode: "frame-target-plan-invalid"),
            "firstPairCanConsumeFinalRepresentableIdentity":
                Preflight.evaluate(plans: [exact], residents: [row(.max - 1, .max - 1, plan: exact)],
                    byteBudget: exact.residentByteCost * 4) == .ready,
            "temporaryBlockerIsNotAQuotaFailure":
                Preflight.evaluate(plans: [exact], residents: [row(55, 1, plan: exact, pins: 2)],
                    byteBudget: exact.residentByteCost) == .temporarilyBlocked
                && Preflight.evaluate(plans: [exact], residents: [row(55, 1, plan: exact, pins: 2)],
                    byteBudget: exact.residentByteCost - 1)
                    == .rejected(reasonCode: "frame-target-plan-invalid"),
        ]
    }
}

extension Harness {
    private static func firstEqualRankRetired(_ first: SceneOffscreenTextureFramePreflight.Resident,
                                             exact: SceneLayerGraphTargetPlan) -> Bool {
        var second = first
        second.byteCost += 1
        return SceneOffscreenTextureFramePreflight.oldestRetired(in: [first, second], for: exact)?.byteCost
            == first.byteCost
            && SceneOffscreenTextureFramePreflight.oldestRetired(in: [second, first], for: exact)?.byteCost
                == second.byteCost
    }
}

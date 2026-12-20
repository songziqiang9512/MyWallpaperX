

import Foundation
import Metal

extension Harness {
    static func workingGridPressure(_ device: MTLDevice) -> Bool {
        let shared = SIMD2<Int>(16, 18)
        guard SceneOffscreenResolutionPolicy.reducedWorkingSets([]).isEmpty,
              SceneOffscreenResolutionPolicy.reducedWorkingSets([(5, shared, true)]).isEmpty,
              SceneOffscreenResolutionPolicy.reducedWorkingSets(
                [(5, shared, true), (7, shared, false), (9, shared, false)]
              ).isEmpty else { return false }
        let pool = SceneOffscreenTexturePool(device: device, pixelFormat: .bgra8Unorm, residentByteBudget: 5_200)
        // Keep the pool alive across requests so a fallback cannot stick after pressure falls.
        for (preferred, expected) in [([16, 22, 16], [16, 8, 16]), ([25, 22, 25], [8, 8, 8]),
                                      ([16, 18, 16], [16, 18, 16])] {
            let candidates = preferred.enumerated().map { ($0.offset, SIMD2<Int>(repeating: $0.element), $0.offset == 0) }
            let reduced = SceneOffscreenResolutionPolicy.reducedWorkingSets(candidates)
            let more = candidates + [(3, SIMD2<Int>(repeating: 12), false)]
            guard reduced == [Set([0, 2])],
                  SceneOffscreenResolutionPolicy.reducedWorkingSets(more) == [Set([0, 1, 2]), Set([0, 2])],
                  SceneOffscreenResolutionPolicy.reducedWorkingSets(candidates.map { ($0.0, $0.1, false) })
                    == [preferred[0] > preferred[1] ? Set([0, 2]) : Set([1])]
            else { return false }
            var admitted: [Int] = []
            for keep in [Set(preferred.indices)] + reduced + [Set<Int>()] {
                let plans = preferred.indices.compactMap { index in
                    let fixture = directFixture(effectIndex: 70 + index, layerID: 500 + index)
                    let edge = keep.contains(index) ? preferred[index] : 8
                    return pool.framePlanForPersistentGraphTargets(admittedGraphs: admittedGraphs([fixture]),
                        pairPlan: pairPlan([fixture]), requestedWidth: edge, requestedHeight: edge,
                        usesSharedFullFrameWorkingPair: true)
                }
                guard plans.count == preferred.count else { return false }
                if pool.preflightPersistentGraphTargets(plans) == .ready,
                   let ready = pool.preparePreflightedPersistentGraphTargets(framePlans: plans) {
                    admitted = ready.compactMap { $0.leases.last?.table.outputTexture.width }
                    break
                }
            }
            if admitted != expected { return false }
        }
        return true
    }

    static func retainedOutputPixelChecks(_ device: MTLDevice) -> [String: Any] {
        let fixtures = (0..<3).map { directFixture(effectIndex: 950 + $0, layerID: 901 + $0) }
        let colors = [MTLClearColorMake(1, 0, 0, 1), MTLClearColorMake(0, 1, 0, 1),
                      MTLClearColorMake(0, 0, 1, 1)]
        var outcomes: [String: Any] = [:]
        for ownsUpstream in [false, true] {
            let pool = SceneOffscreenTexturePool(device: device, pixelFormat: .bgra8Unorm,
                residentByteBudget: 1_048_576)
            guard let queue = device.makeCommandQueue(), let buffer = queue.makeCommandBuffer() else {
                fatalError("retained output buffer unavailable")
            }
            let plans = fixtures.enumerated().compactMap { index, fixture in
                pool.framePlanForPersistentGraphTargets(admittedGraphs: admittedGraphs([fixture]),
                    pairPlan: pairPlan([fixture]), requestedWidth: 8, requestedHeight: 8,
                    usesSharedFullFrameWorkingPair: !(ownsUpstream && index == 0),
                    orderingContext: .init(commandBuffer: buffer))
            }
            guard plans.count == 3, pool.preflightPersistentGraphTargets(plans) == .ready,
                  let prepared = pool.preparePersistentGraphTargets(framePlans: plans),
                  let commits = pool.commitAndPinPersistentGraphTargets(prepared,
                    historyTokensByTarget: [[:], [:], [:]], commandBuffer: buffer) else {
                fatalError("retained output allocation unavailable")
            }
            let targets = prepared.compactMap { $0.leases.last?.table.outputTexture }
            guard targets.count == 3 else { fatalError("retained output target unavailable") }
            for index in targets.indices {
                guard clear(targets[index], color: colors[index], device: device,
                            commandBuffer: buffer) else { fatalError("retained output clear failed") }
            }
            // The readback is encoded after all three writes on this same CB.
            let bytes = pixel(targets[0], device: device, commandBuffer: buffer)
            let outcome: [String: Any] = [
                "upstreamBGRA": bytes ?? [], "completed": buffer.status == .completed,
                "upstreamOwned": plans[0].graphPlan.pairStorage == .owned,
                "successorsShared": plans.dropFirst().allSatisfy { $0.graphPlan.pairStorage == .shared },
                "successorTargetsAlias": targets[1] === targets[2],
                "upstreamAliasesSuccessor": targets[0] === targets[1],
            ]
            outcomes[ownsUpstream ? "owned" : "shared"] = outcome
            commits.forEach { $0.releaseAll() }
        }
        return ["retainedOutputPixels": outcomes]
    }

    static func staticPlanMemoChecks(_ device: MTLDevice) -> [String: Any] {
        let fixture = fixture(effectIndex: 935, precise: true)
        let graphs = admittedGraphs([fixture])
        let pair = pairPlan([fixture])
        let token = SceneResolvedMaterialExecutionCapabilityCatalog.Token()
        let pool = SceneOffscreenTexturePool(device: device, residentByteBudget: 1_048_576)
        func plan(_ targetPool: SceneOffscreenTexturePool, width: Int = 8,
                  shared: Bool = true, targets: Set<Graph.TextureIdentity> = [],
                  framebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase? = nil,
                  capabilityToken: SceneResolvedMaterialExecutionCapabilityCatalog.Token? = nil)
            -> SceneLayerGraphTargetPlan {
            guard case let .success(frame) = targetPool.framePlanResultForPersistentGraphTargets(
                admittedGraphs: graphs,
                materialFunctionTargetsByEffect: [pair.effects[0].effect: targets],
                pairPlan: pair, requestedWidth: width, requestedHeight: 8,
                scaledFramebufferBase: framebufferBase,
                usesSharedFullFrameWorkingPair: shared,
                plansMemoIdentity: .init(capabilityToken: capabilityToken ?? token, layerID: pair.layerID)
            ) else { fatalError("expected memo fixture plan") }
            return frame.graphPlan
        }
        let first = plan(pool), again = plan(pool)
        let resized = plan(pool, width: 16)
        let owned = plan(pool, shared: false)
        let functions = plan(pool, targets: Set(fixture.framebufferIdentities))
        let changedCapability = plan(pool, capabilityToken: .init())
        let extent = SceneGraphRenderTargetPlan.ScaledFramebufferBase(width: 6, height: 4)
        let scaled = plan(pool, framebufferBase: extent)
        let changedBase = plan(pool, framebufferBase: .init(width: 5, height: 3))
        let rebuilt = plan(pool, framebufferBase: extent)
        let repeated = plan(pool, framebufferBase: extent)
        func copyExtents(_ a: Graph.TargetExtent, _ b: Graph.TargetExtent,
                         base: SceneGraphRenderTargetPlan.ScaledFramebufferBase? = nil)
            -> [SceneGraphRenderTargetPlan.PixelExtent] {
            let copy = copyExtentFixture(layerID: 936, firstExtent: a, secondExtent: b)
            guard case let .success(value) = pool.persistentTargetPlansResult(
                admittedGraphs: admittedGraphs([copy]), pairPlan: pairPlan([copy]),
                requestedWidth: 8, requestedHeight: 8, scaledFramebufferBase: base ?? extent
            ), value.plans.first?.commands.map(\.kind) == [.copy] else { return [] }
            return value.plans.flatMap(\.logicalTargets).map(\.extent)
        }
        let inherited = Graph.TargetExtent(width: nil, height: nil, fit: nil, scale: nil)
        let unit = Graph.TargetExtent(width: nil, height: nil, fit: nil, scale: 1)
        let half = Graph.TargetExtent(width: nil, height: nil, fit: nil, scale: 2)
        let absolute = Graph.TargetExtent(width: 8, height: 8, fit: nil, scale: nil)
        let pairExtent = SceneGraphRenderTargetPlan.PixelExtent(width: 8, height: 8)
        let localImage = SceneGraphRenderTargetPlan.PixelExtent(width: 6, height: 4)
        let project = SceneGraphRenderTargetPlan.ScaledFramebufferBase(
            width: 3840, height: 2160, maximumTargetDimension: 2048
        )
        let wideProject = SceneGraphRenderTargetPlan.ScaledFramebufferBase(
            width: 5160, height: 2160, maximumTargetDimension: 2048
        )
        let pressurePool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 3_000
        )
        let pressureBase = SceneGraphRenderTargetPlan.ScaledFramebufferBase(
            width: 32, height: 32, maximumTargetDimension: 64
        )
        func pressurePlan(_ layerID: Int, base: SceneGraphRenderTargetPlan.ScaledFramebufferBase?)
            -> ScenePersistentGraphTargetFramePlan {
            let fixture = copyExtentFixture(layerID: layerID, firstExtent: half, secondExtent: half)
            guard case let .success(plan) = pressurePool.framePlanResultForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([fixture]), pairPlan: pairPlan([fixture]),
                requestedWidth: 8, requestedHeight: 8, scaledFramebufferBase: base,
                usesSharedFullFrameWorkingPair: true,
                plansMemoIdentity: .init(capabilityToken: token, layerID: layerID)
            ) else { fatalError("expected individual project plan to fit") }
            return plan
        }
        let required = [937, 938].map { pressurePlan($0, base: nil) }
        let preferred = [937, 938].map { pressurePlan($0, base: pressureBase) }
        let requiredAgain = pressurePlan(937, base: nil)
        let preferredAgain = pressurePlan(937, base: pressureBase)
        let projectFallbackFits = pressurePool.preflightPersistentGraphTargets(preferred)
            == .rejected(reasonCode: "frame-target-byte-budget-exceeded")
            && pressurePool.preparePersistentGraphTargets(framePlans: required) != nil
        let bothProjectSizesKeepMemo = requiredAgain.graphPlan.stages[0].preparedExecution
            === required[0].graphPlan.stages[0].preparedExecution
            && preferredAgain.graphPlan.stages[0].preparedExecution
            === preferred[0].graphPlan.stages[0].preparedExecution
        guard let firstExecution = first.stages[0].preparedExecution,
              let againExecution = again.stages[0].preparedExecution,
              let resizedExecution = resized.stages[0].preparedExecution,
              let ownedExecution = owned.stages[0].preparedExecution,
              let functionExecution = functions.stages[0].preparedExecution,
              let scaledExecution = scaled.stages[0].preparedExecution,
              let changedBaseExecution = changedBase.stages[0].preparedExecution,
              let rebuiltExecution = rebuilt.stages[0].preparedExecution,
              let changedExecution = changedCapability.stages[0].preparedExecution else {
            fatalError("expected captured static execution")
        }
        let noResidency = pool.residentByteCost == 0
        pool.reset()
        let afterReset = plan(pool)
        let tight = SceneOffscreenTexturePool(device: device, residentByteBudget: 0)
        let rejectedBudget: Bool
        switch tight.framePlanResultForPersistentGraphTargets(
            admittedGraphs: graphs, pairPlan: pair, requestedWidth: 8, requestedHeight: 8,
            usesSharedFullFrameWorkingPair: false,
            plansMemoIdentity: .init(capabilityToken: token, layerID: pair.layerID)
        ) {
        case .failure: rejectedBudget = true
        case .success: rejectedBudget = false
        }
        return ["staticPlanMemo": [
            "working-grid-priority-and-recovery": workingGridPressure(device),
            "same-input-reuses-static-execution": firstExecution === againExecution,
            "resize-prepares-new-execution": firstExecution !== resizedExecution
                && resizedExecution.plan.inputExtent.width == 16,
            "pair-storage-prepares-corresponding-plan": firstExecution !== ownedExecution
                && first.pairStorage == .shared && owned.pairStorage == .owned,
            "function-targets-are-keyed": firstExecution !== functionExecution
                && functionExecution.materialFunctionTargets == Set(fixture.framebufferIdentities),
            "capability-is-keyed": firstExecution !== changedExecution
                && first.capabilityID != changedCapability.capabilityID,
            "framebuffer-base-replaces-memo-for-the-same-pair": scaledExecution !== rebuiltExecution
                && rebuiltExecution === repeated.stages[0].preparedExecution
                && scaledExecution.plan.inputExtent == changedBaseExecution.plan.inputExtent
                && rebuiltExecution.plan.logicalTargets.map(\.extent) == [localImage]
                && changedBaseExecution.plan.logicalTargets.map(\.extent) == [.init(width: 5, height: 3)],
            "equivalent-inherited-copy-extents": copyExtents(inherited, unit) == [localImage, localImage],
            "mixed-copy-preserves-compatible-pair-grid": copyExtents(inherited, absolute) == [pairExtent, pairExtent],
            "project-scale-before-cap": copyExtents(half, half, base: project)
                == Array(repeating: .init(width: 1920, height: 1080), count: 2)
                && copyExtents(half, half, base: wideProject)
                == Array(repeating: .init(width: 2048, height: 857), count: 2),
            "project-unscaled-copy-keeps-pair-grid": copyExtents(inherited, unit, base: project)
                == [pairExtent, pairExtent]
                && copyExtents(absolute, absolute, base: project) == [pairExtent, pairExtent],
            "preferred-project-budget-falls-back-without-replanning": projectFallbackFits && bothProjectSizesKeepMemo,
            "reset-drops-static-memo": firstExecution !== afterReset.stages[0].preparedExecution,
            "memo-holds-no-residency": noResidency && pool.residentByteCost == 0,
            "other-budget-remains-effective": rejectedBudget,
        ]]
    }

    static func sourceMaterialResidencyChecks(_ device: MTLDevice) -> [String: Any] {
        let queue = device.makeCommandQueue()!
        let firstFrame = queue.makeCommandBuffer()!
        let nextFrame = queue.makeCommandBuffer()!
        let pool = SceneOffscreenTexturePool(device: device, residentByteBudget: 4 * 4 * 4 * 4)
        let first = pool.reserveSourceMaterial(layerID: 1, width: 4, height: 4,
            commandBuffer: firstFrame)!
        let second = pool.reserveSourceMaterial(layerID: 2, width: 4, height: 4,
            commandBuffer: firstFrame)!
        let reuse = pool.reserveSourceMaterial(layerID: 1, width: 4, height: 4,
            commandBuffer: firstFrame)!
        let next = pool.reserveSourceMaterial(layerID: 1, width: 4, height: 4,
            commandBuffer: nextFrame)!
        let isolated = first.texture !== second.texture && first.texture !== next.texture
            && first.texture === reuse.texture
        pool.reset()
        let retained = pool.residentByteCost == 3 * 4 * 4 * 4
        first.pin.release(); second.pin.release(); reuse.pin.release(); next.pin.release()
        let released = pool.residentByteCost == 0
        let tight = SceneOffscreenTexturePool(device: device, residentByteBudget: 4 * 4 * 4)
        let kept = tight.reserveSourceMaterial(layerID: 1, width: 4, height: 4,
            commandBuffer: firstFrame)!
        let failed = tight.reserveSourceMaterial(layerID: 2, width: 4, height: 4,
            commandBuffer: firstFrame)
        let noEviction = failed == nil && tight.residentByteCost == 4 * 4 * 4
        tight.reset(); kept.pin.release()
        let terminalPool = SceneOffscreenTexturePool(device: device, residentByteBudget: 4 * 4 * 4)
        let terminal = terminalPool.reserveCompositionTargets(dimensions: [(4, 4)], commandBuffer: firstFrame)![0]
        let optional = terminalPool.reserveSourceMaterial(layerID: 7, width: 4, height: 4, commandBuffer: firstFrame)
        let exported = terminalPool.compositionTarget(width: 4, height: 4, commandBuffer: firstFrame)!
        let displayProtected = optional == nil && exported.texture === terminal.texture
        terminalPool.reset(); exported.pin?.release(); terminal.pin.release()
        return ["sourceMaterialLayerAndSubmissionIsolation": isolated,
                "sourceMaterialCannotEvictTerminalCapacity": displayProtected,
                "sourceMaterialPinsSurviveReset": retained,
                "sourceMaterialCancellationReleases": released,
                "sourceMaterialBudgetFailureKeepsPinnedSource": noEviction]
    }

    static func sharedFramebufferChecks(
        _ device: MTLDevice
    ) -> [String: Any] {
        let sharedFBOFixtures: [Fixture] = (0..<6).map { offset in
            fixture(
                effectIndex: 600 + offset,
                layerID: 100 + offset,
                precise: true
            )
        }
        let sharedFBOPool = SceneOffscreenTexturePool(
            device: device,
            maxDimension: 2_048,
            residentByteBudget: 128 * 1_024 * 1_024
        )
        guard let sharedFBOCommandBuffer = device.makeCommandQueue()?
            .makeCommandBuffer() else {
            fatalError("shared FBO command buffer unavailable")
        }
        let sharedFBOOrdering = SceneGraphCommandQueueOrderingContext(
            commandBuffer: sharedFBOCommandBuffer
        )
        let sharedFBOPlans = sharedFBOFixtures.compactMap { fixture in
            sharedFBOPool.framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([fixture]),
                pairPlan: pairPlan([fixture]),
                requestedWidth: 2_048,
                requestedHeight: 2_048,
                usesSharedFullFrameWorkingPair: true,
                orderingContext: sharedFBOOrdering
            )
        }
        guard sharedFBOPlans.count == sharedFBOFixtures.count,
              sharedFBOPlans.allSatisfy({ $0.graphPlan.pairStorage == .shared }),
              let sharedFBOPrepared = sharedFBOPool.preparePersistentGraphTargets(
                  framePlans: sharedFBOPlans
              ) else {
            fatalError("shared FBO batch preparation failed")
        }
        let sharedFBOHistory: [[
            ScenePreparedPersistentGraphTargets.EffectKey:
                Set<ScenePreparedPersistentGraphTargets.Token>
        ]] = Array(repeating: [:], count: sharedFBOPrepared.count)
        guard let sharedFBOCommits = sharedFBOPool
            .commitAndPinPersistentGraphTargets(
                sharedFBOPrepared,
                historyTokensByTarget: sharedFBOHistory,
                commandBuffer: sharedFBOCommandBuffer
            ), sharedFBOCommits.count == sharedFBOPrepared.count else {
            fatalError("shared FBO batch commit failed")
        }
        let sharedFBOPairObjects = sharedFBOPrepared.map { prepared in
            Set(prepared.leases.flatMap { lease in
                [
                    ObjectIdentifier(lease.table.fullFramePair.first),
                    ObjectIdentifier(lease.table.fullFramePair.second),
                ]
            })
        }
        let sharedFBOFramePairShared = sharedFBOPairObjects.dropFirst().allSatisfy {
            $0 == sharedFBOPairObjects.first
        } && sharedFBOPairObjects.first?.count == 2
        let sharedFBOFramebuffers = sharedFBOPrepared.compactMap { prepared in
            prepared.leases.first.flatMap { lease in
                lease.table.plan.logicalTargets.first.flatMap {
                    lease.table.texture(for: $0.identity)
                }
            }
        }
        let sharedFBOFramebuffersDistinct = Set(
            sharedFBOFramebuffers.map(ObjectIdentifier.init)
        ).count == sharedFBOFramebuffers.count
            && sharedFBOFramebuffers.count == sharedFBOPrepared.count
        let sharedFBOStateOwnsOnlyFBO = sharedFBOPrepared.allSatisfy { prepared in
            prepared.leases.allSatisfy { lease in
                lease.framebufferAllocation.resources.count == 1
                    && lease.generation != lease.fullFramePairGeneration
            }
        }
        let sharedFBOBudgetExact = sharedFBOPool.residentByteCost
            == 128 * 1_024 * 1_024
        sharedFBOCommandBuffer.commit()
        sharedFBOCommandBuffer.waitUntilCompleted()
        let sharedPairKey = SceneOffscreenTextureAllocationCache.Key
            .sharedGraphPair(width: 2_048, height: 2_048)
        func currentSharedFBOPair() -> SceneOffscreenTexturePool.SharedGraphPair? {
            guard case let .sharedGraphPair(pair, _) = sharedFBOPool
                .allocationCache.allocation(for: sharedPairKey) else { return nil }
            return pair
        }
        let sharedFBOPairBeforeRelease = currentSharedFBOPair()?.first
        sharedFBOCommits[0].releaseAll()
        let sharedFBOPairAfterOneRelease = currentSharedFBOPair()?.first
        let sharedFBOPairRetainedAfterOneRelease =
            sharedFBOPairBeforeRelease === sharedFBOPairAfterOneRelease
        sharedFBOCommits.dropFirst().forEach { $0.releaseAll() }
        let sharedFBOPairAfterAllRelease = currentSharedFBOPair()?.first
        let sharedFBOPairRetainedAfterAllRelease =
            sharedFBOPairAfterOneRelease === sharedFBOPairAfterAllRelease

        let overBudgetSharedFBOPool = SceneOffscreenTexturePool(
            device: device,
            maxDimension: 2_048,
            // 2-texture shared pair (33,554,432) + 1 FBO (16,777,216) fits
            // but 2+ FBOs exceed 50 MiB.
            residentByteBudget: 50 * 1_024 * 1_024
        )
        guard let overBudgetCommandBuffer = device.makeCommandQueue()?
            .makeCommandBuffer() else {
            fatalError("over-budget shared FBO command buffer unavailable")
        }
        let overBudgetPlans = sharedFBOFixtures.compactMap { fixture in
            overBudgetSharedFBOPool.framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([fixture]),
                pairPlan: pairPlan([fixture]),
                requestedWidth: 2_048,
                requestedHeight: 2_048,
                usesSharedFullFrameWorkingPair: true,
                orderingContext: .init(commandBuffer: overBudgetCommandBuffer)
            )
        }
        let overBudgetSharedFBORejected = overBudgetPlans.count == sharedFBOFixtures.count
            && overBudgetSharedFBOPool.preparePersistentGraphTargets(
                framePlans: overBudgetPlans
            ) == nil
            && overBudgetSharedFBOPool.residentAllocationCount == 1
            && overBudgetSharedFBOPool.residentTextureCount == 2

        let sharedPairOrderingPool = SceneOffscreenTexturePool(
            device: device,
            maxDimension: 64,
            residentByteBudget: 2_000
        )
        guard let sharedPairQueue = device.makeCommandQueue(),
              let differentSharedPairQueue = device.makeCommandQueue(),
              let firstSharedPairBuffer = sharedPairQueue.makeCommandBuffer(),
              let firstSharedPairPlan = sharedPairOrderingPool
                  .framePlanForPersistentGraphTargets(
                      admittedGraphs: admittedGraphs([sharedFBOFixtures[0]]),
                      pairPlan: pairPlan([sharedFBOFixtures[0]]),
                      requestedWidth: 8,
                      requestedHeight: 8,
                      usesSharedFullFrameWorkingPair: true,
                      orderingContext: .init(commandBuffer: firstSharedPairBuffer)
                  ), let firstSharedPairPrepared = sharedPairOrderingPool
                  .preparePersistentGraphTargets(framePlan: firstSharedPairPlan),
              let firstSharedPairCommit = firstSharedPairPrepared.commitAndPin(
                  historyTokensByEffect: [:],
                  commandBuffer: firstSharedPairBuffer
              ), let unsafeSharedPairBuffer = sharedPairQueue.makeCommandBuffer(),
              let unsafeSharedPairPlan = sharedPairOrderingPool
                  .framePlanForPersistentGraphTargets(
                      admittedGraphs: admittedGraphs([sharedFBOFixtures[1]]),
                      pairPlan: pairPlan([sharedFBOFixtures[1]]),
                      requestedWidth: 8,
                      requestedHeight: 8,
                      usesSharedFullFrameWorkingPair: true,
                      orderingContext: .init(commandBuffer: unsafeSharedPairBuffer)
                  ) else {
            fatalError("shared pair ordering fixture unavailable")
        }
        let unsafeUnsubmittedSharedPairRejected = sharedPairOrderingPool
            .preflightPersistentGraphTargets([unsafeSharedPairPlan])
                == .rejected(
                    reasonCode: "frame-target-shared-pair-ordering-rejected"
                )
            && sharedPairOrderingPool.preparePersistentGraphTargets(
                framePlan: unsafeSharedPairPlan
            ) == nil
        firstSharedPairBuffer.commit()
        firstSharedPairBuffer.waitUntilCompleted()
        guard let differentQueueSharedPairBuffer = differentSharedPairQueue
            .makeCommandBuffer(), let differentQueueSharedPairPlan =
            sharedPairOrderingPool.framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([sharedFBOFixtures[1]]),
                pairPlan: pairPlan([sharedFBOFixtures[1]]),
                requestedWidth: 8,
                requestedHeight: 8,
                usesSharedFullFrameWorkingPair: true,
                orderingContext: .init(
                    commandBuffer: differentQueueSharedPairBuffer
                )
            ) else {
            fatalError("different-queue shared pair fixture unavailable")
        }
        let differentQueueSharedPairRejected = sharedPairOrderingPool
            .preflightPersistentGraphTargets([differentQueueSharedPairPlan])
                == .rejected(
                    reasonCode: "frame-target-shared-pair-ordering-rejected"
                )
            && sharedPairOrderingPool.preparePersistentGraphTargets(
                framePlan: differentQueueSharedPairPlan
            ) == nil
        guard let orderedSharedPairBuffer = sharedPairQueue.makeCommandBuffer(),
              let orderedSharedPairPlan = sharedPairOrderingPool
                  .framePlanForPersistentGraphTargets(
                      admittedGraphs: admittedGraphs([sharedFBOFixtures[1]]),
                      pairPlan: pairPlan([sharedFBOFixtures[1]]),
                      requestedWidth: 8,
                      requestedHeight: 8,
                      usesSharedFullFrameWorkingPair: true,
                      orderingContext: .init(commandBuffer: orderedSharedPairBuffer)
                  ), sharedPairOrderingPool.preflightPersistentGraphTargets([
                      orderedSharedPairPlan
                  ]) == .ready,
              let orderedSharedPairPrepared = sharedPairOrderingPool
                  .preparePersistentGraphTargets(framePlan: orderedSharedPairPlan),
              let orderedSharedPairCommit = orderedSharedPairPrepared.commitAndPin(
                  historyTokensByEffect: [:],
                  commandBuffer: orderedSharedPairBuffer
              ) else {
            fatalError("same-queue shared pair reuse failed")
        }
        orderedSharedPairBuffer.commit()
        orderedSharedPairBuffer.waitUntilCompleted()
        let orderedSharedPairKey = SceneOffscreenTextureAllocationCache.Key
            .sharedGraphPair(width: 8, height: 8)
        let sharedPairBeforeIdempotentRelease: MTLTexture? = {
            guard case let .sharedGraphPair(pair, _) = sharedPairOrderingPool
                .allocationCache.allocation(for: orderedSharedPairKey) else { return nil }
            return pair.first
        }()
        firstSharedPairCommit.releaseAll()
        firstSharedPairCommit.releaseAll()
        orderedSharedPairCommit.releaseAll()
        orderedSharedPairCommit.releaseAll()
        let sharedPairAfterIdempotentRelease: MTLTexture? = {
            guard case let .sharedGraphPair(pair, _) = sharedPairOrderingPool
                .allocationCache.allocation(for: orderedSharedPairKey) else { return nil }
            return pair.first
        }()
        let sharedPairOrderedReuseAndReleaseStable =
            sharedPairBeforeIdempotentRelease === sharedPairAfterIdempotentRelease

        let checks: [String: Any] = [
            "sharedFBOFramePairShared": sharedFBOFramePairShared,
            "sharedFBOFramebuffersDistinct": sharedFBOFramebuffersDistinct,
            "sharedFBOStateOwnsOnlyFBO": sharedFBOStateOwnsOnlyFBO,
            "sharedFBOBudgetExact": sharedFBOBudgetExact,
            "sharedFBOPairRetainedAfterOneRelease":
                sharedFBOPairRetainedAfterOneRelease,
            "sharedFBOPairRetainedAfterAllRelease":
                sharedFBOPairRetainedAfterAllRelease,
            "overBudgetSharedFBORejected": overBudgetSharedFBORejected,
            "unsafeUnsubmittedSharedPairRejected":
                unsafeUnsubmittedSharedPairRejected,
            "differentQueueSharedPairRejected": differentQueueSharedPairRejected,
            "sharedPairOrderedReuseAndReleaseStable":
                sharedPairOrderedReuseAndReleaseStable,
        ]
        return checks
    }

    static func singleChannelChecks(
        _ device: MTLDevice
    ) -> [String: Any] {
        let r8Fixture = fixture(effectIndex: 49, framebufferFormat: "r8")
        let r8TargetPlans = targetPlans([r8Fixture], width: 8, height: 8)
        let r8PairPlan = pairPlan([r8Fixture])
        guard case .success(let r8GraphPlan) = SceneLayerGraphTargetPlan.make(
            plans: r8TargetPlans,
            pairPlan: r8PairPlan,
            byteBudget: 520
        ) else { fatalError("r8 graph plan rejected") }
        let r8BudgetRejectsBeforeAllocation: Bool
        switch SceneLayerGraphTargetPlan.make(
            plans: r8TargetPlans,
            pairPlan: r8PairPlan,
            byteBudget: 519
        ) {
        case .failure(.byteBudgetExceeded):
            r8BudgetRejectsBeforeAllocation = true
        default:
            r8BudgetRejectsBeforeAllocation = false
        }
        let r8Cache = SceneOffscreenTextureAllocationCache(byteBudget: 520)
        var r8AllocatedFormats: [MTLPixelFormat] = []
        let r8Allocator = ScenePersistentGraphTargetAllocator(
            device: device,
            cache: r8Cache
        ) { descriptor, _ in
            r8AllocatedFormats.append(descriptor.pixelFormat)
            return device.makeTexture(descriptor: descriptor)
        }
        guard let r8Prepared = r8Allocator.prepare(plan: r8GraphPlan),
              let r8Lease = r8Prepared.leases.first else {
            fatalError("r8 persistent allocation failed")
        }
        let r8PersistentAllocationTyped = r8GraphPlan.residentByteCost == 520
            && r8GraphPlan.historyByteCost == 0
            && r8AllocatedFormats.filter({ $0 == .bgra8Unorm }).count == 2
            && r8AllocatedFormats.filter({ $0 == .r8Unorm }).count == 2
            && r8Fixture.framebufferIdentities.allSatisfy {
                r8Lease.texture(for: $0)?.pixelFormat == .r8Unorm
            }
            && r8Lease.table.residentByteCost == 520

        let r8HistoryFixture = historySwapFixture(
            effectIndex: 106,
            framebufferFormat: "r8",
            extent: .init(kind: .absolute, first: 8, second: 8)
        )
        let r8HistoryPairPlan = pairPlan([r8HistoryFixture])
        let r8HistoryGraphs = admittedGraphs([r8HistoryFixture])
        let r8HistoryTargetPlans = targetPlans(
            [r8HistoryFixture], width: 8, height: 8
        )
        guard case .success(let r8HistoryPlan) = SceneLayerGraphTargetPlan.make(
            plans: r8HistoryTargetPlans,
            pairPlan: r8HistoryPairPlan,
            byteBudget: 768
        ) else { fatalError("r8 history plan rejected") }
        let r8HistoryPool = SceneOffscreenTexturePool(
            device: device,
            maxDimension: 64,
            residentByteBudget: 768
        )
        guard let r8HistoryPrepared1 = r8HistoryPool
            .preparePersistentGraphTargets(
                admittedGraphs: r8HistoryGraphs,
                pairPlan: r8HistoryPairPlan,
                requestedWidth: 8,
                requestedHeight: 8
            ), let r8HistoryLease1 = r8HistoryPrepared1.leases.first,
              let r8HistoryEffect = r8HistoryLease1.table.plan.output.effect,
              let r8HistoryCommit1 = r8HistoryPrepared1.commitAndPin(
                historyTokensByEffect: [
                    r8HistoryEffect: Set(r8HistoryLease1.framebufferAllocation
                        .resources.values.map(\.token))
                ]
              ) else { fatalError("r8 history first allocation failed") }
        let r8HistoryCurrentCostExact = r8HistoryPlan.residentByteCost == 640
            && r8HistoryPlan.historyByteCost == 128
            && r8HistoryPool.residentByteCost == 640
        r8HistoryCommit1.submissionPin.release()
        guard let r8HistoryPrepared2 = r8HistoryPool
            .preparePersistentGraphTargets(
                admittedGraphs: r8HistoryGraphs,
                pairPlan: r8HistoryPairPlan,
                requestedWidth: 8,
                requestedHeight: 8
            ), let r8HistoryCopies = r8HistoryPrepared2
                .historyRehydrateCopiesByEffect[r8HistoryEffect],
              r8HistoryCopies.count == 2,
              let r8HistoryCommit2 = r8HistoryPrepared2.commitAndPin(
                historyTokensByEffect: [
                    r8HistoryEffect: Set(r8HistoryCopies.map(\.targetToken))
                ]
              ) else { fatalError("r8 history rehydrate failed") }
        let r8HistoryRetiredCostExact = r8HistoryPool.residentByteCost == 768
            && r8HistoryCopies.allSatisfy {
                $0.sourceTexture.pixelFormat == .r8Unorm
                    && $0.targetTexture.pixelFormat == .r8Unorm
            }
        r8HistoryCommit1.historyPinsByEffect[r8HistoryEffect]?.release()
        let r8HistoryReleaseRestoresCurrentCost =
            r8HistoryPool.residentByteCost == 640
        r8HistoryCommit2.releaseAll()
        r8HistoryPool.reset()
        let r8HistoryFinalReleaseClearsResidency =
            r8HistoryPool.residentByteCost == 0

        let checks: [String: Any] = [
            "r8PersistentAllocationTyped": r8PersistentAllocationTyped,
            "r8BudgetRejectsBeforeAllocation": r8BudgetRejectsBeforeAllocation,
            "r8HistoryCurrentCostExact": r8HistoryCurrentCostExact,
            "r8HistoryRetiredCostExact": r8HistoryRetiredCostExact,
            "r8HistoryReleaseRestoresCurrentCost":
                r8HistoryReleaseRestoresCurrentCost,
            "r8HistoryFinalReleaseClearsResidency":
                r8HistoryFinalReleaseClearsResidency,
        ]
        return checks
    }

    static func batchCommitChecks(
        _ device: MTLDevice,
        directBudgetPool: SceneOffscreenTexturePool
    ) -> [String: Any] {
        let stalePool = SceneOffscreenTexturePool(
            device: device,
            maxDimension: 64,
            residentByteBudget: 2_000
        )
        let staleA = directFixture(effectIndex: 110)
        let staleB = directFixture(effectIndex: 111)
        let stalePairPlan = pairPlan([staleA])
        guard let stalePrepared = stalePool.preparePersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleA]),
            pairPlan: stalePairPlan,
            requestedWidth: 8,
            requestedHeight: 8
        ) else { fatalError("stale prepared fixture failed") }
        stalePool.reset()
        let stalePreparedRejected = stalePrepared.commitAndPin(
            historyTokensByEffect: [:]
        ) == nil && stalePrepared.commitAndPin(historyTokensByEffect: [:]) == nil
            && stalePool.residentAllocationCount == 0
            && stalePool.residentByteCost == 0

        let batchPool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 8_192
        )
        let batchBuffer = device.makeCommandQueue()!.makeCommandBuffer()!
        let batchContext = SceneGraphCommandQueueOrderingContext(
            commandBuffer: batchBuffer
        )
        guard let batchPlanA = batchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleA]),
            pairPlan: pairPlan([staleA]),
            requestedWidth: 8,
            requestedHeight: 8,
            orderingContext: batchContext
        ), let batchPlanB = batchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleB]),
            pairPlan: pairPlan([staleB]),
            requestedWidth: 8,
            requestedHeight: 8,
            orderingContext: batchContext
        ), let batchPrepared = batchPool.preparePersistentGraphTargets(
            framePlans: [batchPlanA, batchPlanB]
        ) else { fatalError("whole-frame batch prepare failed") }
        let batchPrepareHasNoVisibleMutation =
            batchPool.residentAllocationCount == 0
                && batchPool.allocationCache.accessCounter == 0
        let batchRevisionBeforeCommit = batchPool.allocationCache.revision
        guard let batchCommits = batchPool.commitAndPinPersistentGraphTargets(
            batchPrepared,
            historyTokensByTarget: [[:], [:]],
            commandBuffer: batchBuffer
        ) else { fatalError("whole-frame batch commit failed") }
        let batchCommitPublishesAtomically = batchCommits.count == 2
            && batchPool.residentAllocationCount == 2
            && batchPool.allocationCache.accessCounter == 2
            && batchPool.allocationCache.revision != batchRevisionBeforeCommit
        batchCommits.forEach { $0.releaseAll() }

        let protectedSharedPairPool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 960
        )
        let protectedPairAKey = SceneOffscreenTextureAllocationCache.Key
            .sharedGraphPair(width: 7, height: 8)
        let protectedPairBKey = SceneOffscreenTextureAllocationCache.Key
            .sharedGraphPair(width: 8, height: 8)
        let unrelatedPairKey = SceneOffscreenTextureAllocationCache.Key
            .sharedGraphPair(width: 6, height: 8)
        guard let protectedPairA = protectedSharedPairPool.sharedPairCandidate(
            width: 7, height: 8
        ), let unrelatedPair = protectedSharedPairPool.sharedPairCandidate(
            width: 6, height: 8
        ), protectedSharedPairPool.allocationCache.commit([protectedPairA]),
              protectedSharedPairPool.allocationCache.commit([unrelatedPair]) else {
            fatalError("shared pair atomic protection seed failed")
        }
        let protectedFixtureA = directFixture(effectIndex: 113, layerID: 113)
        let protectedFixtureB = directFixture(effectIndex: 114, layerID: 114)
        guard let protectedPairPlanA = protectedSharedPairPool
            .framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([protectedFixtureA]),
                pairPlan: pairPlan([protectedFixtureA]),
                requestedWidth: 7,
                requestedHeight: 8,
                usesSharedFullFrameWorkingPair: true
            ), let protectedPairPlanB = protectedSharedPairPool
            .framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([protectedFixtureB]),
                pairPlan: pairPlan([protectedFixtureB]),
                requestedWidth: 8,
                requestedHeight: 8,
                usesSharedFullFrameWorkingPair: true
            ), protectedSharedPairPool.preflightPersistentGraphTargets([
                protectedPairPlanA, protectedPairPlanB,
            ]) == .ready,
              let protectedPairPrepared = protectedSharedPairPool
                .preparePersistentGraphTargets(framePlans: [
                    protectedPairPlanA, protectedPairPlanB,
                ]) else {
            fatalError("whole-frame shared pair residency set failed")
        }
        let wholeFrameSharedPairSetIsAtomic =
            protectedPairPrepared.count == 2
                && protectedSharedPairPool.allocationCache
                    .allocation(for: protectedPairAKey) != nil
                && protectedSharedPairPool.allocationCache
                    .allocation(for: protectedPairBKey) != nil
                && protectedSharedPairPool.allocationCache
                    .allocation(for: unrelatedPairKey) == nil

        let sharedResolvedPool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 8_192
        )
        let sharedResolvedBuffer = device.makeCommandQueue()!.makeCommandBuffer()!
        let sharedResolvedContext = SceneGraphCommandQueueOrderingContext(
            commandBuffer: sharedResolvedBuffer
        )
        guard let sharedResolvedPlanA = sharedResolvedPool
            .framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([staleA]),
                pairPlan: pairPlan([staleA]),
                requestedWidth: 8,
                requestedHeight: 8,
                usesSharedFullFrameWorkingPair: true,
                orderingContext: sharedResolvedContext
            ), let sharedResolvedPlanB = sharedResolvedPool
            .framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([staleB]),
                pairPlan: pairPlan([staleB]),
                requestedWidth: 8,
                requestedHeight: 8,
                usesSharedFullFrameWorkingPair: true,
                orderingContext: sharedResolvedContext
            ), sharedResolvedPool.preflightPersistentGraphTargets([
                sharedResolvedPlanA, sharedResolvedPlanB,
            ]) == .ready,
              sharedResolvedPool.residentAllocationCount == 0,
              let sharedResolvedPrepared = sharedResolvedPool
                .preparePersistentGraphTargets(framePlans: [
                    sharedResolvedPlanA, sharedResolvedPlanB,
                ]) else { fatalError("resolved shared pair fixture failed") }
        let batchPlansShareOneWorkingPair =
            sharedResolvedPlanA.graphPlan.pairStorage == .shared
                && sharedResolvedPlanB.graphPlan.pairStorage == .shared
                && sharedResolvedPrepared.allSatisfy {
                    $0.leases.first?.fullFramePairGeneration
                        == sharedResolvedPrepared.first?.leases.first?
                            .fullFramePairGeneration
                }
        let sharedResolvedPublicationsUseChainGeneration =
            sharedResolvedPrepared.allSatisfy { prepared in
                guard let lease = prepared.leases.first else { return false }
                switch lease.fullFrameResource(
                    for: lease.table.plan.output,
                    member: .zero,
                    contentGeneration: 1,
                    fragmentColorRepresentation: .resolved(.premultipliedAlpha)
                ) {
                case .success(let resource):
                    guard case let .provider(.graph(generation, _)) =
                        resource.publication.candidate.identity else {
                        return false
                    }
                    return generation == lease.generation
                        && generation != lease.fullFramePairGeneration
                case .failure:
                    return false
                }
            }
        let batchPrepareOnlyPublishesSharedPair =
            sharedResolvedPool.residentAllocationCount == 1
                && sharedResolvedPool.residentTextureCount == 2

        let rejectedSharedResolvedPool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 511
        )
        let rejectedSharedBuffer = device.makeCommandQueue()!.makeCommandBuffer()!
        guard let rejectedSharedPlan = rejectedSharedResolvedPool
            .framePlanForPersistentGraphTargets(
                admittedGraphs: admittedGraphs([staleA]),
                pairPlan: pairPlan([staleA]),
                requestedWidth: 8,
                requestedHeight: 8,
                usesSharedFullFrameWorkingPair: true,
                orderingContext: .init(commandBuffer: rejectedSharedBuffer)
            ) else { fatalError("resolved shared rejection fixture failed") }
        let sharedPairBudgetRejectsBeforeAllocation =
            rejectedSharedResolvedPool.preflightPersistentGraphTargets([
                rejectedSharedPlan,
            ]) == .rejected(reasonCode: "frame-target-byte-budget-exceeded")
                && rejectedSharedResolvedPool.residentAllocationCount == 0
                && rejectedSharedResolvedPool.residentTextureCount == 0

        let failingBatchPool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 8_192
        )
        let failingBuffer = device.makeCommandQueue()!.makeCommandBuffer()!
        let failingContext = SceneGraphCommandQueueOrderingContext(
            commandBuffer: failingBuffer
        )
        guard let failingPlanA = failingBatchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleA]),
            pairPlan: pairPlan([staleA]),
            requestedWidth: 8,
            requestedHeight: 8,
            orderingContext: failingContext
        ), let failingPlanB = failingBatchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleB]),
            pairPlan: pairPlan([staleB]),
            requestedWidth: 8,
            requestedHeight: 8,
            orderingContext: failingContext
        ), let failingPrepared = failingBatchPool.preparePersistentGraphTargets(
            framePlans: [failingPlanA, failingPlanB]
        ) else { fatalError("failing batch fixture prepare failed") }
        let failingRevision = failingBatchPool.allocationCache.revision
        let invalidEffect = staleB.execution.renderGraph.effects[0].key
        let secondCandidateFailureHasZeroMutation =
            failingBatchPool.commitAndPinPersistentGraphTargets(
                failingPrepared,
                historyTokensByTarget: [
                    [:], [invalidEffect: [.init(rawValue: "unexpected-history")]],
                ],
                commandBuffer: failingBuffer
            ) == nil
                && failingBatchPool.residentAllocationCount == 0
                && failingBatchPool.allocationCache.accessCounter == 0
                && failingBatchPool.allocationCache.revision == failingRevision

        let materializationCache = SceneOffscreenTextureAllocationCache(
            byteBudget: 8_192
        )
        var materializationAttempts = 0
        let materializationAllocator = ScenePersistentGraphTargetAllocator(
            device: device,
            cache: materializationCache,
            textureFactory: { descriptor, _ in
                materializationAttempts += 1
                guard materializationAttempts <= failingPlanA.graphPlan.slots.count
                else { return nil }
                return device.makeTexture(descriptor: descriptor)
            }
        )
        let materializationRevision = materializationCache.revision
        let secondMaterializationFailureHasZeroMutation =
            materializationAllocator.prepare(
                plans: [failingPlanA.graphPlan, failingPlanB.graphPlan],
                orderingContext: failingContext
            ) == nil
                && materializationCache.residentAllocationCount == 0
                && materializationCache.accessCounter == 0
                && materializationCache.revision == materializationRevision

        let staleBatchPool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 8_192
        )
        let staleC = directFixture(effectIndex: 112)
        guard let unrelatedPrepared = staleBatchPool.preparePersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleC]),
            pairPlan: pairPlan([staleC]),
            requestedWidth: 8,
            requestedHeight: 8
        ), let unrelatedCommit = unrelatedPrepared.commitAndPin(
            historyTokensByEffect: [:]
        ) else { fatalError("unrelated revision fixture failed") }
        let staleBatchBuffer = device.makeCommandQueue()!.makeCommandBuffer()!
        let staleBatchContext = SceneGraphCommandQueueOrderingContext(
            commandBuffer: staleBatchBuffer
        )
        guard let staleBatchPlanA = staleBatchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleA]),
            pairPlan: pairPlan([staleA]), requestedWidth: 8, requestedHeight: 8,
            orderingContext: staleBatchContext
        ), let staleBatchPlanB = staleBatchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleB]),
            pairPlan: pairPlan([staleB]), requestedWidth: 8, requestedHeight: 8,
            orderingContext: staleBatchContext
        ), let staleBatchPrepared = staleBatchPool.preparePersistentGraphTargets(
            framePlans: [staleBatchPlanA, staleBatchPlanB]
        ) else { fatalError("stale batch fixture failed") }
        unrelatedCommit.releaseAll()
        let externalRevision = staleBatchPool.allocationCache.revision
        let externalGenerations = staleBatchPool.allocationCache.residents.values
            .map { $0.allocation.generation }.sorted()
        guard let rebasedCommits = staleBatchPool
            .commitAndPinPersistentGraphTargets(
                staleBatchPrepared,
                historyTokensByTarget: [[:], [:]],
                commandBuffer: staleBatchBuffer
            ) else { fatalError("unrelated revision should revalidate") }
        let unrelatedReleaseRevalidatesWholeBatch =
            staleBatchPool.allocationCache.revision != externalRevision
                && staleBatchPool.residentAllocationCount == 3
                && Set(externalGenerations).isSubset(of: Set(
                    staleBatchPool.allocationCache.residents.values.map {
                        $0.allocation.generation
                    }
                ))
        rebasedCommits.forEach { $0.releaseAll() }

        let resetBatchPool = SceneOffscreenTexturePool(
            device: device, maxDimension: 64, residentByteBudget: 8_192
        )
        let resetBatchBuffer = device.makeCommandQueue()!.makeCommandBuffer()!
        let resetBatchContext = SceneGraphCommandQueueOrderingContext(
            commandBuffer: resetBatchBuffer
        )
        guard let resetPlanA = resetBatchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleA]), pairPlan: pairPlan([staleA]),
            requestedWidth: 8, requestedHeight: 8,
            orderingContext: resetBatchContext
        ), let resetPlanB = resetBatchPool.framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs([staleB]), pairPlan: pairPlan([staleB]),
            requestedWidth: 8, requestedHeight: 8,
            orderingContext: resetBatchContext
        ), let resetPrepared = resetBatchPool.preparePersistentGraphTargets(
            framePlans: [resetPlanA, resetPlanB]
        ) else { fatalError("reset batch fixture failed") }
        resetBatchPool.reset()
        let resetRevision = resetBatchPool.allocationCache.revision
        let resetInvalidatesWholePreparedBatch =
            resetBatchPool.commitAndPinPersistentGraphTargets(
                resetPrepared,
                historyTokensByTarget: [[:], [:]],
                commandBuffer: resetBatchBuffer
            ) == nil
                && resetBatchPool.residentAllocationCount == 0
                && resetBatchPool.allocationCache.accessCounter == 0
                && resetBatchPool.allocationCache.revision == resetRevision
        directBudgetPool.reset()
        stalePool.reset()
        let checks: [String: Any] = [
            "wholeFrameSharedPairSetIsAtomic": wholeFrameSharedPairSetIsAtomic,
            "batchPlansShareOneWorkingPair":
                batchPlansShareOneWorkingPair,
            "sharedResolvedPublicationsUseChainGeneration":
                sharedResolvedPublicationsUseChainGeneration,
            "batchPrepareOnlyPublishesSharedPair":
                batchPrepareOnlyPublishesSharedPair,
            "sharedPairBudgetRejectsBeforeAllocation":
                sharedPairBudgetRejectsBeforeAllocation,
            "stalePreparedRejected": stalePreparedRejected,
            "batchPrepareHasNoVisibleMutation": batchPrepareHasNoVisibleMutation,
            "batchCommitPublishesAtomically": batchCommitPublishesAtomically,
            "secondCandidateFailureHasZeroMutation":
                secondCandidateFailureHasZeroMutation,
            "secondMaterializationFailureHasZeroMutation":
                secondMaterializationFailureHasZeroMutation,
            "unrelatedReleaseRevalidatesWholeBatch":
                unrelatedReleaseRevalidatesWholeBatch,
            "resetInvalidatesWholePreparedBatch":
                resetInvalidatesWholePreparedBatch,
        ]
        return checks
    }
}

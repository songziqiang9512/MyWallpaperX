
import Foundation
import Metal

struct SceneEffectStageExecutionPlan {
    let layerID: Int
    let renderGraph: SceneAuthoredEffectRenderPlan
    let materialNodeCount: Int
    let logicalRenderTargetCount: Int
    let requiresExactInputExtent: Bool
    let inputRole: SceneAuthoredEffectInputRole

    var authoredShader: Int? {
        renderGraph.effects.first?.definitionPath.contains("/direct/") == true ? 1 : nil
    }
    var supportsUnifiedFullFrameComposeStage: Bool { false }
}

nonisolated enum SceneFrameTextureIdentity: Hashable {
    case graph(SceneAuthoredEffectRenderPlan.TextureIdentity)
}

struct SceneTextureProviderPublication {
    let requestIdentity: SceneFrameTextureIdentity
    let candidate: SceneTextureCandidate
    let contentGeneration: UInt64

    var texture: MTLTexture { candidate.texture }
}

struct SceneFrameTextureResource {
    let publication: SceneTextureProviderPublication
    let resourceGeneration: UInt64
    var recordEnvironmentSample: (() -> Void)? = nil

    var isCompleteGraphResource: Bool {
        resourceGeneration > 0
            && resourceGeneration == publication.contentGeneration
    }
}

nonisolated enum SceneResolvedMaterialExecutionCapabilityCatalog {
    struct Token: Hashable { let capabilityID = UUID() }
}

extension SceneLayerGraphTargetPlan {
    static func make(
        plans: [SceneGraphRenderTargetPlan],
        pairPlan: SceneLayerFullFramePairPlan,
        byteBudget: Int,
        pairStorage: FullFramePairStorage = .owned
    ) -> Result<Self, Failure> {
        make(
            plans: plans,
            pairPlan: pairPlan,
            byteBudget: byteBudget,
            pairStorage: pairStorage,
            makeInputsDigests: Array(repeating: 0, count: plans.count)
        )
    }
}

extension SceneOffscreenTexturePool {
    func preparePersistentGraphTargets(
        admittedGraphs: [SceneAuthoredEffectRenderPlan],
        materialFunctionTargetsByEffect: [
            SceneAuthoredEffectRenderPlan.EffectKey:
                Set<SceneAuthoredEffectRenderPlan.TextureIdentity>
        ] = [:],
        pairPlan: SceneLayerFullFramePairPlan,
        extentPolicy: SceneFullFrameExtentPolicy = .standard,
        requestedWidth: Int,
        requestedHeight: Int,
        usesSharedFullFrameWorkingPair: Bool = false,
        orderingContext: SceneGraphCommandQueueOrderingContext? = nil
    ) -> ScenePreparedPersistentGraphTargets? {
        guard let plan = framePlanForPersistentGraphTargets(
            admittedGraphs: admittedGraphs,
            materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
            pairPlan: pairPlan,
            extentPolicy: extentPolicy,
            requestedWidth: requestedWidth,
            requestedHeight: requestedHeight,
            usesSharedFullFrameWorkingPair: usesSharedFullFrameWorkingPair,
            orderingContext: orderingContext
        ) else { return nil }
        return preparePersistentGraphTargets(framePlan: plan)
    }
}

extension Harness {
    static func terminalResolveResidencyChecks(_ device: MTLDevice) -> [String: Bool] {
        guard let buffer = device.makeCommandQueue()?.makeCommandBuffer() else {
            return ["createsCommandBuffer": false]
        }

        func residency(_ pool: SceneOffscreenTexturePool) -> [Int] {
            [pool.residentAllocationCount, pool.residentTextureCount, pool.residentByteCost]
        }

        let pool = SceneOffscreenTexturePool(device: device, residentByteBudget: 2048)
        func scratch(
            _ width: Int, commandBuffer: MTLCommandBuffer? = nil
        ) -> SceneOffscreenTexturePool.CompositionTarget? {
            pool.compositionTarget(width: width, height: 8, commandBuffer: commandBuffer,
                                   use: .terminalResolve)
        }

        guard let initial = scratch(8), let reused = scratch(8) else {
            return ["allocatesInitialScratch": false]
        }
        let reusesMatchingExtent = reused.texture === initial.texture && residency(pool) == [1, 1, 256]
        guard let resized = scratch(16, commandBuffer: buffer), let firstPin = resized.pin,
              let pinnedReuse = scratch(16, commandBuffer: buffer), let secondPin = pinnedReuse.pin else {
            return ["allocatesResizedScratch": false]
        }
        let replacesIdleExtent = resized.texture !== initial.texture
            && resized.texture.width == 16 && resized.texture.height == 8
            && pinnedReuse.texture === resized.texture && residency(pool) == [1, 1, 512]
        guard let replacement = scratch(24, commandBuffer: buffer), let replacementPin = replacement.pin else {
            return ["replacesPinnedScratch": false]
        }
        let retainsPinnedExtent = replacement.texture !== resized.texture
            && replacement.texture.width == 24 && replacement.texture.height == 8
            && residency(pool) == [2, 2, 1280]
        firstPin.release()
        let retainsUntilLastPin = residency(pool) == [2, 2, 1280]
        secondPin.release()
        let removesRetiredExtent = residency(pool) == [1, 1, 768]
        replacementPin.release()
        let currentExtentSurvivesRelease = residency(pool) == [1, 1, 768]
            && scratch(24)?.texture === replacement.texture
        let suffix = pool.compositionTarget(width: 24, height: 8, commandBuffer: nil, use: .colorSuffix)
        let smallerSuffix = pool.compositionTarget(width: 12, height: 8, commandBuffer: nil, use: .colorSuffix)
        let suffixKeepsIndependentSlot = suffix != nil && smallerSuffix != nil
            && suffix?.texture !== replacement.texture && suffix?.texture !== smallerSuffix?.texture
            && scratch(24)?.texture === replacement.texture && residency(pool) == [2, 2, 1152]

        let constrained = SceneOffscreenTexturePool(device: device, residentByteBudget: 768)
        guard let ordinary = constrained.compositionTarget(width: 8, height: 16, commandBuffer: nil),
              let optional = constrained.compositionTarget(width: 8, height: 8, commandBuffer: nil,
                                                            use: .terminalResolve) else {
            return ["allocatesOrdinaryAndOptionalScratch": false]
        }
        var factoryCalls = 0
        let overBudget = constrained.compositionTarget(width: 16, height: 8, commandBuffer: nil,
            textureFactory: { descriptor in
                factoryCalls += 1
                return device.makeTexture(descriptor: descriptor)
            }, use: .terminalResolve)
        let optionalCannotEvictOrdinary = overBudget == nil && factoryCalls == 0
            && residency(constrained) == [2, 2, 768]
        let suffixCannotEvictRequired = constrained.compositionTarget(width: 8, height: 8,
            commandBuffer: nil, use: .colorSuffix) == nil && residency(constrained) == [2, 2, 768]
        let failed = constrained.compositionTarget(width: 4, height: 8, commandBuffer: nil,
            textureFactory: { _ in
                factoryCalls += 1
                return nil
            }, use: .terminalResolve)
        let failedAllocationDoesNotReclaim = failed == nil && factoryCalls == 1
            && residency(constrained) == [2, 2, 768]
            && constrained.compositionTarget(width: 8, height: 16, commandBuffer: nil)?.texture === ordinary.texture
            && constrained.compositionTarget(width: 8, height: 8, commandBuffer: nil,
                                             use: .terminalResolve)?.texture === optional.texture

        let required = constrained.reserveCompositionTargets(dimensions: [(width: 16, height: 4)],
                                                              commandBuffer: buffer)
        let requiredEvictsOptionalFirst = required?.count == 1
            && residency(constrained) == [2, 2, 768]
            && constrained.compositionTarget(width: 8, height: 16, commandBuffer: nil)?.texture === ordinary.texture
        return [
            "reusesMatchingExtent": reusesMatchingExtent,
            "replacesIdleExtent": replacesIdleExtent,
            "retainsPinnedExtent": retainsPinnedExtent,
            "retainsUntilLastPin": retainsUntilLastPin,
            "removesRetiredExtent": removesRetiredExtent,
            "currentExtentSurvivesRelease": currentExtentSurvivesRelease,
            "suffixKeepsIndependentSlot": suffixKeepsIndependentSlot,
            "suffixCannotEvictRequired": suffixCannotEvictRequired,
            "optionalCannotEvictOrdinary": optionalCannotEvictOrdinary,
            "failedAllocationDoesNotReclaim": failedAllocationDoesNotReclaim,
            "requiredEvictsOptionalFirst": requiredEvictsOptionalFirst,
        ]
    }
}

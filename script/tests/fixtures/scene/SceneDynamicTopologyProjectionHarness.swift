import Foundation
import simd

// These value carriers delimit the topology cache's input boundary. The cache
// is compiled unchanged from production.
struct SceneUtilityLayer { let framebufferSource: Int? }
struct SceneRenderDescriptor {
    struct Layer {
        let id: Int
        var stamp = 0
        var imageMaterialRenderState: Int? = nil
        var utilityLayer: SceneUtilityLayer? = nil
        var light = false
    }
    var layers: [Layer]
    let renderOrderLayerIDs: [Int]

    func applying(_ topology: SceneScriptLayerTopologySnapshot) -> Self {
        var byID = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        for layer in topology.dynamicLayers { byID[layer.id] = layer }
        return .init(layers: topology.renderOrderLayerIDs.compactMap { byID[$0] },
            renderOrderLayerIDs: topology.renderOrderLayerIDs)
    }
}
struct SceneScriptLayerTopologySnapshot {
    let topologyRevision: UInt64
    let dynamicLayers: [SceneRenderDescriptor.Layer]
    let renderOrderLayerIDs: [Int]
    var destroyedAuthoredLayerIDs: Set<Int> = []
}
final class SceneDependencyFrameRuntime {
    let plan = 0

}
enum SceneUtilityLayerRuntimePlanner {
    struct Execution { let orderedLayerIDs: [Int] }
    static func plans(in descriptor: SceneRenderDescriptor, dependencyPlan: Int,
                      resolvedMaterialLayerIDs: Set<Int>) -> Int { 0 }
    static func execution(in descriptor: SceneRenderDescriptor, plans: Int) -> Execution {
        .init(orderedLayerIDs: descriptor.renderOrderLayerIDs)
    }
}
enum SceneLayerWorldFrameResolver {
    static func compute(descriptor: SceneRenderDescriptor,
                        byID: [Int: SceneRenderDescriptor.Layer]) -> [Int: simd_float4x4] {
        Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, matrix_identity_float4x4) })
    }
}
enum SceneLightSnapshot {
    static func orderedLightLayerIDs(descriptor: SceneRenderDescriptor,
                                    layersByID: [Int: SceneRenderDescriptor.Layer]) -> [Int] {
        descriptor.layers.filter(\.light).map(\.id)
    }
}

@main private enum Harness {
    static func main() throws {
        let base = SceneRenderDescriptor(layers: [
            .init(id: 1, utilityLayer: .init(framebufferSource: 10)),
            .init(id: 2, imageMaterialRenderState: 1, light: true),
        ], renderOrderLayerIDs: [1, 2])
        let runtime = SceneDependencyFrameRuntime()
        let cache = SceneDynamicLayerRenderTopologyCache()
        let first = cache.resolve(baseDescriptor: base,
            topology: .init(topologyRevision: 7, dynamicLayers: [.init(id: 3, stamp: 10)],
                renderOrderLayerIDs: [1, 2, 3]), dependencyRuntime: runtime,
            resolvedMaterialLayerIDs: [1])
        let firstWasMiss = !cache.lastResolveWasCacheHit
        let second = cache.resolve(baseDescriptor: base,
            topology: .init(topologyRevision: 7, dynamicLayers: [.init(id: 3, stamp: 20)],
                renderOrderLayerIDs: [1, 2, 3]), dependencyRuntime: runtime,
            resolvedMaterialLayerIDs: [1])
        let sameRevisionWasHit = cache.lastResolveWasCacheHit
        let changed = cache.resolve(baseDescriptor: base,
            topology: .init(topologyRevision: 8,
                dynamicLayers: [.init(id: 4, stamp: 30, utilityLayer: .init(framebufferSource: 40))],
                renderOrderLayerIDs: [2, 4]), dependencyRuntime: runtime,
            resolvedMaterialLayerIDs: [1])
        let changedWasMiss = !cache.lastResolveWasCacheHit
        guard let first, let second, let changed else { fatalError("expected applied topology") }
        let resolvedPlain = cache.resolve(baseDescriptor: base,
            topology: .init(topologyRevision: 9, dynamicLayers: [], renderOrderLayerIDs: [1, 2]),
            dependencyRuntime: runtime, resolvedMaterialLayerIDs: [])
        let plainFirstMiss = !cache.lastResolveWasCacheHit && !cache.hasProjection
        let reusedPlain = cache.resolve(baseDescriptor: base,
            topology: .init(topologyRevision: 9, dynamicLayers: [], renderOrderLayerIDs: [1, 2]),
            dependencyRuntime: runtime, resolvedMaterialLayerIDs: [])
        let plainHit = cache.lastResolveWasCacheHit
        _ = cache.reset()
        let reordered = cache.resolve(baseDescriptor: base,
            topology: .init(topologyRevision: 9, dynamicLayers: [], renderOrderLayerIDs: [2, 1]),
            dependencyRuntime: runtime, resolvedMaterialLayerIDs: [])
        let rerouted = !cache.lastResolveWasCacheHit && cache.hasProjection
        let resetFromApplied = cache.reset()
        let checks: [String: Bool] = [
            "sameRevisionKeepsPreparedMembership": firstWasMiss && sameRevisionWasHit
                && first.orderedLayerIDs == [1, 2, 3]
                && second.orderedLayerIDs == first.orderedLayerIDs
                && first.renderLayerIDs == [1, 2, 3]
                && second.renderLayerIDs == first.renderLayerIDs
                && first.framebufferSourceLayerIDs == [1]
                && second.framebufferSourceLayerIDs == first.framebufferSourceLayerIDs,
            "sameRevisionKeepsPreparedBirthValues": second.layersByID[3]?.stamp == 10
                && second.descriptor.layers.first(where: { $0.id == 3 })?.stamp == 10
                && second.orderedLayers.first(where: { $0.id == 3 })?.stamp == 10
                && first.layersByID[3]?.stamp == 10,
            "unchangedAuthoredTopologyCachesTheAbsenceAndCanReset": resolvedPlain == nil && reusedPlain == nil
                && plainFirstMiss && plainHit && rerouted && resetFromApplied && reordered?.orderedLayerIDs == [2, 1],
            "newRevisionRebuildsMembership": changedWasMiss && changed.orderedLayerIDs == [2, 4]
                && changed.renderLayerIDs == [2, 4]
                && changed.framebufferSourceLayerIDs == [4]
                && changed.imageMaterialStateLayerIDs == [2] && changed.lightLayerIDs == [2]
                && changed.layersByID[4]?.stamp == 30
                && changed.orderedLayers.last?.stamp == 30,
        ]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: checks))
    }
}

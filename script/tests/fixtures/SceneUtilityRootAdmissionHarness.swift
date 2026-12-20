import Foundation

// Only the renderer and descriptor boundaries are controlled. Admission and
// utility execution declarations are taken from the source by the test driver.
nonisolated enum SceneUtilityLayer {
    nonisolated enum Kind { case composition }
    struct Declaration { var copyBackground: Bool? }
}
nonisolated struct SceneRenderDescriptor {
    struct Layer {
        let id: Int
        var utilityLayer: SceneUtilityLayer.Declaration? = nil
        var contentKind: String = "image"
        var effects: [Effect] = []
    }
    struct Effect { let visible: Bool? }
    let renderOrderLayerIDs: [Int]
    let layers: [Layer]
}
nonisolated struct SceneSpotLightRuntime { let plansByLayerID: [Int: Bool] }
nonisolated struct SceneResolvedMaterialFrameTargetPlan {}
nonisolated struct SceneMetalRenderer {
    struct MainMultisampleTargets {}
    /* ROOT_ADMISSION */
    /* UTILITY_EXECUTION_RULE */
    /* EXECUTABLE_UTILITY_PLANS */
}

@main enum SceneUtilityRootAdmissionHarness {
    struct Receipt: Equatable {
        let output: Int?
        let cutoff: Int?
        let checks: [Int]
        let admitted: Bool
    }

    static func main() {
        let renderer = SceneMetalRenderer()
        let top = SceneRenderDescriptor.Layer(id: 10, contentKind: "model")
        let card = SceneRenderDescriptor.Layer(id: 20)
        let group = SceneRenderDescriptor.Layer(id: 30, utilityLayer: .init(copyBackground: true))
        let tail = SceneRenderDescriptor.Layer(id: 40, contentKind: "model")
        let rows = [top, card, group, tail]
        let indexed = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let descriptor = SceneRenderDescriptor(renderOrderLayerIDs: rows.map(\.id), layers: rows)
        func owner(_ id: Int, _ trigger: Int, _ disposition: SceneUtilityLayerRuntimePlan.Disposition,
                   local: Bool = false) -> SceneUtilityLayerRuntimePlan {
            .init(layerID: id, kind: .composition, disposition: disposition,
                  requiresNamedTarget: false, triggerLayerID: trigger, usesAuthoredLocalSource: local)
        }
        func execution(_ values: [SceneUtilityLayerRuntimePlan]) -> SceneUtilityLayerRuntimePlanner.Execution {
            .init(orderedLayerIDs: descriptor.renderOrderLayerIDs,
                  plansByTriggerLayerID: Dictionary(grouping: values.filter(\.shouldCapture), by: \.triggerLayerID),
                  captureLayerIDs: Set(values.filter(\.shouldCapture).map(\.layerID)),
                  memberRootsByLayerID: [:], membersByRootID: [:], orderedRootIDs: [], backgroundSourcesByRootID: [:])
        }
        let plain = execution([])
        let project = execution([owner(30, 30, .projectColorBlend)])
        let mixed = execution([owner(90, 10, .capture), owner(30, 30, .projectColorBlend), owner(70, 30, .projectColorBlend)])
        let dormant = execution([owner(30, 30, .capture)])
        func run(_ utility: SceneUtilityLayerRuntimePlanner.Execution,
                 graph: Set<Int> = [], visible: Set<Int> = [10, 20, 30, 40],
                 model: Int? = 0, local: Set<Int> = [20], depth: Set<Int> = [],
                 supports: Bool = true) -> Receipt {
            var checks: [Int] = []
            let result = renderer.clearRootMultisamplePlan(orderedLayers: rows, visible: visible,
                graphLayers: graph, utility: utility, layersByID: indexed, activeSpotLight: nil,
                allowsOrdinaryLayer: { checks.append($0.id * 10 + 1); return supports },
                canPrepareLocalOutput: { checks.append($0.id * 10 + 2); return local.contains($0.id) },
                firstModelIndex: { checks.append(-1); return model },
                tailUsesCameraDepth: { checks.append($0.id * 10 + 3); return depth.contains($0.id) })
            if case let .clear(output, cutoff) = result {
                return .init(output: output, cutoff: cutoff, checks: checks, admitted: true)
            }
            return .init(output: nil, cutoff: nil, checks: checks, admitted: false)
        }
        let expects: [(Receipt, Receipt)] = [
            (run(plain), .init(output: nil, cutoff: nil, checks: [201,301,-1], admitted: true)),
            (run(project), .init(output: nil, cutoff: 30, checks: [201,301,-1,403], admitted: true)),
            (run(project, graph: [20]), .init(output: 20, cutoff: 30, checks: [202,201,301,-1,403], admitted: true)),
            (run(dormant, graph: [20,30]), .init(output: 20, cutoff: 30, checks: [202,201,301,-1,403], admitted: true)),
            (run(plain, graph: [20,40], local: [20,40]), .init(output: nil, cutoff: nil, checks: [202], admitted: false)),
            (run(project, depth:[40]), .init(output: nil, cutoff: nil, checks: [201,301,-1,403], admitted: false)),
            (run(project, model:3), .init(output: nil, cutoff: nil, checks: [201,301,-1], admitted: false)),
            (run(dormant, graph:[30,40], local:[40]), .init(output: nil, cutoff: 30, checks: [201,301,-1,403], admitted: true)),
            (run(plain, graph:[30,40], local:[40]), .init(output: nil, cutoff: nil, checks: [402], admitted: false)),
            (run(project, visible:[10,40]), .init(output: nil, cutoff: 30, checks: [-1,403], admitted: true)),
            (run(project, supports:false), .init(output: nil, cutoff: nil, checks: [201], admitted: false)),
            (run(plain, graph:[20], local:[]), .init(output: nil, cutoff: nil, checks: [202], admitted: false)),
        ]
        for (ordinal, (value, expected)) in expects.enumerated() {
            precondition(value == expected, "multisample route \(ordinal): \(value)")
        }
        let projected: [(SceneUtilityLayerRuntimePlanner.Execution, Set<Int>, Bool)] = [
            (plain, [], false), (plain, [30], false), (project, [], false), (project, [40], false),
            (project, [30], true), (mixed, [90], false), (mixed, [70], true),
            (mixed, [30,70], true), (mixed, [10,90,999], false), (dormant, [30], false),
        ]
        for (execution, visible, expected) in projected {
            precondition(execution.hasProjectColorCapture(visibleLayerIDs: visible) == expected)
        }
        let graphPlans = [30: SceneResolvedMaterialFrameTargetPlan()]
        let batches: [[SceneUtilityLayerRuntimePlan]] = [
            [], [owner(90, 20, .capture)], [owner(30, 30, .capture)], [owner(30, 30, .projectColorBlend)],
            [owner(20, 20, .capture, local: true)], [owner(40, 40, .capture, local: true)],
            [owner(40, 40, .capture, local: true), owner(90, 20, .capture), owner(30, 30, .capture),
             owner(70, 20, .projectColorBlend), owner(20, 20, .capture, local: true)],
        ]
        let expected = [[], [], [30], [30], [20], [40], [40,30,70,20]]
        for (batch, keys) in zip(batches, expected) {
            precondition(SceneMetalRenderer.executableUtilityPlans(batch, framePlans: graphPlans,
                layers: indexed).map(\.layerID) == keys)
        }
        print("utility root policy: \(expects.count) ordered admissions, \(projected.count) capture visibility, \(batches.count) executable batches")
    }
}

import Foundation

struct ScenePointLightDefinition { struct Volume {} }
struct SceneAuthoredShaderLightingInputs { static let unavailable = Self() }
/* LIGHT_SNAPSHOT_PROJECTION */

private struct StaticModelResources {
    let failedShadowReceiverLayerIDs: Set<Int>
}
private final class ModelFrame {
    let shadowDimensionLimit: Int?
    var shadowLights: [SceneLightSnapshot.ShadowLight] = []
    var hadEligibleShadowReceiver = false
    init(_ shadowDimensionLimit: Int?) { self.shadowDimensionLimit = shadowDimensionLimit }
}

private func prepare(
    _ modelFrame: ModelFrame, frameLightSnapshot: SceneLightSnapshot,
    frameVisibleLayerIDs: Set<Int>, staticModelResources: StaticModelResources
) {
    /* SCENE_DRAWING_SHADOW_ADMISSION */
}

private func directional(_ id: Int?, _ casts: Bool) -> SceneLightSnapshot.Directional {
    .init(layerID: id, castsShadow: casts, directionTowardLight: SIMD3(0, 0, 1), color: .one, intensity: 1)
}
private func spot(_ id: Int?, _ casts: Bool) -> SceneLightSnapshot.Spot {
    .init(layerID: id, castsShadow: casts, position: .zero, directionFromLight: SIMD3(0, 0, -1),
        color: .one, intensity: 1, radius: 100, innerConeCosine: 1, outerConeCosine: 0.5, outerConeDegrees: 60)
}
private func point(_ id: Int?, _ casts: Bool, modern: Bool = true) -> SceneLightSnapshot.Point {
    .init(layerID: id, castsShadow: casts, illuminatesStaticModels: modern,
        position: .zero, color: .one, intensity: 1, radius: 100)
}

@main enum Harness {
    static func main() {
        let cases: [([SceneLightSnapshot.Directional], [SceneLightSnapshot.Spot], [SceneLightSnapshot.Point], [Int])] = [
            ([], [], [], []),
            ([directional(1, false), directional(2, true), directional(8, true)], [spot(3,true), spot(4,false), spot(5,true)],
                [point(6,true,modern:false), point(7,true), point(9,false), point(11,true)], [3002,1003,1005,2007,2011]),
            ([], [spot(3,false)], [point(6,true,modern:false),point(9,false)], []),
            ([directional(nil,true)], [spot(nil,true)], [point(nil,true)], [3000,1000,2000]),
            ([directional(1,false)], [spot(3,false)], [point(7,true)], [2007]),
            ([], [spot(3,true),spot(7,true)], [point(7,true)], [1003,1007,2007]),
        ]
        var count = 0
        for (d,s,p,ids) in cases {
            let lighting = SceneLightSnapshot(ambient: .zero, skylight: .zero,
                directional: d, point: p, spot: s, overflowCount: 0)
            for budget: Int? in [nil, 0, 512] {
                for failed in [Set<Int>(), [10], [10,12]] {
                    for visible in [Set<Int>(), [11], [10], [10,11,12]] {
                        let frame = ModelFrame(budget)
                        prepare(frame, frameLightSnapshot: lighting, frameVisibleLayerIDs: visible,
                            staticModelResources: .init(failedShadowReceiverLayerIDs: failed))
                        let expected = budget == nil ? [] : ids
                        let observed = frame.shadowLights.map { light in
                            switch light {
                            case .spot: 1000 + (light.layerID ?? 0)
                            case .point: 2000 + (light.layerID ?? 0)
                            case .directional: 3000 + (light.layerID ?? 0)
                            }
                        }
                        precondition(observed == expected)
                        precondition(frame.hadEligibleShadowReceiver == (!ids.isEmpty && !failed.isDisjoint(with: visible)))
                        count += 1
                    }
                }
            }
        }
        print("shadow admission exact \(count)")
    }
}

import Foundation

struct SceneRenderDescriptor {
    var layers: [Layer] = []
    struct Layer {
        let id: Int
        let spotLight: SceneSpotLightDefinition?
        let layerIndex = 0
        let contentKind = "spotLight"
        let effects: [Int] = []
        let hasInlineScript = false
        let alpha: Double? = 0.5
    }
}

private struct Frame { let dynamicValues: SceneDynamicSnapshot }
private func drawColor(plan: SceneSpotLightPlan, frame: Frame) -> SIMD3<Float> {
    let layerID = plan.layerID
    /* PROJECT_COLOR */
    return color
}

private final class RecordingEncoder {
    var vertexBytes: [UInt8] = []
    var slot: Int?
    func setVertexBytes(_ bytes: UnsafeRawPointer, length: Int, index: Int) {
        vertexBytes = Array(UnsafeRawBufferPointer(start: bytes, count: length))
        slot = index
    }
}

private enum Quad {
    /* QUAD_SOURCE */

    static func encode(on encoder: RecordingEncoder) {
        /* QUAD_SETUP */
        /* QUAD_UPLOAD */
    }
}

@main enum Harness {
    static func main() {
        let target = SceneDynamicTarget.layer(layerID: 3, field: .color)
        let other = SceneDynamicTarget.layer(layerID: 2, field: .color)
        let values: [SceneDynamicValue?] = [nil, .scalar(1), .bool(false), .string("a"), .vector2(0, 0),
            .vector3(-0.0, 0, 1), .vector3(1, -0.0, 0), .vector3(0.5, 1.3, -0.3), .vector3(-10, -20, -5),
            .vector3(.infinity, 0, 0), .vector3(0, .nan, 0), .vector3(0, 0, -.infinity),
            .vector3(.greatestFiniteMagnitude, -.greatestFiniteMagnitude, 0), .vector3(0, 0, 0)]
        let fallbackValues: [Float] = [-0.0, 0, .leastNonzeroMagnitude, 0.0000001, 0.25, 0.5, 0.99999994, 1]
        let resolver = SceneDynamicSnapshotResolver()
        let frames = values.flatMap { optional -> [Frame] in
            (0..<4).map { source in
                guard let value = optional else { return .init(dynamicValues: .empty(frameIndex: 7)) }
                return .init(dynamicValues: resolver.resolve(frameIndex: 7, generation: 9, definitions: [
                    .init(target: target, valueType: .vector3,
                          authoredValue: source == 0 ? value : .vector3(0.01, 0.02, 0.03)),
                    .init(target: other, valueType: .vector3, authoredValue: .vector3(1, 1, 1)),
                ], userValues: source == 1 ? [target: value] : [:],
                    timelineValues: source == 2 ? [target: value] : [:],
                    sceneScriptValues: source == 3 ? [target: value] : [:]).snapshot)
            }
        }
        var count = 0
        for r in fallbackValues {
            for g in fallbackValues {
                for b in fallbackValues {
                    let colors = [r, g, b]
                    let light = SceneSpotLightDefinition(kind: "lspot", colorRGB: colors, intensity: 80,
                        radius: 100, innerConeDegrees: 20, outerConeDegrees: 30, density: 2,
                        exponent: 1.5, volumetricsExponent: 3, castsVolumetrics: true,
                        castsShadow: false, isSolid: true)
                    let plan = SceneSpotLightPlan(layer: .init(id: 3, spotLight: light))!
                    for f in frames {
                        let a = SceneDynamicLayerValues.color(layerID: 3, authoredValue: colors,
                            snapshot: f.dynamicValues)
                        let b = drawColor(plan: plan, frame: f)
                        precondition(a.x.bitPattern == b.x.bitPattern && a.y.bitPattern == b.y.bitPattern
                            && a.z.bitPattern == b.z.bitPattern)
                        count += 1
                    }
                }
            }
        }

        let encoder = RecordingEncoder()
        Quad.encode(on: encoder)
        let expected: [SceneQuadVertex] = [
            .init(position: SIMD2(0, -1), texcoord: SIMD2(0, 0)),
            .init(position: SIMD2(1, -1), texcoord: SIMD2(1, 0)),
            .init(position: SIMD2(0, 1), texcoord: SIMD2(0, 1)),
            .init(position: SIMD2(1, 1), texcoord: SIMD2(1, 1)),
        ]
        let bytes = expected.withUnsafeBytes(Array.init)
        precondition(encoder.slot == 0 && bytes.count == 96 && encoder.vertexBytes == bytes)
        print("prepared spot draw exact \(count) rgb; \(bytes.count) quad bytes")
    }
}

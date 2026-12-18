import Foundation
import Metal

enum SceneParticleLayerImageCompilerChecks {
    static func run() -> [String: Any] {
        guard let device = MTLCreateSystemDefaultDevice() else { return ["metalUnavailable": true] }
        func image(_ alpha: [UInt8]) -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: 2, height: 1, mipmapped: false)
            descriptor.storageMode = .shared
            let texture = device.makeTexture(descriptor: descriptor)!
            let bytes: [UInt8] = [0, 0, 0, alpha[0], 0, 0, 0, alpha[1]]
            bytes.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, 2, 1), mipmapLevel: 0,
                    withBytes: $0.baseAddress!, bytesPerRow: 8)
            }
            return texture
        }
        let left = image([255, 0]), right = image([0, 255]), empty = image([0, 0])
        func consumer(_ id: Int, _ provider: Int, index: Int = 0) -> SceneRenderDescriptor.Layer {
            var layer = Harness.layer(id, "consumer-\(id)")
            layer.authoredDependencies = [.init(layerID: provider, index: index, type: "emitterimage")]
            return layer
        }
        var dynamic = consumer(29, 1); dynamic.hasInlineScript = true
        var shifted = consumer(30, 1); shifted.originXYZ = [1, 0, 0]
        func provider(_ id: Int, effects: [String] = [], extent: [Float] = [20, 16])
            -> SceneRenderDescriptor.Layer {
            var layer = SceneRenderDescriptor.Layer(id: id, name: nil, contentKind: "image",
                particlePath: nil, particleInstanceOverride: nil, parentID: nil, visible: true, alpha: nil)
            layer.imagePath = "models/mask.json"
            layer.effects = effects
            layer.sizeWH = extent
            return layer
        }
        let descriptor = SceneRenderDescriptor(layers: [
            provider(1), provider(2), provider(3), provider(4),
            provider(5, effects: ["effect"]), provider(6, extent: [40, 16]),
            consumer(20, 1), consumer(21, 1), consumer(22, 2), consumer(23, 2),
            consumer(24, 3), consumer(25, 4), consumer(26, 5), consumer(27, 19),
            consumer(28, 1, index: 1), dynamic, shifted, consumer(31, 1), consumer(32, 6)
        ], renderOrderLayerIDs: [], materialPasses: [])
        var lookedUp: Set<Int> = []
        func compile(replaced: Bool) -> SceneParticleLayerImageEmitterCompilation {
            SceneParticleLayerImageEmitterCompiler.compile(descriptor: descriptor, destroyedAuthoredLayerIDs: [4, 31]) { id in
                lookedUp.insert(id)
                switch id {
                case 1: return (replaced ? right : left, false)
                case 2: return (empty, false)
                case 3: return (left, true)
                case 6: return (left, false)
                default: return nil
                }
            }
        }
        let first = compile(replaced: false)
        let next = compile(replaced: true)
        var lhs = SceneParticleRandomGenerator(state: 178)
        var rhs = lhs
        let firstA = first.mapsByLayerID[20]?.sample(using: &lhs)?.x
        let firstB = first.mapsByLayerID[21]?.sample(using: &rhs)?.x
        let nextA = next.mapsByLayerID[20]?.sample(using: &lhs)?.x
        let retainedA = first.mapsByLayerID[20]?.sample(using: &rhs)?.x
        let separateExtent = first.mapsByLayerID[32]?.sample(using: &lhs)?.x
        var result: [String: Any] = [
            "metalUnavailable": false,
            "readyIDs": first.mapsByLayerID.keys.sorted(),
            "nextIDs": next.mapsByLayerID.keys.sorted(),
            "providerIDs": lookedUp.sorted(),
            "leftRightRetained": [firstA, firstB, nextA, retainedA, separateExtent].map { $0 ?? 999 },
            "perConsumerRandom": lhs.state &- rhs.state == 0x9E3779B97F4A7C15,
        ]
#if DEBUG
        result["diagnostics"] = first.diagnostics.map { $0.detail ?? "" }
#endif
        return result
    }
}

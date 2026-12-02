import CoreGraphics
import Metal

struct SceneDynamicImageTextureProviderSnapshot {
    let layerSources: [Int: SceneLayerSourcePublication]
    let pendingLayerSourceIDs: Set<Int>
    var videoLayerRenderSizesWH: [Int: [Float]] = [:]
}

/// Surface-scoped view over launch-prepared immutable image resources. Layer
/// identities come from the VM topology transaction; resource identity and UV
/// metadata remain on the canonical texture candidate.
final class SceneDynamicImageTextureProvider {
    private let resources: [String: ScenePreparedDynamicImageResource]
    private let proceduralSolid: SceneTextureCandidate?
    private var cachedRevision: UInt64?
    private var cachedSnapshot: SceneDynamicImageTextureProviderSnapshot?

    init(resources: [String: ScenePreparedDynamicImageResource], proceduralSolidTexture: MTLTexture?) {
        self.resources = resources
        proceduralSolid = proceduralSolidTexture.map {
            let size = CGSize(width: $0.width, height: $0.height)
            return SceneTextureCandidate(
                texture: $0, identity: .builtIn(name: "solid-layer-white"), generation: .immutable(revision: 1),
                purpose: .premultipliedColor, content: .color(.resolved(.premultipliedAlpha)),
                physicalSize: size, mappedSize: size, uvTransform: .identity, sampling: .directImageFallback)
        }
    }

    func snapshot(
        topology: SceneScriptLayerTopologySnapshot
    ) -> SceneDynamicImageTextureProviderSnapshot {
        if cachedRevision == topology.topologyRevision, let cachedSnapshot {
            return cachedSnapshot
        }
        var layerSources: [Int: SceneLayerSourcePublication] = [:]
        var pending: Set<Int> = []
        var videos: [Int: [Float]] = [:]
        for layer in topology.dynamicLayers where layer.isImageRenderable && layer.puppetMeshPath == nil {
            let candidate: SceneTextureCandidate?
            switch layer.imagePath.flatMap({ resources[$0.lowercased()]?.product }) {
            case .image(let image):
                candidate = image
            case .video:
                videos[layer.id] = layer.renderSizeWH
                continue
            case nil:
                candidate = layer.proceduralSolidSource == .neutral ? proceduralSolid : nil
            }
            guard let candidate,
                  let layerSource = SceneLayerSourcePublication(
                    layerID: layer.id,
                    publication: .init(
                        requestIdentity: .layerSource(layer.id),
                        candidate: candidate,
                        contentGeneration: 1
                    ),
                    renderSizeWH: layer.renderSizeWH
                  ) else {
                pending.insert(layer.id)
                continue
            }
            layerSources[layer.id] = layerSource
        }
        let snapshot = SceneDynamicImageTextureProviderSnapshot(
            layerSources: layerSources,
            pendingLayerSourceIDs: pending,
            videoLayerRenderSizesWH: videos
        )
        cachedRevision = topology.topologyRevision
        cachedSnapshot = snapshot
        return snapshot
    }
}

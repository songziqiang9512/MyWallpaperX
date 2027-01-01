import Foundation

nonisolated struct SceneDynamicTextSignature: Equatable, Sendable {
    let content: String
    let fontPath: String?
    let pointSize: Float
    let colorRGB: [Float]
    let maxWidth: Float
    var horizontalAlignment: String? = nil
    var backgroundColorRGB: [Float]? = nil
}

nonisolated final class SceneDynamicTextGenerationState {
    nonisolated struct RenderRequest: Equatable, Sendable {
        let layerID: Int
        let signature: SceneDynamicTextSignature
        let generation: UInt64
    }

    nonisolated struct RenderCompletion: Equatable, Sendable {
        let accepted: Bool
        let next: RenderRequest?
    }

    // Confinement follows the owning Store lock, not individual requests.
    nonisolated private final class Layer {
        var requested: SceneDynamicTextSignature
        var generation: UInt64 = 0
        var readyGeneration: UInt64?
        var renderingGeneration: UInt64?

        init(requested: SceneDynamicTextSignature, generation: UInt64 = 0,
             renderingGeneration: UInt64? = nil) {
            self.requested = requested
            self.generation = generation
            self.renderingGeneration = renderingGeneration
        }
    }

    private var layers: [Int: Layer] = [:]
    private var lastIssuedGeneration: UInt64 = 0

    private func issueGeneration() -> UInt64? {
        guard lastIssuedGeneration < .max else { return nil }
        lastIssuedGeneration += 1
        return lastIssuedGeneration
    }

    func registerInitial(
        layerID: Int,
        signature: SceneDynamicTextSignature,
        isReady: Bool
    ) {
        let layer = Layer(requested: signature)
        if isReady { layer.readyGeneration = 0 }
        layers[layerID] = layer
    }

    func registerDynamic(
        layerID: Int,
        signature: SceneDynamicTextSignature
    ) -> RenderRequest? {
        guard layers[layerID] == nil, let generation = issueGeneration() else { return nil }
        layers[layerID] = Layer(requested: signature, generation: generation, renderingGeneration: generation)
        return .init(layerID: layerID, signature: signature, generation: generation)
    }

    func unregister(layerID: Int) {
        layers.removeValue(forKey: layerID)
    }

    /// One raster can run per layer. Its successor uses the most recent
    /// signature that arrived in the meantime, not each intermediate frame.
    func schedule(layerID: Int, signature: SceneDynamicTextSignature) -> RenderRequest? {
        guard let layer = layers[layerID] else {
            return registerDynamic(layerID: layerID, signature: signature)
        }
        guard layer.requested != signature, let generation = issueGeneration() else { return nil }
        layer.requested = signature
        layer.generation = generation
        guard layer.renderingGeneration == nil else { return nil }
        layer.renderingGeneration = generation
        return .init(layerID: layerID, signature: signature, generation: generation)
    }

    func finish(_ request: RenderRequest, succeeded: Bool) -> RenderCompletion {
        guard let layer = layers[request.layerID], layer.renderingGeneration == request.generation else {
            return .init(accepted: false, next: nil)
        }
        // A completed in-flight image is newer than the last ready image
        // even when a later request is queued. Publishing it prevents starvation.
        let accepted = succeeded && request.generation > (layer.readyGeneration ?? 0)
        if accepted { layer.readyGeneration = request.generation }
        let next: RenderRequest?
        if layer.generation != request.generation {
            layer.renderingGeneration = layer.generation
            next = .init(layerID: request.layerID, signature: layer.requested, generation: layer.generation)
        } else {
            layer.renderingGeneration = nil
            next = nil
        }
        return .init(accepted: accepted, next: next)
    }

    func readyGeneration(layerID: Int) -> UInt64? {
        layers[layerID]?.readyGeneration
    }

    func isRendering(_ request: RenderRequest) -> Bool {
        layers[request.layerID]?.renderingGeneration == request.generation
    }

    func reset() {
        // A retired worker may still complete. Tokens never repeat.
        layers.removeAll()
    }
}

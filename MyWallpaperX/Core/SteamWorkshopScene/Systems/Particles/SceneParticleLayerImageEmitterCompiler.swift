import Foundation
import Metal

nonisolated enum SceneParticleLayerImageEmitterCompiler {
    nonisolated static func compile(
        descriptor: SceneRenderDescriptor,
        destroyedAuthoredLayerIDs: Set<Int> = [],
        sourceForLayerID: (Int) -> (texture: MTLTexture, isAnimated: Bool)?
    ) -> SceneParticleLayerImageEmitterCompilation {
        var layersByID: [Int: SceneRenderDescriptor.Layer]?
        var maps: [Int: SceneParticleLayerImageEmissionMap] = [:]
        // All admitted consumers of one static provider use its same size and
        // texture. Cache negative readback results within this preparation too.
        var providerMaps: [Int: SceneParticleLayerImageEmissionMap?] = [:]
#if DEBUG
        var diagnostics: [SceneParticleRuntimeDiagnostic] = []
#endif
        for layer in descriptor.layers where layer.contentKind == "particle"
            && !destroyedAuthoredLayerIDs.contains(layer.id) {
            guard let dependency = layer.authoredDependencies.first(where: {
                $0.type == "emitterimage"
            }) else { continue }
#if DEBUG
            let path = layer.particlePath ?? ""
            func reject(_ detail: String) {
                diagnostics.append(.init(
                    kind: .layerImageEmitterUnsupported,
                    layerID: layer.id,
                    particlePath: path,
                    detail: detail
                ))
            }
#endif
            guard layer.authoredDependencies.count == 1,
                  layer.dependencyLayerIDs.isEmpty, dependency.index == 0 else {
#if DEBUG
                reject("unsupportedDependencyProfile")
#endif
                continue
            }
            guard supportsStaticConsumer(layer) else {
#if DEBUG
                reject("dynamicConsumer")
#endif
                continue
            }
            if layersByID == nil {
                layersByID = Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) })
            }
            let providerID = dependency.layerID
            guard let provider = layersByID?[providerID] else {
#if DEBUG
                reject("missingSourceLayer:\(providerID)")
#endif
                continue
            }
            let staticSource = supportsStaticSource(provider)
            let source = staticSource ? sourceForLayerID(providerID) : nil
            guard staticSource, source?.isAnimated != true else {
#if DEBUG
                reject("dynamicOrEffectfulSource:\(providerID)")
#endif
                continue
            }
            guard staticTransformMatches(layer, provider) else {
#if DEBUG
                reject("transformMismatch:\(providerID)")
#endif
                continue
            }
            guard let size = vector2(provider.sizeWH), let source else {
#if DEBUG
                reject("missingSourceTextureOrSize:\(providerID)")
#endif
                continue
            }
            let map: SceneParticleLayerImageEmissionMap?
            if let cached = providerMaps[providerID] {
                map = cached
            } else {
                map = SceneParticleLayerImageEmissionMap(texture: source.texture, sourceSize: size)
                providerMaps.updateValue(map, forKey: providerID)
            }
            guard let map else {
#if DEBUG
                reject("unsupportedOrEmptyEmissionBitmap:\(providerID)")
#endif
                continue
            }
            maps[layer.id] = map
        }
        var result = SceneParticleLayerImageEmitterCompilation(mapsByLayerID: maps)
#if DEBUG
        result.diagnostics = diagnostics
#endif
        return result
    }

    private nonisolated static func supportsStaticSource(
        _ layer: SceneRenderDescriptor.Layer
    ) -> Bool {
        layer.contentKind == "image"
            && layer.imagePath != nil
            && (layer.imageAlignment?.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? "center") == "center"
            && layer.effects.isEmpty
            && layer.timelines.isEmpty && layer.timelineDiagnostics.isEmpty
            && layer.particleTimelines.isEmpty && layer.particleTimelineDiagnostics.isEmpty
            && (layer.scriptBindings?.isEmpty ?? true)
            && (layer.textureAnimationScripts?.isEmpty ?? true)
            && !layer.hasInlineScript
            && layer.puppetMeshPath == nil && layer.text == nil
    }

    private nonisolated static func supportsStaticConsumer(
        _ layer: SceneRenderDescriptor.Layer
    ) -> Bool {
        layer.timelines.isEmpty && layer.timelineDiagnostics.isEmpty
            && (layer.scriptBindings?.isEmpty ?? true) && !layer.hasInlineScript
    }

    private nonisolated static func staticTransformMatches(
        _ consumer: SceneRenderDescriptor.Layer,
        _ provider: SceneRenderDescriptor.Layer
    ) -> Bool {
        consumer.parentID == provider.parentID
            && vector3(consumer.originXYZ, fallback: .zero)
                == vector3(provider.originXYZ, fallback: .zero)
            && vector3(consumer.scaleXYZ, fallback: SIMD3(repeating: 1))
                == vector3(provider.scaleXYZ, fallback: SIMD3(repeating: 1))
            && vector3(consumer.anglesXYZ, fallback: .zero)
                == vector3(provider.anglesXYZ, fallback: .zero)
            && vector2(consumer.parallaxDepthXY, fallback: .zero)
                == vector2(provider.parallaxDepthXY, fallback: .zero)
    }

    private nonisolated static func vector2(_ values: [Float]?) -> SIMD2<Double>? {
        guard let values, values.count >= 2 else { return nil }
        let value = SIMD2(Double(values[0]), Double(values[1]))
        return value.x.isFinite && value.y.isFinite ? value : nil
    }

    private nonisolated static func vector2(
        _ values: [Float]?, fallback: SIMD2<Double>
    ) -> SIMD2<Double> {
        vector2(values) ?? fallback
    }

    private nonisolated static func vector3(
        _ values: [Float]?, fallback: SIMD3<Double>
    ) -> SIMD3<Double> {
        guard let values, values.count >= 3 else { return fallback }
        let value = SIMD3(Double(values[0]), Double(values[1]), Double(values[2]))
        return value.x.isFinite && value.y.isFinite && value.z.isFinite ? value : fallback
    }
}

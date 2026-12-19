import Foundation
import simd

nonisolated extension SceneMetalRenderer {
    func particlePointerLocalPositions<Demands: Collection>(
        frameContext: SceneFrameContext,
        cameraFrame: SceneParticleCameraFrame,
        frameProjection: SceneMetalRendererFrameWorldProjection,
        demands: Demands
    ) -> [Int: SIMD3<Double>] where Demands.Element == Int {
        guard frameContext.pointer.isInside, !demands.isEmpty else { return [:] }
        let viewportSize = frameContext.screenSize
        let configuration = parallaxConfiguration(
            cameraFrame: cameraFrame,

            viewportSize: viewportSize,
            cameraProperties: frameContext.cameraProperties,
            allowsMouseParallax: frameContext.allowsMouseParallax
        )
        return Dictionary(uniqueKeysWithValues: demands.compactMap { layerID in
            guard let layer = frameProjection.layersByID[layerID] else { return nil }
            guard layer.contentKind == "particle" else { return nil }
            let model = particleModelMatrix(
                for: layer,
                worldFramesByLayerID: frameProjection.worldFrames,
                parallaxMouseNormalized: frameContext.cameraParallaxPosition,
                configuration: configuration
            )
            let mvp = cameraFrame.orthographicViewProjection * model
            guard let position = SceneParticlePointerProjection.localPosition(
                mouseNormalized: frameContext.pointer.current,
                isInside: frameContext.pointer.isInside,
                modelViewProjection: mvp
            ) else { return nil }
            return (layer.id, position)
        })
    }
}

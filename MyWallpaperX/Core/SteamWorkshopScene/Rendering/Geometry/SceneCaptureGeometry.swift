import CoreGraphics
import simd

nonisolated struct SceneCaptureGeometry {
    let sourceUV: SceneTextureUVTransform
    let outputMVP: simd_float4x4
    let pixelSize: CGSize
    /// Present only when the emitted card retains an authored world plane.
    /// Canonical fullscreen raster geometry cannot supply one by inversion.
    var outputUnitModelMatrix: simd_float4x4? = nil
    /// Non-affine mapping of a childless card back to the current main texture.
    var sourceProjection: simd_float4x4? = nil

    /// The caller supplies the output matrix after the actual enclosing pass's
    /// raster transform, and that attachment's pixel extent, not the graph size.
    /// This qualifies geometry only; shader/source and attachment contracts stay
    /// with their existing preparation and compositor owners.
    nonisolated func sourceMatchesOutputPixels(
        rasterOutputMVP: simd_float4x4,
        viewportSize: CGSize
    ) -> Bool {
        guard viewportSize.width.isFinite, viewportSize.width > 0,
              viewportSize.height.isFinite, viewportSize.height > 0,
              sourceUV.origin.x.isFinite, sourceUV.origin.y.isFinite,
              sourceUV.xAxis.x.isFinite, sourceUV.xAxis.y.isFinite,
              sourceUV.yAxis.x.isFinite, sourceUV.yAxis.y.isFinite,
              rasterOutputMVP.columns.0.w == 0,
              rasterOutputMVP.columns.1.w == 0,
              rasterOutputMVP.columns.3.w != 0 else { return false }
        for column in 0..<4 {
            for row in 0..<4 where !rasterOutputMVP[column][row].isFinite { return false }
        }
        // A fixed fraction of a target pixel never grows with an offscreen UV.
        // Double comparison retains small disagreements between large Float
        // coordinates; Float checks also reject arithmetic the GPU cannot hold.
        let maximumPixelError = 1.0 / 16.0
        for uv in [SIMD2<Float>(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)] {
            let local = SIMD4<Float>(uv.x - 0.5, 0.5 - uv.y, 0, 1)
            let clip = rasterOutputMVP * local
            let sampled = sourceUV.origin + sourceUV.xAxis * uv.x + sourceUV.yAxis * uv.y
            guard clip.x.isFinite, clip.y.isFinite, clip.z.isFinite, clip.w.isFinite,
                  (clip.x / clip.w).isFinite, (clip.y / clip.w).isFinite,
                  sampled.x.isFinite, sampled.y.isFinite else { return false }
            let x = Double(rasterOutputMVP.columns.0.x) * Double(local.x)
                + Double(rasterOutputMVP.columns.1.x) * Double(local.y)
                + Double(rasterOutputMVP.columns.3.x)
            let y = Double(rasterOutputMVP.columns.0.y) * Double(local.x)
                + Double(rasterOutputMVP.columns.1.y) * Double(local.y)
                + Double(rasterOutputMVP.columns.3.y)
            let w = Double(rasterOutputMVP.columns.3.w)
            let outputUV = SIMD2((x / w + 1) * 0.5, (1 - y / w) * 0.5)
            let inputUV = SIMD2(Double(sourceUV.origin.x), Double(sourceUV.origin.y))
                + SIMD2(Double(sourceUV.xAxis.x), Double(sourceUV.xAxis.y)) * Double(uv.x)
                + SIMD2(Double(sourceUV.yAxis.x), Double(sourceUV.yAxis.y)) * Double(uv.y)
            let error = (inputUV - outputUV)
                * SIMD2(Double(viewportSize.width), Double(viewportSize.height))
            guard error.x.isFinite, error.y.isFinite,
                  abs(error.x) <= maximumPixelError,
                  abs(error.y) <= maximumPixelError else { return false }
        }
        return true
    }
}

/// One composition source's attachment coordinates. World placement remains
/// canonical; only raster writes and reads of this attachment use this map.
nonisolated struct SceneCompositionSourceGeometry {
    let pixelSize: CGSize
    let worldClipToSourceClip: simd_float4x4
    let worldModelViewProjection: simd_float4x4

    init?(authoredRenderSizeWH: [Float]?, worldMVP: simd_float4x4) {
        guard let extent = SceneLayerEffectSourceExtent.resolve(
            publishedRenderSizeWH: nil,
            authoredRenderSizeWH: authoredRenderSizeWH,
            candidateMappedSize: nil
        ), Int(exactly: extent.pixelSize.width.rounded(.up)) != nil,
           Int(exactly: extent.pixelSize.height.rounded(.up)) != nil,
           let mapping = Self.rasterProjection(
               worldMVP: worldMVP, unitToRasterClip: SceneMatrix.scale(SIMD3(2, 2, 0))
           ) else { return nil }
        pixelSize = extent.pixelSize
        worldClipToSourceClip = mapping
        worldModelViewProjection = worldMVP
    }

    static func sourceCard(
        authoredFromRenderWorld: simd_float4x4,
        unitModel: simd_float4x4,
        sceneViewProjection: simd_float4x4,
        authoredEyePosition: SIMD3<Float>,
        sourceUV: SceneTextureUVTransform,
        physicalSize: CGSize
    ) -> (
        model: simd_float4x4, viewProjection: simd_float4x4,
        normalModel: simd_float3x3, eyePosition: SIMD3<Float>, rasterProjection: simd_float4x4
    )? {
        // The published UV rectangle can cover only part of the source attachment.
        // Its center and half extents are in physical NDC, with Y increasing up.
        let half = SIMD2(sourceUV.xAxis.x, sourceUV.yAxis.y)
        let center = SIMD2(2 * sourceUV.origin.x + half.x - 1,
                           1 - 2 * sourceUV.origin.y - half.y)
        let pixelSize = SIMD2(Float(physicalSize.width), Float(physicalSize.height))
        let pixelToUnit = SceneMatrix.translation(SIMD3(-center / (2 * half), 0))
            * SceneMatrix.scale(SIMD3(1 / (half * pixelSize), 1))
        let unitToRasterClip = SceneMatrix.translation(SIMD3(center, 0))
            * SceneMatrix.scale(SIMD3(2 * half, 0))
        guard let rasterProjection = rasterProjection(
            worldMVP: sceneViewProjection * unitModel, unitToRasterClip: unitToRasterClip
        ) else { return nil }

        let model = authoredFromRenderWorld * unitModel * pixelToUnit
        // Normals and positions use the same authored pixel basis. The UV
        // rectangle's offset contributes only to the position translation.
        let linear = simd_double3x3(columns: (
            SIMD3(Double(model.columns.0.x), Double(model.columns.0.y), Double(model.columns.0.z)),
            SIMD3(Double(model.columns.1.x), Double(model.columns.1.y), Double(model.columns.1.z)),
            SIMD3(Double(model.columns.2.x), Double(model.columns.2.y), Double(model.columns.2.z))
        ))
        let normal = simd_transpose(simd_inverse(linear))
        let normalModel = simd_float3x3(SIMD3<Float>(normal.columns.0),
            SIMD3<Float>(normal.columns.1), SIMD3<Float>(normal.columns.2))
        for column in 0..<3 {
            for row in 0..<3 where !normalModel[column][row].isFinite { return nil }
        }
        return (model,
                sceneViewProjection * simd_inverse(authoredFromRenderWorld),
                normalModel, authoredEyePosition, rasterProjection)
    }

    private static func rasterProjection(
        worldMVP: simd_float4x4, unitToRasterClip: simd_float4x4
    ) -> simd_float4x4? {
        // The admitted source is a 2D plane. Invert its XYW mapping, rather
        // than assigning a child's unrelated world Z to the source's depth.
        let plane = simd_float4x4(columns: (
            SIMD4(worldMVP.columns.0.x, worldMVP.columns.0.y, 0, worldMVP.columns.0.w),
            SIMD4(worldMVP.columns.1.x, worldMVP.columns.1.y, 0, worldMVP.columns.1.w),
            SIMD4(0, 0, 1, 0),
            SIMD4(worldMVP.columns.3.x, worldMVP.columns.3.y, 0, worldMVP.columns.3.w)
        ))
        guard let inverse = SceneLayerCursorGeometry.inverseModelViewProjection(plane) else {
            return nil
        }
        let mapping = unitToRasterClip * inverse
        // Finite authored scales can leave a finite inverse whose conversion
        // from unit-local to clip overflows Float. Reject before GPU upload.
        for column in 0..<4 {
            for row in 0..<4 where !mapping[column][row].isFinite { return nil }
        }
        return mapping
    }

    func rasterModelViewProjection(_ worldMVP: simd_float4x4) -> simd_float4x4 {
        worldClipToSourceClip * worldMVP
    }
}

/// The semantic pixel extent of one layer-local effect source. This is kept
/// separate from the Metal texture allocation: padded TEX resources can have
/// a square physical texture while the authored layer and mapped image are a
/// wide or narrow logical surface.
nonisolated struct SceneLayerEffectSourceExtent: Equatable {
    let pixelSize: CGSize

    init?(pixelSize: CGSize) {
        guard pixelSize.width.isFinite, pixelSize.width > 0,
              pixelSize.height.isFinite, pixelSize.height > 0 else {
            return nil
        }
        self.pixelSize = pixelSize
    }

    static func resolve(
        publishedRenderSizeWH: [Float]?,
        authoredRenderSizeWH: [Float]?,
        candidateMappedSize: CGSize?
    ) -> SceneLayerEffectSourceExtent? {
        if let publishedRenderSizeWH {
            return extent(renderSizeWH: publishedRenderSizeWH)
        }
        if let authoredRenderSizeWH {
            return extent(renderSizeWH: authoredRenderSizeWH)
        }
        guard let candidateMappedSize else { return nil }
        return SceneLayerEffectSourceExtent(pixelSize: candidateMappedSize)
    }

    func placementSize(worldExtent: SIMD2<Float>) -> CGSize {
        func quantizedUp(_ value: Float) -> CGFloat {
            guard value.isFinite, value > 0 else { return 0 }
            let quantum: CGFloat = 128
            return (CGFloat(value) / quantum).rounded(.up) * quantum
        }
        return CGSize(width: max(pixelSize.width, quantizedUp(worldExtent.x)),
                      height: max(pixelSize.height, quantizedUp(worldExtent.y)))
    }

    /// A solid's authored local size supplies the minimum source allocation,
    /// independently of its display transform. Callers may use a projected
    /// fallback only when the authored size is absent; an explicit invalid
    /// size returning nil must remain rejected.
    static func resolveSolid(
        authoredRenderSizeWH: [Float]?
    ) -> SceneLayerEffectSourceExtent? {
        guard let authoredRenderSizeWH, authoredRenderSizeWH.count == 2,
              authoredRenderSizeWH[0].isFinite, authoredRenderSizeWH[0] >= 0,
              authoredRenderSizeWH[1].isFinite, authoredRenderSizeWH[1] >= 0 else {
            return nil
        }
        let width = max(1, ceil(CGFloat(authoredRenderSizeWH[0])))
        let height = max(1, ceil(CGFloat(authoredRenderSizeWH[1])))
        guard Int(exactly: width) != nil, Int(exactly: height) != nil else {
            return nil
        }
        return SceneLayerEffectSourceExtent(pixelSize: CGSize(width: width, height: height))
    }

    private static func extent(
        renderSizeWH: [Float]
    ) -> SceneLayerEffectSourceExtent? {
        guard renderSizeWH.count == 2 else { return nil }
        return SceneLayerEffectSourceExtent(pixelSize: CGSize(
            width: CGFloat(renderSizeWH[0]),
            height: CGFloat(renderSizeWH[1])
        ))
    }
}

nonisolated enum SceneCaptureGeometryResolver {
    nonisolated static func projectedPixelSize(
        layerMVP: simd_float4x4,
        viewportSize: CGSize
    ) -> CGSize? {
        guard viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > 0, viewportSize.height > 0,
              let topLeft = sourceUV(position: SIMD2(-0.5, 0.5), mvp: layerMVP),
              let topRight = sourceUV(position: SIMD2(0.5, 0.5), mvp: layerMVP),
              let bottomLeft = sourceUV(position: SIMD2(-0.5, -0.5), mvp: layerMVP),
              let bottomRight = sourceUV(position: SIMD2(0.5, -0.5), mvp: layerMVP) else {
            return nil
        }
        return projectedPixelSize(topLeft, topRight, bottomLeft, bottomRight, viewportSize: viewportSize)
    }

    private nonisolated static func projectedPixelSize(
        _ topLeft: SIMD2<Float>, _ topRight: SIMD2<Float>,
        _ bottomLeft: SIMD2<Float>, _ bottomRight: SIMD2<Float>, viewportSize: CGSize
    ) -> CGSize? {
        let minX = min(min(topLeft.x, topRight.x), min(bottomLeft.x, bottomRight.x))
        let maxX = max(max(topLeft.x, topRight.x), max(bottomLeft.x, bottomRight.x))
        let minY = min(min(topLeft.y, topRight.y), min(bottomLeft.y, bottomRight.y))
        let maxY = max(max(topLeft.y, topRight.y), max(bottomLeft.y, bottomRight.y))
        let width = max(1, ceil(CGFloat(maxX - minX) * viewportSize.width))
        let height = max(1, ceil(CGFloat(maxY - minY) * viewportSize.height))
        // Finite projected corners can still produce an overflowing pixel
        // extent. Request construction converts these values to Int before
        // the existing texture budget is applied; reject before that cast.
        guard Int(exactly: width) != nil, Int(exactly: height) != nil else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    nonisolated static func resolve(
        kind: SceneUtilityLayer.Kind,
        layerMVP: simd_float4x4,
        viewportSize: CGSize,
        captureMVP: simd_float4x4? = nil,
        compositionSourceMemberLayerIDs: [Int]? = nil,
        authoredRenderSizeWH: [Float]? = nil,
        localCompositionSourceExtent: CGSize? = nil,
        usesMaterialSource: Bool = false,
        outputUnitModelMatrix: simd_float4x4? = nil
    ) -> SceneCaptureGeometry? {
        guard viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > 0, viewportSize.height > 0 else {
            return nil
        }
        if usesMaterialSource {
            guard kind == .composition,
                  compositionSourceMemberLayerIDs?.isEmpty != false,
                  let extent = SceneLayerEffectSourceExtent.resolve(
                    publishedRenderSizeWH: nil,
                    authoredRenderSizeWH: authoredRenderSizeWH,
                    candidateMappedSize: nil
                  ), Int(exactly: extent.pixelSize.width.rounded(.up)) != nil,
                     Int(exactly: extent.pixelSize.height.rounded(.up)) != nil else { return nil }
            return .init(sourceUV: .identity, outputMVP: layerMVP, pixelSize: extent.pixelSize,
                         outputUnitModelMatrix: outputUnitModelMatrix)
        }
        if kind != .fullscreen, compositionSourceMemberLayerIDs?.isEmpty == false,
           let localCompositionSourceExtent {
            return SceneCaptureGeometry(sourceUV: .identity, outputMVP: layerMVP,
                                        pixelSize: localCompositionSourceExtent,
                                        outputUnitModelMatrix: outputUnitModelMatrix)
        }
        // Legacy members already occupy enclosing viewport coordinates. Empty
        // transparent inputs instead retain the utility's authored local quad.
        if kind == .fullscreen || compositionSourceMemberLayerIDs?.isEmpty == false {
            return SceneCaptureGeometry(
                sourceUV: .identity,
                outputMVP: fullTargetMVP,
                pixelSize: viewportSize
            )
        }

        let sourceMVP = captureMVP ?? layerMVP
        guard let topLeft = sourceUV(position: SIMD2(-0.5, 0.5), mvp: sourceMVP),
              let topRight = sourceUV(position: SIMD2(0.5, 0.5), mvp: sourceMVP),
              let bottomLeft = sourceUV(position: SIMD2(-0.5, -0.5), mvp: sourceMVP) else {
            return nil
        }
        let localComposition = kind == .composition && compositionSourceMemberLayerIDs == nil
        let isAffine = sourceMVP.columns.0.w == 0 && sourceMVP.columns.1.w == 0
        let pixelSize: CGSize
        if compositionSourceMemberLayerIDs?.isEmpty == true,
           let authoredRenderSizeWH {
            // Transparent procedural input has authored local pixels, not
            // the aspect of its projected screen footprint.
            guard let extent = SceneLayerEffectSourceExtent.resolve(
                publishedRenderSizeWH: nil, authoredRenderSizeWH: authoredRenderSizeWH,
                candidateMappedSize: nil
            ), Int(exactly: extent.pixelSize.width.rounded(.up)) != nil,
               Int(exactly: extent.pixelSize.height.rounded(.up)) != nil else { return nil }
            pixelSize = extent.pixelSize
        } else if localComposition && isAffine {
            // An affine background copy preserves the quad's local pixel axes.
            // Screen AABB sizing would exchange them under a quarter turn.
            let viewport = SIMD2(Double(viewportSize.width), Double(viewportSize.height))
            let xAxis = SIMD2(Double(topRight.x) - Double(topLeft.x),
                              Double(topRight.y) - Double(topLeft.y)) * viewport
            let yAxis = SIMD2(Double(bottomLeft.x) - Double(topLeft.x),
                              Double(bottomLeft.y) - Double(topLeft.y)) * viewport
            let width = max(1, ceil(CGFloat(simd_length(xAxis))))
            let height = max(1, ceil(CGFloat(simd_length(yAxis))))
            guard Int(exactly: width) != nil, Int(exactly: height) != nil else { return nil }
            pixelSize = CGSize(width: width, height: height)
        } else {
            guard let bottomRight = sourceUV(position: SIMD2(0.5, -0.5), mvp: sourceMVP),
                  let projected = projectedPixelSize(
                    topLeft, topRight, bottomLeft, bottomRight, viewportSize: viewportSize
                  ) else { return nil }
            pixelSize = projected
        }

        return SceneCaptureGeometry(
            sourceUV: SceneTextureUVTransform(
                origin: topLeft,
                xAxis: topRight - topLeft,
                yAxis: bottomLeft - topLeft
            ),
            outputMVP: layerMVP,
            pixelSize: pixelSize,
            outputUnitModelMatrix: outputUnitModelMatrix,
            sourceProjection: localComposition && !isAffine ? sourceMVP : nil
        )
    }

    nonisolated static func isAxisAlignedFullViewportCoverage(
        layerMVP: simd_float4x4,
        viewportSize: CGSize
    ) -> Bool {
        guard viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > 0, viewportSize.height > 0,
              let topLeft = sourceUV(position: SIMD2(-0.5, 0.5), mvp: layerMVP),
              let topRight = sourceUV(position: SIMD2(0.5, 0.5), mvp: layerMVP),
              let bottomLeft = sourceUV(position: SIMD2(-0.5, -0.5), mvp: layerMVP),
              let bottomRight = sourceUV(position: SIMD2(0.5, -0.5), mvp: layerMVP)
        else { return false }

        let tolerance: Float = 0.000_1
        guard abs(topLeft.y - topRight.y) <= tolerance,
              abs(bottomLeft.y - bottomRight.y) <= tolerance,
              abs(topLeft.x - bottomLeft.x) <= tolerance,
              abs(topRight.x - bottomRight.x) <= tolerance else {
            return false
        }
        let minX = min(topLeft.x, topRight.x, bottomLeft.x, bottomRight.x)
        let maxX = max(topLeft.x, topRight.x, bottomLeft.x, bottomRight.x)
        let minY = min(topLeft.y, topRight.y, bottomLeft.y, bottomRight.y)
        let maxY = max(topLeft.y, topRight.y, bottomLeft.y, bottomRight.y)
        return minX <= tolerance && maxX >= 1 - tolerance
            && minY <= tolerance && maxY >= 1 - tolerance
    }

    nonisolated private static func sourceUV(
        position: SIMD2<Float>,
        mvp: simd_float4x4
    ) -> SIMD2<Float>? {
        let clip = mvp * SIMD4(position.x, position.y, 0, 1)
        guard clip.w.isFinite, abs(clip.w) > 1e-8 else { return nil }
        let ndc = SIMD2(clip.x / clip.w, clip.y / clip.w)
        guard ndc.x.isFinite, ndc.y.isFinite else { return nil }
        return SIMD2((ndc.x + 1) * 0.5, (1 - ndc.y) * 0.5)
    }

    nonisolated private static let fullTargetMVP = SceneMatrix.scale(SIMD3<Float>(2, 2, 1))
}

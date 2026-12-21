import CoreGraphics
import simd


nonisolated extension SceneMetalRenderer {
    nonisolated struct DirectDrawFrameTargetGeometry {
        let outputModelViewProjection: simd_float4x4
        let pixelSize: CGSize
        let authoredDomain: SceneDirectDrawOutputGeometry.Resolved?
    }

    /// Resolve the authored numeric producers before target allocation. The
    /// returned geometry is carried through this frame, never reconstructed by
    /// the graph executor or the terminal texture compositor.
    func prepareDirectDrawFrameTargetGeometry(
        contract: SceneResolvedMaterialFrameInputContract,
        snapshot: SceneDynamicSnapshot,
        canvasSize: SIMD2<Float>,
        squareUnitModelMatrix: simd_float4x4,
        viewProjection: simd_float4x4,
        viewportSize: CGSize
    ) -> DirectDrawFrameTargetGeometry? {
        guard case .authoredCanvasDirectDraw = contract.emittedOutputGeometrySource else { return nil }
        let domain: SceneDirectDrawOutputGeometry.Resolved?
        if let binding = contract.directDrawGeometry {
            guard let resolved = preparedDirectDrawDomain(
                binding, snapshot: snapshot, canvasSize: canvasSize,
                squareUnitModelMatrix: squareUnitModelMatrix, viewProjection: viewProjection
            ) else { return nil }
            domain = resolved
        } else {
            domain = nil
        }
        let outputMVP = domain?.outputModelViewProjection ?? viewProjection * squareUnitModelMatrix
        guard let pixelSize = SceneCaptureGeometryResolver.projectedPixelSize(
            layerMVP: outputMVP, viewportSize: viewportSize
        ) else { return nil }
        return .init(outputModelViewProjection: outputMVP, pixelSize: pixelSize, authoredDomain: domain)
    }

    private func preparedDirectDrawDomain(
        _ binding: SceneResolvedMaterialFrameInputContract.DirectDrawGeometryBinding,
        snapshot: SceneDynamicSnapshot,
        canvasSize: SIMD2<Float>,
        squareUnitModelMatrix: simd_float4x4,
        viewProjection: simd_float4x4
    ) -> SceneDirectDrawOutputGeometry.Resolved? {
        let points = binding.pointBindings
        guard points.count == 4,
              let p0 = SceneResolvedMaterialProgram.resolvePreparedPoint(points[0], snapshot: snapshot),
              let p1 = SceneResolvedMaterialProgram.resolvePreparedPoint(points[1], snapshot: snapshot),
              let p2 = SceneResolvedMaterialProgram.resolvePreparedPoint(points[2], snapshot: snapshot),
              let p3 = SceneResolvedMaterialProgram.resolvePreparedPoint(points[3], snapshot: snapshot) else { return nil }
        return SceneDirectDrawOutputGeometry.resolve(
            coordinates: .init(p0: p0, p1: p1, p2: p2, p3: p3),
            canvasSize: canvasSize, squareUnitModelMatrix: squareUnitModelMatrix,
            viewProjection: viewProjection, frameIndex: snapshot.frameIndex,
            generation: snapshot.generation
        )
    }
}

import CoreGraphics
import simd

/// Source-less quads use equal world units on both texture axes. The authored
/// canvas height sets their unit extent; layer scale and shader control points
/// remain responsible for the author's shape. Canvas aspect must not stretch it.
nonisolated enum SceneDirectDrawOutputGeometry {
    nonisolated struct Resolved {
        let frameIndex: UInt64
        let generation: UInt64
        let coordinates: SceneShaderQuadCoordinates
        let vertexInputSize: CGSize
        /// Original H-square basis for authored effect-model uniforms.
        let squareUnitModelMatrix: simd_float4x4
        let squareModelViewProjection: simd_float4x4
        let captureModelViewProjection: simd_float4x4
        let outputModelViewProjection: simd_float4x4
    }

    static func resolve(
        coordinates: SceneShaderQuadCoordinates,
        canvasSize: SIMD2<Float>,
        squareUnitModelMatrix: simd_float4x4,
        viewProjection: simd_float4x4,
        frameIndex: UInt64,
        generation: UInt64
    ) -> Resolved? {
        guard let extent = baseExtent(canvasSize: canvasSize) else { return nil }
        let (p0, p1, p2, p3) = (coordinates.p0, coordinates.p1, coordinates.p2, coordinates.p3)
        guard p0.allFinite, p1.allFinite, p2.allFinite, p3.allFinite else { return nil }
        // Keep the strict winding and authored order without staging a point array.
        let winding = turn(p0, p1, p2)
        guard winding.isFinite, winding != 0,
              hasSameWinding(turn(p1, p2, p3), as: winding),
              hasSameWinding(turn(p2, p3, p0), as: winding),
              hasSameWinding(turn(p3, p0, p1), as: winding) else { return nil }
        let (minimum, maximum) = bounds(p0, p1, p2, p3)
        let domainSize = maximum - minimum
        let center = minimum + domainSize * 0.5
        let rawSize = extent * domainSize
        let rawCenter = SIMD2((center.x - 0.5) * extent.x, (0.5 - center.y) * extent.y)
        guard rawSize.x.isFinite, rawSize.y.isFinite,
              rawSize.x > 0, rawSize.y > 0,
              rawCenter.x.isFinite, rawCenter.y.isFinite else { return nil }
        let capture = SceneMatrix.scale(SIMD3(2 / rawSize.x, 2 / rawSize.y, 1))
            * SceneMatrix.translation(SIMD3(-rawCenter.x, -rawCenter.y, 0))
        let outputModel = squareUnitModelMatrix
            * SceneMatrix.translation(SIMD3(center.x - 0.5, 0.5 - center.y, 0))
            * SceneMatrix.scale(SIMD3(domainSize.x, domainSize.y, 1))
        let squareMVP = viewProjection * squareUnitModelMatrix
        let outputMVP = viewProjection * outputModel
        guard isFinite(capture), isFinite(squareUnitModelMatrix),
              isFinite(squareMVP), isFinite(outputMVP) else { return nil }
        return .init(
            frameIndex: frameIndex, generation: generation, coordinates: coordinates,
            vertexInputSize: CGSize(width: CGFloat(extent.x), height: CGFloat(extent.y)),
            squareUnitModelMatrix: squareUnitModelMatrix,
            squareModelViewProjection: squareMVP,
            captureModelViewProjection: capture,
            outputModelViewProjection: outputMVP
        )
    }

    static func baseExtent(canvasSize: SIMD2<Float>) -> SIMD2<Float>? {
        guard canvasSize.x.isFinite, canvasSize.y.isFinite,
              canvasSize.x > 0, canvasSize.y > 0 else { return nil }
        return SIMD2(repeating: canvasSize.y)
    }

    static func modelMatrix(
        worldFrame: simd_float4x4,
        parallaxOffset: SIMD2<Float>,
        canvasSize: SIMD2<Float>
    ) -> simd_float4x4? {
        guard let extent = baseExtent(canvasSize: canvasSize),
              isFinite(worldFrame),
              parallaxOffset.x.isFinite, parallaxOffset.y.isFinite else {
            return nil
        }
        return SceneMatrix.translation(SIMD3(parallaxOffset.x, parallaxOffset.y, 0))
            * worldFrame
            * SceneMatrix.scale(SIMD3(extent.x, -extent.y, 1))
    }

    private static func turn(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Double {
        (Double(b.x) - Double(a.x)) * (Double(c.y) - Double(b.y))
            - (Double(b.y) - Double(a.y)) * (Double(c.x) - Double(b.x))
    }

    private static func hasSameWinding(_ turn: Double, as winding: Double) -> Bool {
        turn.isFinite && turn != 0 && (turn > 0) == (winding > 0)
    }

    private static func bounds(
        _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>
    ) -> (minimum: SIMD2<Float>, maximum: SIMD2<Float>) {
        // Replace only on strict comparison. Equal Float bounds retain the
        // first coordinate's bits (including a signed zero) in vertex order.
        var minimum = a, maximum = a
        minimum.replace(with: b, where: b .< minimum)
        maximum.replace(with: b, where: b .> maximum)
        minimum.replace(with: c, where: c .< minimum)
        maximum.replace(with: c, where: c .> maximum)
        minimum.replace(with: d, where: d .< minimum)
        maximum.replace(with: d, where: d .> maximum)
        return (minimum, maximum)
    }

    private static func isFinite(_ matrix: simd_float4x4) -> Bool {
        matrix.columns.0.allFinite && matrix.columns.1.allFinite
            && matrix.columns.2.allFinite && matrix.columns.3.allFinite
    }
}

nonisolated private extension SIMD2 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite }
}

nonisolated private extension SIMD4 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite && w.isFinite }
}

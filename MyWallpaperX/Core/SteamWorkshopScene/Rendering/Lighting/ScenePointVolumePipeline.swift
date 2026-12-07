import Foundation
import Metal
import simd

nonisolated final class ScenePointVolumePipeline {
    nonisolated struct Camera {
        let originAndNear: SIMD4<Float>
        let forwardAndFar: SIMD4<Float>
        let horizontal: SIMD4<Float>
        let vertical: SIMD4<Float>
        var depthOrigin = SIMD2<UInt32>.zero

        var isOrthographic: Bool { horizontal.w != 0 }

        init(orthographicViewProjection: simd_float4x4) {
            let world = simd_inverse(orthographicViewProjection)
            let start = world.columns.3
            let depth = world.columns.2
            let length = simd_length(SIMD3(depth.x, depth.y, depth.z))
            originAndNear = SIMD4(start.x, start.y, start.z, 0)
            forwardAndFar = SIMD4(depth.x / length, depth.y / length, depth.z / length, length)
            horizontal = SIMD4(world.columns.0.x, world.columns.0.y, world.columns.0.z, 1)
            vertical = world.columns.1
        }

        init(origin: SIMD3<Float>, near: Float, forward: SIMD3<Float>, far: Float,
             horizontal: SIMD3<Float>, vertical: SIMD3<Float>) {
            originAndNear = SIMD4(origin, near)
            forwardAndFar = SIMD4(forward, far)
            self.horizontal = SIMD4(horizontal, 0)
            self.vertical = SIMD4(vertical, 0)
        }
    }

    nonisolated fileprivate struct Light {
        var centerAndRadius: SIMD4<Float>
        var radianceAndExponent: SIMD4<Float>
    }

    nonisolated struct PreparedDraw {
        fileprivate let lights: [Light]
        fileprivate let camera: Camera
        let scissor: MTLScissorRect?
        let usesOnlyAnalyticIntegration: Bool
    }

    nonisolated struct DepthFootprint {
        let width: Int
        let height: Int
        let viewport: MTLViewport?

        var origin: SIMD2<UInt32> {
            guard let viewport else { return .zero }
            return SIMD2(UInt32(-viewport.originX), UInt32(-viewport.originY))
        }

        init(coverage: MTLScissorRect?, extent: (width: Int, height: Int)) {
            func bucket(_ size: Int, limit: Int) -> Int {
                let exponent = Int.bitWidth - (size - 1).leadingZeroBitCount
                return min(limit, 1 << max(5, exponent))
            }

            if let coverage {
                let width = bucket(coverage.width, limit: extent.width)
                let height = bucket(coverage.height, limit: extent.height)
                if width * height <= extent.width * extent.height / 2 {
                    self.width = width
                    self.height = height
                    // Translate the original pixel grid into the smaller attachment.
                    viewport = MTLViewport(originX: -Double(coverage.x), originY: -Double(coverage.y),
                        width: Double(extent.width), height: Double(extent.height), znear: 0, zfar: 1)
                    return
                }
            }
            width = extent.width
            height = extent.height
            viewport = nil
        }
    }

    nonisolated private struct ScreenProjection {
        let origin: SIMD3<Double>
        let right: SIMD3<Double>
        let up: SIMD3<Double>
        let forward: SIMD3<Double>
        let depthScale: Double
        let near: Double
        let far: Double
        let rayMagnitude: Double
        let isOrthographic: Bool

        init?(_ camera: Camera) {
            origin = Self.xyz(camera.originAndNear)
            let horizontal = Self.xyz(camera.horizontal)
            let vertical = Self.xyz(camera.vertical)
            let front = Self.xyz(camera.forwardAndFar)
            // Reciprocal basis of the actual Metal ray F + ndc.x * H + ndc.y * V.
            let rightNormal = simd_cross(vertical, front)
            let determinant = simd_dot(horizontal, rightNormal)
            guard determinant.isFinite, determinant != 0 else { return nil }
            right = rightNormal / determinant
            up = simd_cross(front, horizontal) / determinant
            let depthAxis = simd_cross(horizontal, vertical) / determinant
            forward = depthAxis
            depthScale = simd_length(depthAxis)
            near = Double(camera.originAndNear.w)
            far = Double(camera.forwardAndFar.w)
            isOrthographic = camera.isOrthographic
            rayMagnitude = max(Self.magnitude(origin),
                (isOrthographic ? 1 : near) * (simd_length(horizontal) + simd_length(vertical) + simd_length(front)))
        }

        func bounds(of light: Light, in frame: SIMD4<Int>) -> SIMD4<Int>? {
            let center = Self.xyz(light.centerAndRadius)
            let delta = center - origin
            // The shader constructs the near point and subtracts the center in Float.
            let radius = Double(light.centerAndRadius.w)
                + max(rayMagnitude, Self.magnitude(center)) * (16 * Double(Float.ulpOfOne))
            let z = simd_dot(delta, forward)
            let depthRadius = radius * depthScale
            if z + depthRadius < near || z - depthRadius > far { return nil }
            guard isOrthographic || z - depthRadius > near else { return frame }

            func limits(_ axis: SIMD3<Double>) -> SIMD2<Double> {
                let center = simd_dot(delta, axis)
                if isOrthographic {
                    let extent = radius * simd_length(axis)
                    return SIMD2(center - extent, center + extent)
                }
                let radiusSquared = radius * radius
                let a = (z - depthRadius) * (z + depthRadius)
                let b = center * z - radiusSquared * simd_dot(axis, forward)
                let c = center * center - radiusSquared * simd_dot(axis, axis)
                let root = sqrt(b * b - a * c)
                return SIMD2((b - root) / a, (b + root) / a)
            }
            let x = limits(right)
            let y = limits(up)
            guard x.x.isFinite, x.y.isFinite, y.x.isFinite, y.y.isFinite else { return frame }
            let halfWidth = Double(frame.z) * 0.5
            let halfHeight = Double(frame.w) * 0.5
            // Outward rounding with one guard pixel, in Metal's Y-down viewport.
            func clamp(_ pixel: Double, limit: Int) -> Int {
                Int(max(0, min(Double(limit), pixel)))
            }
            let left = clamp(floor((1 + x.x) * halfWidth) - 1, limit: frame.z)
            let right = clamp(ceil((1 + x.y) * halfWidth) + 1, limit: frame.z)
            let top = clamp(floor((1 - y.y) * halfHeight) - 1, limit: frame.w)
            let bottom = clamp(ceil((1 - y.x) * halfHeight) + 1, limit: frame.w)
            return left < right && top < bottom ? SIMD4(left, top, right, bottom) : nil
        }

        private static func xyz(_ value: SIMD4<Float>) -> SIMD3<Double> {
            SIMD3(Double(value.x), Double(value.y), Double(value.z))
        }

        private static func magnitude(_ value: SIMD3<Double>) -> Double {
            max(abs(value.x), abs(value.y), abs(value.z))
        }
    }

    private let state: MTLRenderPipelineState
    let quadraturePointCount: Int

    init?(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat,
          usesSixPointQuadrature: Bool = false, usesDepth: Bool = true) {
        let constants = MTLFunctionConstantValues()
        var sixPoint = usesSixPointQuadrature
        var cameraDepth = usesDepth
        constants.setConstantValue(&sixPoint, type: .bool, index: 0)
        constants.setConstantValue(&cameraDepth, type: .bool, index: 1)
        guard let vertex = library.makeFunction(name: "scenePointVolumeVertex"),
              let fragment = try? library.makeFunction(name: "scenePointVolumeFragment", constantValues: constants)
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        quadraturePointCount = usesSixPointQuadrature ? 6 : 4
#if DEBUG
        descriptor.label = usesSixPointQuadrature ? "Scene point volume GL6" : "Scene point volume GL4"
#endif
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = pixelFormat
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .zero
        color.destinationAlphaBlendFactor = .one
        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }
        self.state = state
    }

    static func prepare(
        lights: [SceneLightSnapshot.Point],
        camera: Camera,
        viewport: (width: Int, height: Int),
        clipsScreenCoverage: Bool = true
    ) -> PreparedDraw? {
        let frame = SIMD4(0, 0, viewport.width, viewport.height)
        let projection = clipsScreenCoverage ? ScreenProjection(camera) : nil
        var bounds = SIMD4(frame.z, frame.w, 0, 0)
        var usesOnlyAnalyticIntegration = true
        let packed: [Light] = lights.compactMap { light in
            guard let volume = light.volume else { return nil }
            let power = Double(light.intensity) * Double(volume.density) * 0.05
            let radiance = SIMD3<Float>(SIMD3<Double>(light.color) * power)
            guard radiance.x.isFinite, radiance.y.isFinite, radiance.z.isFinite, radiance != .zero
            else { return nil }
            let packed = Light(centerAndRadius: SIMD4(light.position, light.radius),
                         radianceAndExponent: SIMD4(radiance, volume.exponent))
            if let projection {
                if bounds != frame || (usesOnlyAnalyticIntegration && volume.exponent != 0),
                   let rect = projection.bounds(of: packed, in: frame) {
                    bounds = SIMD4(min(bounds.x, rect.x), min(bounds.y, rect.y),
                                   max(bounds.z, rect.z), max(bounds.w, rect.w))
                    usesOnlyAnalyticIntegration = usesOnlyAnalyticIntegration && volume.exponent == 0
                }
            } else {
                usesOnlyAnalyticIntegration = usesOnlyAnalyticIntegration && volume.exponent == 0
            }
            return packed
        }
        guard !packed.isEmpty else { return nil }
        let scissor: MTLScissorRect?
        if projection == nil || bounds == frame {
            scissor = nil
        } else {
            guard bounds.x < bounds.z, bounds.y < bounds.w else { return nil }
            scissor = .init(x: bounds.x, y: bounds.y, width: bounds.z - bounds.x, height: bounds.w - bounds.y)
        }
        return .init(lights: packed, camera: camera, scissor: scissor,
                     usesOnlyAnalyticIntegration: usesOnlyAnalyticIntegration)
    }

    func draw(_ prepared: PreparedDraw, depth: MTLTexture? = nil, depthOrigin: SIMD2<UInt32> = .zero,
              encoder: MTLRenderCommandEncoder) {
        var camera = prepared.camera
        camera.depthOrigin = depthOrigin
        var count = UInt32(prepared.lights.count)
        encoder.setRenderPipelineState(state)
        encoder.setCullMode(.none)
        if let scissor = prepared.scissor { encoder.setScissorRect(scissor) }
        encoder.setFragmentBytes(prepared.lights, length: prepared.lights.count * MemoryLayout<Light>.stride, index: 0)
        encoder.setFragmentBytes(&camera, length: MemoryLayout<Camera>.stride, index: 1)
        encoder.setFragmentBytes(&count, length: MemoryLayout<UInt32>.stride, index: 2)
        if let depth { encoder.setFragmentTexture(depth, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
#if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
        ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: false)
#endif
    }
}

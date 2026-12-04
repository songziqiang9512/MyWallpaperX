import Foundation
import Metal
import simd

// The probe does not reserve composition targets.
final class SceneGraphRenderTargetResidencyPin { func release() {} }

@main enum ScenePointVolumeChecks {
    static let side = 65
    static let background = MTLClearColorMake(0.0625, 0.125, 0.1875, 0.375)

    static func point(
        _ position: SIMD3<Float>, radius: Float, color: SIMD3<Float> = SIMD3(1, 0, 0),
        intensity: Float = 3, volume: ScenePointLightDefinition.Volume? = .init(density: 1, exponent: 2)
    ) -> SceneLightSnapshot.Point {
        .init(position: position, color: color, intensity: intensity, radius: radius, volume: volume)
    }

    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            print("{\"metalUnavailable\":true}")
            return
        }
        let library = try device.makeLibrary(URL: URL(fileURLWithPath: "default.metallib"))
        let modelPipeline = SceneStaticModelPipeline(device: device, preparesCameraDepth: true, preparesShadows: false)!
        // A scaled copy at each distance keeps the same projected upper-half footprint.
        let vertices = [SIMD3<Float>(-0.5, 0.04, -1), SIMD3(0.5, 0.04, -1),
                        SIMD3(-0.5, 0.5, -1), SIMD3(0.5, 0.5, -1)].map { position in
            SceneMdlStaticModel.Vertex(position: position, normal: SIMD3(0, 0, 1),
                tangent: SIMD4(1, 0, 0, 1), uv: .zero)
        }
        let mesh = modelPipeline.makeMesh(model: SceneStaticModelFixture.model(
            vertices: vertices, indices: [0, 1, 2, 1, 3, 2]))!
        let angledVertices = [SIMD3<Float>(-0.6, 0.28, -0.04), SIMD3(1.9, 0.44, -1.02),
            SIMD3(-0.47, -0.30, -0.20), SIMD3(2.1, -0.5, -1.47)].map {
            SceneMdlStaticModel.Vertex(position: $0, normal: SIMD3(0, 0, 1),
                tangent: SIMD4(1, 0, 0, 1), uv: .zero)
        }
        let angledMesh = modelPipeline.makeMesh(model: SceneStaticModelFixture.model(
            vertices: angledVertices, indices: [0, 2, 1, 1, 2, 3]))!

        func render(
            _ lights: [SceneLightSnapshot.Point], planes: [Float] = [],
            planeDepthTests: [Bool] = [],
            frontFacing: MTLWinding = .counterClockwise, cullMode: MTLCullMode = .none,
            near: Float = 0.25, far: Float = 20,
            format: MTLPixelFormat = .bgra8Unorm, pipeline: ScenePointVolumePipeline,
            clipsScreenCoverage: Bool = false, wholeFrame: Bool = false,
            width: Int = side, height: Int = side, cameraOverride: ScenePointVolumePipeline.Camera? = nil,
            cropDepth: Bool = false, angledOccluder: Bool = false
        ) -> [String: Any] {
            let command = queue.makeCommandBuffer()!
            let camera = cameraOverride ?? ScenePointVolumePipeline.Camera(origin: .zero, near: near,
                forward: SIMD3(0, 0, -1), far: far, horizontal: SIMD3(1, 0, 0), vertical: SIMD3(0, 1, 0))
            let extent = (width: width, height: height)
            let prepared = ScenePointVolumePipeline.prepare(lights: lights, camera: camera,
                viewport: extent, clipsScreenCoverage: clipsScreenCoverage)
            let footprint = ScenePointVolumePipeline.DepthFootprint(
                coverage: cropDepth ? prepared?.scissor : nil, extent: extent)
            let outputDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            outputDescriptor.storageMode = .shared
            outputDescriptor.usage = .renderTarget
            let target = device.makeTexture(descriptor: outputDescriptor)!
            var depth: MTLTexture?
            if !camera.isOrthographic {
                let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .depth32Float, width: footprint.width, height: footprint.height, mipmapped: false)
                depthDescriptor.storageMode = .private
                depthDescriptor.usage = [.shaderRead, .renderTarget]
                depth = device.makeTexture(descriptor: depthDescriptor)!
                let depthPass = MTLRenderPassDescriptor()
                depthPass.depthAttachment.texture = depth
                depthPass.depthAttachment.loadAction = .clear
                depthPass.depthAttachment.clearDepth = 0
                depthPass.depthAttachment.storeAction = .store
                let writer = command.makeRenderCommandEncoder(descriptor: depthPass)!
                if let viewport = footprint.viewport { writer.setViewport(viewport) }
                let projection = SceneMatrix.reversingDepth(SceneMatrix.perspectiveRHMetal(
                    fovYRadians: .pi / 2, aspect: Float(width) / Float(height), near: near, far: far))
                for (index, distance) in planes.enumerated() {
                    precondition(modelPipeline.drawCameraDepth(mesh: angledOccluder ? angledMesh : mesh,
                        modelToClip: projection * SceneMatrix.scale(SIMD3(repeating: distance)),
                        frontFacing: frontFacing, cullMode: cullMode,
                        testsDepth: planeDepthTests.indices.contains(index) ? planeDepthTests[index] : true,
                        encoder: writer))
                }
                writer.endEncoding()
            }

            let pass = SceneMainPassEncoder(commandBuffer: command, target: target,
                clearColor: background, clearEnabled: true)
            if let prepared {
                pipeline.draw(prepared, depth: depth, depthOrigin: footprint.origin, encoder: pass.encoder()!)
            }
            precondition(pass.finishEnsuringClear())
            command.commit()
            command.waitUntilCompleted()
            precondition(command.status == .completed && command.error == nil,
                "point volume Metal command failed: \(String(describing: command.error))")
            var result: [String: Any] = ["encoded": prepared != nil,
                    "center": pixel(target, x: 32, y: 32),
                    "covered": pixel(target, x: 32, y: 28),
                    "uncovered": pixel(target, x: 32, y: 36),
                    "shoulder": pixel(target, x: 40, y: 32),
                    "outside": pixel(target, x: 49, y: 32)]
            if let prepared { result["analyticOnly"] = prepared.usesOnlyAnalyticIntegration }
            if wholeFrame {
                let bytesPerRow = width * (format == .rgba16Float ? 8 : 4)
                var pixels = Data(count: bytesPerRow * height)
                pixels.withUnsafeMutableBytes {
                    target.getBytes($0.baseAddress!, bytesPerRow: bytesPerRow,
                        from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                }
                result["pixels"] = pixels
                result["depthBytes"] = depth?.allocatedSize ?? 0
                result["depthExtent"] = depth.map { [$0.width, $0.height] } ?? []
                result["depthOrigin"] = [footprint.origin.x, footprint.origin.y]
                result["rect"] = prepared.map { draw -> [Int] in
                    guard let scissor = draw.scissor else { return [0, 0, width, height] }
                    return [scissor.x, scissor.y, scissor.width, scissor.height]
                } ?? []
            }
            return result
        }

        let ldr = ScenePointVolumePipeline(device: device, library: library, pixelFormat: .bgra8Unorm)!
        let hdr = ScenePointVolumePipeline(device: device, library: library, pixelFormat: .rgba16Float)!
        let preciseHDR = ScenePointVolumePipeline(device: device, library: library, pixelFormat: .rgba16Float,
            usesSixPointQuadrature: true)!
        let position = SIMD3<Float>(0, 0, -5)
        let red = point(position, radius: 1.75)
        let green = point(position, radius: 1.75, color: SIMD3(0, 1, 0))
        var result = [
            "background": render([], pipeline: ldr),
            "red": render([red], pipeline: ldr),
            "highFarNearRatio": render([red], near: 0.01, far: 1_000_000, pipeline: ldr),
            "nearPlane": render([red], planes: [2], pipeline: ldr),
            "throughVolume": render([red], planes: [5], pipeline: ldr),
            "farPlane": render([red], planes: [8], pipeline: ldr),
            "nearThenFar": render([red], planes: [2, 8], pipeline: ldr),
            "farThenNear": render([red], planes: [8, 2], pipeline: ldr),
            "nearThenFarNoTest": render([red], planes: [2, 8], planeDepthTests: [true, false], pipeline: ldr),
            "farThenNearNoTest": render([red], planes: [8, 2], planeDepthTests: [true, false], pipeline: ldr),
            "counterClockwise": render([red], planes: [2], cullMode: .back, pipeline: ldr),
            "clockwise": render([red], planes: [2], frontFacing: .clockwise, cullMode: .back, pipeline: ldr),
            "cameraInside": render([point(SIMD3(0, 0, -0.7), radius: 2)], pipeline: ldr),
            "pastFarPlane": render([point(SIMD3(0, 0, -24), radius: 1.75)], pipeline: ldr),
            "surfaceOnly": render([point(position, radius: 1.75, volume: nil)], pipeline: ldr),
            "zeroIntensity": render([point(position, radius: 1.75, intensity: 0)], pipeline: ldr),
            "zeroDensity": render([point(position, radius: 1.75, volume: .init(density: 0, exponent: 2))], pipeline: ldr),
            "lowerExponent": render([point(position, radius: 1.75, volume: .init(density: 1, exponent: 0))], pipeline: ldr),
            "twoLights": render([red, green], pipeline: ldr),
            "hdrUniformDensity": render([point(position, radius: 1.75, intensity: 8,
                volume: .init(density: 1, exponent: 0))], format: .rgba16Float, pipeline: hdr),
            "hdrHighExponent": render([point(position, radius: 1.75, intensity: 8,
                volume: .init(density: 1, exponent: 10))], format: .rgba16Float, pipeline: hdr),
        ]
        let canvas = ScenePointVolumePipeline(device: device, library: library,
            pixelFormat: .rgba16Float, usesSixPointQuadrature: true, usesDepth: false)!
        let canvasCamera = ScenePointVolumePipeline.Camera(orthographicViewProjection:
            SceneMatrix.ortho(left: -4, right: 4, bottom: -3, top: 3, near: 0.25, far: 20))
        let canvasLight = point(SIMD3(1, 0, -5), radius: 1, intensity: 20,
            volume: .init(density: 1, exponent: 0))
        let canvasFull = render([canvasLight], format: .rgba16Float, pipeline: canvas,
            wholeFrame: true, cameraOverride: canvasCamera)
        let canvasClipped = render([canvasLight], format: .rgba16Float, pipeline: canvas,
            clipsScreenCoverage: true, wholeFrame: true, cameraOverride: canvasCamera)
        let farCutCamera = ScenePointVolumePipeline.Camera(orthographicViewProjection:
            SceneMatrix.ortho(left: -4, right: 4, bottom: -3, top: 3, near: 0.25, far: 5))
        let nearCutCamera = ScenePointVolumePipeline.Camera(orthographicViewProjection:
            SceneMatrix.ortho(left: -4, right: 4, bottom: -3, top: 3, near: 5, far: 20))
        let cuts = [farCutCamera, nearCutCamera].map { camera in
            render([canvasLight], format: .rgba16Float, pipeline: canvas,
                clipsScreenCoverage: true, cameraOverride: camera)["shoulder"]!
        }
        let clippedAway = point(SIMD3(1, 0, -25), radius: 1)
        let outside = render([clippedAway], format: .rgba16Float, pipeline: canvas,
            clipsScreenCoverage: true, cameraOverride: canvasCamera)
        result["canvas"] = [
            "sameRGBA": canvasFull["pixels"] as! Data == canvasClipped["pixels"] as! Data,
            "depthBytes": canvasClipped["depthBytes"]!,
            "rect": canvasClipped["rect"]!,
            "lightCenter": canvasClipped["shoulder"]!,
            "cuts": cuts,
            "outsideEncoded": outside["encoded"]!,
            "edge": canvasClipped["center"]!,
            "background": canvasClipped["outside"]!,
        ]
        let fullAnalytic = point(SIMD3(0, 0, -0.5), radius: 2, volume: .init(density: 1, exponent: 0))
        let clippedNumeric = point(SIMD3(0, 0, -28), radius: 1.75)
        result["analyticOnlyFull"] = render([fullAnalytic], pipeline: ldr, clipsScreenCoverage: true)
        result["analyticOnlyWithClippedNumeric"] =
            render([fullAnalytic, clippedNumeric], pipeline: ldr, clipsScreenCoverage: true)
        result["analyticWithVisibleNumeric"] =
            render([fullAnalytic, red], pipeline: ldr, clipsScreenCoverage: true)
        let partialFar = 5 + 0.65 * 1.75 * sqrt(Float(1 - 0.05 * 0.05))
        let precisionProbes: [(String, Float, SIMD3<Float>, Float)] = [
            ("center-16", 16, position, 20),
            ("center-32", 32, position, 20),
            ("partial-10", 10, SIMD3(0.0875, 0, -5), partialFar),
        ]
        for (name, exponent, center, far) in precisionProbes {
            let light = point(center, radius: 1.75, intensity: 20,
                volume: .init(density: 1, exponent: exponent))
            for (order, pipeline) in [(4, hdr), (6, preciseHDR)] {
                result["GL\(order)-\(name)"] = render([light], far: far, format: .rgba16Float,
                    pipeline: pipeline, clipsScreenCoverage: true)
            }
        }

        let uniform = point(position, radius: 1.75, intensity: 20, volume: .init(density: 1, exponent: 0))
        let uniformFour = render([uniform], format: .rgba16Float, pipeline: hdr, wholeFrame: true)
        let uniformSix = render([uniform], format: .rgba16Float, pipeline: preciseHDR, wholeFrame: true)
        result["quadratureUniform"] = ["encoded": uniformFour["encoded"] as! Bool && uniformSix["encoded"] as! Bool,
            "sameRGBA": uniformFour["pixels"] as! Data == uniformSix["pixels"] as! Data]
        for (order, pipeline) in [(4, hdr), (6, preciseHDR)] {
            result["GL\(order)-model-depth"] = render([red], planes: [2], format: .rgba16Float,
                pipeline: pipeline, clipsScreenCoverage: true)
        }
        let probes: [(String, [SceneLightSnapshot.Point], [Float], Bool)] = [
            ("occluded", [red], [2], false),
            ("through", [red], [5], false),
            ("partial-far", [point(SIMD3(1, 0, -20), radius: 1.75)], [], false),
            ("off-axis", [point(SIMD3(2.4, 1.2, -5), radius: 0.8)], [], false),
            ("viewport-edge", [point(SIMD3(4.8, 0.7, -5), radius: 0.9)], [], false),
            ("inside", [point(SIMD3(0, 0, -0.7), radius: 2)], [], false),
            ("cross-near", [point(SIMD3(0.15, 0.04, -0.35), radius: 0.2)], [], false),
            ("before-near", [point(SIMD3(0, 0, -0.12), radius: 0.03)], [], false),
            ("behind-far", [point(SIMD3(0, 0, -24), radius: 1.75)], [], false),
            ("axis-miss", [point(SIMD3(8, 0.1, -5), radius: 0.2)], [], false),
            ("overlap", [red, point(SIMD3(0.45, 0.1, -5), radius: 1.75, color: SIMD3(0, 1, 0))], [], true),
            ("disjoint", [point(SIMD3(-2, 0.8, -5), radius: 0.6),
                          point(SIMD3(2, -0.7, -5), radius: 0.6, color: SIMD3(0, 1, 0))], [], false),
        ]
        let emptySDR = render([], pipeline: ldr, wholeFrame: true)["pixels"] as! Data
        let emptyHDR = render([], format: .rgba16Float, pipeline: hdr, wholeFrame: true)["pixels"] as! Data
        for (name, lights, planes, useHDR) in probes {
            let format: MTLPixelFormat = useHDR ? .rgba16Float : .bgra8Unorm
            let pipeline = useHDR ? hdr : ldr
            let full = render(lights, planes: planes, format: format, pipeline: pipeline, wholeFrame: true)
            let scissored = render(lights, planes: planes, format: format, pipeline: pipeline,
                clipsScreenCoverage: true, wholeFrame: true)
            let original = full["pixels"] as! Data
            let narrowed = scissored["pixels"] as! Data
            let croppedDepth = render(lights, planes: planes, format: format, pipeline: pipeline,
                clipsScreenCoverage: true, wholeFrame: true, cropDepth: true)
            result["bounds-\(name)"] = ["sameRGBA": original == narrowed,
                "sameCroppedRGBA": narrowed == croppedDepth["pixels"] as! Data,
                "visible": original != (useHDR ? emptyHDR : emptySDR),
                "fullEncoded": full["encoded"]!, "encoded": scissored["encoded"]!, "rect": scissored["rect"]!]
        }
        let shifted = SIMD3<Float>(21, -12, 5)
        let rotated = ScenePointVolumePipeline.Camera(origin: shifted, near: 0.25,
            forward: SIMD3(1, 0, 0), far: 20, horizontal: SIMD3(0, 0, 1.4), vertical: SIMD3(0, 1, 0))
        let lamp = point(shifted + SIMD3(5, -0.3, 2), radius: 0.67)
        let rotatedFull = render([lamp], pipeline: ldr, wholeFrame: true, width: 91, cameraOverride: rotated)
        let rotatedScissor = render([lamp], pipeline: ldr, clipsScreenCoverage: true,
            wholeFrame: true, width: 91, cameraOverride: rotated)
        let normalBytes = rotatedFull["pixels"] as! Data
        result["bounds-rotated-nonsquare"] = [
            "sameRGBA": normalBytes == (rotatedScissor["pixels"] as! Data),
            "visible": normalBytes != (render([], pipeline: ldr, wholeFrame: true, width: 91)["pixels"] as! Data),
            "fullEncoded": rotatedFull["encoded"]!,
            "encoded": rotatedScissor["encoded"]!,
            "rect": rotatedScissor["rect"]!,
        ]
        let black = point(.zero, radius: 80, color: .zero)
        for (name, format, pipeline) in [("sdr", MTLPixelFormat.bgra8Unorm, ldr), ("hdr", .rgba16Float, preciseHDR)] {
            let empty = render([], format: format, pipeline: pipeline,
                clipsScreenCoverage: true, wholeFrame: true)
            let dark = render([black], format: format, pipeline: pipeline,
                clipsScreenCoverage: true, wholeFrame: true)
            let narrow = point(SIMD3(0.2, 0.1, -8), radius: 0.9)
            let control = render([narrow], planes: [2, 5], format: format, pipeline: pipeline,
                clipsScreenCoverage: true, wholeFrame: true, width: 300, height: 192, cropDepth: true)
            let mixed = render([narrow, black], planes: [2, 5], format: format, pipeline: pipeline,
                clipsScreenCoverage: true, wholeFrame: true, width: 300, height: 192, cropDepth: true)
            result["zeroRadiance-\(name)"] = [
                "noDraw": dark["encoded"] as? Bool == false,
                "sameBackground": dark["pixels"] as! Data == empty["pixels"] as! Data,
                "sameMixedRGBA": mixed["pixels"] as! Data == control["pixels"] as! Data,
                "sameDepthExtent": mixed["depthExtent"] as! [Int] == control["depthExtent"] as! [Int],
                "hasNarrowDraw": mixed["encoded"] as? Bool == true && (mixed["depthBytes"] as! Int) < 300 * 192 * 4,
            ]
        }
        let depthCases: [(String, SceneLightSnapshot.Point, [Float], Int, Int)] = [
            ("tilted", point(SIMD3(1, 0.45, -4), radius: 1.5), [2, 5], 257, 193),
            ("near-clip", point(SIMD3(0.39, -0.22, -1.25), radius: 0.3), [0.32, 2], 257, 193),
            ("edge", point(SIMD3(4.8, 0.7, -5), radius: 0.9), [1, 2], 127, 71),
            ("inside", point(SIMD3(0, 0, -0.7), radius: 2), [2, 5], 91, 65),
            ("native-extent", point(SIMD3(0.2, 0.1, -8), radius: 0.9), [2, 5], 3024, 1964),
        ]
        for (name, light, planes, width, height) in depthCases {
            let paired = [false, true].map { cropped in
                render([light], planes: planes, planeDepthTests: [true, false],
                    format: .rgba16Float, pipeline: preciseHDR, clipsScreenCoverage: true, wholeFrame: true,
                    width: width, height: height, cropDepth: cropped, angledOccluder: true)
            }
            let unblocked = render([light], format: .rgba16Float, pipeline: preciseHDR,
                clipsScreenCoverage: true, wholeFrame: true, width: width, height: height)
            let cropped = paired[1]["pixels"] as! Data
            result["depth-\(name)"] = [
                "sameRGBA": cropped == paired[0]["pixels"] as! Data,
                "hasRealOcclusion": cropped != unblocked["pixels"] as! Data,
                "allocations": paired.map { $0["depthBytes"]! },
                "extent": paired[1]["depthExtent"]!, "origin": paired[1]["depthOrigin"]!,
                "rect": paired[1]["rect"]!,
            ]
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }

    static func pixel(_ target: MTLTexture, x: Int, y: Int) -> [Float] {
        let region = MTLRegionMake2D(x, y, 1, 1)
        if target.pixelFormat == .rgba16Float {
            var values = [UInt16](repeating: 0, count: 4)
            target.getBytes(&values, bytesPerRow: 8, from: region, mipmapLevel: 0)
            return values.map { Float(Float16(bitPattern: $0)) }
        }
        var bgra = [UInt8](repeating: 0, count: 4)
        target.getBytes(&bgra, bytesPerRow: 4, from: region, mipmapLevel: 0)
        return [bgra[2], bgra[1], bgra[0], bgra[3]].map { Float($0) / 255 }
    }
}

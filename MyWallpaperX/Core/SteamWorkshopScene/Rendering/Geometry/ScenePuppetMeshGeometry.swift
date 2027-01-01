import Metal
import simd

/// Per-layer/surface GPU storage. CPU pose preparation publishes immutable
/// vertices; clipping reads exactly the bytes selected for this publication.
nonisolated final class ScenePuppetMeshGeometry {
    nonisolated struct Output {
        let product: SceneGeometryProduct
        let geometry: ScenePuppetMeshGeometry
        let vertexCount: Int
        let triangleCount: Int
    }

    nonisolated struct Outcome {
        let geometryProduct: SceneGeometryProduct?
        let allowsMissingMeshTextureProduct: Bool
        let message: String
    }

    nonisolated enum Failure: Error, CustomStringConvertible {
        case degenerateLayerSize
        case resourceAllocationFailed

        nonisolated var description: String {
            switch self {
            case .degenerateLayerSize: return "degenerate layer size"
            case .resourceAllocationFailed: return "Metal geometry resource allocation failed"
            }
        }
    }

    nonisolated private struct ImageSubmission {
        var revision: UInt64?
        var nextVertexBufferIndex = 0
    }

    nonisolated private final class ImageGeometry {
        let mesh: SceneMdlPuppetMesh
        let vertexBuffers: [MTLBuffer]
        let indexBuffer: MTLBuffer
        let renderPipelineState: MTLRenderPipelineState
        let clipping: ScenePuppetClipping?
        let submissions: SceneSourceUpdateStateFIFO<ImageSubmission>?
        var cullsBackFaces = false
        var bindVertices: MTLBuffer?
        var palettes: [MTLBuffer] = []
        var preparedVertexBufferIndex: Int?
        weak var publicationCommandBuffer: MTLCommandBuffer?
        var vertexCoverageVaries = false
        var backgroundBounds: SIMD4<Float>?

        init(mesh: SceneMdlPuppetMesh, vertexBuffers: [MTLBuffer], indexBuffer: MTLBuffer,
             renderPipelineState: MTLRenderPipelineState, clipping: ScenePuppetClipping?,
             animated: Bool) {
            self.mesh = mesh
            self.vertexBuffers = vertexBuffers
            self.indexBuffer = indexBuffer
            self.renderPipelineState = renderPipelineState
            self.clipping = clipping
            submissions = animated ? SceneSourceUpdateStateFIFO(initial: ImageSubmission()) : nil
            preparedVertexBufferIndex = animated ? nil : 0
        }

        func drawMesh(_ encoder: MTLRenderCommandEncoder, bufferIndex: Int) {
            encoder.setVertexBuffer(vertexBuffers[bufferIndex], offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indices.count,
                indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
#if DEBUG
            SceneGPUStageTimestampHook.drew(encoder)
            ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: true)
#endif
        }
    }

    nonisolated private final class DirectModelGeometry {
        let stream: SceneStaticModelVertexStream
        weak var publicationCommandBuffer: MTLCommandBuffer?
        var binding: SceneStaticModelVertexStream.Binding?
#if DEBUG
        let bindMesh: SceneStaticModelMesh
        let selection: ScenePuppetAnimationSelection
#endif

        init(stream: SceneStaticModelVertexStream, mesh: SceneStaticModelMesh,
             selection: ScenePuppetAnimationSelection) {
            self.stream = stream
#if DEBUG
            bindMesh = mesh
            self.selection = selection
#endif
        }
    }

    nonisolated private enum Geometry {
        case image(ImageGeometry)
        case direct(DirectModelGeometry)
    }

    private let layerID: Int
    private let geometry: Geometry
#if DEBUG
    private let boneEvidence = ScenePuppetBoneEvidence()
    private var recordedWorldDraw = false
#endif

    private init(layerID: Int, geometry: Geometry) {
        self.layerID = layerID
        self.geometry = geometry
    }

    static func prepare(
        layerID: Int,
        mesh: SceneMdlPuppetMesh,
        atlasTexture: MTLTexture,
        layerWidth: Float,
        layerHeight: Float,
        device: MTLDevice,
        pipeline: SceneImageLayerPipeline,
        clipping: ScenePuppetClipping? = nil,
        animated: Bool = false,
        tracksBackgroundBounds: Bool = false,
        skin: ScenePuppetAnimationEvaluator? = nil, cullsBackFaces: Bool = false
    ) -> Result<Output, Failure> {
        guard layerWidth.isFinite, layerHeight.isFinite,
              layerWidth >= 1, layerHeight >= 1 else {
            return .failure(.degenerateLayerSize)
        }
        var indices = mesh.indices
        guard let indexBuffer = device.makeSceneBuffer(
            bytes: &indices, length: indices.count * MemoryLayout<UInt16>.stride
        ) else { return .failure(.resourceAllocationFailed) }
        let byteCount = mesh.vertices.count * MemoryLayout<SceneQuadVertex>.stride
        let vertexBuffers: [MTLBuffer]
        var backgroundBounds: SIMD4<Float>?
        if animated {
            vertexBuffers = (0..<3).compactMap { _ in
                device.makeSceneBuffer(length: byteCount, options: .storageModeShared)
            }
            guard vertexBuffers.count == 3 else { return .failure(.resourceAllocationFailed) }
        } else {
            var minimum = SIMD2<Float>(repeating: .infinity)
            var maximum = -minimum
            var vertices = mesh.vertices.map { vertex in
                let position = SIMD2(vertex.x, vertex.y)
                if tracksBackgroundBounds {
                    minimum = simd_min(minimum, position)
                    maximum = simd_max(maximum, position)
                }
                return SceneQuadVertex(position: position, texcoord: SIMD2(vertex.u, vertex.v), modelZ: vertex.z)
            }
            if tracksBackgroundBounds {
                backgroundBounds = SIMD4(minimum.x, minimum.y, maximum.x, maximum.y)
            }
            guard let buffer = device.makeSceneBuffer(
                bytes: &vertices, length: byteCount, options: .storageModeShared
            ) else { return .failure(.resourceAllocationFailed) }
            vertexBuffers = Array(repeating: buffer, count: skin == nil ? 1 : 3)
        }
        let image = ImageGeometry(mesh: mesh, vertexBuffers: vertexBuffers, indexBuffer: indexBuffer,
            renderPipelineState: pipeline.state, clipping: clipping, animated: animated || skin != nil)
        if let skin {
            let vertices = skin.preparedVertices.enumerated().map { index, vertex in
                ScenePuppetAnimationEvaluator.SurfaceVertex(vertex: vertex,
                    basis: mesh.tangentFrames.isEmpty
                        ? .init(normal: SIMD3(0, 0, 1), tangent: SIMD4(1, 0, 0, 1))
                        : mesh.tangentFrames[index])
            }
            image.bindVertices = vertices.withUnsafeBytes {
                device.makeSceneBuffer(bytes: $0.baseAddress!, length: $0.count)
            }
            image.palettes = vertexBuffers.compactMap { _ in
                device.makeSceneBuffer(length: skin.boneCount * MemoryLayout<simd_float4x4>.stride,
                    options: .storageModeShared)
            }
            guard image.bindVertices != nil, image.palettes.count == vertexBuffers.count else {
                return .failure(.resourceAllocationFailed)
            }
        }
        image.backgroundBounds = backgroundBounds
        image.cullsBackFaces = cullsBackFaces
        let owner = ScenePuppetMeshGeometry(layerID: layerID, geometry: .image(image))
        return .success(Output(
            product: owner.geometryProduct(image: image, atlasTexture: atlasTexture,
                tracksBackgroundBounds: tracksBackgroundBounds,
                authoredSize: SIMD2(layerWidth, layerHeight)),
            geometry: owner, vertexCount: mesh.vertices.count, triangleCount: mesh.triangleCount))
    }

    static func prepareDirectModel(
        layerID: Int,
        vertices: [SceneMdlStaticModel.Vertex],
        mesh: SceneStaticModelMesh,
        pipeline: SceneStaticModelPipeline,
        selection: ScenePuppetAnimationSelection
    ) -> Result<ScenePuppetMeshGeometry, SceneStaticModelVertexStream.Failure> {
        guard vertices.count == mesh.vertexCount else { return .failure(.invalidVertices) }
        return pipeline.makeVertexStream(mesh: mesh).map { stream in
            ScenePuppetMeshGeometry(layerID: layerID,
                geometry: .direct(DirectModelGeometry(stream: stream, mesh: mesh, selection: selection)))
        }
    }

    func publish(
        frame: ScenePuppetPlaybackState.RenderFrame,
        animationFrame: ScenePuppetAnimationPlaybackRuntime.LayerFrame,
        sceneTime: Double,
        frameIndex: UInt64,
        commandBuffer: MTLCommandBuffer,
        transaction: SceneSourceUpdateTransaction
    ) {
        switch (geometry, frame.geometry) {
        case let (.image(image), .image(vertices, coverageVaries)):
            image.publicationCommandBuffer = nil
            guard let submissions = image.submissions,
                  commandBuffer.status == .notEnqueued,
                  transaction.belongs(to: commandBuffer) else { return }
            let index = submissions.update(transaction: transaction) { submission in
                if submission.revision != frame.revision {
                    let buffer = image.vertexBuffers[submission.nextVertexBufferIndex]
                    vertices.withUnsafeBytes { bytes in
                        guard let source = bytes.baseAddress else { return }
                        buffer.contents().copyMemory(from: source, byteCount: bytes.count)
                    }
                    if image.bindVertices != nil {
                        let palette = image.palettes[submission.nextVertexBufferIndex]
                        frame.skinMatrices.withUnsafeBytes { bytes in
                            palette.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                        }
                    }
                    submission.nextVertexBufferIndex =
                        (submission.nextVertexBufferIndex + 1) % image.vertexBuffers.count
                    submission.revision = frame.revision
                }
                return (submission.nextVertexBufferIndex + image.vertexBuffers.count - 1)
                    % image.vertexBuffers.count
            }
            image.preparedVertexBufferIndex = index
            image.vertexCoverageVaries = coverageVaries
            image.backgroundBounds = frame.backgroundBounds
            image.publicationCommandBuffer = commandBuffer
#if DEBUG
            recordImageEvidence(image, frame: frame, sceneTime: sceneTime,
                frameIndex: frameIndex, commandBuffer: commandBuffer)
#endif
        case let (.direct(direct), .direct(vertices, status)):
            if direct.publicationCommandBuffer === commandBuffer { return }
            direct.publicationCommandBuffer = commandBuffer
            direct.binding = nil
            if case let .success(binding) = direct.stream.updateBinding(vertices: vertices,
                poseRevision: frame.revision, on: commandBuffer, transaction: transaction) {
                direct.binding = binding
#if DEBUG
                recordDirectEvidence(direct, status: status, animationFrame: animationFrame,
                    sceneTime: sceneTime, frameIndex: frameIndex, commandBuffer: commandBuffer)
#endif
            }
        default:
            return
        }
    }

    func directModelMesh(on commandBuffer: MTLCommandBuffer) -> SceneStaticModelMesh? {
        guard case let .direct(direct) = geometry,
              direct.publicationCommandBuffer === commandBuffer,
              let binding = direct.binding, binding.isValid(for: commandBuffer) else { return nil }
        return binding.mesh
    }

    private func geometryProduct(image: ImageGeometry, atlasTexture: MTLTexture,
                                 tracksBackgroundBounds: Bool,
                                 authoredSize: SIMD2<Float>) -> SceneGeometryProduct {
        SceneGeometryProduct(
            ownerLayerID: layerID,
            samplingTexture: atlasTexture,
            prepare: image.clipping.map { clipping in
                { [image] commandBuffer, extent, mvp, retainAuxiliary in
                    guard let index = image.preparedVertexBufferIndex else { return }
                    clipping.prepare(commandBuffer: commandBuffer, extent: extent, mvp: mvp,
                        retainAuxiliary: retainAuxiliary, vertexCoverageVaries: image.vertexCoverageVaries,
                        vertexBuffer: image.vertexBuffers[index], indexBuffer: image.indexBuffer)
                }
            },
            isPreparedForPublication: { [image] commandBuffer in
                image.submissions == nil || image.publicationCommandBuffer === commandBuffer
            },
            backgroundBounds: tracksBackgroundBounds ? { image.backgroundBounds } : nil,
            encodeAtlasMesh: image.clipping == nil ? { encoder, readsBones in
                guard let index = image.preparedVertexBufferIndex else { return false }
                if readsBones {
                    guard let bind = image.bindVertices else { return false }
                    encoder.setVertexBuffer(bind, offset: 0, index: 1)
                    encoder.setVertexBuffer(image.palettes[index], offset: 0, index: 2)
                }
                image.drawMesh(encoder, bufferIndex: index)
                return true
            } : nil,
            encode: { [self, image] encoder, sourceTexture, dependencyTexture, mvp, uniforms, bindColorBlend in
                guard let index = image.preparedVertexBufferIndex else { return false }
#if DEBUG
                recordWorldDraw(image, index: index, mvp: mvp)
#else
                _ = self // Release has no world-draw recording; keep the capture intentional.
#endif
                if let bindColorBlend {
                    bindColorBlend(encoder, sourceTexture, mvp)
                } else {
#if DEBUG
                    ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
                    encoder.setRenderPipelineState(image.renderPipelineState)
                    var matrix = mvp
                    encoder.setVertexBytes(&matrix, length: MemoryLayout<simd_float4x4>.size, index: 1)
                    var uniforms = uniforms
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SceneLayerFragmentUniforms>.size, index: 0)
                    encoder.setFragmentTexture(sourceTexture, index: 0)
                    encoder.setFragmentTexture(dependencyTexture ?? sourceTexture, index: 1)
                }
                if let clipping = image.clipping {
                    encoder.setVertexBuffer(image.vertexBuffers[index], offset: 0, index: 0)
                    clipping.draw(encoder: encoder, sourceTexture: sourceTexture, indexBuffer: image.indexBuffer)
                } else {
                    SceneImageLayerPipeline.bindClipMask(encoder: encoder, texture: sourceTexture)
                    // Cull the deformed surface, never the UV-space material pass.
                    if image.cullsBackFaces {
                        encoder.setFrontFacing(.counterClockwise)
                        encoder.setCullMode(.back)
                    }
                    image.drawMesh(encoder, bufferIndex: index)
                    if image.cullsBackFaces {
                        encoder.setCullMode(.none)
                        encoder.setFrontFacing(.clockwise)
                    }
                }
                return true
            },
            authoredSize: authoredSize,
            effectSourceExtentContract: .exactSamplingTexture)
    }

#if DEBUG
    private func recordImageEvidence(_ image: ImageGeometry, frame: ScenePuppetPlaybackState.RenderFrame,
                                     sceneTime: Double, frameIndex: UInt64, commandBuffer: MTLCommandBuffer) {
        guard ScenePuppetBoneEvidence.isEnabled(for: layerID),
              let index = image.preparedVertexBufferIndex else { return }
        let vertices = UnsafeBufferPointer(
            start: image.vertexBuffers[index].contents().assumingMemoryBound(to: SceneQuadVertex.self),
            count: image.mesh.vertices.count)
        let positions = vertices.map(\.position)
        let displacement = zip(vertices, image.mesh.vertices).reduce(Float(0)) {
            max($0, simd_length($1.0.position - SIMD2($1.1.x, $1.1.y)))
        }
        boneEvidence.record(layerID: layerID, revision: frame.boneRevision,
            frame: frameIndex, sceneTime: sceneTime, scriptWritten: frame.scriptWritten,
            displacement: displacement, positions: positions, commandBuffer: commandBuffer)
    }

    private func recordDirectEvidence(_ direct: DirectModelGeometry,
                                     status: ScenePuppetPlaybackState.DirectModelPoseStatus,
                                     animationFrame: ScenePuppetAnimationPlaybackRuntime.LayerFrame,
                                     sceneTime: Double, frameIndex: UInt64, commandBuffer: MTLCommandBuffer) {
        guard ScenePuppetBoneEvidence.isEnabled(for: layerID),
              let binding = direct.binding else { return }
        let vertices = UnsafeBufferPointer(
            start: binding.mesh.vertexBuffer.contents().assumingMemoryBound(to: SceneStaticModelGPUVertex.self),
            count: binding.mesh.vertexCount)
        let bindVertices = UnsafeBufferPointer(
            start: direct.bindMesh.vertexBuffer.contents().assumingMemoryBound(to: SceneStaticModelGPUVertex.self),
            count: direct.bindMesh.vertexCount)
        let poseStatus: String
        switch status {
        case .animated: poseStatus = "animated"
        case let .bindFallback(reason): poseStatus = "bind-fallback:" + reason.rawValue
        }
        boneEvidence.recordDirect(layerID: layerID, revision: binding.poseRevision,
            frame: frameIndex, sceneTime: sceneTime, poseStatus: poseStatus,
            selection: direct.selection, animationFrame: animationFrame,
            vertices: vertices.lazy.map { SIMD3($0.positionAndU.x, $0.positionAndU.y, $0.positionAndU.z) },
            bindVertices: bindVertices.lazy.map { SIMD3($0.positionAndU.x, $0.positionAndU.y, $0.positionAndU.z) },
            commandBuffer: commandBuffer)
    }

    private func recordWorldDraw(_ image: ImageGeometry, index: Int, mvp: simd_float4x4) {
        guard image.submissions != nil, !recordedWorldDraw,
              SceneDesktopWallpaperHost.usesDebugEvidenceWindow else { return }
        recordedWorldDraw = true
        let vertices = UnsafeBufferPointer(
            start: image.vertexBuffers[index].contents().assumingMemoryBound(to: SceneQuadVertex.self),
            count: image.mesh.vertices.count)
        var minimum = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        var visibleVertexCount = 0
        for vertex in vertices {
            let clip = mvp * SIMD4(vertex.position.x, vertex.position.y, 0, 1)
            guard clip.w.isFinite, abs(clip.w) > .ulpOfOne else { continue }
            let ndc = SIMD2(clip.x / clip.w, clip.y / clip.w)
            guard ndc.x.isFinite, ndc.y.isFinite else { continue }
            minimum = simd_min(minimum, ndc)
            maximum = simd_max(maximum, ndc)
            if abs(ndc.x) <= 1, abs(ndc.y) <= 1 { visibleVertexCount += 1 }
        }
        NSLog("MWX DEBUG SCENE: phase=puppet-world-draw layer=%d ndcMin=%.6f,%.6f ndcMax=%.6f,%.6f visibleVertices=%d totalVertices=%d",
            layerID, minimum.x, minimum.y, maximum.x, maximum.y, visibleVertexCount, vertices.count)
    }
#endif
}

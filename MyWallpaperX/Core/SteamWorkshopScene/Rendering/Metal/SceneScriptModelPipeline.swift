import Foundation
import Metal
import simd

nonisolated final class SceneScriptModelPipeline {
    nonisolated struct Material {
        let texture: SceneTextureCandidate?
        let vertexColor: Bool
        let additive: Bool
        let program: Program?
    }

    nonisolated final class Program {
        let vertex: MTLFunction
        let fragment: MTLFunction
        let usesVertexColor: Bool

        init?(shader: String, combos: [String: Int], resources: SceneResourceView,
              device: MTLDevice, checkCancellation: (() throws -> Void)?) throws {
            let vertexPath = "shaders/\(shader).vert", fragmentPath = "shaders/\(shader).frag"
            guard let file = resources.resolvedResource(relativePath: vertexPath), file.source != .stock else { return nil }
            let graph = try SceneShaderSourceGraphBuilder().build(
                roots: [.init(label: "vertex", virtualPath: vertexPath),
                        .init(label: "fragment", virtualPath: fragmentPath)],
                resourceView: resources, checkCancellation: checkCancellation)
            let definitions = combos.map { SceneShaderMacroBinding(name: $0.key.uppercased(),
                definition: .defined(.integer(Int64($0.value)))) }
            func prepare(_ path: String, stage: SceneShaderContract.StageKind) throws -> String {
                let environment = try SceneShaderVariantEnvironment(stage: stage,
                    compatibilityTarget: .windowsDX11ShaderModel4, combos: definitions)
                return try SceneShaderPreprocessor().preprocess(rootRelativePath: path, graph: graph,
                    environment: environment).get().source
            }
            let pair = try SceneGenericShaderCompiler.compileMesh(vertex: prepare(vertexPath, stage: .vertex),
                fragment: prepare(fragmentPath, stage: .fragment))
            guard let vertex = try device.makeLibrary(source: pair.vertex, options: nil)
                    .makeFunction(name: "mwxGenericVertex"),
                  let fragment = try device.makeLibrary(source: pair.fragment, options: nil)
                    .makeFunction(name: "mwxGenericFragment") else { return nil }
            self.vertex = vertex
            self.fragment = fragment
            usesVertexColor = vertex.vertexAttributes?.contains { $0.attributeIndex == 3 && $0.isActive } == true
        }
    }

    private let materials: [Material]
    private let sampler: MTLSamplerState?

    nonisolated private struct PipelineKey: Hashable {
        let format: MTLPixelFormat
        let samples: Int
        let additive: Bool
        let vertex: ObjectIdentifier?
        let stride: Int
    }

    nonisolated private final class Slot: @unchecked Sendable {
        let buffer: MTLBuffer
        private let lock = NSLock()
        private var readers = 0

        init(buffer: MTLBuffer) { self.buffer = buffer }

        var isIdle: Bool { lock.withLock { readers == 0 } }

        func retain(in transaction: SceneSourceUpdateTransaction) {
            lock.withLock { readers += 1 }
            transaction.registerResolution(completed: release, rollback: release)
        }

        private func release() { lock.withLock { readers -= 1 } }
    }

    nonisolated private struct Binding {
        let revision: UInt64
        let slot: Slot
    }

    nonisolated private struct Draw {
        let vertex: Binding
        let index: Binding?
        let indexCount: Int
    }

    nonisolated private struct Model {
        var vertexSlots: [Slot] = []
        var indexSlots: [Slot] = []
        var current: Draw?
    }

    private let device: MTLDevice
    private let pipelines: [PipelineKey: MTLRenderPipelineState]
    private var models: [UInt64: Model] = [:]
    private var topologyRevision: UInt64?
    private var preparedThisFrame: Set<UInt64> = []

    init?(materials: [Material], device: MTLDevice, format: MTLPixelFormat, sampleCount: Int) {
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "sceneScriptModelVertex"),
              let fragment = library.makeFunction(name: "sceneScriptModelFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "SceneScript mesh"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let color = descriptor.colorAttachments[0]!
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        var prepared: [PipelineKey: MTLRenderPipelineState] = [:]
        func prepare(_ program: Program?, stride: Int, additive: Bool) {
            descriptor.vertexFunction = program?.vertex ?? vertex
            descriptor.fragmentFunction = program?.fragment ?? fragment
            color.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
            descriptor.vertexDescriptor = nil
            if program != nil {
                let layout = MTLVertexDescriptor()
                for (index, offset) in [0, 12, 24, 32].enumerated() where offset < stride {
                    layout.attributes[index].offset = offset
                    layout.attributes[index].format = [.float3, .float3, .float2, .float4][index]
                }
                layout.layouts[0].stride = stride
                descriptor.vertexDescriptor = layout
            }
            var targets = Set([format, .bgra8Unorm, .rgba16Float]).map { ($0, 1) }
            if sampleCount > 1 { targets.append((format, sampleCount)) }
            for (target, samples) in targets {
                color.pixelFormat = target
                descriptor.rasterSampleCount = samples
                descriptor.depthAttachmentPixelFormat = samples == 1 ? .invalid : .depth32Float
                let key = PipelineKey(format: target, samples: samples, additive: additive,
                                      vertex: program.map(ObjectIdentifier.init), stride: stride)
                do { prepared[key] = try device.makeRenderPipelineState(descriptor: descriptor) }
                catch { NSLog("SceneScript mesh pipeline unavailable: %@", error.localizedDescription) }
            }
        }
        for additive in Set(materials.map(\.additive)) { prepare(nil, stride: 0, additive: additive) }
        var seen: Set<PipelineKey> = []
        for material in materials {
            guard let program = material.program,
                  seen.insert(.init(format: format, samples: 1, additive: material.additive,
                                    vertex: ObjectIdentifier(program), stride: 0)).inserted else { continue }
            if !program.usesVertexColor { prepare(program, stride: 32, additive: material.additive) }
            prepare(program, stride: 48, additive: material.additive)
        }
        guard !prepared.isEmpty else { return nil }
        let sampling = MTLSamplerDescriptor()
        sampling.minFilter = .linear
        sampling.magFilter = .linear
        sampler = seen.isEmpty ? nil : device.makeSamplerState(descriptor: sampling)
        self.materials = materials
        self.device = device
        pipelines = prepared
    }

    func beginFrame(with snapshot: SceneScriptLayerTopologySnapshot?) {
        preparedThisFrame.removeAll(keepingCapacity: true)
        guard topologyRevision != snapshot?.topologyRevision else { return }
        topologyRevision = snapshot?.topologyRevision
        models = models.filter { snapshot?.modelGeometryByID[$0.key] != nil }
    }

    func draw(
        _ geometry: SceneScriptModelGeometry, transform: simd_float4x4, tint: SIMD4<Float>,
        pass: SceneMainPassEncoder, transaction: SceneSourceUpdateTransaction
    ) -> Bool {
        let material = materials[geometry.materialIndex]
        let custom = material.program.flatMap {
            pipelines[.init(format: pass.targetPixelFormat, samples: pass.rasterSampleCount, additive: material.additive,
                            vertex: ObjectIdentifier($0), stride: geometry.vertexStride)]
        }
        guard let pipeline = custom ?? pipelines[.init(format: pass.targetPixelFormat, samples: pass.rasterSampleCount,
            additive: material.additive, vertex: nil, stride: 0)] else { return false }
        if preparedThisFrame.insert(geometry.identity).inserted {
            var model = models[geometry.identity] ?? Model()
            if let vertices = geometry.vertices,
               let vertex = upload(vertices, replacing: model.current?.vertex, slots: &model.vertexSlots) {
                if let indices = geometry.indices {
                    if let index = upload(indices, replacing: model.current?.index, slots: &model.indexSlots) {
                        model.current = .init(vertex: vertex, index: index, indexCount: indices.bytes.count / 2)
                    }
                } else {
                    model.current = .init(vertex: vertex, index: nil, indexCount: vertices.bytes.count / geometry.vertexStride)
                }
            }
            if let draw = model.current {
                draw.vertex.slot.retain(in: transaction)
                draw.index?.slot.retain(in: transaction)
            }
            models[geometry.identity] = model
        }
        guard let model = models[geometry.identity]?.current,
              let encoder = pass.encoder(required: false) else { return false }
        var matrix = pass.rasterModelViewProjection(transform)
        var color = tint
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        encoder.setDepthStencilState(nil)
        encoder.setVertexBuffer(model.vertex.slot.buffer, offset: 0, index: 0)
        if custom != nil {
            var uniforms = (matrix, tint, SIMD4<Float>(tint.w, 0, 0, 0))
            let length = MemoryLayout.size(ofValue: uniforms)
            encoder.setVertexBytes(&uniforms, length: length, index: 8)
            encoder.setFragmentBytes(&uniforms, length: length, index: 8)
            encoder.setFragmentSamplerState(sampler, index: 0)
        } else {
            encoder.setVertexBytes(&matrix, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            var layout = SIMD2<UInt32>(UInt32(geometry.vertexStride / 4), material.vertexColor ? 1 : 0)
            encoder.setVertexBytes(&layout, length: MemoryLayout.size(ofValue: layout), index: 2)
        }
        encoder.setFragmentTexture(material.texture?.texture, index: 0)
        if let indices = model.index {
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: model.indexCount,
                indexType: .uint16, indexBuffer: indices.slot.buffer, indexBufferOffset: 0)
        } else {
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: model.indexCount)
        }
        return true
    }

    private func upload(
        _ stream: SceneScriptModelGeometry.Stream, replacing old: Binding?, slots: inout [Slot]
    ) -> Binding? {
        if old?.revision == stream.revision { return old }
        let slot: Slot
        // The current pair is still a valid fallback until both replacements
        // are prepared. Submitted draws also keep their slots read-only.
        if let reusable = slots.first(where: { $0 !== old?.slot && $0.isIdle }) {
            slot = reusable
        } else {
            guard slots.count < 3,
                  let buffer = device.makeSceneBuffer(length: stream.bytes.count,
                                                      options: .storageModeShared) else { return nil }
            slot = Slot(buffer: buffer)
            slots.append(slot)
        }
        stream.bytes.copyBytes(to: slot.buffer.contents().assumingMemoryBound(to: UInt8.self),
                               count: stream.bytes.count)
        return .init(revision: stream.revision, slot: slot)
    }
}

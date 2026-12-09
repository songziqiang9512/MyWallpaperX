import Foundation
import Metal
import simd

nonisolated final class SceneScriptModelPipeline {
    nonisolated private struct PipelineKey: Hashable {
        let format: MTLPixelFormat
        let samples: Int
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
        let index: Binding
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

    init?(device: MTLDevice, format: MTLPixelFormat, sampleCount: Int) {
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "sceneScriptModelVertex"),
              let fragment = library.makeFunction(name: "sceneScriptModelFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "SceneScript vertex color"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let color = descriptor.colorAttachments[0]!
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        var prepared: [PipelineKey: MTLRenderPipelineState] = [:]
        for target in Set([format, .bgra8Unorm, .rgba16Float]) {
            color.pixelFormat = target
            descriptor.rasterSampleCount = 1
            descriptor.depthAttachmentPixelFormat = .invalid
            prepared[.init(format: target, samples: 1)] = try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        if sampleCount > 1 {
            color.pixelFormat = format
            descriptor.rasterSampleCount = sampleCount
            descriptor.depthAttachmentPixelFormat = .depth32Float
            prepared[.init(format: format, samples: sampleCount)] = try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard prepared[.init(format: format, samples: 1)] != nil else { return nil }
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
        guard let pipeline = pipelines[.init(format: pass.targetPixelFormat, samples: pass.rasterSampleCount)] else {
            return false
        }
        if preparedThisFrame.insert(geometry.identity).inserted {
            var model = models[geometry.identity] ?? Model()
            if let vertices = geometry.vertices, let indices = geometry.indices,
               let vertex = upload(vertices, replacing: model.current?.vertex, slots: &model.vertexSlots),
               let index = upload(indices, replacing: model.current?.index, slots: &model.indexSlots) {
                model.current = .init(vertex: vertex, index: index,
                    indexCount: indices.bytes.count / MemoryLayout<UInt16>.stride)
            }
            if let draw = model.current {
                draw.vertex.slot.retain(in: transaction)
                draw.index.slot.retain(in: transaction)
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
        encoder.setVertexBytes(&matrix, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: model.indexCount,
                                      indexType: .uint16, indexBuffer: model.index.slot.buffer, indexBufferOffset: 0)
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

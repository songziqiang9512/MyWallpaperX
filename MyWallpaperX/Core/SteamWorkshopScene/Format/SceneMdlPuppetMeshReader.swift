import Foundation

/// Bind-pose mesh extracted from a Wallpaper Engine puppet `.mdl` file.
///
/// Contract provenance: the MDLV block layout (versioned magic, first "MDLS"
/// offset as the mesh search bound, a `u32 vertexBytes` header followed by
/// tightly packed vertices, then `u32 indexBytes` and uint16 triangle indices,
/// position at vertex offset 0 and UV in the trailing 8 bytes) matches the
/// auditable third-party player interpretation and was cross-checked against
/// real Workshop puppet assets. It is NOT an official public format contract;
/// anything outside the verified shape fails closed.
nonisolated struct SceneMdlPuppetMesh {
    nonisolated struct Vertex {
        let x: Float
        let y: Float
        let z: Float
        let u: Float
        let v: Float
    }

    nonisolated struct DrawPart: Equatable {
        let ordinal: Int
        // Authored words are retained without identifying them as bone IDs.
        let id: UInt32
        let flags: UInt32
        let indexOffset: Int
        let indexCount: Int
    }

    nonisolated struct ClipRecord: Equatable {
        let id: UInt32
        let flags: UInt32
        let reserved: UInt32
        let maskTexturePath: String
        let targetPartOrdinals: [Int]
        let sourcePartOrdinals: [Int]
    }

    nonisolated struct TangentFrame {
        let normal: SIMD3<Float>
        let tangent: SIMD4<Float>
    }
    let tangentFrames: [TangentFrame]
    let version: String
    let vertexStride: Int
    let meshBlockOffset: Int
    let vertices: [Vertex]
    let indices: [UInt16]
    let drawParts: [DrawPart]
    let clipRecords: [ClipRecord]

    var vertexDataOffset: Int { meshBlockOffset + SceneMdlPuppetMeshReader.meshHeaderSize }

    init(
        tangentFrames: [TangentFrame] = [],
        version: String, vertexStride: Int, meshBlockOffset: Int,
        vertices: [Vertex], indices: [UInt16],
        drawParts: [DrawPart] = [], clipRecords: [ClipRecord] = []
    ) {
        self.tangentFrames = tangentFrames
        self.version = version
        self.vertexStride = vertexStride
        self.meshBlockOffset = meshBlockOffset
        self.vertices = vertices
        self.indices = indices
        self.drawParts = drawParts
        self.clipRecords = clipRecords
    }

    nonisolated var triangleCount: Int {
        indices.count / 3
    }
}

nonisolated enum SceneMdlPuppetMeshReadError: Error, CustomStringConvertible, Equatable {
    case fileTooSmall
    case unsupportedMagic(String)
    case meshBlockNotFound
    case nonFiniteVertexData(vertexIndex: Int)
    case vertexDataOutOfRange(vertexIndex: Int)
    case invalidClippingLayout
    case invalidDrawPart(ordinal: Int)
    case invalidClipRecord(index: Int)
    case unsupportedClippingOptions(index: Int)

    nonisolated var description: String {
        switch self {
        case .fileTooSmall:
            return "puppet mdl smaller than header"
        case let .unsupportedMagic(magic):
            return "unsupported puppet mdl magic \(magic)"
        case .meshBlockNotFound:
            return "no strict bind-pose mesh block found"
        case let .nonFiniteVertexData(vertexIndex):
            return "non-finite vertex data at index \(vertexIndex)"
        case let .vertexDataOutOfRange(vertexIndex):
            return "vertex data out of accepted range at index \(vertexIndex)"
        case .invalidClippingLayout:
            return "invalid puppet draw-part/clipping envelope"
        case let .invalidDrawPart(ordinal):
            return "invalid puppet draw-part range at ordinal \(ordinal)"
        case let .invalidClipRecord(index):
            return "invalid puppet clipping relation at record \(index)"
        case let .unsupportedClippingOptions(index):
            return "unsupported puppet clipping options at record \(index)"
        }
    }
}

/// Parses the single bind-pose mesh block out of a puppet `.mdl`. Skeleton
/// ("MDLS"), animation ("MDLA") and attachment ("MDAT") blocks are read-only
/// bounds here; this reader never interprets them.
nonisolated enum SceneMdlPuppetMeshReader {
    private static let vertexStridesByMagic = [
        "MDLV0013": [52],
        "MDLV0014": [52],
        "MDLV0016": [52],
        "MDLV0017": [80, 84],
        "MDLV0019": [80],
        "MDLV0021": [80, 84],
        // 48: proven by the real Workshop puppet asset in sample 3767232084
        // (224 vertices, indices 0...223 with full coverage, finite positions
        // spanning the authored 1920x1080 layer and UVs in [0, 1]).
        "MDLV0023": [48, 80, 84],
        "MDLV0026": [80],
    ]
    private static let magicLength = 8
    // Magic + trailing NUL, matching the audited player's marker size.
    private static let markerSize = 9
    fileprivate static let meshHeaderSize = 8
    // Verified vertex layouts: 52 bytes across MDLV0013/0014/0016 assets, 80 bytes
    // across MDLV0017/0023/0026 assets, 84 bytes for the verified skinned base
    // asset, and 48 bytes proven by the real Workshop puppet asset in sample
    // 3767232084 (224 vertices, indices 0...223 with full coverage, finite
    // positions spanning the authored 1920x1080 layer, UVs within
    // [-0.004, 1.005]). Other version/stride pairs fail closed until a real
    // asset proves them.
    private static let maxAbsolutePosition: Float = 1_000_000
    private static let maxAbsoluteUV: Float = 64

    static func read(data rawData: Data) throws -> SceneMdlPuppetMesh {
        // Normalize to a zero-based Data so absolute offsets stay valid for slices.
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        guard data.count > markerSize + meshHeaderSize else {
            throw SceneMdlPuppetMeshReadError.fileTooSmall
        }
        let magic = String(decoding: data.prefix(magicLength), as: UTF8.self)
        guard let vertexStrides = vertexStridesByMagic[magic] else {
            throw SceneMdlPuppetMeshReadError.unsupportedMagic(magic)
        }
        let searchBound = firstOccurrence(of: "MDLS", in: data) ?? data.count
        var block = try findMeshBlock(
            in: data,
            bound: searchBound,
            vertexStrides: vertexStrides
        )
        // Preserve the old layout's whole-file selection and decode failures.
        // Format 9 is an unskinned position/UV stream, not another skin stride.
        if block == nil, magic == "MDLV0016",
           let candidate = try findMeshBlock(in: data, bound: searchBound,
                vertexStrides: [20], requiredFormat: 9, allowsUnusedTail: false),
           candidate.indexBytesOffset + candidate.indexCount * 2 + 1 == data.count,
           data[data.count - 1] == 0 {
            block = candidate
        }
        guard let block else {
            throw SceneMdlPuppetMeshReadError.meshBlockNotFound
        }
        return try decode(block: block, magic: magic, data: data, meshBound: searchBound)
    }

    nonisolated private struct MeshBlock {
        let offset: Int
        let stride: Int
        let vertexCount: Int
        let vertexBytesOffset: Int
        let indexCount: Int
        let indexBytesOffset: Int
    }

    // Scans [marker, bound) for the first offset whose u32-at-offset+4 forms a
    // self-consistent vertex/index block. Preserve the established first match
    // whose maximum index reaches the last vertex (this does not imply every
    // vertex is used). If no such match exists, an unreferenced tail is legal
    // only when the entire bounded scan has exactly one index-safe layout.
    private static func findMeshBlock(
        in data: Data,
        bound: Int,
        vertexStrides: [Int],
        requiredFormat: UInt32? = nil,
        allowsUnusedTail: Bool = true
    ) throws -> MeshBlock? {
        guard bound > markerSize + meshHeaderSize + 4 else { return nil }
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var unusedTailCandidate: MeshBlock?
            var unusedTailIsAmbiguous = false
            for offset in markerSize ..< (bound - meshHeaderSize - 4) {
                if let requiredFormat, readUInt32(bytes, at: offset) != requiredFormat { continue }
                let vertexBytes = Int(readUInt32(bytes, at: offset + 4))
                guard vertexBytes > 0 else { continue }
                let verticesOffset = offset + meshHeaderSize
                let indexLengthOffset = verticesOffset + vertexBytes
                guard indexLengthOffset + 4 <= bound else { continue }
                let indexBytes = Int(readUInt32(bytes, at: indexLengthOffset))
                guard indexBytes > 0,
                      indexBytes % 6 == 0,
                      indexLengthOffset + 4 + indexBytes <= bound else { continue }
                // Test candidate strides as before, but only scan the index
                // block once and only after a stride can use it.
                let indicesOffset = indexLengthOffset + 4
                var largestIndex: Int?
                for stride in vertexStrides where vertexBytes % stride == 0 {
                    let vertexCount = vertexBytes / stride
                    guard (3 ... Int(UInt16.max) + 1).contains(vertexCount) else { continue }
                    if largestIndex == nil {
                        largestIndex = strideMaximumIndex(bytes, at: indicesOffset, count: indexBytes / 2)
                    }
                    guard let largestIndex, largestIndex < vertexCount else { continue }
                    let candidate = MeshBlock(
                        offset: offset,
                        stride: stride,
                        vertexCount: vertexCount,
                        vertexBytesOffset: verticesOffset,
                        indexCount: indexBytes / 2,
                        indexBytesOffset: indicesOffset
                    )
                    if largestIndex == vertexCount - 1 { return candidate }
                    guard allowsUnusedTail else { continue }
                    if unusedTailCandidate == nil {
                        unusedTailCandidate = candidate
                    } else {
                        unusedTailIsAmbiguous = true
                    }
                }
            }
            // Ambiguity is an existing rejection, not permission to try a newly
            // admitted layout. Only a genuinely absent candidate returns nil.
            if unusedTailIsAmbiguous { throw SceneMdlPuppetMeshReadError.meshBlockNotFound }
            return unusedTailCandidate
        }
    }

    private static func decode(
        block: MeshBlock,
        magic: String,
        data: Data,
        meshBound: Int
    ) throws -> SceneMdlPuppetMesh {
        let (vertices, indices, frames) = try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var vertices: [SceneMdlPuppetMesh.Vertex] = []
            vertices.reserveCapacity(block.vertexCount)
            var frames: [SceneMdlPuppetMesh.TangentFrame] = []
            if block.stride == 80 { frames.reserveCapacity(block.vertexCount) }
            let uvOffset = block.stride - 8
            for index in 0 ..< block.vertexCount {
                let base = block.vertexBytesOffset + index * block.stride
                let x = readFloat(bytes, at: base)
                let y = readFloat(bytes, at: base + 4)
                let z = readFloat(bytes, at: base + 8)
                let u = readFloat(bytes, at: base + uvOffset)
                let v = readFloat(bytes, at: base + uvOffset + 4)
                guard x.isFinite, y.isFinite, z.isFinite, u.isFinite, v.isFinite else {
                    throw SceneMdlPuppetMeshReadError.nonFiniteVertexData(vertexIndex: index)
                }
                guard abs(x) <= maxAbsolutePosition,
                      abs(y) <= maxAbsolutePosition,
                      abs(z) <= maxAbsolutePosition,
                      abs(u) <= maxAbsoluteUV,
                      abs(v) <= maxAbsoluteUV
                else {
                    throw SceneMdlPuppetMeshReadError.vertexDataOutOfRange(vertexIndex: index)
                }
                vertices.append(.init(x: x, y: y, z: z, u: u, v: v))
                if block.stride == 80 {
                    let n = bytes.loadUnaligned(fromByteOffset: base + 12, as: SIMD4<Float>.self)
                    let t = bytes.loadUnaligned(fromByteOffset: base + 24, as: SIMD4<Float>.self)
                    frames.append(.init(normal: SIMD3(n.x, n.y, n.z), tangent: t))
                }
            }
            var indices: [UInt16] = []
            indices.reserveCapacity(block.indexCount)
            for index in 0 ..< block.indexCount {
                indices.append(readUInt16(bytes, at: block.indexBytesOffset + index * 2))
            }
            return (vertices, indices, frames)
        }
        let metadata = try readClippingMetadata(
            data: data, magic: magic,
            offset: block.indexBytesOffset + block.indexCount * 2,
            bound: meshBound, vertexCount: block.vertexCount, indexCount: block.indexCount
        )
        return SceneMdlPuppetMesh(
            tangentFrames: frames,
            version: magic,
            vertexStride: block.stride,
            meshBlockOffset: block.offset,
            vertices: vertices,
            indices: indices,
            drawParts: metadata.parts,
            clipRecords: metadata.clips
        )
    }

    // Public authored MDLV0023 data and controlled official record-removal
    // probes establish this suffix. The optional vec3 stream remains opaque;
    // it does not replace the current prepared position/weight stream.
    private static func readClippingMetadata(
        data: Data, magic: String, offset: Int, bound: Int,
        vertexCount: Int, indexCount: Int
    ) throws -> (parts: [SceneMdlPuppetMesh.DrawPart], clips: [SceneMdlPuppetMesh.ClipRecord]) {
        // Older versions keep their existing mesh-only contract. Bare meshes
        // and synthetic bind/attachment fixtures have no suffix to consume.
        guard magic == "MDLV0023" || magic == "MDLV0026", offset < bound else { return ([], []) }
        // Existing exports also use a seven-zero-byte empty suffix. Preserve
        // this exact no-stream/no-parts/no-clips shape without interpreting
        // its final byte or swallowing malformed populated metadata.
        if magic == "MDLV0023", bound - offset == 7, data[offset ..< bound].allSatisfy({ $0 == 0 }) {
            return ([], [])
        }
        var cursor = offset
        let hasExtraStream = try readPresence(data, cursor: &cursor, bound: bound)
        if hasExtraStream {
            guard cursor + 8 <= bound,
                  readUInt32(data, at: cursor) == 1 else {
                throw SceneMdlPuppetMeshReadError.invalidClippingLayout
            }
            let byteCount = Int(readUInt32(data, at: cursor + 4))
            cursor += 8
            guard byteCount == vertexCount * 12, byteCount <= bound - cursor else {
                throw SceneMdlPuppetMeshReadError.invalidClippingLayout
            }
            cursor += byteCount
        }
        let hasParts = try readPresence(data, cursor: &cursor, bound: bound)
        var parts: [SceneMdlPuppetMesh.DrawPart] = []
        if hasParts {
            guard cursor + 4 <= bound else {
                throw SceneMdlPuppetMeshReadError.invalidClippingLayout
            }
            let byteCount = Int(readUInt32(data, at: cursor))
            cursor += 4
            guard byteCount > 0, byteCount % 16 == 0, byteCount <= bound - cursor else {
                throw SceneMdlPuppetMeshReadError.invalidClippingLayout
            }
            let partCount = byteCount / 16
            parts.reserveCapacity(partCount)
            var expectedIndexOffset = 0
            for ordinal in 0 ..< partCount {
                let id = readUInt32(data, at: cursor)
                let flags = readUInt32(data, at: cursor + 4)
                let start = Int(readUInt32(data, at: cursor + 8))
                let count = Int(readUInt32(data, at: cursor + 12))
                guard flags == 0, start == expectedIndexOffset,
                      count % 3 == 0, count <= indexCount - start else {
                    throw SceneMdlPuppetMeshReadError.invalidDrawPart(ordinal: ordinal)
                }
                parts.append(.init(ordinal: ordinal, id: id, flags: flags,
                                   indexOffset: start, indexCount: count))
                expectedIndexOffset += count
                cursor += 16
            }
            guard expectedIndexOffset == indexCount else {
                throw SceneMdlPuppetMeshReadError.invalidDrawPart(ordinal: partCount - 1)
            }
        }
        guard cursor + 4 <= bound else {
            throw SceneMdlPuppetMeshReadError.invalidClippingLayout
        }
        let clipCount = Int(readUInt32(data, at: cursor))
        cursor += 4
        // Each record has two header words, a nonempty NUL path, a reserved
        // word and two counted ordinal arrays, each with at least one part.
        guard clipCount <= (bound - cursor) / 30 else {
            throw SceneMdlPuppetMeshReadError.invalidClippingLayout
        }
        var clips: [SceneMdlPuppetMesh.ClipRecord] = []
        var targets: Set<Int> = []
        clips.reserveCapacity(clipCount)
        for index in 0 ..< clipCount {
            guard cursor + 8 <= bound else {
                throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: index)
            }
            let id = readUInt32(data, at: cursor)
            let flags = readUInt32(data, at: cursor + 4)
            cursor += 8
            let path = try readMaskPath(data, cursor: &cursor, bound: bound, recordIndex: index)
            guard cursor + 8 <= bound else {
                throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: index)
            }
            let reserved = readUInt32(data, at: cursor)
            let targetCount = Int(readUInt32(data, at: cursor + 4))
            cursor += 8
            guard flags == 0, reserved == 0 else {
                throw SceneMdlPuppetMeshReadError.unsupportedClippingOptions(index: index)
            }
            guard targetCount > 0, targetCount <= parts.count,
                  targetCount <= (bound - cursor) / 4 else {
                throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: index)
            }
            var recordTargets: [Int] = []
            recordTargets.reserveCapacity(targetCount)
            for _ in 0 ..< targetCount {
                let target = Int(readUInt32(data, at: cursor))
                guard parts.indices.contains(target), targets.insert(target).inserted else {
                    throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: index)
                }
                recordTargets.append(target)
                cursor += 4
            }
            guard cursor + 4 <= bound else {
                throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: index)
            }
            let sourceCount = Int(readUInt32(data, at: cursor))
            cursor += 4
            guard sourceCount > 0, sourceCount <= (bound - cursor) / 4 else {
                throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: index)
            }
            var sources: [Int] = []
            sources.reserveCapacity(sourceCount)
            for _ in 0 ..< sourceCount {
                let source = Int(readUInt32(data, at: cursor))
                guard parts.indices.contains(source) else {
                    throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: index)
                }
                // Keep raw self candidates. Painted coverage and the prepared
                // execution contract decide participation, not ordinal equality.
                sources.append(source)
                cursor += 4
            }
            clips.append(.init(id: id, flags: flags, reserved: reserved,
                maskTexturePath: path, targetPartOrdinals: recordTargets, sourcePartOrdinals: sources))
        }
        let reservedBytes = magic == "MDLV0026" ? 8 : 0
        guard bound - cursor == reservedBytes, data[cursor ..< bound].allSatisfy({ $0 == 0 }) else {
            throw SceneMdlPuppetMeshReadError.invalidClippingLayout
        }
        return (parts, clips)
    }

    private static func readPresence(_ data: Data, cursor: inout Int, bound: Int) throws -> Bool {
        guard cursor < bound, data[cursor] <= 1 else {
            throw SceneMdlPuppetMeshReadError.invalidClippingLayout
        }
        let result = data[cursor] == 1
        cursor += 1
        return result
    }

    private static func readMaskPath(
        _ data: Data, cursor: inout Int, bound: Int, recordIndex: Int
    ) throws -> String {
        guard cursor < bound,
              let terminator = data[cursor ..< bound].firstIndex(of: 0), terminator > cursor,
              let value = String(data: data[cursor ..< terminator], encoding: .utf8) else {
            throw SceneMdlPuppetMeshReadError.invalidClipRecord(index: recordIndex)
        }
        cursor = terminator + 1
        return value
    }

    private static func firstOccurrence(of marker: String, in data: Data) -> Int? {
        guard let range = data.range(
            of: Data(marker.utf8),
            options: [],
            in: markerSize ..< data.count
        ) else { return nil }
        return range.lowerBound
    }

    private static func strideMaximumIndex(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> Int {
        var highest: UInt16 = 0
        for index in 0 ..< count {
            highest = max(highest, readUInt16(bytes, at: offset + index * 2))
        }
        return Int(highest)
    }

    private static func readUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    private static func readUInt16(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
    }

    private static func readFloat(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Float {
        Float(bitPattern: readUInt32(bytes, at: offset))
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data.withUnsafeBytes { readUInt32($0, at: offset) }
    }
}

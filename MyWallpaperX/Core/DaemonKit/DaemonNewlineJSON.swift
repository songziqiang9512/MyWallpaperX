import Foundation

/// Incrementally splits a pipe byte stream into non-empty newline-delimited
/// frames. An incomplete final frame remains buffered for the next append.
nonisolated struct DaemonNewlineFrameBuffer {
    private var storage = Data()

    var pendingByteCount: Int { storage.count }

    mutating func append(_ chunk: Data) -> [Data] {
        var frames: [Data] = []
        chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let start = bytes.baseAddress else { return }
            // Scan only this read. Offsets below are relative to bytes, not to
            // the (possibly nonzero) startIndex of a Data slice.
            var offset = 0
            while offset < bytes.count, let lf = memchr(start + offset, 0x0A, bytes.count - offset) {
                let end = UnsafeRawPointer(lf) - start
                if !storage.isEmpty {
                    storage.append(chunk[(chunk.startIndex + offset)..<(chunk.startIndex + end)])
                    frames.append(storage)
                    storage = Data()
                } else if end > offset {
                    frames.append(Data(bytes: start + offset, count: end - offset))
                }
                offset = end + 1
            }
            if offset < bytes.count { storage.append(chunk[(chunk.startIndex + offset)...]) }
        }
        return frames
    }
}

/// The shared wire framing for daemon commands and events. Protocol payload
/// types remain owned by their video or Scene endpoint.
nonisolated enum DaemonNewlineJSON {
    static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        framed(try JSONEncoder().encode(value))
    }

    static func encodeJSONObject(
        _ value: Any,
        options: JSONSerialization.WritingOptions = []
    ) throws -> Data {
        framed(try JSONSerialization.data(withJSONObject: value, options: options))
    }

    private static func framed(_ payload: Data) -> Data {
        var result = Data()
        result.reserveCapacity(payload.count + 1)
        result.append(payload)
        result.append(0x0A)
        return result
    }
}

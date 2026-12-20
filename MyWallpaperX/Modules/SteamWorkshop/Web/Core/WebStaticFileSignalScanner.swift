import Foundation

enum WebStaticFileSignalScanner {
    private nonisolated static let maximumScanBytes: UInt64 = 1024 * 1024
    // The two fixed ASCII markers are 22 and 23 bytes. Their longest suffix
    // (without the first byte) is the existing file-stream overlap.
    private nonisolated static let tailSize = 22

    nonisolated static func containsServiceWorkerRegistration(in fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize <= maximumScanBytes,
              (try? handle.seek(toOffset: 0)) != nil else { return false }

        // Cap total reads and keep only the small boundary between chunks.
        var tail = Data()
        var remaining = Int(fileSize)
        while remaining > 0,
              let chunk = try? handle.read(upToCount: min(remaining, 64 * 1024)), !chunk.isEmpty {
            remaining -= chunk.count
            if !tail.isEmpty {
                tail.append(chunk.prefix(tailSize))
                if containsServiceWorkerRegistration(data: tail) { return true }
            }
            if containsServiceWorkerRegistration(data: chunk) { return true }
            tail = Data((chunk.count < tailSize ? tail : chunk).suffix(tailSize))
        }
        return false
    }

    nonisolated static func containsServiceWorkerRegistration(data: Data) -> Bool {
        guard data.count <= maximumScanBytes else { return false }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.count >= tailSize else { return false }
            // A candidate may start 9 bytes into "navigator.serviceworker"
            // or 13 into "serviceworker.register". Reserve the shortest
            // right-hand span before reading a candidate or using a 16-lane filter.
            let end = bytes.count - 8
            let dot = SIMD16<UInt8>(repeating: 46)
            let letterCase = SIMD16<UInt8>(repeating: 0x20)
            let precedingR = SIMD16<UInt8>(repeating: 114)
            let followingE = SIMD16<UInt8>(repeating: 101)

            // Little-endian chunks of the fixed ASCII marker letters only.
            // OR with 0x20 accepts exactly the uppercase/lowercase spelling;
            // the dot is tested independently and is never normalized.
            let serviceW: UInt64 = 0x7765636976726573 // "servicew"
            let orke: UInt32 = 0x656b726f             // "orke"
            let register: UInt64 = 0x7265747369676572 // "register"
            let navigato: UInt64 = 0x6f7461676976616e // "navigato"
            let lowercase64: UInt64 = 0x2020202020202020
            let lowercase32: UInt32 = 0x20202020

            @inline(__always)
            func matches(at dot: Int) -> Bool {
                // Dot-adjacent tests are candidates only. Verify the full
                // original ASCII marker, including its exact dot.
                guard bytes[dot] == 46 else { return false }
                switch bytes[dot + 1] | 0x20 {
                case 114:
                    guard dot >= 13,
                          bytes.loadUnaligned(fromByteOffset: dot - 13, as: UInt64.self).littleEndian | lowercase64 == serviceW,
                          bytes.loadUnaligned(fromByteOffset: dot - 5, as: UInt32.self).littleEndian | lowercase32 == orke,
                          bytes[dot - 1] | 0x20 == 114 else { return false }
                    return bytes.loadUnaligned(fromByteOffset: dot + 1, as: UInt64.self).littleEndian | lowercase64 == register
                case 115:
                    guard dot <= bytes.count - 14,
                          bytes.loadUnaligned(fromByteOffset: dot - 9, as: UInt64.self).littleEndian | lowercase64 == navigato,
                          bytes[dot - 1] | 0x20 == 114 else { return false }
                    return bytes.loadUnaligned(fromByteOffset: dot + 1, as: UInt64.self).littleEndian | lowercase64 == serviceW
                        && bytes.loadUnaligned(fromByteOffset: dot + 9, as: UInt32.self).littleEndian | lowercase32 == orke
                        && bytes[dot + 13] | 0x20 == 114
                default: return false
                }
            }

            // Probe the two starts that can immediately match.
            if matches(at: 9) || (13 < end && matches(at: 13)) { return true }
            var offset = 9
            while offset + 16 <= end {
                let before = bytes.loadUnaligned(fromByteOffset: offset - 1, as: SIMD16<UInt8>.self)
                let middle = bytes.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
                let after = bytes.loadUnaligned(fromByteOffset: offset + 2, as: SIMD16<UInt8>.self)
                let hits = ((before | letterCase) .== precedingR)
                    .& (middle .== dot) .& ((after | letterCase) .== followingE)
                if any(hits) {
                    for lane in 0..<16 where hits[lane] {
                        if matches(at: offset + lane) { return true }
                    }
                }
                offset += 16
            }
            while offset < end {
                if bytes[offset] == 46, matches(at: offset) { return true }
                offset += 1
            }
            return false
        }
    }
}

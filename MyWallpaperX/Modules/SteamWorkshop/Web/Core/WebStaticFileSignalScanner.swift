import Foundation

enum WebStaticFileSignalScanner {
    private nonisolated static let maximumScanBytes: UInt64 = 1024 * 1024
    private nonisolated static let serviceWorker = Array("serviceworker.register".utf8)
    private nonisolated static let navigator = Array("navigator.serviceworker".utf8)
    private nonisolated static let tailSize = max(serviceWorker.count, navigator.count) - 1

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
            serviceWorker.withUnsafeBufferPointer { serviceWorker in
                navigator.withUnsafeBufferPointer { navigator in
                    func folded(_ value: UInt8) -> UInt8 { value >= 65 && value <= 90 ? value + 32 : value }
                    for offset in 0..<max(0, bytes.count - min(serviceWorker.count, navigator.count) + 1) {
                        let needle: UnsafeBufferPointer<UInt8>
                        switch folded(bytes[offset]) {
                        case 115: needle = serviceWorker
                        case 110: needle = navigator
                        default: continue
                        }
                        guard offset <= bytes.count - needle.count else { continue }
                        if needle.indices.dropFirst().allSatisfy({ folded(bytes[offset + $0]) == needle[$0] }) {
                            return true
                        }
                    }
                    return false
                }
            }
        }
    }
}

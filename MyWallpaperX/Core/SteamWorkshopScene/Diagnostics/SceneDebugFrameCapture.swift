#if DEBUG
import AppKit
@preconcurrency import Metal

/// Diagnostic requests and exports own their buffers independently of surfaces.
nonisolated final class SceneDebugFrameCapture: @unchecked Sendable {
    nonisolated enum RequestClass: Sendable { case required, periodic }
    nonisolated enum Admission: Equatable { case accepted(UInt64), rejected(String) }
    nonisolated struct Terminal: Sendable {
        let id: UInt64
        let reason: String
        let failure: String?
    }
    nonisolated private struct Request: Sendable {
        let id: UInt64
        let reason: String
        let outputDirectory: URL
        let kind: RequestClass
    }
    /// One process-wide export lane. Counts work, never owns a capture registry.
    nonisolated private final class WorkLane: @unchecked Sendable {
        let queue = DispatchQueue(label: "Scene diagnostic PNG export", qos: .utility)
        private let lock = NSLock()
        private var count = 0
        private var bytes = 0
        func acquire(_ size: Int) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard count < 2, size <= SceneResourceBudget.shared.maximumBytes / 4 - bytes else { return false }
            count += 1; bytes += size
            return true
        }
        func release(_ size: Int) {
            lock.lock(); defer { lock.unlock() }
            count -= 1; bytes -= size
        }
    }
    private static let lane = WorkLane()
    private let lock = NSLock()
    private let isEnabled = ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-evidence-dir")
    private static let maximumExportEdge: Int? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--mwx-debug-scene-capture-max-edge"),
              arguments.indices.contains(index + 1), let edge = Int(arguments[index + 1]),
              (128...4_096).contains(edge) else { return nil }
        return edge
    }()
    private var pendingRequests: [Request] = []
    private var nextID: UInt64 = 0
    private var outstanding = 0
    private var closed = false
    private var drainCallbacks: [@Sendable () -> Void] = []
    // Scheduling observation permits deterministic completion/drain race tests.
    private let beforeExport: (@Sendable () -> Void)?
    private let observeTerminal: (@Sendable (Terminal) -> Void)?

    init(beforeExport: (@Sendable () -> Void)? = nil,
         observeTerminal: (@Sendable (Terminal) -> Void)? = nil) {
        self.beforeExport = beforeExport
        self.observeTerminal = observeTerminal
    }

    func configure(_ layer: CAMetalLayer) {
        if isEnabled { layer.framebufferOnly = false }
    }

    var pendingRequestID: UInt64? {
        lock.lock(); defer { lock.unlock() }
        return closed ? nil : pendingRequests.first?.id
    }

    @discardableResult
    func request(reason: String, outputDirectory: URL, kind: RequestClass = .required) -> Admission {
        lock.lock()
        let rejection: String?
        if !isEnabled { rejection = "disabled" }
        else if closed { rejection = "closed" }
        else if kind == .required && pendingRequests.filter({ $0.kind == .required }).count >= 2 {
            rejection = "required-pending-full"
        } else { rejection = nil }
        if let rejection {
            lock.unlock()
            Self.reportRejected(reason: reason, stage: rejection)
            return .rejected(rejection)
        }
        var superseded: Request?
        if kind == .periodic, let index = pendingRequests.firstIndex(where: { $0.kind == .periodic }) {
            superseded = pendingRequests.remove(at: index)
            outstanding += 1
        }
        nextID += 1
        let request = Request(id: nextID, reason: reason, outputDirectory: outputDirectory, kind: kind)
        pendingRequests.append(request)
        lock.unlock()
        if let superseded {
            report(superseded, failure: "superseded")
            finishOutstanding()
        }
        return .accepted(request.id)
    }

    func closeAndDrain(_ completion: @escaping @Sendable () -> Void) {
        lock.lock()
        closed = true
        let pending = pendingRequests
        pendingRequests.removeAll()
        // Include pending terminal delivery before exposing drain completion.
        outstanding += pending.count
        drainCallbacks.append(completion)
        lock.unlock()
        for request in pending {
            report(request, failure: "teardown")
            finishOutstanding()
        }
        finishIfDrained()
    }

    func encodeIfRequested(texture: MTLTexture, commandBuffer: MTLCommandBuffer, linearSRGB: Bool = false) {
        lock.lock()
        guard !closed, !pendingRequests.isEmpty else { lock.unlock(); return }
        let width = texture.width, height = texture.height
        let isFloat = texture.pixelFormat == .rgba16Float
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: isFloat ? 8 : 4)
        let (byteCount, sizeOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        let supported = texture.pixelFormat == .bgra8Unorm || isFloat
        let size = supported && !rowOverflow && !sizeOverflow
            ? texture.device.heapBufferSizeAndAlign(length: byteCount, options: .storageModeShared).size : 0
        let invalid = !supported || rowOverflow || sizeOverflow
            || size > SceneResourceBudget.shared.maximumBytes / 4
        if !invalid && !Self.lane.acquire(size) { lock.unlock(); return }
        let request = pendingRequests.removeFirst()
        outstanding += 1
        lock.unlock()
        if invalid {
            report(request, failure: "readback-format-or-size")
            finishOutstanding()
            return
        }
        let allocatedBuffer = texture.device.makeSceneBuffer(length: byteCount, options: .storageModeShared)
        guard let buffer = allocatedBuffer,
              let encoder = commandBuffer.makeBlitCommandEncoder() else {
            let budget = SceneResourceBudget.shared.snapshot
            NSLog("MWX DEBUG SCENE: phase=snapshot-allocation-failed bufferReady=%@ requestedBytes=%ld residentBytes=%ld decodedBytes=%ld maximumBytes=%ld deviceAllocatedBytes=%llu",
                  allocatedBuffer == nil ? "false" : "true", size,
                  budget.residentBytes, budget.decodedBytes,
                  SceneResourceBudget.shared.maximumBytes,
                  texture.device.currentAllocatedSize)
            finish(request, bytes: size, failure: "metal-readback-setup")
            return
        }
        encoder.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                     sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                     sourceSize: MTLSize(width: width, height: height, depth: 1),
                     to: buffer, destinationOffset: 0,
                     destinationBytesPerRow: rowBytes, destinationBytesPerImage: byteCount)
        encoder.endEncoding()
        NSLog("MWX DEBUG SCENE: phase=snapshot-encoded request=%llu commandBufferToken=%@ textureToken=%@ width=%ld height=%ld", request.id,
              String(UInt(bitPattern: ObjectIdentifier(commandBuffer))),
              String(UInt(bitPattern: ObjectIdentifier(texture))), width, height)
        // Outstanding was registered before commit, including the GPU/callback gap.
        commandBuffer.addCompletedHandler { [self] completed in
            guard completed.status == .completed else {
                finish(request, bytes: size, failure: "metal-command-\(completed.status.rawValue)")
                return
            }
            Self.lane.queue.async { [self] in
                beforeExport?()
                let failure = withExtendedLifetime(buffer) {
                    autoreleasepool {
                        Self.persist(buffer: buffer, width: width, height: height,
                                     rowBytes: rowBytes, isFloat: isFloat, linearSRGB: linearSRGB, request: request)
                    }
                }
                finish(request, bytes: size, failure: failure)
            }
        }
    }

    private func finish(_ request: Request, bytes: Int, failure: String?) {
        report(request, failure: failure)
        Self.lane.release(bytes)
        finishOutstanding()
    }
    private func finishOutstanding() {
        lock.lock(); outstanding -= 1; lock.unlock()
        finishIfDrained()
    }
    private func finishIfDrained() {
        lock.lock()
        let callbacks = closed && outstanding == 0 ? drainCallbacks : []
        if closed && outstanding == 0 { drainCallbacks.removeAll() }
        lock.unlock()
        callbacks.forEach { $0() }
    }
    private func report(_ request: Request, failure: String?) {
        if let failure {
            NSLog("MWX DEBUG SCENE: phase=snapshot-failed reason=%@ request=%llu stage=%@", request.reason, request.id, failure)
        }
        observeTerminal?(Terminal(id: request.id, reason: request.reason, failure: failure))
    }
    static func reportRejected(reason: String, stage: String) {
        NSLog("MWX DEBUG SCENE: phase=snapshot-rejected reason=%@ stage=%@", reason, stage)
    }

    private static func persist(buffer: MTLBuffer, width: Int, height: Int,
                                rowBytes: Int, isFloat: Bool, linearSRGB: Bool, request: Request) -> String? {
        var peak: Float = 0
        if isFloat {
            // GPU is terminal; this independent buffer now belongs only to this
            // CPU export. Convert in place, without full-frame CPU copies.
            let count = rowBytes * height / 2
            let words = buffer.contents().bindMemory(to: UInt16.self, capacity: count)
            for index in 0..<count {
                let value = Float(Float16(bitPattern: words[index]))
                if index % 4 != 3 && value.isFinite { peak = max(peak, value) }
                var normalized = value.isFinite ? min(1, max(0, value)) : 0
                if linearSRGB && index % 4 != 3 {
                    normalized = normalized <= 0.0031308 ? normalized * 12.92
                        : 1.055 * pow(normalized, 1 / 2.4) - 0.055
                }
                words[index] = UInt16((normalized * 65_535).rounded())
            }
        }
        let bitmapInfo: CGBitmapInfo = isFloat
            ? [.byteOrder16Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
            : [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)]
        // persist is synchronous inside withExtendedLifetime(buffer) and an
        // autoreleasepool: the provider cannot outlive its exclusively owned data.
        guard let provider = CGDataProvider(dataInfo: nil, data: buffer.contents(),
                                          size: rowBytes * height, releaseData: { _, _, _ in }),
              let source = CGImage(width: width, height: height, bitsPerComponent: isFloat ? 16 : 8,
                bitsPerPixel: isFloat ? 64 : 32, bytesPerRow: rowBytes,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let exported = imageForExport(source),
              let png = NSBitmapImageRep(cgImage: exported).representation(using: .png, properties: [:])
        else { return "png-encode" }
        let outputURL = request.outputDirectory.appendingPathComponent("scene-\(request.reason)-window.png")
        do {
            try png.write(to: outputURL, options: [.atomic])
            if linearSRGB {
                NSLog("MWX DEBUG SCENE: phase=snapshot-color request=%llu transfer=linear-srgb peak=%.6f", request.id, peak)
            }
            NSLog("MWX DEBUG SCENE: phase=snapshot reason=%@ request=%llu source=metal path=%@", request.reason, request.id, outputURL.path)
            NSLog("MWX DEBUG SCENE: phase=snapshot-extent request=%llu sourceWidth=%ld sourceHeight=%ld outputWidth=%ld outputHeight=%ld", request.id, width, height, exported.width, exported.height)
            return nil
        } catch { return "write" }
    }

    private static func imageForExport(_ source: CGImage) -> CGImage? {
        guard let maximumExportEdge, max(source.width, source.height) > maximumExportEdge else { return source }
        let scale = Double(maximumExportEdge) / Double(max(source.width, source.height))
        let width = max(1, Int((Double(source.width) * scale).rounded()))
        let height = max(1, Int((Double(source.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return context.makeImage()
    }
}
#endif

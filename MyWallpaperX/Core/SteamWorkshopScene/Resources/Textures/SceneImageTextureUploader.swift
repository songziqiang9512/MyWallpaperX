import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import Metal
import zlib

/// One device-scoped upload queue shared by launch/resource owners. Metal
/// command queues are thread-safe; serial command-buffer order remains local
/// to each synchronous upload while queue construction leaves the hot loop.
nonisolated final class SceneTextureUploadCommandQueue: @unchecked Sendable {
    /// A serial Metal queue stops handing out command buffers once ~64 sit
    /// uncompleted, so a load batch that defers every conversion commit to
    /// its terminal flush blocks inside the load loop (the flush becomes
    /// unreachable). The uncommitted lane therefore commits and drains its
    /// pending prefix mid-batch at this budget: one in-flight buffer being
    /// encoded plus the batch-end mipmap flush buffer still fit below the
    /// device capacity with margin.
    private let uncommittedBatchLimit: Int

    private let lock = NSLock()
    private var queues: [UInt64: MTLCommandQueue] = [:]
    private var creationAttempts = 0
    private var mipmapBatchActive = false
    private var pendingMipmapTextures: [MTLTexture] = []
    private var mipmapDeferStorage = 0
    private var mipmapFlushStorage = 0
    private var pendingUncommittedCommandBuffers: [MTLCommandBuffer] = []
    private var pendingUncommittedConversionTextures: [MTLTexture] = []
    private var midBatchFailedConversionTextures: [MTLTexture] = []
    private var uncommittedEnqueueStorage = 0
    private var midBatchFlushStorage = 0

    init(uncommittedBatchLimit: Int = 32) {
        self.uncommittedBatchLimit = uncommittedBatchLimit
    }

    var creationAttemptCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return creationAttempts
    }

    func commandQueue(for device: MTLDevice) -> MTLCommandQueue? {
        lock.lock()
        defer { lock.unlock() }
        if let queue = queues[device.registryID] { return queue }
        creationAttempts += 1
        // Allocation failure is local to this request. Later resource loads
        // must be able to recover without replacing the shared upload owner.
        guard let queue = device.makeCommandQueue() else { return nil }
        queue.label = "MyWallpaperX Scene Resource Upload"
        queues[device.registryID] = queue
        return queue
    }

    // MARK: Batched mipmap generation (AS2 experiment 1)

    /// While a batch is active, mipmap generation commands defer to one
    /// command buffer committed at flush time instead of one synchronous
    /// round-trip per texture. `begin` resets any stale pending lists —
    /// both lanes, including mid-batch drain failures — so a cancelled
    /// pass cannot leak its buffers or identities into the next batch's
    /// flush accounting.
    func beginMipmapBatch() {
        lock.lock()
        defer { lock.unlock() }
        mipmapBatchActive = true
        pendingMipmapTextures = []
        pendingUncommittedCommandBuffers = []
        pendingUncommittedConversionTextures = []
        midBatchFailedConversionTextures = []
    }

    /// Returns true when the texture joined an active batch (generation
    /// deferred to flush); false when the caller owns the immediate path.
    func deferMipmapGenerationIfBatching(_ texture: MTLTexture) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard mipmapBatchActive else { return false }
        pendingMipmapTextures.append(texture)
        mipmapDeferStorage += 1
        return true
    }

    /// Commits one command buffer per device carrying every deferred
    /// mipmap generation and waits once. On failure returns the textures
    /// whose generation cannot be proven so the caller reclaims their
    /// entries; success reports an empty list. Every device is drained
    /// even when an earlier one fails, so no pending texture goes
    /// unaccounted.
    @discardableResult
    func flushMipmapBatch() -> (succeeded: Bool, failedTextures: [MTLTexture]) {
        lock.lock()
        let textures = pendingMipmapTextures
        pendingMipmapTextures = []
        mipmapBatchActive = false
        mipmapFlushStorage += 1
        lock.unlock()
        guard !textures.isEmpty else { return (true, []) }
        var byDevice: [UInt64: (device: MTLDevice, textures: [MTLTexture])] = [:]
        for texture in textures {
            byDevice[texture.device.registryID, default: (texture.device, [])]
                .textures.append(texture)
        }
        var failed: [MTLTexture] = []
        for (_, entry) in byDevice {
            var deviceFailed = false
            if let queue = commandQueue(for: entry.device),
               let commandBuffer = queue.makeCommandBuffer(),
               let encoder = commandBuffer.makeBlitCommandEncoder() {
                for texture in entry.textures {
                    encoder.generateMipmaps(for: texture)
                }
                encoder.endEncoding()
                commandBuffer.commit()
                commandBuffer.waitUntilCompleted()
                deviceFailed = commandBuffer.status != .completed
            } else {
                deviceFailed = true
            }
            if deviceFailed {
                failed.append(contentsOf: entry.textures)
            }
        }
        return (failed.isEmpty, failed)
    }

    var mipmapDeferCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return mipmapDeferStorage
    }

    var mipmapBatchFlushCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return mipmapFlushStorage
    }

    // MARK: Uncommitted command-buffer lane (BC premultiply path)

    /// Hands a fully-encoded command buffer and its conversion destination
    /// to the active batch: flush commits queued buffers in submission
    /// order (the shared serial queue completes them in that order) and
    /// waits for each. Returns false when no batch is active (caller
    /// commits immediately). When the pending prefix has reached the
    /// uncommitted budget, it is committed and drained right here — the
    /// load loop's next `makeCommandBuffer` must never wait on a flush
    /// that only runs after the loop — and its failure identities survive
    /// to the terminal flush's return.
    func enqueueUncommittedIfBatching(
        _ commandBuffer: MTLCommandBuffer,
        conversionTexture: MTLTexture
    ) -> Bool {
        lock.lock()
        guard mipmapBatchActive else {
            lock.unlock()
            return false
        }
        if pendingUncommittedCommandBuffers.count >= uncommittedBatchLimit {
            let buffers = pendingUncommittedCommandBuffers
            let conversionTextures = pendingUncommittedConversionTextures
            pendingUncommittedCommandBuffers = []
            pendingUncommittedConversionTextures = []
            midBatchFlushStorage += 1
            lock.unlock()
            for buffer in buffers {
                buffer.commit()
            }
            for (index, buffer) in buffers.enumerated() {
                buffer.waitUntilCompleted()
                guard buffer.status != .completed,
                      index < conversionTextures.count else { continue }
                lock.lock()
                midBatchFailedConversionTextures.append(conversionTextures[index])
                lock.unlock()
            }
            lock.lock()
            guard mipmapBatchActive else {
                lock.unlock()
                return false
            }
        }
        pendingUncommittedCommandBuffers.append(commandBuffer)
        pendingUncommittedConversionTextures.append(conversionTexture)
        uncommittedEnqueueStorage += 1
        lock.unlock()
        return true
    }

    /// Commits every queued command buffer in submission order and waits
    /// for each. Returns the conversion textures whose buffers did not
    /// complete — across the whole batch, including prefixes drained by
    /// the budget mid-batch — so the caller reclaims their entries.
    @discardableResult
    func flushUncommittedCommandBuffers() -> [MTLTexture] {
        lock.lock()
        let buffers = pendingUncommittedCommandBuffers
        let conversionTextures = pendingUncommittedConversionTextures
        let midBatchFailed = midBatchFailedConversionTextures
        pendingUncommittedCommandBuffers = []
        pendingUncommittedConversionTextures = []
        midBatchFailedConversionTextures = []
        lock.unlock()
        guard !buffers.isEmpty else { return midBatchFailed }
        for buffer in buffers {
            buffer.commit()
        }
        var failed = midBatchFailed
        for (index, buffer) in buffers.enumerated() {
            buffer.waitUntilCompleted()
            if buffer.status != .completed, index < conversionTextures.count {
                failed.append(conversionTextures[index])
            }
        }
        return failed
    }

    var uncommittedEnqueueCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return uncommittedEnqueueStorage
    }

    var uncommittedMidBatchFlushCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return midBatchFlushStorage
    }
}

nonisolated enum SceneImageTextureUploader {
    static let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]

    nonisolated private struct SourceImageLayout {
        let width: Int
        let height: Int
        let orientation: Int
        let isRGB: Bool

        var displaySize: CGSize {
            let swapsAxes = orientation >= 5
            return CGSize(width: swapsAxes ? height : width, height: swapsAxes ? width : height)
        }
    }

    private static func sourceImageLayout(
        _ source: CGImageSource, requiringSupported2DExtent: Bool = false
    ) -> SourceImageLayout? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = exactPositiveInteger(properties[kCGImagePropertyPixelWidth]),
              let height = exactPositiveInteger(properties[kCGImagePropertyPixelHeight]) else { return nil }
        guard !requiringSupported2DExtent || supports2DExtent(width: width, height: height) else { return nil }
        let orientation: Int
        if (CGImageSourceGetType(source) as String?) == "public.jpeg",
           let raw = properties[kCGImagePropertyOrientation] {
            guard let value = exactPositiveInteger(raw), (1...8).contains(value) else { return nil }
            orientation = value
        } else {
            orientation = 1
        }
        return SourceImageLayout(width: width, height: height, orientation: orientation,
            isRGB: (properties[kCGImagePropertyColorModel] as? String) == (kCGImagePropertyColorModelRGB as String))
    }

    /// Read the source pixel extent without creating a decoded image or GPU resource.
    static func sourceImageSize(from url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return sourceImageLayout(source)?.displaySize
    }

    static func sourceImageSize(_ data: Data, requiringSupported2DExtent: Bool = false) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return sourceImageLayout(source, requiringSupported2DExtent: requiringSupported2DExtent)?.displaySize
    }

    /// Create the smaller opaque base directly from the encoded snapshot.
    static func decodeBoundedOpaqueColor(
        _ data: Data, maxDimension: Int? = nil, minimumExtent: SIMD2<Int>? = nil,
        maximumUploadDimension: Int
    ) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              (CGImageSourceGetType(source) as String?) == "public.jpeg",
              CGImageSourceGetCount(source) == 1,
              let layout = sourceImageLayout(source), layout.isRGB else { return nil }
        guard let dimension = boundedColorLongEdge(layout.displaySize, maxDimension: maxDimension,
            minimumExtent: minimumExtent, maximumUploadDimension: maximumUploadDimension) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: dimension,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              imageHasNoAlpha(image), let space = image.colorSpace,
              space.model == .rgb, !space.isWideGamutRGB,
              max(image.width, image.height) <= dimension else { return nil }
        if let extent = minimumExtent,
           image.width < extent.x || image.height < extent.y { return nil }
        return image
    }

    static func boundedColorLongEdge(
        _ size: CGSize, maxDimension: Int?, minimumExtent: SIMD2<Int>?, maximumUploadDimension: Int
    ) -> Int? {
        let longEdge = max(size.width, size.height)
        let dimension: Int
        if let extent = minimumExtent {
            let scale = max(CGFloat(extent.x) / size.width, CGFloat(extent.y) / size.height)
            guard scale < 1, let limit = Int(exactly: (scale * longEdge).rounded(.up)) else { return nil }
            dimension = limit
        } else if let maxDimension {
            dimension = maxDimension
        } else {
            return nil
        }
        return CGFloat(dimension) < longEdge && dimension < maximumUploadDimension ? dimension : nil
    }

    /// ImageIO may erase RGB at zero alpha even when it reports straight RGBA.
    /// Keep the PNG source bytes for data consumers and the original color space
    /// for color consumers; both continue through the existing uploader/cache.
    static func decodeSourceImage(_ data: Data, requiringSupported2DExtent: Bool = false) -> CGImage? {
        let rgbaPNG = data.starts(with: pngSignature) && data.count >= 33
            && data[data.startIndex + 24] == 8 && data[data.startIndex + 25] == 6
        let rgba: Data?
        if rgbaPNG {
            func integer(_ offset: Int) -> Int {
                (0..<4).reduce(0) { ($0 << 8) | Int(data[data.startIndex + offset + $1]) }
            }
            let width = integer(16), height = integer(20)
            switch data.withUnsafeBytes({ raw in
                decodeRGBA8PNG(raw.bindMemory(to: UInt8.self), width: width, height: height)
            }) {
            case let .still(decoded): rgba = decoded
            case .animated: rgba = nil
            case nil: return nil
            }
        } else {
            rgba = nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let layout = sourceImageLayout(source, requiringSupported2DExtent: requiringSupported2DExtent)
        else { return nil }
        let image: CGImage
        if layout.orientation == 1 {
            guard let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            image = decoded
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(layout.width, layout.height),
            ]
            guard let transformed = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { return nil }
            image = transformed
        }
        guard CGSize(width: image.width, height: image.height) == layout.displaySize else { return nil }
        guard let rgba else { return image }
        guard supports2DExtent(width: image.width, height: image.height),
              rgba.count == image.width * image.height * 4,
              let provider = CGDataProvider(data: rgba as CFData),
              let space = image.colorSpace, space.model == .rgb else { return nil }
        return CGImage(width: image.width, height: image.height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: image.renderingIntent)
    }

    nonisolated private enum PNGSourcePixels {
        case still(Data)
        case animated
    }

    /// Static PNG RGBA8, including every row filter and Adam7 pass. zlib owns inflate
    /// and checksums; metadata/color interpretation stays with ImageIO.
    /// https://www.w3.org/TR/png-3/#9Filters
    private static func decodeRGBA8PNG(
        _ bytes: UnsafeBufferPointer<UInt8>, width: Int, height: Int
    ) -> PNGSourcePixels? {
        let maximumBytes = 256 * 1_024 * 1_024
        guard supports2DExtent(width: width, height: height),
              width <= maximumBytes / 4 / height,
              let input = bytes.baseAddress else { return nil }
        func integer(_ offset: Int) -> Int {
            (0..<4).reduce(0) { ($0 << 8) | Int(bytes[offset + $1]) }
        }
        guard integer(8) == 13, integer(12) == 0x49484452,
              integer(16) == width, integer(20) == height,
              bytes[24] == 8, bytes[25] == 6, bytes[26] == 0,
              bytes[27] == 0, bytes[28] <= 1 else { return nil }
        let passes: [(Int, Int, Int, Int)] = bytes[28] == 0
            ? [(0, 0, 1, 1)]
            : [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8),
               (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]
        func extent(_ size: Int, _ start: Int, _ step: Int) -> Int {
            size <= start ? 0 : (size - start + step - 1) / step
        }
        let inflatedCount = passes.reduce(0) { total, pass in
            let columns = extent(width, pass.0, pass.2)
            let rows = extent(height, pass.1, pass.3)
            return total + (columns == 0 ? 0 : (columns * 4 + 1) * rows)
        }
        var stream = z_stream(), inflated: [UInt8] = []
        var started = false, finished = false
        defer { if started { inflateEnd(&stream) } }
        var offset = 8
        var sawData = false, endedData = false, sawEnd = false
        while offset <= bytes.count - 12 {
            let count = integer(offset), kind = integer(offset + 4)
            guard count <= bytes.count - offset - 12 else { return nil }
            let end = offset + 8 + count
            let checksum = crc32_z(0, input + offset + 4, count + 4)
            guard checksum == uLong(integer(end)) else { return nil }
            if kind == 0x6163544C {
                guard count == 8, !sawData else { return nil }
                // APNG can exclude IDAT's poster from its animation. ImageIO
                // remains the authority for selecting/composing its first frame.
                return .animated
            }
            if kind == 0x49484452 {
                guard offset == 8 else { return nil }
            } else if kind == 0x49444154 {
                guard !endedData else { return nil }
                sawData = true
                if count > 0 {
                    guard !finished else { return nil }
                    if !started {
                        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                            return nil
                        }
                        started = true
                        // Leave one sentinel byte so zlib can consume the stream
                        // footer at the exact expected size and detect overflow.
                        inflated = [UInt8](repeating: 0, count: inflatedCount + 1)
                    }
                    let written = Int(stream.total_out)
                    let status = inflated.withUnsafeMutableBufferPointer { output in
                        stream.next_in = UnsafeMutablePointer(mutating: input + offset + 8)
                        stream.avail_in = uInt(count)
                        stream.next_out = output.baseAddress! + written
                        stream.avail_out = uInt(output.count - written)
                        let status = inflate(&stream, Z_NO_FLUSH)
                        stream.next_in = nil
                        stream.next_out = nil
                        return status
                    }
                    guard stream.avail_in == 0, Int(stream.total_out) <= inflatedCount,
                          status == Z_OK || status == Z_STREAM_END else { return nil }
                    finished = status == Z_STREAM_END
                }
            } else {
                if sawData { endedData = true }
                if kind == 0x49454E44 {
                    guard count == 0, sawData, end + 4 == bytes.count else { return nil }
                    sawEnd = true
                    break
                }
                // PLTE is optional for RGBA; unknown critical chunks are unsafe.
                if bytes[offset + 4] & 32 == 0 && kind != 0x504C5445 { return nil }
            }
            offset = end + 4
        }
        guard sawEnd, finished, Int(stream.total_out) == inflatedCount else { return nil }
        var pixels = Data(count: width * height * 4)
        // Rebuild contiguous rows in the result and sparse rows in their
        // already-inflated storage. The previous row lives through its pass.
        let zeroRow = [UInt8](repeating: 0, count: width * 4)
        let reconstructed = pixels.withUnsafeMutableBytes { output in
            inflated.withUnsafeMutableBufferPointer { scanlines in
                zeroRow.withUnsafeBufferPointer { zeros -> Bool in
                    guard let destination = output.bindMemory(to: UInt8.self).baseAddress,
                          let payload = scanlines.baseAddress, let initial = zeros.baseAddress else { return false }
                    var cursor = 0
                    for (startX, startY, stepX, stepY) in passes {
                        let columns = extent(width, startX, stepX), rows = extent(height, startY, stepY)
                        guard columns > 0, rows > 0 else { continue }
                        let rowBytes = columns * 4
                        var previous = initial
                        for rowIndex in 0..<rows {
                            let filter = payload[cursor]
                            guard filter <= 4 else { return false }
                            let row = payload + cursor + 1
                            cursor += rowBytes + 1
                            let y = startY + rowIndex * stepY
                            let target = destination + (y * width + startX) * 4
                            if stepX == 1 {
                                // The row and its predecessor are contiguous in the final image.
                                target.update(from: row, count: rowBytes)
                                reconstructPNGRGBA8Row(target, prior: previous, count: rowBytes, filter: filter)
                                previous = UnsafePointer(target)
                            } else {
                                // Adam7's sparse passes reuse their still-owned scanline.
                                reconstructPNGRGBA8Row(row, prior: previous, count: rowBytes, filter: filter)
                                for x in 0..<columns {
                                    (target + x * stepX * 4).update(from: row + x * 4, count: 4)
                                }
                                previous = UnsafePointer(row)
                            }
                        }
                    }
                    return true
                }
            }
        }
        return reconstructed ? .still(pixels) : nil
    }

    private static func reconstructPNGRGBA8Row(_ row: UnsafeMutablePointer<UInt8>,
                                              prior: UnsafePointer<UInt8>, count: Int, filter: UInt8) {
        // The caller already validated the filter and set the predecessor for
        // this pass. The first pixel has no left or upper-left neighbor.
        switch filter {
        case 1:
            for i in 4..<count { row[i] &+= row[i - 4] }
        case 2:
            for i in 0..<count { row[i] &+= prior[i] }
        case 3:
            for i in 0..<4 { row[i] &+= prior[i] >> 1 }
            for i in 4..<count {
                row[i] &+= UInt8((UInt16(row[i - 4]) + UInt16(prior[i])) >> 1)
            }
        case 4:
            for i in 0..<4 { row[i] &+= prior[i] }
            for i in 4..<count {
                let left = Int(row[i - 4]), above = Int(prior[i]), corner = Int(prior[i - 4])
                let p = left + above - corner
                let a = abs(p - left), b = abs(p - above), c = abs(p - corner)
                row[i] &+= UInt8(a <= b && a <= c ? left : (b <= c ? above : corner))
            }
        default: break
        }
    }

    // The supported macOS Metal GPU families allow at most 16384 per 2D axis.
    // makeTexture can assert on an invalid descriptor instead of returning nil.
    static func supports2DExtent(width: Int, height: Int) -> Bool {
        (1...16_384).contains(width) && (1...16_384).contains(height)
    }

    nonisolated enum MipmapGeneration {
        case fullChain
        case baseLevelOnly
    }

    nonisolated private enum UploadFailure: Error {
        case allocation
        case mipmapGeneration(String)
    }

    nonisolated enum EncodedPreservedChannelsError: Error, Equatable {
        case emptySource
        case imageSourceUnavailable
        case metadataUnavailable
        case dimensionsOutOfRange(width: Int, height: Int, maximum: Int)
        case nonIdentityOrientation(Int)
        case decodeUnavailable
        case decodedDimensionsMismatch(
            expectedWidth: Int,
            expectedHeight: Int,
            actualWidth: Int,
            actualHeight: Int
        )
        case unsupportedPixelLayout
        case premultipliedPixelLayout
        case textureAllocationFailed(width: Int, height: Int)
        case mipmapGenerationFailed(String)
    }

    static let encodedPreservedChannelsMaximumDimension = 256
    private static let encodedPreservedChannelsMaximumSourceDimension = 4_096

    /// Decodes a bounded encoded source directly into a channel-preserving
    /// texture. This path never consumes an existing color texture because a
    /// premultiplied texture cannot recover source RGB at zero/fractional alpha.
    static func uploadEncodedPreservedChannels(
        _ encodedSource: Data,
        uploadCommandQueue: SceneTextureUploadCommandQueue = .init(),
        device: MTLDevice
    ) -> Result<MTLTexture, EncodedPreservedChannelsError> {
        guard !encodedSource.isEmpty else { return .failure(.emptySource) }
        guard let imageSource = CGImageSourceCreateWithData(
            encodedSource as CFData,
            nil
        ) else {
            return .failure(.imageSourceUnavailable)
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(
            imageSource,
            0,
            nil
        ) as? [CFString: Any],
        let width = exactPositiveInteger(properties[kCGImagePropertyPixelWidth]),
        let height = exactPositiveInteger(properties[kCGImagePropertyPixelHeight]) else {
            return .failure(.metadataUnavailable)
        }
        let maximumSource = encodedPreservedChannelsMaximumSourceDimension
        guard width <= maximumSource, height <= maximumSource else {
            return .failure(.dimensionsOutOfRange(
                width: width,
                height: height,
                maximum: maximumSource
            ))
        }
        let orientation: Int
        if let rawOrientation = properties[kCGImagePropertyOrientation] {
            guard let value = exactPositiveInteger(rawOrientation) else {
                return .failure(.metadataUnavailable)
            }
            orientation = value
        } else {
            orientation = 1
        }
        guard orientation == 1 else {
            return .failure(.nonIdentityOrientation(orientation))
        }
        guard let image = decodeSourceImage(encodedSource) else {
            return .failure(.decodeUnavailable)
        }
        guard image.width == width, image.height == height else {
            return .failure(.decodedDimensionsMismatch(
                expectedWidth: width,
                expectedHeight: height,
                actualWidth: image.width,
                actualHeight: image.height
            ))
        }
        guard let source = sourceRGBA(image) else {
            return .failure(.unsupportedPixelLayout)
        }
        guard image.alphaInfo != .premultipliedFirst,
              image.alphaInfo != .premultipliedLast else {
            return .failure(.premultipliedPixelLayout)
        }
        let maximum = encodedPreservedChannelsMaximumDimension
        let scale = min(1, Double(maximum) / Double(max(width, height)))
        let outputWidth = max(1, Int(Double(width) * scale))
        let outputHeight = max(1, Int(Double(height) * scale))
        let outputRGBA: Data
        if outputWidth == width, outputHeight == height {
            outputRGBA = source
        } else {
            outputRGBA = resampledStraightRGBA(
                source,
                sourceWidth: width,
                sourceHeight: height,
                destinationWidth: outputWidth,
                destinationHeight: outputHeight
            )
        }
        switch makeTexture(
            rgba: outputRGBA,
            width: outputWidth,
            height: outputHeight,
            mipmapGeneration: .fullChain,
            uploadCommandQueue: uploadCommandQueue,
            device: device
        ) {
        case let .success(texture):
            return .success(texture)
        case .failure(.allocation):
            return .failure(.textureAllocationFailed(
                width: outputWidth,
                height: outputHeight
            ))
        case let .failure(.mipmapGeneration(reason)):
            return .failure(.mipmapGenerationFailed(reason))
        }
    }

    static func upload(
        image: CGImage,
        purpose: SceneTextureLoadPurpose,
        maxDimension: Int,
        mipmapGeneration: MipmapGeneration = .fullChain,
        uploadCommandQueue: SceneTextureUploadCommandQueue = .init(),
        device: MTLDevice
    ) -> SceneTextureLoadOutcome {
        guard image.width > 0, image.height > 0 else {
            return .decodeFailed("zero-sized image")
        }

        let extent = uploadExtent(image, maxDimension: maxDimension)
        let width = extent.x, height = extent.y
        guard let rgba = rgbaData(
            image: image,
            width: width,
            height: height,
            purpose: purpose
        ) else {
            return .decodeFailed("CGImage RGBA rasterization failed (\(width)×\(height))")
        }

        switch makeTexture(
            rgba: rgba,
            width: width,
            height: height,
            mipmapGeneration: mipmapGeneration,
            uploadCommandQueue: uploadCommandQueue,
            device: device
        ) {
        case let .success(texture):
            return .loaded(texture)
        case .failure(.allocation):
            return .textureAllocationFailed(width: width, height: height)
        case let .failure(.mipmapGeneration(reason)):
            return .decodeFailed("GPU mipmap generation failed: \(reason)")
        }
    }

    static func uploadExtent(_ image: CGImage, maxDimension: Int) -> SIMD2<Int> {
        let scale = min(1, Double(maxDimension) / Double(max(image.width, image.height)))
        return SIMD2(max(1, Int(Double(image.width) * scale)), max(1, Int(Double(image.height) * scale)))
    }

    private static func exactPositiveInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        let signed = number.int64Value
        guard signed > 0,
              number.compare(NSNumber(value: signed)) == .orderedSame else {
            return nil
        }
        return Int(signed)
    }

    private static func makeTexture(
        rgba: Data,
        width: Int,
        height: Int,
        mipmapGeneration: MipmapGeneration,
        uploadCommandQueue: SceneTextureUploadCommandQueue,
        device: MTLDevice
    ) -> Result<MTLTexture, UploadFailure> {
        let (pixelCount, pixelCountOverflow) = width.multipliedReportingOverflow(
            by: height
        )
        let (byteCount, byteCountOverflow) = pixelCount.multipliedReportingOverflow(
            by: 4
        )
        guard supports2DExtent(width: width, height: height),
              !pixelCountOverflow,
              !byteCountOverflow,
              rgba.count == byteCount else {
            return .failure(.allocation)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: mipmapGeneration == .fullChain
        )
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .shared
        guard let texture = device.makeSceneTexture(descriptor: descriptor) else {
            return .failure(.allocation)
        }
        rgba.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: width * 4
            )
        }
        guard texture.mipmapLevelCount > 1 else { return .success(texture) }
        // Inside an active load batch the generation command joins the batch
        // command buffer (one commit and wait for the whole pass, AS2
        // experiment 1); the caller flushes before any frame can sample.
        if uploadCommandQueue.deferMipmapGenerationIfBatching(texture) {
            return .success(texture)
        }
        // Direct images have no compiled TEX mip-chain authority, so build a
        // complete chain for the shared min/mag/mip sampler. A decoded TEX
        // fallback passes `.baseLevelOnly` when the compiled container has one
        // level and must remain one level after bounded normalization.
        guard let queue = uploadCommandQueue.commandQueue(for: device) else {
            return .failure(.mipmapGeneration("command queue unavailable"))
        }
        guard let commandBuffer = queue.makeCommandBuffer() else {
            return .failure(.mipmapGeneration("command buffer unavailable"))
        }
        guard let encoder = commandBuffer.makeBlitCommandEncoder() else {
            return .failure(.mipmapGeneration("blit encoder unavailable"))
        }
        encoder.generateMipmaps(for: texture)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else {
            return .failure(.mipmapGeneration(
                commandBuffer.error?.localizedDescription ?? "GPU completion failed"
            ))
        }
        return .success(texture)
    }

    static func rgbaData(
        image: CGImage,
        width: Int,
        height: Int,
        purpose: SceneTextureLoadPurpose
    ) -> Data? {
        if purpose.preservesSourceChannels {
            if purpose == .straightAlbedo, imageHasNoAlpha(image) {
                // For an explicitly opaque source, straight and premultiplied
                // RGB are identical because alpha is exactly one. This makes
                // bounded raster/downscale safe without weakening data roles.
                return rasterizedRGBA(
                    image,
                    width: width,
                    height: height
                )
            }
            let needsResize = width != image.width || height != image.height
            guard !needsResize || (purpose == .straightAlbedo
                && width > 0 && height > 0 && width <= image.width && height <= image.height),
                image.alphaInfo != .premultipliedFirst,
                image.alphaInfo != .premultipliedLast else { return nil }
            // Packed source channels are read directly into the output. This
            // preserves transparent RGB without an unpremultiply fallback or a
            // full-size intermediate allocation when a large image is reduced.
            return sourceRGBA(image, width: width, height: height,
                              colorConversion: purpose == .straightAlbedo)
        }
        return rasterizedRGBA(
            image,
            width: width,
            height: height
        )
    }

    static func imageHasNoAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst:
            true
        case .premultipliedLast, .premultipliedFirst, .last, .first, .alphaOnly:
            false
        @unknown default:
            false
        }
    }

    private static func sourceRGBA(
        _ image: CGImage, width: Int? = nil, height: Int? = nil,
        colorConversion: Bool = false
    ) -> Data? {
        let rgb = image.colorSpace?.model == .rgb
        let gray = image.colorSpace?.model == .monochrome
        let bits = image.bitsPerComponent
        let alpha = image.alphaInfo
        let first = alpha == .first || alpha == .premultipliedFirst || alpha == .noneSkipFirst
        let last = alpha == .last || alpha == .premultipliedLast || alpha == .noneSkipLast
        let channels = (rgb ? 3 : 1) + (first || last ? 1 : 0)
        let bytesPerPixel = channels * (bits / 8)
        let outputWidth = width ?? image.width, outputHeight = height ?? image.height
        let rowBytes = image.width.multipliedReportingOverflow(by: bytesPerPixel)
        let sourceBytes = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        let outputPixels = outputWidth.multipliedReportingOverflow(by: outputHeight)
        guard image.width > 0, image.height > 0, outputWidth > 0, outputHeight > 0,
              !rowBytes.overflow, !sourceBytes.overflow, !outputPixels.overflow,
              !outputPixels.partialValue.multipliedReportingOverflow(by: 4).overflow,
              (rgb || gray), (bits == 8 || colorConversion && bits == 16),
              first || last || alpha == .none && bits == 8,
              image.bitsPerPixel == channels * bits,
              image.bytesPerRow >= rowBytes.partialValue,
              image.pixelFormatInfo == .packed, image.decode == nil,
              !image.bitmapInfo.contains(.floatComponents) else { return nil }
        let order = image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
        let little: Bool
        switch order {
        case CGBitmapInfo.byteOrderDefault.rawValue:
            little = false
        case CGBitmapInfo.byteOrder32Big.rawValue where bits == 8 && channels == 4,
             CGBitmapInfo.byteOrder16Big.rawValue where bits == 16 || channels == 2:
            little = false
        case CGBitmapInfo.byteOrder32Little.rawValue where bits == 8 && channels == 4,
             CGBitmapInfo.byteOrder16Little.rawValue where bits == 16 || channels == 2:
            little = true
        default: return nil
        }
        guard image.bitmapInfo.rawValue == alpha.rawValue | order,
              let provider = image.dataProvider?.data,
              CFDataGetLength(provider) >= sourceBytes.partialValue,
              let bytes = CFDataGetBytePtr(provider) else { return nil }
        let data = withExtendedLifetime(provider) {
            if rgb, bits == 8, !little, outputWidth == image.width, outputHeight == image.height {
                if alpha == .last, image.bytesPerRow == rowBytes.partialValue {
                    return Data(bytes: bytes, count: sourceBytes.partialValue)
                }
                if alpha == .noneSkipLast {
                    var rgba = Data(count: outputPixels.partialValue * 4)
                    let status = rgba.withUnsafeMutableBytes { output in
                        let height = vImagePixelCount(outputHeight), width = vImagePixelCount(outputWidth)
                        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes),
                            height: height, width: width, rowBytes: image.bytesPerRow)
                        var target = vImage_Buffer(data: output.baseAddress,
                            height: height, width: width, rowBytes: outputWidth * 4)
                        // RGBX uses the physical last byte for opaque alpha.
                        return vImageOverwriteChannelsWithScalar_ARGB8888(
                            255, &source, &target, 0x1, vImage_Flags(kvImageDoNotTile))
                    }
                    if status == kvImageNoError { return rgba }
                }
            }
            return premultipliedBoxResampledRGBA(
                sourceWidth: image.width, sourceHeight: image.height,
                destinationWidth: outputWidth, destinationHeight: outputHeight
            ) { x, y in
                let pixel = bytes + y * image.bytesPerRow + x * bytesPerPixel
                func channel(_ index: Int) -> Double {
                    if bits == 8 { return Double(pixel[little ? channels - 1 - index : index]) }
                    let a = UInt16(pixel[index * 2]), b = UInt16(pixel[index * 2 + 1])
                    return Double(little ? a | (b << 8) : (a << 8) | b) / 257
                }
                let colorIndex = first ? 1 : 0
                let alphaValue = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
                    ? 255 : channel(first ? 0 : channels - 1)
                let red = channel(colorIndex)
                return SIMD4(red, gray ? red : channel(colorIndex + 1),
                             gray ? red : channel(colorIndex + 2), alphaValue)
            }
        }
        return data
    }

    /// Single rasterisation helper for straight-alpha RGBA uploads; the mip
    /// pipeline passes the image's own dimensions.
    static func rasterizedRGBA(
        _ image: CGImage,
        width: Int,
        height: Int
    ) -> Data? {
        let bytesPerRow = width * 4
        var data = Data(count: bytesPerRow * height)
        let rendered = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let address = buffer.baseAddress,
                  let context = CGContext(
                    data: address,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            // The context default is low-quality interpolation, which
            // quantizes large downscales; 1:1 draws are unaffected.
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return rendered ? data : nil
    }

}

import Foundation
import Metal

nonisolated extension SceneTexContainer {
    /// Payload magic sniffers shared by the tex reader, the texture loader and
    /// the mip uploader; the Format layer is already compiled by every harness
    /// source subset that contains a caller.
    static func isMP4Payload(_ data: Data?) -> Bool {
        guard let data, data.count >= 12 else { return false }
        return data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8)
    }

    static func isWebMPayload(_ data: Data) -> Bool {
        data.starts(with: [0x1A, 0x45, 0xDF, 0xA3])
    }

    static func isVideoPayload(_ data: Data) -> Bool {
        isMP4Payload(data) || isWebMPayload(data)
    }

    static func isEmbeddedImagePayload(_ data: Data) -> Bool {
        data.starts(with: Data([0x89, 0x50, 0x4E, 0x47]))
            || data.starts(with: Data([0xFF, 0xD8, 0xFF]))
    }
}

nonisolated struct SceneTexContainer {
    nonisolated enum ContainerVersion: String {
        case texb0001 = "TEXB0001"
        case texb0002 = "TEXB0002"
        case texb0003 = "TEXB0003"
        case texb0004 = "TEXB0004"
    }

    nonisolated struct Mip {
        let width: Int
        let height: Int
        let depth: Int
        let data: Data

        init(width: Int, height: Int, depth: Int = 1, data: Data) {
            self.width = width
            self.height = height
            self.depth = depth
            self.data = data
        }
    }

    nonisolated struct Image {
        let mips: [Mip]
    }

    nonisolated enum Condition: Hashable, Sendable {
        case boolean(propertyKey: String)
        case equals(propertyKey: String, value: String)

        var propertyKey: String {
            switch self {
            case let .boolean(key), let .equals(key, _): key
            }
        }
    }

    nonisolated struct ConditionalPatch: Sendable {
        let mipLevel: Int
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let data: Data
    }

    nonisolated struct ConditionalVariant: Sendable {
        let id: UInt32
        let condition: Condition
        let mipPatches: [ConditionalPatch]
    }

    static func maximum2DMipCount(width: Int, height: Int) -> Int {
        guard width > 0, height > 0 else { return 0 }
        return Int.bitWidth - max(width, height).leadingZeroBitCount
    }

    static func byteCount2D(width: Int, height: Int, bytesPerElement: Int) -> Int? {
        guard width > 0, height > 0, bytesPerElement > 0 else { return nil }
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: bytesPerElement)
        let (byteCount, sizeOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        return rowOverflow || sizeOverflow ? nil : byteCount
    }

    static func valid2DMipDimensions(_ dimensions: [(Int, Int)]) -> Bool {
        guard let first = dimensions.first,
              dimensions.count <= maximum2DMipCount(width: first.0, height: first.1)
        else { return false }
        return dimensions.enumerated().allSatisfy { level, size in
            size.0 == max(1, first.0 >> level)
                && size.1 == max(1, first.1 >> level)
        }
    }

    static func halvedMappedSize(
        _ mapped: CGSize, physical: (width: Int, height: Int), next: (width: Int, height: Int)
    ) -> CGSize? {
        guard mapped.width > 0, mapped.height > 0,
              mapped.width <= CGFloat(physical.width), mapped.height <= CGFloat(physical.height),
              physical.width == next.width * 2, physical.height == next.height * 2 else { return nil }
        return CGSize(width: mapped.width / 2, height: mapped.height / 2)
    }

    nonisolated struct SpriteFrame {
        let imageIndex: Int
        let duration: Float
        let origin: SIMD2<Float>
        let xAxis: SIMD2<Float>
        let yAxis: SIMD2<Float>
    }

    let format: UInt32
    let flags: UInt32
    let textureWidth: Int
    let textureHeight: Int
    let textureDepth: Int
    let imageWidth: Int
    let imageHeight: Int
    let containerVersion: ContainerVersion
    let freeImageFormat: Int32
    let isVideoMp4: Bool
    let images: [Image]
    let spriteFrames: [SpriteFrame]
    let conditionalVariants: [ConditionalVariant]

    init(
        format: UInt32,
        flags: UInt32,
        textureWidth: Int,
        textureHeight: Int,
        textureDepth: Int = 1,
        imageWidth: Int,
        imageHeight: Int,
        containerVersion: ContainerVersion,
        freeImageFormat: Int32,
        isVideoMp4: Bool,
        images: [Image],
        spriteFrames: [SpriteFrame],
        conditionalVariants: [ConditionalVariant] = []
    ) {
        self.format = format
        self.flags = flags
        self.textureWidth = textureWidth
        self.textureHeight = textureHeight
        self.textureDepth = textureDepth
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.containerVersion = containerVersion
        self.freeImageFormat = freeImageFormat
        self.isVideoMp4 = isVideoMp4
        self.images = images
        self.spriteFrames = spriteFrames
        self.conditionalVariants = conditionalVariants
    }

    var imageCount: Int { images.count }
    var mips: [Mip] { images.first?.mips ?? [] }

    var isAnimated: Bool {
        flags & 4 != 0
    }

    var isVolume: Bool {
        textureDepth > 1 || mips.contains { $0.depth > 1 }
    }

    var metalPixelFormat: MTLPixelFormat? { Self.metalPixelFormat(for: format) }

    static func metalPixelFormat(for format: UInt32) -> MTLPixelFormat? {
        switch format {
        case 4:
            return .bc3_rgba
        case 5:
            return .bc5_rgSnorm
        case 6:
            return .bc2_rgba
        case 7:
            return .bc1_rgba
        default:
            return nil
        }
    }

    var rawMetalPixelFormat: MTLPixelFormat? {
        switch format {
        case 8:
            return .rg8Unorm
        case 9:
            return .r8Unorm
        default:
            return nil
        }
    }

    var rawBytesPerPixel: Int? {
        switch format {
        case 8:
            return 2
        case 9:
            return 1
        default:
            return nil
        }
    }
}

nonisolated struct SceneTexContainerReader {
    nonisolated struct ColorMipPreparation {
        nonisolated enum RawRGBA {
            case maximumLongEdge(Int, projectsWithinLimit: Bool = false)
            case projection(minimumExtent: SIMD2<Int>?)

            func maySkipBase(width: Int, height: Int, imageWidth: Int, imageHeight: Int,
                             hasValidMappedExtent: Bool) -> Bool {
                switch self {
                case let .maximumLongEdge(limit, projectsWithinLimit):
                    let withinLimit = max(width, height) <= limit
                    return withinLimit ? projectsWithinLimit && hasValidMappedExtent : imageWidth == width && imageHeight == height
                case .projection:
                    return selectsTail(width: max(1, imageWidth / 2), height: max(1, imageHeight / 2))
                }
            }

            func hasUsableTail(_ records: [MipRecord], imageWidth: Int, imageHeight: Int) -> Bool {
                let base = records[0]
                if base.width == imageWidth, base.height == imageHeight {
                    return records.dropFirst().contains { selectsTail(width: $0.width, height: $0.height) }
                }
                let tail = records[1]
                guard let mapped = SceneTexContainer.halvedMappedSize(
                    CGSize(width: CGFloat(imageWidth), height: CGFloat(imageHeight)),
                    physical: (base.width, base.height), next: (tail.width, tail.height)
                ) else { return false }
                return selectsTail(width: Int(mapped.width), height: Int(mapped.height))
            }

            private func selectsTail(width: Int, height: Int) -> Bool {
                switch self {
                case let .maximumLongEdge(limit, _): max(width, height) <= limit
                case let .projection(minimum):
                    minimum.map { width >= $0.x && height >= $0.y } ?? true
                }
            }
        }

        let nativeBC: Bool
        var rawRGBA: RawRGBA? = nil

        static let full = Self(nativeBC: false)

        func permitsIndex(format: UInt32) -> Bool {
            switch format {
            case 0: rawRGBA != nil
            case 4, 6, 7: nativeBC
            default: false
            }
        }
    }

    nonisolated enum Prepared {
        case full(SceneTexContainer)
        case indexedColor(ColorMipIndex)
    }

    nonisolated struct ColorMipIndex {
        let format: UInt32
        let flags: UInt32
        let textureWidth: Int
        let textureHeight: Int
        let imageWidth: Int
        let imageHeight: Int
        let mips: [MipRecord]
        fileprivate let containerVersion: SceneTexContainer.ContainerVersion
        fileprivate let freeImageFormat: Int32
        fileprivate let snapshot: Data

        var snapshotByteCount: Int { snapshot.count }
        var layouts: [(width: Int, height: Int, byteCount: Int)] {
            mips.map { ($0.width, $0.height, $0.outputByteCount) }
        }

        func decodedMip(at index: Int) throws -> Data {
            try mips[index].decode(data: snapshot)
        }

        func materialize() throws -> SceneTexContainer {
            let image = try SceneTexContainer.Image(mips: mips.map { try $0.materialize(data: snapshot) })
            return .init(format: format, flags: flags, textureWidth: textureWidth,
                textureHeight: textureHeight, imageWidth: imageWidth, imageHeight: imageHeight,
                containerVersion: containerVersion, freeImageFormat: freeImageFormat, isVideoMp4: false,
                images: [image], spriteFrames: [])
        }
    }

    nonisolated enum ReadError: LocalizedError {
        case invalidHeader
        case invalidMipTable
        case invalidSpriteTable
        case decodedDataBudgetExceeded
        case unsupportedCompression(UInt32)
        case decompressionFailed(expectedSize: Int, actualSize: Int)

        var errorDescription: String? {
            switch self {
            case .invalidHeader:
                return String(localized: "Invalid TEXV0005 texture header.")
            case .invalidMipTable:
                return String(localized: "Invalid TEX mip data table.")
            case .invalidSpriteTable:
                return String(localized: "Invalid TEX sprite frame data table.")
            case .decodedDataBudgetExceeded:
                return String(localized: "The total decoded TEX data exceeds the budget.")
            case let .unsupportedCompression(code):
                return String(localized: "Unsupported TEX mip compression: \(code).")
            case let .decompressionFailed(expectedSize, actualSize):
                return String(localized: "LZ4 decompression failed. Expected \(expectedSize) bytes, got \(actualSize) bytes.")
            }
        }
    }

    private static let headerMagic = Data("TEXV0005\0TEXI0001\0".utf8)
    static let formatHeaderByteCount = headerMagic.count + MemoryLayout<UInt32>.size
    private static let maximumImageCount = 512
    static let maximumMipCount = 32
    static let maximumMipMetadataEntryCount = 32
    static let maximumMipByteCount = 250_000_000
    static let maximumSpriteFrameCount = 65_536
    static let maximumVolumeDimension = 256
    static let maximumVolumeVoxelCount = 16_777_216

    static func rawFormat(inHeader data: Data) -> UInt32? {
        guard data.count >= formatHeaderByteCount, data.starts(with: headerMagic) else { return nil }
        return data.uint32LE(at: headerMagic.count)
    }

    func read(
        data: Data,
        maximumDecodedByteCount: Int = 1_024 * 1_024 * 1_024
    ) throws -> SceneTexContainer {
        switch try readPrepared(data: data, colorMipPreparation: .full, maximumDecodedByteCount: maximumDecodedByteCount) {
        case let .full(container): return container
        case let .indexedColor(index): return try index.materialize()
        }
    }

    func readPrepared(data: Data, colorMipPreparation: ColorMipPreparation, retainsOwnedMP4Snapshot: Bool = false) throws -> Prepared {
        try readPrepared(data: data, colorMipPreparation: colorMipPreparation,
            maximumDecodedByteCount: 1_024 * 1_024 * 1_024, retainsOwnedMP4Snapshot: retainsOwnedMP4Snapshot)
    }

    private func readPrepared(data: Data, colorMipPreparation: ColorMipPreparation, maximumDecodedByteCount: Int,
                              retainsOwnedMP4Snapshot: Bool = false) throws -> Prepared {
        guard data.count >= 55,
              let format = Self.rawFormat(inHeader: data) else {
            throw ReadError.invalidHeader
        }
        let volumeHeader = data.count >= 59
            && data[58] == 0
            && String(data: data[50..<58], encoding: .ascii)?.hasPrefix("TEXB") == true
        let markerOffset = volumeHeader ? 50 : 46
        let markerEnd = markerOffset + 8
        guard markerEnd < data.count,
              data[markerEnd] == 0,
              let rawContainerVersion = String(
                  data: data[markerOffset..<markerEnd],
                  encoding: .ascii
              ),
              let declaredContainerVersion = SceneTexContainer.ContainerVersion(rawValue: rawContainerVersion) else {
            throw ReadError.invalidHeader
        }

        let flags = data.uint32LE(at: 22)
        let textureWidth = Int(data.uint32LE(at: 26))
        let textureHeight = Int(data.uint32LE(at: 30))
        let textureDepth = volumeHeader ? Int(data.uint32LE(at: 42)) : 1
        let imageWidth = Int(data.uint32LE(at: 34))
        let imageHeight = Int(data.uint32LE(at: 38))

        if volumeHeader {
            guard format == 0,
                  flags & 4 == 0,
                  (1 ... Self.maximumVolumeDimension).contains(textureWidth),
                  (1 ... Self.maximumVolumeDimension).contains(textureHeight),
                  (2 ... Self.maximumVolumeDimension).contains(textureDepth),
                  textureWidth * textureHeight <= Self.maximumVolumeVoxelCount / textureDepth,
                  imageWidth == textureWidth * textureDepth,
                  imageHeight == textureHeight,
                  declaredContainerVersion == .texb0004 else {
                throw ReadError.invalidHeader
            }
        }

        var offset = markerEnd + 1
        guard data.count - offset >= 4 else {
            throw ReadError.invalidMipTable
        }
        let imageCount = Int(data.uint32LE(at: offset))
        offset += 4
        guard imageCount > 0, imageCount <= Self.maximumImageCount else {
            throw ReadError.invalidMipTable
        }

        var freeImageFormat: Int32 = -1
        var mipMetadataEntryCount = 0
        let effectiveContainerVersion: SceneTexContainer.ContainerVersion

        switch declaredContainerVersion {
        case .texb0001, .texb0002:
            effectiveContainerVersion = declaredContainerVersion
        case .texb0003:
            guard offset + 4 <= data.count else {
                throw ReadError.invalidMipTable
            }
            freeImageFormat = data.int32LE(at: offset)
            offset += 4
            effectiveContainerVersion = .texb0003
        case .texb0004:
            guard offset + 8 <= data.count else {
                throw ReadError.invalidMipTable
            }
            freeImageFormat = data.int32LE(at: offset)
            offset += 4
            mipMetadataEntryCount = Int(data.uint32LE(at: offset))
            offset += 4
            guard mipMetadataEntryCount <= Self.maximumMipMetadataEntryCount else {
                throw ReadError.invalidMipTable
            }
            effectiveContainerVersion = mipMetadataEntryCount == 0
                ? .texb0003
                : .texb0004
        }

        var images: [SceneTexContainer.Image] = []
        // Bound retained payloads across all images and levels before each
        // copy/decompression, independently of optional cache admission.
        var remainingDecodedBytes = max(0, maximumDecodedByteCount)
        var imageSizes: [SIMD2<Float>] = []
        var conditionalVariants: [SceneTexContainer.ConditionalVariant] = []
        let canIndexColor = colorMipPreparation.permitsIndex(format: format)
            && !volumeHeader && flags & 4 == 0 && imageCount == 1 && mipMetadataEntryCount == 0
        let rawMip = format == 0 && freeImageFormat == -1 ? colorMipPreparation.rawRGBA : nil
        let plainMediaContainer = format == 0 && !volumeHeader && flags & 4 == 0 && imageCount == 1
        if mipMetadataEntryCount > 0, format == 0, freeImageFormat == 13,
           !volumeHeader, flags & 4 == 0, imageCount == 1,
           let table = conditionalTable(data: data, offset: offset, count: mipMetadataEntryCount) {
            offset = table.mipCountOffset
            let parsed = try readConditionalMips(data: data, offset: &offset,
                declarations: table.declarations, remainingDecodedBytes: &remainingDecodedBytes)
            images.append(.init(mips: parsed.mips))
            conditionalVariants = parsed.variants
        } else {
            images.reserveCapacity(imageCount)
            for _ in 0..<imageCount {
                let mipCount = try readMipCount(data: data, offset: &offset)
                func nextRecord() throws -> MipRecord {
                    try readMipRecord(
                        data: data,
                        offset: &offset,
                        containerVersion: effectiveContainerVersion,
                        metadataEntryCount: mipMetadataEntryCount,
                        volumeHeader: volumeHeader,
                        permitsLargeVideoPayload: plainMediaContainer && mipCount == 1,
                        permitsExactRGBA8: format == 0 && freeImageFormat == -1 && !volumeHeader,
                        remainingDecodedBytes: &remainingDecodedBytes
                    )
                }
                let first = try nextRecord()
                let canIndexMipTable = canIndexColor && mipCount > 1 && first.isLZ4
                let hasValidMappedExtent = canIndexMipTable
                    && (1...first.width).contains(imageWidth) && (1...first.height).contains(imageHeight)
                if canIndexMipTable,
                   format != 0 || rawMip.map({ policy in
                       policy.maySkipBase(width: first.width, height: first.height,
                                          imageWidth: imageWidth, imageHeight: imageHeight,
                                          hasValidMappedExtent: hasValidMappedExtent)
                           && first.width == textureWidth && first.height == textureHeight
                           && first.outputByteCount == SceneTexContainer.byteCount2D(
                               width: first.width, height: first.height, bytesPerElement: 4)
                   }) == true {
                    guard first.width == textureWidth, first.height == textureHeight, hasValidMappedExtent else {
                        throw ReadError.invalidMipTable
                    }
                    var records: [MipRecord] = []
                    records.reserveCapacity(mipCount)
                    records.append(first)
                    for _ in 1..<mipCount { records.append(try nextRecord()) }
                    if format != 0 || rawMip.map({ policy in
                        policy.hasUsableTail(records, imageWidth: imageWidth, imageHeight: imageHeight)
                            && SceneTexContainer.valid2DMipDimensions(records.map { ($0.width, $0.height) })
                            && records.allSatisfy { $0.outputByteCount == SceneTexContainer.byteCount2D(
                                width: $0.width, height: $0.height, bytesPerElement: 4) }
                            && first.startsWithRawRGBA(data: data)
                    }) == true {
                        return .indexedColor(.init(format: format, flags: flags, textureWidth: textureWidth,
                            textureHeight: textureHeight, imageWidth: imageWidth, imageHeight: imageHeight,
                            mips: records, containerVersion: effectiveContainerVersion,
                            freeImageFormat: freeImageFormat, snapshot: data))
                    }
                    images.append(.init(mips: try records.map { try $0.materialize(data: data) }))
                } else {
                    var parsedMips: [SceneTexContainer.Mip] = []
                    parsedMips.reserveCapacity(mipCount)
                    parsedMips.append(try first.materialize(data: data, retainsOwnedMP4Snapshot:
                        retainsOwnedMP4Snapshot && plainMediaContainer && mipCount == 1 && mipMetadataEntryCount == 0))
                    for _ in 1..<mipCount { parsedMips.append(try nextRecord().materialize(data: data)) }
                    images.append(.init(mips: parsedMips))
                }
                imageSizes.append(SIMD2(Float(first.width), Float(first.height)))
            }
        }

        if volumeHeader {
            guard imageCount == 1,
                  images[0].mips.count == 1,
                  images[0].mips[0].width == textureWidth,
                  images[0].mips[0].height == textureHeight,
                  images[0].mips[0].depth == textureDepth,
                  freeImageFormat == 13,
                  mipMetadataEntryCount == 0 else {
                throw ReadError.invalidMipTable
            }
        }
        let spriteFrames = flags & 4 == 0
            ? []
            : try readSpriteFrames(data: data, offset: &offset, imageSizes: imageSizes)

        return .full(.init(
            format: format,
            flags: flags,
            textureWidth: textureWidth,
            textureHeight: textureHeight,
            textureDepth: textureDepth,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            containerVersion: effectiveContainerVersion,
            freeImageFormat: freeImageFormat,
            // TEXB0004 metadata also describes conditional PNG images; its
            // entry count is not a media-type discriminator.
            isVideoMp4: format == 0 && SceneTexContainer.isMP4Payload(
                images.first?.mips.first?.data
            ),
            images: images,
            spriteFrames: spriteFrames,
            conditionalVariants: conditionalVariants
        ))
    }

}

import CoreGraphics
import Foundation
import ImageIO
import Metal

nonisolated enum SceneTextureMipUploader {
    static func uploadVolume(
        container: SceneTexContainer,
        purpose: SceneTextureLoadPurpose,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome {
        guard container.isVolume else {
            return .decodeFailed("lookup-table consumer requires a 3D TEX")
        }
        guard purpose.requiresVolumeTexture else {
            return .decodeFailed("3D TEX requires a lookup-table consumer")
        }
        return uploadEmbeddedRGBAVolume(container: container, device: device)
    }

    static func uploadEmbeddedRGBAVolume(
        container: SceneTexContainer,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome {
        guard container.isVolume,
              container.format == 0,
              container.imageCount == 1,
              !container.isAnimated,
              container.spriteFrames.isEmpty,
              container.mips.count == 1,
              let mip = container.mips.first,
              mip.depth == container.textureDepth,
              SceneTexContainer.isEmbeddedImagePayload(mip.data),
              let image = SceneImageTextureUploader.decodeSourceImage(mip.data),
              image.width == mip.width,
              image.height == mip.height * mip.depth,
              let rgba = SceneImageTextureUploader.rgbaData(
                  image: image,
                  width: image.width,
                  height: image.height,
                  purpose: .lookupTable
              ) else {
            return .decodeFailed("3D TEX requires one vertical RGBA slice atlas")
        }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba8Unorm
        descriptor.width = mip.width
        descriptor.height = mip.height
        descriptor.depth = mip.depth
        descriptor.mipmapLevelCount = 1
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeSceneTexture(descriptor: descriptor) else {
            return .textureAllocationFailed(width: mip.width, height: mip.height)
        }
        rgba.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake3D(0, 0, 0, mip.width, mip.height, mip.depth),
                mipmapLevel: 0,
                slice: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: mip.width * 4,
                bytesPerImage: mip.width * mip.height * 4
            )
        }
        return .loaded(texture)
    }

    static func uploadEmbeddedImages(
        _ mips: [SceneTexContainer.Mip],
        device: MTLDevice
    ) -> SceneTextureLoadOutcome? {
        guard let images = decodeEmbeddedImages(mips) else { return nil }
        return uploadEmbeddedImages(images, device: device)
    }

    static func uploadEmbeddedImages(
        _ images: [CGImage],
        device: MTLDevice
    ) -> SceneTextureLoadOutcome? {
        guard let first = images.first,
              (images.count > 1
                || (first.width <= 4096 && first.height <= 4096)),
              SceneTexContainer.valid2DMipDimensions(images.map { ($0.width, $0.height) }) else {
            return nil
        }
        // A parsed multi-level TEX is already the author's bounded sampling
        // product. Keep every compiled level, including a base level wider
        // than the normalization limit used for loose/single-level images.
        // Dropping or resizing that level changes both source detail and the
        // graph's atlas extent; Metal allocation remains the device boundary.
        guard SceneImageTextureUploader.supports2DExtent(width: first.width, height: first.height) else {
            return .decodeFailed("embedded mip extent exceeds Metal 2D limits")
        }
        let descriptor = descriptor(
            pixelFormat: .rgba8Unorm,
            width: first.width,
            height: first.height,
            levelCount: images.count
        )
        guard let texture = device.makeSceneTexture(descriptor: descriptor) else {
            return .textureAllocationFailed(width: first.width, height: first.height)
        }
        for (level, image) in images.enumerated() {
            guard let rgba = SceneImageTextureUploader.rasterizedRGBA(
                image,
                width: image.width,
                height: image.height
            ) else {
                return .decodeFailed("embedded image mip rasterization failed")
            }
            replace(texture: texture, level: level, width: image.width, height: image.height,
                    bytesPerRow: image.width * 4, data: rgba)
        }
        return .loaded(texture)
    }

    static func uploadEmbeddedDataImages(
        _ mips: [SceneTexContainer.Mip],
        purpose: SceneTextureLoadPurpose,
        maximumDimension: Int = 4096,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome? {
        guard let images = decodeEmbeddedImages(mips) else { return nil }
        return uploadEmbeddedDataImages(
            images,
            purpose: purpose,
            maximumDimension: maximumDimension,
            device: device
        )
    }

    static func uploadEmbeddedDataImages(
        _ images: [CGImage],
        purpose: SceneTextureLoadPurpose,
        maximumDimension: Int = 4096,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome? {
        guard purpose.preservesSourceChannels,
              maximumDimension > 0 else { return nil }
        guard SceneTexContainer.valid2DMipDimensions(images.map { ($0.width, $0.height) }) else {
            return nil
        }
        // Compiled mip chains already define the author's sampling product.
        // Match color uploads: retain all authored levels, including padded
        // bases above the loose-image normalization limit.
        guard let source = images.first,
              images.count > 1
                || (source.width <= maximumDimension && source.height <= maximumDimension)
        else { return nil }
        let selectedImages = images
        guard let first = selectedImages.first else { return nil }
        guard SceneImageTextureUploader.supports2DExtent(width: first.width, height: first.height) else {
            return .decodeFailed("embedded data mip extent exceeds Metal 2D limits")
        }
        let descriptor = descriptor(
            pixelFormat: .rgba8Unorm,
            width: first.width,
            height: first.height,
            levelCount: selectedImages.count
        )
        guard let texture = device.makeSceneTexture(descriptor: descriptor) else {
            return .textureAllocationFailed(width: first.width, height: first.height)
        }
        for (level, image) in selectedImages.enumerated() {
            guard let data = SceneImageTextureUploader.rgbaData(
                image: image,
                width: image.width,
                height: image.height,
                purpose: purpose
            ) else {
                return .decodeFailed("embedded data image mip rasterization failed")
            }
            replace(
                texture: texture,
                level: level,
                width: image.width,
                height: image.height,
                bytesPerRow: image.width * 4,
                data: data
            )
        }
        return .loaded(texture)
    }

    static func decodeEmbeddedImages(
        _ mips: [SceneTexContainer.Mip]
    ) -> [CGImage]? {
        decodeEmbeddedImages(mips.map(\.data))
    }

    static func embeddedImagePixelSize(_ data: Data) -> CGSize? {
        guard SceneTexContainer.isEmbeddedImagePayload(data) else { return nil }
        return SceneImageTextureUploader.sourceImageSize(data, requiringSupported2DExtent: true)
    }

    static func decodeEmbeddedImages(_ payloads: [Data]) -> [CGImage]? {
        let images = payloads.compactMap(decodeEmbeddedImage)
        return images.count == payloads.count ? images : nil
    }

    static func decodeEmbeddedImage(_ payload: Data) -> CGImage? {
        guard SceneTexContainer.isEmbeddedImagePayload(payload) else { return nil }
        return SceneImageTextureUploader.decodeSourceImage(payload, requiringSupported2DExtent: true)
    }

    static func overwriteConditionalPatches(
        _ patches: [SceneTexContainer.ConditionalPatch],
        texture: MTLTexture,
        purpose: SceneTextureLoadPurpose
    ) {
        // Decode one whole variant before touching the candidate, so a bad
        // image in a later mip cannot leave only part of that variant active.
        var pixels: [Data] = []
        pixels.reserveCapacity(patches.count)
        for patch in patches {
            guard let image = SceneImageTextureUploader.decodeSourceImage(
                patch.data, requiringSupported2DExtent: true
            ), image.width == patch.width, image.height == patch.height,
                let rgba = SceneImageTextureUploader.rgbaData(
                    image: image, width: patch.width, height: patch.height, purpose: purpose
                ) else { return }
            pixels.append(rgba)
        }
        for (patch, rgba) in zip(patches, pixels) {
            replace(texture: texture, level: patch.mipLevel,
                    width: patch.width, height: patch.height, bytesPerRow: patch.width * 4,
                    data: rgba, x: patch.x, y: patch.y)
        }
    }

    static func uploadRaw(
        container: SceneTexContainer,
        pixelFormat: MTLPixelFormat,
        bytesPerPixel: Int,
        baseMip: Int = 0,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome {
        uploadRaw(
            container: container,
            pixelFormat: pixelFormat,
            bytesPerPixel: bytesPerPixel,
            baseMip: baseMip,
            premultiply: false,
            device: device
        )
    }

    static func uploadRawRGBA(
        container: SceneTexContainer,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome {
        guard let first = container.mips.first else {
            return .decodeFailed("TEX container has no mip data")
        }
        guard !SceneTexContainer.isVideoPayload(first.data) else { return .texContainsVideoPayload }
        let mips = croppedStaticRawMips(container: container, bytesPerPixel: 4)
        return uploadRaw(
            container: container,
            mips: mips,
            pixelFormat: .rgba8Unorm,
            bytesPerPixel: 4,
            premultiply: true,
            device: device
        )
    }

    static func uploadRawRGBA(
        index: SceneTexContainerReader.ColorMipIndex,
        baseMip: Int,
        purpose: SceneTextureLoadPurpose,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome {
        guard !purpose.requiresVolumeTexture else {
            return .decodeFailed("lookup-table consumer requires a 3D TEX")
        }
        return uploadVerifiedRaw(layouts: index.mips.map { ($0.width, $0.height) }, pixelFormat: .rgba8Unorm, bytesPerPixel: 4,
            baseMip: baseMip, premultiply: !purpose.preservesSourceChannels,
            device: device, decode: index.decodedMip(at:))
    }

    private static func uploadRaw(
        container: SceneTexContainer,
        mips: [SceneTexContainer.Mip]? = nil,
        pixelFormat: MTLPixelFormat,
        bytesPerPixel: Int,
        baseMip: Int = 0,
        premultiply: Bool,
        device: MTLDevice
    ) -> SceneTextureLoadOutcome {
        let mips = mips ?? container.mips
        let layouts = mips.map { (width: $0.width, height: $0.height) }
        guard SceneTexContainer.valid2DMipDimensions(layouts) else {
            return .decodeFailed("TEX container has an invalid mip chain")
        }
        for mip in mips {
            guard let expected = SceneTexContainer.byteCount2D(
                width: mip.width, height: mip.height, bytesPerElement: bytesPerPixel
            ), mip.data.count == expected else {
                return .decodeFailed("raw mip data does not match its stored pixel layout")
            }
        }
        return uploadVerifiedRaw(layouts: layouts,
            pixelFormat: pixelFormat, bytesPerPixel: bytesPerPixel, baseMip: baseMip,
            premultiply: premultiply, device: device) { mips[$0].data }
    }

    private static func uploadVerifiedRaw(
        layouts: [(width: Int, height: Int)],
        pixelFormat: MTLPixelFormat,
        bytesPerPixel: Int,
        baseMip: Int,
        premultiply: Bool,
        device: MTLDevice,
        decode: (Int) throws -> Data
    ) -> SceneTextureLoadOutcome {
        let uploadMips = layouts.dropFirst(baseMip)
        guard let first = uploadMips.first else {
            return .decodeFailed("TEX container has an invalid mip chain")
        }
        guard SceneImageTextureUploader.supports2DExtent(width: first.width, height: first.height) else {
            return .decodeFailed("raw mip extent exceeds Metal 2D limits")
        }
        let textureDescriptor = descriptor(
            pixelFormat: pixelFormat,
            width: first.width,
            height: first.height,
            levelCount: uploadMips.count
        )
        guard let texture = device.makeSceneTexture(descriptor: textureDescriptor) else {
            return .textureAllocationFailed(width: first.width, height: first.height)
        }
        do {
            for level in uploadMips.indices {
                let mip = uploadMips[level]
                let decoded = try decode(level)
                let data = premultiply ? premultipliedRGBA(decoded) : decoded
                replace(texture: texture, level: level - baseMip, width: mip.width, height: mip.height,
                        bytesPerRow: mip.width * bytesPerPixel, data: data)
            }
        } catch {
            return .decodeFailed(error.localizedDescription)
        }
        return .loaded(texture)
    }

    private static func croppedStaticRawMips(
        container: SceneTexContainer,
        bytesPerPixel: Int
    ) -> [SceneTexContainer.Mip] {
        guard container.imageCount == 1,
              !container.isAnimated,
              container.imageWidth > 0,
              container.imageHeight > 0 else {
            return container.mips
        }
        // The authored crop can reach 1x1 before the stored chain. Only these
        // levels contribute bytes to the texture; unused tails cannot reject it.
        let levelCount = SceneTexContainer.maximum2DMipCount(
            width: container.imageWidth, height: container.imageHeight
        )
        let selectedMips = container.mips.prefix(levelCount)
        guard SceneTexContainer.valid2DMipDimensions(
            selectedMips.map { ($0.width, $0.height) }
        ) else { return container.mips }
        let dimensions = selectedMips.enumerated().map { level, mip in
            let targetWidth = max(1, container.imageWidth >> level)
            let targetHeight = max(1, container.imageHeight >> level)
            return (targetWidth, targetHeight, mip)
        }
        guard dimensions.allSatisfy({ targetWidth, targetHeight, mip in
            targetWidth <= mip.width
                && targetHeight <= mip.height
                && SceneTexContainer.byteCount2D(
                    width: mip.width, height: mip.height, bytesPerElement: bytesPerPixel
                ) == mip.data.count
        }), dimensions.contains(where: { targetWidth, targetHeight, mip in
            targetWidth != mip.width || targetHeight != mip.height
        }) else {
            return container.mips
        }
        return dimensions.map { targetWidth, targetHeight, mip in
            let sourceBytesPerRow = mip.width * bytesPerPixel
            let targetBytesPerRow = targetWidth * bytesPerPixel
            var cropped = Data(capacity: targetBytesPerRow * targetHeight)
            for row in 0 ..< targetHeight {
                let start = row * sourceBytesPerRow
                cropped.append(mip.data[start ..< (start + targetBytesPerRow)])
            }
            return .init(width: targetWidth, height: targetHeight, data: cropped)
        }
    }

    private static func descriptor(
        pixelFormat: MTLPixelFormat,
        width: Int,
        height: Int,
        levelCount: Int
    ) -> MTLTextureDescriptor {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.mipmapLevelCount = levelCount
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        return descriptor
    }

    private static func replace(
        texture: MTLTexture,
        level: Int,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        data: Data,
        x: Int = 0,
        y: Int = 0
    ) {
        data.withUnsafeBytes { buffer in
            texture.replace(
                region: MTLRegionMake2D(x, y, width, height),
                mipmapLevel: level,
                withBytes: buffer.baseAddress!,
                bytesPerRow: bytesPerRow
            )
        }
    }

    /// Single straight-alpha → premultiplied RGBA helper; the compressed
    /// uploader reuses it instead of keeping a second copy.
    static func premultipliedRGBA(_ data: Data) -> Data {
        var output = data
        output.withUnsafeMutableBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            while offset + 3 < raw.count {
                let alpha = UInt16(bytes[offset + 3])
                bytes[offset] = UInt8((UInt16(bytes[offset]) * alpha + 127) / 255)
                bytes[offset + 1] = UInt8((UInt16(bytes[offset + 1]) * alpha + 127) / 255)
                bytes[offset + 2] = UInt8((UInt16(bytes[offset + 2]) * alpha + 127) / 255)
                offset += 4
            }
        }
        return output
    }
}

import Foundation
import Metal

// 发射点按 alpha 加权抽取（构建期前缀和 + 采样期二分查找）。按 alpha 加权为 project-owned
// bounded approximation：官方像素权重语义未定案（alpha 加权 / 等权 / alpha×亮度三候选），
// 黑盒三贴图实验待判别，合同与退役条件见 client-runtime-static-forensics.md §5.13；
// 若判别为等权/亮度加权，本实现整体替换。
nonisolated struct SceneParticleLayerImageEmissionMap: Sendable {
    private static let maximumPixelCount = 1_048_576
    nonisolated private struct Pixel: Sendable {
        let index: UInt32
        let cumulativeWeight: UInt32
    }

    nonisolated private enum Source: Sendable {
        case bitmap(
            pixels: [Pixel], bucketStarts: [Int], bucketShift: Int,
            width: Int, height: Int, size: SIMD2<Double>
        )
        case points([SIMD3<Double>])
    }

    private let source: Source

    nonisolated init?(texture: MTLTexture, sourceSize: SIMD2<Double>) {
        guard texture.textureType == .type2D,
              texture.depth == 1, texture.arrayLength == 1, texture.sampleCount == 1,
              texture.width > 0, texture.height > 0,
              texture.width <= Self.maximumPixelCount / texture.height,
              texture.storageMode == .shared || texture.storageMode == .managed,
              sourceSize.x.isFinite, sourceSize.y.isFinite,
              sourceSize.x > 0, sourceSize.y > 0 else { return nil }
        let bytes: Data
        switch texture.pixelFormat {
        case .rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm, .bgra8Unorm_srgb:
            var pixels = Data(count: texture.width * texture.height * 4)
            pixels.withUnsafeMutableBytes { buffer in
                texture.getBytes(
                    buffer.baseAddress!, bytesPerRow: texture.width * 4,
                    from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                    mipmapLevel: 0
                )
            }
            bytes = pixels
        case .bc1_rgba, .bc2_rgba, .bc3_rgba:
            // Only this bounded CPU consumer needs RGBA. Keep the published
            // source compressed and reuse the loader's decoder at preparation.
            let format: SceneBCTextureDecoder.Format = texture.pixelFormat == .bc1_rgba
                ? .bc1 : (texture.pixelFormat == .bc2_rgba ? .bc2 : .bc3)
            let blocksWide = (texture.width + 3) / 4
            let blocksHigh = (texture.height + 3) / 4
            var blocks = Data(count: blocksWide * blocksHigh * format.bytesPerBlock)
            blocks.withUnsafeMutableBytes { buffer in
                texture.getBytes(
                    buffer.baseAddress!, bytesPerRow: blocksWide * format.bytesPerBlock,
                    from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                    mipmapLevel: 0
                )
            }
            guard let decoded = SceneBCTextureDecoder.decode(
                blockData: blocks, storedWidth: texture.width, storedHeight: texture.height,
                imageWidth: texture.width, imageHeight: texture.height, format: format
            ) else { return nil }
            bytes = decoded.rgba
        default:
            return nil
        }
        // Pixel indices and exact alpha sums fit UInt32: admission limits
        // the bitmap to 2^20 pixels and the maximum sum is 255 times that.
        var pixels: [Pixel] = []
        var weight: UInt32 = 0
        bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for index in 0 ..< (texture.width * texture.height) {
                let alpha = buffer[index * 4 + 3]
                guard alpha > 0 else { continue }
                weight += UInt32(alpha)
                pixels.append(Pixel(index: UInt32(index), cumulativeWeight: weight))
            }
        }
        guard !pixels.isEmpty else { return nil }
        var bucketStarts: [Int] = []
        // At most 256 weighted intervals for large maps; each bound is the
        // first pixel reaching that interval. The monotone cursor adds
        // at most 257 bounds, including the final search endpoint.
        let shift = max(0, UInt32.bitWidth - weight.leadingZeroBitCount - 8)
        if pixels.count >= 16_384 {
            bucketStarts.reserveCapacity(Int(weight >> shift) + 2)
            bucketStarts.append(0)
            var boundary = UInt32(1) << shift
            let intervalWidth = boundary
            for (index, pixel) in pixels.enumerated() {
                while pixel.cumulativeWeight >= boundary {
                    bucketStarts.append(index)
                    boundary += intervalWidth
                }
            }
            bucketStarts.append(pixels.count - 1)
        }
        source = .bitmap(pixels: pixels, bucketStarts: bucketStarts, bucketShift: shift,
                         width: texture.width, height: texture.height, size: sourceSize)
    }

    nonisolated init(positions: [SIMD3<Double>]) {
        source = .points(positions.filter { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
    }

    nonisolated func sample(using random: inout SceneParticleRandomGenerator) -> SIMD3<Double>? {
        switch source {
        case let .points(positions):
            guard !positions.isEmpty else { return nil }
            let target = random.unit() * Double(positions.count)
            return positions[min(Int(target), positions.count - 1)]
        case let .bitmap(pixels, bucketStarts, shift, width, height, size):
            let target = UInt32(random.unit() * Double(pixels[pixels.count - 1].cumulativeWeight))
            let bucket = Int(target >> shift)
            var low = bucketStarts.isEmpty ? 0 : bucketStarts[bucket]
            var high = bucketStarts.isEmpty ? pixels.count - 1 : bucketStarts[bucket + 1]
            while low < high {
                let mid = (low + high) / 2
                // Every prefix is an exact integer. Truncating the target keeps
                // the same first strictly larger prefix.
                if pixels[mid].cumulativeWeight <= target {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            let index = Int(pixels[low].index)
            return SIMD3(
                (Double(index % width) + 0.5) / Double(width) * size.x - size.x * 0.5,
                size.y * 0.5 - (Double(index / width) + 0.5) / Double(height) * size.y,
                0
            )
        }
    }
}

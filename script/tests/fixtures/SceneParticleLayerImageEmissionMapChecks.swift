import Foundation
import Metal

enum SceneParticleLayerImageEmissionMapChecks {
    static func pointsMatch() -> Bool {
        let empty = SceneParticleLayerImageEmissionMap(positions: [.init(.nan, 0, 0)])
        var random = SceneParticleRandomGenerator(state: 73)
        guard empty.sample(using: &random) == nil, random.state == 73 else { return false }
        let points: [SIMD3<Double>] = [.init(1, 2, 3), .zero, .init(-1, -2, -3)]
        let map = SceneParticleLayerImageEmissionMap(positions: points + [.init(0, .infinity, 0)])
        var expectedRandom = random
        for _ in 0..<64 {
            let target = expectedRandom.unit() * Double(points.count)
            let selected = points.indices.first { Double($0 + 1) > target } ?? (points.count - 1)
            guard map.sample(using: &random) == points[selected],
                  expectedRandom.state == random.state else { return false }
        }
        return true
    }

    static func bitmapMatches() -> [String: Any] {
        guard let device = MTLCreateSystemDefaultDevice() else {
            return ["metalUnavailable": true]
        }
        return [
            "metalUnavailable": false,
            "zeroAlphaIsEmpty": check(device, width: 13, height: 3, format: .rgba8Unorm) { _ in 0 },
            "onlyOpaquePixel": check(device, width: 5, height: 3, format: .bgra8Unorm) {
                $0 == 6 ? 255 : 0
            },
            "mixedAlphaOddSize": check(device, width: 11, height: 9, format: .bgra8Unorm_srgb) {
                UInt8(($0 * 201) % 255)
            },
            "denseMapCrossesWeightIntervals": check(device, width: 149, height: 139, format: .rgba8Unorm) {
                $0.isMultiple(of: 11) ? 0 : UInt8(1 + ($0 * 113) % 255)
            },
            "exactIntervalAndPixelBoundary": check(device, width: 128, height: 128, format: .rgba8Unorm) { _ in 4 },
        ]
    }

    private static func check(
        _ device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat,
        alpha: (Int) -> UInt8
    ) -> Bool {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return false }
        let size = SIMD2<Double>(17.3, 2492.1148)
        var pixels: [UInt8] = []
        var indices: [Int] = []
        var sums: [Double] = []
        var total = 0.0
        for index in 0 ..< (width * height) {
            let weight = alpha(index)
            pixels.append(contentsOf: [193, 238, 55, weight])
            if weight > 0 {
                indices.append(index)
                total += Double(weight)
                sums.append(total)
            }
        }
        pixels.withUnsafeBytes {
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: width * 4
            )
        }
        let map = SceneParticleLayerImageEmissionMap(texture: texture, sourceSize: size)
        guard !sums.isEmpty else { return map == nil }
        guard let map else { return false }
        // Seed the first unit() at exactly zero, then traverse interior intervals.
        var actualRandom = SceneParticleRandomGenerator(state: 0 &- 0x9E3779B97F4A7C15)
        var expectedRandom = actualRandom
        for trial in 0..<128 {
            // SplitMix seed with unit() == 0.5, which lands on an exact pixel
            // and bucket boundary in the uniform dense fixture.
            if trial == 1 {
                actualRandom.state = 0x2fedf1efce1d5545
                expectedRandom = actualRandom
            }
            let target = expectedRandom.unit() * total
            let index = indices[sums.firstIndex { $0 > target } ?? (sums.count - 1)]
            let expected = SIMD3(
                (Double(index % width) + 0.5) / Double(width) * size.x - size.x * 0.5,
                size.y * 0.5 - (Double(index / width) + 0.5) / Double(height) * size.y,
                0
            )
            guard let actual = map.sample(using: &actualRandom),
                  expectedRandom.state == actualRandom.state,
                  actual.x.bitPattern == expected.x.bitPattern,
                  actual.y.bitPattern == expected.y.bitPattern,
                  actual.z.bitPattern == expected.z.bitPattern else { return false }
        }
        return true
    }
}

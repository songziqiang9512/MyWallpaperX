import CoreGraphics
import Foundation
import Metal

/// Immutable, scene/device-scoped built-in texture preparation. The launch worker
/// generates only demanded substitutes; surfaces share the completed textures
/// and normal frames only publish these frozen states. Failures remain local
/// and may be retried by a new preparation, never by the frame loop.
nonisolated struct SceneStockNoiseTextureStore {
    let deviceRegistryID: UInt64?
    let states: [SceneSystemProviderTextureIdentity: SceneTextureProviderState]

    static let empty = Self(deviceRegistryID: nil, states: [:])
    private static let side = 256

    private init(
        deviceRegistryID: UInt64?,
        states: [SceneSystemProviderTextureIdentity: SceneTextureProviderState]
    ) {
        self.deviceRegistryID = deviceRegistryID
        self.states = states
    }

    init(
        assetStates: [SceneAssetTextureIdentity: SceneAssetTextureLaunchState],
        systemDemands: Set<SceneSystemProviderTextureIdentity> = [],
        device: MTLDevice,
        uploadCommandQueue: SceneTextureUploadCommandQueue = .init(),
        cancellationCheck: () throws -> Void = {}
    ) throws {
        try cancellationCheck()
        // Asset catalog absence is authoritative. Present, pending, invalid,
        // and unknown assets cannot request a synthetic substitute.
        let demands = SceneStockTextureSemanticRegistry.noiseTexturePaths.compactMap { name in
            let identity = SceneSystemProviderTextureIdentity(name: name, purpose: .noise)
            let asset = SceneAssetTextureIdentity(virtualPath: name, purpose: .noise)!
            if systemDemands.contains(identity) { return identity }
            guard case .absent? = assetStates[asset] else { return nil }
            return identity
        }
        var states = Dictionary(uniqueKeysWithValues: demands.map {
            ($0, SceneTextureProviderState.unavailable)
        })
        var textures: [(SceneSystemProviderTextureIdentity, MTLTexture)] = []
        for demand in demands {
            try cancellationCheck()
            if let texture = Self.makeTexture(name: demand.name, device: device) {
                textures.append((demand, texture))
            }
        }
        try cancellationCheck()
        if !textures.isEmpty,
           let queue = uploadCommandQueue.commandQueue(for: device),
           let command = queue.makeCommandBuffer(),
           let blit = command.makeBlitCommandEncoder() {
            // One bounded upload batch, one completion barrier, using the
            // same upload queue owner as other Scene static resources.
            for (_, texture) in textures { blit.generateMipmaps(for: texture) }
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try cancellationCheck()
            if command.status == .completed, command.error == nil {
                for (identity, texture) in textures {
                    states[identity] = .ready(Self.publication(texture, identity: identity))
                }
            }
        }
        let checkerDemands = systemDemands.filter { $0.name == SceneSystemProviderTextureIdentity.missingMaterialTextureName }
        if !checkerDemands.isEmpty {
            let checker = Self.makeMissingTexture(device: device)
            for identity in checkerDemands {
                states[identity] = checker.map {
                    .ready(Self.publication($0, identity: identity, sampling: .init(texFlags: 1)))
                } ?? .unavailable
            }
        }
        try cancellationCheck()
        self.init(deviceRegistryID: device.registryID, states: states)
    }

    private static func publication(
        _ texture: MTLTexture,
        identity: SceneSystemProviderTextureIdentity, sampling: SceneTextureSampling = .linearClamp
    ) -> SceneTextureProviderPublication {
        let size = CGSize(width: texture.width, height: texture.height)
        return SceneTextureProviderPublication(
            requestIdentity: .system(identity),
            candidate: SceneTextureCandidate(
                texture: texture,
                identity: .builtIn(name: identity.name),
                generation: .immutable(revision: 1),
                purpose: identity.purpose,
                content: identity.purpose.isDataPurpose ? .data : .color(.resolved(.opaque)),
                physicalSize: size,
                mappedSize: size,
                uvTransform: .identity,
                sampling: sampling
            ),
            contentGeneration: 1
        )
    }

    // MARK: - Generation

    private static func makeMissingTexture(device: MTLDevice) -> MTLTexture? {
        let side = 6
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false
        )
        descriptor.storageMode = .managed
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeSceneTexture(descriptor: descriptor) else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0 ..< side {
            for x in 0 ..< side {
                let index = (y * side + x) * 4
                let yellow: UInt8 = (x + y).isMultiple(of: 2) ? 0 : 255
                pixels[index] = yellow
                pixels[index + 1] = yellow
                pixels[index + 3] = 255
            }
        }
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: side * 4)
        }
        return texture
    }

    private static func makeTexture(
        name: String,
        device: MTLDevice
    ) -> MTLTexture? {
        let side = Self.side
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: side,
            height: side,
            mipmapped: true
        )
        descriptor.usage = [.shaderRead]
        // replace(region:) requires CPU-visible storage; private textures
        // reject the upload (AGX driver crash observed 2026-09-26).
        descriptor.storageMode = .managed
        guard let texture = device.makeSceneTexture(descriptor: descriptor) else { return nil }

        var pixels = [UInt8](repeating: 0, count: side * side)
        let seed = Self.seed(for: name)
        if name.contains("clouds") {
            fillCloudNoise(&pixels, side: side, seed: seed)
        } else if name.contains("perlin") {
            fillCloudNoise(&pixels, side: side, seed: seed, octaves: 5)
        } else if name.contains("voronoi") {
            fillVoronoi(&pixels, side: side, seed: seed)
        } else {
            fillUniformNoise(&pixels, seed: seed)
        }

        pixels.withUnsafeBytes { raw in
            texture.replace(
                region: MTLRegion(
                    origin: .init(x: 0, y: 0, z: 0),
                    size: .init(width: side, height: side, depth: 1)
                ),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: side
            )
        }
        return texture
    }

    private static func seed(for name: String) -> UInt64 {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        for byte in name.utf8 {
            seed = (seed ^ UInt64(byte)) &* 0xBF58_476D_1CE4_E5B9
            seed = (seed << 7) | (seed >> 57)
        }
        return seed
    }

    private static func next(_ seed: inout UInt64) -> Float {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        // Float represents these 24 bits exactly. Match the divisor to the
        // retained width so values cover [0, 1), including the upper half.
        let bits = UInt32(truncatingIfNeeded: seed >> 40)
        return Float(bits) / 16_777_216
    }

    /// Tileable multi-octave value noise. Stock noise must wrap at the
    /// edges: authored shaders scroll these textures indefinitely
    /// (`coords + time * speed`), and a non-wrapping texture would show a
    /// visible seam band crossing the layer every cycle.
    private static func fillCloudNoise(
        _ pixels: inout [UInt8],
        side: Int,
        seed: UInt64,
        octaves: Int = 4
    ) {
        var state = seed
        typealias Axis = (Int, Int, Float)
        var grids: [(grid: [Float], axis: [Axis], resolution: Int, amplitude: Double)] = []
        var amplitude = 1.0, weight = 0.0
        for octave in 0..<octaves {
            let resolution = 1 << (octave + 2) // 4, 8, 16, 32
            var grid = [Float](repeating: 0, count: resolution * resolution)
            for index in grid.indices { grid[index] = next(&state) }
            let axis = (0..<side).map { pixel -> Axis in
                let point = Float(pixel) / Float(side) * Float(resolution)
                let first = Int(point) % resolution
                let f = point - point.rounded(.down)
                return (first, (first + 1) % resolution, f * f * (3 - 2 * f))
            }
            grids.append((grid, axis, resolution, amplitude))
            weight += amplitude
            amplitude *= 0.5
        }
        // Accumulate one scanline in original octave order.
        var row = [Double](repeating: 0, count: side)
        for y in 0..<side {
            for (grid, axis, resolution, amplitude) in grids {
                let (y0, y1, ty) = axis[y]
                let topRow = y0 * resolution
                let bottomRow = y1 * resolution
                for x in 0..<side {
                    let (x0, x1, tx) = axis[x]
                    let top = grid[topRow + x0] * (1 - tx) + grid[topRow + x1] * tx
                    let bottom = grid[bottomRow + x0] * (1 - tx) + grid[bottomRow + x1] * tx
                    row[x] += Double(top * (1 - ty) + bottom * ty) * amplitude
                }
            }
            for x in 0..<side {
                pixels[y * side + x] = UInt8(min(255, max(0, row[x] / weight * 255)))
                row[x] = 0
            }
        }
    }

    private static func fillVoronoi(
        _ pixels: inout [UInt8],
        side: Int,
        seed: UInt64
    ) {
        var state = seed
        let pointCount = 24
        var points: [(Float, Float)] = []
        for _ in 0..<pointCount {
            points.append((next(&state), next(&state)))
        }
        // Squared distance and rounded sqrt are monotone. We only need
        // the roots of the two smallest distances, not all wrap candidates.
        func nearestWraps(_ sample: Float, _ point: Float) -> (Float, Float) {
            let dx0 = sample - (point - 1)
            let dx1 = sample - point
            let dx2 = sample - (point + 1)
            let a = dx0 * dx0, b = dx1 * dx1, c = dx2 * dx2
            let lower = min(a, b)
            return (min(lower, c), max(lower, min(max(a, b), c)))
        }
        var offsetsX: [(Float, Float)] = []
        offsetsX.reserveCapacity(side * pointCount)
        for x in 0..<side {
            let nx = Float(x) / Float(side)
            for (px, _) in points {
                offsetsX.append(nearestWraps(nx, px))
            }
        }
        var offsetsY = [(Float, Float)](repeating: (0, 0), count: pointCount)
        for y in 0..<side {
            let ny = Float(y) / Float(side)
            for index in points.indices {
                offsetsY[index] = nearestWraps(ny, points[index].1)
            }
            for x in 0..<side {
                var bestSquared = Float.greatestFiniteMagnitude
                var secondSquared = Float.greatestFiniteMagnitude
                let offset = x * pointCount
                for i in points.indices {
                    // Taking one periodic image would change the second neighbor.
                    let (bestX, nextX) = offsetsX[offset + i]
                    let (bestY, nextY) = offsetsY[i]
                    let first = bestX + bestY
                    let second = min(nextX + bestY, bestX + nextY)
                    if first < bestSquared {
                        secondSquared = min(bestSquared, second)
                        bestSquared = first
                    } else if first < secondSquared {
                        secondSquared = first
                    }
                }
                let best = bestSquared.squareRoot()
                let second = secondSquared.squareRoot()
                let edge = min(1, max(0, (second - best) * 4))
                pixels[y * side + x] = UInt8(edge * 255)
            }
        }
    }

    private static func fillUniformNoise(
        _ pixels: inout [UInt8],
        seed: UInt64
    ) {
        var state = seed
        for index in pixels.indices {
            pixels[index] = UInt8(next(&state) * 255)
        }
    }
}

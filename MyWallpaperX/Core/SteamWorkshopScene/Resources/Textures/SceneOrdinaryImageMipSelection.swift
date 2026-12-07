import Foundation
import simd

nonisolated enum SceneOrdinaryImageMipSelection: Sendable {
    case maximumLongEdge(Int)
    case minimumExtent(SIMD2<Int>)
    case modelAlbedo(minimumBaseLongEdge: Int)

    func baseIndex(in sizes: [(width: Int, height: Int)], maximumSingleLevelDimension: Int) -> Int {
        let index: Int
        switch self {
        case let .maximumLongEdge(limit):
            index = sizes.firstIndex { max($0.width, $0.height) <= limit } ?? 0
        case let .minimumExtent(extent):
            index = sizes.lastIndex { $0.width >= extent.x && $0.height >= extent.y } ?? 0
        case let .modelAlbedo(minimum):
            guard sizes.count > 1, max(sizes[0].width, sizes[0].height) >= minimum else { return 0 }
            index = 1
        }
        // A compiled chain can exceed the loose-image limit that applies to one level.
        if index > 0, index == sizes.count - 1,
           max(sizes[index].width, sizes[index].height) > maximumSingleLevelDimension {
            return index - 1
        }
        return index
    }
}

nonisolated enum SceneAutomaticTextureProjection {
    static func worldExtent(size: [Float]?, scale: [Float]?) -> SIMD2<Double>? {
        guard let size, size.count >= 2 else { return nil }
        let scale = scale ?? [1, 1]
        guard scale.count >= 2 else { return nil }
        let extent = SIMD2(Double(size[0]) * abs(Double(scale[0])), Double(size[1]) * abs(Double(scale[1])))
        guard extent.x.isFinite, extent.y.isFinite, extent.x > 0, extent.y > 0 else { return nil }
        return extent
    }

    static func worldExtent(size: [Float]?, worldFrame: simd_float4x4) -> SIMD2<Double>? {
        guard let size, size.count >= 2, size[0] > 0, size[1] > 0 else { return nil }
        let u = worldFrame.columns.0
        let v = worldFrame.columns.1
        let x = SIMD3(Double(u.x), Double(u.y), Double(u.z))
        let y = SIMD3(Double(v.x), Double(v.y), Double(v.z))
        let lengths = SIMD2(simd_length(x), simd_length(y))
        guard lengths.x.isFinite, lengths.y.isFinite, lengths.x > 0, lengths.y > 0 else { return nil }
        // A rotated child under a nonuniform parent can shear. Bound the
        // largest stretch of its two normalized texture axes.
        let cosine = min(1, abs(simd_dot(x / lengths.x, y / lengths.y)))
        return lengths * SIMD2(Double(size[0]), Double(size[1])) * sqrt(1 + cosine)
    }

    static func minimumExtent(worldExtent: SIMD2<Double>, coverScale: Double) -> SIMD2<Int>? {
        guard coverScale.isFinite, coverScale > 0,
              let width = Int(exactly: ceil(worldExtent.x * coverScale)),
              let height = Int(exactly: ceil(worldExtent.y * coverScale)),
              width > 0, height > 0 else { return nil }
        return SIMD2(width, height)
    }

    nonisolated struct Source: Sendable {
        var worldExtent: SIMD2<Double>
        var layerIDs: [Int]
        var captureExtent: SIMD2<Int> = .zero

        mutating func include(layerID: Int, worldExtent other: SIMD2<Double>, capture: SIMD2<Int> = .zero) {
            layerIDs.append(layerID)
            worldExtent = SIMD2(max(worldExtent.x, other.x), max(worldExtent.y, other.y))
            captureExtent = SIMD2(max(captureExtent.x, capture.x), max(captureExtent.y, capture.y))
        }

        func minimumExtent(for cover: Double) -> SIMD2<Int>? {
            guard let projection = SceneAutomaticTextureProjection.minimumExtent(
                worldExtent: worldExtent, coverScale: cover) else { return nil }
            return SIMD2(max(projection.x, captureExtent.x), max(projection.y, captureExtent.y))
        }

        func maximumCoverScale(forMappedSize mapped: CGSize) -> Double {
            // Cold selection rounds required coverage up to full texels.
            min(Double(mapped.width.rounded(.down)) / worldExtent.x,
                Double(mapped.height.rounded(.down)) / worldExtent.y)
        }
    }
}

import CoreGraphics

nonisolated struct SceneFullFrameExtentPolicy: Equatable, Hashable, Sendable {
    nonisolated enum MaximumDimensionClass: String, Equatable, Hashable, Sendable {
        case standard
        case poolLimit = "pool-limit"
    }

    let maximumDimensionClass: MaximumDimensionClass
    let requiresExactInputExtent: Bool

    static let standard = Self(
        maximumDimensionClass: .standard,
        requiresExactInputExtent: false
    )

    static let exactInputExtent = Self(
        maximumDimensionClass: .poolLimit,
        requiresExactInputExtent: true
    )
}

/// Prepared source-product contract for the texture extent consumed by an
/// effect graph. The renderer selects one immutable contract from the prepared
/// source product before target planning; individual effects cannot replace it.
nonisolated enum SceneEffectSourceExtentContract: Equatable, Hashable, Sendable {
    /// Ordinary captured products may be proportionally bounded by the normal
    /// working-target limit.
    case scalableStandard
    /// Geometry samples the graph output as its authored texture atlas, so the
    /// graph must preserve that atlas exactly or reject the local graph unit.
    case exactSamplingTexture

    var targetPolicy: SceneFullFrameExtentPolicy {
        switch self {
        case .scalableStandard: .standard
        case .exactSamplingTexture: .exactInputExtent
        }
    }
}

nonisolated enum SceneOffscreenResolutionPolicy {
    static let standardMaximumDimension = 2048

    static func maximumDimension(hardLimit: Int, includesAuthoredShader: Bool) -> Int {
        maximumDimension(
            hardLimit: hardLimit,
            policy: .init(
                maximumDimensionClass: includesAuthoredShader
                    ? .poolLimit : .standard,
                requiresExactInputExtent: false
            )
        )
    }

    static func maximumDimension(
        hardLimit: Int,
        policy: SceneFullFrameExtentPolicy
    ) -> Int {
        switch policy.maximumDimensionClass {
        case .standard:
            min(hardLimit, standardMaximumDimension)
        case .poolLimit:
            hardLimit
        }
    }

    /// Retain a caller's exact sampling grid or use the standard scalable
    /// limit. A bare pool limit is not an exact extent contract.
    static func chainPlanningPolicy(
        _ policy: SceneFullFrameExtentPolicy
    ) -> SceneFullFrameExtentPolicy {
        policy.requiresExactInputExtent ? policy : .standard
    }

    static func resolvedDimensions(
        width: Int,
        height: Int,
        hardLimit: Int,
        policy: SceneFullFrameExtentPolicy
    ) -> (Int, Int)? {
        guard width > 0, height > 0, hardLimit > 0 else { return nil }
        let result = limitedDimensions(
            width: width,
            height: height,
            maximumDimension: maximumDimension(
                hardLimit: hardLimit,
                policy: policy
            )
        )
        guard !policy.requiresExactInputExtent
            || (result.0 == width && result.1 == height) else { return nil }
        return result
    }

    /// Reserve at most one sixteenth of the device pool for a pair of
    /// automatic color targets. The pool still admits the whole frame atomically.
    static func automaticPixelLimit(residentBytes: Int, pixelBytes: Int, drawable: CGSize) -> Double {
        min(Double(residentBytes / (32 * pixelBytes)), 2 * drawable.width * drawable.height)
    }

    static func preferredWorkingExtent(width: Int, height: Int, hardLimit: Int,
                                       pixelLimit: Double) -> SIMD2<Int>? {
        let edge = max(width, height)
        guard edge > standardMaximumDimension else { return nil }
        let scale = min(1, Double(hardLimit) / Double(edge),
                        sqrt(pixelLimit / (Double(width) * Double(height))))
        guard Double(edge) * scale > Double(standardMaximumDimension) else { return nil }
        return SIMD2(max(1, Int((Double(width) * scale).rounded())),
                     max(1, Int((Double(height) * scale).rounded())))
    }

    // Only called after the pool declines the full set. A shared pair is
    // charged once, so keep every consumer of a chosen extent together.
    static func reducedWorkingSets(
        _ candidates: [(layer: Int, extent: SIMD2<Int>, screen: Bool)]
    ) -> [Set<Int>] {
        // All consumers of one pair move together. There is no reduced
        // alternative, so do not materialize a grouping for that case.
        guard let extent = candidates.first?.extent,
              candidates.dropFirst().contains(where: { $0.extent != extent }) else { return [] }
        let groups = Dictionary(grouping: candidates, by: \.extent)
        let screens = groups.filter { $0.value.contains(where: \.screen) }
        let priority = screens.isEmpty ? groups : screens
        func smaller(_ a: SIMD2<Int>, _ b: SIMD2<Int>) -> Bool {
            let lhs = a.x * a.y, rhs = b.x * b.y
            return lhs == rhs ? a.x < b.x : lhs < rhs
        }
        guard let largest = priority.keys.max(by: smaller) else { return [] }
        let primary = Set(priority[largest, default: []].map(\.layer))
        var result: [Set<Int>] = []
        if screens.count == 1 && groups.count > 2,
           let image = groups.keys.filter({ $0 != largest }).max(by: smaller) {
            result.append(primary.union(groups[image, default: []].map(\.layer)))
        } else if screens.count > 1 && screens.count < groups.count {
            result.append(Set(screens.values.joined().map(\.layer)))
        }
        result.append(primary)
        return result
    }

    static func preferredImageCaptureExtent(_ mappedSize: CGSize) -> SIMD2<Int>? {
        let width = Int(mappedSize.width), height = Int(mappedSize.height)
        guard max(width, height) > standardMaximumDimension,
              Double(width) * Double(height) <= Double(standardMaximumDimension * standardMaximumDimension) else { return nil }
        return SIMD2(width, height)
    }

    static func limitedDimensions(
        width: Int,
        height: Int,
        maximumDimension: Int
    ) -> (Int, Int) {
        let sourceWidth = max(1, width)
        let sourceHeight = max(1, height)
        let longestEdge = max(sourceWidth, sourceHeight)
        let scale = min(1, Double(maximumDimension) / Double(longestEdge))
        return (
            max(1, Int((Double(sourceWidth) * scale).rounded())),
            max(1, Int((Double(sourceHeight) * scale).rounded()))
        )
    }
}

import simd

nonisolated struct SceneParticleWorldSpaceFrame: Equatable, Sendable {
    private let localToWorldDirection: simd_double3x3
    let worldToLocalDirection: simd_double3x3
    let birthPositionOffset: SIMD3<Double>

    nonisolated init?(worldFrame: simd_float4x4) {
        let localToWorld = simd_double3x3(columns: (
            SIMD3(
                Double(worldFrame.columns.0.x),
                Double(worldFrame.columns.0.y),
                Double(worldFrame.columns.0.z)
            ),
            SIMD3(
                Double(worldFrame.columns.1.x),
                Double(worldFrame.columns.1.y),
                Double(worldFrame.columns.1.z)
            ),
            SIMD3(
                Double(worldFrame.columns.2.x),
                Double(worldFrame.columns.2.y),
                Double(worldFrame.columns.2.z)
            )
        ))
        let determinant = simd_determinant(localToWorld)
        guard determinant.isFinite, abs(determinant) > 1e-12 else { return nil }
        let inverse = localToWorld.inverse
        guard inverse.columns.0.allFinite,
              inverse.columns.1.allFinite,
              inverse.columns.2.allFinite else { return nil }
        localToWorldDirection = localToWorld
        worldToLocalDirection = inverse
        birthPositionOffset = .zero
    }

    fileprivate init(reference: Self, birthOffset: SIMD3<Double>) {
        localToWorldDirection = reference.localToWorldDirection
        worldToLocalDirection = reference.worldToLocalDirection
        birthPositionOffset = birthOffset
    }

    /// Author particle coordinates are Y-up while the layer world frame uses
    /// the scene's Y-down convention. Change basis on both sides of its inverse
    /// so world forces keep their direction under rotated/mirrored layers.
    nonisolated func localParticleDirection(_ direction: SIMD3<Double>) -> SIMD3<Double> {
        let sceneDirection = SIMD3(direction.x, -direction.y, direction.z)
        let local = worldToLocalDirection * sceneDirection
        return SIMD3(local.x, -local.y, local.z)
    }

    nonisolated func worldParticleDirection(_ direction: SIMD3<Double>) -> SIMD3<Double> {
        let world = localToWorldDirection * SIMD3(direction.x, -direction.y, direction.z)
        return SIMD3(world.x, -world.y, world.z)
    }

    nonisolated func localDirection(_ worldDirection: SIMD3<Double>) -> SIMD3<Double> {
        worldToLocalDirection * worldDirection
    }
}

/// One immutable reference for canvas translation under a fixed ancestor basis.
/// Current transforms are supplied by the existing typed world-frame resolver.
nonisolated struct SceneParticleRootWorldTranslationPlan: Equatable, Sendable {
    let referenceWorldFrame: simd_float4x4
    private let directionFrame: SceneParticleWorldSpaceFrame

    init?(referenceWorldFrame: simd_float4x4) {
        guard Self.isFinite(referenceWorldFrame), referenceWorldFrame.columns.3.w == 1,
              let frame = SceneParticleWorldSpaceFrame(worldFrame: referenceWorldFrame) else { return nil }
        self.referenceWorldFrame = referenceWorldFrame
        directionFrame = frame
    }

    func frame(currentWorldFrame current: simd_float4x4) -> SceneParticleWorldSpaceFrame? {
        let reference = referenceWorldFrame
        guard current.columns.0 == reference.columns.0,
              current.columns.1 == reference.columns.1, current.columns.2 == reference.columns.2,
              current.columns.3.z == reference.columns.3.z, current.columns.3.w == 1 else { return nil }
        let delta = SIMD3(Double(current.columns.3.x) - Double(reference.columns.3.x),
                          Double(current.columns.3.y) - Double(reference.columns.3.y), 0)
        let local = directionFrame.worldToLocalDirection * delta
        let offset = SIMD3(local.x, -local.y, local.z)
        guard Float(offset.x).isFinite, Float(offset.y).isFinite, Float(offset.z).isFinite else { return nil }
        return .init(reference: directionFrame, birthOffset: offset)
    }

    private static func isFinite(_ frame: simd_float4x4) -> Bool {
        frame.columns.0.allFinite && frame.columns.1.allFinite
            && frame.columns.2.allFinite && frame.columns.3.allFinite
    }
}

nonisolated enum SceneParticleStaticWorldSpacePlan {
    nonisolated struct Node: Equatable, Sendable {
        let id: Int
        let parentID: Int?
        let hasAuthoredTransformMotion: Bool
    }

    nonisolated static func eligibleLayerIDs(nodes: [Node]) -> Set<Int> {
        Set(chainMembership(nodes: nodes).keys)
    }

    /// Eligible layer -> every layer of its ancestor chain. A runtime
    /// transform write into any chain member invalidates the prepared
    /// static world frame of that system.
    nonisolated static func chainMembership(nodes: [Node]) -> [Int: Set<Int>] {
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var membership: [Int: Set<Int>] = [:]
        for node in nodes {
            var chain: Set<Int> = []
            var current: Node? = node
            var visited: Set<Int> = []
            var eligible = true
            while let value = current, visited.insert(value.id).inserted {
                chain.insert(value.id)
                if value.hasAuthoredTransformMotion {
                    eligible = false
                    break
                }
                current = value.parentID.flatMap { byID[$0] }
            }
            if current != nil { eligible = false } // unreachable parent cycle
            if eligible { membership[node.id] = chain }
        }
        return membership
    }
}

nonisolated private extension SIMD4 where Scalar == Float {
    nonisolated var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite && w.isFinite }
}

nonisolated private extension SIMD3 where Scalar == Double {
    nonisolated var allFinite: Bool {
        x.isFinite && y.isFinite && z.isFinite
    }
}

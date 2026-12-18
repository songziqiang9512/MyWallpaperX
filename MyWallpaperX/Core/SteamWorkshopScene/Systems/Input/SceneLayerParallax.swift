import simd

nonisolated enum SceneLayerParallax {
    nonisolated struct Resolution: Equatable, Sendable {
        let sourceLayerID: Int
        let depth: SIMD2<Float>
    }

    nonisolated struct Configuration: Equatable, Sendable {
        let enabled: Bool
        let amount: Float
        let mouseInfluence: Float
        let orthoSize: SIMD2<Float>
        let cameraPosition: SIMD2<Float>
        let worldYDown: Bool
    }

    nonisolated static func resolveAll(
        layersByID: [Int: SceneRenderDescriptor.Layer]
    ) -> [Int: Resolution] {
        func authoredDepth(_ layer: SceneRenderDescriptor.Layer) -> Resolution {
            .init(sourceLayerID: layer.id, depth: SIMD2(layer.parallaxDepthXY ?? [], fill: 0))
        }
        var resolved: [Int: Resolution] = [:]
        resolved.reserveCapacity(layersByID.count)
        var path: [Int] = []
        var pathIndices: [Int: Int] = [:]
        for (id, start) in layersByID where resolved[id] == nil {
            var layer = start
            var layerID = id
            var depth: Resolution
            while true {
                guard let parentID = layer.parentID, let parent = layersByID[parentID],
                      !parent.disablesParallaxPropagation else {
                    depth = authoredDepth(layer)
                    break
                }
                if let inherited = resolved[parentID] {
                    depth = inherited
                    break
                }
                if let cycleStart = pathIndices.updateValue(path.count, forKey: layerID) {
                    // Each cycle member stops at the layer before its own
                    // first repeated parent. A tail entering here keeps the
                    // predecessor of the entry, not an arbitrary cycle root.
                    depth = authoredDepth(layersByID[path[path.count - 1]]!)
                    var previous = depth
                    for member in path[cycleStart...] {
                        resolved[member] = previous
                        previous = authoredDepth(layersByID[member]!)
                    }
                    break
                }
                path.append(layerID)
                layerID = parentID
                layer = parent
            }
            if resolved[layerID] == nil { resolved[layerID] = depth }
            for member in path where resolved[member] == nil { resolved[member] = depth }
            path.removeAll(keepingCapacity: true)
            pathIndices.removeAll(keepingCapacity: true)
        }
        return resolved
    }

    nonisolated static func offset(
        resolution: Resolution?,
        configuration: Configuration,
        layerPosition: SIMD2<Float>,
        mouseNormalized: SIMD2<Float>
    ) -> SIMD2<Float> {
        guard configuration.enabled, let resolution,
              configuration.orthoSize.x > 0, configuration.orthoSize.y > 0,
              resolution.depth != .zero else { return .zero }
        let halfSize = configuration.orthoSize * 0.5
        // Pointer drift in world axes. The smoothed pointer is Y-up NDC
        // (AppKit local) while the orthographic world is Y-down, so the Y
        // component flips when entering world space: the pair
        // `(-NDC.x, +NDC.y) * halfSize * influence` is algebraically equal
        // to MirageWallpaper's `Scaling(1,-1) * (0.5 - mousePos) * ortho *
        // influence` under the two projects' opposing axis conventions
        // (GLFW Y-down mouse into a Y-up world vs AppKit Y-up NDC into a
        // Y-down world). With authored negative parallaxDepth a layer then
        // follows the pointer on BOTH axes; the previous port dropped this
        // mouse-space conversion and inverted the vertical axis.
        let pointerDrift = SIMD2(
            -mouseNormalized.x,
            mouseNormalized.y
        ) * halfSize * configuration.mouseInfluence
        let shift = (layerPosition - configuration.cameraPosition + pointerDrift)
            * resolution.depth * configuration.amount
        guard shift.x.isFinite, shift.y.isFinite else { return .zero }
        return shift
    }
}

nonisolated struct SceneParallaxPointerSmoother: Sendable {
    nonisolated struct State: Equatable, Sendable {
        fileprivate let current: SIMD2<Float>
        fileprivate let target: SIMD2<Float>
        fileprivate let delayedTime: Double
        fileprivate let lastInputTimestamp: Double?

        fileprivate init(
            current: SIMD2<Float>, target: SIMD2<Float>, delayedTime: Double,
            lastInputTimestamp: Double?
        ) {
            self.current = current
            self.target = target
            self.delayedTime = delayedTime
            self.lastInputTimestamp = lastInputTimestamp
        }
    }

    private var current = SIMD2<Float>.zero
    private var target = SIMD2<Float>.zero
    private var delayedTime = 0.0
    private var lastInputTimestamp: Double?

    nonisolated func snapshot() -> State {
        State(
            current: current,
            target: target,
            delayedTime: delayedTime,
            lastInputTimestamp: lastInputTimestamp
        )
    }

    nonisolated mutating func restore(_ state: State) {
        current = state.current
        target = state.target
        delayedTime = state.delayedTime
        lastInputTimestamp = state.lastInputTimestamp
    }

    nonisolated mutating func setTarget(_ value: SIMD2<Float>, timestamp: Double) {
        // The desktop host POLLS the pointer every frame (not sparse events),
        // so the input timestamp must refresh on every poll — that keeps the
        // smoothing window saturated and the follow tracks the pointer 1:1
        // (the shipped silky behavior). Gating on value changes instead
        // drains the window into the reference implementation's multi-second
        // exponential crawl, which reads as stutter under pointer
        // quantization (user-verified regression around 6b3f57c5, reverted
        // 2026-09-26).
        if let lastInputTimestamp, timestamp.isFinite {
            delayedTime = max(0, delayedTime - max(0, timestamp - lastInputTimestamp))
        }
        target = value
        lastInputTimestamp = timestamp.isFinite ? timestamp : lastInputTimestamp
    }

    /// Hit testing precedes encode. Read its candidate position without
    /// consuming time; the render transaction owns advancement and rollback.
    nonisolated func preview(delta: Double, delay: Float) -> SIMD2<Float> {
        var candidate = self
        return candidate.advance(delta: delta, delay: delay)
    }

    nonisolated mutating func advance(
        delta: Double,
        delay authoredDelay: Float
    ) -> SIMD2<Float> {
        let delay = max(0, Double(
            authoredDelay.isFinite ? authoredDelay : 0
        ))
        guard delay > 0 else {
            current = target
            return current
        }
        delayedTime = min(delay, delayedTime + max(0, delta.isFinite ? delta : 0))
        let amount = Float(delayedTime / delay)
        current += (target - current) * amount
        return current
    }
}

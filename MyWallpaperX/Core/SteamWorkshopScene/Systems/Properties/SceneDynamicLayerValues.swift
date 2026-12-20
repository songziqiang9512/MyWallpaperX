import Foundation

nonisolated enum SceneDynamicLayerValues {
    static func imageAlignment(
        layerID: Int, authoredValue: String?, snapshot: SceneDynamicSnapshot
    ) -> String? {
        if case let .string(value)? = snapshot[.layer(layerID: layerID, field: .imageAlignment)]?.value {
            return value
        }
        return authoredValue
    }

    static func alpha(
        layerID: Int,
        authoredValue: Double?,
        snapshot: SceneDynamicSnapshot
    ) -> Float {
        let target = SceneDynamicTarget.layer(layerID: layerID, field: .alpha)
        if let resolved = snapshot[target],
           case let .scalar(value) = resolved.value {
            return normalizedAlpha(value)
        }
        return normalizedAlpha(authoredValue ?? 1)
    }

    /// Preserve the authored source multiplier: negative finite values are
    /// black, while values above one remain available to HDR intermediates.
    static func brightness(
        layerID: Int,
        authoredValue: Double?,
        snapshot: SceneDynamicSnapshot
    ) -> Float {
        if let resolved = snapshot[.layer(layerID: layerID, field: .brightness)],
           case let .scalar(value) = resolved.value,
           value.isFinite, Float(max(0, value)).isFinite {
            return Float(max(0, value))
        }
        return max(0, Float(authoredValue ?? 1))
    }

    static func color(
        layerID: Int,
        authoredValue: [Float]?,
        snapshot: SceneDynamicSnapshot
    ) -> SIMD3<Float> {
        color(snapshot[.layer(layerID: layerID, field: .color)]?.value, authoredValue: authoredValue)
    }

    // Native light and legacy shader color share one lookup, but legacy
    // shader admission still validates the original typed value separately.
    static func color(_ value: SceneDynamicValue?, authoredValue: [Float]?) -> SIMD3<Float> {
        if let resolved = resolvedColor(value) { return resolved }
        guard let authoredValue else {
            return SIMD3(repeating: 1)
        }
        return normalizedColor(
            authoredComponent(at: 0, in: authoredValue),
            authoredComponent(at: 1, in: authoredValue),
            authoredComponent(at: 2, in: authoredValue)
        )
    }

    static func color(
        layerID: Int,
        preparedFallback: SIMD3<Float>,
        snapshot: SceneDynamicSnapshot
    ) -> SIMD3<Float> {
        resolvedColor(snapshot[.layer(layerID: layerID, field: .color)]?.value) ?? preparedFallback
    }

    private static func resolvedColor(_ value: SceneDynamicValue?) -> SIMD3<Float>? {
        guard case let .vector3(x, y, z)? = value, x.isFinite, y.isFinite, z.isFinite else { return nil }
        return normalizedColor(x, y, z)
    }

    /// Resolves the one typed intensity lane shared by model-lighting and the
    /// standalone volumetric spot cone. A Timeline curve can overshoot zero
    /// between authored keys. Other out-of-domain inputs use the authored value; snapshot
    /// publication remains the sole previous-current owner.
    static func lightIntensity(
        layerID: Int,
        authoredValue: Float?,
        snapshot: SceneDynamicSnapshot
    ) -> Float? {
        let target = SceneDynamicTarget.layer(
            layerID: layerID, field: .intensity
        )
        if let resolved = snapshot[target],
           case let .scalar(value) = resolved.value,
           value >= 0 || resolved.source == .timeline {
            return Float(max(0, value))
        }
        guard let authoredValue,
              authoredValue.isFinite, authoredValue >= 0 else { return nil }
        return authoredValue
    }

    /// Point/lpoint radius follows the shared frame value and falls back
    /// locally. Zero stays zero so the snapshot can disable this light.
    /// Spot cones retain their separate, bounded authored geometry.
    static func lightRadius(
        layerID: Int,
        authoredValue: Float?,
        snapshot: SceneDynamicSnapshot
    ) -> Float? {
        if let resolved = snapshot[.layer(layerID: layerID, field: .radius)],
           case let .scalar(value) = resolved.value,
           SceneDynamicLayerField.acceptsLightRadius(value) {
            return Float(value)
        }
        guard let authoredValue,
              SceneDynamicLayerField.acceptsLightRadius(Double(authoredValue)) else { return nil }
        return authoredValue
    }

    /// The official client applies a SceneScript alpha Number directly: the
    /// clamp maps -Infinity to black and +Infinity to opaque, and NaN renders
    /// invisible rather than opaque.
    private static func normalizedAlpha(_ value: Double) -> Float {
        guard !value.isNaN else { return 0 }
        return Float(min(max(value, 0), 1))
    }

    private static func normalizedColor(
        _ red: Double,
        _ green: Double,
        _ blue: Double
    ) -> SIMD3<Float> {
        guard red.isFinite, green.isFinite, blue.isFinite else {
            return SIMD3(repeating: 1)
        }
        return SIMD3(
            Float(min(max(red, 0), 1)),
            Float(min(max(green, 0), 1)),
            Float(min(max(blue, 0), 1))
        )
    }

    private static func authoredComponent(at index: Int, in values: [Float]) -> Double {
        index < values.count ? Double(values[index]) : 1
    }
}

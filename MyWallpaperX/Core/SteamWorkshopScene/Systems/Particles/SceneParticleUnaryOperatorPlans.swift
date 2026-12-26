import Foundation

/// Launch-stable inputs for the alpha fade operator. Lifetime remains a live
/// per-particle value; only the authored fade window is prepared once.
nonisolated struct SceneParticleAlphaFadePlan: Sendable {
    let fadeIn: Double
    let fadeOut: Double

    nonisolated init(_ value: SceneParticleOperator) {
        fadeIn = max(0, value.fadeInTime ?? 0.5)
        fadeOut = min(max(value.fadeOutTime ?? 0.5, 0), 1)
    }
}

/// A prepared lifetime window, preserving the authored threshold when the
/// interval is reversed or degenerate. Keep the original division and clamp.
nonisolated enum SceneParticleLifeRamp: Sendable {
    case linear(start: Double, span: Double)
    case step(end: Double)

    init(start: Double, end: Double) {
        self = end > start ? .linear(start: start, span: end - start) : .step(end: end)
    }

    func amount(at life: Double) -> Double {
        switch self {
        case let .linear(start, span): min(max((life - start) / span, 0), 1)
        case let .step(end): life > end ? 1 : 0
        }
    }
}

/// Launch-stable scalar endpoints for Alpha Change and Size Change. The
/// lifetime-normalized amount remains particle-local and is evaluated live.
nonisolated struct SceneParticleScalarChangePlan: Sendable {
    let start: Double
    let end: Double
    private let ramp: SceneParticleLifeRamp

    nonisolated init(_ value: SceneParticleOperator) {
        start = SceneParticleSimulationMath.scalar(value.startValue, fallback: 1)
        end = SceneParticleSimulationMath.scalar(value.endValue, fallback: 0)
        ramp = .init(start: value.startTime ?? 0, end: value.endTime ?? 1)
    }

    nonisolated func value(at life: Double) -> Double {
        start + (end - start) * ramp.amount(at: life)
    }
}

/// Launch-stable vector endpoints for Color Change. Only the lifetime amount
/// is dynamic, so authored vector projection stays out of each particle loop.
nonisolated struct SceneParticleColorChangePlan: Sendable {
    var start: SIMD3<Double>
    var end: SIMD3<Double>
    private let ramp: SceneParticleLifeRamp

    nonisolated init(_ value: SceneParticleOperator) {
        start = SceneParticleSimulationMath.vector(
            value.startValue, fallback: SIMD3(repeating: 1)
        )
        end = SceneParticleSimulationMath.vector(
            value.endValue, fallback: .zero
        )
        ramp = .init(start: value.startTime ?? 0, end: value.endTime ?? 1)
    }

    nonisolated func value(at life: Double) -> SIMD3<Double> {
        let amount = ramp.amount(at: life)
        return start + (end - start) * amount
    }
}

nonisolated struct SceneParticleColorChangeSource: Sendable {
    let authored: SceneParticleColorChangePlan
    let startHSV: SIMD3<Double>
    private let endHSV: SIMD3<Double>

    init(_ authored: SceneParticleColorChangePlan) {
        self.authored = authored
        startHSV = SceneParticleSimulationMath.rgbToHSV(authored.start)
        endHSV = SceneParticleSimulationMath.rgbToHSV(authored.end)
    }

    func tinted(by offset: SIMD3<Double>) -> SceneParticleColorChangePlan {
        var projected = authored
        projected.start = SceneParticleSimulationMath.colorFromWrappedHSV(startHSV + offset)
        projected.end = SceneParticleSimulationMath.colorFromWrappedHSV(endHSV + offset)
        return projected
    }
}

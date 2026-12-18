import Foundation

nonisolated extension SceneParticleSimulator {
    /// Removes the blended fraction of speed above the authored cap without changing
    /// direction. This is a bounded clean-room contract; no Windows numeric golden exists.
    func applyCapVelocity(
        plan: SceneParticleCapVelocityPlan?,
        normalizedLives: [Double],
        blendPlan: SceneParticleOperatorBlendPlan
    ) {
        guard let plan else { return }
        let speedScale = effectiveSpeedOverride
        let maximumSpeed = plan.maximumSpeed * max(speedScale, 0)
        guard maximumSpeed.isFinite, maximumSpeed <= 1_000_000 else { return }
        particles.updateVelocities { index, _, velocity in
            let speed = SceneParticleSimulationMath.length(velocity)
            guard speed.isFinite, speed > maximumSpeed, speed > 1e-12 else { return nil }
            let blend = Self.operatorBlend(blendPlan, normalizedLives[index])
            let target = velocity / speed * maximumSpeed
            let result = velocity + (target - velocity) * blend
            guard result.x.isFinite, result.y.isFinite, result.z.isFinite else { return nil }
            return result
        }
    }
}

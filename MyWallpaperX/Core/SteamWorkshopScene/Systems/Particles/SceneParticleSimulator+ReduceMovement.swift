import Foundation

nonisolated extension SceneParticleSimulator {
    /// Project-owned fixed-step approximation of the public speed-reduction
    /// contract. It preserves direction and interpolates the authored reduction
    /// linearly between the inner and outer radii.
    func applyReduceMovement(
        plan: SceneParticleReduceMovementPlan?,
        duration: Double
    ) {
        guard duration.isFinite, duration > 0,
              let plan,
              let target = controlPointPosition(plan.controlPoint, offset: .zero) else {
            return
        }
        particles.updateVelocities { _, position, velocity in
            let distance = SceneParticleSimulationMath.length(position - target)
            guard distance.isFinite, distance <= plan.distanceOuter else { return nil }
            let reduction: Double
            if distance <= plan.distanceInner || plan.distanceOuter == plan.distanceInner {
                reduction = plan.reductionInner
            } else {
                let amount = (distance - plan.distanceInner)
                    / (plan.distanceOuter - plan.distanceInner)
                reduction = plan.reductionInner
                    + (plan.reductionOuter - plan.reductionInner) * amount
            }
            let speed = SceneParticleSimulationMath.length(velocity)
            guard speed.isFinite, speed > 1e-12 else { return nil }
            let reducedSpeed = max(0, speed - reduction * duration)
            guard reducedSpeed.isFinite, reducedSpeed <= 1_000_000 else { return nil }
            let result = velocity / speed * reducedSpeed
            guard result.x.isFinite, result.y.isFinite, result.z.isFinite else { return nil }
            return result
        }
    }
}

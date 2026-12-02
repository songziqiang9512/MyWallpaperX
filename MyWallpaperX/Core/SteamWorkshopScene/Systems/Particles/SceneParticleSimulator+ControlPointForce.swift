import Foundation

nonisolated extension SceneParticleSimulator {
    func applyControlPointForce(
        plan: SceneParticleControlPointForcePlan?,
        duration: Double,
        normalizedLives: [Double],
        blend: SceneParticleOperatorBlendPlan,
        controlPointParticleSpace: SceneParticleControlPointParticleSpace? = nil
    ) {
        guard let plan,
              let source = controlPointPosition(plan.controlPoint, offset: plan.origin),
              normalizedLives.count == particles.count
        else { return }
        let target: SIMD3<Double>
        switch plan.sourceSpace {
        case .local: target = source
        case .world:
            guard let local = controlPointFrame?.localPosition(worldPoint: source)
            else { return }
            target = local
        }
        let impulse = plan.acceleration * duration * effectiveSpeedOverride
        let range = plan.maximumDistance
        let worldBasis = plan.measuresWorldDistance && controlPointParticleSpace == nil
            ? activeWorldSpaceFrame : nil
        for index in particles.indices {
            let delta = target + positionReferenceOffset(for: particles[index], space: controlPointParticleSpace)
                - particles[index].position
            let measuredDelta = worldBasis?.worldParticleDirection(delta) ?? delta
            let distance = SceneParticleSimulationMath.length(measuredDelta)
            guard distance.isFinite, distance > 1e-12,
                  distance < range else { continue }
            let radialScale = (range - distance) / (range * distance)
            SceneParticleSimulationMath.addFinite(
                delta * (radialScale * impulse * operatorBlend(blend, normalizedLives[index])),
                to: &particles[index].velocity
            )
        }
    }

    var referencePositionOffset: SIMD3<Double> {
        rootWorldTranslation != nil ? activeWorldSpaceFrame?.birthPositionOffset ?? .zero : .zero
    }

    // Child particles retain their birth origin while current point fields follow
    // the system. Convert only the consumed point, never velocity or direction.
    func positionReferenceOffset(
        for particle: SceneParticleState, space: SceneParticleControlPointParticleSpace?
    ) -> SIMD3<Double> {
        guard let space else { return referencePositionOffset }
        return (space.currentOrigin - (space.birthOrigins[particle.id] ?? space.currentOrigin)) / space.scale
    }

    func controlPointLocalPosition(_ identity: Int) -> SIMD3<Double>? {
        guard controlPointSourcesAreValid,
              let position = controlPointPosition(identity, offset: .zero) else { return nil }
        if (controlPointsByID[identity]?.rawFlags ?? 0) & 2 != 0 {
            return controlPointFrame?.localPosition(worldPoint: position)
        }
        return position
    }

    func controlPointPosition(
        _ identity: Int,
        offset: SIMD3<Double>
    ) -> SIMD3<Double>? {
        let point: SceneParticleControlPoint?
        if controlPointsByID.isEmpty {
            point = definition.controlPoints.first(where: { $0.id == identity })
        } else {
            point = controlPointsByID[identity]
        }
        let dynamic = dynamicControlPoints[identity]
        let instance = dynamic == nil ? activeInstanceOverride?.controlPoints[identity] : nil
        guard let position = SceneParticleSimulationMath.resolvedControlPointPosition(
            authored: SceneParticleSimulationMath.vector(point?.offset, fallback: .zero),
            dynamic: dynamic,
            instance: (instance?.value).map { SceneParticleSimulationMath.vector($0, fallback: .zero) },
            followsPointer: point?.followsPointer == true,
            requiresPointerValue: point?.hasBoundedPointerInput == true
        ) else { return nil }
        let result = offset + position
        return result.isFinite ? result : nil
    }
}

private nonisolated extension SIMD3 where Scalar == Double {
    var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}

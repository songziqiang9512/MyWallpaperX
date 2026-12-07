import Foundation

nonisolated extension SceneParticleSimulator {
    nonisolated func randomScalar(
        _ plan: SceneParticleRandomScalarPlan
    ) -> Double {
        randomValue(plan.minimum, plan.maximum, exponent: plan.exponent)
    }

    nonisolated func randomVector(
        _ plan: SceneParticleRandomVectorPlan
    ) -> SIMD3<Double> {
        return SIMD3(
            randomValue(plan.minimum.x, plan.maximum.x, exponent: plan.exponent),
            randomValue(plan.minimum.y, plan.maximum.y, exponent: plan.exponent),
            randomValue(plan.minimum.z, plan.maximum.z, exponent: plan.exponent)
        )
    }

    nonisolated func randomColor(
        _ plan: SceneParticleRandomColorPlan
    ) -> SIMD3<Double> {
        return plan.minimum
            + (plan.maximum - plan.minimum) * randomFactor(exponent: plan.exponent)
    }

    nonisolated func randomColorFromList(
        _ colors: [SIMD3<Double>]
    ) -> SIMD3<Double> {
        let index = min(Int(random.unit() * Double(colors.count)), colors.count - 1)
        return colors[index]
    }

    nonisolated func randomHSVColor(
        _ plan: SceneParticleHSVColorPlan
    ) -> SIMD3<Double> {
        let hueIndex = (random.unit() * plan.huePickCount).rounded(.down)
        let hue = plan.hueStart + plan.hueStride * hueIndex
        let saturation = plan.saturation.lowerBound
            + random.unit() * (plan.saturation.upperBound - plan.saturation.lowerBound)
        let brightness = plan.value.lowerBound
            + random.unit() * (plan.value.upperBound - plan.value.lowerBound)
        return SceneParticleSimulationMath.hsvToRGB(
            hue: hue, saturation: saturation, value: brightness
        )
    }

    private nonisolated func randomValue(
        _ first: Double,
        _ second: Double,
        exponent: Double?
    ) -> Double {
        let lower = min(first, second)
        return lower + randomFactor(exponent: exponent) * (max(first, second) - lower)
    }

    private nonisolated func randomFactor(exponent: Double?) -> Double {
        let factor = random.unit()
        guard let exponent, exponent.isFinite, exponent >= 0 else { return factor }
        return pow(factor, exponent)
    }

    nonisolated func randomSphereBirth(
        _ plan: SceneParticleEmitterSpawnPlan
    ) -> (offset: SIMD3<Double>, launchVector: SIMD3<Double>) {
        // Direct sampling has bounded work and no retry-exhaustion axis.
        // Keep the existing active-axis threshold and radial distribution.
        let mask = plan.sphereAxisMask
        let unit: SIMD3<Double>
        switch mask {
        case 7:
            let z = random.value(-1, 1)
            let angle = random.unit() * (2 * .pi)
            let radial = sqrt(max(0, 1 - z * z))
            unit = SIMD3(radial * cos(angle), radial * sin(angle), z)
        case 3, 5, 6:
            let angle = random.unit() * (2 * .pi)
            let first = cos(angle), second = sin(angle)
            if mask == 3 { unit = SIMD3(first, second, 0) }
            else if mask == 5 { unit = SIMD3(first, 0, second) }
            else { unit = SIMD3(0, first, second) }
        case 1, 2, 4:
            let direction = random.unit() < 0.5 ? -1.0 : 1.0
            if mask == 1 { unit = SIMD3(direction, 0, 0) }
            else if mask == 2 { unit = SIMD3(0, direction, 0) }
            else { unit = SIMD3(0, 0, direction) }
        default:
            unit = .zero
        }
        let radialUnit = random.unit()
        var result = unit * plan.directions
        // Fixed-zero spheres keep the sampled direction before the position sign is applied.
        if plan.distanceMaximum.x == 0 { return (.zero, result) }
        if radialUnit == 0 {
            result *= plan.distanceMinimum.x
        } else {
            result *= plan.distanceMaximum.x
            result *= pow(
                plan.sphereRadiusMinimumPower
                    + radialUnit * (1 - plan.sphereRadiusMinimumPower),
                plan.sphereRadiusInverseDimension
            )
        }
        let sign = plan.sign
        for component in 0..<3 where sign[component] != 0 {
            result[component] = abs(result[component]) * (sign[component] < 0 ? -1 : 1)
        }
        return (result, result)
    }

    nonisolated func randomBoxOffset(
        _ plan: SceneParticleEmitterSpawnPlan
    ) -> SIMD3<Double> {
        let minimum = plan.distanceMinimum
        let maximum = plan.distanceMaximum
        let direction = plan.directions
        return SIMD3(
            randomBoxComponent(minimum.x, maximum.x, direction.x),
            randomBoxComponent(minimum.y, maximum.y, direction.y),
            randomBoxComponent(minimum.z, maximum.z, direction.z)
        )
    }

    private nonisolated func randomBoxComponent(
        _ minimum: Double,
        _ maximum: Double,
        _ direction: Double
    ) -> Double {
        if minimum == 0 {
            return maximum > 0 ? random.value(-maximum, maximum) * direction : 0
        }
        let sample = random.value(-1, 1) * direction
        guard direction != 0 else { return 0 }
        let distance = minimum + abs(sample) * (maximum - minimum)
        return sample.sign == .minus ? -distance : distance
    }
}

nonisolated extension SceneParticleSimulationMath {
    nonisolated static func hsvToRGB(
        hue: Double, saturation: Double, value: Double
    ) -> SIMD3<Double> {
        let chroma = value * saturation
        let offset = SIMD3(repeating: value - chroma)
        let sector = hue.truncatingRemainder(dividingBy: 1) * 6
        guard sector >= 0 else { return offset }
        let intermediate = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let primary: SIMD3<Double> = switch Int(sector) {
        case 0: SIMD3(chroma, intermediate, 0)
        case 1: SIMD3(intermediate, chroma, 0)
        case 2: SIMD3(0, chroma, intermediate)
        case 3: SIMD3(0, intermediate, chroma)
        case 4: SIMD3(intermediate, 0, chroma)
        default: SIMD3(chroma, 0, intermediate)
        }
        return primary + offset
    }
}

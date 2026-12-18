import Foundation

nonisolated extension SceneParticleSimulator {
    private struct BoidNeighborhood {
        var positionSum = SIMD3<Double>.zero
        var velocitySum = SIMD3<Double>.zero
        var count = 0

        mutating func include(position: SIMD3<Double>, velocity: SIMD3<Double>) {
            positionSum += position
            velocitySum += velocity
            count += 1
        }
    }

    private static func boidNeighbors(
        _ first: SIMD3<Double>, _ second: SIMD3<Double>, within squaredThreshold: Double
    ) -> Bool {
        let offset = second - first
        let squared = offset.x * offset.x + offset.y * offset.y + offset.z * offset.z
        return squared.isFinite && squared <= squaredThreshold
    }

    func applyBoids(plan: SceneParticleBoidsPlan?, duration: Double) {
        guard let plan, particles.count > 1 else { return }
        let thresholdSquared = plan.neighborThreshold * plan.neighborThreshold
        let count = particles.count
        withUnsafeTemporaryAllocation(of: BoidNeighborhood.self, capacity: count) { neighborhoods in
            neighborhoods.initialize(repeating: .init())
            defer { neighborhoods.deinitialize() }
            let hasNeighbors = particles.withUnsafeBufferPointer { buffer in
                var found = false
                // Visit each symmetric pair once. For each particle, incoming
                // neighbors still accumulate in their original ascending order.
                for left in 0..<(count - 1) {
                    let position = buffer[left].position
                    let velocity = buffer[left].velocity
                    for right in (left + 1)..<count {
                        let neighborPosition = buffer[right].position
                        guard Self.boidNeighbors(position, neighborPosition, within: thresholdSquared) else { continue }
                        found = true
                        neighborhoods[left].include(position: neighborPosition, velocity: buffer[right].velocity)
                        neighborhoods[right].include(position: position, velocity: velocity)
                    }
                }
                return found
            }
            guard hasNeighbors else { return }
            particles.withUnsafeMutableBufferPointer { buffer in
                for index in buffer.indices {
                    let neighbors = neighborhoods[index]
                    guard neighbors.count > 0 else { continue }
                    let divisor = Double(neighbors.count)
                    let alignment = (neighbors.velocitySum / divisor - buffer[index].velocity)
                        * plan.alignmentFactor
                    let cohesion = (neighbors.positionSum / divisor - buffer[index].position)
                        * plan.cohesionFactor
                    SceneParticleSimulationMath.addFinite(
                        (alignment + cohesion) * duration, to: &buffer[index].velocity
                    )
                }
            }
        }
    }
}

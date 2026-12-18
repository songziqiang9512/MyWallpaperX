import Foundation

nonisolated struct SceneParticleStepSnapshotPolicy: Hashable, Sendable {
    let interval: TimeInterval
    let maximumSnapshots: Int

    nonisolated init?(interval: TimeInterval, maximumSnapshots: Int) {
        guard interval.isFinite, interval > 0, maximumSnapshots > 1 else {
            return nil
        }
        self.interval = interval
        self.maximumSnapshots = maximumSnapshots
    }
}

nonisolated struct SceneParticleStepParticle: Equatable, Sendable {
    let id: UInt64
    let position: SIMD3<Float>
    let size: Float
    let color: SIMD3<Float>
    let alpha: Float
}

nonisolated extension SceneParticleStepParticle {
    nonisolated init(_ state: SceneParticleState) {
        id = state.id
        position = SIMD3(
            Float(state.position.x),
            Float(state.position.y),
            Float(state.position.z)
        )
        size = Float(state.size)
        color = SIMD3(
            Float(state.color.x),
            Float(state.color.y),
            Float(state.color.z)
        )
        alpha = Float(state.alpha)
    }
}

nonisolated struct SceneParticleStepSnapshot: Equatable, Sendable {
    let duration: TimeInterval
    let particles: [SceneParticleStepParticle]
}

nonisolated struct SceneParticleStepSnapshotRecorder: Sendable {
    nonisolated private struct Stream: Sendable {
        let policy: SceneParticleStepSnapshotPolicy
        var snapshots: [SceneParticleStepSnapshot] = []
        // A full stream overwrites its oldest sample in place. Consumers
        // still receive an ordered value, and retained rollback streams use COW.
        var oldestIndex = 0
        var pendingDuration: TimeInterval = 0
    }

    private var streams: [Stream]

    nonisolated init(policies: [SceneParticleStepSnapshotPolicy]) {
        var seen: Set<SceneParticleStepSnapshotPolicy> = []
        streams = []
        // Reserve/grow on the unique stream count only. Array.filter may
        // keep the authored upper-bound capacity even after dropping duplicates.
        for policy in policies where seen.insert(policy).inserted {
            streams.append(Stream(policy: policy))
        }
    }

    var emissionStorageBytes: Int {
        128 + streams.capacity * MemoryLayout<Stream>.stride
            + streams.reduce(0) { result, stream in
                result + stream.snapshots.capacity * MemoryLayout<SceneParticleStepSnapshot>.stride
                    + stream.snapshots.reduce(0) {
                        $0 + $1.particles.capacity * MemoryLayout<SceneParticleStepParticle>.stride
                    }
            }
    }

    nonisolated mutating func clear() {
        for index in streams.indices {
            streams[index].snapshots.removeAll(keepingCapacity: true)
            streams[index].oldestIndex = 0
            streams[index].pendingDuration = 0
        }
    }

    nonisolated mutating func record(
        duration: TimeInterval,
        particles: SceneParticleBuffer
    ) {
        guard duration.isFinite, duration > 0 else { return }
        recordSamples(duration: duration, particles: particles, includesPartial: false)
    }

    nonisolated mutating func consume(
        particles: SceneParticleBuffer
    ) -> [SceneParticleStepSnapshotPolicy: [SceneParticleStepSnapshot]] {
        // Only materialize samples retained by a history, or the final
        // partial interval requested by the consumer. Intermediate simulation
        // steps have no snapshot consumer and need no particle conversion.
        recordSamples(duration: 0, particles: particles, includesPartial: true)
        var result: [SceneParticleStepSnapshotPolicy: [SceneParticleStepSnapshot]] = [:]
        for index in streams.indices where !streams[index].snapshots.isEmpty {
            let oldest = streams[index].oldestIndex
            let snapshots = streams[index].snapshots
            if oldest == 0 {
                result[streams[index].policy] = snapshots
            } else {
                var ordered: [SceneParticleStepSnapshot] = []
                ordered.reserveCapacity(snapshots.count)
                ordered.append(contentsOf: snapshots[oldest...])
                ordered.append(contentsOf: snapshots[..<oldest])
                result[streams[index].policy] = ordered
            }
            streams[index].snapshots.removeAll(keepingCapacity: true)
            streams[index].oldestIndex = 0
        }
        return result
    }

    private nonisolated mutating func recordSamples(
        duration: TimeInterval,
        particles: SceneParticleBuffer,
        includesPartial: Bool
    ) {
        var convertedParticles: [SceneParticleStepParticle]?
        for index in streams.indices {
            streams[index].pendingDuration += duration
            let pendingDuration = streams[index].pendingDuration
            let policy = streams[index].policy
            guard pendingDuration > 0,
                  includesPartial || pendingDuration + 1e-12 >= policy.interval else { continue }
            // Due policies retain the same immutable particle array.
            let sample = convertedParticles ?? particles.map(SceneParticleStepParticle.init)
            convertedParticles = sample
            let snapshot = SceneParticleStepSnapshot(duration: pendingDuration, particles: sample)
            streams[index].pendingDuration = 0
            if streams[index].snapshots.count < policy.maximumSnapshots {
                streams[index].snapshots.append(snapshot)
            } else {
                let oldest = streams[index].oldestIndex
                streams[index].snapshots[oldest] = snapshot
                streams[index].oldestIndex = oldest + 1 == policy.maximumSnapshots ? 0 : oldest + 1
            }
        }
    }
}

import Foundation

/// Particle storage for one simulator. The live population is the suffix after
/// a dead prefix, so removing leading deaths only advances `head`. A bounded
/// compaction folds the prefix back into the allocation once it reaches
/// ``compactionThreshold``; the amortized cost per removed particle stays small
/// while every consumer still observes one contiguous, ordered live range.
nonisolated struct SceneParticleBuffer: RandomAccessCollection, Equatable, Sendable {
    typealias Element = SceneParticleState
    typealias Index = Int

    private static let compactionThreshold = 64

    private var storage: [SceneParticleState] = []
    private var head = 0

    nonisolated init() {}

    nonisolated init(_ values: [SceneParticleState]) {
        storage = values
    }

    @inline(__always) var startIndex: Int { 0 }
    @inline(__always) var endIndex: Int { storage.count - head }
    @inline(__always) subscript(position: Int) -> SceneParticleState {
        get { storage[head + position] }
        set { storage[head + position] = newValue }
    }

    /// Retained allocation in whole particles, including the dead prefix and
    /// free capacity; emission budgeting must reserve for it.
    var capacity: Int { storage.capacity }

    /// Shares the contiguous live range; retained views use Array's COW
    /// isolation when a later simulation step changes the storage.
    var liveParticles: ArraySlice<SceneParticleState> { storage[head...] }

    /// IDs are issued at birth and retirement preserves order. Use the live
    /// slice itself for follower lookups, including gaps and a nonzero head.
    static func particle(id: UInt64, in particles: ArraySlice<SceneParticleState>) -> SceneParticleState? {
        guard let first = particles.first else { return nil }
        let offset = id &- first.id
        if offset < UInt64(particles.count) {
            let candidate = particles.startIndex + Int(offset)
            if particles[candidate].id == id { return particles[candidate] }
        }
        var lower = particles.startIndex, upper = particles.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if particles[middle].id &- first.id < offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower < particles.endIndex && particles[lower].id == id ? particles[lower] : nil
    }

    @inline(__always) nonisolated mutating func append(_ value: SceneParticleState) {
        storage.append(value)
    }

    nonisolated mutating func removeLast(_ count: Int) {
        storage.removeLast(count)
    }

    /// Removes `count` particles from the leading (oldest) side without moving
    /// the survivors unless the dead prefix reaches the compaction threshold.
    nonisolated mutating func removeLeading(_ count: Int) {
        guard count > 0 else { return }
        head += count
        if head >= Self.compactionThreshold {
            compact()
        }
    }

    nonisolated func withUnsafeBufferPointer<R>(
        _ body: (UnsafeBufferPointer<SceneParticleState>) -> R
    ) -> R {
        storage.withUnsafeBufferPointer { full in
            body(UnsafeBufferPointer(rebasing: full[head...]))
        }
    }

    /// Open a mutable live-range borrow only after a real write is needed.
    /// This keeps a retained frame's copy-on-write storage shared on no-op steps.
    nonisolated mutating func updateVelocities(
        _ result: (Int, SIMD3<Double>, SIMD3<Double>) -> SIMD3<Double>?
    ) {
        let first = withUnsafeBufferPointer { buffer -> (Int, SIMD3<Double>)? in
            for index in buffer.indices {
                if let value = result(index, buffer[index].position, buffer[index].velocity) {
                    return (index, value)
                }
            }
            return nil
        }
        guard let (start, value) = first else { return }
        withUnsafeMutableBufferPointer { buffer in
            buffer[start].velocity = value
            for index in (start + 1)..<buffer.count {
                if let velocity = result(index, buffer[index].position, buffer[index].velocity) {
                    buffer[index].velocity = velocity
                }
            }
        }
    }

    nonisolated mutating func withUnsafeMutableBufferPointer<R>(
        _ body: (UnsafeMutableBufferPointer<SceneParticleState>) -> R
    ) -> R {
        storage.withUnsafeMutableBufferPointer { full in
            body(UnsafeMutableBufferPointer(rebasing: full[head...]))
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in 0 ..< lhs.count where lhs[index] != rhs[index] {
            return false
        }
        return true
    }

    private nonisolated mutating func compact() {
        guard head > 0 else { return }
        if head == storage.count {
            storage.removeAll(keepingCapacity: true)
        } else {
            storage.removeFirst(head)
        }
        head = 0
    }
}

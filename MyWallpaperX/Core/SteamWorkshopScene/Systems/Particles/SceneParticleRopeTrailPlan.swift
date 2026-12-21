import Foundation
import simd

/// Bounded Rope Trail support. Public renderer semantics define a per-particle path;
/// UV animation, size fading, and non-screen orientation remain
/// closed until their geometry and sampling contracts are implemented.
nonisolated struct SceneParticleRopeTrailPlan: Equatable, Sendable {
    static let defaultSegmentCount = 4
    static let maximumHistorySampleCount = 262_144
    static let maximumSegmentInstanceCount = 65_536

    let length: TimeInterval
    let segmentCount: Int
    let subdivision: Int
    var renderSegmentCount: Int { segmentCount * (subdivision + 1) }
    /// Upper bound for the drawable segments of one particle. The authored
    /// segment/subdivision pair decides how densely the prepared history is
    /// sampled; a curved path still needs enough drawable nodes so that the
    /// polyline does not show its corners.
    let maximumSegmentsPerParticle: Int
    let fadesAlpha: Bool
    /// Whole-layer budget for live + retired tracks, derived from the same
    /// frozen constants as the admission guard: no more tracks than the
    /// history-sample budget admits at each track's per-track sample
    /// ceiling, and no more than the segment-instance budget admits at
    /// each track's drawable maximum. Retirement is a drain window, not a
    /// second unbounded population: under short-lived, high-rate churn the
    /// oldest retired ribbons are evicted early so the combined track
    /// count, emitted instances, and history memory stay bounded.
    var maximumTotalTrackCount: Int {
        min(
            Self.maximumHistorySampleCount / (renderSegmentCount * 4 + 4),
            Self.maximumSegmentInstanceCount / maximumSegmentsPerParticle
        )
    }
    var stepSnapshotPolicy: SceneParticleStepSnapshotPolicy? {
        SceneParticleStepSnapshotPolicy(
            interval: length / TimeInterval(renderSegmentCount * 4),
            maximumSnapshots: renderSegmentCount * 4 + 4
        )
    }

    nonisolated init?(
        renderer: SceneParticleRenderer,
        maximumParticleCount: Int
    ) {
        guard renderer.kind == .ropeTrail,
              renderer.orientation == nil || renderer.orientation == "screen",
              renderer.axis == nil,
              renderer.rawFlags & ~1 == 0,
              renderer.minimumLength == nil,
              renderer.maximumLength == nil,
              renderer.uvScale == nil,
              renderer.smoothsUV == nil,
              renderer.scrollsUV == nil,
              renderer.fadesSize != true,
              !renderer.hasMalformedFields,
              renderer.unsupportedFieldNames.isEmpty else {
            return nil
        }
        guard let length = renderer.length else { return nil }
        let segmentCount = renderer.segments ?? Self.defaultSegmentCount
        guard let authoredSubdivision = Int(exactly: renderer.subdivision ?? 1) else {
            return nil
        }
        let subdivision = min(32, max(0, authoredSubdivision))
        guard segmentCount > 0,
              segmentCount <= Self.maximumSegmentInstanceCount / (subdivision + 1) else {
            return nil
        }
        let renderSegmentCount = segmentCount * (subdivision + 1)
        guard length.isFinite,
              length > 0,
              renderSegmentCount <= (Self.maximumHistorySampleCount - 4) / 4,
              length / TimeInterval(renderSegmentCount * 4) > 0,
              maximumParticleCount > 0,
              maximumParticleCount
                <= Self.maximumHistorySampleCount / (renderSegmentCount * 4 + 4),
              maximumParticleCount
                <= Self.maximumSegmentInstanceCount / renderSegmentCount else {
            return nil
        }
        self.length = length
        self.segmentCount = segmentCount
        self.subdivision = subdivision
        maximumSegmentsPerParticle = min(
            renderSegmentCount * 4 + 4,
            max(renderSegmentCount, Self.maximumSegmentInstanceCount / maximumParticleCount)
        )
        fadesAlpha = renderer.fadesAlpha == true
    }
}

/// Keeps a bounded, oversampled history per live particle and converts each
/// path segment into an existing particle quad instance. Reusing that pipeline
/// preserves TEX sampling, mip selection, blend, and refraction behavior.
nonisolated struct SceneParticleRopeTrailHistory {
    nonisolated private struct TimedSample {
        var time: TimeInterval
        var position: SIMD3<Float>
    }

    nonisolated private struct Track {
        var committed: [TimedSample]
        var current: TimedSample
        var appearance: SceneParticleStepParticle
        /// Dead-particle retirement. Retired tracks stop appending samples
        /// and drain inside the authored retention window instead of
        /// disappearing at the frame the particle died.
        var isRetired: Bool = false
    }

    private let plan: SceneParticleRopeTrailPlan
    private var elapsed: TimeInterval = 0
    private var tracks: [UInt64: Track] = [:]
    /// Retired track ids in retirement order. Kept as an explicit sequence so
    /// ghost emission stays deterministic across replayed frames.
    private var retiredIDs: [UInt64] = []

    init(plan: SceneParticleRopeTrailPlan) {
        self.plan = plan
    }

    /// Bounded-state evidence: the combined live + retired track
    /// population and the retired drain depth.
    mutating func clear(keepingCapacity: Bool = true) {
        tracks.removeAll(keepingCapacity: keepingCapacity)
        retiredIDs.removeAll(keepingCapacity: keepingCapacity)
    }

    var totalTrackCount: Int { tracks.count }
    var retiredTrackCount: Int { retiredIDs.count }

    mutating func advance(
        by frameDelta: TimeInterval,
        particles: [SceneParticleStepParticle],
        layerAlpha: Float
    ) -> [SceneParticleGPUInstance] {
        let validParticles = update(by: frameDelta, particles: particles)
        let safeLayerAlpha = layerAlpha.isFinite ? min(max(layerAlpha, 0), 1) : 0
        var result: [SceneParticleGPUInstance] = []
        result.reserveCapacity(validParticles.count + retiredIDs.count)
        var nodes: [TimedSample] = []
        for particle in validParticles {
            guard let track = tracks[particle.id] else { continue }
            appendInstances(for: track, layerAlpha: safeLayerAlpha, nodes: &nodes, result: &result)
        }
        // Keep the authored retention and retirement draw order.
        for id in retiredIDs {
            guard let track = tracks[id] else { continue }
            appendInstances(for: track, layerAlpha: safeLayerAlpha, nodes: &nodes, result: &result)
        }
        return result
    }

    mutating func ingest(
        by frameDelta: TimeInterval,
        particles: [SceneParticleStepParticle]
    ) {
        _ = update(by: frameDelta, particles: particles)
    }

    private mutating func update(
        by frameDelta: TimeInterval,
        particles: [SceneParticleStepParticle]
    ) -> [SceneParticleStepParticle] {
        let delta = frameDelta.isFinite ? max(frameDelta, 0) : 0
        elapsed += delta
        var validParticles = particles
        if let firstInvalid = particles.firstIndex(where: { !Self.valid($0) }) {
            validParticles = Array(particles[..<firstInvalid])
            for particle in particles[(firstInvalid + 1)...] where Self.valid(particle) {
                validParticles.append(particle)
            }
        }
        let liveIDs = Set(validParticles.lazy.map(\.id))
        // Revival is an explicit transition recorded in the same value as
        // retirement, so a rolled-back frame restores both flags together: a
        // retired id that is live again this frame rejoins the appending path
        // and emits exactly once, instead of staying in the retired queue and
        // being double-emitted until the particle dies again.
        var kept = 0
        for index in retiredIDs.indices {
            let id = retiredIDs[index]
            if liveIDs.contains(id) {
                tracks[id]?.isRetired = false
            } else {
                if kept != index { retiredIDs[kept] = id }
                kept += 1
            }
        }
        retiredIDs.removeLast(retiredIDs.count - kept)
        // Death is a simulation result, so retirement is derived from the same
        // live-id set on every update: a rolled-back frame that revives the
        // particle restores this whole history value and the track resumes
        // appending, while replaying the death re-retires at the same elapsed
        // time. Retired tracks stop appending and age out tail-first under the
        // authored retention window; once the newest recorded sample has left
        // the window the track is fully drained and removed. Same-frame deaths
        // enter the queue in ascending id order so ghost drain order never
        // depends on dictionary iteration order.
        var newlyRetired: [UInt64] = []
        for (id, track) in tracks where !track.isRetired && !liveIDs.contains(id) {
            newlyRetired.append(id)
        }
        newlyRetired.sort()
        for id in newlyRetired {
            tracks[id]?.isRetired = true
            retiredIDs.append(id)
        }
        let expired = retiredIDs.prefix { id in
            guard let track = tracks[id] else { return false }
            return track.current.time + plan.length <= elapsed
        }.count
        for id in retiredIDs.prefix(expired) { tracks.removeValue(forKey: id) }
        retiredIDs.removeFirst(expired)

        let cutoff = elapsed - plan.length
        let maximumSamples = plan.renderSegmentCount * 4 + 4
        let sampleInterval = historySampleInterval
        for particle in validParticles {
            let sample = TimedSample(time: elapsed, position: particle.position)
            if let index = tracks.index(forKey: particle.id) {
                Self.updateTrack(&tracks.values[index], sample: sample, appearance: particle,
                                 sampleInterval: sampleInterval, cutoff: cutoff, maximumSamples: maximumSamples)
            } else {
                tracks[particle.id] = Track(committed: [sample], current: sample, appearance: particle)
            }
        }
        // Total-track budget, enforced at the end of the update so the
        // frame-exit population (including this frame's births) is what
        // stays bounded. Retirement under churn (short lifetimes, high
        // emission, long retention window) accumulates ghosts far beyond
        // the live-particle count the plan was admitted with, so the
        // oldest retired ribbons are evicted deterministically once the
        // combined population exceeds the whole-layer budget. Live tracks
        // are never evicted: the admission guard already bounds them by
        // maximumParticleCount, which is itself inside this budget.
        let evictionCount = min(retiredIDs.count, max(0, tracks.count - plan.maximumTotalTrackCount))
        for id in retiredIDs.prefix(evictionCount) { tracks.removeValue(forKey: id) }
        retiredIDs.removeFirst(evictionCount)
        return validParticles
    }

    private static func updateTrack(
        _ track: inout Track, sample: TimedSample, appearance: SceneParticleStepParticle,
        sampleInterval: TimeInterval, cutoff: TimeInterval, maximumSamples: Int
    ) {
        if let latest = track.committed.last {
            if sample.time - latest.time >= sampleInterval {
                track.committed.append(sample)
            } else if sample.time == latest.time {
                track.committed[track.committed.count - 1] = sample
            }
        } else {
            track.committed = [sample]
        }
        track.current = sample
        track.appearance = appearance
        var keep = 0
        while keep + 2 < track.committed.count,
              track.committed[keep + 1].time < cutoff {
            keep += 1
        }
        track.committed.removeFirst(max(keep, track.committed.count - maximumSamples))
    }

    private var historySampleInterval: TimeInterval {
        plan.stepSnapshotPolicy?.interval ?? plan.length
    }

    private func appendInstances(
        for track: Track, layerAlpha: Float,
        nodes: inout [TimedSample], result: inout [SceneParticleGPUInstance]
    ) {
        let size = track.appearance.size
        guard size.isFinite, size > 0.0001 else { return }
        let committed = track.committed
        guard let first = committed.first, let last = committed.last else { return }
        let newestIsCommitted = last.time == track.current.time
        guard committed.count > 1 || !newestIsCommitted else { return }

        // The current sample is the virtual endpoint of the committed buffer.
        // Reuse scratch nodes across tracks instead of appending to copied history.
        nodes.removeAll(keepingCapacity: true)
        nodes.reserveCapacity(committed.count + (newestIsCommitted ? 0 : 1))
        nodes.append(track.current)
        let oldest = elapsed - plan.length
        let end = committed.count - (newestIsCommitted ? 1 : 0)
        var upperIndex = 1
        for index in (0..<end).reversed() {
            let sample = committed[index]
            guard sample.time > oldest else {
                // History times are unique. A sample exactly at the cutoff
                // remains the upper interpolation endpoint when it has a predecessor.
                upperIndex = max(1, index + (sample.time == oldest ? 0 : 1))
                break
            }
            guard let previous = nodes.last, sample.time < previous.time else { continue }
            nodes.append(sample)
        }
        if let last = nodes.last, last.time > oldest {
            if let value = Self.interpolate(committed, current: track.current,
                                            at: oldest, upperIndex: upperIndex, end: end) {
                nodes.append(value)
            } else if first.time < last.time {
                nodes.append(first)
            }
        }

        // Combine thinning and stationary-point removal in order: it is
        // important to replace the final thinned point before merging joins.
        let count = nodes.count
        let allowedNodes = plan.maximumSegmentsPerParticle + 1
        let step = count > allowedNodes ? (count - 2) / (allowedNodes - 1) + 1 : 1
        var write = 0
        for index in stride(from: 0, to: count, by: step) {
            let sampled = nodes[index]
            let node = index + step >= count && sampled.time != nodes[count - 1].time
                ? nodes[count - 1] : sampled
            if write > 0, simd_distance(nodes[write - 1].position, node.position) <= 0.0001 { continue }
            nodes[write] = node
            write += 1
        }
        nodes.removeLast(count - write)
        guard nodes.count >= 2 else { return }
        // Stretch the texture across the available path, including a growing
        // trail. The retention window can exceed the particle's entire life.
        let textureDuration = track.current.time - nodes[nodes.count - 1].time

        // The live appearance applies to the entire path; authored fade is separate.
        let opacity = track.appearance.alpha * layerAlpha
        let color = simd_max(track.appearance.color, SIMD3(repeating: 0))
        let endpointSizes = SIMD2(repeating: size)
        var headU = Self.normalizedTrailPosition(
            sampleTime: nodes[0].time, elapsed: elapsed, length: textureDuration
        )
        var displacement = nodes[0].position - nodes[1].position
        var previousDisplacement = displacement
        for index in 0..<(nodes.count - 1) {
            let newer = nodes[index]
            let older = nodes[index + 1]
            let nextDisplacement = index + 2 < nodes.count
                ? older.position - nodes[index + 2].position : displacement
            let tailU = Self.normalizedTrailPosition(
                sampleTime: older.time, elapsed: elapsed, length: textureDuration
            )
            defer {
                headU = tailU
                previousDisplacement = displacement
                displacement = nextDisplacement
            }
            let segmentLength = simd_length(displacement)
            guard segmentLength.isFinite, segmentLength > 0.0001 else { continue }

            let alphaFade = plan.fadesAlpha ? Self.normalizedTrailPosition(
                sampleTime: (newer.time + older.time) * 0.5,
                elapsed: elapsed,
                length: plan.length
            ) : 1
            let alpha = max(opacity * alphaFade, 0)
            let frame = SceneParticleFrameTransform.identity.verticalTrailSlice(
                tailPosition: tailU,
                headPosition: headU
            )
            result.append(SceneParticleGPUInstance(
                position: (newer.position + older.position) * 0.5,
                size: size,
                rotation: .zero,
                color: color,
                alpha: alpha,
                velocity: displacement,
                trailStretch: segmentLength / size,
                trailUVRange: SIMD2(tailU, headU),
                usesTrailDisplacement: true,
                trailHeadDirection: previousDisplacement,
                trailTailDirection: nextDisplacement,
                trailEndpointSizes: endpointSizes,
                currentFrame: frame
            ))
        }
    }

    private static func interpolate(
        _ committed: [TimedSample], current: TimedSample,
        at target: TimeInterval, upperIndex: Int, end: Int
    ) -> TimedSample? {
        guard target >= committed[0].time else { return nil }
        if target >= current.time { return current }
        // The virtual last index is the committed endpoint or the live sample.
        let lower = committed[upperIndex - 1]
        let upper = upperIndex == end ? current : committed[upperIndex]
        let duration = upper.time - lower.time
        let mix = duration > 0 ? Float((target - lower.time) / duration) : 0
        return TimedSample(
            time: target,
            position: lower.position + (upper.position - lower.position) * mix
        )
    }

    private static func normalizedTrailPosition(
        sampleTime: TimeInterval,
        elapsed: TimeInterval,
        length: TimeInterval
    ) -> Float {
        Float(min(max(1 - (elapsed - sampleTime) / length, 0), 1))
    }

    private static func valid(_ particle: SceneParticleStepParticle) -> Bool {
        particle.position.x.isFinite
            && particle.position.y.isFinite
            && particle.position.z.isFinite
            && particle.size.isFinite && particle.size >= 0
            && particle.color.x.isFinite
            && particle.color.y.isFinite
            && particle.color.z.isFinite
            && particle.alpha.isFinite
    }
}

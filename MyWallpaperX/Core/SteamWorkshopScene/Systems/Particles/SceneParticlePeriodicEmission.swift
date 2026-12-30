import Foundation

nonisolated enum SceneParticleInitialDelayAdmission: Sendable {
    case disabled
    case supported(Double)
    case unsupported
}

nonisolated enum SceneParticlePeriodicEmissionAdmission: Sendable {
    case disabled
    case supported(SceneParticlePeriodicEmissionPlan)
    case unsupported
}

nonisolated struct SceneParticlePeriodicEmissionPlan: Sendable {
    let minimumDuration: Double
    let maximumDuration: Double
    let minimumDelay: Double
    let maximumDelay: Double
    let maximumEmissionCount: Int?
}

/// Launch-stable emitter inputs used while creating particles. Dynamic control
/// points, instance overrides and the random generator remain live; this plan
/// only removes repeated authored vector/scalar projection from each spawn.
nonisolated struct SceneParticleEmitterSpawnPlan: Sendable {
    let origin: SIMD3<Double>
    let directions: SIMD3<Double>
    let sign: SIMD3<Double>
    let sphereAxisMask: UInt8
    let sphereRadiusMinimumPower: Double
    let sphereRadiusInverseDimension: Double
    let distanceMinimum: SIMD3<Double>
    let distanceMaximum: SIMD3<Double>
    let speedMinimum: Double?
    let speedMaximum: Double?
    let hasValidShapeInputs: Bool
    let initialDelayAdmission: SceneParticleInitialDelayAdmission
    let periodicEmissionAdmission: SceneParticlePeriodicEmissionAdmission
    let rate: Double?
    let instantaneousCount: Int?
    let duration: Double?
    let limitsToOnePerFrame: Bool
    let audioResponseEnabled: Bool
    let audioResponsePlan: SceneParticleAudioResponsePlan?

    /// Duration is measured after the initial delay. Event children may bound
    /// an otherwise continuous emitter without shortening authored durations.
    nonisolated func durationLimit(fallback: Double?) -> Double? {
        if let duration, duration > 0 { return duration }
        return fallback
    }

    nonisolated init(_ value: SceneParticleEmitter) {
        origin = SceneParticleSimulationMath.vector(value.origin, fallback: .zero)
        let authoredDirections = SceneParticleSimulationMath.vector(
            value.directions, fallback: SIMD3(1, 1, 0)
        )
        if case .sphereRandom = value.kind {
            let weights = SIMD3(abs(authoredDirections.x), abs(authoredDirections.y), abs(authoredDirections.z))
            sign = SceneParticleSimulationMath.vector(value.sign, fallback: .zero)
            sphereAxisMask = (weights.x > 1e-6 ? 1 : 0)
                | (weights.y > 1e-6 ? 2 : 0)
                | (weights.z > 1e-6 ? 4 : 0)
            let dimensions = Double(max(sphereAxisMask.nonzeroBitCount, 1))
            let minimum = max(
                0, SceneParticleSimulationMath.scalar(value.distanceMinimum, fallback: 0)
            )
            let maximum = max(
                minimum, SceneParticleSimulationMath.scalar(value.distanceMaximum, fallback: 256)
            )
            let largestWeight = max(weights.x, weights.y, weights.z)
            directions = maximum == 0 && largestWeight > 0 ? weights / largestWeight : weights
            distanceMinimum = SIMD3(repeating: minimum)
            distanceMaximum = SIMD3(repeating: maximum)
            hasValidShapeInputs = value.hasValidDirectionsAndSign
                && minimum.isFinite && maximum.isFinite
            sphereRadiusMinimumPower = hasValidShapeInputs && maximum > 0
                ? pow(minimum / maximum, dimensions) : 0
            sphereRadiusInverseDimension = 1 / dimensions
        } else {
            directions = authoredDirections
            sign = .zero
            sphereAxisMask = 0
            sphereRadiusMinimumPower = 0
            sphereRadiusInverseDimension = 1
            var minimum = SceneParticleSimulationMath.vector(
                value.distanceMinimum, fallback: .zero
            )
            var maximum = SceneParticleSimulationMath.vector(
                value.distanceMaximum, fallback: SIMD3(repeating: 256)
            )
            if case .boxRandom = value.kind {
                for axis in 0..<3 {
                    if !minimum[axis].isFinite || !maximum[axis].isFinite {
                        minimum[axis] = 0
                        maximum[axis] = 0
                    } else if minimum[axis] == 0 {
                        maximum[axis] = abs(maximum[axis])
                    }
                }
            }
            distanceMinimum = minimum
            distanceMaximum = maximum
            hasValidShapeInputs = value.hasValidDirectionsAndSign
        }
        if let range = value.boundedSpeedRange {
            speedMinimum = range.lowerBound
            speedMaximum = range.upperBound
        } else {
            speedMinimum = nil
            speedMaximum = nil
        }
        initialDelayAdmission = value.initialDelayAdmission
        periodicEmissionAdmission = value.periodicEmissionAdmission
        rate = value.rate
        instantaneousCount = value.instantaneousCount
        duration = value.duration
        limitsToOnePerFrame = value.limitsToOnePerFrame
        audioResponseEnabled = value.audioResponse.isEnabled
        audioResponsePlan = value.boundedAudioResponsePlan
    }
}

nonisolated struct SceneParticleEmitterState: Sendable {
    nonisolated enum ScheduledEmission: Sendable {
        case inactive
        case invalidAccumulator
        case count(Int)
    }

    var elapsed = 0.0
    var remainder = 0.0
    var emittedInstantaneous = false

    private var initialDelayElapsed = 0.0
    private var emittedRateThisFrame = false
    private var periodicIsEmitting = true
    private var periodicRemaining: Double?
    private var periodicRandom: SceneParticleRandomGenerator
    private var periodicUsedCount = 0.0

#if DEBUG
    nonisolated struct DebugSnapshot: Encodable {
        let elapsed: Double
        let remainder: Double
        let emittedInstantaneous: Bool
        let initialDelayElapsed: Double
        let emittedRateThisFrame: Bool
        let periodicIsEmitting: Bool
        let periodicRemaining: Double?
        let periodicRandomState: String
        let periodicUsedCount: Double
    }

    nonisolated var debugSnapshot: DebugSnapshot {
        .init(elapsed: elapsed, remainder: remainder, emittedInstantaneous: emittedInstantaneous,
            initialDelayElapsed: initialDelayElapsed, emittedRateThisFrame: emittedRateThisFrame,
            periodicIsEmitting: periodicIsEmitting, periodicRemaining: periodicRemaining,
            periodicRandomState: String(periodicRandom.state), periodicUsedCount: periodicUsedCount)
    }
#endif

    nonisolated init(seed: UInt64, emitterIndex: Int) {
        periodicRandom = SceneParticleRandomGenerator(
            state: seed &+ UInt64(emitterIndex) &* 0x9E3779B97F4A7C15
        )
    }

    nonisolated mutating func rearm() {
        elapsed = 0
        remainder = 0
        emittedInstantaneous = false
        initialDelayElapsed = 0
        emittedRateThisFrame = false
        periodicIsEmitting = true
        periodicRemaining = nil
        periodicUsedCount = 0
    }

    nonisolated mutating func beginFrame() {
        emittedRateThisFrame = false
    }

    nonisolated mutating func boundedRateEmissionCount(
        _ count: Int,
        limitsToOnePerFrame: Bool
    ) -> Int {
        guard limitsToOnePerFrame else { return count }
        guard count > 0, !emittedRateThisFrame else { return 0 }
        emittedRateThisFrame = true
        return 1
    }

    nonisolated func hasFinishedEmission(
        plan: SceneParticleEmitterSpawnPlan,
        maximumEmissionDuration: Double?
    ) -> Bool {
        // Unsupported schedules already emit a local diagnostic and cannot
        // become executable later. Do not reserve child capacity forever.
        if case .unsupported = plan.initialDelayAdmission { return true }
        if case .unsupported = plan.periodicEmissionAdmission { return true }
        // A delayed burst remains pending even while the system is empty.
        if (plan.instantaneousCount ?? 0) > 0 && !emittedInstantaneous { return false }
        guard (plan.rate ?? 5) > 0 else { return true }
        guard let limit = plan.durationLimit(fallback: maximumEmissionDuration) else {
            return false
        }
        return elapsed >= limit
    }

    nonisolated mutating func scheduledEmissionCount(
        plan: SceneParticleEmitterSpawnPlan,
        stepDuration: Double,
        maximumEmissionDuration: Double? = nil,
        countScale: Double,
        audioScale: Double,
        maximumCount: Int
    ) -> ScheduledEmission {
        let scheduled = activeDurationAfterInitialDelay(
            admission: plan.initialDelayAdmission, stepDuration: stepDuration
        )
        guard scheduled > 0 else { return .inactive }
        // Integrate the overlap, including a partial final step. Initial delay,
        // duration and periodic windows all consume the same simulation time.
        let available: Double
        if let limit = plan.durationLimit(fallback: maximumEmissionDuration) {
            available = min(scheduled, max(limit - elapsed, 0))
        } else {
            available = scheduled
        }
        elapsed += scheduled
        guard available > 0 else { return .inactive }
        if case .disabled = plan.periodicEmissionAdmission,
           !emittedInstantaneous, (plan.instantaneousCount ?? 0) > 0 {
            emittedInstantaneous = true
            return .count(max(0, plan.instantaneousCount ?? 0))
        }
        let authoredRate = plan.rate ?? 5
        let scaledRate = (authoredRate.isFinite ? authoredRate : 0) * countScale * audioScale
        let rate = scaledRate.isFinite ? max(0, scaledRate) : 0
        switch plan.periodicEmissionAdmission {
        case .disabled:
            guard let count = Self.integratedRateCount(
                rate: rate, duration: available, remainder: &remainder, maximumCount: maximumCount
            ) else { return .invalidAccumulator }
            return .count(boundedRateEmissionCount(count, limitsToOnePerFrame: plan.limitsToOnePerFrame))
        case .unsupported:
            return .inactive
        case let .supported(configuration):
            return periodicEmissionCount(
                configuration: configuration, stepDuration: available, rate: rate,
                countScale: countScale, maximumCount: maximumCount,
                limitsToOnePerFrame: plan.limitsToOnePerFrame
            )
        }
    }

    private nonisolated mutating func activeDurationAfterInitialDelay(
        admission: SceneParticleInitialDelayAdmission,
        stepDuration: Double
    ) -> Double {
        switch admission {
        case .disabled:
            return stepDuration
        case .unsupported:
            return 0
        case let .supported(delay):
            let remaining = max(delay - initialDelayElapsed, 0)
            guard remaining > 1e-12 else { return stepDuration }
            let waiting = min(stepDuration, remaining)
            initialDelayElapsed = min(delay, initialDelayElapsed + waiting)
            let active = stepDuration - waiting
            return active > 1e-12 ? active : 0
        }
    }

    private nonisolated static func integratedRateCount(
        rate: Double, duration: Double, remainder: inout Double, maximumCount: Int
    ) -> Int? {
        let accumulated = remainder + rate * duration
        guard accumulated.isFinite else { return nil }
        let integral = floor(accumulated + 1e-12)
        remainder = max(0, accumulated - integral)
        return Int(min(integral, Double(maximumCount)))
    }

    private nonisolated mutating func periodicEmissionCount(
        configuration: SceneParticlePeriodicEmissionPlan, stepDuration: Double,
        rate: Double, countScale: Double, maximumCount: Int, limitsToOnePerFrame: Bool
    ) -> ScheduledEmission {
        let limit = configuration.maximumEmissionCount.map { floor(Double($0) * countScale) }
        var remainingStep = stepDuration
        var active = 0.0
        var count = 0
        // Invalid accumulation rejects the request, but the original window
        // clock still advances; commit the numeric accumulation only on success.
        var nextRemainder = remainder
        var nextUsedCount = periodicUsedCount
        var invalidAccumulator = false
        while remainingStep > 1e-12 {
            if periodicRemaining == nil {
                let range = periodicIsEmitting
                    ? (configuration.minimumDuration, configuration.maximumDuration)
                    : (configuration.minimumDelay, configuration.maximumDelay)
                periodicRemaining = periodicRandom.value(range.0, range.1)
            }
            let slice = min(remainingStep, periodicRemaining ?? 0)
            if periodicIsEmitting {
                active += slice
                if let limit, !invalidAccumulator {
                    if let requested = Self.integratedRateCount(
                        rate: rate, duration: slice, remainder: &nextRemainder, maximumCount: maximumCount
                    ) {
                        let remaining = max(limit - nextUsedCount, 0)
                        // Compare before converting: an overflowing scaled limit
                        // still admits the original bounded request without Int(infinity).
                        let admitted = remaining >= Double(requested) ? requested : Int(remaining)
                        nextUsedCount += Double(admitted)
                        count += min(admitted, maximumCount - count)
                    } else {
                        invalidAccumulator = true
                    }
                }
            }
            remainingStep -= slice
            periodicRemaining = max((periodicRemaining ?? 0) - slice, 0)
            if periodicRemaining ?? 0 <= 1e-12 {
                periodicIsEmitting.toggle()
                periodicRemaining = nil
                if periodicIsEmitting {
                    periodicUsedCount = 0
                    nextUsedCount = 0
                }
            }
        }
        guard active > 0 else { return .inactive }
        guard !invalidAccumulator else { return .invalidAccumulator }
        if limit != nil {
            remainder = nextRemainder
            periodicUsedCount = nextUsedCount
        } else {
            // Uncapped schedules retain their original aggregate-then-integrate order.
            guard let requested = Self.integratedRateCount(
                rate: rate, duration: active, remainder: &remainder, maximumCount: maximumCount
            ) else { return .invalidAccumulator }
            count = requested
        }
        return .count(boundedRateEmissionCount(count, limitsToOnePerFrame: limitsToOnePerFrame))
    }
}

nonisolated extension SceneParticleEmitter {
    var initialDelayAdmission: SceneParticleInitialDelayAdmission {
        let value = periodicEmission
        guard !value.hasMalformedInitialDelay else { return .unsupported }
        guard let delay = value.initialDelay else { return .disabled }
        guard delay.isFinite, delay >= 0, delay <= 3_600 else {
            return .unsupported
        }
        return delay > 1e-12 ? .supported(delay) : .disabled
    }

    var periodicEmissionAdmission: SceneParticlePeriodicEmissionAdmission {
        guard usesRandomPeriodicEmission else { return .disabled }
        let value = periodicEmission
        let minimumInterval = 1.0 / 240.0
        let maximumInterval = 3_600.0
        if case .unsupported = initialDelayAdmission { return .unsupported }
        guard rawFlags & ~4 == 0,
              !value.hasMalformedFields,
              (instantaneousCount ?? 0) == 0,
              !hasMalformedDuration,
              duration.map({ $0.isFinite && $0 >= 0 }) ?? true,
              !audioResponse.isEnabled,
              let minimumDuration = value.minimumDuration,
              let maximumDuration = value.maximumDuration,
              let minimumDelay = value.minimumDelay,
              let maximumDelay = value.maximumDelay,
              minimumDuration.isFinite, maximumDuration.isFinite,
              minimumDelay.isFinite, maximumDelay.isFinite,
              (minimumInterval...maximumInterval).contains(minimumDuration),
              minimumDelay >= minimumInterval,
              minimumDuration <= maximumDuration,
              minimumDelay <= maximumDelay,
              maximumDuration <= maximumInterval else { return .unsupported }
        return .supported(.init(
            minimumDuration: minimumDuration,
            maximumDuration: maximumDuration,
            minimumDelay: minimumDelay,
            maximumDelay: maximumDelay,
            maximumEmissionCount: value.maximumEmissionCount.flatMap { $0 > 0 ? $0 : nil }
        ))
    }
}

nonisolated extension SceneParticleDefinition {
    /// Admission is prepared with the root. Children and unknown schedules
    /// remain unavailable to author playback commands, even if rendering works.
    func preparedPlaybackWork(
        instanceOverride: SceneParticleInstanceOverride?, hasLayerImageMap: Bool
    ) -> Bool? {
        guard children.isEmpty, !emitters.isEmpty else { return nil }
        var hasWork = false
        for emitter in emitters {
            guard let active = playbackWork(emitter, instanceOverride, hasLayerImageMap) else { return nil }
            hasWork = hasWork || active
        }
        return hasWork
    }

    private func playbackWork(_ emitter: SceneParticleEmitter,
                              _ instanceOverride: SceneParticleInstanceOverride?, _ hasLayerImageMap: Bool) -> Bool? {
        guard emitter.hasValidDirectionsAndSign, emitter.boundedSpeedRange != nil,
              emitterControlPointFrame(for: emitter, instanceOverride: instanceOverride,
                  dynamicControlPoints: [:], requiresLiveInput: false) != nil
        else { return nil }
        switch emitter.kind {
        case .sphereRandom, .boxRandom: break
        case .layerImage: guard hasLayerImageMap else { return nil }
        case .unsupported: return nil
        }
        let plan = SceneParticleEmitterSpawnPlan(emitter)
        if case .unsupported = plan.initialDelayAdmission { return nil }
        guard !emitter.hasMalformedDuration,
              !plan.audioResponseEnabled || plan.audioResponsePlan != nil,
              (plan.rate ?? 5).isFinite, (plan.rate ?? 5) >= 0,
              (plan.instantaneousCount ?? 0) >= 0 else { return nil }
        switch plan.periodicEmissionAdmission {
        case .unsupported: return nil
        case let .supported(schedule):
            guard schedule.minimumDuration == schedule.maximumDuration,
                  schedule.minimumDelay == schedule.maximumDelay else { return nil }
        case .disabled:
            // The author default is continuous emission. Duration limits the
            // existing schedule; it is not a prerequisite for playback control.
            guard emitter.rawFlags & ~2 == 0,
                  plan.duration.map({ $0.isFinite && $0 >= 0 }) ?? true
            else { return nil }
        }
        return (maximumCount ?? 1) > 0
            && ((plan.instantaneousCount ?? 0) > 0 || (plan.rate ?? 5) > 0)
    }
}

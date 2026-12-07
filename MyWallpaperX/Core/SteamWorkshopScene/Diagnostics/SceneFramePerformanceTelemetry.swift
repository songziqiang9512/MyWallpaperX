#if DEBUG
import Foundation
import Synchronization
@preconcurrency import Metal
@preconcurrency import QuartzCore

nonisolated struct SceneProductPerformanceConfiguration: Sendable {
    static let environmentKey = "MWX_SCENE_PRODUCT_PERFORMANCE"
    let warmupSeconds: TimeInterval
    let durationSeconds: TimeInterval

    init?(_ rawValue: String) {
        let fields = rawValue.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 2, let warmup = Double(fields[0]), let duration = Double(fields[1]),
              (0...60).contains(warmup), (2...120).contains(duration) else { return nil }
        warmupSeconds = warmup
        durationSeconds = duration
    }
}

nonisolated struct ScenePresentationPerformance: Sendable {
    let presented: Int
    let intervalCount: Int
    let intervalP50: TimeInterval
    let intervalP95: TimeInterval
    let intervalP99: TimeInterval
    let intervalMax: TimeInterval
    let intervalsByModePeriod: [Int]?
}

nonisolated struct SceneFrameCadencePerformance: Sendable {
    var timerCallbacks = 0
    var admissionWaits = 0
    var timerExpiredSlots = 0
    var admissionExpiredSlots = 0
    var scheduleRealignments = 0
}

nonisolated struct SceneFramePerformanceSnapshot: Sendable {
    let elapsed: TimeInterval
    let driverCallbacks: Int
    let submitted: Int
    let completed: Int
    let failed: Int
    let submittedFPS: Double
    let completedFPS: Double
    let presented: Int
    let presentationStreamCount: Int
    let presentationsByStreamID: [UInt64: ScenePresentationPerformance]
    let cadence: SceneFrameCadencePerformance
    let presentationIntervalCount: Int
    let presentationIntervalP50: TimeInterval
    let presentationIntervalP95: TimeInterval
    let presentationIntervalP99: TimeInterval
    let presentationIntervalMax: TimeInterval
    let presentationOverOneAndHalfBudget: Int
    let callbackIntervalP50: TimeInterval
    let callbackIntervalP95: TimeInterval
    let callbackIntervalMax: TimeInterval
    let callbackOverBudget: Int
    let callbackOverDoubleBudget: Int
    let discontinuityCount: Int
    let droppedFrameTime: TimeInterval
    let maximumRawFrameTime: TimeInterval
    let drawableMissed: Int
    let drawableWaitP95: TimeInterval
    let drawableWaitMax: TimeInterval
    let preEncodeP95: TimeInterval
    let preEncodeMax: TimeInterval
    let mainFrameP95: TimeInterval
    let mainFrameMax: TimeInterval
    let cpuFrameP50: TimeInterval
    let cpuFrameP95: TimeInterval
    let cpuFrameMax: TimeInterval
    let cpuOverBudget: Int
    let cpuOverDoubleBudget: Int
    let gpuSampleCount: Int
    let gpuFrameP50: TimeInterval
    let gpuFrameP95: TimeInterval
    let gpuFrameMax: TimeInterval
    let gpuOverBudget: Int
    let gpuOverDoubleBudget: Int
}

nonisolated struct SceneParticlePerformanceObservation: Equatable, Sendable {
    let layerID: Int
    let instanceCount: Int
    let isRefraction: Bool
}

nonisolated struct SceneParticleLayerPerformanceSnapshot: Equatable, Sendable {
    let layerID: Int
    let submittedFrames: Int
    let completedFrames: Int
    let failedFrames: Int
    let encodedBatches: Int
    let completedBatches: Int
    let encodedInstances: Int
    let completedInstances: Int
    let refractionBatches: Int
    let completedRefractionBatches: Int
}

nonisolated final class SceneFramePerformanceTelemetry: @unchecked Sendable {
    // Temporary opt-in GPU evidence. This existing telemetry owns the sole
    // request; the atomic is only a lock-free bypass for unselected buffers.
    let gpuStageTimestampActiveCB = Atomic<UInt>(0)
    var gpuStageTimestampRequest: SceneGPUStageTimestampRequest?

    func withGPUStageTimestampLock<T>(_ operation: () -> T) -> T {
        withLock(operation)
    }
    nonisolated private struct ParticleFrame: Sendable {
        var batches = 0
        var instances = 0
        var refractionBatches = 0
    }

    nonisolated private struct ParticleLayerAccumulator: Sendable {
        var submittedFrames = 0
        var completedFrames = 0
        var failedFrames = 0
        var encodedBatches = 0
        var completedBatches = 0
        var encodedInstances = 0
        var completedInstances = 0
        var refractionBatches = 0
        var completedRefractionBatches = 0
    }

    static let debugEvidence = SceneFramePerformanceTelemetry()
    @MainActor static var productSessionID: UUID?

    @MainActor static func productEvidence(sessionID: UUID) -> SceneFramePerformanceTelemetry? {
        productSessionID == sessionID ? debugEvidence : nil
    }

    nonisolated private struct PresentationStream {
        var presented = 0
        var lastPresentation: TimeInterval = 0
        var intervals: [TimeInterval] = []
    }

    nonisolated struct DrawablePresentationCounts: Sendable {
        var armed = 0
        var raw = 0
        var stale = 0
        var zero = 0
        var negative = 0
        var nonfinite = 0
        var valid = 0

        mutating func recordCallback(presentedTime: TimeInterval, isCurrentGeneration: Bool) {
            raw += 1
            if !isCurrentGeneration { stale += 1 }
            else if !presentedTime.isFinite { nonfinite += 1 }
            else if presentedTime == 0 { zero += 1 }
            else if presentedTime < 0 { negative += 1 }
            else { valid += 1 }
        }
    }

    private static let frameBudget = 1.0 / 60.0
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var measurementStart = ProcessInfo.processInfo.systemUptime
    private var lastDriverCallback: TimeInterval?
    private var driverCallbacks = 0
    private var submitted = 0
    private var completed = 0
    private var failed = 0
    private var presented = 0
    private var presentationFrameBudget: TimeInterval = 1.0 / 60.0
    private var presentationStreams: [UInt64: PresentationStream] = [:]
    private var drawablePresentationCounts: [UInt64: DrawablePresentationCounts]?
    private var cadence = SceneFrameCadencePerformance()
    private var drawableMissed = 0
    private var callbackIntervals: [TimeInterval] = []
    private var stageDurations: [String: [TimeInterval]] = [:]
    private var openStages: [String: TimeInterval] = [:]
    private var frameStageDurations: [String: [TimeInterval]] = [:]
    private var openFrameStageTotals: [String: TimeInterval] = [:]
    private var discontinuityCount = 0
    private var droppedFrameTime: TimeInterval = 0
    private var maximumRawFrameTime: TimeInterval = 0
    private var cpuFrameDurations: [TimeInterval] = []
    private var gpuFrameDurations: [TimeInterval] = []
    private var drawableWaitDurations: [TimeInterval] = []
    private var preEncodeDurations: [TimeInterval] = []
    private var mainFrameDurations: [TimeInterval] = []
    private var particleLayers: [Int: ParticleLayerAccumulator] = [:]

    func reset(
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        targetFPS: Double = 60,
        recordsDrawablePresentation: Bool = false
    ) {
        if self === Self.debugEvidence {
            SceneGPUStageTimestampHook.invalidate(reason: "telemetry-reset")
        }
        withLock {
            generation &+= 1
            measurementStart = uptime
            lastDriverCallback = nil
            driverCallbacks = 0
            submitted = 0
            completed = 0
            failed = 0
            presented = 0
            presentationFrameBudget = 1.0 / targetFPS
            presentationStreams.removeAll(keepingCapacity: true)
            drawablePresentationCounts = recordsDrawablePresentation ? [:] : nil
            cadence = .init()
            drawableMissed = 0
            callbackIntervals.removeAll(keepingCapacity: true)
            stageDurations.removeAll(keepingCapacity: true)
            openStages.removeAll(keepingCapacity: true)
            frameStageDurations.removeAll(keepingCapacity: true)
            openFrameStageTotals.removeAll(keepingCapacity: true)
            discontinuityCount = 0
            droppedFrameTime = 0
            maximumRawFrameTime = 0
            cpuFrameDurations.removeAll(keepingCapacity: true)
            gpuFrameDurations.removeAll(keepingCapacity: true)
            drawableWaitDurations.removeAll(keepingCapacity: true)
            preEncodeDurations.removeAll(keepingCapacity: true)
            mainFrameDurations.removeAll(keepingCapacity: true)
            particleLayers.removeAll(keepingCapacity: true)
        }
    }

    func recordTimerCallback(lateness: TimeInterval, frameInterval: TimeInterval, waitingForGPU: Bool) {
        withLock {
            cadence.timerCallbacks += 1
            // A wait timer's deadline is the end of the original slot. Only
            // additional whole intervals after that deadline belong to timer lateness.
            cadence.timerExpiredSlots += Int(max(0, lateness) / frameInterval)
            if waitingForGPU && lateness >= 0 { cadence.admissionExpiredSlots += 1 }
        }
    }

    func recordAdmissionWait() {
        withLock { cadence.admissionWaits += 1 }
    }

    func recordScheduleRealignment() {
        withLock { cadence.scheduleRealignments += 1 }
    }

    func recordDriverCallback(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        withLock {
            if let lastDriverCallback {
                callbackIntervals.append(max(0, uptime - lastDriverCallback))
            }
            lastDriverCallback = uptime
            driverCallbacks += 1
        }
    }

    func recordCPUFrame(duration: TimeInterval) {
        withLock {
            cpuFrameDurations.append(max(0, duration))
            // Frame boundary for the per-frame stage view: every stage that ran
            // inside this frame has already ended, so fold the running totals
            // and start the next frame clean. Per-call stages therefore become
            // comparable with per-frame stages, which raw percentiles cannot be.
            for (name, total) in openFrameStageTotals {
                frameStageDurations[name, default: []].append(total)
            }
            openFrameStageTotals.removeAll(keepingCapacity: true)
        }
    }

    /// Coarse CPU stage attribution for active profiling runs only; the
    /// telemetry itself exists exclusively in benchmark/evidence mode, so
    /// ordinary playback never pays for these readings beyond a clock read.
    func beginStage(_ name: String) {
        withLock { openStages[name] = ProcessInfo.processInfo.systemUptime }
    }

    func endStage(_ name: String) {
        let now = ProcessInfo.processInfo.systemUptime
        withLock {
            if let start = openStages.removeValue(forKey: name) {
                let elapsed = max(0, now - start)
                stageDurations[name, default: []].append(elapsed)
                openFrameStageTotals[name, default: 0] += elapsed
            }
        }
    }

    func stageSummary() -> [String: (p50: TimeInterval, p95: TimeInterval, count: Int)] {
        withLock {
            stageDurations.mapValues { values in
                (
                    Self.percentile(values, 0.50),
                    Self.percentile(values, 0.95),
                    values.count
                )
            }
        }
    }

    /// Per-frame stage totals. A nested stage that runs several times per frame
    /// contributes its frame sum here, so percentile-over-frames figures are
    /// additive against other per-frame stages.
    func frameStageSummary() -> [String: (p50: TimeInterval, p95: TimeInterval, count: Int)] {
        withLock {
            frameStageDurations.mapValues { values in
                (
                    Self.percentile(values, 0.50),
                    Self.percentile(values, 0.95),
                    values.count
                )
            }
        }
    }

    func recordFrameDelta(raw: TimeInterval, dropped: TimeInterval) {
        guard raw.isFinite, dropped.isFinite, raw >= 0, dropped >= 0 else { return }
        withLock {
            maximumRawFrameTime = max(maximumRawFrameTime, raw)
            droppedFrameTime += dropped
            if dropped > 0 {
                discontinuityCount += 1
            }
        }
    }

    func recordDrawableMiss() {
        withLock { drawableMissed += 1 }
    }

    func recordPreparation(drawableWait: TimeInterval, preEncode: TimeInterval) {
        withLock {
            drawableWaitDurations.append(max(0, drawableWait))
            preEncodeDurations.append(max(0, preEncode))
        }
    }

    func recordMainFrame(duration: TimeInterval) {
        withLock { mainFrameDurations.append(max(0, duration)) }
    }

    func recordCommandBufferUnavailable() {
        withLock { failed += 1 }
    }

    func recordSubmitted(on commandBuffer: MTLCommandBuffer) {
        let token = withLock { () -> UInt64 in
            submitted += 1
            return generation
        }
        commandBuffer.addCompletedHandler { [weak self] buffer in
            self?.recordCompletion(buffer, generation: token)
        }
    }

    /// Active evidence only: associates particle draws that were actually
    /// encoded with the shared frame command buffer that owns their GPU work.
    /// Ordinary playback never calls this because it has no performance
    /// telemetry instance.
    func recordParticleSubmission(
        _ observations: [SceneParticlePerformanceObservation],
        on commandBuffer: MTLCommandBuffer
    ) {
        guard !observations.isEmpty else { return }
        let frames = observations.reduce(into: [Int: ParticleFrame]()) {
            result, observation in
            var frame = result[observation.layerID] ?? ParticleFrame()
            frame.batches += 1
            frame.instances += max(0, observation.instanceCount)
            if observation.isRefraction {
                frame.refractionBatches += 1
            }
            result[observation.layerID] = frame
        }
        let token = withLock { () -> UInt64 in
            for (layerID, frame) in frames {
                var accumulator = particleLayers[layerID]
                    ?? ParticleLayerAccumulator()
                accumulator.submittedFrames += 1
                accumulator.encodedBatches += frame.batches
                accumulator.encodedInstances += frame.instances
                accumulator.refractionBatches += frame.refractionBatches
                particleLayers[layerID] = accumulator
            }
            return generation
        }
        commandBuffer.addCompletedHandler { [weak self] buffer in
            self?.recordParticleCompletion(
                frames,
                succeeded: buffer.status == .completed,
                generation: token
            )
        }
    }

    func particleLayerSnapshot() -> [Int: SceneParticleLayerPerformanceSnapshot] {
        withLock {
            particleLayers.reduce(into: [:]) { result, element in
                let (layerID, value) = element
                result[layerID] = SceneParticleLayerPerformanceSnapshot(
                    layerID: layerID,
                    submittedFrames: value.submittedFrames,
                    completedFrames: value.completedFrames,
                    failedFrames: value.failedFrames,
                    encodedBatches: value.encodedBatches,
                    completedBatches: value.completedBatches,
                    encodedInstances: value.encodedInstances,
                    completedInstances: value.completedInstances,
                    refractionBatches: value.refractionBatches,
                    completedRefractionBatches: value.completedRefractionBatches
                )
            }
        }
    }

    func recordWillPresent(_ drawable: CAMetalDrawable, streamID: UInt64) {
        let token = withLock {
            drawablePresentationCounts?[streamID, default: .init()].armed += 1
            return generation
        }
        drawable.addPresentedHandler { [weak self] presentedDrawable in
            self?.recordPresented(
                at: presentedDrawable.presentedTime,
                streamID: streamID,
                generation: token,
                fromDrawable: true
            )
        }
    }

    func drawablePresentationDiagnosticSample() -> (
        elapsed: TimeInterval, submitted: Int, completed: Int, streams: [UInt64: DrawablePresentationCounts]
    )? {
        withLock {
            guard let drawablePresentationCounts else { return nil }
            return (ProcessInfo.processInfo.systemUptime - measurementStart,
                    submitted, completed, drawablePresentationCounts)
        }
    }

    func recordPresented(at uptime: TimeInterval, streamID: UInt64) {
        let token = withLock { generation }
        recordPresented(at: uptime, streamID: streamID, generation: token)
    }

    func snapshot(
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        displayModeRefreshRates: [UInt64: Double] = [:]
    ) -> SceneFramePerformanceSnapshot {
        withLock {
            let elapsed = max(uptime - measurementStart, .leastNonzeroMagnitude)
            let presentationIntervals = presentationStreams.values.flatMap(\.intervals).sorted()
            var presentationsByStreamID: [UInt64: ScenePresentationPerformance] = [:]
            for (streamID, stream) in presentationStreams {
                let intervals = stream.intervals.sorted()
                let middle = intervals.count / 2
                let median = intervals.isEmpty ? 0 : (intervals[(intervals.count - 1) / 2] + intervals[middle]) / 2
                presentationsByStreamID[streamID] = ScenePresentationPerformance(
                    presented: stream.presented,
                    intervalCount: intervals.count,
                    intervalP50: median,
                    intervalP95: Self.percentile(inSorted: intervals, 0.95),
                    intervalP99: Self.percentile(inSorted: intervals, 0.99),
                    intervalMax: intervals.last ?? 0,
                    intervalsByModePeriod: displayModeRefreshRates[streamID].flatMap {
                        Self.intervalsByModePeriod(intervals, refreshRate: $0)
                    }
                )
            }
            return SceneFramePerformanceSnapshot(
                elapsed: elapsed,
                driverCallbacks: driverCallbacks,
                submitted: submitted,
                completed: completed,
                failed: failed,
                submittedFPS: Double(submitted) / elapsed,
                completedFPS: Double(completed) / elapsed,
                presented: presented,
                presentationStreamCount: presentationStreams.count,
                presentationsByStreamID: presentationsByStreamID,
                cadence: cadence,
                presentationIntervalCount: presentationIntervals.count,
                presentationIntervalP50: Self.percentile(inSorted: presentationIntervals, 0.50),
                presentationIntervalP95: Self.percentile(inSorted: presentationIntervals, 0.95),
                presentationIntervalP99: Self.percentile(inSorted: presentationIntervals, 0.99),
                presentationIntervalMax: presentationIntervals.last ?? 0,
                presentationOverOneAndHalfBudget: Self.countOverThreshold(
                    presentationIntervals,
                    threshold: presentationFrameBudget * 1.5
                ),
                callbackIntervalP50: Self.percentile(callbackIntervals, 0.50),
                callbackIntervalP95: Self.percentile(callbackIntervals, 0.95),
                callbackIntervalMax: callbackIntervals.max() ?? 0,
                callbackOverBudget: Self.countOverBudget(callbackIntervals, multiplier: 1),
                callbackOverDoubleBudget: Self.countOverBudget(callbackIntervals, multiplier: 2),
                discontinuityCount: discontinuityCount,
                droppedFrameTime: droppedFrameTime,
                maximumRawFrameTime: maximumRawFrameTime,
                drawableMissed: drawableMissed,
                drawableWaitP95: Self.percentile(drawableWaitDurations, 0.95),
                drawableWaitMax: drawableWaitDurations.max() ?? 0,
                preEncodeP95: Self.percentile(preEncodeDurations, 0.95),
                preEncodeMax: preEncodeDurations.max() ?? 0,
                mainFrameP95: Self.percentile(mainFrameDurations, 0.95),
                mainFrameMax: mainFrameDurations.max() ?? 0,
                cpuFrameP50: Self.percentile(cpuFrameDurations, 0.50),
                cpuFrameP95: Self.percentile(cpuFrameDurations, 0.95),
                cpuFrameMax: cpuFrameDurations.max() ?? 0,
                cpuOverBudget: Self.countOverBudget(cpuFrameDurations, multiplier: 1),
                cpuOverDoubleBudget: Self.countOverBudget(cpuFrameDurations, multiplier: 2),
                gpuSampleCount: gpuFrameDurations.count,
                gpuFrameP50: Self.percentile(gpuFrameDurations, 0.50),
                gpuFrameP95: Self.percentile(gpuFrameDurations, 0.95),
                gpuFrameMax: gpuFrameDurations.max() ?? 0,
                gpuOverBudget: Self.countOverBudget(gpuFrameDurations, multiplier: 1),
                gpuOverDoubleBudget: Self.countOverBudget(gpuFrameDurations, multiplier: 2)
            )
        }
    }

    private func recordCompletion(_ commandBuffer: MTLCommandBuffer, generation token: UInt64) {
        let succeeded = commandBuffer.status == .completed
        let gpuStart = commandBuffer.gpuStartTime
        let gpuEnd = commandBuffer.gpuEndTime
        withLock {
            guard generation == token else { return }
            if succeeded {
                completed += 1
            } else {
                failed += 1
            }
            if gpuStart > 0, gpuEnd >= gpuStart {
                gpuFrameDurations.append(gpuEnd - gpuStart)
            }
        }
    }

    private func recordParticleCompletion(
        _ frames: [Int: ParticleFrame],
        succeeded: Bool,
        generation token: UInt64
    ) {
        withLock {
            guard generation == token else { return }
            for (layerID, frame) in frames {
                var accumulator = particleLayers[layerID]
                    ?? ParticleLayerAccumulator()
                if succeeded {
                    accumulator.completedFrames += 1
                    accumulator.completedBatches += frame.batches
                    accumulator.completedInstances += frame.instances
                    accumulator.completedRefractionBatches += frame.refractionBatches
                } else {
                    accumulator.failedFrames += 1
                }
                particleLayers[layerID] = accumulator
            }
        }
    }

    private func recordPresented(
        at uptime: TimeInterval,
        streamID: UInt64,
        generation token: UInt64,
        fromDrawable: Bool = false
    ) {
        withLock {
            let isCurrentGeneration = generation == token
            if fromDrawable {
                drawablePresentationCounts?[streamID, default: .init()]
                    .recordCallback(presentedTime: uptime, isCurrentGeneration: isCurrentGeneration)
            }
            guard isCurrentGeneration, uptime.isFinite, uptime > 0 else { return }
            presented += 1
            let previous = presentationStreams[streamID]?.lastPresentation ?? 0
            presentationStreams[streamID, default: PresentationStream()].presented += 1
            if uptime > previous {
                if previous > 0 {
                    presentationStreams[streamID]?.intervals.append(uptime - previous)
                }
                presentationStreams[streamID]?.lastPresentation = uptime
            }
        }
    }

    private static func intervalsByModePeriod(_ intervals: [TimeInterval], refreshRate: Double) -> [Int]? {
        guard refreshRate.isFinite, refreshRate > 0 else { return nil }
        // Index zero holds intervals that cannot be assigned to a mode period.
        return intervals.reduce(into: [Int](repeating: 0, count: 25)) { counts, interval in
            let periods = interval * refreshRate
            let nearest = periods.rounded()
            if nearest >= 1, nearest < Double(counts.count), abs(periods - nearest) <= 0.20 {
                counts[Int(nearest)] += 1
            } else {
                counts[0] += 1
            }
        }
    }

    private static func percentile(_ values: [TimeInterval], _ quantile: Double) -> TimeInterval {
        percentile(inSorted: values.sorted(), quantile)
    }

    private static func percentile(inSorted sorted: [TimeInterval], _ quantile: Double) -> TimeInterval {
        guard !sorted.isEmpty else { return 0 }
        let index = Int((Double(sorted.count - 1) * quantile).rounded(.up))
        return sorted[min(max(index, 0), sorted.count - 1)]
    }

    private static func countOverBudget(_ values: [TimeInterval], multiplier: Double) -> Int {
        let threshold = frameBudget * multiplier
        return countOverThreshold(values, threshold: threshold)
    }

    private static func countOverThreshold(
        _ values: [TimeInterval],
        threshold: TimeInterval
    ) -> Int {
        return values.reduce(into: 0) { count, value in
            if value > threshold { count += 1 }
        }
    }

    private func withLock<Result>(_ operation: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}

nonisolated struct SceneProductPerformanceSurface: Equatable {
    let displayID: UInt32
    let identity: String
    let windowNumber: Int
    let maximumFPS: Int
    let modeRefreshRate: Double
    let minimumRefreshInterval: TimeInterval
    let maximumRefreshInterval: TimeInterval
}

nonisolated struct SceneProductPerformanceWindow {
    let requestID: UUID
    let sessionID: UUID
    let selectedFPS: Int
    let effectiveFPS: Double
    let finalizedAt: TimeInterval
    var startedAt: TimeInterval?
    var surfaces: [SceneProductPerformanceSurface] = []
    private(set) var stabilitySamples = 0
    private(set) var maximumStabilitySampleGap: TimeInterval = 0
    private var lastStabilitySample: TimeInterval?

    init(requestID: UUID, sessionID: UUID, selectedFPS: Int, effectiveFPS: Double, finalizedAt: TimeInterval) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.selectedFPS = selectedFPS
        self.effectiveFPS = effectiveFPS
        self.finalizedAt = finalizedAt
    }

    mutating func recordStabilitySample(at now: TimeInterval) {
        stabilitySamples += 1
        if let lastStabilitySample {
            maximumStabilitySampleGap = max(maximumStabilitySampleGap, now - lastStabilitySample)
        }
        lastStabilitySample = now
    }

    func receipt(daemonPID: Int32, snapshot: SceneFramePerformanceSnapshot?, failure: String?) -> [String: Any] {
        var receipt: [String: Any] = [
            "requestID": requestID.uuidString, "sessionID": sessionID.uuidString,
            "daemonPID": daemonPID, "selectedFPS": selectedFPS, "effectiveFPS": effectiveFPS, "passed": false,
            "stabilitySamples": stabilitySamples, "maximumStabilitySampleGapSeconds": maximumStabilitySampleGap
        ]
        guard let snapshot, let startedAt else {
            receipt["failure"] = failure
            return receipt
        }
        let hasPresentations = surfaces.allSatisfy {
            (snapshot.presentationsByStreamID[UInt64($0.displayID)]?.intervalCount ?? 0) > 0
        }
        receipt["passed"] = hasPresentations
        if !hasPresentations { receipt["failure"] = "product-performance-presentation-missing" }
        receipt["warmupSeconds"] = startedAt - finalizedAt
        receipt["elapsedSeconds"] = snapshot.elapsed
        receipt["timerCallbacks"] = snapshot.cadence.timerCallbacks
        receipt["simulationCallbacks"] = snapshot.driverCallbacks
        receipt["admissionWaits"] = snapshot.cadence.admissionWaits
        receipt["timerExpiredSlots"] = snapshot.cadence.timerExpiredSlots
        receipt["admissionExpiredSlots"] = snapshot.cadence.admissionExpiredSlots
        receipt["scheduleRealignments"] = snapshot.cadence.scheduleRealignments
        receipt["submitted"] = snapshot.submitted
        receipt["completed"] = snapshot.completed
        receipt["failed"] = snapshot.failed
        receipt["presented"] = snapshot.presented
        receipt["drawableMissed"] = snapshot.drawableMissed
        receipt["drawableWaitP95MS"] = snapshot.drawableWaitP95 * 1_000
        receipt["rendererWallP95MS"] = snapshot.cpuFrameP95 * 1_000
        receipt["gpuP95MS"] = snapshot.gpuFrameP95 * 1_000
        receipt["surfaces"] = surfaces.map { surface -> [String: Any] in
            let present = snapshot.presentationsByStreamID[UInt64(surface.displayID)]
            var result: [String: Any] = [
                "displayID": surface.displayID, "surfaceIdentity": surface.identity, "windowNumber": surface.windowNumber,
                "maximumDisplayFPS": surface.maximumFPS, "modeRefreshRate": surface.modeRefreshRate,
                "minimumRefreshInterval": surface.minimumRefreshInterval, "maximumRefreshInterval": surface.maximumRefreshInterval,
                "presented": present?.presented ?? 0, "presentIntervals": present?.intervalCount ?? 0,
                "presentP50MS": (present?.intervalP50 ?? 0) * 1_000,
                "presentP95MS": (present?.intervalP95 ?? 0) * 1_000,
                "presentP99MS": (present?.intervalP99 ?? 0) * 1_000,
                "presentMaxMS": (present?.intervalMax ?? 0) * 1_000
            ]
            result["presentIntervalsByModePeriod"] = present?.intervalsByModePeriod
            return result
        }
        return receipt
    }
}

#else
// Shared signatures carry only nil in Release; no observer can be constructed.
nonisolated enum SceneFramePerformanceTelemetry: Sendable {
    static var debugEvidence: Self? { nil }
}
nonisolated enum SceneParticlePerformanceObservation: Sendable {}
#endif

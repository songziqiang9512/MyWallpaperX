import Foundation

/// Typed control state for authored TEX sprite playback. The runtime owns no
/// texture, provider, timer, or clock: it samples immutable frame metadata
/// against the host's existing SceneClock and returns one playback time for
/// the existing SceneSpriteAnimation consumer.
nonisolated final class SceneTextureAnimationPlaybackRuntime: @unchecked Sendable {
    nonisolated enum Failure: Error, Equatable, Sendable {
        case conflictingDefinition(layerID: Int)
        case unknownLayer(layerID: Int)
        case invalidFrame(layerID: Int)
        case invalidRate(layerID: Int)
        case commandBudgetExceeded
    }

    nonisolated private struct Definition: Equatable {
        let sourceIdentity: String
        // Keep only the sampling timeline on live layers. An author's original
        // effective durations live in the source-identity row below.
        let frameEndTimes: [Float]
        let duration: Double

        init(sourceIdentity: String, animation: SceneSpriteAnimation) {
            self.sourceIdentity = sourceIdentity
            frameEndTimes = animation.frameEndTimes
            duration = Double(animation.duration)
        }

        var frameCount: Int { frameEndTimes.count }

        func normalizedPlaybackTime(_ value: Double) -> Double {
            guard duration > 0 else { return 0 }
            var result = value.truncatingRemainder(dividingBy: duration)
            if result < 0 { result += duration }
            return result
        }

        func playbackTime(forFrame frame: Double) -> Double {
            guard frameCount > 0 else { return 0 }
            let index = min(max(Int(frame), 0), frameCount - 1)
            return index == 0 ? 0 : Double(frameEndTimes[index - 1])
        }

        func samplingTime(_ normalized: Double) -> Float {
            // Renderer playback is Float. Quantization can advance to the
            // next frame, including rounding the last instant up to the loop end.
            // A negative remainder close to zero may round up when its
            // period is added. The endpoint still wraps before Float sampling.
            guard normalized < duration else { return 0 }
            let time = Float(normalized)
            return time < Float(duration) ? time : 0
        }

        func frame(atNormalizedTime time: Double) -> Double {
            // The public API reports the discrete frame currently sampled by
            // the renderer.  Authored scripts commonly use strict equality
            // against `frameCount - 1` to schedule stop/restart callbacks.
            return Double(SceneSpriteAnimation.frameIndex(
                atNormalizedTime: samplingTime(time), frameEndTimes: frameEndTimes
            ))
        }
    }

    nonisolated private struct LocalState: Equatable {
        var anchorSceneTime: Double
        var anchorPlaybackTime: Double
        var rate: Double
        var isPlaying: Bool

        func playbackTime(at sceneTime: Double, definition: Definition) -> Double {
            let elapsed = isPlaying
                ? (sceneTime - anchorSceneTime) * rate
                : 0
            return definition.normalizedPlaybackTime(anchorPlaybackTime + elapsed)
        }
    }

    private static let maximumCommandsPerFrame = 64
    private static let maximumAbsoluteRate = 16.0
    private let lock = NSLock()
    private var definitions: [Int: Definition] = [:]
    // Preserve the source's exact comparison data even after its last live
    // consumer retires, but not its separate cumulative sampling allocation.
    private var sourceFrameDurations: [String: [Float]] = [:]
    private var localStates: [Int: LocalState] = [:]

    @discardableResult
    func register(
        layerID: Int,
        sourceIdentity: String,
        animation: SceneSpriteAnimation
    ) -> Result<Void, Failure> {
        let definition = Definition(
            sourceIdentity: sourceIdentity,
            animation: animation
        )
        lock.lock()
        defer { lock.unlock() }
        let existing = definitions[layerID]
        if let existing, existing != definition {
            return .failure(.conflictingDefinition(layerID: layerID))
        }
        if let existingDurations = sourceFrameDurations[sourceIdentity],
           existingDurations != animation.frameDurations {
            return .failure(.conflictingDefinition(layerID: layerID))
        }
        definitions[layerID] = definition
        // Share equal values with the latest registration, as before.
        sourceFrameDurations[sourceIdentity] = animation.frameDurations
        return .success(())
    }

    func retire(layerIDs: Set<Int>) {
        lock.lock()
        defer { lock.unlock() }
        for layerID in layerIDs {
            definitions.removeValue(forKey: layerID)
            localStates.removeValue(forKey: layerID)
        }
    }

    func snapshots(sceneTime: TimeInterval) -> [Int: SceneTextureAnimationSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        var output: [Int: SceneTextureAnimationSnapshot] = [:]
        if definitions.count > 1 { output.reserveCapacity(definitions.count) }
        for (layerID, definition) in definitions {
            let sharedTime = definition.normalizedPlaybackTime(sceneTime)
            let sharedFrame = definition.frame(atNormalizedTime: sharedTime)
            let state = localStates[layerID]
            let currentFrame = state.map {
                definition.frame(atNormalizedTime: $0.playbackTime(at: sceneTime, definition: definition))
            } ?? sharedFrame
            output[layerID] = SceneTextureAnimationSnapshot(
                layerID: layerID,
                frameCount: definition.frameCount,
                duration: definition.duration,
                rate: state?.rate ?? 1,
                currentFrame: currentFrame,
                isPlaying: state?.isPlaying ?? true,
                sharedRate: 1,
                sharedCurrentFrame: sharedFrame,
                sharedIsPlaying: true
            )
        }
        return output
    }

    func playbackTimes<LayerIDs: Collection>(
        layerIDs: LayerIDs,
        sceneTime: TimeInterval
    ) -> [Int: Float] where LayerIDs.Element == Int {
        guard !layerIDs.isEmpty else { return [:] }
        lock.lock()
        defer { lock.unlock() }
        return layerIDs.reduce(into: [:]) { output, layerID in
            guard let definition = definitions[layerID] else { return }
            let value = localStates[layerID]?.playbackTime(
                at: sceneTime,
                definition: definition
            ) ?? definition.normalizedPlaybackTime(sceneTime)
            output[layerID] = definition.samplingTime(value)
        }
    }

    func validate(_ commands: [SceneTextureAnimationCommand]) -> Result<Void, Failure> {
        lock.lock()
        defer { lock.unlock() }
        if let failure = rejection(of: commands) { return .failure(failure) }
        return .success(())
    }

    @discardableResult
    func apply(
        _ commands: [SceneTextureAnimationCommand],
        sceneTime: TimeInterval
    ) -> Result<Void, Failure> {
        lock.lock()
        defer { lock.unlock() }
        if let failure = rejection(of: commands) { return .failure(failure) }

        // Definitions cannot change while this lock is held. Validate the
        // whole bundle first, then edit only the clocks it actually touches.
        for command in commands {
            if case .join = command.action {
                localStates.removeValue(forKey: command.layerID)
                continue
            }
            let definition = definitions[command.layerID]!
            let existing = localStates[command.layerID]
            var state = existing ?? LocalState(
                anchorSceneTime: sceneTime, anchorPlaybackTime: 0, rate: 1, isPlaying: true
            )
            func currentPlaybackTime() -> Double {
                if existing == nil { state.anchorPlaybackTime = definition.normalizedPlaybackTime(sceneTime) }
                return state.playbackTime(at: sceneTime, definition: definition)
            }
            switch command.action {
            case .play:
                state.anchorPlaybackTime = currentPlaybackTime()
                state.isPlaying = true
            case .pause:
                state.anchorPlaybackTime = currentPlaybackTime()
                state.isPlaying = false
            case .stop:
                state.anchorPlaybackTime = 0
                state.isPlaying = false
            case let .setFrame(frame):
                state.anchorPlaybackTime = definition.playbackTime(forFrame: frame)
            case let .setRate(rate):
                state.anchorPlaybackTime = currentPlaybackTime()
                state.rate = rate
            case .join:
                break
            }
            state.anchorSceneTime = sceneTime
            localStates[command.layerID] = state
        }
        return .success(())
    }

    private func rejection(of commands: [SceneTextureAnimationCommand]) -> Failure? {
        guard commands.count <= Self.maximumCommandsPerFrame else { return .commandBudgetExceeded }
        for command in commands {
            // Only seek needs the TEX definition. Other actions need just
            // membership; avoid retaining both timeline arrays to prove it.
            let index = definitions.index(forKey: command.layerID)
            guard let index else { return .unknownLayer(layerID: command.layerID) }
            switch command.action {
            case let .setFrame(frame):
                guard frame.isFinite, frame >= 0,
                      frame.rounded(.towardZero) == frame,
                      frame < Double(definitions.values[index].frameCount) else {
                    return .invalidFrame(layerID: command.layerID)
                }
            case let .setRate(rate):
                guard rate.isFinite, abs(rate) <= Self.maximumAbsoluteRate else {
                    return .invalidRate(layerID: command.layerID)
                }
            default: break
            }
        }
        return nil
    }
}

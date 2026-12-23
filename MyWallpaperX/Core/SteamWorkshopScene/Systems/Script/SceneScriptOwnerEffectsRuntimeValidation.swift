import Foundation

nonisolated struct SceneScriptOwnerEffectsRuntimeFailure: Sendable {
    nonisolated enum Subsystem: String, Sendable {
        case animation = "animationCommands"
        case mediaPlayback = "mediaPlaybackCommands"
        case textureAnimation = "textureAnimationCommands"
        case puppetBone = "puppetBoneMutations"
        case puppetAnimation = "puppetAnimationCommands"
    }

    let ownerTarget: SceneDynamicTarget
    let subsystem: Subsystem
    let commandCount: Int
    let reason: String
}

/// Side-effect-free validation for the non-layer parts of one SceneScript
/// owner transaction. Layer admission drives the fixed-point loop; these
/// results only decide which complete owner bundles must be removed.
nonisolated enum SceneScriptOwnerEffectsRuntimeValidation {
    @MainActor static func failures(
        for effects: [SceneScriptOwnerEffects],
        createdVideoConsumers: [Int: String] = [:],
        timelineRuntime: SceneTimelinePlaybackRuntime,
        textureAnimationRuntime: SceneTextureAnimationPlaybackRuntime,
        videoRegistry: SceneVideoTextureSourceRegistry?,
        soundRegistry: SceneSoundPlaybackRegistry? = nil,
        timing: SceneFrameTiming,
        puppetAnimationRuntime: ScenePuppetAnimationPlaybackRuntime? = nil
    ) -> [SceneScriptOwnerEffectsRuntimeFailure] {
        var failures: [SceneScriptOwnerEffectsRuntimeFailure] = []
        var puppetCommandCount = 0
        var textureAnimationCommandCount = 0
        var mediaCommandCount = 0
        var hasPuppetAnimation = false
        var hasPuppetBone = false
        var hasTimeline = false
        // Count and classify the immutable owner batch once. A signed Puppet
        // registration total may cancel out, so it cannot stand in for presence.
        for owner in effects {
            puppetCommandCount += owner.puppetAnimationCommands.count
            puppetCommandCount += owner.puppetAnimationCallbackRegistrations
            textureAnimationCommandCount += owner.textureAnimationCommands.count
            mediaCommandCount += owner.mediaPlaybackCommands.count
            hasPuppetAnimation = hasPuppetAnimation || !owner.puppetAnimationCommands.isEmpty
                || owner.puppetAnimationCallbackRegistrations != 0
            hasPuppetBone = hasPuppetBone || !owner.puppetBoneMutations.isEmpty
            hasTimeline = hasTimeline || !owner.animationMutations.isEmpty
        }
        if hasPuppetAnimation {
            for owner in effects where !owner.puppetAnimationCommands.isEmpty
                || owner.puppetAnimationCallbackRegistrations != 0 {
                let reason: String?
                if owner.puppetAnimationCallbackRegistrations < 0 {
                    reason = "invalid Puppet animation callback registration count"
                } else if puppetCommandCount > 64 {
                    reason = "frame Puppet animation command budget exceeded"
                } else if let puppetAnimationRuntime {
                    let requiresSource = owner.puppetAnimationCallbackRegistrations != 0
                        || owner.puppetAnimationCommands.contains {
                            if case .setVisible = $0.action { return true }
                            return false
                        }
                    let validation: Result<Void, ScenePuppetAnimationPlaybackRuntime.Failure>?
                    if requiresSource {
                        validation = ScenePuppetAnimationPropertyTarget.source(for: owner.ownerTarget).map { source in
                            puppetAnimationRuntime.validate(owner.puppetAnimationCommands,
                                sourceLayerID: source.layerID, sourceAnimationLayerID: source.animationLayerID,
                                frameIndex: timing.frameIndex)
                        }
                    } else {
                        validation = puppetAnimationRuntime.validate(owner.puppetAnimationCommands,
                            frameIndex: timing.frameIndex)
                    }
                    if let validation {
                        switch validation {
                        case .success: reason = nil
                        case let .failure(failure): reason = String(describing: failure)
                        }
                    } else {
                        reason = "Puppet visibility and ended callbacks require a prepared nested owner"
                    }
                } else { reason = "Puppet animation runtime unavailable" }
                if let reason {
                    failures.append(.init(ownerTarget: owner.ownerTarget, subsystem: .puppetAnimation,
                        commandCount: owner.puppetAnimationCommands.count
                            + owner.puppetAnimationCallbackRegistrations, reason: reason))
                }
            }
        }
        if hasPuppetBone {
            for owner in effects where !owner.puppetBoneMutations.isEmpty {
                let ownerLayerID: Int? = {
                    switch owner.ownerTarget {
                    case .camera(.origin): return owner.sourceLayerID
                    case let .layer(id, _), let .text(id, _), let .particle(id, _),
                         let .effectConstant(id, _, _, _), let .effectVisibility(id, _),
                         let .scriptInstanceProperty(id, _): return id
                    default: return nil
                    }
                }()
                let valid = ownerLayerID != nil && owner.puppetBoneMutations.allSatisfy {
                    guard $0.layerID == ownerLayerID && $0.boneIndex >= 0 else { return false }
                    switch $0.operation {
                    case let .matrix(matrix): return matrix.count == 16 && matrix.allSatisfy { Float($0).isFinite }
                    case let .impulse(value):
                        let vector = SIMD3<Float>(value)
                        return vector.x.isFinite && vector.y.isFinite && vector.z.isFinite
                    }
                }
                if !valid {
                    failures.append(.init(
                        ownerTarget: owner.ownerTarget,
                        subsystem: .puppetBone,
                        commandCount: owner.puppetBoneMutations.count,
                        reason: "invalid Puppet bone mutation identity or payload"
                    ))
                }
            }
        }
        if hasTimeline {
            for owner in effects where !owner.animationMutations.isEmpty {
                if case let .failure(failure) = timelineRuntime.validate(
                    owner.animationMutations,
                    sceneTime: timing.sceneTime
                ) {
                    failures.append(.init(
                        ownerTarget: owner.ownerTarget,
                        subsystem: .animation,
                        commandCount: owner.animationMutations.count,
                        reason: String(describing: failure)
                    ))
                }
            }
        }
        if textureAnimationCommandCount != 0 {
            for owner in effects where !owner.textureAnimationCommands.isEmpty {
                let reason: String
                if textureAnimationCommandCount > 64 {
                    reason = "frame texture animation command budget exceeded"
                } else if case let .failure(failure) = textureAnimationRuntime.validate(owner.textureAnimationCommands) {
                    reason = String(describing: failure)
                } else {
                    continue
                }
                failures.append(.init(
                    ownerTarget: owner.ownerTarget,
                    subsystem: .textureAnimation,
                    commandCount: owner.textureAnimationCommands.count,
                    reason: reason
                ))
            }
        }

        guard mediaCommandCount != 0 else { return failures }
        if mediaCommandCount > 64 {
            for owner in effects where !owner.mediaPlaybackCommands.isEmpty {
                failures.append(.init(
                    ownerTarget: owner.ownerTarget,
                    subsystem: .mediaPlayback,
                    commandCount: owner.mediaPlaybackCommands.count,
                    reason: "frame media playback command budget exceeded"
                ))
            }
            return failures
        }
        for owner in effects where !owner.mediaPlaybackCommands.isEmpty {
            let video = owner.mediaPlaybackCommands.filter { $0.destination == .videoTexture }
            let sound = owner.mediaPlaybackCommands.filter { $0.destination == .soundLayer }
            var reason: String?
            if !video.isEmpty {
                if let videoRegistry {
                    if case let .failure(failure) = videoRegistry.validate(video,
                        createdConsumers: createdVideoConsumers, timing: timing) {
                        reason = String(describing: failure)
                    }
                } else { reason = "video registry unavailable" }
            }
            if reason == nil, !sound.isEmpty {
                if let soundRegistry {
                    if case let .failure(failure) = soundRegistry.validate(sound) {
                        reason = String(describing: failure)
                    }
                } else { reason = "sound registry unavailable" }
            }
            if let reason {
                failures.append(.init(ownerTarget: owner.ownerTarget, subsystem: .mediaPlayback,
                    commandCount: owner.mediaPlaybackCommands.count, reason: reason))
            }
        }
        return failures
    }
}

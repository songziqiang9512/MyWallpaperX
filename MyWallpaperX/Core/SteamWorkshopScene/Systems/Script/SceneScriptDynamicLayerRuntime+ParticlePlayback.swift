import Foundation

nonisolated extension SceneScriptDynamicLayerRuntime {
    /// Recomputed inside the existing owner fixed point; it never mutates an
    /// instance. Callback epochs recover event order after owner grouping.
    func particlePlaybackPlan(
        for effects: [SceneScriptOwnerEffects],
        observations: [Int: SceneParticlePlaybackObservation],
        layerPlan: SceneScriptLayerMutationPlan
    ) -> SceneScriptLayerMutationPlan {
        guard let first = effects.firstIndex(where: { !$0.particlePlaybackCommands.isEmpty }) else {
            return layerPlan
        }
        var plan = layerPlan
        var commandOwners: [SceneDynamicTarget: (budget: Int, unavailable: Bool)] = [:]
        var ownerOrder: [SceneDynamicTarget] = []
        var commands: [(SceneDynamicTarget, SceneScriptParticlePlaybackCommand)] = []
        var exceedsCommandBudget = false
        for effect in effects[first...] where !effect.particlePlaybackCommands.isEmpty {
            if commandOwners[effect.ownerTarget] == nil {
                commandOwners[effect.ownerTarget] = (0, false)
                ownerOrder.append(effect.ownerTarget)
            }
            if !exceedsCommandBudget {
                if effect.particlePlaybackCommands.count > 64 - commands.count {
                    exceedsCommandBudget = true
                } else {
                    for command in effect.particlePlaybackCommands { commands.append((effect.ownerTarget, command)) }
                }
            }
        }
        var failures: [SceneScriptLayerMutationOwnerFailure] = []
        if exceedsCommandBudget {
            failures = ownerOrder.map { .init(ownerTarget: $0,
                failure: .mutationOverflow("particle playback command budget exceeded")) }
        } else {
            // Other callbacks for the same owner count even without a particle command.
            for effect in effects {
                guard let index = commandOwners.index(forKey: effect.ownerTarget) else { continue }
                commandOwners.values[index].budget += effect.particlePlaybackCommands.count
                    + effect.layerMutations.count + effect.animationMutations.count + effect.materialFunctionMutations.count
                    + effect.mediaPlaybackCommands.count + effect.textureAnimationCommands.count + effect.puppetBoneMutations.count
                    + effect.puppetAnimationCommands.count + effect.puppetAnimationCallbackRegistrations
            }
            for (target, command) in commands {
                let index = commandOwners.index(forKey: target)!
                let owner = commandOwners.values[index]
                guard owner.budget <= 256, !owner.unavailable else { continue }
                if let observation = observations[command.layerID],
                   !plan.destroyedAuthoredLayerIDs.contains(command.layerID) {
                    let current = particlePlayback[command.layerID] ?? .init()
                    if observation.intent == current.intent && observation.revision == current.revision { continue }
                }
                commandOwners.values[index].unavailable = true
            }
            for target in ownerOrder {
                let owner = commandOwners[target]!
                if owner.budget > 256 {
                    failures.append(.init(ownerTarget: target,
                        failure: .mutationOverflow("particle playback command budget exceeded")))
                } else if owner.unavailable {
                    failures.append(.init(ownerTarget: target,
                        failure: .invalidArgument("particle playback observation unavailable")))
                }
            }
        }
        if failures.isEmpty {
            commands.sort { left, right in
                if left.1.callbackEpoch != right.1.callbackEpoch { return left.1.callbackEpoch < right.1.callbackEpoch }
                return left.1.ordinal < right.1.ordinal
            }
            for (owner, command) in commands {
                let previous = plan.particlePlayback[command.layerID] ?? .init()
                guard previous.revision < UInt64.max else {
                    failures.append(.init(ownerTarget: owner, failure: .staleOwner)); continue
                }
                let intent: SceneParticlePlaybackIntent
                switch command.action { case .play: intent = .playing; case .pause: intent = .paused; case .stop: intent = .stopped; case .emit: intent = previous.intent }
                let next = SceneParticlePlaybackSnapshot(intent: intent, revision: previous.revision + 1)
                plan.particlePlayback[command.layerID] = next
                plan.particleTransitions.append(.init(layerID: command.layerID, action: command.action, revision: next.revision, count: command.count, callbackEpoch: command.callbackEpoch, ordinal: command.ordinal))
            }
        }
        plan.outcome = .init(committedMutationCount: plan.outcome.committedMutationCount,
            committedDynamicMutationCount: plan.outcome.committedDynamicMutationCount,
            failures: plan.outcome.failures + failures)
        return plan
    }
}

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
        var unavailable: [SceneDynamicTarget: Bool] = [:]
        var ownerOrder: [SceneDynamicTarget] = []
        var commands: [(SceneDynamicTarget, SceneScriptParticlePlaybackCommand)] = []
        var exceedsCommandBudget = false
        // Each host bounds its own writes. An animated skeleton or material
        // update consumes no entries in the particle playback journal.
        for effect in effects[first...] where !effect.particlePlaybackCommands.isEmpty {
            let owner = effect.ownerTarget
            if unavailable[owner] == nil {
                unavailable[owner] = false
                ownerOrder.append(owner)
            }
            guard !exceedsCommandBudget, effect.particlePlaybackCommands.count <= 64 - commands.count else {
                exceedsCommandBudget = true
                continue
            }
            for command in effect.particlePlaybackCommands {
                commands.append((owner, command))
                let current = particlePlayback[command.layerID] ?? .init()
                guard let observation = observations[command.layerID],
                      !plan.destroyedAuthoredLayerIDs.contains(command.layerID),
                      observation.intent == current.intent, observation.revision == current.revision else {
                    unavailable[owner] = true
                    continue
                }
            }
        }
        var failures: [SceneScriptLayerMutationOwnerFailure] = []
        for owner in ownerOrder where exceedsCommandBudget || unavailable[owner] == true {
            failures.append(.init(ownerTarget: owner, failure: exceedsCommandBudget
                ? .mutationOverflow("particle playback command budget exceeded")
                : .invalidArgument("particle playback observation unavailable")))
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

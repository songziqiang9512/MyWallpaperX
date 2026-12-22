import Foundation

extension Harness {
    static func acknowledgementRollback() throws -> [String:Bool] {
        let f = try fixture()
        let author = SceneDynamicTarget.text(layerID: 101, field: .content)
        let peer = SceneDynamicTarget.text(layerID: 104, field: .content)
        let foreign = SceneDynamicTarget.layer(layerID: 110, field: .origin)
        let owner = try creator(f, """
            let child;
            export function update(v) {
                if (!child) child = thisScene.createLayer({text:thisScene.getInitialLayerConfig('clock').text});
                else thisScene.destroyLayer(child);
                return v;
            }
            """)
        let born = try run(owner, f).get()
        owner.commitLayerMutations()
        let projected = adopt(f, born.preparedTextLayerMutations)
        guard let child = projected.definitions.first?.target,
              let childID = born.preparedTextLayerMutations.first?.layerID else {
            throw SceneScriptScalarRuntimeFailure.invalidArgument("missing test clone")
        }
        func install(_ generation: UInt64, for owners: [SceneDynamicTarget]) {
            let ledger = f.program.frameLedger
            for target in owners {
                ledger.consumedMediaThumbnailGenerations[target] = generation
                ledger.consumedMediaPlaybackGenerations[target] = generation
                ledger.consumedMediaPropertiesGenerations[target] = generation
                ledger.consumedMediaTimelineGenerations[target] = generation
                ledger.appliedUserProperties.record(["caption": .string(String(generation))], revision: generation, for: target)
            }
        }
        func expect(_ generation: UInt64?, for target: SceneDynamicTarget) -> Bool {
            let s = f.program.frameStateSnapshot()
            return s.consumedMediaThumbnailGenerations[target] == generation
                && s.consumedMediaPlaybackGenerations[target] == generation
                && s.consumedMediaPropertiesGenerations[target] == generation
                && s.consumedMediaTimelineGenerations[target] == generation
                && (s.appliedUserProperties.changedJSON(
                    for: target, current: ["caption": .string(String(generation ?? 1))], kinds: [:], revision: 999
                ) == nil) == (generation != nil)
        }
        func publish(_ generation: UInt64) {
            _ = f.program.observeMediaEvents(.init(
                playback: .init(state: 1, generation: generation),
                properties: .init(title: "title", artist: "artist", generation: generation),
                thumbnail: .init(hasThumbnail: true, generation: generation),
                timeline: .init(position: 1, duration: 2, generation: generation)
            ))
        }
        func watermark(_ generation: UInt64) -> Bool {
            let s = f.program.frameStateSnapshot()
            return s.observedMediaThumbnailEvent?.generation == generation
                && s.observedMediaPlaybackEvent?.generation == generation
                && s.observedMediaPropertiesEvent?.generation == generation
                && s.observedMediaTimelineEvent?.generation == generation
        }
        // Record the held state; explicitly seed the four callback ledgers as
        // test inputs because prepared clones don't admit media event profiles.
        install(1, for: [author, peer, child])
        publish(1)
        let held = f.program.frameStateSnapshot()
        install(2, for: [author, peer, child])
        publish(2)
        f.program.restoreFrameState(held, rejectedOwnerTargets: [])
        let quiet = expect(2, for: author) && expect(2, for: peer) && expect(2, for: child) && watermark(2)
        f.program.restoreFrameState(held, rejectedOwnerTargets: [author, foreign])
        let selected = expect(1, for: author) && expect(2, for: peer)
            && expect(2, for: child) && expect(nil, for: foreign) && watermark(2)
        let removed = try run(owner, f, 2).get()
        owner.commitLayerMutations()
        _ = f.program.retire(layerIDs: [childID], frame: frame(2),
            effectivePropertyValues: f.values, userPropertiesJSON: f.userJSON)
        let dead = removed.preparedTextLayerMutations.contains { $0.kind == .destroy && $0.layerID == childID }
            && !f.program.inputTargets.contains(child) && expect(nil, for: child)
        // Disabled authored owners keep their installed binding and still participate.
        f.program.disabledTargets.insert(peer)
        f.program.restoreFrameState(held, rejectedOwnerTargets: [child, peer])
        let removedRejected = expect(nil, for: child) && expect(1, for: peer) && watermark(2)
        f.program.restoreFrameState(held)
        let full = expect(nil, for: child) && expect(1, for: author)
            && expect(1, for: peer) && watermark(1)
        return ["quiet":quiet, "selected":selected, "removed":dead, "noRevival":removedRejected, "full":full]
    }
}

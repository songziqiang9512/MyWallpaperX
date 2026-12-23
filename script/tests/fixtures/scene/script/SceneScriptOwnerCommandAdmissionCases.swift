import Foundation

@main
enum SceneScriptOwnerCommandAdmissionCases {
    static let target = SceneDynamicTarget.layer(layerID: 42, field: .alpha)
    static let nested = ScenePuppetAnimationPropertyTarget.visibility(layerID: 42, animationLayerID: 91)
    static let peer = SceneDynamicTarget.layer(layerID: 43, field: .alpha)
    static let identity = ScenePuppetAnimationIdentity(layerID: 42, animationLayerIndex: 0, animationLayerID: 91)
    static let timing = SceneFrameTiming(frameIndex: 1, hostTime: 2, sceneTime: 1,
        rawFrameTime: 0.016, simulationFrameTime: 0.016, droppedFrameTime: 0,
        wallDate: Date(timeIntervalSince1970: 0))

    static func testTimeline() -> SceneTimelinePlaybackRuntime {
        let options = SceneTimelineOptions(fps: 30, length: 60, mode: .loop, startsPaused: false,
            wrapsLoop: false, smoothing: nil, stiffness: nil, parent: nil, children: [])
        let animation = SceneTimelineAnimation(lanes: [[
            .init(frame: 0, value: 0, back: nil, front: nil, locksAngle: nil, locksLength: nil),
            .init(frame: 30, value: 1, back: nil, front: nil, locksAngle: nil, locksLength: nil),
        ]], options: options, isRelative: false, previewValue: nil)
        let binding = SceneTimelineBinding(definition: .init(target: target, valueType: .scalar,
            authoredValue: .scalar(0)), animation: animation, composition: .absolute)
        return SceneTimelinePlaybackRuntime(program: .init(bindings: [binding], diagnostics: []))
    }

    static func testPuppet() throws -> ScenePuppetAnimationPlaybackRuntime {
        let layer = ScenePuppetAnimationLayer(id: 91, animationID: 77, name: "test", additive: false,
            blend: 1, blendIn: false, blendOut: false, blendTime: 0, rate: 1,
            visible: true, visibilityBinding: nil)
        let transform = SceneMdlPuppetAnimation.Transform(translation: .zero, rotation: .zero,
            scale: .init(repeating: 1))
        let clip = SceneMdlPuppetAnimation(id: 77, name: "test", mode: "loop", framesPerSecond: 30,
            frameCount: 2, transformsByBone: [Array(repeating: transform, count: 3)], alphaByBone: nil)
        let runtime = ScenePuppetAnimationPlaybackRuntime()
        try runtime.register(layerID: 42, selection: .init(clips: [
            .init(layer: layer, animation: clip)
        ], composition: .singleAbsolute), authoredLayers: [layer]).get()
        _ = runtime.advance(frameIndex: timing.frameIndex, sceneTime: timing.sceneTime,
            dynamicValues: SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1,
                definitions: []).snapshot)
        return runtime
    }

    static func owner(_ ownerTarget: SceneDynamicTarget, source: Int? = nil,
                      timeline: [SceneTimelinePlaybackMutation] = [],
                      tex: [SceneTextureAnimationCommand] = [],
                      media: [SceneScriptMediaPlaybackCommand] = [],
                      bones: [SceneScriptPuppetBoneMutation] = [],
                      puppet: [ScenePuppetAnimationCommand] = [],
                      registrations: Int = 0) -> SceneScriptOwnerEffects {
        .init(ownerTarget: ownerTarget, sourceLayerID: source, materialFunctionMutations: [],
            animationMutations: timeline, layerMutations: [], mediaPlaybackCommands: media,
            textureAnimationCommands: tex, puppetBoneMutations: bones,
            puppetAnimationCommands: puppet, puppetAnimationCallbackRegistrations: registrations)
    }

    static func texture(_ layerID: Int = 42) -> SceneTextureAnimationCommand {
        .init(layerID: layerID, action: .pause)
    }

    static func bone(_ layerID: Int) -> SceneScriptPuppetBoneMutation {
        .init(layerID: layerID, boneIndex: 0, operation: .impulse(.init(0, 1, 0)), callbackEpoch: 0, ordinal: 0)
    }

    static let video = SceneScriptMediaPlaybackCommand(layerID: 42, action: .pause)
    static let sound = SceneScriptMediaPlaybackCommand(layerID: 42, action: .pause, destination: .soundLayer)

    @MainActor static func main() throws {
        let timeline = testTimeline()
        let puppet = try testPuppet()
        let tex = SceneTextureAnimationPlaybackRuntime()
        try tex.register(layerID: 42, sourceIdentity: "test", animation: .init()).get()
        let puppetBefore = puppet.snapshots()
        let texBefore = tex.snapshots(sceneTime: timing.sceneTime)
        let timelineBefore = timeline.observationSnapshot()
        let valuesBefore = timeline.values(sceneTime: 1.5)
        func failures(_ owners: [SceneScriptOwnerEffects], withPuppet: Bool = true)
            -> [SceneScriptOwnerEffectsRuntimeFailure] {
            SceneScriptOwnerEffectsRuntimeValidation.failures(for: owners, timelineRuntime: timeline,
                textureAnimationRuntime: tex, videoRegistry: nil, timing: timing,
                puppetAnimationRuntime: withPuppet ? puppet : nil)
        }

        let empty = failures([]).isEmpty && failures([owner(target), owner(peer)]).isEmpty
        let accepted = failures([owner(nested, puppet: [.init(identity: identity,
            action: .setVisible(false), callbackEpoch: 1, ordinal: 0)], registrations: 1),
            owner(target, timeline: [.init(target: target, command: .pause)], tex: [texture()],
                bones: [bone(42)]), owner(.camera(.origin), source: 43, bones: [bone(43)])]).isEmpty
        let first = owner(peer, timeline: [.init(target: peer, command: .play)], tex: [texture(43)],
            media: [sound, video], bones: [bone(42)], registrations: -1)
        let mixed = failures([first, owner(nested, media: [sound], registrations: 1)])
        let order = mixed.map(\.subsystem.rawValue) == [
            "puppetAnimationCommands", "puppetBoneMutations", "animationCommands",
            "textureAnimationCommands", "mediaPlaybackCommands", "mediaPlaybackCommands",
        ] && mixed.map(\.ownerTarget) == Array(repeating: peer, count: 5) + [nested]
            && mixed.map(\.commandCount) == [-1, 1, 1, 1, 2, 1]
            && mixed.suffix(2).map(\.reason) == ["video registry unavailable", "sound registry unavailable"]
            && mixed.first?.reason == "invalid Puppet animation callback registration count"
        let cancelled = failures([owner(target, registrations: -2), owner(peer, registrations: 2)])
        let signed = cancelled.map(\.commandCount) == [-2, 2]
            && cancelled.map(\.reason) == ["invalid Puppet animation callback registration count",
                "Puppet visibility and ended callbacks require a prepared nested owner"]
        let textureAtBudget = failures([owner(target, tex: Array(repeating: texture(), count: 64))]).isEmpty
        let mediaAtBudget = failures([owner(target, media: Array(repeating: sound, count: 64))])
        let puppetAtBudget = failures([owner(nested, registrations: 64)]).isEmpty
        let missingPuppet = failures([owner(nested, registrations: 1)], withPuppet: false)
        let budget = failures([owner(nested, tex: Array(repeating: texture(), count: 64),
            media: Array(repeating: sound, count: 64), registrations: 66),
            owner(peer, tex: [texture(43)], media: [video], registrations: -1)])
        let budgetOrder = budget.map(\.reason) == ["frame Puppet animation command budget exceeded",
            "invalid Puppet animation callback registration count", "frame texture animation command budget exceeded",
            "frame texture animation command budget exceeded", "frame media playback command budget exceeded",
            "frame media playback command budget exceeded"]
            && budget.map(\.commandCount) == [66, -1, 64, 1, 64, 1]
            && budget.map(\.ownerTarget) == [nested, peer, nested, peer, nested, peer]

        let outcomes = [
            "empty": empty, "accepted": accepted, "orderedMixedFailures": order,
            "signedRegistrationPresence": signed,
            "exactBudgets": textureAtBudget && puppetAtBudget && mediaAtBudget.count == 1
                && mediaAtBudget.first?.reason == "sound registry unavailable"
                && missingPuppet.first?.reason == "Puppet animation runtime unavailable",
            "overBudgetOwnerOrder": budgetOrder,
            "admissionReadOnly": puppetBefore == puppet.snapshots() && texBefore == tex.snapshots(sceneTime: 1)
                && timelineBefore == timeline.observationSnapshot() && valuesBefore == timeline.values(sceneTime: 1.5),
        ]
        let encoded = try JSONSerialization.data(withJSONObject: outcomes, options: [.sortedKeys])
        print(String(decoding: encoded, as: UTF8.self))
    }
}

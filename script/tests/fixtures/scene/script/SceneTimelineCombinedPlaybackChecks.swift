import Foundation

/// Behavioral checks on a Program produced by the real parser/descriptor/compiler.
/// Observation restore here exercises the Runtime API, not an absent host rollback caller.
enum SceneTimelineCombinedPlaybackChecks {
    static func rates(_ program: SceneTimelineProgram) throws -> [String: Bool] {
        let loop = SceneDynamicTarget.layer(layerID: 10, field: .alpha)
        let single = SceneDynamicTarget.layer(layerID: 30, field: .alpha)
        let aliases: Set<SceneDynamicTarget> = [.camera(.origin), .camera(.zoom)]
        let runtime = SceneTimelinePlaybackRuntime(program: program)
        let reference = SceneTimelinePlaybackRuntime(program: program)
        try reference.apply([.init(target: single, command: .play)], sceneTime: 0).get()
        func seek(_ target: SceneDynamicTarget, _ command: SceneTimelinePlaybackCommand,
                  at time: Double) throws {
            try runtime.apply([.init(target: target, command: command)], sceneTime: time).get()
        }
        func value(_ target: SceneDynamicTarget, _ time: Double) -> SceneDynamicValue? {
            runtime.values(sceneTime: time)[target]
        }
        var facts = ["defaults": runtime.rate(for: loop) == 1 && runtime.rate(for: single) == 1
            && runtime.rate(for: .layer(layerID: 999, field: .alpha)) == nil]
        try seek(loop, .setRate(0), at: 0.5)
        facts["freezesCurrentPosition"] = value(loop, 0.5) == .scalar(0.5)
            && value(loop, 3) == .scalar(0.5) && runtime.rate(for: loop) == 0
        try seek(loop, .setRate(2), at: 3)
        facts["doublesWithoutJump"] = value(loop, 3) == .scalar(0.5)
            && value(loop, 3.125) == reference.values(sceneTime: 0.75)[loop]
            && runtime.rate(for: loop) == 2
        try seek(loop, .setRate(-1), at: 3.125)
        let beforeZero = reference.values(sceneTime: 0.75)[loop]
        let afterZero = reference.values(sceneTime: 1.75)[loop]
        facts["reversesThroughZero"] = value(loop, 3.125) == beforeZero
            && value(loop, 3.875) == .scalar(0) && value(loop, 4.125) == afterZero
        try seek(loop, .setRate(1), at: 4.125)
        facts["fromNegativePhase"] = value(loop, 4.125) == afterZero
            && value(loop, 4.375) == .scalar(0)

        let mirror = SceneTimelineAnimation(lanes: [], options: .init(fps: 1, length: 10,
            mode: .mirror, startsPaused: false, wrapsLoop: false, smoothing: nil,
            stiffness: nil, parent: nil, children: []), isRelative: false, previewValue: nil)
        facts["signedMirror"] = [-2, -8, -12, -18, -20].map {
            SceneTimelineEvaluator.framePosition(of: mirror, elapsedFrames: $0)
        } == [2, 8, 8, 2, 0]

        facts["pausedPeerUnaffected"] = value(single, 4.375) == .scalar(1)
            && runtime.rate(for: single) == 1
        try seek(single, .play, at: 5)
        try seek(single, .setRate(-1), at: 12)
        try seek(single, .play, at: 12)
        let reverseValue = reference.values(sceneTime: 1.5)[single]
        facts["singleReversesFromCompletedEnd"] = value(single, 12) == .scalar(0)
            && value(single, 12.5) == reverseValue
        try seek(single, .pause, at: 12.5)
        try seek(single, .setRate(2), at: 13)
        facts["settingRateDoesNotResumePause"] = value(single, 14) == reverseValue
        try seek(single, .setFrame(30), at: 14)
        try seek(single, .play, at: 15)
        facts["seekAndPlayKeepRate"] = value(single, 15) == .scalar(0.5)
            && value(single, 15.25) == reverseValue
        try seek(single, .stop, at: 16)
        facts["stopResetsPositionOnly"] = value(single, 17) == .scalar(1)
            && runtime.rate(for: single) == 2

        let before = runtime.values(sceneTime: 17)
        let preview = try runtime.preview([.init(target: .camera(.zoom), command: .setRate(2))],
                                          sceneTime: 17).get()
        facts["sharedPreviewDoesNotCommitRate"] = preview == before.filter { aliases.contains($0.key) }
            && Set(preview.keys) == aliases && aliases.allSatisfy { runtime.rate(for: $0) == 1 }
        try seek(.camera(.zoom), .setRate(-1), at: 17)
        facts["sharedRateCommitsToBoth"] = aliases.allSatisfy { runtime.rate(for: $0) == -1 }
        let observations = runtime.observationSnapshot()
        facts["invalidRateRollsBack"] = [Double.nan, .infinity, -.infinity].allSatisfy { rate in
            let batch: [SceneTimelinePlaybackMutation] = [
                .init(target: .camera(.origin), command: .setRate(0)),
                .init(target: loop, command: .setRate(rate)),
            ]
            guard case .failure(.invalidRate(loop)) = runtime.apply(batch, sceneTime: 17) else { return false }
            return runtime.preview(batch, sceneTime: 17) == .failure(.invalidRate(loop))
                && runtime.observationSnapshot() == observations
                && aliases.allSatisfy { runtime.rate(for: $0) == -1 }
                && runtime.rate(for: loop) == 1
        }
        runtime.retire(targets: [.camera(.origin)])
        facts["survivingMemberKeepsRate"] = runtime.rate(for: .camera(.origin)) == nil
            && runtime.rate(for: .camera(.zoom)) == -1
        return facts
    }

    static func unsupportedEventScope(_ program: SceneTimelineProgram) -> [String: Bool] {
        let bindings = program.bindings.filter { binding in
            guard !binding.animation.options.events.isEmpty else { return false }
            if case .camera = binding.target { return true }
            return binding.animation.options.mode != .single
        }
        let runtime = SceneTimelinePlaybackRuntime(program: .init(bindings: bindings, diagnostics: []))
        let sample = runtime.sample(sceneTime: 100)
        return ["compiledUnsupportedBindingsRetained": bindings.count == 4,
                "otherValuesRemainLive": sample.values.count == 4
                    && sample.values == runtime.values(sceneTime: 100),
                "noUnqualifiedEvents": sample.animationEvents.isEmpty]
    }

    static func events(_ program: SceneTimelineProgram) throws -> [String: Any] {
        let group = program.bindings.filter { $0.playbackOwner != nil }
        let owner = group.first!.playbackOwnerTarget
        let root = group.first { $0.target == owner }!
        let child = group.first { $0.target != owner }!.target
        let peer = program.bindings.first { $0.playbackOwner == nil }!.target
        let invalid = SceneDynamicTarget.layer(layerID: 999, field: .alpha)
        let mid = [SceneTimelineAnimationEventOccurrence(target: owner, name: "mid", frame: 10)]
        let end = [SceneTimelineAnimationEventOccurrence(target: owner, name: "end", frame: 20),
                   .init(target: owner, name: "same frame", frame: 20),
                   .init(target: owner, name: "end", frame: 20)]
        let runtime = SceneTimelinePlaybackRuntime(program: program)
        var facts = ["ownerRawOrder": root.animation.options.events.map(\.frame) == [20, 10, 20, 20, 0, -1, 21],
            "childRawTables": group.filter { $0.target != owner }.allSatisfy {
                $0.animation.options.events == [.init(frame: 3, name: "child raw")]
                    && $0.animation.options.eventDiagnostics.count == 1 },
            "pausedDoesNotPublish": runtime.sample(sceneTime: 4).animationEvents.isEmpty]
        try runtime.apply([.init(target: child, command: .play)], sceneTime: 4).get()
        let observations = runtime.observationSnapshot()
        let values = runtime.values(sceneTime: 5)
        _ = try runtime.preview([.init(target: child, command: .setFrame(18))], sceneTime: 5).get()
        facts["valuesAndPreviewPure"] = runtime.observationSnapshot() == observations
            && runtime.values(sceneTime: 5) == values
        let first = runtime.sample(sceneTime: 5)
        facts["sharedOwnerOnce"] = first.animationEvents == mid
        facts["valuesAndEventsSameSample"] = first.values == values
        facts["unacceptedCanRetry"] = runtime.sample(sceneTime: 5).animationEvents == mid
            && runtime.sample(sceneTime: 5.5).animationEvents == mid
        runtime.acceptPublishedEvents(from: first)
        facts["acceptedDoesNotReplay"] = runtime.sample(sceneTime: 5.75).animationEvents.isEmpty
        let endpoint = runtime.sample(sceneTime: 6)
        facts["duplicatesAndEndpointOrder"] = endpoint.animationEvents == end
        runtime.acceptPublishedEvents(from: endpoint)
        facts["endpointOnlyOnce"] = runtime.sample(sceneTime: 100).animationEvents.isEmpty
        try runtime.apply([.init(target: child, command: .play)], sceneTime: 100).get()
        let restarted = runtime.sample(sceneTime: 101)
        facts["completedPlayRestartsOrigin"] = restarted.animationEvents == mid
        runtime.acceptPublishedEvents(from: restarted)
        try runtime.apply([.init(target: child, command: .pause)], sceneTime: 101.25).get()
        facts["pausedHoldsCursor"] = runtime.sample(sceneTime: 105).animationEvents.isEmpty
        try runtime.apply([.init(target: child, command: .play)], sceneTime: 105).get()
        facts["resumedNaturalEndpoint"] = runtime.sample(sceneTime: 105.75).animationEvents == end

        let sped = SceneTimelinePlaybackRuntime(program: program)
        try sped.apply([.init(target: child, command: .play)], sceneTime: 0).get()
        try sped.apply([.init(target: owner, command: .setRate(2))], sceneTime: 1).get()
        let crossing = sped.sample(sceneTime: 1)
        facts["rateChangePreservesPendingCrossing"] = crossing.animationEvents == mid
        try sped.apply([.init(target: child, command: .setRate(-1)),
            .init(target: owner, command: .setRate(1))], sceneTime: 1).get()
        let resumedCrossing = sped.sample(sceneTime: 1)
        facts["sameFrameReverseRoundTripPreservesUnacceptedEvent"] = resumedCrossing.animationEvents == mid
        sped.acceptPublishedEvents(from: resumedCrossing)
        try sped.apply([.init(target: owner, command: .setRate(0))], sceneTime: 1).get()
        facts["zeroRateDoesNotRepeatEvents"] = sped.sample(sceneTime: 5).animationEvents.isEmpty
        try sped.apply([.init(target: child, command: .setRate(2))], sceneTime: 5).get()
        let spedEnd = sped.sample(sceneTime: 5.5)
        facts["rateEventsKeepEndpointOrder"] = spedEnd.animationEvents == end
        sped.acceptPublishedEvents(from: spedEnd)
        try sped.apply([.init(target: owner, command: .setRate(-1))], sceneTime: 6).get()
        facts["reverseHasNoEvents"] = sped.sample(sceneTime: 7.5).animationEvents.isEmpty
        try sped.apply([.init(target: owner, command: .setRate(1))], sceneTime: 7.5).get()
        facts["forwardEventsResumeFromReversePosition"] = sped.sample(sceneTime: 8).animationEvents == mid

        let sought = SceneTimelinePlaybackRuntime(program: program)
        try sought.apply([.init(target: child, command: .play)], sceneTime: 0).get()
        try sought.apply([.init(target: child, command: .setFrame(15))], sceneTime: 0.5).get()
        facts["seekDoesNotSynthesizeCrossing"] = sought.sample(sceneTime: 0.5).animationEvents.isEmpty
            && sought.sample(sceneTime: 1).animationEvents == end
        try sought.apply([.init(target: child, command: .stop), .init(target: child, command: .play)],
            sceneTime: 1).get()
        facts["stopPlayStartsNaturalRun"] = sought.sample(sceneTime: 2).animationEvents == mid
        try sought.apply([.init(target: child, command: .play)], sceneTime: 2.2).get()
        facts["activePlayAlignsWithoutRewind"] = sought.sample(sceneTime: 2.2).animationEvents.isEmpty
            && sought.sample(sceneTime: 3.1).animationEvents == end

        let rejected = SceneTimelinePlaybackRuntime(program: program)
        try rejected.apply([.init(target: child, command: .play)], sceneTime: 0).get()
        let beforeFailure = rejected.sample(sceneTime: 1)
        let failed = rejected.apply([.init(target: child, command: .setFrame(19)),
            .init(target: invalid, command: .stop)], sceneTime: 1)
        if case let .failure(failure) = failed {
            facts["failedBatchKeepsPublicationCursor"] = failure == .unknownTarget(invalid)
                && rejected.sample(sceneTime: 1).animationEvents
                == beforeFailure.animationEvents && beforeFailure.animationEvents == mid
        } else { facts["failedBatchKeepsPublicationCursor"] = false }

        let aliases = SceneTimelinePlaybackRuntime(program: program)
        let initial = aliases.observationSnapshot()
        try aliases.apply([.init(target: child, command: .play),
            .init(target: owner, command: .setFrame(10)),
            .init(target: child, command: .pause)], sceneTime: 4).get()
        let pending = aliases.observationSnapshot()
        let held = aliases.sample(sceneTime: 6)
        facts["aliasedCommandsRunInOrder"] = group.allSatisfy {
            held.values[$0.target] == first.values[$0.target]
        } && held.animationEvents.isEmpty
        facts["aliasObservationConsumed"] = pending != initial && aliases.observationSnapshot() == initial

        let key = SceneTimelineKeyframe(frame: 0, value: .greatestFiniteMagnitude,
            back: nil, front: nil, locksAngle: nil, locksLength: nil)
        let overflow = SceneTimelineBinding(definition: .init(target: child, valueType: .vector3,
            authoredValue: .vector3(.greatestFiniteMagnitude, 0, 0)), animation: .init(
                lanes: [[key], [key], [key]], options: root.animation.options,
                isRelative: true, previewValue: nil), composition: .additive, playbackOwner: owner)
        let unsafe = SceneTimelinePlaybackRuntime(program: .init(bindings: [root, overflow], diagnostics: []))
        try unsafe.apply([.init(target: child, command: .play)], sceneTime: 0).get()
        let waiting = unsafe.observationSnapshot()
        let refused = unsafe.sample(sceneTime: 1)
        facts["overflowKeepsWholeGroupUnpublished"] = refused.values.isEmpty
            && refused.animationEvents.isEmpty && waiting != initial && unsafe.observationSnapshot() == waiting

        let retired = SceneTimelinePlaybackRuntime(program: program)
        try retired.apply([.init(target: child, command: .play)], sceneTime: 0).get()
        retired.acceptPublishedEvents(from: retired.sample(sceneTime: 1))
        retired.retire(targets: [owner])
        let surviving = retired.sample(sceneTime: 2)
        facts["partialRetirementKeepsOwnerCursor"] = surviving.animationEvents == end
            && surviving.values[owner] == nil && surviving.values[child] != nil
        retired.retire(targets: Set(group.map(\.target)))
        let peerOnly = retired.sample(sceneTime: 20)
        facts["wholeOwnerRetirementKeepsPeer"] = peerOnly.animationEvents.isEmpty
            && Set(peerOnly.values.keys) == [peer]
        let decoded = try JSONDecoder().decode(SceneTimelineProgram.self, from: JSONEncoder().encode(program))
        facts["metadataRoundTrip"] = decoded == program
        return ["facts": facts,
                "first": first.animationEvents.map { [$0.frame, $0.name] as [Any] },
                "endpoint": endpoint.animationEvents.map { [$0.frame, $0.name] as [Any] }]
    }

    static func retirement(_ program: SceneTimelineProgram) throws -> [String: Bool] {
        let group = program.bindings.filter { $0.playbackOwner != nil }
        let removed = Set(group.map(\.target))
        guard let member = group.first, let child = group.first(where: { $0.target != member.playbackOwnerTarget }),
              let peer = program.bindings.first(where: { !removed.contains($0.target) }) else {
            throw NSError(domain: "retirement fixture membership", code: 1)
        }
        let playback = SceneTimelinePlaybackRuntime(program: program)
        let control = SceneTimelinePlaybackRuntime(program: program)
        let commands = [SceneTimelinePlaybackMutation(target: member.target, command: .setFrame(3.25)),
            .init(target: member.target, command: .play),
            .init(target: peer.target, command: .setFrame(1.5)),
            .init(target: peer.target, command: .pause)]
        for runtime in [playback, control] { try runtime.apply(commands, sceneTime: 4).get() }
        let before = playback.observationSnapshot()
        playback.retire(targets: [])
        var facts = ["emptyRetirementKeepsState": before == playback.observationSnapshot()]
        playback.retire(targets: removed)
        facts["pausedPeerAnchorKept"] = [4.0, 6.75, 13].allSatisfy { time in
            playback.values(sceneTime: time) == control.values(sceneTime: time).filter { !removed.contains($0.key) }
        }
        facts["retiredPreviewRejected"] = playback.preview([.init(target: member.target, command: .play)],
            sceneTime: 13) == .failure(.unknownTarget(member.target))
        if case let .failure(failure) = playback.apply([.init(target: member.target, command: .play)], sceneTime: 13) {
            facts["retiredCommandRejected"] = failure == .unknownTarget(member.target)
        } else { facts["retiredCommandRejected"] = false }
        for runtime in [playback, control] {
            try runtime.apply([.init(target: peer.target, command: .play)], sceneTime: 13).get()
        }
        facts["playingPeerAnchorKept"] = [13.0, 13.125, 14.5].allSatisfy { time in
            playback.values(sceneTime: time) == control.values(sceneTime: time).filter { !removed.contains($0.key) }
        }
        let partial = SceneTimelinePlaybackRuntime(program: program)
        let partialControl = SceneTimelinePlaybackRuntime(program: program)
        for runtime in [partial, partialControl] { try runtime.apply(commands, sceneTime: 4).get() }
        let root = member.playbackOwnerTarget
        partial.retire(targets: [root])
        facts["survivingMembersKeepOwnerClock"] = partial.values(sceneTime: 5.75)
            == partialControl.values(sceneTime: 5.75).filter { $0.key != root }
        for runtime in [partial, partialControl] {
            try runtime.apply([.init(target: child.target, command: .pause)], sceneTime: 5.75).get()
        }
        facts["survivingMemberControlsSharedState"] = partial.values(sceneTime: 11)
            == partialControl.values(sceneTime: 11).filter { $0.key != root }
        playback.retire(targets: Set(program.bindings.map(\.target)))
        facts["allTracksAndObservationsRetired"] = playback.values(sceneTime: 20).isEmpty
            && playback.observationSnapshot() == SceneTimelinePlaybackRuntime(program: .empty).observationSnapshot()
        return facts
    }

    private static func components(
        _ values: [SceneDynamicTarget: SceneDynamicValue], targets: [SceneDynamicTarget]
    ) throws -> [[Double]] {
        try targets.map { target in
            switch values[target] {
            case let .scalar(value)?: return [value]
            case let .vector3(x, y, z)?: return [x, y, z]
            default: throw NSError(domain: "missing combined typed value", code: 2)
            }
        }
    }

    static func mixed(
        _ program: SceneTimelineProgram, descriptor: SceneRenderDescriptor
    ) throws -> [String: Any] {
        let members = program.bindings.filter { $0.playbackOwner != nil }
        let healthy = SceneDynamicTarget.layer(layerID: 202, field: .alpha)
        var facts = ["independentSurvives": SceneTimelineRuntime.values(
            program: program, sceneTime: 2)[healthy] == .scalar(1)]
        guard members.count == 3, let owner = members.first?.playbackOwner,
              case let .layer(layerID, _) = owner else {
            facts["wholeGroupRefused"] = program.bindings.allSatisfy { $0.target == healthy }
                && !program.diagnostics.isEmpty
            return ["groupCount": members.count, "facts": facts]
        }
        let targets: [SceneDynamicTarget] = [.layer(layerID: layerID, field: .origin),
            .layer(layerID: layerID, field: .scale), .layer(layerID: layerID, field: .alpha)]
        let root = members.first { $0.target == owner }!
        let options = root.animation.options
        facts["preparedMembership"] = Set(members.map(\.target)) == Set(targets)
            && members.allSatisfy { $0.playbackOwner == owner }
        facts["compositionAndAuthoredBase"] = members.allSatisfy {
            $0.target == targets[2]
                ? $0.composition == .absolute && $0.definition.authoredValue == .scalar(0.375)
                : $0.composition == .additive && $0.definition.valueType == .vector3
        }
        facts["rootSettingsOnly"] = options.fps == 10 && options.length == 40
            && options.startsPaused && members.allSatisfy {
                let member = $0.animation.options
                return member.fps == options.fps && member.length == options.length
                    && member.mode == options.mode && member.startsPaused == options.startsPaused
                    && member.wrapsLoop == options.wrapsLoop && member.parent == nil && member.children.isEmpty
                    && member.smoothing == nil && member.stiffness == nil
                    && member.name == ($0.target == owner ? "mixed cohort" : nil)
            }
        let playback = SceneTimelinePlaybackRuntime(program: program)
        let definitions = SceneTimelineRuntime.mergedDefinitions(
            propertyDefinitions: [], timelineProgram: program)
        var frame: UInt64 = 0
        var typed = true
        func sample(_ time: Double) throws -> [[Double]] {
            let resolved = SceneDynamicSnapshotResolver().resolve(
                frameIndex: frame, generation: 1, definitions: definitions,
                userValues: [targets[2]: .scalar(0.9)], timelineValues: playback.values(sceneTime: time))
            frame += 1
            typed = typed && resolved.diagnostics.isEmpty && targets.allSatisfy {
                resolved.snapshot[$0]?.source == .timeline
                    && resolved.snapshot[$0]?.value.valueType == ($0 == targets[2] ? .scalar : .vector3)
            }
            return try components(Dictionary(uniqueKeysWithValues: targets.compactMap { target in
                resolved.snapshot[target].map { (target, $0.value) }
            }), targets: targets)
        }
        let child = targets.first { $0 != owner }!
        var samples = [try sample(4)]
        try playback.apply([.init(target: child, command: .play)], sceneTime: 4).get()
        samples.append(try sample(5))
        samples.append(try sample(6))
        try playback.apply([.init(target: targets[2], command: .pause)], sceneTime: 6).get()
        samples.append(try sample(9))
        let observed = playback.observationSnapshot()
        let preview = try playback.preview([.init(target: child, command: .stop)], sceneTime: 9).get()
        let repeated = try playback.preview([.init(target: child, command: .stop)], sceneTime: 9).get()
        let projected = try components(preview, targets: targets)
        facts["previewFanout"] = Set(preview.keys) == Set(targets) && preview == repeated
            && projected == samples[0]
            && observed == playback.observationSnapshot()
        let invalid = SceneDynamicTarget.layer(layerID: -500, field: .alpha)
        let commands = [SceneTimelinePlaybackMutation(target: child, command: .stop),
                        .init(target: invalid, command: .play)]
        let before = playback.values(sceneTime: 9)
        let invalidPreview = playback.preview(commands, sceneTime: 9)
        let invalidApply = playback.apply(commands, sceneTime: 9)
        let applyRejected: Bool
        if case let .failure(failure) = invalidApply { applyRejected = failure == .unknownTarget(invalid) }
        else { applyRejected = false }
        facts["atomicBadCommands"] = invalidPreview == .failure(.unknownTarget(invalid)) && applyRejected
            && playback.values(sceneTime: 9) == before
        try playback.apply([.init(target: child, command: .stop)], sceneTime: 10).get()
        samples.append(try sample(10))
        facts["typedTimelinePriority"] = typed
        let ordered = SceneTimelinePlaybackRuntime(program: program)
        let reversed = SceneTimelinePlaybackRuntime(program: program)
        let order = [SceneTimelinePlaybackMutation(target: child, command: .stop),
                     .init(target: owner, command: .play)]
        try ordered.apply(order, sceneTime: 0).get()
        try reversed.apply(Array(order.reversed()), sceneTime: 0).get()
        let forwardValues = try components(ordered.values(sceneTime: 2), targets: targets)
        let backwardValues = try components(reversed.values(sceneTime: 2), targets: targets)
        facts["commandOrder"] = forwardValues == samples[2] && backwardValues == samples[0]
        let curve = try (0...5).map { try components(ordered.values(sceneTime: Double($0)), targets: targets) }
        let index = descriptor.layers.firstIndex { $0.id == layerID }!
        for scalar in [false, true] {
            var unsafe = descriptor
            if scalar { unsafe.layers[index].alpha = .infinity }
            else { unsafe.layers[index].scaleXYZ = [.infinity, 1, 1] }
            let rejected = SceneTimelineTargetCompiler.compile(descriptor: unsafe)
            facts[scalar ? "nonfiniteScalarBase" : "nonfiniteVectorBase"] = rejected.bindings.allSatisfy {
                !targets.contains($0.target)
            } && rejected.bindings.contains { $0.target == healthy }
        }
        var duplicate = descriptor
        duplicate.layers.append(descriptor.layers[index])
        let rejected = SceneTimelineTargetCompiler.compile(descriptor: duplicate)
        facts["duplicateTypedTargets"] = rejected.bindings.allSatisfy { !targets.contains($0.target) }
            && rejected.bindings.contains { $0.target == healthy }
        for (key, value) in try retirement(program) { facts["retirement-" + key] = value }
        return ["groupCount": members.count, "samples": samples, "curve": curve, "facts": facts]
    }

    static func camera(_ program: SceneTimelineProgram) throws
        -> (facts: [String: Bool], seekSnapshot: [[Double]]) {
        let origin = SceneDynamicTarget.camera(.origin)
        let zoom = SceneDynamicTarget.camera(.zoom)
        let targets = Set([origin, zoom])
        guard let originBinding = program.bindings.first(where: { $0.target == origin }),
              let zoomBinding = program.bindings.first(where: { $0.target == zoom }),
              originBinding.definition.valueType == .vector3,
              zoomBinding.definition.valueType == .scalar,
              originBinding.playbackOwnerTarget == zoomBinding.playbackOwnerTarget,
              targets.contains(originBinding.playbackOwnerTarget) else {
            throw NSError(domain: "camera Timeline fixture did not prepare its Combined pair", code: 1,
                userInfo: [NSLocalizedDescriptionKey: program.diagnostics.joined(separator: "; ")])
        }
        func cameraValues(_ values: [SceneDynamicTarget: SceneDynamicValue])
            -> [SceneDynamicTarget: SceneDynamicValue] {
            values.filter { targets.contains($0.key) }
        }
        let initial = cameraValues(SceneTimelineRuntime.values(program: program, sceneTime: 0))
        let advanced = cameraValues(SceneTimelineRuntime.values(program: program, sceneTime: 1))
        let playback = SceneTimelinePlaybackRuntime(program: program)
        try playback.apply([.init(target: zoom, command: .stop)], sceneTime: 5).get()
        let stopped = cameraValues(playback.values(sceneTime: 5))
        try playback.apply([.init(target: zoom, command: .play)], sceneTime: 5).get()
        let played = cameraValues(playback.values(sceneTime: 6))
        try playback.apply([.init(target: origin, command: .pause)], sceneTime: 6).get()
        let held = cameraValues(playback.values(sceneTime: 9))
        let beforePreview = playback.observationSnapshot()
        let preview = try playback.preview([.init(target: zoom, command: .stop)], sceneTime: 9).get()
        let previewDidNotConsume = beforePreview == playback.observationSnapshot()
        playback.retire(targets: targets)
        let remaining = playback.values(sceneTime: 9)
        let reference = SceneTimelinePlaybackRuntime(program: program).values(sceneTime: 9)
            .filter { !targets.contains($0.key) }
        var facts = ["stoppedPair": initial.count == 2 && stopped == initial,
                "playedPair": advanced != initial && played == advanced,
                "pausedPair": held == advanced,
                "previewPair": Set(preview.keys) == targets && preview == initial,
                "previewNoConsumption": previewDidNotConsume,
                "retiredPairKeepsOtherLanes": remaining == reference,
                "retiredZoomRejected": playback.preview([.init(target: zoom, command: .play)],
                    sceneTime: 9) == .failure(.unknownTarget(zoom))]
        let originClock = originBinding.animation.options
        let zoomClock = zoomBinding.animation.options
        let ownerFPS: Bool = originClock.fps == 30 && zoomClock.fps == 30
        let ownerLength: Bool = originClock.length == 180 && zoomClock.length == 180
        let singleMode: Bool = originClock.mode == SceneTimelineMode.single
            && zoomClock.mode == SceneTimelineMode.single
        facts["preparedOwnerClock"] = ownerFPS && ownerLength && singleMode
        // A separate paused runtime locates authored frame 150 without duplicating curve interpolation.
        let sought = SceneTimelinePlaybackRuntime(program: program)
        try sought.apply([.init(target: zoom, command: .stop)], sceneTime: 10).get()
        try sought.apply([.init(target: origin, command: .setFrame(150))], sceneTime: 12).get()
        let soughtValues = cameraValues(sought.values(sceneTime: 17))
        let seekSnapshot = try components(soughtValues, targets: [origin, zoom])
        facts["soughtOwnerFrameHolds"] = cameraValues(sought.values(sceneTime: 19)) == soughtValues
        let owner = originBinding.playbackOwnerTarget
        let survivor = owner == origin ? zoom : origin
        sought.retire(targets: [owner])
        facts["retiredOwnerKeepsPausedMember"] = cameraValues(sought.values(sceneTime: 19))
            == soughtValues.filter { $0.key != owner }
        facts["retiredOwnerRejected"] = sought.preview([.init(target: owner, command: .play)],
            sceneTime: 19) == .failure(.unknownTarget(owner))
        try sought.apply([.init(target: survivor, command: .play)], sceneTime: 19).get()
        facts["survivingMemberUsesOwnerClock"] = cameraValues(sought.values(sceneTime: 20))
            == cameraValues(SceneTimelineRuntime.values(program: program, sceneTime: 6)).filter { $0.key != owner }
        return (facts, seekSnapshot)
    }

    static func run(_ program: SceneTimelineProgram) throws -> [String: Any] {
        let members = program.bindings.filter { $0.playbackOwner != nil }
        guard members.count == 3, let root = members.first?.playbackOwner else {
            throw NSError(domain: "combined preparation", code: 1)
        }
        let targets = members.map(\.target)
        let child = targets.first { $0 != root }!
        let other = targets.last!
        let invalid = SceneDynamicTarget.layer(layerID: 999, field: .alpha)
        let playback = SceneTimelinePlaybackRuntime(program: program)
        func vectors(_ values: [SceneDynamicTarget: SceneDynamicValue]) throws -> [[Double]] {
            try targets.map { target in
                guard case let .vector3(x, y, z)? = values[target] else {
                    throw NSError(domain: "missing combined value", code: 2)
                }
                return [x, y, z]
            }
        }
        func sample(_ time: Double) throws -> [[Double]] {
            let resolution = SceneDynamicSnapshotResolver().resolve(
                frameIndex: UInt64(time * 100), generation: 1,
                definitions: program.bindings.map(\.definition),
                timelineValues: playback.values(sceneTime: time))
            guard resolution.diagnostics.isEmpty,
                  targets.allSatisfy({ resolution.snapshot[$0]?.source == .timeline }) else {
                throw NSError(domain: "combined typed publication", code: 3)
            }
            return try vectors(Dictionary(uniqueKeysWithValues: targets.map {
                ($0, resolution.snapshot[$0]!.value)
            }))
        }
        var samples = [try sample(4)]
        try playback.apply([.init(target: child, command: .play)], sceneTime: 4).get()
        let pending = playback.observationSnapshot()
        samples.append(try sample(5))
        _ = playback.sample(sceneTime: 5)
        let consumed = playback.observationSnapshot()
        playback.restoreObservationState(pending)
        let restored = playback.observationSnapshot()
        try playback.apply([.init(target: other, command: .pause)], sceneTime: 5).get()
        samples.append(try sample(8))
        try playback.apply([.init(target: root, command: .play)], sceneTime: 8).get()
        samples.append(try sample(10))
        let before = playback.values(sceneTime: 11)
        let beforeObservations = playback.observationSnapshot()
        let restart = [SceneTimelinePlaybackMutation(target: child, command: .play)]
        let projected = try playback.preview(restart, sceneTime: 11).get()
        let repeated = try playback.preview(restart, sceneTime: 11).get()
        let afterPreviewObservations = playback.observationSnapshot()
        let failedPreview = playback.preview(restart + [.init(target: invalid, command: .stop)], sceneTime: 11)
        let failedApply = playback.apply(restart + [.init(target: invalid, command: .pause)], sceneTime: 11)
        let failedApplyRejected: Bool
        if case let .failure(failure) = failedApply {
            failedApplyRejected = failure == .unknownTarget(invalid)
        } else { failedApplyRejected = false }
        let unchangedAfterFailure = before == playback.values(sceneTime: 11)
        try playback.apply(restart, sceneTime: 11).get()
        samples.append(try sample(11))
        try playback.apply([.init(target: other, command: .play)], sceneTime: 11.5).get()
        samples.append(try sample(12))
        try playback.apply([.init(target: other, command: .stop)], sceneTime: 12).get()
        samples.append(try sample(20))
        let ordered = SceneTimelinePlaybackRuntime(program: program)
        let reversed = SceneTimelinePlaybackRuntime(program: program)
        let commands = [SceneTimelinePlaybackMutation(target: root, command: .stop),
                        .init(target: child, command: .play)]
        try ordered.apply(commands, sceneTime: 0).get()
        try reversed.apply(Array(commands.reversed()), sceneTime: 0).get()
        let decoded = try JSONDecoder().decode(SceneTimelineProgram.self,
            from: JSONEncoder().encode(program))
        let legacy = SceneTimelineProgram(bindings: [program.bindings.last!], diagnostics: [])
        let legacyData = try JSONEncoder().encode(legacy)
        let oldWire = try JSONSerialization.jsonObject(with: legacyData) as! [String: Any]
        let oldBinding = (oldWire["bindings"] as! [[String: Any]])[0]
        let legacyDecoded = try JSONDecoder().decode(SceneTimelineProgram.self, from: legacyData)
        let legacyValues = SceneTimelinePlaybackRuntime(program: legacyDecoded).values(sceneTime: 2)
        return [
            "retirement": try retirement(program),
            "events": try events(program),
            "samples": samples,
            "preview": try vectors(projected),
            "ordered": try vectors(ordered.values(sceneTime: 1)),
            "reversed": try vectors(reversed.values(sceneTime: 1)),
            "facts": [
                "roundTrip": decoded == program,
                "legacyAbsentOwner": oldBinding["playbackOwner"] == nil
                    && legacyDecoded.bindings[0].playbackOwner == nil
                    && legacyValues[.layer(layerID: 202, field: .alpha)] == .scalar(1),
                "observationAPIChanged": pending != consumed,
                "observationAPIRestored": pending == restored,
                "previewWholeGroup": Set(projected.keys) == Set(targets),
                "previewRepeated": projected == repeated,
                "previewNoObservationConsumption": beforeObservations == afterPreviewObservations,
                "failedPreview": failedPreview == .failure(.unknownTarget(invalid)),
                "failedApply": failedApplyRejected,
                "failedBatchNoStateCommit": unchangedAfterFailure,
                "independentSurvives": playback.values(sceneTime: 20)[.layer(layerID: 202, field: .alpha)] == .scalar(1),
            ],
        ]
    }
}

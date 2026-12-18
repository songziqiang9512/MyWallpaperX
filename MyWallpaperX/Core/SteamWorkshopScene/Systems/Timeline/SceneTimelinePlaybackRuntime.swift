import Foundation

nonisolated enum SceneTimelinePlaybackCommand: Equatable, Sendable {
    case play
    case pause
    case stop
    case setFrame(Double)
    case setRate(Double)
}

nonisolated struct SceneTimelinePlaybackMutation: Equatable, Sendable {
    let target: SceneDynamicTarget
    let command: SceneTimelinePlaybackCommand
    let callbackEpoch: UInt64
    let ordinal: UInt32

    init(target: SceneDynamicTarget, command: SceneTimelinePlaybackCommand,
         callbackEpoch: UInt64 = 0, ordinal: UInt32 = 0) {
        self.target = target
        self.command = command
        self.callbackEpoch = callbackEpoch
        self.ordinal = ordinal
    }
}

nonisolated enum SceneTimelinePlaybackFailure: Error, Equatable, Sendable {
    case invalidSceneTime
    case unknownTarget(SceneDynamicTarget)
    case invalidFrame(SceneDynamicTarget)
    case invalidRate(SceneDynamicTarget)
}

/// 唯一的 Timeline 播放状态。每个已编译 playback owner 只保一份本地播放位置，并消费
/// 现有 SceneClock 的绝对时间；不创建第二套 clock、property registry 或 animation IR。
nonisolated final class SceneTimelinePlaybackRuntime: @unchecked Sendable {
    nonisolated private enum Playback: Equatable {
        case playing(anchorSceneTime: Double, anchorElapsedFrames: Double)
        case paused(elapsedFrames: Double)
    }
    nonisolated private struct State: Equatable {
        var playback: Playback
        var publishedFrame: Double = 0
        var rate: Double = 1
    }
    nonisolated private struct Candidate {
        /// The common one-owner command batch never allocates a table.
        var first: (index: Int, state: State)?
        var additional: [Int: State] = [:]
        var additionalOrder: [Int] = []

        subscript(index: Int) -> State? {
            first?.index == index ? first?.state : additional[index]
        }

        mutating func update(_ state: State, at index: Int) {
            if first == nil || first?.index == index {
                first = (index, state)
            } else if additional.updateValue(state, forKey: index) == nil {
                additionalOrder.append(index)
            }
        }

        func forEach(_ body: (Int, State) -> Void) {
            if let first { body(first.index, first.state) }
            for index in additionalOrder { body(index, additional[index]!) }
        }
    }
    nonisolated fileprivate struct PublicationPosition {
        let stateIndex: Int
        let end: Double
    }
    nonisolated struct Sample {
        let values: [SceneDynamicTarget: SceneDynamicValue]
        let animationEvents: [SceneTimelineAnimationEventOccurrence]
        fileprivate let publicationPositions: [PublicationPosition]
    }

    /// Keep binding/handle ordinals independent of shared playback state.
    private var orderedBindings: [SceneTimelineBinding]
    /// Prepared once: commands resolve any member to one state, while normal
    /// projection follows integer member indices without finding groups again.
    private var stateIndices: [SceneDynamicTarget: Int]
    /// State -> equivalent sample groups -> original binding indices.
    private var stateMembers: [[[Int]]]
    private var ownerAnimations: [SceneTimelineAnimation]
    private var orderedStates: [State]
    private var pendingNextFrameObservations: Set<SceneDynamicTarget> = []

    /// Observation rollback is explicit and separate from accepted playback
    /// state. A caller may snapshot/restore these diagnostics; the current host
    /// does not wire that optional protocol to surface submission.
    nonisolated struct ObservationState: Equatable, Sendable {
        fileprivate let pendingNextFrameObservations: Set<SceneDynamicTarget>

        fileprivate init(pendingNextFrameObservations: Set<SceneDynamicTarget>) {
            self.pendingNextFrameObservations = pendingNextFrameObservations
        }
    }

    init(program: SceneTimelineProgram) {
        let bindings = Dictionary(
            uniqueKeysWithValues: program.bindings.map { ($0.target, $0) }
        )
        orderedBindings = program.bindings
        var indices: [SceneDynamicTarget: Int] = [:]
        var ownerIndices: [SceneDynamicTarget: Int] = [:]
        var members: [[[Int]]] = []
        var animations: [SceneTimelineAnimation] = []
        var states: [State] = []
        for (bindingIndex, binding) in program.bindings.enumerated() {
            let ownerTarget = binding.playbackOwnerTarget
            // Resolve the compiler's prepared owner without inventing a fallback.
            guard let owner = bindings[ownerTarget] else { continue }
            let stateIndex: Int
            if let existing = ownerIndices[ownerTarget] {
                stateIndex = existing
            } else {
                stateIndex = states.count
                ownerIndices[ownerTarget] = stateIndex
                members.append([])
                var options = owner.animation.options
                switch ownerTarget {
                case .camera, .scene: options.events = []
                default:
                    options.events = options.mode == .single ? options.events.enumerated()
                        .filter { $0.element.frame > 0 && $0.element.frame <= options.length }
                        .sorted { $0.element.frame == $1.element.frame
                            ? $0.offset < $1.offset : $0.element.frame < $1.element.frame }
                        .map(\.element) : []
                }
                animations.append(.init(lanes: owner.animation.lanes, options: options,
                    isRelative: owner.animation.isRelative, previewValue: owner.animation.previewValue))
                states.append(.init(playback: owner.animation.options.startsPaused
                    ? .paused(elapsedFrames: 0)
                    : .playing(anchorSceneTime: 0, anchorElapsedFrames: 0)))
            }
            indices[binding.target] = stateIndex
            if let group = members[stateIndex].firstIndex(where: {
                Self.samplesMatch(binding, program.bindings[$0[0]])
            }) {
                members[stateIndex][group].append(bindingIndex)
            } else {
                members[stateIndex].append([bindingIndex])
            }
        }
        stateIndices = indices
        stateMembers = members
        ownerAnimations = animations
        orderedStates = states
    }

    func retire(targets: Set<SceneDynamicTarget>) {
        guard !targets.isDisjoint(with: stateIndices.keys) else { return }
        var bindings: [SceneTimelineBinding] = []
        var indices: [SceneDynamicTarget: Int] = [:]
        var members: [[[Int]]] = []
        var animations: [SceneTimelineAnimation] = []
        var states: [State] = []
        var remappedStates: [Int: Int] = [:]
        var remappedBindings: [Int: Int] = [:]
        for (bindingIndex, binding) in orderedBindings.enumerated()
            where !targets.contains(binding.target) {
            guard let oldIndex = stateIndices[binding.target] else { continue }
            let index: Int
            if let existing = remappedStates[oldIndex] {
                index = existing
            } else {
                index = states.count
                remappedStates[oldIndex] = index
                members.append([])
                // A surviving member keeps the original owner's clock even if its binding retired.
                animations.append(ownerAnimations[oldIndex])
                states.append(orderedStates[oldIndex])
            }
            indices[binding.target] = index
            remappedBindings[bindingIndex] = bindings.count
            bindings.append(binding)
        }
        for (oldIndex, index) in remappedStates {
            members[index] = stateMembers[oldIndex].compactMap { group in
                let surviving = group.compactMap { remappedBindings[$0] }
                return surviving.isEmpty ? nil : surviving
            }
        }
        orderedBindings = bindings
        stateIndices = indices
        stateMembers = members
        ownerAnimations = animations
        orderedStates = states
        pendingNextFrameObservations.formIntersection(indices.keys)
    }

    nonisolated func observationSnapshot() -> ObservationState {
        ObservationState(
            pendingNextFrameObservations: pendingNextFrameObservations
        )
    }

    nonisolated func restoreObservationState(_ state: ObservationState) {
        pendingNextFrameObservations = state.pendingNextFrameObservations
    }

    func rate(for target: SceneDynamicTarget) -> Double? {
        stateIndices[target].map { orderedStates[$0].rate }
    }

    func values(sceneTime: Double) -> [SceneDynamicTarget: SceneDynamicValue] {
        guard sceneTime.isFinite, sceneTime >= 0, !orderedStates.isEmpty else { return [:] }
        var values: [SceneDynamicTarget: SceneDynamicValue] = [:]
        values.reserveCapacity(orderedBindings.count)
        for index in orderedStates.indices {
            project(stateIndex: index, elapsed: elapsedFrames(state: orderedStates[index],
                animation: ownerAnimations[index], sceneTime: sceneTime), into: &values, observe: false)
        }
        return values
    }

    func sample(sceneTime: Double) -> Sample {
        guard sceneTime.isFinite, sceneTime >= 0, !orderedStates.isEmpty else {
            return .init(values: [:], animationEvents: [], publicationPositions: [])
        }
        var values: [SceneDynamicTarget: SceneDynamicValue] = [:]
        values.reserveCapacity(orderedBindings.count)
        var events: [SceneTimelineAnimationEventOccurrence] = []
        var positions: [PublicationPosition] = []
        for index in orderedStates.indices {
            let state = orderedStates[index], animation = ownerAnimations[index]
            let elapsed = elapsedFrames(state: state, animation: animation, sceneTime: sceneTime)
            guard project(stateIndex: index, elapsed: elapsed, into: &values, observe: true),
                  !animation.options.events.isEmpty, case .playing = state.playback,
                  state.rate >= 0 else { continue }
            let end = min(max(0, elapsed), animation.options.length)
            guard end > state.publishedFrame else { continue }
            // Events are in stable frame order. Always advance the proposed cursor,
            // even when the published interval contains no occurrence.
            let table = animation.options.events
            if let first = Self.firstEvent(in: table, after: state.publishedFrame),
               table[first].frame <= end {
                let target = orderedBindings[stateMembers[index][0][0]].playbackOwnerTarget
                if events.isEmpty, table[table.count - 1].frame <= end {
                    events.reserveCapacity(table.count - first)
                }
                for i in first..<table.count {
                    let event = table[i]
                    guard event.frame <= end else { break }
                    events.append(.init(target: target, name: event.name, frame: event.frame))
                }
            }
            positions.append(.init(stateIndex: index, end: end))
        }
        return .init(values: values, animationEvents: events, publicationPositions: positions)
    }

    private static func firstEvent(
        in events: [SceneTimelineAnimationEvent], after frame: Double
    ) -> Int? {
        guard let last = events.last, last.frame > frame else { return nil }
        if let first = events.first, first.frame > frame { return 0 }
        if events.count < 32 { return events.firstIndex { $0.frame > frame } }
        // The prepared table has a nonmatching first and matching last event.
        var lower = 1, upper = events.count - 1
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if events[middle].frame > frame { upper = middle }
            else { lower = middle + 1 }
        }
        return lower
    }

    /// The host publishes and accepts synchronously before any callback can change playback.
    func acceptPublishedEvents(from sample: Sample) {
        for position in sample.publicationPositions {
            orderedStates[position.stateIndex].publishedFrame = position.end
        }
    }

    /// 一帧产生的命令先在副本上完整校验，全部合法才提交，避免同帧局部 mutation。
    func validate(
        _ mutations: [SceneTimelinePlaybackMutation],
        sceneTime: Double
    ) -> Result<Void, SceneTimelinePlaybackFailure> {
        switch candidateStates(for: mutations, sceneTime: sceneTime) {
        case .success: .success(())
        case let .failure(failure): .failure(failure)
        }
    }

    /// Projects this frame's admitted commands without consuming playback or
    /// observation state. All members of a changed owner are evaluated; the ordinary
    /// frame's complete Timeline projection remains the caller's base.
    func preview(
        _ mutations: [SceneTimelinePlaybackMutation],
        sceneTime: Double
    ) -> Result<[SceneDynamicTarget: SceneDynamicValue], SceneTimelinePlaybackFailure> {
        guard !mutations.isEmpty else { return .success([:]) }
        return candidateStates(for: mutations, sceneTime: sceneTime).map { candidate in
            var values: [SceneDynamicTarget: SceneDynamicValue] = [:]
            candidate.forEach { index, state in
                project(stateIndex: index, elapsed: elapsedFrames(state: state,
                    animation: ownerAnimations[index], sceneTime: sceneTime), into: &values, observe: false)
            }
            return values
        }
    }

    func apply(
        _ mutations: [SceneTimelinePlaybackMutation],
        sceneTime: Double
    ) -> Result<Void, SceneTimelinePlaybackFailure> {
        switch candidateStates(for: mutations, sceneTime: sceneTime) {
        case let .success(candidate):
            // Command order has already settled the final state for each touched owner.
            candidate.forEach { index, state in
                orderedStates[index] = state
                for member in stateMembers[index].joined() {
                    pendingNextFrameObservations.insert(orderedBindings[member].target)
                }
            }
            return .success(())
        case let .failure(failure):
            return .failure(failure)
        }
    }

    private func candidateStates(
        for mutations: [SceneTimelinePlaybackMutation],
        sceneTime: Double
    ) -> Result<Candidate, SceneTimelinePlaybackFailure> {
        guard sceneTime.isFinite, sceneTime >= 0 else {
            return .failure(.invalidSceneTime)
        }
        var candidate = Candidate()
        for mutation in mutations {
            guard let stateIndex = stateIndices[mutation.target] else {
                return .failure(.unknownTarget(mutation.target))
            }
            let animation = ownerAnimations[stateIndex]
            let state = candidate[stateIndex] ?? orderedStates[stateIndex]
            let elapsed = elapsedFrames(
                state: state,
                animation: animation,
                sceneTime: sceneTime
            )
            let isSingle = animation.options.mode == .single
            let next: Playback
            var position = isSingle ? min(max(0, elapsed), animation.options.length) : elapsed
            var rate = state.rate
            var resetsEventCursor = true
            switch mutation.command {
            case .play:
                // Explicit forward play restarts at the end of a Single.
                // Reverse play can move directly from that endpoint.
                if isSingle, rate > 0, position == animation.options.length { position = 0 }
                next = .playing(
                    anchorSceneTime: sceneTime,
                    anchorElapsedFrames: position
                )
            case .pause:
                next = .paused(elapsedFrames: position)
            case .stop:
                position = 0
                next = .paused(elapsedFrames: 0)
            case let .setFrame(frame):
                guard frame.isFinite else { return .failure(.invalidFrame(mutation.target)) }
                position = max(0, frame)
                if isSingle {
                    position = min(position, animation.options.length)
                }
                switch state.playback {
                case .playing:
                    next = .playing(
                        anchorSceneTime: sceneTime, anchorElapsedFrames: position)
                case .paused:
                    next = .paused(elapsedFrames: position)
                }
            case let .setRate(value):
                guard value.isFinite else { return .failure(.invalidRate(mutation.target)) }
                rate = value
                // Only reopen positions already published before reverse playback.
                resetsEventCursor = state.rate < 0 && value >= 0 && position < state.publishedFrame
                switch state.playback {
                case .playing:
                    next = .playing(
                        anchorSceneTime: sceneTime, anchorElapsedFrames: position)
                case .paused:
                    next = state.playback
                }
            }
            candidate.update(.init(playback: next,
                publishedFrame: resetsEventCursor ? position : state.publishedFrame,
                rate: rate), at: stateIndex)
        }
        return .success(candidate)
    }

    @discardableResult
    private func project(
        stateIndex: Int,
        elapsed: Double,
        into values: inout [SceneDynamicTarget: SceneDynamicValue],
        observe: Bool
    ) -> Bool {
        let groups = stateMembers[stateIndex]
        for group in groups {
            let binding = orderedBindings[group[0]]
            guard let value = SceneTimelineRuntime.value(of: binding, elapsedFrames: elapsed) else {
                // A bad lane may not leave a partially published group behind.
                for member in groups.joined() {
                    values.removeValue(forKey: orderedBindings[member].target)
                }
                return false
            }
            for index in group {
                values[orderedBindings[index].target] = value
            }
        }
        guard observe, !pendingNextFrameObservations.isEmpty else { return true }
        for group in groups {
            for index in group {
                let target = orderedBindings[index].target
                guard pendingNextFrameObservations.remove(target) != nil else { continue }
#if DEBUG
                guard let value = values[target] else { continue }
                NSLog(
                    "MWX SceneScript VM: animationTarget=%@ state=next-frame elapsedFrames=%.9g value=%@ route=generic-only",
                    String(describing: target), elapsed, String(describing: value)
                )
#endif
            }
        }
        return true
    }

    private static func samplesMatch(
        _ lhs: SceneTimelineBinding,
        _ rhs: SceneTimelineBinding
    ) -> Bool {
        var lhsOptions = lhs.animation.options
        var rhsOptions = rhs.animation.options
        lhsOptions.name = nil
        rhsOptions.name = nil
        lhsOptions.events = []
        rhsOptions.events = []
        lhsOptions.eventDiagnostics = []
        rhsOptions.eventDiagnostics = []
        return lhsOptions == rhsOptions
            && lanesMatch(lhs.animation.lanes, rhs.animation.lanes)
            && lhs.animation.isRelative == rhs.animation.isRelative
            && lhs.animation.previewValue == rhs.animation.previewValue
            && lhs.composition == rhs.composition
            && lhs.definition.valueType == rhs.definition.valueType
            && authoredValuesMatch(lhs.definition.authoredValue, rhs.definition.authoredValue)
            && lhs.definition.userPropertyNumericRange == rhs.definition.userPropertyNumericRange
    }

    /// Signed zero must survive shared sampling into the actual uniform bytes.
    private static func lanesMatch(
        _ lhs: [[SceneTimelineKeyframe]],
        _ rhs: [[SceneTimelineKeyframe]]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (lhsLane, rhsLane) in zip(lhs, rhs) {
            guard lhsLane.count == rhsLane.count else { return false }
            for (lhsKey, rhsKey) in zip(lhsLane, rhsLane) {
                guard lhsKey == rhsKey else { return false }
                guard lhsKey.frame.bitPattern == rhsKey.frame.bitPattern,
                      lhsKey.value.bitPattern == rhsKey.value.bitPattern else { return false }
                guard lhsKey.back?.x.bitPattern == rhsKey.back?.x.bitPattern,
                      lhsKey.back?.y.bitPattern == rhsKey.back?.y.bitPattern else { return false }
                guard lhsKey.front?.x.bitPattern == rhsKey.front?.x.bitPattern,
                      lhsKey.front?.y.bitPattern == rhsKey.front?.y.bitPattern else { return false }
            }
        }
        return true
    }

    private static func authoredValuesMatch(
        _ lhs: SceneDynamicValue,
        _ rhs: SceneDynamicValue
    ) -> Bool {
        switch (lhs, rhs) {
        case let (.scalar(x), .scalar(y)):
            x.bitPattern == y.bitPattern
        case let (.vector2(x0, x1), .vector2(y0, y1)):
            x0.bitPattern == y0.bitPattern && x1.bitPattern == y1.bitPattern
        case let (.vector3(x0, x1, x2), .vector3(y0, y1, y2)):
            x0.bitPattern == y0.bitPattern && x1.bitPattern == y1.bitPattern
                && x2.bitPattern == y2.bitPattern
        case let (.vector4(x0, x1, x2, x3), .vector4(y0, y1, y2, y3)):
            x0.bitPattern == y0.bitPattern && x1.bitPattern == y1.bitPattern
                && x2.bitPattern == y2.bitPattern && x3.bitPattern == y3.bitPattern
        default:
            lhs == rhs
        }
    }

    private func elapsedFrames(
        state: State,
        animation: SceneTimelineAnimation,
        sceneTime: Double
    ) -> Double {
        switch state.playback {
        case let .playing(anchorSceneTime, anchorElapsedFrames):
            return anchorElapsedFrames
                + max(0, sceneTime - anchorSceneTime) * state.rate * animation.options.fps
        case let .paused(elapsedFrames):
            return elapsedFrames
        }
    }
}

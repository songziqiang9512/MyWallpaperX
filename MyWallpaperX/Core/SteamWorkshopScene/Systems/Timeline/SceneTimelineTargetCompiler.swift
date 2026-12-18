import Foundation

/// 一条已定型的 Timeline：写哪个 target、值是什么类型、作者基值是多少，以及驱动它的动画。
nonisolated struct SceneTimelineBinding: Codable, Equatable {
    nonisolated enum Composition: String, Codable, Equatable {
        case absolute
        case additive
    }

    let definition: SceneDynamicTargetDefinition
    let animation: SceneTimelineAnimation
    let composition: Composition
    /// Nil preserves the standalone wire shape; a group uses its full root target.
    let playbackOwner: SceneDynamicTarget?
    let cameraZoomUpperBound: Float?

    init(
        definition: SceneDynamicTargetDefinition,
        animation: SceneTimelineAnimation,
        composition: Composition,
        playbackOwner: SceneDynamicTarget? = nil,
        cameraZoomUpperBound: Float? = nil
    ) {
        self.definition = definition
        self.animation = animation
        self.composition = composition
        self.playbackOwner = playbackOwner
        self.cameraZoomUpperBound = cameraZoomUpperBound
    }

    nonisolated var playbackOwnerTarget: SceneDynamicTarget {
        playbackOwner ?? target
    }

    nonisolated var target: SceneDynamicTarget {
        definition.target
    }
}

nonisolated struct SceneTimelineProgram: Codable, Equatable {
    let bindings: [SceneTimelineBinding]
    /// 被拒绝或被降级执行的原因，形如 `layer 6 angles: relativeUnsupported`。
    let diagnostics: [String]

    nonisolated static let empty = SceneTimelineProgram(bindings: [], diagnostics: [])

    func automaticMipZoomUpperBound(path: Float, general: Float) -> Float {
        var pathUpperBound = path
        var generalUpperBound = general
        for binding in bindings {
            guard let bound = binding.cameraZoomUpperBound else { continue }
            switch binding.target {
            case .camera(.zoom): pathUpperBound = max(pathUpperBound, bound)
            case .camera(.generalZoom): generalUpperBound = max(generalUpperBound, bound)
            default: break
            }
        }
        return pathUpperBound * generalUpperBound
    }
}

nonisolated struct SceneTimelineAnimationEventOccurrence: Equatable, Sendable {
    let target: SceneDynamicTarget
    let name: String
    let frame: Double
}

/// 把作者 Timeline 编译成 `SceneDynamicTargetDefinition` + 动画。
///
/// 只负责「能不能写、写到哪」，不求值；求值是 `SceneTimelineEvaluator` 的事。
/// 输出的 definition 之后要和 `propertyBindingProgram.definitions` 合并，否则
/// `SceneDynamicSnapshotResolver` 会把 Timeline 值判成 `unknownTarget` 丢弃。
nonisolated enum SceneTimelineTargetCompiler {
    private nonisolated enum Diagnostic: String {
        /// 宿主属性没有对应的 `SceneDynamicTarget`，或本批未接该 target。
        case unsupportedHost
        /// Scene-level Script has no admitted value producer in this profile.
        case unsupportedScriptSource
        /// 当前只为 layer transform 定标了作者基值加动画偏移；其他 relative 仍拒绝。
        case relativeUnsupported
        /// Linked members require one complete, reciprocal playback group.
        case combinedAnimationUnsupported
        /// The admitted Single group plays its authored curves without response filtering.
        case responseOptionsUnmodeled
        /// lane 数与 target 的值类型不符（例如 3 lane 写 scalar）。
        case componentMismatch
        /// instance override 缺少可用、无冲突的三分量作者基值。
        case invalidAuthoredValue
        /// target 有额外运行预算，作者 fallback 或任一 keyframe 越界。
        case valueOutOfRange
        /// 同一 target 被多条 Timeline 写入，官方未定义优先级，全部拒绝。
        case duplicateTarget
        /// `wraploop` 只支持合法 Loop 周期内的闭合段；其他形态不能猜周期边界。
        case invalidWrapLoop
    }

    private static let maximumDynamicTextWidth = 16_384.0

    nonisolated static func compile(descriptor: SceneRenderDescriptor) -> SceneTimelineProgram {
        let cameraProgram = Scene2DCameraTimelineCompiler.compile(descriptor: descriptor)
        var candidates: [(binding: SceneTimelineBinding, label: String)] = []
        var diagnostics = cameraProgram.diagnostics

        diagnostics.append(contentsOf: (descriptor.generalTimelineDiagnostics ?? []).map {
            "general \($0)"
        })
        for timeline in descriptor.generalTimelines ?? [] {
            let label = "general \(timeline.host.rawValue)"
            guard !timeline.hasScript else {
                diagnostics.append("\(label): \(Diagnostic.unsupportedScriptSource.rawValue)")
                continue
            }
            guard timeline.authoredValue.isFinite else {
                diagnostics.append("\(label): \(Diagnostic.invalidAuthoredValue.rawValue)")
                continue
            }
            switch timeline.host {
            case .bloomStrength:
                let bloom = descriptor.camera.bloom
                guard bloom.consumes(.bloomStrength) else {
                    if bloom.allowsBloom { diagnostics.append("\(label): \(Diagnostic.unsupportedHost.rawValue)") }
                    continue
                }
                append(
                    animation: timeline.animation,
                    target: .scene(.bloomStrength), valueType: .scalar,
                    authoredValue: .scalar(Double(timeline.authoredValue)),
                    label: label, into: &candidates, diagnostics: &diagnostics
                )
            case .zoom:
                guard let zoom = descriptor.camera.generalZoom,
                      timeline.hasUserProperty != true else {
                    diagnostics.append("\(label): \(Diagnostic.unsupportedHost.rawValue)")
                    continue
                }
                guard timeline.hasDeclaredIncomingPeer != true else {
                    diagnostics.append("\(label): \(Diagnostic.combinedAnimationUnsupported.rawValue)")
                    continue
                }
                guard let zoomUpperBound = SceneDefault2DCameraInputProfile.timelineZoomUpperBound(
                    Double(zoom), animation: timeline.animation) else {
                    diagnostics.append("\(label): \(Diagnostic.valueOutOfRange.rawValue)")
                    continue
                }
                append(
                    animation: timeline.animation,
                    target: .camera(.generalZoom), valueType: .scalar,
                    authoredValue: .scalar(Double(zoom)),
                    label: label, cameraZoomUpperBound: zoomUpperBound,
                    into: &candidates, diagnostics: &diagnostics
                )
            }
        }

        for layer in descriptor.layers {
            diagnostics.append(contentsOf: layer.timelineDiagnostics.map {
                "layer \(layer.id) \($0)"
            })
            appendLayerTimelines(in: layer, into: &candidates, diagnostics: &diagnostics)
            appendPuppetParameterTimelines(in: layer, into: &candidates, diagnostics: &diagnostics)
            diagnostics.append(contentsOf: layer.particleTimelineDiagnostics.map {
                "layer \(layer.id) \($0)"
            })
            for timeline in layer.particleTimelines {
                let label = "layer \(layer.id) instanceoverride.\(timeline.hostLabel)"
                guard let target = particleTarget(
                    timeline: timeline,
                    override: layer.particleInstanceOverride
                ) else {
                    diagnostics.append("\(label): \(Diagnostic.invalidAuthoredValue.rawValue)")
                    continue
                }
                append(
                    animation: timeline.animation,
                    target: .particle(layerID: layer.id, field: target.field),
                    valueType: target.valueType,
                    authoredValue: target.authoredValue,
                    label: label,
                    into: &candidates,
                    diagnostics: &diagnostics
                )
            }
            appendEffectConstants(in: layer, into: &candidates, diagnostics: &diagnostics)
        }

        // 同一 target 的多条 Timeline 全部丢弃：官方 Combined Animation 页面没有定义
        // 冲突优先级，按字典序或声明序挑一条都是猜。
        let allCandidates = cameraProgram.bindings.map {
            (binding: $0, label: "camera \($0.target)")
        } + candidates
        var occurrences: [SceneDynamicTarget: Int] = [:]
        for candidate in allCandidates {
            occurrences[candidate.binding.target, default: 0] += 1
        }
        let rejectedOwners = Set(allCandidates.compactMap { candidate in
            occurrences[candidate.binding.target, default: 0] > 1
                ? candidate.binding.playbackOwnerTarget : nil
        })
        var bindings: [SceneTimelineBinding] = []
        for candidate in allCandidates {
            diagnostics.append(contentsOf: candidate.binding.animation.options.eventDiagnostics.map {
                "\(candidate.label): \($0)"
            })
            if rejectedOwners.contains(candidate.binding.playbackOwnerTarget) {
                diagnostics.append("\(candidate.label): \(Diagnostic.duplicateTarget.rawValue)")
                continue
            }
            bindings.append(candidate.binding)
        }
        for binding in bindings {
            guard binding.playbackOwner == binding.target,
                  binding.animation.options.smoothing != nil || binding.animation.options.stiffness != nil
            else { continue }
            let label: String
            switch binding.target {
            case let .layer(layerID, field): label = "layer \(layerID) \(field.rawValue)"
            case let .effectConstant(layerID, effectIndex, passIndex, name):
                label = "layer \(layerID) effect \(effectIndex) pass \(passIndex) \(name)"
            default: continue
            }
            diagnostics.append("\(label): \(Diagnostic.responseOptionsUnmodeled.rawValue)")
        }
        return SceneTimelineProgram(bindings: bindings, diagnostics: diagnostics.sorted())
    }

    private nonisolated static func appendPuppetParameterTimelines(
        in layer: SceneRenderDescriptor.Layer,
        into candidates: inout [(binding: SceneTimelineBinding, label: String)],
        diagnostics: inout [String]
    ) {
        var identityCounts: [Int: Int] = [:]
        if layer.puppetAnimationLayers.contains(where: { $0.rateTimeline != nil || $0.blendTimeline != nil }) {
            for entry in layer.puppetAnimationLayers {
                if let id = entry.id { identityCounts[id, default: 0] += 1 }
            }
        }
        for entry in layer.puppetAnimationLayers {
            let label = "layer \(layer.id) animationlayer \(entry.id.map(String.init) ?? "unknown")"
            diagnostics.append(contentsOf: (entry.parameterTimelineDiagnostics ?? []).map {
                "\(label) \($0)"
            })
            for (field, animation, authored) in [
                ("rate", entry.rateTimeline, entry.rate),
                ("blend", entry.blendTimeline, entry.blend),
            ] {
                guard let animation else { continue }
                guard let id = entry.id, identityCounts[id] == 1,
                      let authored, authored.isFinite, authored >= 0 else {
                    diagnostics.append("\(label) \(field): \(Diagnostic.invalidAuthoredValue.rawValue)")
                    continue
                }
                let target = field == "rate"
                    ? ScenePuppetAnimationPropertyTarget.rate(layerID: layer.id, animationLayerID: id)
                    : ScenePuppetAnimationPropertyTarget.blend(layerID: layer.id, animationLayerID: id)
                append(animation: animation, target: target, valueType: .scalar,
                    authoredValue: .scalar(authored), label: "\(label) \(field)",
                    into: &candidates, diagnostics: &diagnostics)
            }
        }
    }

    /// Callers choose the reference namespace; relationship resolution does not
    /// grant any host, value or response capability.
    private nonisolated static func linkedGroups(
        _ tracks: [(key: String, options: SceneTimelineOptions?)],
        referenceTargets: [Int]
    ) -> [(members: [Int], root: Int?)] {
        // Referencing a key connects all of that key's selectable aliases.
        // Connect that fanout once instead of storing every (referrer, alias) edge.
        let byKey = Dictionary(grouping: referenceTargets, by: { tracks[$0].key })
        var representatives: [String: Int] = [:]
        var parents = Array(tracks.indices)
        func root(of index: Int) -> Int {
            var index = index
            while parents[index] != index {
                parents[index] = parents[parents[index]]
                index = parents[index]
            }
            return index
        }
        func connect(_ left: Int, _ right: Int) {
            let first = root(of: left), second = root(of: right)
            if first < second { parents[second] = first }
            else if second < first { parents[first] = second }
        }

        var linked: Set<Int> = []
        func connect(_ index: Int, to key: String) {
            if let first = representatives[key] { connect(index, first); return }
            guard let aliases = byKey[key], let first = aliases.first else { return }
            representatives[key] = first
            linked.insert(first)
            for alias in aliases.dropFirst() {
                linked.insert(alias)
                connect(first, alias)
            }
            connect(index, first)
        }
        for index in tracks.indices {
            guard let options = tracks[index].options,
                  options.parent != nil || !options.children.isEmpty else { continue }
            // A request whose target is absent is still a linked singleton
            // and must pass the later reciprocal-relation check.
            linked.insert(index)
            for child in options.children { connect(index, to: child.key) }
            if let parent = options.parent { connect(index, to: parent.key) }
        }
        var components: [Int: [Int]] = [:]
        for index in tracks.indices where linked.contains(index) {
            components[root(of: index), default: []].append(index)
        }
        var groups: [(members: [Int], root: Int?)] = []
        for index in tracks.indices {
            guard linked.contains(index) else {
                groups.append(([index], index))
                continue
            }
            // Roots are the earliest original index, and members were
            // appended in author order; no component traversal/sort remains.
            guard let members = components[index] else { continue }
            let aliases = Dictionary(grouping: members, by: { tracks[$0].key })
            var parents: [String: String] = [:]
            var children: [String: Set<String>] = [:]
            var roots: [String] = []
            var valid = true
            for (key, indices) in aliases {
                guard let first = indices.first, let options = tracks[first].options,
                      indices.allSatisfy({ alias in
                          guard let other = tracks[alias].options else { return false }
                          return other.parent == options.parent
                              && Set(other.children.map(\.key)).count == other.children.count
                      }) else {
                    valid = false
                    continue
                }
                if let parent = options.parent { parents[key] = parent.key }
                else { roots.append(key) }
                // Pass aliases may distribute their children; reciprocal edges
                // define membership without requiring repeated identical lists.
                children[key] = Set(indices.flatMap { tracks[$0].options!.children.map(\.key) })
            }
            // Reciprocal single-parent edges plus one root in this connected
            // component form a tree, including chains and forks.
            valid = valid && aliases.keys.allSatisfy { key in
                if let parent = parents[key],
                   parent == key || children[parent]?.contains(key) != true { return false }
                return (children[key] ?? []).allSatisfy { child in
                    child != key && aliases[child] != nil && parents[child] == key
                }
            }
            guard valid, roots.count == 1, let rootKey = roots.first,
                  let rootAliases = aliases[rootKey], let root = rootAliases.first,
                  let clock = tracks[root].options,
                  rootAliases.allSatisfy({ alias in
                      guard let other = tracks[alias].options else { return false }
                      return other.fps == clock.fps && other.length == clock.length
                          && other.mode == clock.mode && other.startsPaused == clock.startsPaused
                          && other.wrapsLoop == clock.wrapsLoop
                  }) else {
                groups.append((members, nil))
                continue
            }
            groups.append((members, root))
        }
        return groups
    }

    private nonisolated static func appendLayerTimelines(
        in layer: SceneRenderDescriptor.Layer,
        into candidates: inout [(binding: SceneTimelineBinding, label: String)],
        diagnostics: inout [String]
    ) {
        let timelines = layer.cameraPath == nil ? layer.timelines : layer.timelines.filter {
            $0.host != .origin && $0.host != .zoom
        }
        if timelines.allSatisfy({ $0.animation.options.parent == nil && $0.animation.options.children.isEmpty }) {
            for timeline in timelines {
                appendLayerTimeline(timeline, in: layer, into: &candidates, diagnostics: &diagnostics)
            }
            return
        }
        let tracks = timelines.map { (key: $0.host.rawValue, options: Optional($0.animation.options)) }
        var prepared: [Int: (binding: SceneTimelineBinding, label: String)] = [:]
        for group in linkedGroups(tracks, referenceTargets: Array(tracks.indices)) {
            let members = group.members
            guard let rootIndex = group.root else {
                rejectLayerGroup(members.map { timelines[$0] }, in: layer, diagnostics: &diagnostics)
                continue
            }
            let root = timelines[rootIndex]
            if root.animation.options.parent == nil, root.animation.options.children.isEmpty {
                var standalone: [(binding: SceneTimelineBinding, label: String)] = []
                appendLayerTimeline(root, in: layer, into: &standalone, diagnostics: &diagnostics)
                prepared[rootIndex] = standalone.first
                continue
            }
            let children = root.animation.options.children.map(\.key)
            let childKeys = members.filter { $0 != rootIndex }.map { timelines[$0].host.rawValue }
            guard Set(members.map { timelines[$0].host.rawValue }).count == members.count,
                  Set(children) == Set(childKeys),
                  supportsRootResponseOptions(root.animation.options),
                  members.allSatisfy({ member in
                      let timeline = timelines[member]
                      let transform = timeline.host == .origin || timeline.host == .angles
                          || timeline.host == .scale
                      let admitted = transform && timeline.animation.isRelative
                          || timeline.host == .alpha && !timeline.animation.isRelative
                      return admitted
                          && (member == rootIndex || (
                              timeline.animation.options.parent?.key == root.host.rawValue
                                  && timeline.animation.options.children.isEmpty
                          ))
                  }), let resolvedRoot = layerTarget(host: root.host, layer: layer) else {
                rejectLayerGroup(members.map { timelines[$0] }, in: layer, diagnostics: &diagnostics)
                continue
            }
            var groupCandidates: [(binding: SceneTimelineBinding, label: String)] = []
            for member in members {
                let timeline = timelines[member]
                appendLayerTimeline(
                    .init(host: timeline.host, animation: groupedAnimation(
                        timeline.animation, owner: root.animation,
                        name: member == rootIndex ? root.animation.options.name : nil
                    )), in: layer, playbackOwner: resolvedRoot.target,
                    into: &groupCandidates, diagnostics: &diagnostics
                )
            }
            guard groupCandidates.count == members.count else {
                rejectLayerGroup(members.map { timelines[$0] }, in: layer, diagnostics: &diagnostics)
                continue
            }
            for (member, candidate) in zip(members, groupCandidates) { prepared[member] = candidate }
        }
        candidates.append(contentsOf: timelines.indices.compactMap { prepared[$0] })
    }

    /// Keep response metadata on the original bindings; the shared evaluator
    /// supplies a declared basic-curve approximation, never a guessed spring.
    /// Numeric options outside the observed editor input domain remain
    /// unsupported; nonfinite prepared values must not enter Codable bindings.
    private nonisolated static func supportsRootResponseOptions(_ options: SceneTimelineOptions) -> Bool {
        guard options.smoothing != nil || options.stiffness != nil else { return true }
        guard options.mode == .single else { return false }
        if let smoothing = options.smoothing,
           !smoothing.isFinite || !(0 ... 0.9).contains(smoothing) { return false }
        if let stiffness = options.stiffness,
           !stiffness.isFinite || !(1 ... 200).contains(stiffness) { return false }
        return true
    }

    private nonisolated static func rejectLayerGroup(
        _ timelines: [SceneDocument.SceneObjectTimeline],
        in layer: SceneRenderDescriptor.Layer,
        diagnostics: inout [String]
    ) {
        diagnostics.append(contentsOf: timelines.map {
            "layer \(layer.id) \($0.host.rawValue): \(Diagnostic.combinedAnimationUnsupported.rawValue)"
        })
    }

    private nonisolated static func appendLayerTimeline(
        _ timeline: SceneDocument.SceneObjectTimeline,
        in layer: SceneRenderDescriptor.Layer,
        playbackOwner: SceneDynamicTarget? = nil,
        into candidates: inout [(binding: SceneTimelineBinding, label: String)],
        diagnostics: inout [String]
    ) {
        let label = "layer \(layer.id) \(timeline.host.rawValue)"
        guard let resolved = layerTarget(host: timeline.host, layer: layer) else {
            diagnostics.append("\(label): \(Diagnostic.unsupportedHost.rawValue)")
            return
        }
        if case .maxwidth = timeline.host, !isBoundedTextWidth(timeline.animation, layer: layer) {
            diagnostics.append("\(label): \(Diagnostic.valueOutOfRange.rawValue)")
            return
        }
        if playbackOwner != nil {
            guard resolved.authoredValue.valueType == resolved.valueType,
                  resolved.authoredValue.isFinite,
                  timeline.animation.lanes.allSatisfy({ lane in
                      timeline.animation.consumedControlValues(in: lane).allSatisfy(\.isFinite)
                  }) else {
                diagnostics.append("\(label): \(Diagnostic.invalidAuthoredValue.rawValue)")
                return
            }
        }
        append(animation: timeline.animation, target: resolved.target,
            valueType: resolved.valueType, authoredValue: resolved.authoredValue,
            label: label, playbackOwner: playbackOwner,
            into: &candidates, diagnostics: &diagnostics)
    }

    /// Preserve each member's curve while replacing wire references with the
    /// prepared owner's clock and the caller's explicit handle name.
    nonisolated static func groupedAnimation(
        _ animation: SceneTimelineAnimation,
        owner: SceneTimelineAnimation,
        name: String?
    ) -> SceneTimelineAnimation {
        let options = owner.options
        var clock = SceneTimelineOptions(
            fps: options.fps, length: options.length, mode: options.mode,
            startsPaused: options.startsPaused, wrapsLoop: options.wrapsLoop,
            smoothing: options.smoothing, stiffness: options.stiffness,
            parent: nil, children: []
        )
        clock.name = name
        clock.events = animation.options.events
        clock.eventDiagnostics = animation.options.eventDiagnostics
        return SceneTimelineAnimation(lanes: animation.lanes, options: clock,
            isRelative: animation.isRelative, previewValue: animation.previewValue)
    }

    private nonisolated static func appendEffectConstants(
        in layer: SceneRenderDescriptor.Layer,
        into candidates: inout [(binding: SceneTimelineBinding, label: String)],
        diagnostics: inout [String]
    ) {
        for (effectIndex, effect) in layer.effects.enumerated() {
            var tracks: [(key: String, animation: SceneTimelineAnimation?,
                          definition: SceneDynamicTargetDefinition?, label: String)] = []
            for pass in effect.passes {
                var timelineNames = pass.constantShaderValues.compactMap { name, value in
                    value.timeline != nil || !value.timelineDiagnostics.isEmpty ? name : nil
                }
                timelineNames.sort()
                for name in timelineNames {
                    guard let value = pass.constantShaderValues[name] else { continue }
                    let label = "layer \(layer.id) effect \(effectIndex) pass \(pass.passIndex) \(name)"
                    diagnostics.append(contentsOf: value.timelineDiagnostics.map { "\(label): \($0)" })
                    let numeric = value.timeline == nil ? nil : effectConstantValue(value)
                    if value.timeline != nil, numeric == nil {
                        diagnostics.append("\(label): \(Diagnostic.invalidAuthoredValue.rawValue)")
                    }
                    tracks.append((name, value.timeline, numeric.map {
                        SceneDynamicTargetDefinition(target: .effectConstant(
                            layerID: layer.id, effectIndex: effectIndex,
                            passIndex: pass.passIndex, name: name),
                            valueType: $0.type, authoredValue: $0.value)
                    }, label))
                }
            }
            guard !tracks.isEmpty else { continue }
            let linked = tracks.indices.filter { index in
                guard let options = tracks[index].animation?.options else { return false }
                return options.parent != nil || !options.children.isEmpty
            }
            if linked.isEmpty {
                for track in tracks {
                    guard let animation = track.animation, let definition = track.definition else { continue }
                    append(animation: animation, target: definition.target, valueType: definition.valueType,
                           authoredValue: definition.authoredValue, authoredConstantAvailable: true,
                           label: track.label, into: &candidates, diagnostics: &diagnostics)
                }
                continue
            }
            let relationships = tracks.map { (key: $0.key, options: $0.animation?.options) }
            var prepared: [Int: (binding: SceneTimelineBinding, label: String)] = [:]
            for group in linkedGroups(relationships, referenceTargets: linked) {
                guard let rootIndex = group.root else {
                    diagnostics.append(contentsOf: group.members.map {
                        "\(tracks[$0].label): \(Diagnostic.combinedAnimationUnsupported.rawValue)"
                    })
                    continue
                }
                guard let rootAnimation = tracks[rootIndex].animation else { continue }
                let isLinked = rootAnimation.options.parent != nil || !rootAnimation.options.children.isEmpty
                guard let rootDefinition = tracks[rootIndex].definition else { continue }
                if isLinked, [rootAnimation.options.smoothing, rootAnimation.options.stiffness]
                    .contains(where: { $0?.isFinite == false }) {
                    diagnostics.append(contentsOf: group.members.map {
                        "\(tracks[$0].label): \(Diagnostic.combinedAnimationUnsupported.rawValue)"
                    })
                    continue
                }
                var groupCandidates: [(binding: SceneTimelineBinding, label: String)] = []
                var exportedNames: Set<String> = []
                for member in group.members {
                    let track = tracks[member]
                    guard let animation = track.animation, let definition = track.definition else { continue }
                    let name = isLinked && animation.options.parent == nil ? animation.options.name : nil
                    let exportedName = name.flatMap { exportedNames.insert($0).inserted ? $0 : nil }
                    append(
                        animation: isLinked ? groupedAnimation(animation, owner: rootAnimation,
                            name: exportedName) : animation,
                        target: definition.target, valueType: definition.valueType,
                        authoredValue: definition.authoredValue,
                        authoredConstantAvailable: true, label: track.label,
                        playbackOwner: isLinked ? rootDefinition.target : nil,
                        into: &groupCandidates, diagnostics: &diagnostics
                    )
                }
                guard groupCandidates.count == group.members.count else {
                    if isLinked {
                        diagnostics.append(contentsOf: group.members.map {
                            "\(tracks[$0].label): \(Diagnostic.combinedAnimationUnsupported.rawValue)"
                        })
                    }
                    continue
                }
                for (member, candidate) in zip(group.members, groupCandidates) { prepared[member] = candidate }
            }
            candidates.append(contentsOf: tracks.indices.compactMap { prepared[$0] })
        }
    }

    private nonisolated static func effectConstantValue(
        _ shaderValue: SceneDocument.ShaderValue
    ) -> (type: SceneDynamicValueType, value: SceneDynamicValue)? {
        let tokens = shaderValue.rawValue.split(
            whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }
        )
        guard (1...4).contains(tokens.count) else { return nil }
        let values = tokens.compactMap { Double($0) }
        guard values.count == tokens.count,
              values.allSatisfy(\.isFinite) else { return nil }
        switch values.count {
        case 1: return (.scalar, .scalar(values[0]))
        case 2: return (.vector2, .vector2(values[0], values[1]))
        case 3: return (.vector3, .vector3(values[0], values[1], values[2]))
        case 4:
            return (
                .vector4,
                .vector4(values[0], values[1], values[2], values[3])
            )
        default: return nil
        }
    }

    private nonisolated static func particleTarget(
        timeline: SceneDocument.SceneParticleTimeline,
        override: SceneParticleInstanceOverride?
    ) -> (field: SceneDynamicParticleField, valueType: SceneDynamicValueType,
          authoredValue: SceneDynamicValue)? {
        let boundValue: SceneParticleBoundValue?
        let field: SceneDynamicParticleField
        switch timeline.field {
        case .alpha: (boundValue, field) = (override?.alpha, .alpha)
        case .size: (boundValue, field) = (override?.size, .size)
        case .lifetime: (boundValue, field) = (override?.lifetime, .lifetime)
        case .rate: (boundValue, field) = (override?.rate, .rate)
        case .speed: (boundValue, field) = (override?.speed, .speed)
        case .count: (boundValue, field) = (override?.count, .count)
        case .normalizedColor: (boundValue, field) = (override?.normalizedColor, .normalizedColor)
        case .position:
            guard let index = timeline.index else { return nil }
            boundValue = override?.controlPoints[index]
            field = .controlPoint(index)
        case .angles:
            guard let index = timeline.index else { return nil }
            boundValue = override?.controlPointAngles[index]
            field = .controlPointAngles(index)
        }
        guard boundValue?.userPropertyKey == nil,
              boundValue?.hasScript == false else { return nil }
        switch timeline.field {
        case .position, .angles, .normalizedColor:
            guard case let .vector(values)? = boundValue?.value,
                  values.count == 3, values.allSatisfy({ $0.isFinite }) else { return nil }
            return (field, .vector3, .vector3(values[0], values[1], values[2]))
        default:
            guard case let .scalar(value)? = boundValue?.value, value.isFinite else { return nil }
            return (field, .scalar, .scalar(value))
        }
    }

    private nonisolated static func append(
        animation: SceneTimelineAnimation,
        target: SceneDynamicTarget,
        valueType: SceneDynamicValueType,
        authoredValue: SceneDynamicValue,
        authoredConstantAvailable: Bool = false,
        label: String,
        playbackOwner: SceneDynamicTarget? = nil,
        cameraZoomUpperBound: Float? = nil,
        into candidates: inout [(binding: SceneTimelineBinding, label: String)],
        diagnostics: inout [String]
    ) {
        let composition: SceneTimelineBinding.Composition
        if animation.isRelative {
            guard supportsAdditiveComposition(target) else {
                diagnostics.append("\(label): \(Diagnostic.relativeUnsupported.rawValue)")
                return
            }
            composition = .additive
        } else {
            composition = .absolute
        }
        // 组内成员必须共用持有方的 clock，独立求值会让两条 lane 逐渐错相。
        guard animation.options.parent == nil, animation.options.children.isEmpty else {
            diagnostics.append("\(label): \(Diagnostic.combinedAnimationUnsupported.rawValue)")
            return
        }
        // Only the original numeric parser supplies this fact; host defaults
        // and padded values retain their existing sampled-lane boundary.
        guard (animation.lanes.isEmpty && authoredConstantAvailable)
            || animation.componentCount == componentCount(of: valueType) else {
            diagnostics.append("\(label): \(Diagnostic.componentMismatch.rawValue)")
            return
        }
        guard animation.hasExecutableWrapLoop else {
            diagnostics.append("\(label): \(Diagnostic.invalidWrapLoop.rawValue)")
            return
        }
        candidates.append((
            SceneTimelineBinding(
                definition: SceneDynamicTargetDefinition(
                    target: target,
                    valueType: valueType,
                    authoredValue: authoredValue
                ),
                animation: animation,
                composition: composition,
                playbackOwner: playbackOwner,
                cameraZoomUpperBound: cameraZoomUpperBound
            ),
            label
        ))
    }

    private nonisolated static func supportsAdditiveComposition(
        _ target: SceneDynamicTarget
    ) -> Bool {
        guard case let .layer(_, field) = target else { return false }
        return field == .origin || field == .angles || field == .scale
    }

    private nonisolated static func layerTarget(
        host: SceneDocument.SceneObjectTimeline.Host,
        layer: SceneRenderDescriptor.Layer
    ) -> (target: SceneDynamicTarget, valueType: SceneDynamicValueType, authoredValue: SceneDynamicValue)? {
        switch host {
        case .alpha:
            return (
                .layer(layerID: layer.id, field: .alpha),
                .scalar,
                .scalar(layer.alpha ?? 1)
            )
        case .origin:
            return vector3(layer: layer, field: .origin, authored: layer.originXYZ, fill: 0)
        case .angles:
            return vector3(layer: layer, field: .angles, authored: layer.anglesXYZ, fill: 0)
        case .scale:
            return vector3(layer: layer, field: .scale, authored: layer.scaleXYZ, fill: 1)
        case .color:
            guard layer.contentKind != "text" else { return nil }
            return vector3(layer: layer, field: .color, authored: layer.colorRGB, fill: 1)
        case .intensity:
            guard let intensity = layer.authoredLightIntensity else { return nil }
            return (.layer(layerID: layer.id, field: .intensity), .scalar, .scalar(Double(intensity)))
        case .maxwidth:
            guard layer.contentKind == "text", let style = layer.textStyle,
                  style.limitWidth else { return nil }
            return (
                .text(layerID: layer.id, field: .maxWidth),
                .scalar,
                .scalar(Double(style.maxWidth))
            )
        // size 尚无 Timeline 消费资格；zoom 的唯一真实形态由
        // bounded 2D Camera Combined 编译器按组处理，不能脱组猜成普通 layer scalar。
        case .size, .zoom:
            return nil
        }
    }

    private nonisolated static func isBoundedTextWidth(
        _ animation: SceneTimelineAnimation,
        layer: SceneRenderDescriptor.Layer
    ) -> Bool {
        guard let width = layer.textStyle.map({ Double($0.maxWidth) }),
              width.isFinite, width >= 1, width <= maximumDynamicTextWidth else {
            return false
        }
        return animation.lanes.allSatisfy { lane in
            animation.consumedControlValues(in: lane).allSatisfy {
                $0.isFinite && $0 >= 1 && $0 <= maximumDynamicTextWidth
            }
        }
    }

    private nonisolated static func vector3(
        layer: SceneRenderDescriptor.Layer,
        field: SceneDynamicLayerField,
        authored: [Float]?,
        fill: Float
    ) -> (SceneDynamicTarget, SceneDynamicValueType, SceneDynamicValue) {
        let values = authored ?? []
        return (
            .layer(layerID: layer.id, field: field),
            .vector3,
            .vector3(
                Double(values.count > 0 ? values[0] : fill),
                Double(values.count > 1 ? values[1] : fill),
                Double(values.count > 2 ? values[2] : fill)
            )
        )
    }

    private nonisolated static func componentCount(of valueType: SceneDynamicValueType) -> Int {
        switch valueType {
        case .bool, .scalar, .string: 1
        case .vector2: 2
        case .vector3: 3
        case .vector4: 4
        }
    }
}

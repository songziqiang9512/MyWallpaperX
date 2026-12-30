import Foundation

nonisolated struct SceneGraphRenderTargetPlan: Equatable {
    typealias Graph = SceneAuthoredEffectRenderPlan

    nonisolated enum TextureFormat: String {
        case r8
        case rg88
        case r16f
        case rg1616f
        case rgbaBackbuffer
        case rgba8888
        case rgba16f

        /// Deterministic texel payload used by graph admission and cache accounting.
        /// This is not the device-specific physical allocation footprint; Metal may
        /// add row, page, or heap alignment around the texture.
        nonisolated var logicalBytesPerPixel: Int {
            switch self {
            case .r8:
                1
            case .rg88:
                2
            case .r16f:
                2
            case .rg1616f:
                4
            case .rgbaBackbuffer, .rgba8888:
                4
            case .rgba16f:
                8
            }
        }
    }

    nonisolated enum UVAddressMode: String, Equatable {
        case clampToEdge
        case repeatWrap
    }

    nonisolated struct PixelExtent: Hashable {
        let width: Int
        let height: Int
    }

    nonisolated struct ScaledFramebufferBase: Hashable {
        let width: Int
        let height: Int
        var maximumTargetDimension: Int? = nil
    }

    nonisolated struct ClearColor: Equatable {
        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double
    }

    nonisolated struct Lifetime: Equatable {
        let firstWriteNodeIndex: Int
        let lastWriteNodeIndex: Int
        let firstReadNodeIndex: Int?
        let lastReadNodeIndex: Int?
        var requiresHistorySeed = false
    }

    nonisolated struct LogicalTarget: Equatable {
        let identity: Graph.TextureIdentity
        let extent: PixelExtent
        let format: TextureFormat
        let addressMode: UVAddressMode
        let isUnique: Bool
        let lifetime: Lifetime
        let initialClear: ClearColor?
    }

    nonisolated struct FeedbackHistoryProfile: Equatable {
        let seedTargets: Set<Graph.TextureIdentity>
        let stateTargets: Set<Graph.TextureIdentity>
    }

    nonisolated enum CommandKind: String, Equatable {
        case copy
        case swap
    }

    nonisolated struct Command: Equatable {
        let nodeIndex: Int
        let kind: CommandKind
        let source: Graph.TextureIdentity
        let target: Graph.TextureIdentity
    }

    nonisolated enum Failure: String, Error {
        case invalidInputExtent
        case executionMismatch
        case incompleteIdentity
        case duplicateTarget
        case invalidNodeOrder
        case invalidAccess
        case historyRequired
        case unsupportedTargetDescriptor
        case unwrittenTarget
        case missingOutput
    }

    let layerID: Int
    let input: Graph.TextureIdentity
    let output: Graph.TextureIdentity
    let inputRole: SceneAuthoredEffectInputRole
    let inputExtent: PixelExtent
    let scaledFramebufferBase: ScaledFramebufferBase?
    let backbufferFormat: TextureFormat
    let logicalTargets: [LogicalTarget]
    let commands: [Command]

    private init(
        layerID: Int,
        input: Graph.TextureIdentity,
        output: Graph.TextureIdentity,
        inputRole: SceneAuthoredEffectInputRole = .layerSource,
        inputExtent: PixelExtent,
        scaledFramebufferBase: ScaledFramebufferBase? = nil,
        backbufferFormat: TextureFormat = .rgbaBackbuffer,
        logicalTargets: [LogicalTarget],
        commands: [Command] = []
    ) {
        self.layerID = layerID
        self.input = input
        self.output = output
        self.inputRole = inputRole
        self.inputExtent = inputExtent
        self.scaledFramebufferBase = scaledFramebufferBase
        self.backbufferFormat = backbufferFormat
        self.logicalTargets = logicalTargets
        self.commands = commands
    }

#if SCENE_GRAPH_TESTING
    static func testingPlan(
        layerID: Int,
        input: Graph.TextureIdentity,
        output: Graph.TextureIdentity,
        inputRole: SceneAuthoredEffectInputRole = .layerSource,
        inputExtent: PixelExtent,
        backbufferFormat: TextureFormat = .rgbaBackbuffer,
        logicalTargets: [LogicalTarget],
        commands: [Command] = []
    ) -> Self {
        Self(
            layerID: layerID,
            input: input,
            output: output,
            inputRole: inputRole,
            inputExtent: inputExtent,
            backbufferFormat: backbufferFormat,
            logicalTargets: logicalTargets,
            commands: commands
        )
    }
#endif

    /// R4 entry point for one immutable condition-pruned authored graph.
    /// Dedicated backends are not consulted for target or history semantics.
    /// M4.1：make 输入摘要。铸造期随 table 持久化；validate 以当帧输入
    /// 重算并 O(1) 比对——命中即证明 stored plan 就是当前输入的 make
    /// 产物（make 纯函数），跳过重推导与全结构比较。集合项以异或合并
    /// （顺序无关），进程内稳定。
    static func makeInputsDigest(
        inputRole: SceneAuthoredEffectInputRole,
        inputWidth: Int,
        inputHeight: Int,
        scaledFramebufferBase: ScaledFramebufferBase? = nil,
        materialFunctionTargets: Set<Graph.TextureIdentity>,
        backbufferFormat: TextureFormat = .rgbaBackbuffer
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(inputRole)
        hasher.combine(backbufferFormat)
        hasher.combine(inputWidth)
        hasher.combine(inputHeight)
        hasher.combine(scaledFramebufferBase)
        var elementXor = 0
        for target in materialFunctionTargets {
            elementXor ^= target.hashValue
        }
        hasher.combine(elementXor)
        return hasher.finalize()
    }

    static func make(
        graph: Graph,
        inputRole: SceneAuthoredEffectInputRole,
        inputWidth: Int,
        inputHeight: Int,
        scaledFramebufferBase: ScaledFramebufferBase? = nil,
        materialFunctionTargets: Set<Graph.TextureIdentity> = [],
        backbufferFormat: TextureFormat = .rgbaBackbuffer
    ) -> Result<Self, Failure> {
        makeValidated(
            graph: graph,
            inputRole: inputRole,
            inputWidth: inputWidth,
            inputHeight: inputHeight,
            scaledFramebufferBase: scaledFramebufferBase,
            materialFunctionTargets: materialFunctionTargets,
            backbufferFormat: backbufferFormat
        )
    }

    private static func makeValidated(
        graph: Graph,
        inputRole: SceneAuthoredEffectInputRole,
        inputWidth: Int,
        inputHeight: Int,
        scaledFramebufferBase: ScaledFramebufferBase?,
        materialFunctionTargets: Set<Graph.TextureIdentity>,
        backbufferFormat: TextureFormat
    ) -> Result<Self, Failure> {
        guard backbufferFormat == .rgbaBackbuffer || backbufferFormat == .rgba16f else {
            return .failure(.unsupportedTargetDescriptor)
        }
        guard inputWidth > 0, inputHeight > 0 else {
            return .failure(.invalidInputExtent)
        }
        guard graph.blockers.isEmpty,
              graph.effects.count == 1,
              let effect = graph.effects.first,
              effect.nodeIndices == graph.nodes.map(\.nodeIndex),
              graph.finalOutput == effect.output else {
            return .failure(.executionMismatch)
        }
        guard validEffectKey(effect.key, layerID: graph.layerID),
              let resolvedInputRole = effect.input.inputRole(
                layerID: graph.layerID
              ),
              validOutput(effect.output, effect: effect.key, layerID: graph.layerID) else {
            return .failure(.incompleteIdentity)
        }
        guard resolvedInputRole == inputRole else {
            return .failure(.executionMismatch)
        }

        var declarations: [Graph.TextureIdentity: Graph.RenderTarget] = [:]
        for target in graph.renderTargets {
            guard validTargetIdentity(
                target.texture,
                effect: effect.key,
                layerID: graph.layerID
            ) else {
                return .failure(.incompleteIdentity)
            }
            guard declarations.updateValue(target, forKey: target.texture) == nil else {
                return .failure(.duplicateTarget)
            }
        }

        var descriptors: [Graph.TextureIdentity: TargetDescriptor] = [:]
        descriptors.reserveCapacity(graph.renderTargets.count)
        let usesMixedCopyGrids = scaledFramebufferBase != nil && graph.nodes.contains { node in
            guard node.kind == .copy,
                  let source = node.commandSource.flatMap({ declarations[$0] }),
                  let target = node.commandTarget.flatMap({ declarations[$0] }) else { return false }
            let nonUnitScaleOnly = scaledFramebufferBase?.maximumTargetDimension != nil
            return usesLayerLocalFramebufferGrid(source.extent, nonUnitScaleOnly: nonUnitScaleOnly)
                != usesLayerLocalFramebufferGrid(target.extent, nonUnitScaleOnly: nonUnitScaleOnly)
        }
        let declaredFramebufferBase = usesMixedCopyGrids ? nil : scaledFramebufferBase
        for target in graph.renderTargets {
            guard let descriptor = targetDescriptor(
                target,
                inputWidth: inputWidth,
                inputHeight: inputHeight,
                scaledFramebufferBase: declaredFramebufferBase,
                backbufferFormat: backbufferFormat
            ) else {
                return .failure(.unsupportedTargetDescriptor)
            }
            descriptors[target.texture] = descriptor
        }
        guard authoredSwapDescriptorsAreCompatible(in: graph, backbufferFormat: backbufferFormat) else {
            return .failure(.unsupportedTargetDescriptor)
        }
        let feedbackHistory = boundedFeedbackHistoryProfile(
            graph: graph,
            descriptors: descriptors
        )

        var firstReads: [Graph.TextureIdentity: Int] = [:]
        var lastReads: [Graph.TextureIdentity: Int] = [:]
        var firstWrites: [Graph.TextureIdentity: Int] = [:]
        var lastWrites: [Graph.TextureIdentity: Int] = [:]
        var historySeedTargets = Set<Graph.TextureIdentity>()
        var outputWriteCount = 0
        var outputComposeFlags: [Bool] = []
        var previousNodeIndex: Int?
        var commands: [Command] = []

        let functionTargets = materialFunctionTargets.filter {
            declarations[$0] != nil
        }
        guard functionTargets == materialFunctionTargets else {
            return .failure(.invalidAccess)
        }
        if let firstNodeIndex = graph.nodes.first?.nodeIndex {
            for identity in functionTargets {
                firstWrites[identity] = firstNodeIndex
                lastWrites[identity] = firstNodeIndex
            }
        }

        func permitsFirstRead(_ identity: Graph.TextureIdentity) -> Bool {
            guard let descriptor = descriptors[identity] else { return false }
            return descriptor.initialClear != nil || permitsHistorySeed(
                identity,
                feedbackHistory: feedbackHistory,
                declarations: declarations
            )
        }

        for node in graph.nodes {
            guard node.effect == effect.key,
                  node.conditions == nil else {
                return .failure(.executionMismatch)
            }
            let composes: Bool
            switch node.compose {
            case nil, .some(.bool(false)): composes = false
            case .some(.bool(true)): composes = true
            default: return .failure(.executionMismatch)
            }
            if let previousNodeIndex, node.nodeIndex <= previousNodeIndex {
                return .failure(.invalidNodeOrder)
            }
            previousNodeIndex = node.nodeIndex

            switch node.kind {
            case .material:
                guard node.commandSource == nil,
                      node.commandTarget == nil,
                      let target = node.target else {
                    return .failure(.executionMismatch)
                }
                for binding in node.bindings {
                    guard binding.conditions == nil else {
                        return .failure(.executionMismatch)
                    }
                    switch binding.texture.kind {
                    case .framebuffer:
                        guard declarations[binding.texture] != nil else {
                            return .failure(.invalidAccess)
                        }
                        if firstWrites[binding.texture] == nil {
                            guard permitsFirstRead(binding.texture) else {
                                return .failure(.historyRequired)
                            }
                            historySeedTargets.insert(binding.texture)
                        }
                        firstReads[binding.texture] =
                            firstReads[binding.texture] ?? node.nodeIndex
                        lastReads[binding.texture] = node.nodeIndex
                    case .layerSource, .effectOutput:
                        guard binding.texture == effect.input else {
                            return .failure(.invalidAccess)
                        }
                    case .unresolved:
                        return .failure(.invalidAccess)
                    }
                }

                switch target.kind {
                case .framebuffer:
                    guard !composes, declarations[target] != nil else {
                        return .failure(.invalidAccess)
                    }
                    // A material can discard fragments. Untouched pixels
                    // of a private framebuffer still belong to the last committed frame.
                    if firstWrites[target] == nil, node.preservesUnwrittenPixels == true {
                        historySeedTargets.insert(target)
                    }
                    firstWrites[target] = firstWrites[target] ?? node.nodeIndex
                    lastWrites[target] = node.nodeIndex
                case .effectOutput:
                    guard target == effect.output else {
                        return .failure(.invalidAccess)
                    }
                    outputWriteCount += 1
                    outputComposeFlags.append(composes)
                case .layerSource, .unresolved:
                    return .failure(.invalidAccess)
                }
            case .copy, .swap:
                guard !composes,
                      node.target == nil,
                      node.bindings.isEmpty,
                      node.materialOrdinal == nil,
                      node.instancePassIndex == nil,
                      node.materialPath == nil,
                      node.materialPassID == nil,
                      let source = node.commandSource,
                      let target = node.commandTarget,
                      source != target,
                      declarations[source] != nil,
                      declarations[target] != nil else {
                    return .failure(.invalidAccess)
                }
                guard let sourceDescriptor = descriptors[source],
                      let targetDescriptor = descriptors[target],
                      sourceDescriptor.storageCompatible(with: targetDescriptor),
                      node.kind != .swap || sourceDescriptor == targetDescriptor else {
                    return .failure(.unsupportedTargetDescriptor)
                }
                if firstWrites[source] == nil {
                    guard permitsFirstRead(source) else {
                        return .failure(.historyRequired)
                    }
                    historySeedTargets.insert(source)
                }
                firstReads[source] = firstReads[source] ?? node.nodeIndex
                lastReads[source] = node.nodeIndex

                let commandKind: CommandKind
                if node.kind == .swap {
                    if firstWrites[target] == nil {
                        guard permitsFirstRead(target) else {
                            return .failure(.historyRequired)
                        }
                        historySeedTargets.insert(target)
                    }
                    firstReads[target] = firstReads[target] ?? node.nodeIndex
                    lastReads[target] = node.nodeIndex
                    firstWrites[source] = firstWrites[source] ?? node.nodeIndex
                    lastWrites[source] = node.nodeIndex
                    commandKind = .swap
                } else {
                    commandKind = .copy
                }
                firstWrites[target] = firstWrites[target] ?? node.nodeIndex
                lastWrites[target] = node.nodeIndex
                commands.append(.init(
                    nodeIndex: node.nodeIndex,
                    kind: commandKind,
                    source: source,
                    target: target
                ))
            case .unknownCommand:
                return .failure(.executionMismatch)
            }
        }

        guard outputWriteCount == outputComposeFlags.count,
              outputComposeFlags.last == false,
              outputComposeFlags.dropLast().allSatisfy({ $0 }) else {
            return .failure(.missingOutput)
        }
        var targets: [LogicalTarget] = []
        targets.reserveCapacity(graph.renderTargets.count)
        for target in graph.renderTargets {
            guard let firstWrite = firstWrites[target.texture],
                  let lastWrite = lastWrites[target.texture] else {
                return .failure(.unwrittenTarget)
            }
            guard let descriptor = descriptors[target.texture] else {
                return .failure(.unsupportedTargetDescriptor)
            }
            var lifetime = Lifetime(
                firstWriteNodeIndex: firstWrite,
                lastWriteNodeIndex: lastWrite,
                firstReadNodeIndex: firstReads[target.texture],
                lastReadNodeIndex: lastReads[target.texture]
            )
            lifetime.requiresHistorySeed = historySeedTargets.contains(target.texture)
            targets.append(.init(
                identity: target.texture,
                extent: descriptor.extent,
                format: descriptor.format,
                addressMode: descriptor.addressMode,
                isUnique: descriptor.isUnique,
                lifetime: lifetime,
                initialClear: descriptor.initialClear
            ))
        }

        return .success(Self(
            layerID: graph.layerID,
            input: effect.input,
            output: effect.output,
            inputRole: inputRole,
            inputExtent: PixelExtent(width: inputWidth, height: inputHeight),
            scaledFramebufferBase: declaredFramebufferBase,
            backbufferFormat: backbufferFormat,
            logicalTargets: targets,
            commands: commands
        ))
    }

    /// Shared two-target feedback primitive: one history-seeded target feeds
    /// a first state update, the second update writes back to the seed target,
    /// and a material combines that state with the input before any post-processing.
    /// Names, paths and effect identities never participate in admission.
    static func boundedFeedbackHistoryProfile(
        in graph: Graph
    ) -> FeedbackHistoryProfile? {
        var descriptors: [Graph.TextureIdentity: TargetDescriptor] = [:]
        for target in graph.renderTargets {
            guard let descriptor = targetDescriptor(
                target,
                inputWidth: 1,
                inputHeight: 1
            ), descriptors.updateValue(
                descriptor,
                forKey: target.texture
            ) == nil else { return nil }
        }
        // A small class of authored accumulation effects uses a unique
        // history seed, a raw RGBA state target, then a copy back into the
        // seed before a terminal passthrough. Its descriptors intentionally
        // differ in uniqueness, so it must be admitted before the older
        // two-material ping-pong profile below.
        if let profile = boundedFeedbackHistoryCopyProfile(
            graph: graph,
            descriptors: descriptors
        ) {
            return profile
        }
        return boundedFeedbackHistoryProfile(
            graph: graph,
            descriptors: descriptors
        )
    }

    private static func boundedFeedbackHistoryCopyProfile(
        graph: Graph,
        descriptors: [Graph.TextureIdentity: TargetDescriptor]
    ) -> FeedbackHistoryProfile? {
        guard graph.blockers.isEmpty,
              graph.effects.count == 1,
              graph.renderTargets.count == 2,
              graph.nodes.count == 3,
              let effect = graph.effects.first,
              effect.nodeIndices == graph.nodes.map(\.nodeIndex),
              graph.finalOutput == effect.output,
              graph.renderTargets.allSatisfy({
                  validTargetIdentity($0.texture, effect: effect.key, layerID: graph.layerID)
              }),
              authoredCommandStorageDescriptorsAreCompatible(in: graph)
        else { return nil }

        let nodes = graph.nodes.sorted { $0.nodeIndex < $1.nodeIndex }
        guard nodes.map(\.nodeIndex) == graph.nodes.map(\.nodeIndex),
              Set(nodes.map(\.nodeIndex)).count == nodes.count,
              nodes[0].kind == .material,
              nodes[1].kind == .copy,
              nodes[2].kind == .material,
              nodes.allSatisfy({
                  $0.effect == effect.key
                      && $0.conditions == nil
                      && $0.bindings.allSatisfy { $0.conditions == nil }
                      && Set($0.bindings.map(\.slot)).count == $0.bindings.count
                      && ($0.compose == nil || $0.compose == .bool(false))
              }),
              let seed = nodes[0].bindings.first(where: {
                  $0.texture.kind == .framebuffer
              })?.texture,
              let state = nodes[0].target,
              let source = nodes[1].commandSource,
              let copied = nodes[1].commandTarget,
              let terminalInput = nodes[2].bindings.first?.texture,
              nodes[1].bindings.isEmpty,
              nodes[1].target == nil,
              nodes[1].materialOrdinal == nil,
              nodes[1].instancePassIndex == nil,
              nodes[1].materialPath == nil,
              nodes[1].materialPassID == nil,
              source == state,
              copied == seed,
              terminalInput == state,
              nodes[2].target == effect.output,
              nodes[0].bindings.count == 2,
              nodes[0].bindings.contains(where: {
                  $0.texture == effect.input
              }),
              nodes[2].bindings.count == 1,
              seed != state,
              descriptors[seed]?.format == .rgbaBackbuffer,
              descriptors[state]?.format == .rgbaBackbuffer,
              descriptors[seed]?.extent == descriptors[state]?.extent,
              descriptors[seed]?.addressMode == descriptors[state]?.addressMode,
              descriptors[seed]?.initialClear == nil,
              descriptors[state]?.initialClear == nil,
              descriptors[seed]?.isUnique == true,
              descriptors[state]?.isUnique == false
        else { return nil }
        return .init(seedTargets: [seed], stateTargets: [state])
    }

    private static func boundedFeedbackHistoryProfile(
        graph: Graph,
        descriptors: [Graph.TextureIdentity: TargetDescriptor]
    ) -> FeedbackHistoryProfile? {
        guard graph.blockers.isEmpty,
              graph.effects.count == 1,
              graph.nodes.count >= 3,
              let effect = graph.effects.first else { return nil }
        let nodes = graph.nodes.sorted { $0.nodeIndex < $1.nodeIndex }
        guard let state = nodes[0].target, let seed = nodes[1].target, state != seed,
              let descriptor = descriptors[state], descriptor == descriptors[seed],
              descriptor.format == .rgba8888, !descriptor.isUnique, descriptor.initialClear == nil
        else { return nil }
        let targets: Set = [state, seed]
        let pair = graph.renderTargets.filter { targets.contains($0.texture) }
        guard pair.count == 2, authoredTargetDescriptorsAreEquivalent(pair),
              targets.allSatisfy({ validTargetIdentity($0, effect: effect.key, layerID: graph.layerID) })
        else { return nil }
        guard nodes.allSatisfy({
            $0.kind == .material
                && $0.effect == effect.key
                && $0.conditions == nil
                && $0.commandSource == nil
                && $0.commandTarget == nil
                && ($0.compose == nil || $0.compose == .bool(false))
                && $0.bindings.allSatisfy({ $0.conditions == nil })
        }), nodes[0].bindings.map(\.texture) == [seed],
          nodes[1].bindings.map(\.texture) == [state],
          nodes[2].bindings.count == 2,
          Set(nodes[2].bindings.map(\.texture)) == [seed, effect.input],
          nodes.last?.target == effect.output else { return nil }
        // A downstream color pass cannot overwrite a retained state texture.
        for index in 2..<nodes.count {
            guard let target = nodes[index].target, !targets.contains(target),
                  index == 2 || nodes[index].bindings.contains(where: { $0.texture == nodes[index - 1].target })
            else { return nil }
        }
        return .init(seedTargets: [seed], stateTargets: targets)
    }

}

import Foundation
import Metal

nonisolated struct SceneTextureAtlasConditions {
    let bindings: [UInt32: SceneTexContainer.Condition]

    init(_ variants: [SceneTexContainer.ConditionalVariant]) {
        bindings = Dictionary(uniqueKeysWithValues: variants.map { ($0.id, $0.condition) })
    }

    func selection(matching matches: (SceneTexContainer.Condition) -> Bool) -> Set<UInt32> {
        Set(bindings.compactMap { id, condition in matches(condition) ? id : nil })
    }
}

/// Scene/device assets prepared before the first frame. The catalog exclusively
/// owns animated asset providers; frame publication remains the registry's job.
nonisolated final class SceneMaterialAssetTextureCatalog {
    nonisolated struct ConditionalAsset {
        let input: SceneResourceView.FileInput
        let conditions: SceneTextureAtlasConditions
        let selection: Set<UInt32>
        var identities: Set<SceneAssetTextureIdentity> = []
    }

    nonisolated fileprivate struct AnimatedDefinition {
        let identity: SceneAssetTextureIdentity
        let base: SceneTextureCandidate
        let frames: [SceneTexContainer.SpriteFrame]
        let mixedDurations: [Double]
        let duration: Double

        init(identity: SceneAssetTextureIdentity, asset: SceneAnimatedTextureCandidate) {
            self.identity = identity
            base = asset.candidate
            frames = asset.frames
            // A Float has at most 24 significant bits. Up to 65,536 equal
            // authored frames give exact Double boundaries. Do not extend
            // this to the Double 1/60 fallback or mixed authored durations.
            if let first = frames.first?.duration, first > 0, first.isFinite,
               frames.count <= SceneTexContainerReader.maximumSpriteFrameCount,
               frames.allSatisfy({ $0.duration == first }) {
                duration = Double(first) * Double(frames.count)
                mixedDurations = []
            } else {
                mixedDurations = frames.map { $0.duration > 0 ? Double($0.duration) : 1.0 / 60.0 }
                duration = mixedDurations.reduce(0, +)
            }
        }

        func frameIndex(at sceneTime: TimeInterval) -> Int? {
            guard sceneTime.isFinite, duration.isFinite, duration > 0 else { return nil }
            var remaining = sceneTime.truncatingRemainder(dividingBy: duration)
            if remaining < 0 { remaining += duration }
            if mixedDurations.isEmpty {
                // Division may round just below an exact boundary up to it.
                let step = Double(frames[0].duration)
                let index = Int(remaining / step)
                return min(remaining < Double(index) * step ? index - 1 : index, frames.count - 1)
            }
            for (index, step) in mixedDurations.enumerated() {
                if remaining < step { return index }
                remaining -= step
            }
            return frames.indices.last
        }
    }

    /// Per-runtime/surface playback state created from immutable launch facts.
    /// It emits typed provider values only; the frame registry owns publication.
    nonisolated final class FrameProvider {
        nonisolated private struct Cursor {
            let frameIndex: Int
            let contentGeneration: UInt64
        }

        private let catalog: SceneMaterialAssetTextureCatalog
        private var cursors: [SceneAssetTextureIdentity: Cursor] = [:]
        private var frameCursorBaseline: [SceneAssetTextureIdentity: Cursor]?

        fileprivate init(catalog: SceneMaterialAssetTextureCatalog) {
            self.catalog = catalog
        }

        func states(sceneTime: TimeInterval) -> [
            SceneAssetTextureIdentity: SceneTextureProviderState
        ] {
            // Direct provider callers historically advance one observation at a
            // time. Product callers explicitly resolve this frame at the host
            // submission barrier; preserve the former behavior for the latter
            // only when an earlier frame was not resolved.
            let definitions = catalog.animatedDefinitions
            guard !definitions.isEmpty else { return catalog.staticStates }
            if frameCursorBaseline != nil { commitFrame() }
            frameCursorBaseline = cursors
            var result = catalog.staticStates
            for definition in definitions {
                result[definition.identity] = state(definition, sceneTime: sceneTime)
            }
            return result
        }

        func commitFrame() {
            frameCursorBaseline = nil
        }

        func discardFrame() {
            guard let frameCursorBaseline else { return }
            cursors = frameCursorBaseline
            self.frameCursorBaseline = nil
        }

        private func state(
            _ definition: AnimatedDefinition,
            sceneTime: TimeInterval
        ) -> SceneTextureProviderState {
            guard let frameIndex = definition.frameIndex(at: sceneTime) else { return .unavailable }
            let previous = cursors[definition.identity]
            let contentGeneration: UInt64
            if previous?.frameIndex == frameIndex {
                contentGeneration = previous!.contentGeneration
            } else {
                let next = (previous?.contentGeneration ?? 0)
                    .addingReportingOverflow(1)
                guard !next.overflow else { return .unavailable }
                contentGeneration = next.partialValue
                cursors[definition.identity] = .init(
                    frameIndex: frameIndex,
                    contentGeneration: contentGeneration
                )
            }
            let frame = definition.frames[frameIndex]
            let base = definition.base
            let candidate = SceneTextureCandidate(
                texture: definition.base.texture,
                identity: base.identity,
                generation: base.generation,
                purpose: base.purpose,
                content: base.content,
                physicalSize: base.physicalSize,
                mappedSize: base.mappedSize,
                uvTransform: .init(
                    origin: frame.origin,
                    xAxis: frame.xAxis,
                    yAxis: frame.yAxis
                ),
                isSpriteSheet: true,
                sampling: base.sampling,
                authoredFormat: base.authoredFormat
            )
            let publication = SceneTextureProviderPublication(
                requestIdentity: .asset(definition.identity),
                candidate: candidate,
                contentGeneration: contentGeneration
            )
            return publication.isComplete ? .ready(publication) : .unavailable
        }
    }

    private var staticStates: [SceneAssetTextureIdentity: SceneTextureProviderState]
    private var conditionalAssets: [SceneTextureLoader.SourceKey: ConditionalAsset]
    private var preparedSourceIdentities: Set<SceneTextureLoader.SourceKey>
    let modelAlbedoSurvivesShadowToggle: Bool
    private let animatedDefinitions: [AnimatedDefinition]
    private(set) var videoDeclarations: [SceneAssetTextureIdentity: SceneTextureLoader.VideoSourceDeclaration]
    let launchFormatFacts: [String: Int]
    private let launchStatesByIdentity: [
        SceneAssetTextureIdentity: SceneAssetTextureLaunchState
    ]

    static func captureTEXFormat(
        named path: SceneVFSAssetPath, resolver: SceneTexturePathResolver,
        checkCancellation: (() throws -> Void)?
    ) -> SceneTexturePathResolver.CapturedFormat? {
        guard let input = resolver.resolveTextureFile(named: path.value),
              input.pathExtension.lowercased() == "tex",
              case let .resource(handle) = input,
              let prefix = try? handle.readPrefixSnapshot(
                upToCount: SceneTexContainerReader.formatHeaderByteCount, checkCancellation: checkCancellation),
              let raw = SceneTexContainerReader.rawFormat(inHeader: prefix.data),
              SceneShaderTextureFormat(rawValue: raw) != nil else { return nil }
        return .init(input: input, identity: prefix.identity, rawFormat: raw)
    }

    init(
        demands: Set<SceneAssetTextureIdentity>,
        resourceView: SceneResourceView,
        descriptor: SceneRenderDescriptor,
        conditionalDemands: Set<SceneAssetTextureIdentity> = [],
        modelAlbedo: (assets: Set<SceneAssetTextureIdentity>, shadowConstrained: Set<SceneAssetTextureIdentity>,
                      selection: SceneOrdinaryImageMipSelection?,
                      retainedReason: SceneTextureUse.Reason)? = nil,
        capturedSourceFormats: [SceneVFSAssetPath: SceneTexturePathResolver.CapturedFormat] = [:],
        matchesCondition: (SceneTexContainer.Condition) -> Bool = { _ in false },
        textureUploadCommandQueue: SceneTextureUploadCommandQueue = .init(),
        textureDecodeCacheBudget: SceneTextureDecodeCacheBudget = .init(
            maximumBytes: 1_024 * 1_024 * 1_024
        ),
        device: MTLDevice,
        collectsSourceIdentities: Bool = false,
        checkCancellation: (() throws -> Void)? = nil
    ) throws {
        let resolver = SceneTexturePathResolver(
            resourceView: resourceView,
            descriptor: descriptor
        )
        let loader = SceneTextureLoader(
            uploadCommandQueue: textureUploadCommandQueue,
            decodeCacheBudget: textureDecodeCacheBudget
        )
        var sourceIdentities: Set<SceneTextureLoader.SourceKey> = []
        var loaded: [SceneAssetTextureIdentity: SceneTextureProviderState] = [:]
        var conditionals: [SceneTextureLoader.SourceKey: ConditionalAsset] = [:]
        var conditionalCandidates: [SceneTextureLoader.SourceKey: [SceneTextureLoadPurpose: SceneTextureCandidate]] = [:]
        var animated: [AnimatedDefinition] = []
        var videos: [SceneAssetTextureIdentity: SceneTextureLoader.VideoSourceDeclaration] = [:]
        var launchStates: [
            SceneAssetTextureIdentity: SceneAssetTextureLaunchState
        ] = [:]
        var sourceCohort: (input: SceneResourceView.FileInput, source: SceneTextureLoader.SourceKey?,
            tex: SceneTextureLoader.PreparedTexSource?, direct: SceneTextureLoader.PreparedDirectImageSource?)?
        let orderedDemands = demands.sorted(by: Self.less)
        var albedoSources: [SceneAssetTextureIdentity: (input: SceneResourceView.FileInput,
                                                        source: SceneTextureLoader.SourceKey)] = [:]
        var originalAlbedoSources: Set<SceneTextureLoader.SourceKey> = []
        var releasedShadowSources: Set<SceneTextureLoader.SourceKey> = []
        if let modelAlbedo, modelAlbedo.selection != nil {
            let tracksShadowSources = !modelAlbedo.shadowConstrained.isEmpty
            if tracksShadowSources || (!modelAlbedo.assets.isEmpty && orderedDemands.contains(where: {
               $0.purpose == .straightAlbedo && !modelAlbedo.assets.contains($0)
            })) {
                var stillExactSources: Set<SceneTextureLoader.SourceKey> = []
                for identity in orderedDemands where identity.purpose == .straightAlbedo {
                    try checkCancellation?()
                    let captured = capturedSourceFormats[identity.path]
                    guard let input = captured?.input ?? resolver.resolveTextureFile(named: identity.path.value),
                          input.pathExtension.lowercased() == "tex",
                          let source = try captured?.identity ?? loader.sourceKey(for: input, checkCancellation: checkCancellation)
                    else { continue }
                    albedoSources[identity] = (input, source)
                    guard !modelAlbedo.assets.contains(identity) else { continue }
                    originalAlbedoSources.insert(source)
                    if tracksShadowSources {
                        if modelAlbedo.shadowConstrained.contains(identity) { releasedShadowSources.insert(source) }
                        else { stillExactSources.insert(source) }
                    }
                }
                releasedShadowSources.subtract(stillExactSources)
            }
        }
        var modelAlbedoSurvivesShadowToggle = true
        for identity in orderedDemands {
            try checkCancellation?()
            let captured = capturedSourceFormats[identity.path]
            let preparedAlbedo = albedoSources[identity]
            guard let url = preparedAlbedo?.input ?? captured?.input
                ?? resolver.resolveTextureFile(named: identity.path.value) else {
                loaded[identity] = .absent
                launchStates[identity] = .absent
                continue
            }
            let knownSource = preparedAlbedo?.source ?? captured?.identity
            if sourceCohort?.input != url || (knownSource != nil && sourceCohort?.source != knownSource) {
                if let knownSource {
                    do {
                        sourceCohort = (url, knownSource, try loader.prepareTexSource(
                            from: url, capturedSource: knownSource, checkCancellation: checkCancellation), nil)
                    } catch SceneResourceView.ReadError.sourceChanged where captured != nil {
                        loaded[identity] = .unavailable
                        launchStates[identity] = .unavailable
                        continue
                    }
                } else {
                    let tex = try loader.prepareTexSource(from: url, checkCancellation: checkCancellation)
                    let direct = try loader.prepareDirectImageSource(from: url, checkCancellation: checkCancellation)
                    sourceCohort = (url, tex?.source ?? direct?.source, tex, direct)
                }
            }
            let prepared = sourceCohort?.tex
            if collectsSourceIdentities, let source = prepared?.source ?? sourceCohort?.direct?.source {
                sourceIdentities.insert(source)
            }
            let container = prepared?.container
            if let prepared, let container,
               let declaration = try loader.videoSourceDeclaration(from: prepared, checkCancellation: checkCancellation) {
                let content: SceneTextureContent? = switch identity.purpose {
                case .premultipliedColor: .color(.resolved(.premultipliedAlpha))
                case .straightAlbedo: .color(.resolved(.opaque))
                case .preservedChannels: .data
                default: nil
                }
                guard let content,
                      !container.isVolume, !container.isAnimated,
                      container.spriteFrames.isEmpty,
                      container.imageCount == 1, container.mips.count == 1 else {
                    loaded[identity] = .unavailable
                    launchStates[identity] = .unavailable
                    continue
                }
                videos[identity] = declaration
                loaded[identity] = .pending
                launchStates[identity] = .preparedVideo(content)
                continue
            }
            if let prepared, let container,
               container.isAnimated || !container.spriteFrames.isEmpty
                    || container.imageCount != 1 {
                switch try loader.loadAnimatedMaterialCandidate(
                    from: prepared,
                    purpose: identity.purpose,
                    device: device, checkCancellation: checkCancellation
                ) {
                case .invalidFrameMetadata:
                    loaded[identity] = .unavailable
                    launchStates[identity] = .effectLocalUnavailable(.animatedFrameMetadataInvalid)
                case let .failed(failure):
                    try failure.rethrowResourceReadFailure()
                    loaded[identity] = .unavailable
                    launchStates[identity] = .unavailable
                case let .loaded(asset):
                    guard asset.candidate.purpose == identity.purpose else {
                        loaded[identity] = .unavailable
                        launchStates[identity] = .unavailable
                        continue
                    }
                    animated.append(.init(identity: identity, asset: asset))
                    launchStates[identity] = .ready(asset.candidate.content)
                }
                continue
            }
            let conditional: ConditionalAsset?
            if let prepared, let variants = container?.conditionalVariants, !variants.isEmpty,
               conditionalDemands.contains(identity) {
                if let existing = conditionals[prepared.source] {
                    conditional = existing
                } else {
                    let conditions = SceneTextureAtlasConditions(variants)
                    conditional = .init(input: url, conditions: conditions,
                        selection: conditions.selection(matching: matchesCondition))
                }
            } else {
                conditional = nil
            }
            let ordinaryModel = modelAlbedo.flatMap { policy in
                prepared != nil && container?.conditionalVariants.isEmpty != false && policy.assets.contains(identity)
                    ? policy : nil
            }
            let outcome: SceneTextureCandidateLoadOutcome
            if let prepared, let reused = conditionalCandidates[prepared.source]?[identity.purpose],
               conditional != nil {
                outcome = .loaded(reused)
            } else if let prepared {
                let selection = originalAlbedoSources.contains(prepared.source) ? nil : ordinaryModel?.selection
                if modelAlbedoSurvivesShadowToggle, !releasedShadowSources.isEmpty,
                   identity.purpose == .straightAlbedo, container?.conditionalVariants.isEmpty != false,
                   let selectionWithShadowsOff = modelAlbedo?.selection, releasedShadowSources.remove(prepared.source) != nil,
                   loader.canSelectOrdinaryMip(from: prepared, selection: selectionWithShadowsOff, device: device) {
                    modelAlbedoSurvivesShadowToggle = false
                }
                outcome = try loader.loadCandidate(from: prepared, purpose: identity.purpose,
                    device: device, conditionalVariantIDs: conditional?.selection,
                    mipSelection: selection, checkCancellation: checkCancellation)
            } else if let direct = sourceCohort?.direct {
                outcome = try loader.loadCandidate(from: direct, purpose: identity.purpose,
                    device: device, checkCancellation: checkCancellation)
            } else {
                outcome = .failed(.decodeFailed("texture source unavailable: \(url.lastPathComponent)"))
            }
            switch outcome {
            case let .failed(failure):
                try failure.rethrowResourceReadFailure()
                loaded[identity] = .unavailable
                launchStates[identity] = .unavailable
            case .loaded(var candidate):
                if let ordinaryModel, candidate.ordinaryMipReason == nil, candidate.physicalSize == candidate.mappedSize {
                    candidate.ordinaryMipReason = ordinaryModel.retainedReason
                }
                let request = SceneFrameTextureIdentity.asset(identity)
                let publication = SceneTextureProviderPublication(
                    requestIdentity: request,
                    candidate: candidate,
                    contentGeneration: 1
                )
                guard candidate.purpose == identity.purpose,
                      publication.isComplete else {
                    loaded[identity] = .unavailable
                    launchStates[identity] = .unavailable
                    continue
                }
                loaded[identity] = .ready(publication)
                launchStates[identity] = .ready(candidate.content)
                if let prepared, var conditional {
                    conditional.identities.insert(identity)
                    conditionals[prepared.source] = conditional
                    conditionalCandidates[prepared.source, default: [:]][identity.purpose] = candidate
                }
            }
        }
        staticStates = loaded
        conditionalAssets = conditionals
        preparedSourceIdentities = sourceIdentities
        self.modelAlbedoSurvivesShadowToggle = modelAlbedoSurvivesShadowToggle
        // The cold walk already visits demands in deterministic token order.
        animatedDefinitions = animated
        videoDeclarations = videos
        launchStatesByIdentity = launchStates
        launchFormatFacts = Self.formatFacts(states: loaded, animated: animated, videos: videos.keys)
    }

    func releaseVideoPayloads(for identities: some Sequence<SceneAssetTextureIdentity>) {
        // Launch preparation publishes the catalog once; surface installation
        // on the main actor is the only writer. Frame providers never read it.
        for identity in identities {
            if let video = videoDeclarations[identity], video.payload != nil {
                videoDeclarations[identity] = video.withoutPayload
            }
        }
    }

    /// Transfer the exact-source handoff before sharing this catalog with workers.
    func takePreparedSourceIdentities() -> Set<SceneTextureLoader.SourceKey> {
        let sources = preparedSourceIdentities
        preparedSourceIdentities = []
        return sources
    }

    func makeFrameProvider() -> FrameProvider {
        FrameProvider(catalog: self)
    }

    func takeConditionalAssets() -> [SceneTextureLoader.SourceKey: ConditionalAsset] {
        let assets = conditionalAssets
        conditionalAssets = [:]
        return assets
    }

    func replaceConditionalAssets(_ updates: [SceneAssetTextureIdentity: SceneTextureProviderState]) {
        for (identity, state) in updates { staticStates[identity] = state }
    }

    var reportLines: [String] {
        var ready = 0
        var absent = 0
        var pending = 0
        var unavailable = 0
        for state in launchStatesByIdentity.values {
            switch state {
            case .ready: ready += 1
            case .absent: absent += 1
            case .pending, .preparedVideo: pending += 1
            case .unavailable, .effectLocalUnavailable: unavailable += 1
            }
        }
        return [
            "resolved material asset catalog: schema=r4-frame-assets-v1"
                + " demands=\(launchStatesByIdentity.count)"
                + " ready=\(ready) absent=\(absent)"
                + " pending=\(pending) unavailable=\(unavailable)"
        ]
    }

    /// Ready values are the official 0...12 format enum. -1 is proven absent;
    /// -2 is present but not safely attributable to an authored TEX format.
    private static func formatFacts(
        states: [SceneAssetTextureIdentity: SceneTextureProviderState],
        animated: [AnimatedDefinition],
        videos: Dictionary<SceneAssetTextureIdentity, SceneTextureLoader.VideoSourceDeclaration>.Keys
    ) -> [String: Int] {
        var values = Dictionary(uniqueKeysWithValues: states.map { identity, state in
            let value: Int
            switch state {
            case let .ready(publication):
                guard let format = publication.candidate.authoredFormat else {
                    return (identity.reportToken, -2)
                }
                value = format.macroValue
            case .absent:
                value = -1
            case .pending, .unavailable:
                value = -2
            }
            return (identity.reportToken, value)
        })
        for definition in animated {
            values[definition.identity.reportToken] = definition.base.authoredFormat?.macroValue ?? -2
        }
        for identity in videos {
            values[identity.reportToken] = SceneShaderTextureFormat.rgba8888.macroValue
        }
        return values
    }

    var launchStates: [SceneAssetTextureIdentity: SceneAssetTextureLaunchState] {
        launchStatesByIdentity
    }

    private nonisolated static func less(
        _ lhs: SceneAssetTextureIdentity,
        _ rhs: SceneAssetTextureIdentity
    ) -> Bool {
        lhs.reportToken < rhs.reportToken
    }
}

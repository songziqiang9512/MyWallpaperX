import Metal

/// One frame-local base source selected from an authored material slot. A
/// provider resource remains its own atom; it is not republished as layerSource.
nonisolated struct SceneBaseMaterialTextureSource {
    let texture: MTLTexture
    let candidate: SceneTextureCandidate?
    let usesSystemProvider: Bool
    let usesUserPropertyProvider: Bool
    let usesAuthoredLayerColor: Bool
    let rejectedProviderReason: String?
    var spriteFrame: SceneBaseImageTextureSample? = nil
}

nonisolated enum SceneBaseMaterialTextureResolution {
    case ready(SceneTextureCandidate)
    case authoredFallback
    case rejected(reasonCode: String)
}

nonisolated enum SceneBaseMaterialTextureSelection {
    case source(SceneBaseMaterialTextureSource)
    case missing
    case pendingAuthoredVideo(rejectedProviderReason: String?)
    case rejected(reasonCode: String)

    var source: SceneBaseMaterialTextureSource? {
        guard case let .source(value) = self else { return nil }
        return value
    }

    var rejectedProviderReason: String? {
        switch self {
        case let .source(value): value.rejectedProviderReason
        case .missing: nil
        case let .pendingAuthoredVideo(reason): reason
        case let .rejected(reasonCode): reasonCode
        }
    }

    var hasPendingAuthoredVideo: Bool {
        if case .pendingAuthoredVideo = self { return true }
        return false
    }
}

nonisolated enum SceneBaseMaterialTextureResolver {
    private static func resolveNamed(
        _ reference: SceneNamedTextureReference, registry: SceneFrameTextureRegistry,
        sourceIsReady: () -> Bool
    ) -> SceneBaseMaterialTextureResolution {
        guard sourceIsReady(), let candidate = registry.completeNamedLayerTargetResource(
            reference: reference, frameEpoch: registry.frameEpoch
        )?.publication.candidate,
              case .color(.resolved) = candidate.content
        else { return .rejected(reasonCode: "base-material-named-unavailable") }
        return .ready(candidate)
    }

    static func resolveFallback(
        binding: SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding,
        registry: SceneFrameTextureRegistry,
        namedSourceIsReady: @autoclosure () -> Bool = true
    ) -> SceneBaseMaterialTextureResolution {
        if case let .named(reference) = binding.fallback {
            return resolveNamed(reference, registry: registry, sourceIsReady: namedSourceIsReady)
        }
        guard let asset = binding.fallbackAsset else { return .authoredFallback }
        let identity = SceneFrameTextureIdentity.asset(asset)
        let prefix = binding.provider.diagnosticPrefix + "-fallback"
        guard let status = registry.lookup(identity) else {
            return .rejected(reasonCode: "\(prefix)-registry-missing")
        }
        switch status {
        case let .ready(resource):
            let publication = resource.publication
            let candidate = publication.candidate
            let isAsset: Bool
            switch candidate.identity {
            case .file, .package, .builtIn: isAsset = true
            case let .provider(.videoAsset(candidateAsset, _, epoch)):
                isAsset = candidateAsset == asset && epoch > 0
            case .provider: isAsset = false
            }
            guard publication.requestIdentity == identity,
                  publication.isComplete, isAsset,
                  SceneBaseImageTextureCandidateResolver.sample(
                    candidate: candidate, sourceTexture: candidate.texture
                  ) != nil else {
                return .rejected(reasonCode: "\(prefix)-publication-invalid")
            }
            return .ready(candidate)
        case .incomplete:
            return .rejected(reasonCode: "\(prefix)-publication-incomplete")
        case .absent: return .rejected(reasonCode: "\(prefix)-absent")
        case .pending: return .rejected(reasonCode: "\(prefix)-pending")
        case .unavailable: return .rejected(reasonCode: "\(prefix)-unavailable")
        }
    }

    static func resolve(
        binding: SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding,
        registry: SceneFrameTextureRegistry,
        namedSourceIsReady: @autoclosure () -> Bool = true
    ) -> SceneBaseMaterialTextureResolution {
        if case let .named(reference) = binding.provider {
            return resolveNamed(reference, registry: registry, sourceIsReady: namedSourceIsReady)
        }
        let identity = binding.provider.frameIdentity
        let prefix = binding.provider.diagnosticPrefix
        guard let status = registry.lookup(identity) else {
            return .rejected(reasonCode: "\(prefix)-registry-missing")
        }
        switch status {
        case let .ready(resource):
            let publication = resource.publication
            let candidate = publication.candidate
            guard publication.requestIdentity == identity,
                  publication.isComplete,
                  binding.provider.accepts(candidate),
                  SceneBaseImageTextureCandidateResolver.sample(
                    candidate: candidate,
                    sourceTexture: candidate.texture
                  ) != nil else {
                return .rejected(
                    reasonCode: "\(prefix)-publication-invalid"
                )
            }
            return .ready(candidate)
        case .incomplete:
            return .rejected(reasonCode: "\(prefix)-publication-incomplete")
        case .absent, .pending:
            return .authoredFallback
        case .unavailable:
            return binding.provider.isSystemProvider
                ? .authoredFallback
                : .rejected(reasonCode: "\(prefix)-unavailable")
        }
    }
}

nonisolated private extension SceneBaseImageTextureSnapshot {
    func hasCompletedMaterialSource(for layerID: Int) -> Bool {
        if case .provider(.materialSource) = explicitLayerSources[layerID]?.candidate.identity { return true }
        return false
    }
}

nonisolated extension SceneMetalRenderer {
    func baseMaterialTextureSelection(
        for layer: SceneRenderDescriptor.Layer,
        imageTextures: SceneBaseImageTextureSnapshot,
        readyProviderUsesAuthoredLayerColor: Bool = false
    ) -> SceneBaseMaterialTextureSelection {
        // The completed shader has already sampled its inputs, including any slot-zero override.
        guard let binding = baseMaterialProviderBindings.baseMaterialBindings[layer.id],
              !imageTextures.hasCompletedMaterialSource(for: layer.id) else {
            guard let fallbackTexture = imageTextures[layer.id] else {
                return imageTextures.initialVideoReadiness?[layer.id] == .pending
                    ? .pendingAuthoredVideo(rejectedProviderReason: nil) : .missing
            }
            return .source(
                SceneBaseMaterialTextureSource(
                    texture: fallbackTexture,
                    candidate: imageTextures.candidate(for: layer.id, matching: fallbackTexture),
                    usesSystemProvider: false,
                    usesUserPropertyProvider: false,
                    usesAuthoredLayerColor: true,
                    rejectedProviderReason: nil,
                    spriteFrame: imageTextures.spriteFrames[layer.id]
                )
            )
        }
        switch SceneBaseMaterialTextureResolver.resolve(
            binding: binding,
            registry: textureRegistry, namedSourceIsReady: namedBaseMaterialSourceIsReady(layer.id)
        ) {
        case let .ready(candidate):
            let usesReplacement = binding.provider.userPropertyIdentity != nil
                || binding.provider.isSystemProvider
            return .source(SceneBaseMaterialTextureSource(
                texture: candidate.texture,
                candidate: candidate,
                usesSystemProvider: binding.provider.isSystemProvider,
                usesUserPropertyProvider:
                    binding.provider.userPropertyIdentity != nil,
                // A solid's static color belongs to its authored placeholder.
                // Ready file and system providers share the existing dynamic
                // color policy; reset still selects the authored color below.
                usesAuthoredLayerColor:
                    usesReplacement && (layer.contentKind == "solid" || binding.provider.isSystemProvider)
                        ? readyProviderUsesAuthoredLayerColor : true,
                rejectedProviderReason: nil
            ))
        case .authoredFallback:
            return authoredBaseMaterialFallback(
                for: layer, binding: binding, imageTextures: imageTextures,
                readyProviderUsesAuthoredLayerColor: readyProviderUsesAuthoredLayerColor
            )
        case let .rejected(reasonCode):
            if case .named = binding.provider {
                return missingNamedBaseMaterial(binding, imageTextures: imageTextures, reasonCode: reasonCode)
            }
            // Reject only the unsafe provider replacement. The authored
            // placeholder remains the safe previous-current for this slot.
            return authoredBaseMaterialFallback(
                for: layer, binding: binding, imageTextures: imageTextures,
                rejectedProviderReason: reasonCode,
                readyProviderUsesAuthoredLayerColor: readyProviderUsesAuthoredLayerColor
            )
        }
    }

    private func authoredBaseMaterialFallback(
        for layer: SceneRenderDescriptor.Layer,
        binding: SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding,
        imageTextures: SceneBaseImageTextureSnapshot,
        rejectedProviderReason: String? = nil,
        readyProviderUsesAuthoredLayerColor: Bool
    ) -> SceneBaseMaterialTextureSelection {
        let texture: MTLTexture
        let candidate: SceneTextureCandidate?
        let usesAuthoredLayerColor: Bool
        switch SceneBaseMaterialTextureResolver.resolveFallback(
            binding: binding, registry: textureRegistry, namedSourceIsReady: namedBaseMaterialSourceIsReady(layer.id)
        ) {
        case let .ready(asset):
            texture = asset.texture
            candidate = asset
            // A live material source has the same tint role whether selected
            // directly or through an authored fallback. Static fallback pixels
            // remain part of the authored placeholder's original color role.
            if binding.namedSource == nil, case .provider = asset.identity,
               layer.contentKind == "solid" || binding.provider.isSystemProvider {
                usesAuthoredLayerColor = readyProviderUsesAuthoredLayerColor
            } else {
                usesAuthoredLayerColor = true
            }
        case .authoredFallback:
            guard let fallback = imageTextures[layer.id] else {
                if imageTextures.initialVideoReadiness?[layer.id] == .pending {
                    return .pendingAuthoredVideo(rejectedProviderReason: rejectedProviderReason)
                }
                return rejectedProviderReason.map { .rejected(reasonCode: $0) } ?? .missing
            }
            texture = fallback
            candidate = imageTextures.candidate(for: layer.id, matching: fallback)
            usesAuthoredLayerColor = true
        case let .rejected(reasonCode):
            return missingNamedBaseMaterial(binding, imageTextures: imageTextures, reasonCode: reasonCode)
        }
        return .source(.init(texture: texture, candidate: candidate,
            usesSystemProvider: false, usesUserPropertyProvider: false,
            usesAuthoredLayerColor: usesAuthoredLayerColor,
            rejectedProviderReason: rejectedProviderReason,
            spriteFrame: candidate == nil ? imageTextures.spriteFrames[layer.id] : nil))
    }

    private func missingNamedBaseMaterial(
        _ binding: SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding,
        imageTextures: SceneBaseImageTextureSnapshot, reasonCode: String
    ) -> SceneBaseMaterialTextureSelection {
        if let reference = binding.namedSource {
            switch imageTextures.initialVideoReadiness?[reference.providerLayerID] {
            case .pending: return .pendingAuthoredVideo(rejectedProviderReason: nil)
            case .unavailable: return .missing
            default: break
            }
        }
        return .rejected(reasonCode: reasonCode)
    }

    private func namedBaseMaterialSourceIsReady(_ consumerID: Int) -> Bool {
        guard let provider = dependencyRuntime.plan.baseMaterialNamedSources[consumerID]?.providerLayerID else { return false }
        guard imageCompositor.resolvedMaterialRuntime?.sourceMaterialConsumer(
            layerID: provider, modelPath: layersByID[provider]?.imagePath) != nil else { return true }
        if case .provider(.materialSource) = textureRegistry.resource(for: .layerSource(provider))?.publication.candidate.identity {
            return true
        }
        return false
    }

    func baseMaterialTextureSource(
        for layer: SceneRenderDescriptor.Layer,
        imageTextures: SceneBaseImageTextureSnapshot,
        readyProviderUsesAuthoredLayerColor: Bool = false
    ) -> SceneBaseMaterialTextureSource? {
        baseMaterialTextureSelection(
            for: layer,
            imageTextures: imageTextures,
            readyProviderUsesAuthoredLayerColor: readyProviderUsesAuthoredLayerColor
        ).source
    }
}

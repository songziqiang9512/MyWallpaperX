@main
enum Harness {
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw NSError(domain: "SceneFrameTextureRegistryTests", code: 1)
        }
        let registry = SceneFrameTextureRegistry()
        let fallbackTexture = texture(device)
        let replacementFallbackTexture = texture(device)
        let propertyTexture = texture(device)
        let replacementPropertyTexture = texture(device)
        let systemTexture = texture(device)
        let replacementSystemTexture = texture(device)
        let namedTexture = texture(device)
        let dynamicTexture = texture(device)
        let replacementDynamicTexture = texture(device)
        let staleDynamicTexture = texture(device)
        let (graphLayerSource, currentResult) = currentAndPersistentCases(
            device: device,
            registry: registry,
            fallbackTexture: fallbackTexture,
            replacementFallbackTexture: replacementFallbackTexture,
            propertyTexture: propertyTexture,
            replacementPropertyTexture: replacementPropertyTexture,
            systemTexture: systemTexture,
            replacementSystemTexture: replacementSystemTexture,
            namedTexture: namedTexture,
            dynamicTexture: dynamicTexture,
            replacementDynamicTexture: replacementDynamicTexture,
            staleDynamicTexture: staleDynamicTexture
        )
        let publicationResult = typedPublicationCases(
            registry: registry,
            dynamicTexture: dynamicTexture,
            replacementDynamicTexture: replacementDynamicTexture,
            graphLayerSource: graphLayerSource
        )
        let lifecycleResult = videoAndRollbackCases(
            dynamicTexture: dynamicTexture,
            replacementDynamicTexture: replacementDynamicTexture,
            staleDynamicTexture: staleDynamicTexture
        )
        let directSampling = SceneTextureSampling.linearClamp
        let alphaChannelPriority = SceneTextureSampling(texFlags: 0x00080002)
        let programSamplerAdmissionIsBounded =
            directSampling.rawFlags == nil
            && directSampling.isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 0).isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 1).isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 2).isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 3).isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 2) == .linearClamp
            && SceneTextureSampling(texFlags: 4).isResolvedForMaterialProgram
            && alphaChannelPriority.rawFlags == 0x00080002
            && alphaChannelPriority == .linearClamp
            && alphaChannelPriority.isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 0x00A00002).isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 0x00F00000).isResolvedForMaterialProgram
            && !SceneTextureSampling(texFlags: 0x00080012).isResolvedForMaterialProgram
            && !SceneTextureSampling(texFlags: 0x00100008).isResolvedForMaterialProgram
            && !SceneTextureSampling(texFlags: 8).isResolvedForMaterialProgram
            && !SceneTextureSampling(texFlags: 16).isResolvedForMaterialProgram
            && SceneTextureSampling(texFlags: 8).rawFlags == 8
        var result: [String: Any] = [
            "propertyResetRetirement": propertyResetRetirementChecks(device),
            "maskedAuthorRetirement": maskedAuthorRetirementChecks(device),
            "systemAbsenceRetirement": systemAbsenceRetirementChecks(device),
            "environmentPublication": environmentPublication(device),
            "snapshotTableIsolated": snapshotTableIsolation(device),
            "programSamplerAdmissionIsBounded": programSamplerAdmissionIsBounded,
        ]
        result.merge(currentResult) { _, new in new }
        result.merge(publicationResult) { _, new in new }
        result.merge(lifecycleResult) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    static func snapshotTableIsolation(_ device: MTLDevice) -> Bool {
        let registry = SceneFrameTextureRegistry()
        let original = texture(device), replacement = texture(device)
        let id = SceneFrameTextureIdentity.layerSource(8)
        registry.beginFrame(layerSources: [8: original], explicitLayerSources: [8: publication(original, generation: 1)])
        registry.commitFramePublication()
        let submitted = registry.snapshot()
        do {
            registry.beginFrame(layerSources: [8: replacement], explicitLayerSources: [8: publication(replacement, generation: 2)])
            let staged = registry.snapshot()
            registry.set(.pending, for: id)
            guard case .pending? = registry.lookup(id), registry.texture(for: id) == nil,
                  staged.resource(for: id)?.publication.texture === replacement,
                  submitted.resource(for: id)?.publication.texture === original,
                  staged.frameEpoch != submitted.frameEpoch else { return false }
            registry.discardFramePublication()
            guard registry.lookup(id) == nil,
                  staged.resource(for: id)?.publication.texture === replacement else { return false }
            registry.beginFrame(layerSources: [8: original], explicitLayerSources: [8: publication(original, generation: 1)])
            guard registry.resource(for: id)?.resourceGeneration == submitted.resource(for: id)?.resourceGeneration else { return false }
        }
        registry.retireLayerSource(8, matching: original)
        return registry.lookup(id) == nil && submitted.resource(for: id)?.publication.texture === original
    }

    static func texture(
        _ device: MTLDevice,
        usage: MTLTextureUsage = [.shaderRead, .renderTarget]
    ) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 4,
            height: 4,
            mipmapped: false
        )
        descriptor.usage = usage
        return device.makeTexture(descriptor: descriptor)!
    }
    static func publication(
        _ texture: MTLTexture,
        generation: UInt64,
        requestIdentity: SceneFrameTextureIdentity = .layerSource(8),
        identity: SceneTextureResourceIdentity =
            .provider(.dynamicText(layerID: 8)),
        candidateGeneration: SceneTextureResourceGeneration? = nil,
        purpose: SceneTextureLoadPurpose = .premultipliedColor,
        content: SceneTextureContent =
            .color(.resolved(.premultipliedAlpha))
    ) -> SceneTextureProviderPublication {
        let size = CGSize(width: texture.width, height: texture.height)
        return SceneTextureProviderPublication(
            requestIdentity: requestIdentity,
            candidate: SceneTextureCandidate(
                texture: texture,
                identity: identity,
                generation: candidateGeneration
                    ?? .provider(contentGeneration: generation),
                purpose: purpose,
                content: content,
                physicalSize: size,
                mappedSize: size,
                uvTransform: .identity,
                sampling: .linearClamp
            ),
            contentGeneration: generation
        )
    }
    static func bareResolution(
        _ registry: SceneFrameTextureRegistry,
        _ identity: SceneFrameTextureIdentity
    ) -> (texture: MTLTexture, generation: UInt64)? {
        guard let texture = registry.texture(for: identity),
              case let .incomplete(.bare(_, generation))? = registry.lookup(identity)
        else { return nil }
        return (texture, generation)
    }
    static func typedResolution(
        _ registry: SceneFrameTextureRegistry,
        _ identity: SceneFrameTextureIdentity
    ) -> (texture: MTLTexture, generation: UInt64)? {
        guard let resource = registry.resource(for: identity) else { return nil }
        return (resource.publication.texture, resource.resourceGeneration)
    }

}

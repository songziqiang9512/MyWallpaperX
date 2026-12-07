import Metal

nonisolated extension SceneMetalRenderer {
    func commitResolvedMaterialAssetFrame() {
        imageCompositor.commitResolvedMaterialAssetFrame()
    }

    func discardResolvedMaterialAssetFrame() {
        imageCompositor.discardResolvedMaterialAssetFrame()
    }

    func commitFrameTexturePublication() {
        textureRegistry.commitFramePublication()
    }

    func discardFrameTexturePublication() {
        textureRegistry.discardFramePublication()
    }

    func discardUnsubmittedFrameResources() {
        discardResolvedMaterialAssetFrame()
        discardFrameTexturePublication()
    }

    func beginTextureFrame(
        _ imageTextures: SceneBaseImageTextureSnapshot,
        _ userPropertyTextures: [String: MTLTexture],
        _ userPropertyStates: [
            SceneUserPropertyTextureIdentity: SceneTextureProviderState
        ],
        _ mediaThumbnail: SceneMediaThumbnailTextureStore.Snapshot,
        _ frameContext: SceneFrameContext,
        lighting: SceneAuthoredShaderLightingInputs
    ) {
        let systemProviderStates = mediaThumbnail.providerStates.merging(
            stockNoiseTextures.states, uniquingKeysWith: { _, prepared in prepared }
        )
        textureRegistry.beginFrame(
            frameIndex: frameContext.frameIndex,
            layerSources: imageTextures.textures,
            explicitLayerSources: imageTextures.explicitLayerSources,
            assetStates: imageCompositor.resolvedMaterialAssetStates(
                timing: frameContext.timing, dynamicValues: frameContext.dynamicValues
            ),
            userPropertyTextures: userPropertyTextures,
            userPropertyStates: userPropertyStates,
            systemProviderStates: systemProviderStates
        )
        for identity in baseMaterialProviderBindings.orderedSystemProviderDemands
            where systemProviderStates[identity] == nil {
            textureRegistry.set(.unavailable, for: .system(identity))
        }
        for (identity, status) in imageCompositor
            .resolvedMaterialSystemProviderBlocks(systemProviderStates) {
            textureRegistry.set(status, for: .system(identity))
        }
        imageCompositor.beginResolvedMaterialFrame(
            textureSnapshot: textureRegistry.snapshot(),
            dynamicSnapshot: frameContext.dynamicValues,
            frameInputs: .init(frameContext: frameContext, lighting: lighting)
        )
    }
}

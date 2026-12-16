import Foundation

extension SceneDesktopWallpaperHost {
    /// Startup deferral is a launch/resource policy, not graph admission. Its
    /// own source keeps small graph harnesses independent from property and
    /// surface lifecycle types.
    static func deferredEffectlessBaseImageLayerIDs(
        in descriptor: SceneRenderDescriptor,
        bindingProgram: ScenePropertyBindingProgram,
        effectivePropertyValues: [String: SceneUserPropertyValue],
        baseMaterialNamedSources: [Int: SceneNamedTextureReference]
    ) -> Set<Int> {
        guard !descriptor.layers.contains(where: {
            $0.contentKind == "particle"
        }) else { return [] }
        // With no conditional instruction in the typed program, the
        // conditional visibility candidate set below must be empty.
        guard bindingProgram.instructions.contains(where: { $0.condition != nil }) else { return [] }
        let eligibleLayerIDs: Set<Int> = Set(descriptor.layers.compactMap { layer in
            // A parent visibility edit can reveal this source without changing
            // its own condition key. Keep hierarchy sources in eager preparation;
            // the deferred transaction currently addresses direct root leaves.
            guard layer.contentKind == "image",
                  layer.parentID == nil, layer.childLayerIDs.isEmpty,
                  layer.effects.isEmpty,
                  layer.dependencyLayerIDs.isEmpty,
                  layer.authoredDependencies.isEmpty,
                  layer.puppetMeshPath == nil,
                  layer.puppetAnimationLayers.isEmpty,
                  layer.timelines.isEmpty,
                  layer.particleTimelines.isEmpty,
                  layer.displayScriptOwnership?.isEmpty != false,
                  layer.scriptBindings?.isEmpty != false,
                  layer.textureAnimationScripts?.isEmpty != false,
                  !layer.hasInlineScript else { return nil }
            return layer.id
        })
        let propertyValues = bindingProgram.evaluate(
            effectiveValues: effectivePropertyValues
        ).userValues
        let snapshot = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 0,
            generation: 0,
            definitions: bindingProgram.definitions,
            userValues: propertyValues
        ).snapshot
        let modelProviderLayerIDs = SceneDependencyRenderPlan
            .staticModelNamedTextureProviderLayerIDs(in: descriptor)
        // Display visibility does not remove an authored source consumer.
        // Reserve even hidden consumers' possible named inputs at launch;
        // actual capture/publication remains owned by the dependency plan.
        let namedReferences = SceneNamedTextureDependencyReferenceAnalysis
            .references(in: descriptor.layers)
            + SceneNamedTextureDependencyReferenceAnalysis
                .potentialNamedReferences(in: descriptor.layers)
        let sourceProviderLayerIDs = Set(namedReferences.map(\.providerLayerID))
            .union(modelProviderLayerIDs).union(baseMaterialNamedSources.values.map(\.providerLayerID))
        return SceneDynamicLayerVisibilityRouteAdmission.layerIDs(
            in: descriptor,
            candidates: bindingProgram.liveConditionalLayerVisibilityTargets
        ).intersection(eligibleLayerIDs).subtracting(
            SceneLayerVisibility.visibleLayerIDs(
                in: descriptor,
                snapshot: snapshot
            )
        ).subtracting(sourceProviderLayerIDs)
    }
}

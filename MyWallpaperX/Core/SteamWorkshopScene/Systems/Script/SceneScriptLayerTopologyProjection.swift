import Foundation

nonisolated extension SceneRenderDescriptor {
    func applying(_ topology: SceneScriptLayerTopologySnapshot) -> Self {
        var merged = layers.filter {
            !topology.destroyedAuthoredLayerIDs.contains($0.id)
        }
        merged.append(contentsOf: topology.dynamicLayers)
        // Detachment preserves authored local transforms, not the old world pose.
        let liveLayerIDs = Set(merged.map(\.id))
        for index in merged.indices {
            if let parentID = merged[index].parentID,
               topology.destroyedAuthoredLayerIDs.contains(parentID) {
                merged[index].parentID = nil
            }
            merged[index].childLayerIDs.removeAll { !liveLayerIDs.contains($0) }
        }
        var descriptor = Self(
            entryPath: entryPath, camera: camera, lighting: lighting,
            hdrEnabled: hdrEnabled,
            transparentSorting: transparentSorting,
            layers: merged,
            rootLayerIDs: merged.filter { $0.parentID == nil }.map(\.id),
            renderOrderLayerIDs: topology.renderOrderLayerIDs,
            renderOrderPolicy: renderOrderPolicy,
            modelMaterialLinks: modelMaterialLinks, materialPasses: materialPasses,
            preparedImageMaterialStatesByModelPath: preparedImageMaterialStatesByModelPath,
            effectDefinitions: effectDefinitions,
            shaderReferences: shaderReferences, textureReferences: textureReferences,
            texturePropertyKeys: texturePropertyKeys
        )
#if DEBUG
        descriptor.effectDefinitionDiagnostics = effectDefinitionDiagnostics
        descriptor.missingResources = missingResources
        descriptor.builtInReferenceCount = builtInReferenceCount
        descriptor.runtimeProvidedReferenceCount = runtimeProvidedReferenceCount
        descriptor.firstStageRendererGaps = firstStageRendererGaps
#endif
        return descriptor
    }
}

nonisolated extension SceneRenderDescriptor.Layer {
    static func preparedResourceLayer(
        _ mutation: SceneScriptLayerMutation,
        template: SceneScriptPreparedResourceLayerTemplate
    ) -> Self? {
        guard mutation.isDynamic, mutation.kind == .upsert || mutation.isNewborn,
              mutation.assetPath?.caseInsensitiveCompare(template.modelPath)
                == .orderedSame,
              template.kind != .composition || (!template.autosize && template.puppetMeshPath == nil)
                else { return nil }
        let origin = [mutation.origin.x, mutation.origin.y, mutation.origin.z].map(Float.init)
        let scale = [mutation.scale.x, mutation.scale.y, mutation.scale.z].map(Float.init)
        let angles = [mutation.angles.x, mutation.angles.y, mutation.angles.z].map(Float.init)
        let color = [mutation.color.x, mutation.color.y, mutation.color.z].map {
            Float(max(0, min($0, 1)))
        }
        let size = mutation.size.map { [Float($0.x), Float($0.y)] }
            ?? template.defaultRenderSizeWH
        guard size.count == 2, size.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        return SceneRenderDescriptor.Layer(
            id: mutation.layerID, layerIndex: mutation.orderIndex, name: nil,
            cameraPath: nil, contentKind: template.kind.rawValue,
            imagePath: template.modelPath,
            imageMaterialRenderState: template.kind != .composition && template.puppetMeshPath == nil
                ? template.imageMaterialRenderState : nil,
            proceduralSolidSource: template.kind == .solid ? .neutral : nil,
            usesPerspective: mutation.perspective, particlePath: nil,
            spotLight: nil, particleInstanceOverride: nil,
            utilityLayer: template.kind == .composition
                ? SceneUtilityLayer(kind: .composition, copyBackground: true, passthrough: false) : nil,
            dependencyLayerIDs: [], authoredDependencies: [], parentID: nil,
            childLayerIDs: [], attachmentName: nil,
            parentAttachmentBindFrame: nil, puppetAnimationLayers: [],
            solid: mutation.solid, visible: mutation.visible, alpha: mutation.alpha,
            displayScriptOwnership: nil, colorRGB: color,
            colorBlendMode: nil, brightness: 1, imageAlignment: mutation.imageAlignment,
            origin: nil, size: nil, scale: nil, scaleHasScript: false,
            angles: nil, originXYZ: origin, sizeWH: size,
            scaleXYZ: scale, anglesXYZ: angles, parallaxDepthXY: [0, 0],
            disablesParallaxPropagation: false, timelines: [],
            timelineDiagnostics: [], particleTimelines: [],
            particleTimelineDiagnostics: [], modelCropOffsetXY: nil,
            puppetMeshPath: template.puppetMeshPath, text: nil, textStyle: nil,
            scriptBindings: nil, textureAnimationScripts: nil,
            hasInlineScript: false, effects: [], effectFiles: [],
            texturePaths: []
        )
    }

    static func scriptModel(_ mutation: SceneScriptLayerMutation, identity: UInt64) -> Self {
        var layer = scriptLayer(mutation, contentKind: "scriptModel", style: nil)
        layer.scriptModelIdentity = identity
        return layer
    }

    static func dynamicText(_ mutation: SceneScriptLayerMutation) -> Self? {
        guard mutation.isDynamic,
              mutation.kind == SceneScriptLayerMutation.Kind.upsert || mutation.isNewborn,
              mutation.text.utf8.count <= 4_096,
              let pointSize = SceneTextDescriptor.renderedPointSize(mutation.pointSize) else { return nil }
        let color = [mutation.color.x, mutation.color.y, mutation.color.z].map(Float.init)
        let style = SceneTextDescriptor.parse([
            "font": mutation.font, "pointsize": pointSize, "color": color,
        ])
        return scriptLayer(mutation, contentKind: "text", style: style)
    }

    private static func scriptLayer(
        _ mutation: SceneScriptLayerMutation, contentKind: String, style: SceneTextDescriptor?
    ) -> Self {
        let color = [mutation.color.x, mutation.color.y, mutation.color.z].map {
            Float(max(0, min($0, 1)))
        }
        let origin = [mutation.origin.x, mutation.origin.y, mutation.origin.z].map(Float.init)
        let scale = [mutation.scale.x, mutation.scale.y, mutation.scale.z].map(Float.init)
        let angles = [mutation.angles.x, mutation.angles.y, mutation.angles.z].map(Float.init)
        return SceneRenderDescriptor.Layer(
            id: mutation.layerID, layerIndex: mutation.orderIndex, name: nil,
            cameraPath: nil, contentKind: contentKind, imagePath: nil, usesPerspective: mutation.perspective, particlePath: nil,
            spotLight: nil, particleInstanceOverride: nil, utilityLayer: nil,
            dependencyLayerIDs: [], authoredDependencies: [], parentID: nil,
            childLayerIDs: [], attachmentName: nil, parentAttachmentBindFrame: nil,
            puppetAnimationLayers: [], solid: mutation.solid, visible: mutation.visible, alpha: mutation.alpha,
            displayScriptOwnership: nil, colorRGB: color, colorBlendMode: nil,
            brightness: 1, imageAlignment: nil, origin: nil, size: nil, scale: nil,
            scaleHasScript: false, angles: nil, originXYZ: origin, sizeWH: nil,
            scaleXYZ: scale, anglesXYZ: angles, parallaxDepthXY: [0, 0],
            disablesParallaxPropagation: false, timelines: [], timelineDiagnostics: [],
            particleTimelines: [], particleTimelineDiagnostics: [], modelCropOffsetXY: nil,
            puppetMeshPath: nil, text: contentKind == "text" ? mutation.text : nil, textStyle: style,
            scriptBindings: nil, textureAnimationScripts: nil, hasInlineScript: false,
            effects: [], effectFiles: [], texturePaths: []
        )
    }
}

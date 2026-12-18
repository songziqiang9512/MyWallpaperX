import CoreGraphics
import Metal
import simd

nonisolated extension SceneLayerFragmentUniforms {
    mutating func projectSourceCapture(_ projection: simd_float4x4?) {
        guard let projection else { return }
        sourceSampling.y |= 8
        sourceCaptureProjection = projection
    }

    /// A completed material already owns its output color and coverage.
    /// Keep geometry, visibility and explicit final composition independent.
    mutating func consumeCompletedMaterialSource(_ identity: SceneTextureResourceIdentity?) {
        guard case .provider(.materialSource) = identity else { return }
        alpha = 1
        tint = .init(repeating: 1)
    }
}

nonisolated extension SceneImageLayerCompositor {
    var shouldDeferResolvedMaterialFrame: Bool {
        resolvedMaterialRuntime?.shouldDeferFrame == true
    }

    func invalidateResolvedMaterialRuntime(
        reason: SceneGraphExecutionResetReason
    ) {
        resolvedMaterialRuntime?.invalidate(reason: reason)
    }

    func makeFragmentUniforms(
        values: SceneImageLayerUniformValues,
        textureFrame: SceneTextureUVTransform,
        tint: SIMD3<Float>,
        dependencyBlendMode: Int?,
        sourceSampling: SceneTextureSampling = .linearClamp,
        sourceRepresentation: SceneShaderColorRepresentation = .premultipliedAlpha
    ) -> SceneLayerFragmentUniforms {
        return SceneLayerFragmentUniforms(
            time: values.time,
            alpha: values.alpha,
            dependencyBlendMode: UInt32(dependencyBlendMode ?? 0),
            usesDependencyBlend: dependencyBlendMode == nil ? 0 : 1,
            // Reserved in the Metal layout; built-in capture/replay does not
            // consume a cursor. Authored Program uniforms have their own slot.
            cursorUV: .zero,
            sourceSampling: SIMD2(sourceSampling.imageLayerUniformMode,
                sourceRepresentation == .straightAlpha ? 1 : 0),
            tint: SIMD4(tint.x, tint.y, tint.z, 1),
            textureFrame0: textureFrame.uniform0,
            textureFrame1: textureFrame.uniform1
        )
    }

    func sourceFragmentUniforms(
        for request: SceneImageLayerDrawRequest,
        routesOffscreen: Bool
    ) -> SceneLayerFragmentUniforms? {
        guard let sourceSample = request.resolvedBaseTextureSample() else {
            return nil
        }
        return sourceFragmentUniforms(
            values: request.uniforms,
            layer: request.layer,
            sourceSample: sourceSample,
            routesOffscreen: routesOffscreen,
            dependencyBlendMode: request.dependencyEffects.first?.blendMode,
            sourceMaterialAlpha: request.sourceMaterialAlpha,
            sourceMaterialColor: request.sourceMaterialColor
        )
    }

    func sourceFragmentUniforms(
        values: SceneImageLayerUniformValues,
        layer: SceneRenderDescriptor.Layer,
        sourceSample: SceneBaseImageTextureSample,
        routesOffscreen: Bool,
        dependencyBlendMode: Int?,
        sourceMaterialAlpha: Float = 1,
        sourceMaterialColor: SIMD3<Float> = .init(repeating: 1)
    ) -> SceneLayerFragmentUniforms {
        let brightness = layer.contentKind == "text"
            ? 1 : values.brightness ?? max(0, Float(layer.brightness ?? 1))
        let usesAuthoredColor = layer.contentKind == "image"
            || layer.contentKind == "solid"
        let tint = usesAuthoredColor
            ? values.tint : SIMD3<Float>(repeating: 1)
        var uniforms = makeFragmentUniforms(
            values: values,
            textureFrame: sourceSample.textureFrame,
            tint: tint * sourceMaterialColor * brightness,
            dependencyBlendMode: routesOffscreen
                ? nil : dependencyBlendMode,
            sourceSampling: sourceSample.sampling,
            sourceRepresentation: sourceSample.representation
        )
        uniforms.alpha *= sourceMaterialAlpha
        uniforms.consumeCompletedMaterialSource(sourceSample.identity)
        return uniforms
    }

    func offscreenDimensions(
        for request: SceneImageLayerDrawRequest
    ) -> (width: Int, height: Int)? {
        guard let desired = request.effectSourceExtent?.pixelSize else {
            return nil
        }
        return (
            max(1, Int(desired.width.rounded(.up))),
            max(1, Int(desired.height.rounded(.up)))
        )
    }
}

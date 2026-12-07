import Foundation
import Metal

nonisolated enum SceneParticleRefractionTextureLoader {
    nonisolated struct Loaded {
        let color: MTLTexture
        let colorAnimation: SceneSpriteAnimation?
        let staticSpriteAspect: Float
        let colorUVScale: SIMD2<Float>
        let colorSampling: SceneParticleTextureSampling
        let binding: SceneParticleRefractionBinding
    }

    static func load(
        colorSource: SceneParticleTextureSource,
        declaration: SceneParticleRefractionDeclaration,
        textureLoader: SceneTextureLoader,
        device: MTLDevice
    ) throws -> Loaded? {
        guard case let .file(colorInput) = colorSource,
              let colorPrepared = try textureLoader.prepareTexSource(from: colorInput),
              let colorContainer = colorPrepared.container,
              [UInt32(0), 4, 8, 9].contains(colorContainer.format) else {
            return nil
        }
        let colorOutcome = try textureLoader.load(
            from: colorInput, source: colorPrepared.source, purpose: .straightAlbedo,
            device: device, preparedTexSource: colorPrepared
        )
        try colorOutcome.rethrowResourceReadFailure()
        guard case let .loaded(uploadedColor) = colorOutcome,
              let color = colorContainer.format == 9
                ? SceneParticleColorTextureAdapter.adapt(uploadedColor)
                : uploadedColor else { return nil }
        let colorFrames = colorContainer.spriteFrames

        let normalCandidate: SceneTextureCandidate?
        let normal: MTLTexture
        let normalUsesParticleFrames: Bool
        let normalUVScale: SIMD2<Float>
        let normalSampling: SceneParticleTextureSampling
        let normalFormat: SceneShaderTextureFormat?
        switch declaration.normalTextureSource {
        case nil:
            // No authored normal means exactly zero displacement. Reuse the
            // albedo as an unobserved binding; the shader skips normal sampling.
            normal = color
            normalFormat = nil
            normalCandidate = nil
            normalUsesParticleFrames = false
            normalUVScale = SIMD2(repeating: 1)
            normalSampling = .linearClamp
        case .some(.builtIn):
            return nil
        case let .some(.file(normalInput)):
            guard let prepared = try (normalInput == colorInput ? colorPrepared
                    : textureLoader.prepareTexSource(from: normalInput)),
                  let normalContainer = prepared.container,
                  let format = SceneShaderTextureFormat(rawValue: normalContainer.format),
                  [.rgba8888, .rg88, .dxt5].contains(format) else {
                return nil
            }
            normalFormat = format
            normalSampling = SceneParticleTextureSampling(
                texFlags: normalContainer.flags
            )
            // Normal data keeps its own load purpose even for a shared file:
            // straight color may normalize bit depth or gray channels.
            if normalContainer.imageCount == 1,
                      !normalContainer.isAnimated,
                      normalContainer.spriteFrames.isEmpty,
                      !normalSampling.usesClampBorderFallback {
                let outcome = try textureLoader.loadCandidate(
                    from: prepared,
                    purpose: .normal,
                    device: device
                )
                if case let .failed(failure) = outcome { try failure.rethrowResourceReadFailure() }
                guard case let .loaded(candidate) = outcome else { return nil }
                normal = candidate.texture
                normalCandidate = candidate
            } else {
                let outcome = try textureLoader.load(
                    from: normalInput, source: prepared.source, purpose: .normal,
                    device: device, preparedTexSource: prepared
                )
                try outcome.rethrowResourceReadFailure()
                guard case let .loaded(value) = outcome else { return nil }
                normal = value
                normalCandidate = nil
            }

            let normalFrames = normalContainer.spriteFrames
            // Secondary sprite metadata does not create a particle frame driver.
            normalUsesParticleFrames = !colorFrames.isEmpty && !normalFrames.isEmpty
            if normalUsesParticleFrames {
                guard compatible(colorFrames, normalFrames) else {
                    return nil
                }
            }
            normalUVScale = uvScale(
                for: normalContainer,
                usesFrames: normalUsesParticleFrames
            )
        }

        let colorEncoding: SceneParticleRefractionBinding.ColorEncoding =
            colorContainer.format == 8 ? .luminanceAlpha : .rgba
        let binding: SceneParticleRefractionBinding
        if let normalCandidate {
            guard let candidateBinding = SceneParticleRefractionBinding(
                normalCandidate: normalCandidate,
                amount: declaration.amount,
                overbright: declaration.overbright,
                colorEncoding: colorEncoding,
                usesAmbientLighting: declaration.usesAmbientLighting,
                cutout: declaration.cutout
            ) else { return nil }
            binding = candidateBinding
        } else {
            binding = SceneParticleRefractionBinding(
                normalTexture: normal,
                amount: declaration.amount,
                overbright: declaration.overbright,
                colorEncoding: colorEncoding,
                normalUsesParticleFrames: normalUsesParticleFrames,
                normalUVScale: normalUVScale,
                normalSampling: normalSampling,
                normalFormat: normalFormat,
                usesAmbientLighting: declaration.usesAmbientLighting,
                cutout: declaration.cutout
            )
        }
        return Loaded(
            color: color,
            colorAnimation: colorFrames.isEmpty
                ? nil : try SceneSpriteAnimation(container: colorContainer, sourceInput: colorInput),
            staticSpriteAspect: colorFrames.isEmpty
                && colorContainer.imageWidth > 0 && colorContainer.imageHeight > 0
                ? Float(colorContainer.imageWidth) / Float(colorContainer.imageHeight) : 1,
            colorUVScale: uvScale(for: colorContainer, usesFrames: !colorFrames.isEmpty),
            colorSampling: SceneParticleTextureSampling(texFlags: colorContainer.flags),
            binding: binding
        )
    }

    private static func compatible(
        _ color: [SceneTexContainer.SpriteFrame],
        _ normal: [SceneTexContainer.SpriteFrame]
    ) -> Bool {
        guard color.count == normal.count, !color.isEmpty else { return false }
        return zip(color, normal).allSatisfy { lhs, rhs in
            lhs.imageIndex == rhs.imageIndex
                && abs(lhs.duration - rhs.duration) < 0.000_01
                && near(lhs.origin, rhs.origin)
                && near(lhs.xAxis, rhs.xAxis)
                && near(lhs.yAxis, rhs.yAxis)
        }
    }

    private static func near(_ lhs: SIMD2<Float>, _ rhs: SIMD2<Float>) -> Bool {
        abs(lhs.x - rhs.x) < 0.000_01 && abs(lhs.y - rhs.y) < 0.000_01
    }

    private static func uvScale(
        for container: SceneTexContainer,
        usesFrames: Bool
    ) -> SIMD2<Float> {
        guard !usesFrames,
              container.textureWidth > 0,
              container.textureHeight > 0 else {
            return SIMD2(repeating: 1)
        }
        return SIMD2(
            min(max(Float(container.imageWidth) / Float(container.textureWidth), 0), 1),
            min(max(Float(container.imageHeight) / Float(container.textureHeight), 0), 1)
        )
    }
}

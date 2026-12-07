import Metal
import simd

nonisolated struct SceneStaticModelGradient {
    let texture: MTLTexture
    let sampleLine: SIMD4<Float>
    let sampling: SceneTextureSampling
    let replicatesRed: Bool
}

nonisolated struct SceneStaticModelPigment {
    let texture: MTLTexture
    let pixelFrame: SceneTextureUVTransform
    let framePixels: SIMD4<Float>
    let sampling: SceneTextureSampling
    let replicatesRed: Bool
}

/// One slot-local data binding shared by the prepared material components.
nonisolated struct SceneStaticModelMaterialMap {
    let texture: MTLTexture
    let textureFrame: SceneTextureUVTransform
    let sampling: SceneTextureSampling
    let components: UInt32
}

/// Slot-local data prepared with the model material, independent of albedo.
nonisolated struct SceneStaticModelNormalMap {
    nonisolated enum Encoding: UInt32 {
        case rgb = 1, rg, alphaGreen, compressedAlphaGreen, signedRG

        init(authoredFormat: SceneShaderTextureFormat?, pixelFormat: MTLPixelFormat) {
            if pixelFormat == .bc5_rgSnorm { self = .signedRG; return }
            switch authoredFormat {
            case .rg88: self = .rg
            case .etc1, .dxt5, .etc2, .dxt3, .dxt1, .bc7: self = .compressedAlphaGreen
            case .some: self = .alphaGreen
            case nil: self = .rgb
            }
        }
    }

    let texture: MTLTexture
    let textureFrame: SceneTextureUVTransform
    let sampling: SceneTextureSampling
    let encoding: Encoding
}

/// Stock surface parameters, prepared once for all model light kinds.
/// Materials without this admitted profile retain their legacy response.
nonisolated struct SceneStaticModelSurfaceProfile: Equatable, Sendable {
    nonisolated enum Kind: String, Sendable {
        case generic4, chroma4
    }

    let metallic: Float
    let roughness: Float
    var reflectivity: Float = 0
    var reflectionEnabled: Bool = false
    var rimAmount: Float = 0
    var rimExponent: Float = 4
    var kind: Kind = .generic4
    var specularTint: SIMD3<Float> = .init(repeating: 1)
    var pigmentAmount: Float = 0
}

nonisolated struct SceneStaticModelViewTint {
    let front: SIMD3<Float>
    let back: SIMD3<Float>
    let exponent: Float
    let usesDynamicBackColor: Bool

    func resolvingBackColor(_ color: SIMD3<Float>) -> Self {
        guard usesDynamicBackColor else { return self }
        return .init(
            front: front,
            back: color,
            exponent: exponent,
            usesDynamicBackColor: true
        )
    }
}

/// Small material contract shared by direct static-model shader families.
/// Authored alpha meaning is kept separate from storage alpha so tint masks
/// cannot accidentally punch holes through otherwise opaque geometry.
nonisolated struct SceneStaticModelMaterial {
    nonisolated struct LegacyLighting {
        let halfLambert: Float
        let rimStrength: Float
        let highlightExponent: Float
        let highlightStrength: Float
    }

    let color: SIMD3<Float>
    let opacity: Float
    let receivesLighting: Bool
    let textureAlphaIsOpacity: Bool
    let textureAlphaIsTintMask: Bool
    let emissiveColor: SIMD3<Float>
    let emissiveBrightness: Float
    let brightness: Float
    let usesHDRBrightness: Bool
    let viewTint: SceneStaticModelViewTint?
    var channelBindings: SceneStaticModelMaterialBindings? = nil
    var surfaceProfile: SceneStaticModelSurfaceProfile? = nil
    var legacyLighting: LegacyLighting? = nil
    var cullMode: MTLCullMode = .back

    var requiresSurfaceNormal: Bool {
        receivesLighting || viewTint != nil || (surfaceProfile?.reflectivity ?? 0) > 0
    }

    func resolvingDynamicViewTintBack(_ color: SIMD3<Float>) -> Self {
        .init(
            color: self.color,
            opacity: opacity,
            receivesLighting: receivesLighting,
            textureAlphaIsOpacity: textureAlphaIsOpacity,
            textureAlphaIsTintMask: textureAlphaIsTintMask,
            emissiveColor: emissiveColor,
            emissiveBrightness: emissiveBrightness,
            brightness: brightness,
            usesHDRBrightness: usesHDRBrightness,
            viewTint: viewTint?.resolvingBackColor(color),
            channelBindings: channelBindings,
            surfaceProfile: surfaceProfile,
            legacyLighting: legacyLighting,
            cullMode: cullMode
        )
    }

    func resolvingDynamicValues(
        layerID: Int,
        materialPath: String = "",
        snapshot: SceneDynamicSnapshot
    ) -> Self {
        let color = vector3(dynamicKey(for: .color, legacy: "color"), layerID: layerID, materialPath: materialPath, snapshot: snapshot)
            ?? self.color
        let emissiveColor = vector3(
            "emissivecolor", layerID: layerID, materialPath: materialPath, snapshot: snapshot
        ) ?? self.emissiveColor
        return .init(
            color: color,
            opacity: scalar(dynamicKey(for: .alpha, legacy: "alpha"), layerID: layerID, materialPath: materialPath, snapshot: snapshot)
                .map { min(max($0, 0), 1) } ?? opacity,
            receivesLighting: receivesLighting,
            textureAlphaIsOpacity: textureAlphaIsOpacity,
            textureAlphaIsTintMask: textureAlphaIsTintMask,
            emissiveColor: emissiveColor,
            emissiveBrightness: scalar(
                "emissivebrightness", layerID: layerID, materialPath: materialPath, snapshot: snapshot
            ).map { max($0, 0) } ?? emissiveBrightness,
            brightness: scalar(
                dynamicKey(for: .brightness, legacy: "brightness"), layerID: layerID, materialPath: materialPath, snapshot: snapshot
            ).map { max($0, 0) } ?? brightness,
            usesHDRBrightness: usesHDRBrightness,
            viewTint: viewTint,
            channelBindings: channelBindings,
            surfaceProfile: surfaceProfile,
            legacyLighting: legacyLighting,
            cullMode: cullMode
        )
    }

    private func dynamicKey(
        for channel: SceneStaticModelMaterialBindings.Channel,
        legacy: String
    ) -> String? {
        switch channelBindings?.state {
        case .some(.authored):
            return channelBindings?.binding(for: channel)?.materialKey
        case .some(.rejected):
            return nil
        default:
            return legacy
        }
    }

    private func scalar(
        _ name: String?,
        layerID: Int,
        materialPath: String,
        snapshot: SceneDynamicSnapshot
    ) -> Float? {
        guard let name, let resolved = snapshot[.materialConstant(
            layerID: layerID, passIndex: 0, name: name, materialPath: materialPath
        )], case let .scalar(value) = resolved.value, value.isFinite else {
            return nil
        }
        let result = Float(value)
        return result.isFinite ? result : nil
    }

    private func vector3(
        _ name: String?,
        layerID: Int,
        materialPath: String,
        snapshot: SceneDynamicSnapshot
    ) -> SIMD3<Float>? {
        guard let name, let resolved = snapshot[.materialConstant(
            layerID: layerID, passIndex: 0, name: name, materialPath: materialPath
        )], case let .vector3(x, y, z) = resolved.value,
              x.isFinite, y.isFinite, z.isFinite else { return nil }
        return SIMD3(
            Float(min(max(x, 0), 1)),
            Float(min(max(y, 0), 1)),
            Float(min(max(z, 0), 1))
        )
    }
}

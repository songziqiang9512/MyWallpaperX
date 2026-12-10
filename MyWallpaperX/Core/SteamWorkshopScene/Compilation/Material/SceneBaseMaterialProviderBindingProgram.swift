import Foundation

/// Launch-immutable projection of authored base-material provider slots. The
/// binding selects one typed resource in the existing frame registry; it never
/// publishes that resource as a layer source or owns compositor output.
nonisolated struct SceneBaseMaterialProviderBindingProgram {
    nonisolated struct BaseMaterialBinding: Hashable {
        nonisolated enum Source: String, Hashable {
            case layerInstance = "layer-instance"
            case materialPass = "material-pass"
        }

        nonisolated enum Provider: Hashable {
            case current
            case previous
            case userProperty(SceneUserPropertyTextureIdentity)
            case named(SceneNamedTextureReference)

            var authoredName: String {
                switch self {
                case .current:
                    SceneBaseMaterialProviderBindingProgram.currentIdentity
                case .previous:
                    SceneBaseMaterialProviderBindingProgram.previousIdentity
                case let .userProperty(identity):
                    identity.propertyKey
                case let .named(reference):
                    reference.authoredName
                }
            }

            var authoredKind: SceneEffectTextureInput.Kind {
                switch self {
                case .current, .previous: .system
                case .userProperty: .property
                case .named: .path
                }
            }

            var frameIdentity: SceneFrameTextureIdentity {
                switch self {
                case .current:
                    .system(.init(
                        name: authoredName,
                        purpose: .premultipliedColor
                    ))
                case .previous:
                    .system(.init(
                        name: authoredName,
                        purpose: .premultipliedColor
                    ))
                case let .userProperty(identity):
                    .materialUserProperty(identity)
                case let .named(reference):
                    .namedLayerTarget(reference)
                }
            }

            var diagnosticPrefix: String {
                switch self {
                case .current: "base-material-current"
                case .previous: "base-material-previous"
                case .userProperty: "base-material-user-property"
                case .named: "base-material-named"
                }
            }

            var reportToken: String {
                switch self {
                case .current: "current"
                case .previous: "previous"
                case let .userProperty(identity):
                    "user-property:\(identity.reportToken)"
                case .named: authoredName
                }
            }

            var systemProviderIdentity: SceneSystemProviderTextureIdentity? {
                guard case let .system(identity) = frameIdentity else {
                    return nil
                }
                return identity
            }

            var userPropertyIdentity: SceneUserPropertyTextureIdentity? {
                guard case let .userProperty(identity) = self else {
                    return nil
                }
                return identity
            }

            var isSystemProvider: Bool {
                systemProviderIdentity != nil
            }

            func accepts(_ candidate: SceneTextureCandidate) -> Bool {
                switch self {
                case .current:
                    return candidate.identity == .provider(.mediaThumbnailCurrent)
                case .previous:
                    return candidate.identity == .provider(.mediaThumbnailPrevious)
                case let .userProperty(identity):
                    guard candidate.purpose == identity.purpose else {
                        return false
                    }
                    if case .file = candidate.identity { return true }
                    if case let .provider(.videoUserProperty(property, _, epoch)) = candidate.identity {
                        return property == identity && epoch > 0
                            && property.purpose == .premultipliedColor
                    }
                    return false
                case .named:
                    return false // Named resources cross the registry's complete-publication boundary.
                }
            }
        }

        let layerID: Int
        let source: Source
        let slotIndex: Int
        let provider: Provider
        nonisolated enum Fallback: Hashable {
            case asset(SceneAssetTextureIdentity)
            case named(SceneNamedTextureReference)
        }
        /// Nil retains the loaded image source or neutral carrier.
        let fallback: Fallback?

        var fallbackAsset: SceneAssetTextureIdentity? {
            guard case let .asset(asset) = fallback else { return nil }
            return asset
        }

        var namedSource: SceneNamedTextureReference? {
            if case let .named(reference) = fallback { return reference }
            if case let .named(reference) = provider { return reference }
            return nil
        }

        init(
            layerID: Int,
            source: Source,
            slotIndex: Int,
            provider: Provider = .current,
            fallback: Fallback? = nil
        ) {
            self.layerID = layerID
            self.source = source
            self.slotIndex = slotIndex
            self.provider = provider
            self.fallback = fallback
        }

    }

    static let currentIdentity = "$mediaThumbnail"
    static let previousIdentity = "$mediaPreviousThumbnail"

    typealias SourceMaterialAlpha = SceneMaterialPropertyBindingCompiler.SourceMaterialAlpha

    let baseMaterialBindings: [Int: BaseMaterialBinding]
    let rejectedBaseMaterialReasons: [Int: String]
    let orderedSystemProviderDemands: [SceneSystemProviderTextureIdentity]
    let assetDemands: Set<SceneAssetTextureIdentity>
    let namedSources: [Int: SceneNamedTextureReference]
    let lightingProfileByLayerID: [Int: SceneBaseMaterialLightingProfile]
    /// Keys are the exact canonical template paths used by dynamic descriptors.
    /// The launch join publishes only GPU-ready model-default recipes.
    let dynamicLightingProfilesByModelPath: [String: SceneBaseMaterialLightingProfile]
    let sourceMaterialAlphaByLayerID: [Int: SourceMaterialAlpha]
    let sourceMaterialAlphaByModel: [String: SourceMaterialAlpha]
    /// Immutable authored fallback; current script values live only in the frame snapshot.
    let authoredMaterialColors: [String: SIMD3<Float>]
    let materialColorTargets: [String: SceneDynamicTarget]

    nonisolated init(
        baseMaterialBindings: [Int: BaseMaterialBinding],
        rejectedBaseMaterialReasons: [Int: String] = [:],
        lightingProfileByLayerID: [Int: SceneBaseMaterialLightingProfile] = [:],
        sourceMaterialAlphaByLayerID: [Int: SourceMaterialAlpha] = [:],
        authoredMaterialColors: [String: SIMD3<Float>] = [:],
        materialColorTargets: [String: SceneDynamicTarget] = [:],
        sourceMaterialAlphaByModel: [String: SourceMaterialAlpha] = [:],
        dynamicLightingProfilesByModelPath: [String: SceneBaseMaterialLightingProfile] = [:]
    ) {
        self.authoredMaterialColors = authoredMaterialColors
        self.materialColorTargets = materialColorTargets
        self.sourceMaterialAlphaByModel = sourceMaterialAlphaByModel
        self.baseMaterialBindings = baseMaterialBindings
        self.assetDemands = Set(baseMaterialBindings.values.compactMap(\.fallbackAsset))
        self.namedSources = baseMaterialBindings.compactMapValues(\.namedSource)
        self.rejectedBaseMaterialReasons = rejectedBaseMaterialReasons
        self.lightingProfileByLayerID = lightingProfileByLayerID
        self.dynamicLightingProfilesByModelPath = dynamicLightingProfilesByModelPath
        self.sourceMaterialAlphaByLayerID = sourceMaterialAlphaByLayerID
        self.orderedSystemProviderDemands = Set(
            baseMaterialBindings.values.compactMap {
                $0.provider.systemProviderIdentity
            }
        ).sorted(by: { $0.reportToken < $1.reportToken })
    }

    static let empty = SceneBaseMaterialProviderBindingProgram(
        baseMaterialBindings: [:]
    )

    func preparingDynamicImageMaterials(
        _ profiles: [String: SceneBaseMaterialLightingProfile]
    ) -> Self {
        .init(baseMaterialBindings: baseMaterialBindings,
            rejectedBaseMaterialReasons: rejectedBaseMaterialReasons,
            lightingProfileByLayerID: lightingProfileByLayerID,
            sourceMaterialAlphaByLayerID: sourceMaterialAlphaByLayerID,
            authoredMaterialColors: authoredMaterialColors, materialColorTargets: materialColorTargets,
            sourceMaterialAlphaByModel: sourceMaterialAlphaByModel,
            dynamicLightingProfilesByModelPath: profiles)
    }

    func lightingProfile(for layer: SceneRenderDescriptor.Layer) -> SceneBaseMaterialLightingProfile? {
        if let profile = lightingProfileByLayerID[layer.id] { return profile }
        guard layer.id < 0, layer.contentKind == "image", let path = layer.imagePath else { return nil }
        return dynamicLightingProfilesByModelPath[path]
    }

    var hasLitImageConsumers: Bool {
        lightingProfileByLayerID.values.contains {
            $0.lightingEnabled || ($0.reflection != nil && !$0.reflectsFromPuppetGeometry)
        }
            || dynamicLightingProfilesByModelPath.values.contains(where: \.surfaceEnabled)
    }

    var hasPuppetAtlasLightingConsumers: Bool {
        lightingProfileByLayerID.values.contains(where: \.lightsFromPuppetAtlas)
    }

    var hasPuppetReflectionConsumers: Bool {
        lightingProfileByLayerID.values.contains { $0.reflectsFromPuppetGeometry && $0.normalAsset != nil }
    }

    var currentLayerIDs: Set<Int> {
        layerIDs(for: .current)
    }

    var previousLayerIDs: Set<Int> {
        layerIDs(for: .previous)
    }

    var hasConsumers: Bool {
        !baseMaterialBindings.isEmpty
    }

    var systemProviderDemands: Set<SceneSystemProviderTextureIdentity> {
        Set(orderedSystemProviderDemands)
    }

    var userPropertyDemands: Set<SceneUserPropertyTextureIdentity> {
        Set(baseMaterialBindings.values.compactMap {
            $0.provider.userPropertyIdentity
        })
    }

    var sourceMaterialAlphaPropertyTargets: Set<SceneDynamicTarget> {
        Set(sourceMaterialAlphaByLayerID.values.compactMap(\.propertyTarget))
            .union(sourceMaterialAlphaByModel.values.compactMap(\.propertyTarget))
    }

    func sourceMaterialAlpha(
        layer: SceneRenderDescriptor.Layer, snapshot: SceneDynamicSnapshot
    ) -> Float {
        if let alpha = sourceMaterialAlphaByLayerID[layer.id] {
            return alpha.resolve(snapshot: snapshot)
        }
        guard let path = layer.imagePath else { return 1 }
        let key = path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        return sourceMaterialAlphaByModel[key]?.resolve(snapshot: snapshot) ?? 1
    }

    func sourceMaterialColor(
        layer: SceneRenderDescriptor.Layer, snapshot: SceneDynamicSnapshot
    ) -> SIMD3<Float> {
        guard let path = layer.imagePath else { return .init(repeating: 1) }
        let key = path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        guard let fallback = authoredMaterialColors[key] else { return .init(repeating: 1) }
        guard let target = materialColorTargets[key],
              case let .vector3(red, green, blue)? = snapshot[target]?.value,
              red.isFinite, green.isFinite, blue.isFinite else { return fallback }
        return .init(Float(max(0, min(red, 1))), Float(max(0, min(green, 1))),
                     Float(max(0, min(blue, 1))))
    }

    func reportLines() -> [String] {
        let previousRejectedCount = rejectedBaseMaterialReasons.values.filter {
            $0.hasPrefix("base-material-previous-")
        }.count
        let propertyRejectedCount = rejectedBaseMaterialReasons.values.filter {
            $0.hasPrefix("base-material-user-property-")
        }.count
        let currentRejectedCount = rejectedBaseMaterialReasons.values.filter {
            $0.hasPrefix("base-material-current-")
        }.count
        let otherRejectedCount = rejectedBaseMaterialReasons.count
            - previousRejectedCount - propertyRejectedCount
            - currentRejectedCount
        let propertyLayerIDs = layerIDs(matching: {
            if case .userProperty = $0 { return true }
            return false
        })
        var lines = [
            "authoredMaterialColorCount: \(authoredMaterialColors.count)",
            "sourceMaterialAlphaBindingCount: \(sourceMaterialAlphaByLayerID.count)",
            "sourceMaterialAlphaPropertyBindingCount: \(sourceMaterialAlphaPropertyTargets.count)",
            "mediaThumbnailCurrentBindingCount: \(currentLayerIDs.count)",
            "mediaThumbnailCurrentBindingLayerIDs: "
                + currentLayerIDs.sorted().map(String.init).joined(separator: ","),
            "mediaThumbnailCurrentBaseMaterialBindingCount: "
                + "\(currentLayerIDs.count)",
            "mediaThumbnailPreviousBindingCount: \(previousLayerIDs.count)",
            "mediaThumbnailPreviousBindingLayerIDs: "
                + previousLayerIDs.sorted().map(String.init).joined(separator: ","),
            "mediaThumbnailPreviousBaseMaterialBindingCount: "
                + "\(previousLayerIDs.count)",
            "mediaThumbnailCurrentBaseMaterialRejectedCount: "
                + "\(currentRejectedCount)",
            "mediaThumbnailPreviousBaseMaterialRejectedCount: "
                + "\(previousRejectedCount)",
            "baseMaterialUserPropertyBindingCount: \(propertyLayerIDs.count)",
            "baseMaterialUserPropertyBindingLayerIDs: "
                + propertyLayerIDs.sorted().map(String.init).joined(separator: ","),
            "baseMaterialUserPropertyRejectedCount: \(propertyRejectedCount)",
            "baseMaterialProviderOtherRejectedCount: \(otherRejectedCount)",
            "mediaThumbnailBaseMaterialRejectedCount: "
                + "\(currentRejectedCount + previousRejectedCount)",
            "baseMaterialProviderRejectedCount: "
                + "\(rejectedBaseMaterialReasons.count)",
        ]
        lines.append(contentsOf: baseMaterialBindings.values.sorted(by: {
            $0.layerID < $1.layerID
        }).compactMap { binding in
            guard let identity = binding.provider.userPropertyIdentity else {
                return nil
            }
            return "baseMaterialUserPropertyBinding: layer=\(binding.layerID) "
                + "identity=\(identity.reportToken) source=\(binding.source.rawValue) "
                + "slot=\(binding.slotIndex)"
        })
        return lines
    }

    private func layerIDs(for provider: BaseMaterialBinding.Provider) -> Set<Int> {
        layerIDs(matching: { $0 == provider })
    }

    private func layerIDs(
        matching predicate: (BaseMaterialBinding.Provider) -> Bool
    ) -> Set<Int> {
        Set(baseMaterialBindings.compactMap { layerID, binding in
            predicate(binding.provider) ? layerID : nil
        })
    }
}

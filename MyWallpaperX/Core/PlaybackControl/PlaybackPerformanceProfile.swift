import Foundation

nonisolated struct AnimationFrameRate: RawRepresentable, Equatable, Sendable {
    static let minimum = 10
    static let maximum = 120
    static let standard = Self(rawValue: 60)!

    let rawValue: Int

    init?(rawValue: Int) {
        guard (Self.minimum...Self.maximum).contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    static func legacyValue(_ rawValue: Int?) -> Int? {
        rawValue == 30 || rawValue == 60 ? rawValue : nil
    }
}

nonisolated enum WebFrameRateMode: RawRepresentable, Equatable, Sendable {
    case display
    case followAnimationFrameRate
    case fixed(AnimationFrameRate)

    init?(rawValue: String) {
        switch rawValue {
        case "display": self = .display
        case "followAnimationFrameRate": self = .followAnimationFrameRate
        default:
            let prefix = "fixed:"
            guard rawValue.hasPrefix(prefix),
                  let value = Int(rawValue.dropFirst(prefix.count)),
                  let fps = AnimationFrameRate(rawValue: value) else { return nil }
            self = .fixed(fps)
        }
    }

    var rawValue: String {
        switch self {
        case .display: "display"
        case .followAnimationFrameRate: "followAnimationFrameRate"
        case .fixed(let fps): "fixed:\(fps.rawValue)"
        }
    }
}

nonisolated enum ScenePostProcessingMode: String, Sendable {
    case disabled
    case enabled
    case ultra
    case ultraDisplayHDR = "displayHDR"

    var requestsDisplayHDR: Bool { self == .ultraDisplayHDR }
    var preparationMode: Self { self == .ultraDisplayHDR ? .ultra : self }
    var usesHDRWorkingDomain: Bool { preparationMode == .ultra }
    var appliesBloom: Bool { preparationMode != .disabled }
}

nonisolated struct ScenePostProcessingUse: Hashable, Sendable {
    enum Bloom: String, Sendable {
        case disabled, inactive, standard, hdr, unsupported, unavailable
    }

    enum Display: String, Sendable {
        case sdr, noHDRContent, targetUnavailable, limitedHeadroom, edr, unmapped

        var requestedHDR: Bool {
            switch self {
            case .sdr, .unmapped: false
            case .noHDRContent, .targetUnavailable, .limitedHeadroom, .edr: true
            }
        }
    }

    let hdrWorkingSpace: Bool
    var bloom: Bloom
    let display: Display
}

nonisolated enum SceneShadowQuality: String, Sendable {
    case disabled
    case low
    case medium
    case high
    case adaptive = "ultra"

    var isEnabled: Bool { self != .disabled }

    var directionalDimensionLimit: Int? {
        switch self {
        case .disabled: nil
        case .low: 512
        case .medium: 1024
        case .high: 2048
        case .adaptive: 4096
        }
    }
}

nonisolated enum SceneShadowUse: Hashable, Sendable {
    enum Family: String, Sendable { case directional, point, spot }
    enum Limit: String, Sendable { case receiverExtent, lightFamily, reduced }

    struct Map: Hashable, Sendable {
        let family: Family
        let face: Int?
        var limit: Limit? = nil
    }

    case disabled
    case noReceiver
    case unavailable
    case active([Map])
}

nonisolated enum SceneVolumeUse: Hashable, Sendable {
    enum Point: String, Hashable, Sendable { case analytic, fourPoint, sixPoint, unavailable }

    struct Rendered: Hashable, Sendable {
        var point: Point?
        var spot = false
    }

    case disabled
    case rendered(Rendered)
}

nonisolated struct SceneTextureUse: Hashable, Sendable {
    enum Reason: String, Sendable {
        case highQuality
        case authoredMip
        case projection
        case alreadyFits
        case preservedPixels
        case noEligibleMip
        case smallerMipUnavailable
        case resampledColor
    }

    struct Binding: Hashable, Sendable {
        let width: Int
        let height: Int
        let baseMip: Int
        let mipCount: Int
        let reason: Reason

        var isReduced: Bool { baseMip > 0 || reason == .resampledColor }
    }

    var reduced: Binding?
    var retained: Binding?
}

nonisolated struct SceneTextureUseSample: Hashable, Sendable {
    let revision: UInt64
    var propertyRevision: UInt64?
    var bindings = SceneTextureUse()
}

nonisolated struct SceneFrameRenderUse: Equatable, Sendable {
    let rasterSampleCount: Int?
    let didFailMultisamplePreparation: Bool
    let shadow: SceneShadowUse?
    var volume: SceneVolumeUse? = nil
    var textures: SceneTextureUseSample? = nil
    var postProcessing: ScenePostProcessingUse? = nil
    var reflection: SceneReflectionUse? = nil
    var terminalRasterSampleCount: Int? = nil
}

nonisolated enum SceneVolumeLightingQuality: String, Sendable {
    case disabled
    case enabled
    case ultra

    var isEnabled: Bool { self != .disabled }
}

nonisolated enum SceneReflectionUse: String, Hashable, Sendable {
    case disabled, cleared, inactive, waitingForHistory, unavailable, live

    var isEnabled: Bool { self != .disabled && self != .cleared }
}

nonisolated enum SceneReflectionQuality: String, Sendable {
    case disabled
    case enabled
}

nonisolated enum SceneTextureQuality: String, CaseIterable, Sendable {
    case automatic = "auto"
    case full = "quality"
    case performance

    var ordinaryColorMipLongEdge: Int? { self == .performance ? 2_048 : nil }
}

nonisolated enum SceneAntiAliasingMode: String, CaseIterable, Sendable {
    case none
    case msaa2
    case msaa4

    var sampleCount: Int {
        switch self {
        case .none: 1
        case .msaa2: 2
        case .msaa4: 4
        }
    }
}

nonisolated struct SceneRenderQuality: Equatable, Sendable {
    var postProcessing: ScenePostProcessingMode = .ultra
    var shadows: SceneShadowQuality = .adaptive
    var volumeLighting: SceneVolumeLightingQuality = .enabled
    var reflections: SceneReflectionQuality = .enabled
    var textures: SceneTextureQuality = .full
    var antiAliasing: SceneAntiAliasingMode = .none

    var preparationQuality: Self {
        var quality = self
        quality.postProcessing = postProcessing.preparationMode
        return quality
    }
}

nonisolated enum SceneReflectionInPlaceSupport: String, Sendable {
    case none
    case prepared
    case noReceiver
}

nonisolated enum ScenePostProcessingInPlaceSupport: String, Sendable {
    case none
    case standardBloom
    case noBloom

    func satisfies(_ requested: ScenePostProcessingMode, prepared: ScenePostProcessingMode) -> Bool {
        requested.preparationMode == prepared.preparationMode
            || (self != .none && !prepared.usesHDRWorkingDomain && !requested.usesHDRWorkingDomain)
    }
}

nonisolated enum SceneVolumeInPlaceSupport: String, Sendable {
    case none
    case noProducer
    case pointLight
    case pointBothOrders
    case spotlight

    func satisfies(_ requested: SceneVolumeLightingQuality, prepared: SceneVolumeLightingQuality) -> Bool {
        if requested == prepared { return true }
        switch self {
        case .none: return false
        case .noProducer: return true
        case .pointLight: return prepared.isEnabled && requested == .disabled
        case .pointBothOrders, .spotlight: return prepared.isEnabled
        }
    }
}

nonisolated enum SceneShadowInPlaceSupport: String, Sendable {
    case none
    case enabledTiers
    case allTiers

    func permits(_ requested: SceneShadowQuality) -> Bool {
        self == .allTiers || (self == .enabledTiers && requested.isEnabled)
    }
}

nonisolated struct SceneRenderPreparation: Equatable, Sendable {
    let quality: SceneRenderQuality
    let inPlaceReflectionSupport: SceneReflectionInPlaceSupport
    let inPlacePostProcessingSupport: ScenePostProcessingInPlaceSupport
    let inPlaceVolumeSupport: SceneVolumeInPlaceSupport
    let hasNoPotentialShadowMaps: Bool
    let inPlaceShadowSupport: SceneShadowInPlaceSupport
    let hasNoTierSensitiveTextures: Bool
    let canSwitchPreparedMSAA: Bool

    init(quality: SceneRenderQuality, inPlaceReflectionSupport: SceneReflectionInPlaceSupport = .none,
         inPlacePostProcessingSupport: ScenePostProcessingInPlaceSupport = .none,
         inPlaceVolumeSupport: SceneVolumeInPlaceSupport = .none, hasNoPotentialShadowMaps: Bool = false,
         inPlaceShadowSupport: SceneShadowInPlaceSupport = .none, hasNoTierSensitiveTextures: Bool = false,
         canSwitchPreparedMSAA: Bool = false) {
        self.quality = quality.preparationQuality
        self.inPlaceReflectionSupport = inPlaceReflectionSupport
        self.inPlacePostProcessingSupport = inPlacePostProcessingSupport
        self.inPlaceVolumeSupport = inPlaceVolumeSupport
        self.hasNoPotentialShadowMaps = hasNoPotentialShadowMaps
        self.inPlaceShadowSupport = inPlaceShadowSupport
        self.hasNoTierSensitiveTextures = hasNoTierSensitiveTextures
        self.canSwitchPreparedMSAA = canSwitchPreparedMSAA
    }

    func satisfiesPostProcessing(_ requested: ScenePostProcessingMode) -> Bool {
        inPlacePostProcessingSupport.satisfies(requested, prepared: quality.postProcessing)
    }

    func satisfiesVolumeLighting(_ requested: SceneVolumeLightingQuality) -> Bool {
        inPlaceVolumeSupport.satisfies(requested, prepared: quality.volumeLighting)
    }

    func satisfiesShadows(_ requested: SceneShadowQuality) -> Bool {
        hasNoPotentialShadowMaps || quality.shadows == requested || inPlaceShadowSupport.permits(requested)
    }

    func satisfies(_ requested: SceneRenderQuality) -> Bool {
        guard satisfiesPostProcessing(requested.postProcessing),
              satisfiesVolumeLighting(requested.volumeLighting),
              satisfiesShadows(requested.shadows) else { return false }
        var needed = requested
        needed.postProcessing = quality.postProcessing
        needed.volumeLighting = quality.volumeLighting
        needed.shadows = quality.shadows
        if hasNoTierSensitiveTextures { needed.textures = quality.textures }
        if canSwitchPreparedMSAA && requested.antiAliasing == .none { needed.antiAliasing = quality.antiAliasing }
        if inPlaceReflectionSupport != .none {
            needed.reflections = quality.reflections
        }
        return quality == needed
    }
}

nonisolated enum SceneQualityPreset: String, CaseIterable, Sendable {
    case low
    case medium
    case high
    case ultra

    func apply(to preference: inout PlaybackQualityPreference) {
        let settings = projection
        preference.animationFrameRate = settings.animationFrameRate
        preference.scene = settings.scene
    }

    static func matching(_ preference: PlaybackQualityPreference) -> Self? {
        allCases.first { preset in
            let settings = preset.projection
            return settings.animationFrameRate == preference.animationFrameRate && settings.scene == preference.scene
        }
    }

    private var projection: (animationFrameRate: AnimationFrameRate, scene: SceneRenderQuality) {
        let (fps, postProcessing, shadows, reflections, antiAliasing): (
            Int, ScenePostProcessingMode, SceneShadowQuality, SceneReflectionQuality, SceneAntiAliasingMode
        ) = switch self {
        case .low: (25, .disabled, .low, .disabled, .none)
        case .medium: (30, .enabled, .medium, .enabled, .none)
        case .high: (30, .enabled, .high, .enabled, .msaa2)
        case .ultra: (60, .ultra, .adaptive, .enabled, .msaa2)
        }
        return (AnimationFrameRate(rawValue: fps)!, .init(postProcessing: postProcessing, shadows: shadows,
            volumeLighting: self == .ultra ? .ultra : .enabled,
            reflections: reflections, textures: .full, antiAliasing: antiAliasing))
    }
}

nonisolated struct PlaybackQualityPreference: Equatable, Sendable {
    static let userDefaultsKey = "mwx.playback.quality"
    static let defaults = Self(animationFrameRate: .standard, webFrameRateMode: .display)
    static let legacyFrameRateKey = "mwx.playback.performanceProfile"
    private static let legacySceneDisplayHDRKey = "sceneHDRDisplayEnabled"

    var animationFrameRate: AnimationFrameRate
    var webFrameRateMode: WebFrameRateMode
    var scene: SceneRenderQuality = .init()
    var keepsLegacySceneDecodeLimit = false

    var webFrameRateSuggestion: Int? {
        switch webFrameRateMode {
        case .display: nil
        case .followAnimationFrameRate: animationFrameRate.rawValue
        case .fixed(let fps): fps.rawValue
        }
    }

    static var current: Self { read(from: .standard) }

    static func read(from defaults: UserDefaults) -> Self {
        let record = defaults.dictionary(forKey: userDefaultsKey)
        let fps = record == nil
            ? AnimationFrameRate.legacyValue(defaults.integer(forKey: legacyFrameRateKey))
            : record?["animationFramesPerSecond"] as? Int
        let postProcessing = (record?["scenePostProcessingMode"] as? String)
            .flatMap(ScenePostProcessingMode.init(rawValue:))
            ?? (defaults.object(forKey: legacySceneDisplayHDRKey) as? Bool == true ? .ultraDisplayHDR : .ultra)
        return Self(
            animationFrameRate: fps.flatMap(AnimationFrameRate.init(rawValue:)) ?? .standard,
            webFrameRateMode: (record?["webFrameRateMode"] as? String)
                .flatMap(WebFrameRateMode.init(rawValue:)) ?? .display,
            scene: .init(
                postProcessing: postProcessing,
                shadows: (record?["sceneShadowQuality"] as? String)
                    .flatMap(SceneShadowQuality.init(rawValue:)) ?? .adaptive,
                volumeLighting: (record?["scenePointVolumeQuality"] as? String)
                    .flatMap(SceneVolumeLightingQuality.init(rawValue:)) ?? .enabled,
                reflections: (record?["sceneReflectionQuality"] as? String)
                    .flatMap(SceneReflectionQuality.init(rawValue:)) ?? .enabled,
                textures: (record?["sceneTextureQuality"] as? String)
                    .flatMap(SceneTextureQuality.init(rawValue:)) ?? .full,
                antiAliasing: (record?["sceneAntiAliasingMode"] as? String)
                    .flatMap(SceneAntiAliasingMode.init(rawValue:)) ?? .none
            ),
            keepsLegacySceneDecodeLimit: (record?["keepsLegacySceneDecodeLimit"] as? Bool) ?? (fps == 30)
        )
    }

    func write(to defaults: UserDefaults) {
        defaults.set([
            "animationFramesPerSecond": animationFrameRate.rawValue,
            "keepsLegacySceneDecodeLimit": keepsLegacySceneDecodeLimit,
            "webFrameRateMode": webFrameRateMode.rawValue,
            "scenePostProcessingMode": scene.postProcessing.rawValue,
            "sceneShadowQuality": scene.shadows.rawValue,
            "scenePointVolumeQuality": scene.volumeLighting.rawValue,
            "sceneReflectionQuality": scene.reflections.rawValue,
            "sceneTextureQuality": scene.textures.rawValue,
            "sceneAntiAliasingMode": scene.antiAliasing.rawValue,
        ], forKey: Self.userDefaultsKey)
    }
}

import Foundation
import Metal

struct SceneResolvedMaterialExecutionCapabilityCatalog {}
enum SceneTextureLoadPurpose: String { case straightAlbedo, premultipliedColor, normal }
struct SceneAssetTextureIdentity: Hashable { let path: String; let purpose: SceneTextureLoadPurpose }
enum SceneAssetTextureLaunchState { case unavailable }
enum TestProvider: Hashable { case sceneBackground(consumerLayerID: Int) }
enum TestReference: Hashable { case asset(String), provider(TestProvider), unavailable }
struct TestSampler {
    // Prepared typed facts supplied by the external compiler boundary. This
    // does not replace or test production shader-purpose derivation.
    let purposes: [TestReference: SceneTextureLoadPurpose]
}
enum SceneResolvedMaterialShaderSchema {
    typealias Sampler = TestSampler
    static func purpose(for reference: TestReference, sampler: TestSampler) -> SceneTextureLoadPurpose? {
        sampler.purposes[reference]
    }
}
enum SceneDynamicTarget: Hashable {
    enum CameraField { case zoom, generalZoom }
    enum LayerField { case scale, angles, perspective, size }
    enum ParticleField { case size }

    case declaredLive
    case declaredInactive
    case camera(CameraField)
    case layer(Int, LayerField)
    case particle(Int, ParticleField)

    var rawValue: String { String(describing: self) }
}
struct TestTemplate {
    struct Slot { struct Candidate { let reference: TestReference }; let candidates: [Candidate] }
    struct UniformDeclaration {
        struct Dynamic: Hashable { let target: SceneDynamicTarget }
        enum Value { case staticExact, dynamic(Dynamic) }
        let value: Value
    }
    let textureSlots: [Slot?]
    let bindsImageLayerColor: Bool
    var sourceLighting: Bool? = nil
    var uniformDeclarations: [UniformDeclaration] = []
    var fixture = TestVariantFixture()
}
struct TestVariantFixture {
    var schemaAccepted = true
    var precompileAccepted = true
    var allEntriesReady = true
    var variants: [SceneResolvedMaterialVariantCache.Variant] = []
    var preparedDynamicUniforms: Set<TestTemplate.UniformDeclaration.Dynamic> = []
    var hasSceneEnvironmentConsumer = false
}
struct SceneResolvedMaterialRuntimeCatalog {
    struct Entry {
        struct Key { let reportToken: String }
        enum Value {
            case template(TestTemplate, textureFormatSlots: Result<Set<Int>, TestError>)
            case failure(String)
        }
        struct WithoutEnvironment {
            let template: TestTemplate
            let textureFormatSlots: Result<Set<Int>, TestError>
            var formatSeedSamplers: [Int: TestSampler] = [:]
        }
        let key: Key
        let entry: Value
        let sharedModelPath: String?
        var capturesMainTarget = false
        var formatSeedSamplers: [Int: TestSampler] = [:]
        var withoutEnvironment: WithoutEnvironment? = nil
    }
    let sourceMaterialTargetFormat = TestColorFormat()
    let userPropertyDemands: Set<Never> = []
    let systemProviderDemands: Set<Never> = []
    var sourceMaterialEntries: [Int: Entry] = [:]
}
struct SceneMaterialAssetTextureCatalog {
    struct ConditionalAsset {
        let input: SceneResourceView.FileInput
        let conditions: SceneTextureAtlasConditions
        let selection: Set<UInt32>
        let identities: Set<SceneAssetTextureIdentity>
    }
    let launchFormatFacts = 0
    let launchStates = 0
}
struct SceneResolvedMaterialVariantCache {
    struct Frontend { let planAvailable: Bool }
    struct Variant {
        struct Binding {
            struct Light: Hashable { let isPoint: Bool; let name: String }
            enum Host: Hashable { case lightAmbientColor, sourceDirectLight(Light) }
            enum Source { case host(Host), unused }
            struct Field { var arrayCount: Int? = nil }
            let source: Source
            var field = Field()
        }
        struct PreparedAssembly {
            let frontendProgram: Frontend
        }
        struct TextureSelectionFacts { let candidatePurposes: [Int: Set<SceneTextureLoadPurpose>] }
        let activeSamplers: [Int: TestSampler]
        let preparedAssembly: PreparedAssembly
        var preparedUniformBindings: [Binding] = []
        var textureSelectionFacts: TextureSelectionFacts {
            .init(candidatePurposes: activeSamplers.mapValues { Set($0.purposes.values) })
        }
    }
    struct Envelope {
        let allEntriesReady: Bool
        let variants: [Variant]
        let dynamicUniforms: Set<TestTemplate.UniformDeclaration.Dynamic>
    }
    let fixture: TestVariantFixture
    var hasAudioSpectrumConsumer: Bool { false }
    var hasSceneEnvironmentConsumer: Bool { fixture.hasSceneEnvironmentConsumer }
    static func launchValidated(template: TestTemplate,
                                textureFormatSlots: Result<Set<Int>, TestError>, maximumVariantCount: Int,
                                assetFormatFacts: Int, formatSeedSamplers: [Int: TestSampler]) -> Result<Self, TestError> {
        if case let .failure(failure) = textureFormatSlots { return .failure(failure) }
        return template.fixture.schemaAccepted ? .success(.init(fixture: template.fixture))
            : .failure(.controlledSchemaFailure)
    }
    func precompileLaunchEnvelope(implicitFramebufferIdentity: String?, outputIsRGBA8Unorm: Bool,
                                 assetStates: Int) -> Result<Void, TestError> {
        fixture.precompileAccepted ? .success(()) : .failure(.controlledPrecompileFailure)
    }
    func launchEnvelopeCapabilitySnapshot() -> Envelope {
        .init(allEntriesReady: fixture.allEntriesReady, variants: fixture.variants,
            dynamicUniforms: fixture.preparedDynamicUniforms)
    }
}
enum TestError: Error { case controlledSchemaFailure, controlledPrecompileFailure }
typealias SceneResolvedMaterialTemplate = TestTemplate
typealias SceneResolvedMaterialFailure = TestError
typealias SceneResolvedMaterialCompiledVariant = SceneResolvedMaterialVariantCache.Variant
enum SceneResolvedMaterialProgram { typealias HostUniform = SceneResolvedMaterialCompiledVariant.Binding.Host }
final class SceneResolvedMaterialPassEncoder {
    struct WarmupPlan {
        init?(identity: String,
              prepared: SceneResolvedMaterialVariantCache.Variant.PreparedAssembly,
              pixelFormat: MTLPixelFormat, writeMask: MTLColorWriteMask, device: MTLDevice) {
            // Fault injection at the external pipeline boundary only.
            guard prepared.frontendProgram.planAvailable else { return nil }
        }
    }
    struct Report { let failedKeyCount: Int; let readyKeyCount: Int }
    var reportOverride: Report?
    private(set) var warmupCalls = 0
    private(set) var warmupPlanCount = 0
    func warmup(_ plans: [WarmupPlan]) -> Report {
        warmupCalls += 1
        warmupPlanCount += plans.count
        return reportOverride ?? .init(failedKeyCount: 0, readyKeyCount: plans.count)
    }
}
struct TestFrameInput {
    enum Identity { case sceneEnvironment }
    enum Status { case ready, unavailable, incomplete, absent }
    let status: Status?
    var textureSnapshot: Self { self }
    func lookup(_ identity: Identity) -> Status? { status }
}
struct SceneResolvedMaterialProgramFinalizer {
    static func finalize(_ input: TestFrameInput, variantCache: SceneResolvedMaterialVariantCache) -> String {
        variantCache.hasSceneEnvironmentConsumer ? "primary" : "withoutEnvironment"
    }
}
final class SceneResolvedMaterialRuntimeBridge {
    typealias LogSink = (String) -> Void
    struct PreparedSourceMaterial {
        enum OutputDomain: Equatable { case sampledAsset(SceneAssetTextureIdentity), baseImage, capturedMain }
        let declaredDynamicTargets: Set<SceneDynamicTarget>
        let bindsImageLayerColor: Bool
        let requiresSceneEnvironment: Bool
        let outputDomain: OutputDomain
        let sharedModelPath: String?
        let directLightSlots: (point: Int, spot: Int)
        let bindFrame: (TestFrameInput) -> String
        init(declaredDynamicTargets: Set<SceneDynamicTarget>,
             hasAudioSpectrumConsumer _: Bool, requiresSceneEnvironment: Bool,
             bindFrame: @escaping (TestFrameInput) -> String, pixelFormat: MTLPixelFormat,
             outputDomain: OutputDomain, sharedModelPath: String?, bindsImageLayerColor: Bool,
             directLightSlots: (point: Int, spot: Int) = (0, 0)) {
            self.declaredDynamicTargets = declaredDynamicTargets
            self.bindsImageLayerColor = bindsImageLayerColor
            self.requiresSceneEnvironment = requiresSceneEnvironment
            self.outputDomain = outputDomain
            self.sharedModelPath = sharedModelPath
            self.directLightSlots = directLightSlots
            self.bindFrame = bindFrame
        }
    }
    struct Submissions {
        struct Executor { let materialEncoder: SceneResolvedMaterialPassEncoder? }
        let executor: Executor? = nil
        let logSink: LogSink = { _ in }
    }
    let submissions = Submissions()
    var sourceMaterials: [Int: PreparedSourceMaterial] = [:]
    init(userPropertyDemands: Set<Never>, systemProviderDemands: Set<Never>,
         capabilities: SceneResolvedMaterialExecutionCapabilityCatalog,
         assets: SceneMaterialAssetTextureCatalog, device: MTLDevice,
         terminalSamples: Int, visibleExecutionRootLayerIDs: Set<Int>, capturesExecutionObservations: Bool) {}
}

enum ScenePreparedSourceMaterialChecks {
    static func run(device: MTLDevice, results: inout [String: [String: Any]]) {
        // External prepared variant metadata drives the whole production source
        // owner. No copied admission predicate or shader/GPU surrogate is run.
        let colorReference = TestReference.asset("materials/renamed-color.png")
        let colorSlot = TestTemplate.Slot(candidates: [.init(reference: colorReference)])
        func variant(samplerZero: TestSampler? = nil,
                     otherSampler: Bool = false, planAvailable: Bool = true, usesLight: Bool = false)
            -> SceneResolvedMaterialVariantCache.Variant {
            var samplers: [Int: TestSampler] = [:]
            if let samplerZero { samplers[0] = samplerZero }
            if otherSampler { samplers[2] = .init(purposes: [colorReference: .normal]) }
            return .init(activeSamplers: samplers, preparedAssembly: .init(
                frontendProgram: .init(planAvailable: planAvailable)),
                preparedUniformBindings: usesLight ? [.init(source: .host(.lightAmbientColor))] : [])
        }
        let colorSampler = TestSampler(purposes: [colorReference: .straightAlbedo])
        let unknownSampler = TestSampler(purposes: [:])
        let normalSampler = TestSampler(purposes: [colorReference: .normal])
        let inactiveVariants = [variant(), variant()]
        let activeVariants = [variant(samplerZero: colorSampler),
                              variant(samplerZero: colorSampler)]
        func sourceCase(_ name: String,
                        variants: [SceneResolvedMaterialVariantCache.Variant],
                        slots: [TestTemplate.Slot?]? = nil,
                        uniformDeclarations: [TestTemplate.UniformDeclaration] = [],
                        preparedDynamicUniforms: Set<TestTemplate.UniformDeclaration.Dynamic> = [],
                        hasSceneEnvironmentConsumer: Bool = false, bindsImageLayerColor: Bool = false,
                        allEntriesReady: Bool = true, schemaAccepted: Bool = true,
                        precompileAccepted: Bool = true,
                        capturesMainTarget: Bool = false,
                        sourceLighting: Bool? = nil,
                        withoutEnvironment: TestTemplate? = nil,
                        warmupReport: SceneResolvedMaterialPassEncoder.Report? = nil) {
            let template = TestTemplate(textureSlots: slots ?? [colorSlot], bindsImageLayerColor: bindsImageLayerColor,
                sourceLighting: sourceLighting, uniformDeclarations: uniformDeclarations,
                fixture: .init(schemaAccepted: schemaAccepted,
                    precompileAccepted: precompileAccepted, allEntriesReady: allEntriesReady,
                    variants: variants, preparedDynamicUniforms: preparedDynamicUniforms,
                    hasSceneEnvironmentConsumer: hasSceneEnvironmentConsumer))
            let catalog = SceneResolvedMaterialRuntimeCatalog(sourceMaterialEntries: [17: .init(
                key: .init(reportToken: "source:17:renamed-owned-source"),
                entry: .template(template, textureFormatSlots: .success([])),
                sharedModelPath: "models/renamed-source.json", capturesMainTarget: capturesMainTarget,
                withoutEnvironment: withoutEnvironment.map { .init(template: $0, textureFormatSlots: .success([])) })])
            let encoder = SceneResolvedMaterialPassEncoder()
            encoder.reportOverride = warmupReport
            var logs: [String] = []
            let prepared = ScenePreparedDeviceResources.prepareSourceMaterialPrograms(
                catalog: catalog, assets: .init(), device: device, encoder: encoder,
                logSink: { logs.append($0) })
            var domain = "absent", sampledPath = "", sampledPurpose = ""
            if let value = prepared[17] {
                switch value.outputDomain {
                case .baseImage: domain = "baseImage"
                case .capturedMain: domain = "capturedMain"
                case let .sampledAsset(identity):
                    domain = "sampledAsset"
                    sampledPath = identity.path
                    sampledPurpose = identity.purpose.rawValue
                }
            }
            results[name] = [
                "preparedCount": prepared.count, "outputDomain": domain,
                "sampledPath": sampledPath, "sampledPurpose": sampledPurpose,
                "sharedModelPath": prepared[17]?.sharedModelPath ?? "",
                "declaredDynamicTargets": prepared[17]?.declaredDynamicTargets.map(\.rawValue).sorted() ?? [],
                "requiresSceneEnvironment": prepared[17]?.requiresSceneEnvironment ?? false,
                "warmupCalls": encoder.warmupCalls, "warmupPlanCount": encoder.warmupPlanCount,
                "reasons": logs.compactMap { $0.components(separatedBy: " reason=").dropFirst().first },
                "bindsImageLayerColor": prepared[17]?.bindsImageLayerColor ?? false,
                "selections": [TestFrameInput.Status.ready, .unavailable, .incomplete, .absent, nil].compactMap {
                    prepared[17]?.bindFrame(.init(status: $0))
                },
            ]
        }
        sourceCase("sourceInactive", variants: inactiveVariants)
        sourceCase("sourcePreparedTargets", variants: inactiveVariants, uniformDeclarations: [
            .init(value: .dynamic(.init(target: .declaredLive))),
            .init(value: .dynamic(.init(target: .declaredInactive))),
            .init(value: .staticExact),
        ], preparedDynamicUniforms: [.init(target: .declaredLive)], hasSceneEnvironmentConsumer: true, bindsImageLayerColor: true)
        sourceCase("sourceInactiveNoCandidate", variants: inactiveVariants, slots: [])
        sourceCase("sourceOtherSamplerOnly", variants: [variant(otherSampler: true),
                                                         variant(otherSampler: true)])
        sourceCase("sourceActiveSamePurpose", variants: activeVariants)
        sourceCase("sourceActiveUnknownPurpose", variants: [variant(samplerZero: unknownSampler)])
        sourceCase("sourceActiveConflictingPurposes", variants: [activeVariants[0],
            variant(samplerZero: normalSampler)])
        sourceCase("sourceMixedActiveInactive", variants: [activeVariants[0], inactiveVariants[0]])
        sourceCase("sourceIncompleteEnvelope", variants: inactiveVariants, allEntriesReady: false)
        sourceCase("sourceEmptyEnvelope", variants: [])
        sourceCase("sourceSchemaFailure", variants: inactiveVariants, schemaAccepted: false)
        sourceCase("sourcePrecompileFailure", variants: inactiveVariants, precompileAccepted: false)
        sourceCase("sourceActiveMissingCandidate", variants: activeVariants, slots: [])
        sourceCase("sourcePlanFailure", variants: [variant(planAvailable: false), inactiveVariants[0]])
        sourceCase("sourceWarmupFailure", variants: inactiveVariants,
                   warmupReport: .init(failedKeyCount: 1, readyKeyCount: 1))
        sourceCase("sourceWarmupNoReady", variants: inactiveVariants,
                   warmupReport: .init(failedKeyCount: 0, readyKeyCount: 0))
        let mainReference = TestReference.provider(.sceneBackground(consumerLayerID: 17))
        let mainSampler = TestSampler(purposes: [mainReference: .premultipliedColor])
        let mainSlot = TestTemplate.Slot(candidates: [.init(reference: mainReference)])
        let mainSlots: [TestTemplate.Slot?] = [mainSlot] + Array(repeating: nil, count: 7)
        let mainVariants = [variant(samplerZero: mainSampler),
                            variant(samplerZero: mainSampler)]
        sourceCase("sourceCapturedMain", variants: mainVariants, slots: mainSlots, capturesMainTarget: true)
        sourceCase("sourceCapturedInactive", variants: [mainVariants[0], inactiveVariants[0]],
                   slots: mainSlots, capturesMainTarget: true)
        sourceCase("sourceCapturedWrongPurpose", variants: activeVariants,
                   slots: mainSlots, capturesMainTarget: true)
        sourceCase("sourceCapturedOtherSampler", variants: [variant(samplerZero: mainSampler,
                   otherSampler: true)], slots: mainSlots, capturesMainTarget: true)
        let wrongMain = TestTemplate.Slot(candidates: [.init(reference: .provider(.sceneBackground(consumerLayerID: 99)))])
        sourceCase("sourceCapturedWrongConsumer", variants: mainVariants,
                   slots: [wrongMain] + Array(repeating: nil, count: 7), capturesMainTarget: true)
        sourceCase("sourceCapturedAsset", variants: activeVariants, capturesMainTarget: true)
        sourceCase("sourceCapturedMissing", variants: mainVariants, slots: [], capturesMainTarget: true)
        sourceCase("sourceCapturedWarmupFailure", variants: mainVariants, slots: mainSlots,
                   capturesMainTarget: true, warmupReport: .init(failedKeyCount: 1, readyKeyCount: 1))
        let lit = variant(samplerZero: colorSampler, usesLight: true)
        func fallback(variants: [SceneResolvedMaterialVariantCache.Variant], readsEnvironment: Bool = false) -> TestTemplate {
            .init(textureSlots: [colorSlot], bindsImageLayerColor: true, sourceLighting: true,
                  fixture: .init(variants: variants,
                    preparedDynamicUniforms: [.init(target: .declaredInactive)],
                    hasSceneEnvironmentConsumer: readsEnvironment))
        }
        let fallbackCases = [
            ("sourceFallback", fallback(variants: [lit])),
            ("sourceFallbackStillReadsEnvironment", fallback(variants: [lit], readsEnvironment: true)),
            ("sourceFallbackChangesDomain", fallback(variants: [variant(usesLight: true)])),
        ]
        for (name, candidate) in fallbackCases {
            sourceCase(name, variants: [lit], preparedDynamicUniforms: [.init(target: .declaredLive)],
                       hasSceneEnvironmentConsumer: true, bindsImageLayerColor: true,
                       sourceLighting: true, withoutEnvironment: candidate)
        }
        var lightColor = lit
        lightColor.preparedUniformBindings.append(.init(source: .host(.sourceDirectLight(
            .init(isPoint: true, name: "color"))), field: .init(arrayCount: 2)))
        var lightOrigin = lit
        lightOrigin.preparedUniformBindings.append(.init(source: .host(.sourceDirectLight(
            .init(isPoint: true, name: "origin"))), field: .init(arrayCount: 2)))
        sourceCase("sourceFallbackChangesLightingFields", variants: [lightColor],
                   preparedDynamicUniforms: [.init(target: .declaredLive)], hasSceneEnvironmentConsumer: true,
                   bindsImageLayerColor: true, sourceLighting: true,
                   withoutEnvironment: fallback(variants: [lightOrigin]))
    }
}

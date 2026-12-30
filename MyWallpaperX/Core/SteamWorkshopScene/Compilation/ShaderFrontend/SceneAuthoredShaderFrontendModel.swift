import Foundation

/// A source-pair proof that an inactive, default-free texture Resolution is
/// used only by one paired UV normalization. Its missing value is prepared
/// separately from real texture resources; no sampler binding is invented.
nonisolated struct SceneAuthoredShaderNeutralTextureResolutionFact: Hashable {
    let resolutionSlot: Int

    var resolutionUniformName: String { "g_Texture\(resolutionSlot)Resolution" }
}

nonisolated struct SceneAuthoredShaderFrontendDiagnostic: Equatable {
    nonisolated enum Code: String {
        case invalidEncoding
        case sourceTooLarge
        case tokenBudgetExceeded
        case unterminatedComment
        case unterminatedDirective
        case unsupportedDirective
        case malformedDefine
        case invalidToken
        case unbalancedDelimiter
        case unsupportedDeclaration
        case duplicateDeclaration
        case stageLinkMismatch
        case missingMain
        case duplicateMain
        case unsupportedControlFlow
        case dynamicLoop
        case loopBudgetExceeded
        case recursiveFunction
        case unsupportedAttribute
        case unsupportedSampler
        case unsupportedType
        case invalidUniformLayout
    }

    let code: Code
    let message: String
    let stage: SceneShaderContract.StageKind?
    let line: Int?
    let column: Int?
}

/// One stage-qualified immutable scalar producer. The executable integer and
/// Float32 bits are both retained: admission consumes the integer while cache
/// and diagnostic owners can distinguish values whose authored encodings differ.
nonisolated struct SceneAuthoredShaderExactScalarFact: Codable, Hashable, Sendable {
    let stage: SceneShaderContract.StageKind
    let uniformName: String
    let producerName: String
    let value: Int
    let float32BitPattern: UInt32
    let producerValueKind: String
    let producerBindingKeys: [String]
    let shaderBindingKeys: [String]
    let sourcePath: String
    let declarationLine: Int
}

/// Exact scalar facts proven from the resolved runtime producer domain. These
/// facts admit bounded control flow only; the Metal emitter never rewrites or
/// clamps the authored uniform from this projection.
nonisolated struct SceneAuthoredShaderRuntimeLoopBounds: Codable, Hashable, Sendable {
    let vertex: [String: SceneAuthoredShaderExactScalarFact]
    let fragment: [String: SceneAuthoredShaderExactScalarFact]

    static let none = Self(vertex: [:], fragment: [:])

    func values(
        for stage: SceneShaderContract.StageKind
    ) -> [String: SceneAuthoredShaderExactScalarFact] {
        switch stage {
        case .vertex: vertex
        case .fragment: fragment
        }
    }

    /// Test-only/source-frontend convenience. Production material compilation
    /// publishes fully sourced facts through the resolved material resolver.
    init(vertex: [String: Int], fragment: [String: Int]) {
        func facts(
            _ values: [String: Int],
            stage: SceneShaderContract.StageKind
        ) -> [String: SceneAuthoredShaderExactScalarFact] {
            values.mapValues { value in
                .init(
                    stage: stage,
                    uniformName: "test",
                    producerName: "test",
                    value: value,
                    float32BitPattern: Float(value).bitPattern,
                    producerValueKind: "test",
                    producerBindingKeys: [],
                    shaderBindingKeys: [],
                    sourcePath: "test",
                    declarationLine: 0
                )
            }
        }
        self.vertex = Dictionary(uniqueKeysWithValues: facts(vertex, stage: .vertex).map {
            ($0.key, .init(
                stage: $0.value.stage,
                uniformName: $0.key,
                producerName: $0.key,
                value: $0.value.value,
                float32BitPattern: $0.value.float32BitPattern,
                producerValueKind: $0.value.producerValueKind,
                producerBindingKeys: [], shaderBindingKeys: [],
                sourcePath: "test", declarationLine: 0
            ))
        })
        self.fragment = Dictionary(uniqueKeysWithValues: facts(fragment, stage: .fragment).map {
            ($0.key, .init(
                stage: $0.value.stage,
                uniformName: $0.key,
                producerName: $0.key,
                value: $0.value.value,
                float32BitPattern: $0.value.float32BitPattern,
                producerValueKind: $0.value.producerValueKind,
                producerBindingKeys: [], shaderBindingKeys: [],
                sourcePath: "test", declarationLine: 0
            ))
        })
    }

    init(
        vertexFacts: [String: SceneAuthoredShaderExactScalarFact],
        fragmentFacts: [String: SceneAuthoredShaderExactScalarFact]
    ) {
        vertex = vertexFacts
        fragment = fragmentFacts
    }
}

nonisolated enum SceneAuthoredShaderValueType: String, CaseIterable, Codable, Hashable, Sendable {
    case bool
    case int
    case uint
    case float
    case int2
    case int3
    case int4
    case uint2
    case uint3
    case uint4
    case float2
    case float3
    case float4
    case float2x2
    case float3x3
    case float4x4

    init?(authoredName: String) {
        switch authoredName {
        case "bool": self = .bool
        case "int": self = .int
        case "uint": self = .uint
        case "float": self = .float
        case "ivec2": self = .int2
        case "ivec3": self = .int3
        case "ivec4": self = .int4
        case "uvec2": self = .uint2
        case "uvec3": self = .uint3
        case "uvec4": self = .uint4
        case "vec2": self = .float2
        case "vec3": self = .float3
        case "vec4": self = .float4
        case "mat2": self = .float2x2
        case "mat3": self = .float3x3
        case "mat4": self = .float4x4
        case "float2": self = .float2
        case "float3": self = .float3
        case "float4": self = .float4
        default: return nil
        }
    }

    var metalName: String { rawValue }

    var isNumericVector: Bool {
        switch self {
        case .int2, .int3, .int4, .uint2, .uint3, .uint4, .float2, .float3, .float4: true
        default: false
        }
    }

    var glslName: String {
        switch self {
        case .bool, .int, .uint, .float: rawValue
        case .int2: "ivec2"
        case .int3: "ivec3"
        case .int4: "ivec4"
        case .uint2: "uvec2"
        case .uint3: "uvec3"
        case .uint4: "uvec4"
        case .float2: "vec2"
        case .float3: "vec3"
        case .float4: "vec4"
        case .float2x2: "mat2"
        case .float3x3: "mat3"
        case .float4x4: "mat4"
        }
    }

    var alignment: Int {
        switch self {
        case .bool, .int, .uint, .float:
            4
        case .int2, .uint2, .float2, .float2x2:
            8
        case .int3, .int4, .uint3, .uint4, .float3, .float4,
             .float3x3, .float4x4:
            16
        }
    }

    var byteSize: Int {
        switch self {
        case .bool, .int, .uint, .float:
            4
        case .int2, .uint2, .float2:
            8
        case .int3, .int4, .uint3, .uint4, .float3, .float4:
            16
        case .float2x2:
            16
        case .float3x3:
            48
        case .float4x4:
            64
        }
    }
}

/// Declaration shape only. The material host schema proves producer availability.
nonisolated enum SceneAuthoredShaderHostArrayShape {
    nonisolated enum ModernLightField: String, Codable, Equatable, Hashable, Sendable {
        case pointColor = "g_LPoint_Color"
        case pointOrigin = "g_LPoint_Origin"
        case spotColor = "g_LSpot_Color"
        case spotOrigin = "g_LSpot_Origin"
        case spotDirection = "g_LSpot_Direction"

        var isPoint: Bool {
            self == .pointColor || self == .pointOrigin
        }
    }

    nonisolated struct Shape {
        let type: SceneAuthoredShaderValueType
        let counts: ClosedRange<Int>

        func accepts(type: SceneAuthoredShaderValueType, count: Int?) -> Bool {
            guard let count else { return false }
            return type == self.type && counts.contains(count)
        }
    }

    static func modernLight(name: String) -> Shape? {
        guard ModernLightField(rawValue: name) != nil else { return nil }
        return .init(type: .float4, counts: 1 ... 15)
    }

    static func effectLighting(name: String) -> Shape? {
        switch name {
        case "g_LightsPosition": .init(type: .float3, counts: 4 ... 4)
        case "g_LightsColorPremultiplied": .init(type: .float4, counts: 3 ... 3)
        default: nil
        }
    }

    static func isEffectLighting(
        name: String, type: SceneAuthoredShaderValueType, count: Int?
    ) -> Bool {
        effectLighting(name: name)?.accepts(type: type, count: count) == true
    }
}

nonisolated struct SceneAuthoredShaderUniformLayout: Codable, Equatable, Hashable, Sendable {
    static let maximumByteSize = 4_096

    nonisolated struct Field: Codable, Equatable, Hashable, Sendable {
        /// Metal ABI name. It is stage-qualified only when the authored name
        /// is declared by both stages and therefore denotes two stage-local
        /// constant bindings.
        let name: String
        let authoredName: String
        let stage: SceneShaderContract.StageKind?
        let type: SceneAuthoredShaderValueType
        /// Fixed-size host arrays keep their element type while preserving
        /// the authored declaration shape in the uniform ABI.
        let arrayCount: Int?
        let offset: Int

        init(
            name: String,
            authoredName: String? = nil,
            stage: SceneShaderContract.StageKind? = nil,
            type: SceneAuthoredShaderValueType,
            arrayCount: Int? = nil,
            offset: Int
        ) {
            self.name = name
            self.authoredName = authoredName ?? name
            self.stage = stage
            self.type = type
            self.arrayCount = arrayCount
            self.offset = offset
        }

        var storageByteSize: Int {
            type.byteSize * (arrayCount ?? 1)
        }
    }

    let fields: [Field]
    let byteSize: Int

    /// Shared publication check for reflected artifacts and optional replay.
    /// Validate an array's bound before computing its storage size.
    var isValid: Bool { validate(requiresProgramOrder: false) }

    /// Assembly additionally preserves preparation order and its stricter
    /// name/array ABI. Generic reflection still accepts physically unordered fields.
    func validate(requiresProgramOrder: Bool) -> Bool {
        guard (0 ... Self.maximumByteSize).contains(byteSize), byteSize.isMultiple(of: 16),
              Set(fields.map(\.name)).count == fields.count else { return false }
        let physicalFields = requiresProgramOrder ? fields : fields.sorted { $0.offset < $1.offset }
        var end = 0
        for field in physicalFields {
            if requiresProgramOrder && field.name.isEmpty { return false }
            if let count = field.arrayCount {
                guard count > 0, count <= byteSize / field.type.byteSize,
                      !requiresProgramOrder || count <= 64 else { return false }
            }
            guard field.offset >= end, field.offset <= byteSize,
                  field.storageByteSize <= byteSize - field.offset,
                  field.offset.isMultiple(of: field.type.alignment) else { return false }
            end = field.offset + field.storageByteSize
        }
        return true
    }
}

nonisolated struct SceneAuthoredShaderUniformDeclaration {
    let authoredName: String
    let fieldName: String
    let type: SceneAuthoredShaderValueType
    let arrayCount: Int?
    let stage: SceneShaderContract.StageKind

    static func fieldNames(
        in declarations: [Self],
        for stage: SceneShaderContract.StageKind
    ) -> [String: String] {
        Dictionary(uniqueKeysWithValues: declarations.filter {
            $0.stage == stage
        }.map { ($0.authoredName, $0.fieldName) })
    }
}

nonisolated enum SceneShaderColorTransfer: Codable, Equatable, Hashable, Sendable {
    case passthrough(textureSlot: Int)
    /// Scalar interpolation of two or more sampled colors. Finalization proves
    /// that every listed slot carries one common resolved representation.
    case interpolatedColor(textureSlots: [Int])
    case straightAlphaPreserving(textureSlot: Int)
    case straightAlpha(textureSlot: Int)
    /// A single straight-RGBA source is filtered with bounded whole-vector
    /// affine math, clamped to the UNorm attachment domain, then premultiplied.
    case straightAlphaUNorm(textureSlot: Int)
    /// One resolved color source enters authored math in straight RGB while
    /// the authored terminal write proves opaque alpha.
    case opaqueFromStraightColor(textureSlot: Int)
    case independentAlphaSignal(textureSlot: Int)
    case independentAlphaSignalPreserving(textureSlot: Int)
    case independentAlphaSignalCompositing(signalSlot: Int, colorSlot: Int)
    /// An independent signal is applied to a color carrier after the carrier
    /// has first been composed over a distinct same-frame color underlay.
    /// Ordered roles are part of the ABI; the three slots are never treated as
    /// an unordered sampler set.
    case independentAlphaSignalUnderlayCompositing(
        signalSlot: Int,
        colorSlot: Int,
        underlaySlot: Int
    )
    /// Authored source generates straight RGBA without sampling a color
    /// carrier. Both shader backends premultiply the terminal value exactly
    /// once before the shared compositor boundary.
    case generatedStraightAlpha
    case premultipliedAlpha
    case opaque
    /// A whole-output vector construction whose final component is proven to
    /// read a texture-sampled alpha (a direct sampled-vector member or a
    /// local scalar traced to one). The color contract is proven while the
    /// output alpha is not opaque: execution is admitted and blend semantics
    /// follow the actual alpha value. Any unknown final expression stays
    /// `.unresolved`; this proof never broadens to arbitrary alpha sources.
    case sourcedAlpha
    /// No source or compiler proof classified the authored output. The
    /// product default unpremultiplies the sampled color inputs listed in
    /// `textureSlots` and premultiplies the terminal output once; a visual
    /// verdict on the real sample accepts the result, not a shape analyzer.
    case defaultStraightColorBoundary(textureSlots: [Int])
    case unresolved

    /// Straight-color classifications whose exact lowering may be replaced by
    /// the product default boundary when the compiler output does not match
    /// the proven shape. Signal, passthrough and premultiplied classifications
    /// describe outputs that must not be re-premultiplied.
    var permitsDefaultStraightColorBoundary: Bool {
        switch self {
        case .unresolved, .defaultStraightColorBoundary, .straightAlpha,
             .straightAlphaPreserving, .straightAlphaUNorm,
             .generatedStraightAlpha, .opaqueFromStraightColor,
             .sourcedAlpha:
            true
        default:
            false
        }
    }
}

/// Prepared ordinary-color ABI. The bound publications supply the actual
/// PMA bits (0...7) and independent-signal bits (8...15) as typed frame data;
/// source/profile identity never guesses them.
nonisolated struct SceneShaderColorBoundary: Codable, Hashable, Sendable {
    nonisolated enum OutputRepresentation: String, Codable, Hashable, Sendable {
        case opaque
        case straightAlpha = "straight-alpha"
        case premultipliedAlpha = "premultiplied-alpha"
        case independentAlphaSignal = "independent-alpha-signal"
    }
    static let uniformName = "mwxPremultipliedColorInputMask"
    let colorInputSlots: [Int]
    /// Source-proven alpha-only reads bypass RGB representation conversion.
    /// The actual publication must still carry a resolved alpha channel.
    let alphaInputSlots: [Int]
    let outputRepresentation: OutputRepresentation
    let signalPassthroughSlot: Int?

    init(
        colorInputSlots: Set<Int>, outputRepresentation: OutputRepresentation,
        signalPassthroughSlot: Int? = nil, alphaInputSlots: Set<Int> = []
    ) {
        self.colorInputSlots = colorInputSlots.sorted()
        self.alphaInputSlots = alphaInputSlots.sorted()
        self.outputRepresentation = outputRepresentation
        self.signalPassthroughSlot = signalPassthroughSlot
    }

    nonisolated private enum CodingKeys: String, CodingKey {
        case colorInputSlots, alphaInputSlots, outputRepresentation, signalPassthroughSlot
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        colorInputSlots = try values.decode([Int].self, forKey: .colorInputSlots)
        alphaInputSlots = try values.decodeIfPresent([Int].self, forKey: .alphaInputSlots) ?? []
        outputRepresentation = try values.decode(OutputRepresentation.self, forKey: .outputRepresentation)
        signalPassthroughSlot = try values.decodeIfPresent(Int.self, forKey: .signalPassthroughSlot)
    }

    var requiresInputMask: Bool { !colorInputSlots.isEmpty }
    var cacheKey: String {
        "ordinary-color-v3:\(colorInputSlots.map(String.init).joined(separator: ",")):\(alphaInputSlots.map(String.init).joined(separator: ",")):\(outputRepresentation.rawValue):\(signalPassthroughSlot.map(String.init) ?? "-")"
    }

    var isValid: Bool {
        colorInputSlots == colorInputSlots.sorted()
            && Set(colorInputSlots).count == colorInputSlots.count
            && colorInputSlots.allSatisfy { (0 ..< 8).contains($0) }
            && alphaInputSlots == alphaInputSlots.sorted()
            && Set(alphaInputSlots).count == alphaInputSlots.count
            && alphaInputSlots.allSatisfy { (0 ..< 8).contains($0) }
            && Set(alphaInputSlots).isDisjoint(with: colorInputSlots)
            && signalPassthroughSlot.map {
                colorInputSlots.contains($0) && outputRepresentation != .independentAlphaSignal
            } ?? true
    }
}

nonisolated struct SceneAuthoredShaderProgram: Codable {
    /// Optional derivative of the validated ordinary compiler artifact. The
    /// logical input/Resolution ABI stays on the ordinary Program; this list
    /// describes only the texture reads of the attachment entry.
    nonisolated struct AttachmentReadVariant: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let sourceSlot: Int
        let metalSource: String
        let metalSourceSHA256: String
        let physicalTextureSlots: [Int]
        var usesSceneProjection: Bool? = nil
        var isFragmentLocal: Bool? = nil
    }

    nonisolated enum VertexPositionInput: String, Codable, Hashable, Sendable {
        case clipSpace, targetPixels, puppetAtlas, puppetLayer

        case skinnedAtlas, skinnedLayer

        var usesMesh: Bool { self == .puppetAtlas || self == .puppetLayer || readsBones }
        var readsBones: Bool { self == .skinnedAtlas || self == .skinnedLayer }
        var buildsLayer: Bool { self == .puppetLayer || self == .skinnedLayer }
    }

    static let sourceRasterProjectionUniformName = "mwxSourceRasterProjection"

    nonisolated enum Backend: String, Codable, Equatable, Hashable, Sendable {
        case boundedSwift
        case genericCompilerArtifact
    }

    nonisolated struct TextureBinding: Codable, Equatable, Hashable, Sendable {
        nonisolated enum ChannelUse: String, Codable, Equatable, Hashable, Sendable {
            /// Every active sample result observes only red (`.r` / `.x`).
            case redOnly
            /// Every active sample result observes only green (`.g` / `.y`).
            case greenOnly
            /// Active sample results observe a nonempty subset of red/green,
            /// with the aggregate use requiring both stored components.
            case redGreenOnly
            /// Only the texture dimensions are consumed. No stored channel is read.
            case resolutionOnly
            /// Every active sample observes only red and alpha (`.ra` / `.xw`),
            /// a premultiplied scalar intensity such as an X-Ray sprite.
            case redAlphaOnly
            /// Every active sample observes only alpha (`.a` / `.w`).
            case alphaOnly
            /// At least one active sample observes the complete sampled vector.
            /// Typed R/RG graph resources may separately prove the format's
            /// deterministic Metal expansion for unstored components.
            case wholeVector
            /// The bounded frontend cannot prove a direct sampled-vector use.
            case unproven
        }

        let name: String
        let slot: Int
        let channelUse: ChannelUse
    }

    nonisolated enum FragmentOutputChannelUse: String, Codable, Equatable, Hashable, Sendable {
        /// Every reachable fragment exit defines the attachment channels through
        /// one root-level, unconditional whole-output write. The historical case
        /// name is retained because it participates in stable shader identities.
        case redDefined
        case unproven
    }

    let metalSource: String
    let vertexFunctionName: String
    let fragmentFunctionName: String
    let uniformBufferIndex: Int
    let uniformLayout: SceneAuthoredShaderUniformLayout
    let textureBindings: [TextureBinding]
    let staticLoopWork: Int
    let colorTransfer: SceneShaderColorTransfer
    let colorBoundary: SceneShaderColorBoundary?
    let fragmentOutputChannelUse: FragmentOutputChannelUse
    let backend: Backend
    /// Missing in older artifacts: absence never authorizes terminal replay.
    let vertexPositionInput: VertexPositionInput?
    /// Prepared source fact. Older artifacts retain ordinary execution but
    /// cannot opt into a different terminal placement space.
    let fragmentReadsRasterPosition: Bool?
    var attachmentReadVariant: AttachmentReadVariant?

    var supportsTerminalMaterialReplay: Bool { vertexPositionInput == .targetPixels }

    var localAttachmentOverwrite: AttachmentReadVariant? {
        guard vertexPositionInput == .targetPixels, fragmentOutputChannelUse == .redDefined,
              let attachmentReadVariant, attachmentReadVariant.usesSceneProjection != true,
              attachmentReadVariant.isFragmentLocal == true else { return nil }
        return attachmentReadVariant
    }

    /// Older, fixed-unit artifacts remain valid ordinary cards but cannot
    /// advertise the new authored-quad attribute contract.
    var supportsAuthoredQuadAttributes: Bool {
        ["mwxVertexCoordinates01", "mwxVertexCoordinates23"].allSatisfy { name in
            uniformLayout.fields.contains {
                $0.authoredName == name && $0.type == .float4
                    && $0.arrayCount == nil && ($0.stage == nil || $0.stage == .vertex)
            }
        }
    }

    var supportsPlacementSpaceTerminalReplay: Bool {
        supportsTerminalMaterialReplay && fragmentReadsRasterPosition == false
            && uniformLayout.isValid
            && uniformLayout.fields.contains {
                $0.authoredName == "g_ModelViewProjectionMatrix" && $0.type == .float4x4
                    && $0.arrayCount == nil && ($0.stage == nil || $0.stage == .vertex)
            }
            && uniformLayout.fields.contains {
                $0.authoredName == "mwxRenderSize" && $0.type == .float2 && $0.arrayCount == nil
            }
    }

    func channelUse(forTextureSlot slot: Int) -> TextureBinding.ChannelUse? {
        textureBindings.first(where: { $0.slot == slot })?.channelUse
    }

    init(
        metalSource: String,
        vertexFunctionName: String,
        fragmentFunctionName: String,
        uniformBufferIndex: Int = 0,
        uniformLayout: SceneAuthoredShaderUniformLayout,
        textureBindings: [TextureBinding],
        staticLoopWork: Int,
        colorTransfer: SceneShaderColorTransfer,
        fragmentOutputChannelUse: FragmentOutputChannelUse = .unproven,
        backend: Backend = .boundedSwift,
        vertexPositionInput: VertexPositionInput? = nil,
        fragmentReadsRasterPosition: Bool? = nil,
        colorBoundary: SceneShaderColorBoundary? = nil,
        attachmentReadVariant: AttachmentReadVariant? = nil
    ) {
        self.metalSource = metalSource
        self.vertexFunctionName = vertexFunctionName
        self.fragmentFunctionName = fragmentFunctionName
        self.uniformBufferIndex = uniformBufferIndex
        self.uniformLayout = uniformLayout
        self.textureBindings = textureBindings
        self.staticLoopWork = staticLoopWork
        self.colorTransfer = colorTransfer
        self.colorBoundary = colorBoundary
        self.fragmentOutputChannelUse = fragmentOutputChannelUse
        self.backend = backend
        self.vertexPositionInput = vertexPositionInput
        self.fragmentReadsRasterPosition = fragmentReadsRasterPosition
        self.attachmentReadVariant = attachmentReadVariant
    }

    func offscreenSize(viewportSize: CGSize) -> CGSize? {
        guard viewportSize.width.isFinite,
              viewportSize.height.isFinite,
              viewportSize.width > 0,
              viewportSize.height > 0 else {
            return nil
        }
        return CGSize(
            width: max(1, viewportSize.width.rounded(.up)),
            height: max(1, viewportSize.height.rounded(.up))
        )
    }
}

nonisolated struct SceneAuthoredShaderFrontendOutput {
    let program: SceneAuthoredShaderProgram?
    let diagnostics: [SceneAuthoredShaderFrontendDiagnostic]
}

nonisolated struct SceneAuthoredShaderToken: Hashable {
    nonisolated enum Kind: Hashable {
        case identifier
        case number
        case symbol
    }

    let kind: Kind
    let text: String
    let line: Int
    let column: Int
}

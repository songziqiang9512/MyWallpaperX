import CryptoKit
import Foundation

nonisolated struct SceneShaderSourceDependency: Codable, Equatable, Sendable {
    let relativePath: String
    let rawSHA256: String
}

nonisolated struct SceneShaderSourceMapEntry: Codable, Equatable, Sendable {
    let outputLine: Int
    let sourcePath: String
    let sourceLine: Int
}

nonisolated struct SceneShaderActiveAnnotation: Codable, Equatable, Sendable {
    let sourcePath: String
    let annotation: SceneShaderContract.Annotation
}

nonisolated struct SceneShaderActiveDeclaration: Codable, Equatable, Sendable {
    let sourcePath: String
    let declaration: SceneShaderContract.Declaration
}

nonisolated struct SceneShaderPreparedSource: Codable, Equatable, Sendable {
    let frontendSchemaVersion: Int
    let sourceDialect: SceneShaderSourceDialect
    let backend: SceneShaderBackendIdentity
    let compatibilityTarget: SceneShaderCompatibilityTarget
    let stage: SceneShaderContract.StageKind
    let rootRelativePath: String
    let source: String
    let sourceMap: [SceneShaderSourceMapEntry]
    let activeAnnotations: [SceneShaderActiveAnnotation]
    let activeDeclarations: [SceneShaderActiveDeclaration]
    /// Host-owned compatibility macros that were actually evaluated or
    /// expanded while preparing this source. Merely carrying an explicit
    /// target is not evidence that the target changed authored source.
    let compatibilityMacroDependencies: [String]
    let dependencies: [SceneShaderSourceDependency]
    let dependencySHA256: String
    let moduleDependencies: [SceneShaderModuleDependency]
    let moduleDependencySHA256: String
    let variantSHA256: String
    let preparedSHA256: String

    init(
        frontendSchemaVersion: Int,
        sourceDialect: SceneShaderSourceDialect,
        backend: SceneShaderBackendIdentity,
        compatibilityTarget: SceneShaderCompatibilityTarget = .unprofiledMetal,
        stage: SceneShaderContract.StageKind,
        rootRelativePath: String,
        source: String,
        sourceMap: [SceneShaderSourceMapEntry],
        activeAnnotations: [SceneShaderActiveAnnotation],
        activeDeclarations: [SceneShaderActiveDeclaration],
        compatibilityMacroDependencies: [String] = [],
        dependencies: [SceneShaderSourceDependency],
        dependencySHA256: String,
        moduleDependencies: [SceneShaderModuleDependency] = [],
        moduleDependencySHA256: String? = nil,
        variantSHA256: String,
        preparedSHA256: String
    ) {
        self.frontendSchemaVersion = frontendSchemaVersion
        self.sourceDialect = sourceDialect
        self.backend = backend
        self.compatibilityTarget = compatibilityTarget
        self.stage = stage
        self.rootRelativePath = rootRelativePath
        self.source = source
        self.sourceMap = sourceMap
        self.activeAnnotations = activeAnnotations
        self.activeDeclarations = activeDeclarations
        self.compatibilityMacroDependencies = compatibilityMacroDependencies
        self.dependencies = dependencies
        self.dependencySHA256 = dependencySHA256
        self.moduleDependencies = moduleDependencies
        self.moduleDependencySHA256 = moduleDependencySHA256
            ?? SceneShaderStableDigest.hash(moduleDependencies)
        self.variantSHA256 = variantSHA256
        self.preparedSHA256 = preparedSHA256
    }
}

nonisolated struct SceneShaderColorContract: Codable, Equatable, Hashable, Sendable {
    let framebufferInput: SceneShaderColorRepresentationResolution
    let fragmentOutput: SceneShaderColorRepresentationResolution

    static let unresolvedAuthoredPass = SceneShaderColorContract(
        framebufferInput: .unresolved,
        fragmentOutput: .unresolved
    )

    var isResolved: Bool {
        guard case .resolved = framebufferInput,
              case .resolved = fragmentOutput else { return false }
        return true
    }
}

nonisolated struct SceneShaderPreparedProgram: Codable, Equatable, Sendable {
    let vertex: SceneShaderPreparedSource
    let fragment: SceneShaderPreparedSource
    let colorContract: SceneShaderColorContract
    let cacheKey: String

    var all: [SceneShaderPreparedSource] { [vertex, fragment] }
}

nonisolated enum SceneShaderStableDigest {
    static func hash<T: Encodable>(_ payload: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(payload) else {
            preconditionFailure("Scene shader digest payload must be encodable.")
        }
        return hash(data)
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated enum SceneShaderBackendIdentity: String, Codable, Equatable, Sendable {
    case mwxMetal = "mwx-metal"
}

/// Selects authored compatibility macros from an explicit host profile. This
/// identity describes the author-facing contract, not the internal compiler or
/// the Metal backend used after preparation.
nonisolated enum SceneShaderCompatibilityTarget: String, Codable, Equatable,
    Hashable, Sendable {
    /// No author-facing language profile has been selected. Language macros
    /// remain unresolved and fail closed when authored source consults them.
    case unprofiledMetal = "unprofiled-metal"
    /// The product's current Windows DirectX 11 / Shader Model 4 authoring
    /// profile, translated later by the shared Metal backend.
    case windowsDX11ShaderModel4 = "windows-dx11-sm4"

    var languageMacroBindings: [SceneShaderMacroBinding] {
        switch self {
        case .unprofiledMetal:
            []
        case .windowsDX11ShaderModel4:
            [
                .init(name: "GLSL", definition: .undefined),
                .init(name: "HLSL", definition: .defined(.bare)),
                .init(name: "HLSL_GS40", definition: .undefined),
                .init(name: "HLSL_SM30", definition: .undefined),
                .init(name: "HLSL_SM40", definition: .defined(.bare)),
            ]
        }
    }

    var conditionalMacroDefinitions: [String: SceneShaderMacroDefinition] {
        self == .windowsDX11ShaderModel4 ? Self.windowsConditionalMacros : [:]
    }

    var conditionalMacroBindings: [SceneShaderMacroBinding] {
        self == .windowsDX11ShaderModel4 ? Self.windowsConditionalBindings : []
    }

    // Measured in Wallpaper Engine 2.8.0.42's DX11 preprocessor.
    private static let windowsConditionalBindings: [SceneShaderMacroBinding] = [
        .init(name: "PLATFORM_ANDROID", definition: .undefined),
        .init(name: "SHADERVERSION", definition: .defined(.integer(69))),
    ]
    private static let windowsConditionalMacros = Dictionary(
        uniqueKeysWithValues: windowsConditionalBindings.map { ($0.name, $0.definition) }
    )

    func languageMacroDefinition(
        for identifier: String
    ) -> SceneShaderMacroDefinition? {
        languageMacroBindings.first { $0.name == identifier }?.definition
    }
}

/// Describes the authored input grammar without claiming that it is GLSL,
/// HLSL, or Metal source. Backend translation is a separate identity.
nonisolated enum SceneShaderSourceDialect: String, Codable, Equatable, Sendable {
    case wallpaperEngineGLSLLike = "wallpaper-engine-glsl-like"
}

nonisolated enum SceneShaderMacroValue: Codable, Equatable, Sendable {
    case bare
    case integer(Int64)
    case floatingLiteral(String)
    case tokenSequence(String)

    var expressionValue: Int64? {
        switch self {
        case .bare: 1
        case let .integer(value): value
        case .floatingLiteral, .tokenSequence: nil
        }
    }

    var replacement: String {
        switch self {
        case .bare: "1"
        case let .integer(value): String(value)
        case let .floatingLiteral(value): value
        case let .tokenSequence(value): value
        }
    }

    static func isFloatingLiteral(_ value: String) -> Bool {
        (value.contains(".") || value.contains("e") || value.contains("E"))
            && Double(value)?.isFinite == true
    }
}

nonisolated enum SceneShaderMacroDefinition: Codable, Equatable, Sendable {
    case undefined
    case defined(SceneShaderMacroValue)
}

nonisolated struct SceneShaderMacroBinding: Codable, Equatable, Sendable {
    let name: String
    let definition: SceneShaderMacroDefinition
}

nonisolated enum SceneShaderComboProvenance: String, Codable, Equatable, Sendable {
    /// Material/instance resolution already selected this authored value.
    case explicitResolvedMaterial = "explicit-resolved-material"
    /// Another material pass in the same authored effect declares this combo;
    /// its absence from the current pass is therefore a proven undefined/zero
    /// branch rather than an unknown runtime requirement.
    case authoredEffectInactive = "authored-effect-inactive"
    case annotationImplicitDisabledOption = "annotation-implicit-disabled-option"
    case annotationDefault = "annotation-default"
    case textureReadiness = "texture-readiness"
    case textureFormat = "texture-format"
    case requirementInactive = "requirement-inactive"
    case annotationUndefined = "annotation-undefined"
}

nonisolated struct SceneShaderComboResolution: Codable, Equatable, Sendable {
    let binding: SceneShaderMacroBinding
    let provenance: SceneShaderComboProvenance
    /// True only when the active contract declared this exact authored combo.
    let schemaDeclared: Bool
    /// Slots whose ready/unready fact was checked before accepting this value.
    let validatedTextureSlots: [Int]
}

nonisolated enum SceneShaderEnvironmentRequirement: String, Codable, Equatable, Sendable {
    case backendLanguage = "backend-language"
    case clientVersion = "client-version"
    case platform = "platform"
    case textureFormat = "texture-format"
}

nonisolated enum SceneShaderVariantErrorCode: String, Codable, Equatable, Sendable {
    case invalidIdentifier = "invalid-identifier"
    case invalidValue = "invalid-value"
    case conflictingDefinition = "conflicting-definition"
    case unsupportedEnvironmentDefine = "unsupported-environment-define"
}

nonisolated struct SceneShaderVariantFailure: Error, Codable, Equatable, Sendable {
    let code: SceneShaderVariantErrorCode
    let identifier: String
    let message: String
}

nonisolated struct SceneShaderVariantEnvironment: Codable, Equatable, Sendable {
    static let frontendSchemaVersion = 53

    let sourceDialect: SceneShaderSourceDialect
    let backend: SceneShaderBackendIdentity
    let compatibilityTarget: SceneShaderCompatibilityTarget
    let stage: SceneShaderContract.StageKind
    let environmentDefines: [SceneShaderMacroBinding]
    let comboResolutions: [SceneShaderComboResolution]
    let variantSHA256: String

    var combos: [SceneShaderMacroBinding] {
        comboResolutions.map(\.binding)
    }

    /// Author-controlled environment input remains unsupported. The host may
    /// select one explicit compatibility target, but material/source data cannot
    /// overwrite that target or invent version/platform/format values.
    init(
        stage: SceneShaderContract.StageKind,
        compatibilityTarget: SceneShaderCompatibilityTarget = .unprofiledMetal,
        environmentDefines: [SceneShaderMacroBinding] = [],
        combos: [SceneShaderMacroBinding] = []
    ) throws {
        let normalizedEnvironment = try Self.normalized(environmentDefines)
        if let unsupported = normalizedEnvironment.first {
            throw SceneShaderVariantFailure(
                code: .unsupportedEnvironmentDefine,
                identifier: unsupported.name,
                message: "Authored shader environment defines cannot override host facts."
            )
        }
        let normalizedCombos = try Self.normalized(combos)
        if let unsupported = normalizedCombos.first(where: { Self.isHostOwned($0.name) }) {
            throw SceneShaderVariantFailure(
                code: .unsupportedEnvironmentDefine,
                identifier: unsupported.name,
                message: "Backend-language and platform macros are host-owned and cannot come from material combos."
            )
        }
        try self.init(
            stage: stage,
            compatibilityTarget: compatibilityTarget,
            comboResolutions: normalizedCombos.map {
                SceneShaderComboResolution(
                    binding: $0,
                    provenance: .explicitResolvedMaterial,
                    schemaDeclared: false,
                    validatedTextureSlots: []
                )
            }
        )
    }

    init(
        stage: SceneShaderContract.StageKind,
        compatibilityTarget: SceneShaderCompatibilityTarget = .unprofiledMetal,
        comboResolutions: [SceneShaderComboResolution]
    ) throws {
        let normalizedResolutions = try Self.normalized(comboResolutions)
        let bindings = normalizedResolutions.map(\.binding)
        if let unsupported = normalizedResolutions.first(where: {
            !Self.hasVerifiedHostResolution($0)
                && Self.unresolvedRequirement(for: $0.binding.name) != nil
                && Self.unresolvedRequirement(for: $0.binding.name) != .clientVersion
        }) {
            throw SceneShaderVariantFailure(
                code: .unsupportedEnvironmentDefine,
                identifier: unsupported.binding.name,
                message: "Format, backend and platform macros require a verified host provider."
            )
        }
        sourceDialect = .wallpaperEngineGLSLLike
        backend = .mwxMetal
        self.compatibilityTarget = compatibilityTarget
        self.stage = stage
        environmentDefines = compatibilityTarget.languageMacroBindings
        self.comboResolutions = normalizedResolutions
        variantSHA256 = SceneShaderStableDigest.hash(VariantDigestPayload(
            frontendSchemaVersion: Self.frontendSchemaVersion,
            sourceDialect: .wallpaperEngineGLSLLike,
            backend: .mwxMetal,
            compatibilityTarget: compatibilityTarget,
            stage: stage,
            environmentDefines: environmentDefines + compatibilityTarget.conditionalMacroBindings,
            combos: bindings
        ))
    }

    func initialMacroTable() -> [String: SceneShaderMacroValue] {
        var result: [String: SceneShaderMacroValue] = [:]
        for (name, definition) in selectedMacroDefinitions() {
            guard case let .defined(value) = definition else { continue }
            result[name] = value
        }
        return result
    }

    func selectedMacroDefinitions() -> [String: SceneShaderMacroDefinition] {
        // Authored version records affect identity only. Verified target
        // conditions are supplied independently of the source expansion table.
        Dictionary(uniqueKeysWithValues: (environmentDefines + combos).filter {
            Self.unresolvedRequirement(for: $0.name) != .clientVersion
        }.map {
            ($0.name, $0.definition)
        })
    }

    private static func normalized(
        _ bindings: [SceneShaderMacroBinding]
    ) throws -> [SceneShaderMacroBinding] {
        var definitions: [String: SceneShaderMacroDefinition] = [:]
        for binding in bindings {
            try validate(binding)
            if let existing = definitions[binding.name], existing != binding.definition {
                throw conflict(binding.name)
            }
            definitions[binding.name] = binding.definition
        }
        return definitions.keys.sorted().map {
            SceneShaderMacroBinding(name: $0, definition: definitions[$0]!)
        }
    }

    private static func normalized(
        _ resolutions: [SceneShaderComboResolution]
    ) throws -> [SceneShaderComboResolution] {
        var byName: [String: SceneShaderComboResolution] = [:]
        for resolution in resolutions {
            try validate(resolution.binding)
            let slots = Array(Set(resolution.validatedTextureSlots)).sorted()
            guard slots.allSatisfy({ (0 ..< 10).contains($0) }) else {
                throw SceneShaderVariantFailure(
                    code: .invalidValue,
                    identifier: resolution.binding.name,
                    message: "Shader texture readiness provenance contains an invalid slot."
                )
            }
            let normalized = SceneShaderComboResolution(
                binding: resolution.binding,
                provenance: resolution.provenance,
                schemaDeclared: resolution.schemaDeclared,
                validatedTextureSlots: slots
            )
            if let existing = byName[resolution.binding.name], existing != normalized {
                throw conflict(resolution.binding.name)
            }
            byName[resolution.binding.name] = normalized
        }
        return byName.keys.sorted().map { byName[$0]! }
    }

    private static func validate(_ binding: SceneShaderMacroBinding) throws {
        guard binding.name.range(
            of: #"^[A-Za-z_][A-Za-z0-9_]*$"#,
            options: .regularExpression
        ) != nil else {
            throw SceneShaderVariantFailure(
                code: .invalidIdentifier,
                identifier: binding.name,
                message: "Shader macro names must preserve a valid, unpadded identifier."
            )
        }
        if case let .defined(.floatingLiteral(value)) = binding.definition,
           !SceneShaderMacroValue.isFloatingLiteral(value) {
            throw SceneShaderVariantFailure(
                code: .invalidValue,
                identifier: binding.name,
                message: "Shader macro floating literal is invalid."
            )
        }
        if case .defined(.tokenSequence) = binding.definition {
            throw SceneShaderVariantFailure(
                code: .invalidValue,
                identifier: binding.name,
                message: "Shader combo values cannot inject source macro token sequences."
            )
        }
    }

    private static func conflict(_ identifier: String) -> SceneShaderVariantFailure {
        SceneShaderVariantFailure(
            code: .conflictingDefinition,
            identifier: identifier,
            message: "Shader macro '\(identifier)' has conflicting definitions or provenance."
        )
    }

    nonisolated private struct VariantDigestPayload: Encodable {
        let frontendSchemaVersion: Int
        let sourceDialect: SceneShaderSourceDialect
        let backend: SceneShaderBackendIdentity
        let compatibilityTarget: SceneShaderCompatibilityTarget
        let stage: SceneShaderContract.StageKind
        let environmentDefines: [SceneShaderMacroBinding]
        let combos: [SceneShaderMacroBinding]
    }
}

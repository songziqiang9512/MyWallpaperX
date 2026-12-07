import CryptoKit
import Foundation

nonisolated extension SceneShaderCacheCost {
    mutating func program(_ program: SceneAuthoredShaderProgram) {
        add(256)
        string(program.metalSource)
        if let variant = program.attachmentReadVariant {
            add(64)
            string(variant.metalSource)
            string(variant.metalSourceSHA256)
            slots(variant.physicalTextureSlots.count)
        }
        string(program.vertexFunctionName)
        string(program.fragmentFunctionName)
        add(64)
        for field in program.uniformLayout.fields {
            add(128)
            string(field.name)
            string(field.authoredName)
        }
        add(64)
        for binding in program.textureBindings {
            add(64)
            string(binding.name)
        }
        colorTransfer(program.colorTransfer)
        colorBoundary(program.colorBoundary)
    }

    mutating func colorTransfer(_ transfer: SceneShaderColorTransfer?) {
        guard let transfer else { return }
        add(64)
        switch transfer {
        case let .interpolatedColor(textureSlots), let .defaultStraightColorBoundary(textureSlots):
            slots(textureSlots.count)
        default: break // Remaining cases contain only fixed-size enums/slots.
        }
    }

    mutating func colorBoundary(_ boundary: SceneShaderColorBoundary?) {
        guard let boundary else { return }
        add(64)
        slots(boundary.colorInputSlots.count)
        slots(boundary.alphaInputSlots.count)
    }

    mutating func runtimeLoopBounds(_ bounds: SceneAuthoredShaderRuntimeLoopBounds) {
        for facts in [bounds.vertex, bounds.fragment] {
            add(64)
            for (name, fact) in facts {
                add(128)
                string(name)
                string(fact.uniformName)
                string(fact.producerName)
                string(fact.producerValueKind)
                string(fact.sourcePath)
                strings(fact.producerBindingKeys)
                strings(fact.shaderBindingKeys)
            }
        }
    }
}

nonisolated enum SceneAuthoredShaderFrontend {
    nonisolated private struct ProgramCacheKey: Codable, Hashable {
        let cacheSchemaVersion: Int
        let compilerIdentity: String
        let vertexSourceSHA256: String
        let fragmentSourceSHA256: String
        let runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds
        let provenColorTransfer: SceneShaderColorTransfer?
        let premultipliedColorInputSlots: [Int]
        let colorBoundary: SceneShaderColorBoundary?
        let boundTextureSlots: [Int]
        let usesSourceRasterProjection: Bool?

        init(
            vertexSource: String,
            fragmentSource: String,
            runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds,
            provenColorTransfer: SceneShaderColorTransfer?,
            premultipliedColorInputSlots: Set<Int>,
            colorBoundary: SceneShaderColorBoundary?,
            boundTextureSlots: Set<Int>,
            usesSourceRasterProjection: Bool
        ) {
            // Retire fixed-unit wrappers before the host quad-attribute ABI.
            cacheSchemaVersion = 24
            compilerIdentity = SceneShaderCacheIdentity.semantics
            vertexSourceSHA256 = ProgramCacheDigest.hash(Data(vertexSource.utf8))
            fragmentSourceSHA256 = ProgramCacheDigest.hash(Data(fragmentSource.utf8))
            self.runtimeLoopBounds = runtimeLoopBounds
            self.provenColorTransfer = provenColorTransfer
            self.premultipliedColorInputSlots =
                premultipliedColorInputSlots.sorted()
            self.colorBoundary = colorBoundary
            self.boundTextureSlots = boundTextureSlots.sorted()
            self.usesSourceRasterProjection = usesSourceRasterProjection ? true : nil
        }

        func cost(including program: SceneAuthoredShaderProgram) -> Int {
            var cost = SceneShaderCacheCost()
            cost.string(compilerIdentity)
            cost.string(vertexSourceSHA256)
            cost.string(fragmentSourceSHA256)
            cost.runtimeLoopBounds(runtimeLoopBounds)
            cost.colorTransfer(provenColorTransfer)
            cost.colorBoundary(colorBoundary)
            cost.slots(premultipliedColorInputSlots.count)
            cost.slots(boundTextureSlots.count)
            cost.program(program)
            return cost.bytes
        }
    }

    nonisolated private final class ProgramCache: @unchecked Sendable {
        nonisolated private struct Envelope: Codable {
            let schemaVersion: Int
            let key: ProgramCacheKey
            let keySHA256: String
            let programSHA256: String
            let program: SceneAuthoredShaderProgram
        }

        private let schemaVersion = 1
        private let retainedEntryLimit = 1_024
        private let lock = NSLock()
        private var memory = SceneShaderCompletedCacheStorage<ProgramCacheKey, SceneAuthoredShaderProgram>(
            maximumBytes: 16 * 1_024 * 1_024, maximumEntries: 512
        )
        private var pruned = false

        func load(_ key: ProgramCacheKey) -> SceneAuthoredShaderProgram? {
            lock.withLock {
                if let program = memory.value(for: key) { return program }
                guard let directory = directoryURL() else { return nil }
                let keySHA256 = ProgramCacheDigest.hash(key)
                let url = directory.appendingPathComponent("\(keySHA256).json")
                guard let data = try? Data(contentsOf: url),
                      let envelope = try? JSONDecoder().decode(
                          Envelope.self,
                          from: data
                      ), envelope.schemaVersion == schemaVersion,
                      envelope.key == key,
                      envelope.keySHA256 == keySHA256,
                      envelope.programSHA256
                        == ProgramCacheDigest.hash(envelope.program),
                      valid(envelope.program) else { return nil }
                memory.insert(envelope.program, for: key, cost: key.cost(including: envelope.program))
                return envelope.program
            }
        }

        func store(_ program: SceneAuthoredShaderProgram, for key: ProgramCacheKey) {
            guard valid(program) else { return }
            _ = lock.withLock {
                memory.insert(program, for: key, cost: key.cost(including: program))
            }
            DispatchQueue.global(qos: .utility).async { [program, key] in
                SceneAuthoredShaderFrontend.programCache.publish(program, for: key)
            }
        }

        private func publish(_ program: SceneAuthoredShaderProgram, for key: ProgramCacheKey) {
            guard let directory = directoryURL() else { return }
            let keySHA256 = ProgramCacheDigest.hash(key)
            let envelope = Envelope(
                schemaVersion: schemaVersion,
                key: key,
                keySHA256: keySHA256,
                programSHA256: ProgramCacheDigest.hash(program),
                program: program
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(envelope) else { return }
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
                let shouldPrune = lock.withLock {
                    guard !pruned else { return false }
                    pruned = true
                    return true
                }
                if shouldPrune { prune(directory) }
                try data.write(
                    to: directory.appendingPathComponent("\(keySHA256).json"),
                    options: .atomic
                )
            } catch {
                // The freshly compiled Program remains valid in memory.
            }
        }

        var snapshot: SceneShaderCompletedCacheSnapshot {
            lock.withLock {
                .init(completedEntries: memory.count, retainedBytes: memory.retainedBytes,
                    inFlightOperations: 0, waitingCallers: 0)
            }
        }

        private func valid(_ program: SceneAuthoredShaderProgram) -> Bool {
            program.backend == .boundedSwift
                && !program.metalSource.isEmpty
                && program.vertexFunctionName == "sceneAuthoredVertex"
                && program.fragmentFunctionName == "sceneAuthoredFragment"
                && program.uniformBufferIndex >= 0
                && program.uniformLayout.byteSize >= 0
        }

        private func directoryURL() -> URL? {
#if DEBUG
            let isStartupTestApp = Bundle.main.bundleIdentifier == "com.songziqiang.MyWallpaperX.Debug.Startup"
#else
            let isStartupTestApp = false
#endif
            guard Bundle.main.bundleIdentifier == "com.songziqiang.MyWallpaperX" || isStartupTestApp,
                  let root = FileManager.default.urls(
                      for: .cachesDirectory,
                      in: .userDomainMask
                  ).first else { return nil }
            return root
                .appendingPathComponent("MyWallpaperX", isDirectory: true)
                .appendingPathComponent(
                    "SceneShaderFrontend-v\(schemaVersion)",
                    isDirectory: true
                )
        }

        private func prune(_ directory: URL) {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey]
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ), files.count > retainedEntryLimit else { return }
            let sorted = files.sorted {
                let lhs = try? $0.resourceValues(forKeys: keys)
                    .contentModificationDate
                let rhs = try? $1.resourceValues(forKeys: keys)
                    .contentModificationDate
                return (lhs ?? .distantPast) > (rhs ?? .distantPast)
            }
            for url in sorted.dropFirst(retainedEntryLimit) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    nonisolated private enum ProgramCacheDigest {
        static func hash<T: Encodable>(_ value: T) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(value) else {
                preconditionFailure("Frontend cache identity must be encodable.")
            }
            return hash(data)
        }

        static func hash(_ data: Data) -> String {
            SHA256.hash(data: data)
                .map { String(format: "%02x", $0) }
                .joined()
        }
    }

    private static let programCache = ProgramCache()

    static var completedCacheSnapshot: SceneShaderCompletedCacheSnapshot { programCache.snapshot }

    nonisolated private struct Validation {
        let uniforms: [SceneAuthoredShaderUniformDeclaration]
        let textures: [SceneAuthoredShaderProgram.TextureBinding]
        let varyings: [(String, SceneAuthoredShaderValueType, Int?)]
        let varyingPrefixFacts: [String: SceneAuthoredShaderVaryingPrefixLink.Fact]
        let omittedVertexStatementRanges: [Range<Int>]
        let omittedFragmentStatementRanges: [Range<Int>]
        let diagnostics: [SceneAuthoredShaderFrontendDiagnostic]
    }

    static func compile(
        vertexSource: String,
        fragmentSource: String,
        runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds = .none,
        provenColorTransfer: SceneShaderColorTransfer? = nil,
        premultipliedColorInputSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil,
        boundTextureSlots: Set<Int> = [],
        usesSourceRasterProjection: Bool = false
    ) -> SceneAuthoredShaderFrontendOutput {
        let cacheKey = ProgramCacheKey(
            vertexSource: vertexSource,
            fragmentSource: fragmentSource,
            runtimeLoopBounds: runtimeLoopBounds,
            provenColorTransfer: provenColorTransfer,
            premultipliedColorInputSlots: premultipliedColorInputSlots,
            colorBoundary: colorBoundary,
            boundTextureSlots: boundTextureSlots,
            usesSourceRasterProjection: usesSourceRasterProjection
        )
        if let program = programCache.load(cacheKey) {
            return .init(program: program, diagnostics: [])
        }
        let vertex = analyze(
            source: vertexSource,
            stage: .vertex,
            provenRuntimeLoopBounds: runtimeLoopBounds.vertex
        )
        let fragment = analyze(
            source: fragmentSource,
            stage: .fragment,
            provenRuntimeLoopBounds: runtimeLoopBounds.fragment
        )
        let syntaxDiagnostics = vertex.diagnostics + fragment.diagnostics
        guard let vertexUnit = vertex.unit,
              let fragmentUnit = fragment.unit,
              syntaxDiagnostics.isEmpty else {
            return .init(program: nil, diagnostics: syntaxDiagnostics)
        }
        let validation = validate(vertex: vertexUnit, fragment: fragmentUnit,
                                  boundTextureSlots: boundTextureSlots)
        guard validation.diagnostics.isEmpty,
              let uniformLayout = makeUniformLayout(
                  validation.uniforms, colorBoundary: colorBoundary,
                  usesSourceRasterProjection: usesSourceRasterProjection
              ) else {
            let layoutDiagnostic = validation.diagnostics.isEmpty
                ? [SceneAuthoredShaderFrontendDiagnostic(
                    code: .invalidUniformLayout,
                    message: "Authored uniform layout could not be constructed.",
                    stage: nil,
                    line: nil,
                    column: nil
                )]
                : validation.diagnostics
            return .init(program: nil, diagnostics: layoutDiagnostic)
        }
        let colorTransfer = provenColorTransfer
            ?? SceneAuthoredShaderColorTransferAnalyzer.analyze(fragmentUnit)
        if let colorBoundary,
           !colorBoundary.isValid
            || !Set(colorBoundary.colorInputSlots + colorBoundary.alphaInputSlots).isSubset(
                of: Set(validation.textures.map(\.slot))
            ) || !colorBoundary.alphaInputSlots.allSatisfy({ slot in
                SceneAuthoredShaderTextureChannelAnalyzer.analyze(
                    samplerName: "g_Texture\(slot)", vertex: vertexUnit, fragment: fragmentUnit
                ) == .alphaOnly
            }) || colorBoundary.signalPassthroughSlot.map({ slot in
                colorTransfer != .passthrough(textureSlot: slot)
                    || SceneAuthoredShaderColorTransferAnalyzer.analyze(fragmentUnit)
                        != .passthrough(textureSlot: slot)
            }) == true {
            return .init(program: nil, diagnostics: [.init(
                code: .unsupportedSampler,
                message: "Ordinary color boundary does not match actively bound slots.",
                stage: .fragment, line: nil, column: nil
            )])
        }
        guard premultipliedColorInputSlots.isSubset(
            of: Set(validation.textures.map(\.slot))
        ) else {
            return .init(program: nil, diagnostics: [.init(
                code: .unsupportedSampler,
                message: "Premultiplied color input slot is not actively bound.",
                stage: .fragment,
                line: nil,
                column: nil
            )])
        }
        let fragmentOutputChannelUse = SceneAuthoredShaderFragmentOutputAnalyzer
            .analyze(fragmentUnit)
        let usesTargetPixelPosition = usesSourceRasterProjection
            || SceneAuthoredShaderGlobalReferenceAnalyzer.isReferenced("g_ModelViewProjectionMatrix", in: vertexUnit)
        let emission = SceneAuthoredShaderMetalEmitter.emit(
            vertex: vertexUnit,
            fragment: fragmentUnit,
            uniforms: validation.uniforms,
            uniformLayout: uniformLayout,
            textures: validation.textures,
            varyings: validation.varyings,
            varyingPrefixFacts: validation.varyingPrefixFacts,
            omittedVertexStatementRanges: validation.omittedVertexStatementRanges,
            omittedFragmentStatementRanges: validation.omittedFragmentStatementRanges,
            colorTransfer: colorTransfer,
            premultipliedColorInputSlots: premultipliedColorInputSlots,
            colorBoundary: colorBoundary,
            usesTargetPixelPosition: usesTargetPixelPosition,
            usesSourceRasterProjection: usesSourceRasterProjection
        )
        guard let metalSource = emission.source, emission.diagnostics.isEmpty else {
            return .init(program: nil, diagnostics: emission.diagnostics)
        }
        let program = SceneAuthoredShaderProgram(
                metalSource: metalSource,
                vertexFunctionName: "sceneAuthoredVertex",
                fragmentFunctionName: "sceneAuthoredFragment",
                uniformLayout: uniformLayout,
                textureBindings: validation.textures,
                staticLoopWork: max(vertexUnit.staticLoopWork, fragmentUnit.staticLoopWork),
                colorTransfer: colorTransfer,
                fragmentOutputChannelUse: fragmentOutputChannelUse,
                vertexPositionInput: usesTargetPixelPosition ? .targetPixels : .clipSpace,
                fragmentReadsRasterPosition: ["gl_Position", "gl_FragCoord"].contains {
                    SceneAuthoredShaderGlobalReferenceAnalyzer.isReferenced($0, in: fragmentUnit)
                },
                colorBoundary: colorBoundary
        )
        programCache.store(program, for: cacheKey)
        return .init(program: program, diagnostics: [])
    }

    private static func analyze(
        source: String,
        stage: SceneShaderContract.StageKind,
        provenRuntimeLoopBounds: [String: SceneAuthoredShaderExactScalarFact]
    ) -> SceneAuthoredShaderSyntaxAnalyzer.Output {
        SceneAuthoredShaderSyntaxAnalyzer.analyze(
            lexerOutput: SceneAuthoredShaderLexer.lex(source: source, stage: stage),
            stage: stage,
            provenRuntimeLoopBounds: provenRuntimeLoopBounds
        )
    }

    /// Every vertex-body occurrence of the attribute must read exactly
    /// `.xy`; the declaration line itself (terminated by `;`) and a body
    /// with no occurrence are both safe.
    private static func vertexUsesOnlyXYComponentAccess(
        _ name: String, in unit: SceneAuthoredShaderSyntaxUnit
    ) -> Bool {
        let tokens = unit.tokens
        for (index, token) in tokens.enumerated() where token.text == name {
            let next = index + 1 < tokens.count ? tokens[index + 1].text : nil
            let afterNext = index + 2 < tokens.count ? tokens[index + 2].text : nil
            if next == "." && afterNext == "xy" { continue }
            if next == ";" { continue }
            return false
        }
        return true
    }

    private static func validate(
        vertex: SceneAuthoredShaderSyntaxUnit,
        fragment: SceneAuthoredShaderSyntaxUnit,
        boundTextureSlots: Set<Int>
    ) -> Validation {
        var diagnostics: [SceneAuthoredShaderFrontendDiagnostic] = []
        diagnostics += SceneAuthoredShaderFunctionSemantics.diagnostics(for: vertex)
        diagnostics += SceneAuthoredShaderFunctionSemantics.diagnostics(for: fragment)
        let deadBindings = SceneAuthoredShaderDeadBindingAnalyzer.analyze(
            vertex: vertex,
            fragment: fragment,
            boundTextureSlots: boundTextureSlots
        )
        let vertexAttributes = vertex.declarations.filter { $0.storage == .attribute }
        let expectedAttributes: [String: SceneAuthoredShaderValueType] = [
            "a_Position": .float3,
            "a_TexCoord": .float2,
        ]
        // An `attribute vec3 a_TexCoord` stays ABI-compatible when the vertex
        // body only reads `.xy`: the Metal emitter drops attribute
        // declarations and the generated wrapper supplies a float2 texcoord.
        let texCoordVec3IsXYOnly = vertexUsesOnlyXYComponentAccess(
            "a_TexCoord", in: vertex
        )
        for declaration in vertexAttributes {
            guard declaration.arraySize == nil,
                  let type = SceneAuthoredShaderValueType(authoredName: declaration.typeName),
                  expectedAttributes[declaration.name] == type
                      || (declaration.name == "a_TexCoord"
                          && type == .float3
                          && texCoordVec3IsXYOnly) else {
                diagnostics.append(.init(
                    code: .unsupportedAttribute,
                    message: "Only vec3 a_Position and vec2 a_TexCoord attributes are supported.",
                    stage: .vertex,
                    line: declaration.line,
                    column: nil
                ))
                continue
            }
        }
        if fragment.declarations.contains(where: { $0.storage == .attribute }) {
            diagnostics.append(.init(
                code: .unsupportedAttribute,
                message: "Fragment shaders cannot declare attributes.",
                stage: .fragment,
                line: nil,
                column: nil
            ))
        }

        let vertexVaryings = typedDeclarations(vertex, storage: .varying, diagnostics: &diagnostics)
        let fragmentVaryings = typedDeclarations(fragment, storage: .varying, diagnostics: &diagnostics)
        if vertexVaryings.reduce(0, { $0 + ($1.2 ?? 1) }) > 32 {
            diagnostics.append(.init(
                code: .unsupportedType,
                message: "Vertex varyings exceed the 32-location frontend limit.",
                stage: .vertex,
                line: nil,
                column: nil
            ))
        }
        let vertexByName = Dictionary(uniqueKeysWithValues: vertexVaryings.map {
            ($0.0, ($0.1, $0.2))
        })
        let activeFragmentVaryings = fragmentVaryings.filter {
            guard let references = SceneAuthoredShaderGlobalReferenceAnalyzer
                .exactReferenceIndices($0.0, in: fragment) else { return true }
            return references.contains { index in
                !deadBindings.omittedFragmentStatementRanges.contains(where: { $0.contains(index) })
            }
        }
        var varyingPrefixFacts: [String: SceneAuthoredShaderVaryingPrefixLink.Fact] = [:]
        let hasLinkMismatch = activeFragmentVaryings.contains { fragmentVarying in
            guard let vertexVarying = vertexByName[fragmentVarying.0] else { return true }
            if vertexVarying.0 == fragmentVarying.1,
               vertexVarying.1 == fragmentVarying.2 { return false }
            guard vertexVarying.1 == nil, fragmentVarying.2 == nil,
                  let vertexWidth = floatVectorWidth(vertexVarying.0),
                  let fragmentWidth = floatVectorWidth(fragmentVarying.1),
                  let fact = SceneAuthoredShaderVaryingPrefixLink.prove(
                      name: fragmentVarying.0,
                      vertexWidth: vertexWidth,
                      fragmentWidth: fragmentWidth,
                      vertex: vertex,
                      fragment: fragment
                  ) else { return true }
            varyingPrefixFacts[fragmentVarying.0] = fact
            return false
        }
        if hasLinkMismatch {
            diagnostics.append(.init(
                code: .stageLinkMismatch,
                message: "Every consumed fragment varying requires a matching vertex output.",
                stage: nil,
                line: nil,
                column: nil
            ))
        }

        var uniforms: [SceneAuthoredShaderUniformDeclaration] = []
        var seenUniforms: Set<String> = []
        var textures: [SceneAuthoredShaderProgram.TextureBinding] = []
        var textureNames: Set<String> = []
        let uniformStages = Dictionary(grouping: [vertex, fragment].flatMap { unit in
            unit.declarations.compactMap { declaration in
                declaration.storage == .uniform && declaration.typeName != "sampler2D"
                    ? (declaration.name, unit.stage) : nil
            }
        }, by: \.0).mapValues { Set($0.map(\.1)) }
        for unit in [vertex, fragment] {
            for declaration in unit.declarations where declaration.storage == .uniform {
                if declaration.typeName == "sampler2D" {
                    guard declaration.arraySize == nil,
                          let slot = SceneShaderSourceTextFacts.textureSlot(declaration.name) else {
                        diagnostics.append(.init(
                            code: .unsupportedSampler,
                            message: "Only g_Texture0 through g_Texture7 sampler2D uniforms are supported.",
                            stage: unit.stage,
                            line: declaration.line,
                            column: nil
                        ))
                        continue
                    }
                    if deadBindings.activeSamplerNames.contains(declaration.name),
                       textureNames.insert(declaration.name).inserted {
                        textures.append(.init(
                            name: declaration.name,
                            slot: slot,
                            channelUse: SceneAuthoredShaderTextureChannelAnalyzer.analyze(
                                samplerName: declaration.name,
                                vertex: vertex,
                                fragment: fragment
                            )
                        ))
                    }
                    continue
                }
                if declaration.name == "mwxRenderSize"
                    || declaration.name == "mwxVertexCoordinates01"
                    || declaration.name == "mwxVertexCoordinates23"
                    || declaration.name == SceneAuthoredShaderProgram.sourceRasterProjectionUniformName
                    || declaration.name == SceneShaderColorBoundary.uniformName {
                    diagnostics.append(.init(
                        code: .unsupportedDeclaration,
                        message: "Uniform '\(declaration.name)' is reserved by the host ABI.",
                        stage: unit.stage,
                        line: declaration.line,
                        column: nil
                    ))
                    continue
                }
                guard let type = SceneAuthoredShaderValueType(
                    authoredName: declaration.typeName
                ), type != .bool else {
                    diagnostics.append(.init(
                        code: .unsupportedType,
                        message: "Uniform '\(declaration.name)' has an unsupported type or array shape.",
                        stage: unit.stage,
                        line: declaration.line,
                        column: nil
                    ))
                    continue
                }
                let arrayCount = declaration.arraySize
                let modernLightShape = SceneAuthoredShaderHostArrayShape.modernLight(
                    name: declaration.name
                )
                guard modernLightShape?.accepts(type: type, count: arrayCount) ?? (
                    arrayCount == nil || isAudioSpectrumArray(
                        name: declaration.name, type: type, count: arrayCount
                    ) || SceneAuthoredShaderHostArrayShape.isEffectLighting(
                        name: declaration.name, type: type, count: arrayCount
                    ) || (type == .float
                        && unit.exactRuntimeLoopUniformArrays.contains(declaration.name))
                ) else {
                    diagnostics.append(.init(
                        code: .unsupportedType,
                        message: "Uniform '\(declaration.name)' has an unsupported array shape.",
                        stage: unit.stage,
                        line: declaration.line,
                        column: nil
                    ))
                    continue
                }
                let identity = "\(unit.stage.rawValue):\(declaration.name)"
                if seenUniforms.insert(identity).inserted,
                   !deadBindings.omittedUniformNames.contains(declaration.name),
                   SceneAuthoredShaderGlobalReferenceAnalyzer.isReferenced(
                       declaration.name,
                       in: unit
                   ) {
                    let fieldName = uniformStages[declaration.name]?.count == 1
                        ? declaration.name
                        : "mwx\(unit.stage == .vertex ? "V" : "F")_\(declaration.name)"
                    uniforms.append(.init(
                        authoredName: declaration.name,
                        fieldName: fieldName,
                        type: type,
                        arrayCount: arrayCount,
                        stage: unit.stage
                    ))
                }
            }
        }
        textures.sort { $0.slot < $1.slot }
        return Validation(
            uniforms: uniforms,
            textures: textures,
            varyings: vertexVaryings,
            varyingPrefixFacts: varyingPrefixFacts,
            omittedVertexStatementRanges: deadBindings.omittedVertexStatementRanges,
            omittedFragmentStatementRanges: deadBindings.omittedFragmentStatementRanges,
            diagnostics: diagnostics
        )
    }

    private static func typedDeclarations(
        _ unit: SceneAuthoredShaderSyntaxUnit,
        storage: SceneAuthoredShaderSyntaxUnit.Storage,
        diagnostics: inout [SceneAuthoredShaderFrontendDiagnostic]
    ) -> [(String, SceneAuthoredShaderValueType, Int?)] {
        unit.declarations.compactMap { declaration in
            guard declaration.storage == storage else { return nil }
            guard let type = SceneAuthoredShaderValueType(authoredName: declaration.typeName),
                  supportedVaryingArray(type: type, count: declaration.arraySize) else {
                diagnostics.append(.init(
                    code: .unsupportedType,
                    message: "Stage declaration '\(declaration.name)' has an unsupported type or array shape.",
                    stage: unit.stage,
                    line: declaration.line,
                    column: nil
                ))
                return nil
            }
            return (declaration.name, type, declaration.arraySize)
        }
    }

    private static func supportedVaryingArray(
        type: SceneAuthoredShaderValueType,
        count: Int?
    ) -> Bool {
        guard let count else { return true }
        return (1 ... 16).contains(count)
            && [.float, .float2, .float3, .float4].contains(type)
    }

    private static func floatVectorWidth(
        _ type: SceneAuthoredShaderValueType
    ) -> Int? {
        switch type {
        case .float2: 2
        case .float3: 3
        case .float4: 4
        default: nil
        }
    }

    private static func makeUniformLayout(
        _ uniforms: [SceneAuthoredShaderUniformDeclaration],
        colorBoundary: SceneShaderColorBoundary?,
        usesSourceRasterProjection: Bool
    ) -> SceneAuthoredShaderUniformLayout? {
        var fields: [SceneAuthoredShaderUniformLayout.Field] = []
        var offset = 0
        for uniform in uniforms {
            let (type, arrayCount) = (uniform.type, uniform.arrayCount)
            let remainder = offset % type.alignment
            if remainder != 0 { offset += type.alignment - remainder }
            fields.append(.init(
                name: uniform.fieldName,
                authoredName: uniform.authoredName,
                stage: uniform.stage,
                type: type,
                arrayCount: arrayCount,
                offset: offset
            ))
            let (next, overflow) = offset.addingReportingOverflow(
                type.byteSize * (arrayCount ?? 1)
            )
            guard !overflow else { return nil }
            offset = next
        }
        let internalType = SceneAuthoredShaderValueType.float2
        let internalRemainder = offset % internalType.alignment
        if internalRemainder != 0 { offset += internalType.alignment - internalRemainder }
        fields.append(.init(name: "mwxRenderSize", type: internalType, offset: offset))
        offset += internalType.byteSize
        for name in ["mwxVertexCoordinates01", "mwxVertexCoordinates23"] {
            let remainder = offset % SceneAuthoredShaderValueType.float4.alignment
            if remainder != 0 { offset += 16 - remainder }
            fields.append(.init(name: name, type: .float4, offset: offset))
            offset += SceneAuthoredShaderValueType.float4.byteSize
        }
        if colorBoundary?.requiresInputMask == true {
            fields.append(.init(
                name: SceneShaderColorBoundary.uniformName, type: .uint, offset: offset
            ))
            offset += SceneAuthoredShaderValueType.uint.byteSize
        }
        let remainder = offset % 16
        if remainder != 0 { offset += 16 - remainder }
        if usesSourceRasterProjection {
            fields.append(.init(
                name: SceneAuthoredShaderProgram.sourceRasterProjectionUniformName,
                type: .float4x4, offset: offset
            ))
            offset += SceneAuthoredShaderValueType.float4x4.byteSize
        }
        guard offset <= 4_096 else { return nil }
        return .init(fields: fields, byteSize: offset)
    }

    private static func isAudioSpectrumArray(
        name: String,
        type: SceneAuthoredShaderValueType,
        count: Int?
    ) -> Bool {
        guard type == .float,
              let count,
              [16, 32, 64].contains(count) else { return false }
        return ["Left", "Right"].contains { channel in
            name == "g_AudioSpectrum\(count)\(channel)"
        }
    }
}

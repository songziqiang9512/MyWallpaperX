import Foundation

nonisolated extension SceneShaderCacheCost {
    mutating func preparedProgram(_ program: SceneShaderPreparedProgram) {
        add(256)
        string(program.cacheKey)
        for source in [program.vertex, program.fragment] {
            add(512)
            string(source.rootRelativePath)
            string(source.source)
            string(source.dependencySHA256)
            string(source.moduleDependencySHA256)
            string(source.variantSHA256)
            string(source.preparedSHA256)
            add(64)
            for entry in source.sourceMap { add(64); string(entry.sourcePath) }
            add(64)
            for entry in source.activeAnnotations {
                add(128)
                string(entry.sourcePath)
                string(entry.annotation.marker)
                string(entry.annotation.raw)
                annotationJSON(entry.annotation.value)
                annotationValue(entry.annotation.variantValue)
            }
            add(64)
            for entry in source.activeDeclarations {
                add(128)
                string(entry.sourcePath)
                string(entry.declaration.type)
                string(entry.declaration.name)
                string(entry.declaration.arraySuffix)
                string(entry.declaration.raw)
            }
            strings(source.compatibilityMacroDependencies)
            add(64)
            for entry in source.dependencies {
                add(64)
                string(entry.relativePath)
                string(entry.rawSHA256)
            }
            add(64)
            for entry in source.moduleDependencies {
                add(128)
                string(entry.sourcePath)
                string(entry.macroEnvironmentSHA256)
            }
        }
    }

    private mutating func annotationJSON(_ value: SceneJSONValue) {
        switch value {
        case let .string(value): string(value)
        case let .array(values):
            add(64)
            for value in values { annotationJSON(value) }
        case let .object(values):
            add(64)
            for (key, value) in values { add(128); string(key); annotationJSON(value) }
        case .null, .bool, .number: add(64)
        }
    }

    private mutating func annotationValue(_ value: SceneShaderAnnotationValue) {
        switch value {
        case let .string(value): string(value)
        case let .array(values):
            add(64)
            for value in values { annotationValue(value) }
        case let .object(values):
            add(64)
            for (key, value) in values { add(128); string(key); annotationValue(value) }
        case .null, .bool, .integer, .number: add(64)
        }
    }
}

nonisolated struct SceneAuthoredShaderPreparationFailure {
    nonisolated enum Phase: String {
        case shaderPreprocessor = "shader-preprocessor"
        case invariant
    }

    nonisolated enum Code: String {
        case shaderStageMissing = "shader-stage-missing"
        case shaderSourceGraphMissing = "shader-source-graph-missing"
        case shaderSourceIdentityMismatch = "shader-source-identity-mismatch"
        case shaderVariantInvalid = "shader-variant-invalid"
        case shaderIncludeMissing = "shader-include-missing"
        case shaderIncludeAmbiguous = "shader-include-ambiguous"
        case shaderIncludeCycle = "shader-include-cycle"
        case shaderDirectiveUnsupported = "shader-directive-unsupported"
        case shaderModuleResolutionRejected = "shader-module-resolution-rejected"
        case shaderConditionInvalid = "shader-condition-invalid"
        case shaderPreprocessorBudgetExceeded =
            "shader-preprocessor-budget-exceeded"
        case shaderPreprocessorDiagnostic = "shader-preprocessor-diagnostic"
        case shaderPreparationInvariant = "shader-preparation-invariant"
    }

    let phase: Phase
    let code: Code
    let details: [String]
}

nonisolated enum SceneAuthoredShaderPreparationResult<Value> {
    case notApplicable
    case rejected(SceneAuthoredShaderPreparationFailure)
    case accepted(Value)
}

nonisolated enum SceneAuthoredShaderPreparation {
    nonisolated private struct PreparationCacheKey: Codable, Hashable {
        nonisolated struct Combo: Codable, Hashable {
            let name: String
            let value: Int
        }

        nonisolated struct Readiness: Codable, Hashable {
            let slot: Int
            let isReady: Bool
        }

        nonisolated struct TextureFormat: Codable, Hashable {
            let slot: Int
            let format: SceneShaderTextureFormat
        }

        let frontendSchemaVersion: Int
        let compilerIdentity: String
        let contractCanonicalSHA256: String
        let sourceGraphSHA256: String
        let compatibilityTarget: SceneShaderCompatibilityTarget
        let combos: [Combo]
        let inactiveComboProviders: [String]
        let textureReadiness: [Readiness]
        let textureFormats: [TextureFormat]

        init(
            contract: SceneShaderContract,
            graph: SceneShaderSourceGraph,
            compatibilityTarget: SceneShaderCompatibilityTarget,
            combos: [String: Int],
            inactiveComboProviders: Set<String>,
            textureReadiness: [Int: Bool],
            textureFormats: [Int: SceneShaderTextureFormat]
        ) {
            frontendSchemaVersion = SceneShaderVariantEnvironment
                .frontendSchemaVersion
            compilerIdentity = SceneShaderCacheIdentity.semantics
            contractCanonicalSHA256 = contract.canonicalSHA256
            // Reuse the immutable contract's actual graph digest, computed
            // once at construction/decoding rather than once per variant.
            sourceGraphSHA256 = contract.sourceGraphCacheSHA256
            self.compatibilityTarget = compatibilityTarget
            self.combos = combos.map {
                Combo(name: $0.key, value: $0.value)
            }.sorted { $0.name < $1.name }
            self.inactiveComboProviders = inactiveComboProviders.sorted()
            self.textureReadiness = textureReadiness.map {
                Readiness(slot: $0.key, isReady: $0.value)
            }.sorted { $0.slot < $1.slot }
            self.textureFormats = textureFormats.map {
                TextureFormat(slot: $0.key, format: $0.value)
            }.sorted { $0.slot < $1.slot }
        }

        func cost(including result: SceneAuthoredShaderPreparationResult<SceneShaderPreparedProgram>) -> Int {
            var cost = SceneShaderCacheCost()
            cost.string(compilerIdentity)
            cost.string(contractCanonicalSHA256)
            cost.string(sourceGraphSHA256)
            cost.add(64)
            for combo in combos { cost.add(64); cost.string(combo.name) }
            cost.strings(inactiveComboProviders)
            for _ in textureReadiness { cost.add(64) }
            for _ in textureFormats { cost.add(64) }
            switch result {
            case let .accepted(program): cost.preparedProgram(program)
            case let .rejected(failure): cost.strings(failure.details)
            case .notApplicable: cost.add(64)
            }
            return cost.bytes
        }
    }

    /// Process-lifetime, bounded single-flight cache for immutable authored
    /// preparation. Both successful and rejected results are cached so a bad
    /// variant cannot repeatedly consume launch CPU. The complete key carries
    /// every preparation input and the current frontend schema version.
    nonisolated private final class PreparationCache: @unchecked Sendable {
        typealias Result = SceneAuthoredShaderPreparationResult<
            SceneShaderPreparedProgram
        >

        private let condition = NSCondition()
        private var entries: SceneShaderCompletedCacheStorage<PreparationCacheKey, Result>
        private var inFlight: [PreparationCacheKey: SceneShaderCacheFlight<Result>] = [:]

        init(capacity: Int) {
            precondition(capacity > 0)
            entries = .init(maximumBytes: 64 * 1_024 * 1_024, maximumEntries: capacity)
        }

        var snapshot: SceneShaderCompletedCacheSnapshot {
            condition.lock()
            defer { condition.unlock() }
            return .init(completedEntries: entries.count, retainedBytes: entries.retainedBytes,
                inFlightOperations: inFlight.count,
                waitingCallers: inFlight.values.reduce(0) { $0 + $1.waiters })
        }

        func result(
            for key: PreparationCacheKey,
            prepare: () -> Result
        ) -> Result {
            condition.lock()
            if let result = entries.value(for: key) {
                condition.unlock()
                return result
            }
            if let flight = inFlight[key] {
                flight.waiters += 1
                while case .none = flight.result { condition.wait() }
                let result = flight.result!
                flight.waiters -= 1
                condition.unlock()
                return result
            }
            let flight = SceneShaderCacheFlight<Result>()
            inFlight[key] = flight
            condition.unlock()

            let result = prepare()
            let cost = key.cost(including: result)

            condition.lock()
            entries.insert(result, for: key, cost: cost)
            flight.result = result
            inFlight.removeValue(forKey: key)
            condition.broadcast()
            condition.unlock()
            return result
        }
    }

    private static let preparationCache = PreparationCache(capacity: 256)

    static var completedCacheSnapshot: SceneShaderCompletedCacheSnapshot { preparationCache.snapshot }

    /// Process restarts must not turn immutable authored source into repeated
    /// preprocessing work. The disk tier stores only accepted prepared source;
    /// failures remain process-local so a repaired cache/input is never held by
    /// a stale negative entry. Full source-graph, combo, readiness, format and
    /// frontend-schema identity lives in the filename digest.
    nonisolated private final class PersistentPreparationCache: @unchecked Sendable {
        nonisolated private struct Envelope: Codable {
            let schemaVersion: Int
            let key: PreparationCacheKey
            let keySHA256: String
            let programSHA256: String
            let program: SceneShaderPreparedProgram
        }

        private let schemaVersion = 1
        private let retainedEntryLimit = 2_048
        private let lock = NSLock()
        private var pruned = false

        func load(
            key: PreparationCacheKey,
            contract: SceneShaderContract
        ) -> SceneShaderPreparedProgram? {
            guard let directory = directoryURL(createIfNeeded: false) else { return nil }
            let keySHA256 = SceneShaderStableDigest.hash(key)
            let url = directory.appendingPathComponent(
                "\(keySHA256).json",
                isDirectory: false
            )
            guard let data = try? Data(contentsOf: url),
                  let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                  envelope.schemaVersion == schemaVersion,
                  envelope.key == key,
                  envelope.keySHA256 == keySHA256,
                  envelope.programSHA256 == SceneShaderStableDigest.hash(envelope.program),
                  valid(envelope.program, key: key, contract: contract) else {
                return nil
            }
            return envelope.program
        }

        func store(
            _ program: SceneShaderPreparedProgram,
            key: PreparationCacheKey
        ) {
            guard let directory = directoryURL(createIfNeeded: true) else { return }
            let keySHA256 = SceneShaderStableDigest.hash(key)
            let envelope = Envelope(
                schemaVersion: schemaVersion,
                key: key,
                keySHA256: keySHA256,
                programSHA256: SceneShaderStableDigest.hash(program),
                program: program
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(envelope) else {
                return
            }
            lock.withLock {
                do {
                    try FileManager.default.createDirectory(
                        at: directory,
                        withIntermediateDirectories: true
                    )
                    if !pruned {
                        prune(directory)
                        pruned = true
                    }
                    try data.write(
                        to: directory.appendingPathComponent("\(keySHA256).json"),
                        options: .atomic
                    )
                } catch {
                    // Cache publication is optional; launch keeps the freshly
                    // prepared in-memory result when disk is unavailable.
                }
            }
        }

        private func directoryURL(createIfNeeded: Bool) -> URL? {
            // Environment override (authoritative when set, see +Support)
            // keeps the tier probeable against an isolated root; the
            // default path stays bound to the real bundle identity and
            // caches directory.
            if SceneAuthoredShaderPreparation
                .persistentCacheEnvironmentOverridePresent {
                return SceneAuthoredShaderPreparation
                    .persistentCacheEnvironmentOverrideURL(
                        versionedName: "SceneShaderPreparation-v\(schemaVersion)",
                        createIfNeeded: createIfNeeded
                    )
            }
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
            let directory = root
                .appendingPathComponent("MyWallpaperX", isDirectory: true)
                .appendingPathComponent(
                    "SceneShaderPreparation-v\(schemaVersion)",
                    isDirectory: true
                )
            guard createIfNeeded else { return directory }
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            return directory
        }

        private func valid(
            _ program: SceneShaderPreparedProgram,
            key: PreparationCacheKey,
            contract: SceneShaderContract
        ) -> Bool {
            guard program.vertex.frontendSchemaVersion == key.frontendSchemaVersion,
                  program.fragment.frontendSchemaVersion == key.frontendSchemaVersion,
                  program.vertex.compatibilityTarget == key.compatibilityTarget,
                  program.fragment.compatibilityTarget == key.compatibilityTarget,
                  program.vertex.stage == .vertex,
                  program.fragment.stage == .fragment else { return false }
            let identity = PreparedProgramIdentity(
                frontendSchemaVersion: key.frontendSchemaVersion,
                contractCanonicalSHA256: contract.canonicalSHA256,
                vertexPreparedSHA256: program.vertex.preparedSHA256,
                fragmentPreparedSHA256: program.fragment.preparedSHA256,
                colorContract: program.colorContract
            )
            return program.cacheKey == SceneShaderStableDigest.hash(identity)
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

    private static let persistentPreparationCache = PersistentPreparationCache()

    private nonisolated struct PreparedPair {
        let vertex: SceneShaderPreparedSource
        let fragment: SceneShaderPreparedSource
    }
    private nonisolated struct StablePreparation {
        let pair: PreparedPair
        let signature: String
    }
    private nonisolated struct PreparedProgramIdentity: Encodable {
        let frontendSchemaVersion: Int
        let contractCanonicalSHA256: String
        let vertexPreparedSHA256: String
        let fragmentPreparedSHA256: String
        let colorContract: SceneShaderColorContract
    }

    private nonisolated struct PreparationIterationIdentity: Encodable {
        let vertexPreparedSHA256: String
        let fragmentPreparedSHA256: String
        let activeSchemaSources: [SceneShaderVariantSchemaSource]
    }

    /// Language compatibility is opt-in at the ownership boundary. A global
    /// product default would rewrite authored branches before the caller has
    /// proved that its selected Program route is actually executable.
    nonisolated static func prepareShaderStages(
        contract: SceneShaderContract,
        compatibilityTarget: SceneShaderCompatibilityTarget = .unprofiledMetal,
        combos: [String: Int],
        inactiveComboProviders: Set<String> = [],
        textureReadiness: [Int: Bool] = [:],
        textureFormats: [Int: SceneShaderTextureFormat] = [:]
    ) -> SceneAuthoredShaderPreparationResult<SceneShaderPreparedProgram> {
        guard let graph = contract.sourceGraph else {
            return .rejected(failure(
                phase: .shaderPreprocessor,
                code: .shaderSourceGraphMissing
            ))
        }

        for stage in contract.stages {
            guard let node = graph.node(at: stage.relativePath),
                  node.source == stage.source,
                  node.rawSHA256.caseInsensitiveCompare(stage.rawSHA256) == .orderedSame else {
                return .rejected(failure(
                    phase: .shaderPreprocessor,
                    code: .shaderSourceIdentityMismatch,
                    details: [stage.kind.rawValue]
                ))
            }
        }
        let cacheKey = PreparationCacheKey(
            contract: contract,
            graph: graph,
            compatibilityTarget: compatibilityTarget,
            combos: combos,
            inactiveComboProviders: inactiveComboProviders,
            textureReadiness: textureReadiness,
            textureFormats: textureFormats
        )
        return preparationCache.result(for: cacheKey) {
            if let cached = persistentPreparationCache.load(
                key: cacheKey,
                contract: contract
            ) {
                return .accepted(cached)
            }
            let result = prepareShaderStagesUncached(
                contract: contract,
                graph: graph,
                compatibilityTarget: compatibilityTarget,
                combos: combos,
                inactiveComboProviders: inactiveComboProviders,
                textureReadiness: textureReadiness,
                textureFormats: textureFormats
            )
            if case let .accepted(program) = result {
                DispatchQueue.global(qos: .utility).async { [program, cacheKey] in
                    persistentPreparationCache.store(program, key: cacheKey)
                }
            }
            return result
        }
    }

    private static func prepareShaderStagesUncached(
        contract: SceneShaderContract,
        graph: SceneShaderSourceGraph,
        compatibilityTarget: SceneShaderCompatibilityTarget,
        combos: [String: Int],
        inactiveComboProviders: Set<String>,
        textureReadiness: [Int: Bool],
        textureFormats: [Int: SceneShaderTextureFormat]
    ) -> SceneAuthoredShaderPreparationResult<SceneShaderPreparedProgram> {
        // Bootstrap with the conservative root/include metadata seed. Apart
        // from source-proven self-gated readiness samplers, conditional graph
        // nodes are discovered by the bounded active-schema iterations below.
        let schemaSources = SceneShaderVariantSchemaSeed.unconditional(
            contract: contract,
            graph: graph
        )
        let baselineResult = converge(
            contract: contract,
            graph: graph,
            initialSources: schemaSources,
            compatibilityTarget: compatibilityTarget,
            combos: combos,
            inactiveComboProviders: inactiveComboProviders,
            textureReadiness: textureReadiness,
            textureFormats: textureFormats
        )
        let baseline: StablePreparation
        switch baselineResult {
        case .accepted(let value): baseline = value
        case .rejected(let failure): return .rejected(failure)
        case .notApplicable:
            return .rejected(failure(
                phase: .invariant,
                code: .shaderPreparationInvariant
            ))
        }
        guard let probeSeeds = SceneShaderVariantSchemaSeed.ambiguityProbeSeeds(
            baseSources: schemaSources,
            graph: graph,
            limit: 8
        ) else { return unstableVariantFailure("active-schema-audit-budget") }
        for probeSeed in probeSeeds {
            if case let .accepted(alternate) = converge(
                contract: contract,
                graph: graph,
                initialSources: probeSeed,
                compatibilityTarget: compatibilityTarget,
                combos: combos,
                inactiveComboProviders: inactiveComboProviders,
                textureReadiness: textureReadiness,
                textureFormats: textureFormats
            ), alternate.signature != baseline.signature {
                return unstableVariantFailure("active-schema-ambiguous")
            }
        }
        return .accepted(preparedProgram(baseline.pair, contract: contract))
    }

    private nonisolated static func converge(
        contract: SceneShaderContract,
        graph: SceneShaderSourceGraph,
        initialSources: [SceneShaderVariantSchemaSource],
        compatibilityTarget: SceneShaderCompatibilityTarget,
        combos: [String: Int],
        inactiveComboProviders: Set<String>,
        textureReadiness: [Int: Bool],
        textureFormats: [Int: SceneShaderTextureFormat]
    ) -> SceneAuthoredShaderPreparationResult<StablePreparation> {
        var schemaSources = initialSources
        var previousSignature: String?
        var signatures: Set<String> = []
        for _ in 0 ..< 8 {
            let result = preparePair(
                contract: contract,
                graph: graph,
                schemaSources: schemaSources,
                compatibilityTarget: compatibilityTarget,
                combos: combos,
                inactiveComboProviders: inactiveComboProviders,
                textureReadiness: textureReadiness,
                textureFormats: textureFormats
            )
            guard case let .accepted(pair) = result else {
                switch result {
                case .rejected(let failure): return .rejected(failure)
                default: return .notApplicable
                }
            }
            let activeSources = activeSchemaSources(
                [pair.vertex, pair.fragment],
                graph: graph
            )
            let signature = SceneShaderStableDigest.hash(PreparationIterationIdentity(
                vertexPreparedSHA256: pair.vertex.preparedSHA256,
                fragmentPreparedSHA256: pair.fragment.preparedSHA256,
                activeSchemaSources: activeSources
            ))
            if signature == previousSignature {
                return .accepted(.init(
                    pair: pair,
                    signature: signature
                ))
            }
            guard signatures.insert(signature).inserted else {
                return unstableVariantFailure("active-schema-cycle")
            }
            previousSignature = signature
            schemaSources = activeSources
        }
        return unstableVariantFailure("active-schema-budget")
    }

    private nonisolated static func preparePair(
        contract: SceneShaderContract,
        graph: SceneShaderSourceGraph,
        schemaSources: [SceneShaderVariantSchemaSource],
        compatibilityTarget: SceneShaderCompatibilityTarget,
        combos: [String: Int],
        inactiveComboProviders: Set<String>,
        textureReadiness: [Int: Bool],
        textureFormats: [Int: SceneShaderTextureFormat]
    ) -> SceneAuthoredShaderPreparationResult<PreparedPair> {
        let vertex = prepare(
            .vertex,
            contract: contract,
            graph: graph,
            schemaSources: schemaSources,
            compatibilityTarget: compatibilityTarget,
            combos: combos,
            inactiveComboProviders: inactiveComboProviders,
            textureReadiness: textureReadiness,
            textureFormats: textureFormats
        )
        let fragment = prepare(
            .fragment,
            contract: contract,
            graph: graph,
            schemaSources: schemaSources,
            compatibilityTarget: compatibilityTarget,
            combos: combos,
            inactiveComboProviders: inactiveComboProviders,
            textureReadiness: textureReadiness,
            textureFormats: textureFormats
        )
        switch (vertex, fragment) {
        case let (.accepted(vertex), .accepted(fragment)):
            return .accepted(.init(vertex: vertex, fragment: fragment))
        case let (.rejected(failure), _), let (_, .rejected(failure)):
            return .rejected(failure)
        default:
            return .notApplicable
        }
    }

    private nonisolated static func activeSchemaSources(
        _ stages: [SceneShaderPreparedSource],
        graph: SceneShaderSourceGraph
    ) -> [SceneShaderVariantSchemaSource] {
        var annotations: [String: [SceneShaderContract.Annotation]] = [:]
        var declarations: [String: [SceneShaderContract.Declaration]] = [:]
        var seenAnnotations: Set<String> = []
        var seenDeclarations: Set<String> = []
        for stage in stages {
            for active in stage.activeAnnotations {
                let key = SceneShaderMetadataIdentity.annotation(active.annotation, path: active.sourcePath)
                guard seenAnnotations.insert(key).inserted else { continue }
                annotations[active.sourcePath, default: []].append(active.annotation)
            }
            for active in stage.activeDeclarations {
                let key = SceneShaderMetadataIdentity.declaration(active.declaration, path: active.sourcePath)
                guard seenDeclarations.insert(key).inserted else { continue }
                declarations[active.sourcePath, default: []].append(active.declaration)
            }
        }
        return graph.nodes.sorted { $0.virtualPath < $1.virtualPath }.map { node in
            .init(
                relativePath: node.virtualPath,
                source: node.source,
                annotations: annotations[node.virtualPath] ?? [],
                declarations: declarations[node.virtualPath] ?? []
            )
        }
    }

    /// Reprojects the exact converged active schema into integer macro facts.
    /// Prepared source deliberately preserves authored identifiers in ordinary
    /// expressions, so source analyzers use these facts instead of guessing
    /// annotation defaults or substituting tokens by name.
    nonisolated static func resolvedIntegerCombos(
        contract: SceneShaderContract,
        prepared: SceneShaderPreparedProgram,
        combos: [String: Int],
        inactiveComboProviders: Set<String> = [],
        textureReadiness: [Int: Bool] = [:],
        textureFormats: [Int: SceneShaderTextureFormat] = [:]
    ) -> [String: Int]? {
        guard let graph = contract.sourceGraph else { return nil }
        let sources = activeSchemaSources(prepared.all, graph: graph)
        let environment: SceneShaderVariantEnvironment
        switch SceneShaderVariantResolver.resolve(
            stage: .fragment,
            schemaSources: sources,
            compatibilityTarget: prepared.fragment.compatibilityTarget,
            explicitCombos: combos,
            inactiveComboProviders: inactiveComboProviders,
            textureReadiness: textureReadiness,
            textureFormats: textureFormats
        ) {
        case let .success(value): environment = value
        case .failure: return nil
        }
        return Dictionary(uniqueKeysWithValues:
            environment.selectedMacroDefinitions().compactMap { name, definition in
                guard case let .defined(.integer(value)) = definition,
                      let exact = Int(exactly: value) else { return nil }
                return (name, exact)
            }
        )
    }

    private nonisolated static func preparedProgram(
        _ pair: PreparedPair,
        contract: SceneShaderContract
    ) -> SceneShaderPreparedProgram {
        let colorContract = SceneShaderColorContract.unresolvedAuthoredPass
        let identity = PreparedProgramIdentity(
            frontendSchemaVersion: SceneShaderVariantEnvironment.frontendSchemaVersion,
            contractCanonicalSHA256: contract.canonicalSHA256,
            vertexPreparedSHA256: pair.vertex.preparedSHA256,
            fragmentPreparedSHA256: pair.fragment.preparedSHA256,
            colorContract: colorContract
        )
        return .init(
            vertex: pair.vertex,
            fragment: pair.fragment,
            colorContract: colorContract,
            cacheKey: SceneShaderStableDigest.hash(identity)
        )
    }

    private nonisolated static func unstableVariantFailure<Value>(
        _ reason: String
    ) -> SceneAuthoredShaderPreparationResult<Value> {
        .rejected(failure(
            phase: .shaderPreprocessor,
            code: .shaderVariantInvalid,
            details: [reason]
        ))
    }

    private nonisolated static func prepare(
        _ kind: SceneShaderContract.StageKind,
        contract: SceneShaderContract,
        graph: SceneShaderSourceGraph,
        schemaSources: [SceneShaderVariantSchemaSource],
        compatibilityTarget: SceneShaderCompatibilityTarget,
        combos: [String: Int],
        inactiveComboProviders: Set<String>,
        textureReadiness: [Int: Bool],
        textureFormats: [Int: SceneShaderTextureFormat]
    ) -> SceneAuthoredShaderPreparationResult<SceneShaderPreparedSource> {
        guard let stage = contract.stages.first(where: { $0.kind == kind }) else {
            return .rejected(failure(
                phase: .invariant,
                code: .shaderStageMissing
            ))
        }
        let variantResult = SceneShaderVariantResolver.resolve(
            stage: kind,
            schemaSources: schemaSources,
            compatibilityTarget: compatibilityTarget,
            explicitCombos: combos,
            inactiveComboProviders: inactiveComboProviders,
            textureReadiness: textureReadiness,
            textureFormats: textureFormats
        )
        let environment: SceneShaderVariantEnvironment
        switch variantResult {
        case .success(let value): environment = value
        case .failure(let failure):
            return .rejected(Self.failure(
                phase: .shaderPreprocessor,
                code: .shaderVariantInvalid,
                details: [failure.code.rawValue, failure.combo ?? "<none>"]
            ))
        }

        switch SceneShaderPreprocessor().preprocess(
            rootRelativePath: stage.relativePath,
            graph: graph,
            environment: environment
        ) {
        case .success(let prepared): return .accepted(prepared)
        case .failure(let failure):
            return .rejected(preprocessorFailure(failure))
        }
    }

    private nonisolated static func preprocessorFailure(
        _ failure: SceneShaderPreprocessor.Failure
    ) -> SceneAuthoredShaderPreparationFailure {
        guard let diagnostic = failure.diagnostics.first else {
            return Self.failure(
                phase: .invariant,
                code: .shaderPreparationInvariant
            )
        }
        let code: SceneAuthoredShaderPreparationFailure.Code
        switch diagnostic.code {
        case .missingRoot: code = .shaderSourceGraphMissing
        case .missingInclude: code = .shaderIncludeMissing
        case .ambiguousInclude: code = .shaderIncludeAmbiguous
        case .includeCycle: code = .shaderIncludeCycle
        case .unsupportedDirective, .unknownDirective, .functionLikeMacro,
             .malformedDirective:
            code = .shaderDirectiveUnsupported
        case .moduleDirectiveSyntax, .moduleUnknown, .moduleCaseMismatch,
             .moduleLightingNonzero, .moduleLightingMacroMissing,
             .moduleLightingMacroNoninteger:
            code = .shaderModuleResolutionRejected
        case .invalidExpression, .unmatchedElse, .duplicateElse,
             .unmatchedEndif, .unmatchedElif, .elifAfterElse,
             .unterminatedConditional:
            code = .shaderConditionInvalid
        case .budgetExceeded: code = .shaderPreprocessorBudgetExceeded
        case .conflictingMacro, .unresolvedEnvironmentDefine:
            code = .shaderVariantInvalid
        case .rejectedInclude, .malformedSourceAnnotation,
             .unterminatedBlockComment, .unsupportedAnnotationPlacement:
            code = .shaderPreprocessorDiagnostic
        }
        return Self.failure(
            phase: .shaderPreprocessor,
            code: code,
            details: failure.diagnostics.flatMap { diagnostic in
                [
                    diagnostic.code.rawValue,
                    diagnostic.relativePath,
                    diagnostic.line.map(String.init) ?? "<none>",
                    diagnostic.message,
                ]
            }
        )
    }

}

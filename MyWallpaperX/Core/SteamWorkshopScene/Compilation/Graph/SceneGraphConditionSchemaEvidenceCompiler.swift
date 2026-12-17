import Foundation

/// Projects only stable zero-valued authored combo defaults into graph
/// admission. Runtime readiness, format, disabled, ambiguous, and nonzero
/// schemas never become an implicit condition provider.
nonisolated enum SceneGraphConditionSchemaEvidenceCompiler {
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias Evidence = SceneGraphConditionSchemaEvidence

    nonisolated private struct ContractFacts {
        let stableZeroKeys: Set<String>
        let unsafeKeys: Set<String>
    }

    static func compile(
        descriptor: SceneRenderDescriptor,
        authoredPlans: [Graph],
        shaderContracts: [SceneShaderContract]
    ) -> [Graph.EffectKey: Evidence] {
        let effectCounts = authoredPlans.reduce(into: [Graph.EffectKey: Int]()) { counts, graph in
            for effect in graph.effects { counts[effect.key, default: 0] += 1 }
        }
        guard !effectCounts.isEmpty else { return [:] }
        lazy var layersByID = Dictionary(grouping: descriptor.layers, by: \.id)
        lazy var materialsByID = Dictionary(grouping: descriptor.materialPasses, by: \.id)
        lazy var contractsByPath = Dictionary(grouping: shaderContracts) { normalized($0.identity) }
        // The outer Optional means not evaluated, not a rejected contract.
        var factsByPath: [String: ContractFacts?] = [:]
        func facts(for node: Graph.Node) -> ContractFacts? {
            guard let materialID = node.materialPassID,
                  let material = unique(materialsByID[materialID]),
                  normalized(material.materialPath) == normalized(node.materialPath ?? ""),
                  let shaderPath = material.shaderPath else { return nil }
            let path = normalized(shaderPath)
            if let cached = factsByPath[path] { return cached }
            let value = unique(contractsByPath[path]).flatMap(contractFacts)
            factsByPath[path] = .some(value)
            return value
        }
        var result: [Graph.EffectKey: Evidence] = [:]
        for graph in authoredPlans {
            guard !graph.effects.isEmpty,
                  let layer = unique(layersByID[graph.layerID]) else { continue }
            let nodesByEffect = Dictionary(grouping: graph.nodes.lazy.filter { $0.kind == .material }, by: \.effect)
            for effect in graph.effects {
                let key = effect.key
                guard effectCounts[key] == 1, graph.layerID == key.layerID,
                      layer.effects.indices.contains(key.effectIndex),
                      layer.effects[key.effectIndex].id == key.descriptorID,
                      let nodes = nodesByEffect[key] else { continue }
                var stableZeroKeys: Set<String> = []
                var unsafeKeys: Set<String> = []
                let supported = nodes.allSatisfy { node in
                    guard let evidence = facts(for: node) else { return false }
                    stableZeroKeys.formUnion(evidence.stableZeroKeys)
                    unsafeKeys.formUnion(evidence.unsafeKeys)
                    return true
                }
                if supported {
                    stableZeroKeys.subtract(unsafeKeys)
                    result[key] = .init(keysProvenZeroWhenMissing: stableZeroKeys)
                }
            }
        }
        return result
    }

    private static func contractFacts(_ contract: SceneShaderContract) -> ContractFacts? {
        guard contract.sourceKind == .authoredSource,
              contract.diagnostics.isEmpty,
              contract.stages.count == 2,
              Set(contract.stages.map(\.kind)) == Set([.vertex, .fragment]),
              let graph = contract.sourceGraph,
              graph.diagnostics.isEmpty else { return nil }
        var collector = UnconditionalEvidenceCollector(graph: graph)
        guard contract.stages.allSatisfy({ collector.collect($0.relativePath) }) else {
            return nil
        }
        let base = collector.sources
        guard let probes = SceneShaderVariantSchemaSeed.ambiguityProbeSeeds(
            baseSources: base,
            graph: graph,
            limit: 8
        ) else { return nil }

        var stable: Set<String>?
        var declared: Set<String> = []
        for seed in [base] + probes {
            let schemas: [SceneShaderVariantResolver.Schema]
            do {
                schemas = try seed.flatMap(SceneShaderVariantResolver.schemas(in:))
            } catch {
                return nil
            }
            let grouped = Dictionary(grouping: schemas, by: \.combo)
            let safe = Set(grouped.compactMap { name, values in
                values.allSatisfy { schema in
                    schema.origin == .authoredCombo
                        && schema.defaultValue == 0
                        && (schema.options?.contains(0) ?? true)
                } ? name : nil
            })
            declared.formUnion(grouped.keys)
            stable = stable.map { $0.intersection(safe) } ?? safe
        }
        let stableZeroKeys = stable ?? []
        return .init(
            stableZeroKeys: stableZeroKeys,
            unsafeKeys: declared.subtracting(stableZeroKeys)
        )
    }

    /// Evidence admission needs the lexical location of an authored schema,
    /// even when a later independent requirement directive is not part of the
    /// shader preprocessor's bootstrap vocabulary. Structural uncertainty still
    /// rejects the contract, and conditional annotations remain probe-only.
    nonisolated private struct UnconditionalEvidenceCollector {
        let graph: SceneShaderSourceGraph
        var visited: Set<String> = []
        var annotations: [String: [SceneShaderContract.Annotation]] = [:]
        var declarations: [String: [SceneShaderContract.Declaration]] = [:]

        var sources: [SceneShaderVariantSchemaSource] {
            Set(annotations.keys).union(declarations.keys).sorted().map { path in
                .init(
                    relativePath: path,
                    annotations: annotations[path] ?? [],
                    declarations: declarations[path] ?? []
                )
            }
        }

        mutating func collect(_ path: String) -> Bool {
            let identity = path.lowercased()
            guard !visited.contains(identity) else { return true }
            visited.insert(identity)
            guard let node = graph.node(at: path) else { return false }
            let parsed = SceneShaderContractSourceParser().parse(
                node.source,
                stageRelativePath: node.virtualPath
            )
            let annotationsByLine = Dictionary(grouping: parsed.annotations, by: \.line)
            let declarationsByLine = Dictionary(grouping: parsed.declarations, by: \.line)
            var localAnnotations: [SceneShaderContract.Annotation] = []
            var localDeclarations: [SceneShaderContract.Declaration] = []
            var includes: [(line: Int, path: String)] = []
            var conditionalElse: [Bool] = []
            var inBlockComment = false
            let lines = node.source.split(
                omittingEmptySubsequences: false,
                whereSeparator: { $0.isNewline }
            )

            for (offset, substring) in lines.enumerated() {
                let line = offset + 1
                let lexical = SceneShaderLexicalScanner.scan(
                    String(substring),
                    inBlockComment: &inBlockComment
                )
                if let directive = SceneShaderDirective.parse(lexical.code) {
                    switch directive {
                    case .ifExpression, .ifdef:
                        conditionalElse.append(false)
                    case .elifExpression:
                        guard !conditionalElse.isEmpty,
                              conditionalElse[conditionalElse.count - 1] == false else {
                            return false
                        }
                    case .elseDirective:
                        guard !conditionalElse.isEmpty,
                              conditionalElse[conditionalElse.count - 1] == false else {
                            return false
                        }
                        conditionalElse[conditionalElse.count - 1] = true
                    case .endif:
                        guard !conditionalElse.isEmpty else { return false }
                        conditionalElse.removeLast()
                    case .include(let includePath) where conditionalElse.isEmpty:
                        includes.append((line, includePath))
                    case .define, .defineFunction, .undef, .include, .require:
                        break
                    case .malformedRequire, .unsupported, .unknown,
                         .unsupportedFunctionMacro, .malformed:
                        return false
                    }
                    continue
                }
                if lexical.code.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                    return false
                }
                guard conditionalElse.isEmpty else { continue }
                localAnnotations.append(contentsOf: annotationsByLine[line] ?? [])
                localDeclarations.append(contentsOf: declarationsByLine[line] ?? [])
            }
            guard !inBlockComment, conditionalElse.isEmpty else { return false }
            annotations[node.virtualPath] = localAnnotations
            declarations[node.virtualPath] = localDeclarations
            for include in includes {
                guard let edge = graph.edge(
                          parentVirtualPath: node.virtualPath,
                          line: include.line
                      ),
                      edge.request == include.path,
                      case let .resolved(childPath) = edge.outcome,
                      collect(childPath) else { return false }
            }
            return true
        }
    }

    private static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").lowercased()
    }

    private static func unique<T>(_ values: [T]?) -> T? {
        guard let values, values.count == 1 else { return nil }
        return values[0]
    }
}

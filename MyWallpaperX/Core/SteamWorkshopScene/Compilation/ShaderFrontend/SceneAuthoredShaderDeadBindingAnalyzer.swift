import Foundation

/// Projects pure dead computations before emission and resource ABI selection.
nonisolated enum SceneAuthoredShaderDeadBindingAnalyzer {
    private static let maximumProjectionStatements = 512
    private static let maximumProjectionWork = 1_000_000
    nonisolated struct Projection {
        let activeSamplerNames: Set<String>
        let omittedUniformNames: Set<String>
        let omittedVertexStatementRanges: [Range<Int>]
        let omittedFragmentStatementRanges: [Range<Int>]
    }

    static func analyze(
        vertex: SceneAuthoredShaderSyntaxUnit,
        fragment: SceneAuthoredShaderSyntaxUnit,
        boundTextureSlots: Set<Int> = []
    ) -> Projection {
        let units = [vertex, fragment]
        let fragmentRanges = removableMainStatements(
            vertex: fragment, vertexVaryings: [:], fragmentReads: [:],
            discardingTextureReads: true
        )
        let fragmentUniforms = Set(fragment.declarations.compactMap { declaration in
            declaration.storage == .uniform && declaration.typeName != "sampler2D"
                ? declaration.name : nil
        }.filter { name in
            !referenced(name, in: vertex)
                && !referenced(name, in: fragment, excluding: fragmentRanges)
        })
        func result(_ active: Set<String>, _ uniforms: Set<String> = [],
                    _ vertexRanges: [Range<Int>] = []) -> Projection {
            .init(activeSamplerNames: active,
                  omittedUniformNames: uniforms.union(fragmentUniforms),
                  omittedVertexStatementRanges: vertexRanges,
                  omittedFragmentStatementRanges: fragmentRanges)
        }
        let samplerNames = Set(units.flatMap { unit in
            unit.declarations.compactMap { declaration in
                declaration.storage == .uniform && declaration.typeName == "sampler2D"
                    ? declaration.name
                    : nil
            }
        })
        var activeSamplerNames = Set(samplerNames.filter { name in
            referenced(name, in: vertex)
                || referenced(name, in: fragment, excluding: fragmentRanges)
        })
        let inactiveSamplerNames = samplerNames.subtracting(activeSamplerNames)
        let resolutionSamplers = Dictionary(uniqueKeysWithValues:
            inactiveSamplerNames.filter { name in
                units.contains { unit in unit.declarations.contains {
                    $0.storage == .uniform && $0.name == name + "Resolution"
                } }
            }.map { ($0 + "Resolution", $0) }
        )
        let uniformNames = Set(vertex.declarations.compactMap { declaration -> String? in
            guard declaration.storage == .uniform,
                  !samplerNames.contains(declaration.name) else { return nil }
            return declaration.name
        }).union(resolutionSamplers.keys)
        guard !uniformNames.isEmpty else { return result(activeSamplerNames) }
        let directlyActiveSlots = Set(activeSamplerNames.compactMap(textureSlot))
        let neutralTextureResolution = inactiveSamplerNames.isEmpty ? nil :
            SceneAuthoredShaderNeutralTextureResolutionAnalyzer.analyze(
                vertex: vertex,
                fragment: fragment,
                activeSamplerSlots: directlyActiveSlots.union(boundTextureSlots)
            )
        var candidates: [(name: String, references: [Int], sampler: String?)] = []
        for name in uniformNames.sorted() {
            let samplerName = resolutionSamplers[name]
            guard !referenced(name, in: fragment, excluding: fragmentRanges),
                  let references = SceneAuthoredShaderGlobalReferenceAnalyzer
                    .exactReferenceIndices(name, in: vertex) else {
                if let samplerName { activeSamplerNames.insert(samplerName) }
                continue
            }
            guard !references.isEmpty else { continue }
            if let samplerName,
               neutralTextureResolution?.resolutionSlot == textureSlot(samplerName) {
                continue
            }
            candidates.append((name, references, samplerName))
        }
        guard !candidates.isEmpty else { return result(activeSamplerNames) }
        let vertexVaryings = Dictionary(uniqueKeysWithValues: vertex.declarations.compactMap {
            declaration -> (String, Int)? in
            guard declaration.storage == .varying, declaration.arraySize == nil,
                  let count = componentCount(declaration.typeName) else { return nil }
            return (declaration.name, count)
        })
        let removableRanges = removableMainStatements(
            vertex: vertex, vertexVaryings: vertexVaryings,
            fragmentReads: varyingComponentReads(in: fragment, excluding: fragmentRanges)
        )
        var omittedUniformNames: Set<String> = []
        for candidate in candidates {
            guard candidate.references.allSatisfy({ index in
                removableRanges.contains(where: { $0.contains(index) })
            }) else {
                if let samplerName = candidate.sampler { activeSamplerNames.insert(samplerName) }
                continue
            }
            omittedUniformNames.insert(candidate.name)
        }
        return result(activeSamplerNames, omittedUniformNames,
                      omittedUniformNames.isEmpty ? [] : removableRanges)
    }

    static func activeSamplerNames(
        vertexSource: String,
        fragmentSource: String,
        runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds = .none,
        boundTextureSlots: Set<Int> = []
    ) -> Set<String>? {
        let (vertex, fragment) = syntaxOutputs(
            vertexSource: vertexSource,
            fragmentSource: fragmentSource,
            runtimeLoopBounds: runtimeLoopBounds
        )
        guard vertex.diagnostics.isEmpty,
              fragment.diagnostics.isEmpty,
              let vertexUnit = vertex.unit,
              let fragmentUnit = fragment.unit else { return nil }
        return analyze(vertex: vertexUnit, fragment: fragmentUnit,
                       boundTextureSlots: boundTextureSlots).activeSamplerNames
    }

    /// Projects active sampler names for schema construction when the bounded
    /// frontend is otherwise healthy but a runtime loop remains unresolved.
    ///
    /// The normal `activeSamplerNames` path intentionally returns `nil` for a
    /// dynamic loop so executable frontend admission remains fail-closed.  A
    /// prepared generic artifact still needs a conservative resource schema in
    /// order to report the actual sampler envelope, however.  In that narrow
    /// case we lex top-level sampler declarations and retain every lexical use;
    /// this is an over-approximation for metadata only and never authorizes
    /// frontend compilation or execution.
    static func activeSamplerNamesForSchema(
        vertexSource: String,
        fragmentSource: String,
        runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds = .none,
        boundTextureSlots: Set<Int> = []
    ) -> Set<String>? {
        if let names = activeSamplerNames(
            vertexSource: vertexSource,
            fragmentSource: fragmentSource,
            runtimeLoopBounds: runtimeLoopBounds,
            boundTextureSlots: boundTextureSlots
        ) {
            return names
        }

        let (vertex, fragment) = syntaxOutputs(
            vertexSource: vertexSource,
            fragmentSource: fragmentSource,
            runtimeLoopBounds: runtimeLoopBounds
        )
        let diagnostics = vertex.diagnostics + fragment.diagnostics
        guard !diagnostics.isEmpty,
              diagnostics.allSatisfy({ $0.code == .dynamicLoop }) else {
            return nil
        }
        let vertexLex = SceneAuthoredShaderLexer.lex(
            source: vertexSource,
            stage: .vertex
        )
        let fragmentLex = SceneAuthoredShaderLexer.lex(
            source: fragmentSource,
            stage: .fragment
        )
        guard vertexLex.diagnostics.isEmpty,
              fragmentLex.diagnostics.isEmpty else {
            return nil
        }
        guard let vertexProjection = lexicalSamplerProjection(vertexLex.tokens),
              let fragmentProjection = lexicalSamplerProjection(fragmentLex.tokens) else {
            return nil
        }
        let declarations = vertexProjection.declarations.union(
            fragmentProjection.declarations
        )
        let references = vertexProjection.references.union(
            fragmentProjection.references
        )
        let resolutionDependencies = declarations.filter { name in
            guard let slot = textureSlot(name), boundTextureSlots.contains(slot) else { return false }
            return references.contains(name + "Resolution")
        }
        return declarations.intersection(references).union(resolutionDependencies)
    }

    private static func syntaxOutputs(
        vertexSource: String,
        fragmentSource: String,
        runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds
    ) -> (
        vertex: SceneAuthoredShaderSyntaxAnalyzer.Output,
        fragment: SceneAuthoredShaderSyntaxAnalyzer.Output
    ) {
        let vertex = SceneAuthoredShaderSyntaxAnalyzer.analyze(
            lexerOutput: SceneAuthoredShaderLexer.lex(
                source: vertexSource,
                stage: .vertex
            ),
            stage: .vertex,
            provenRuntimeLoopBounds: runtimeLoopBounds.vertex
        )
        let fragment = SceneAuthoredShaderSyntaxAnalyzer.analyze(
            lexerOutput: SceneAuthoredShaderLexer.lex(
                source: fragmentSource,
                stage: .fragment
            ),
            stage: .fragment,
            provenRuntimeLoopBounds: runtimeLoopBounds.fragment
        )
        return (vertex, fragment)
    }

    nonisolated private struct LexicalSamplerProjection {
        let declarations: Set<String>
        let references: Set<String>
    }

    private static func lexicalSamplerProjection(
        _ tokens: [SceneAuthoredShaderToken]
    ) -> LexicalSamplerProjection? {
        var declarations: [String: Range<Int>] = [:]
        var declarationRanges: [Range<Int>] = []
        var braceDepth = 0
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.text == "{" {
                braceDepth += 1
                index += 1
                continue
            }
            if token.text == "}" {
                guard braceDepth > 0 else { return nil }
                braceDepth -= 1
                index += 1
                continue
            }
            guard braceDepth == 0,
                  token.text == "uniform",
                  index + 3 < tokens.count,
                  tokens[index + 1].kind == .identifier,
                  tokens[index + 1].text.caseInsensitiveCompare("sampler2D")
                      == .orderedSame,
                  tokens[index + 2].kind == .identifier else {
                index += 1
                continue
            }
            var end = index + 3
            if tokens[end].text == "[" {
                guard end + 2 < tokens.count,
                      tokens[end + 1].kind == .number,
                      tokens[end + 2].text == "]" else {
                    return nil
                }
                end += 3
            }
            guard end < tokens.count, tokens[end].text == ";" else {
                return nil
            }
            let name = tokens[index + 2].text
            guard declarations[name] == nil else { return nil }
            let range = index..<(end + 1)
            declarations[name] = range
            declarationRanges.append(range)
            index = end + 1
        }
        guard braceDepth == 0 else { return nil }
        guard !declarations.isEmpty else {
            return .init(declarations: [], references: [])
        }
        let references = Set(tokens.indices.compactMap { index -> String? in
            guard tokens[index].kind == .identifier,
                  !declarationRanges.contains(where: { $0.contains(index) }) else {
                return nil
            }
            return tokens[index].text
        })
        return .init(declarations: Set(declarations.keys), references: references)
    }

    /// One deletion proof serves both the bounded emitter and compiler input.
    /// Only main's top-level statements participate; nested/control-flow work
    /// and authored helper bodies remain the compiler's responsibility.
    private static func removableMainStatements(
        vertex: SceneAuthoredShaderSyntaxUnit,
        vertexVaryings: [String: Int],
        fragmentReads: [String: Set<Int>],
        discardingTextureReads: Bool = false
    ) -> [Range<Int>] {
        guard let main = vertex.functions.first(where: { $0.name == "main" }) else {
            return []
        }
        let tokens = vertex.tokens
        guard let statementRanges = SceneAuthoredShaderUniformRGBMixAnalyzer
            .topLevelStatements(in: main.bodyRange, tokens: tokens, skippingNestedBlocks: true),
              statementRanges.count <= maximumProjectionStatements else { return [] }
        let statements = statementRanges.map { $0.lowerBound..<($0.upperBound + 1) }
        var referencesByVarying: [String: [Int]] = [:]
        for index in tokens.indices where vertexVaryings[tokens[index].text] != nil {
            referencesByVarying[tokens[index].text, default: []].append(index)
        }
        let declarationIndices = Set(vertex.declarations.flatMap { $0.range })
        var writes: [Range<Int>: (name: String, components: Set<Int>)] = [:]
        for range in statements where range.count >= 6 {
            let start = range.lowerBound
            let name = tokens[start].text
            let swizzle = tokens[start + 2].text
            guard let count = vertexVaryings[name], tokens[start + 1].text == ".",
                  let mask = componentMask(swizzle, componentCount: count),
                  mask.count == swizzle.count,
                  ["xyzw", "rgba", "stpq"].contains(where: { family in
                      swizzle.allSatisfy { family.contains($0) }
                  }),
                  ["=", "+=", "-=", "*=", "/="].contains(tokens[start + 3].text),
                  mask.isDisjoint(with: fragmentReads[name] ?? []),
                  discardable((start + 4)..<(range.upperBound - 1), in: vertex) else {
                continue
            }
            writes[range] = (name, mask)
        }
        // Consider all dead writes together, including compound writes. Any
        // read outside that set keeps the affected components and their inputs.
        var changed = true
        var remainingWork = maximumProjectionWork
        while changed {
            changed = false
            let candidateIndices = Set(writes.keys.flatMap { $0 })
            for (range, write) in writes {
                var hasLiveRead = false
                for index in referencesByVarying[write.name] ?? [] {
                    remainingWork -= 1
                    guard remainingWork >= 0 else { return [] }
                    if !declarationIndices.contains(index), !candidateIndices.contains(index),
                       !write.components.isDisjoint(with: componentMask(
                           at: index, in: vertex,
                           componentCount: vertexVaryings[write.name] ?? 4
                       )) {
                        hasLiveRead = true
                        break
                    }
                }
                if hasLiveRead {
                    writes.removeValue(forKey: range)
                    changed = true
                }
            }
        }
        var omitted = Set(writes.keys)
        let globalNames = Set(vertex.declarations.map(\.name))
        let locals: [(name: String, range: Range<Int>)] = statements.compactMap { range in
            let start = range.lowerBound
            guard range.count >= 5,
                  SceneAuthoredShaderValueType(authoredName: tokens[start].text) != nil,
                  tokens[start + 1].kind == .identifier,
                  tokens[start + 2].text == "=",
                  !globalNames.contains(tokens[start + 1].text),
                  !tokens[main.parameterRange].contains(where: {
                      $0.text == tokens[start + 1].text
                  }) else { return nil }
            let name = tokens[start + 1].text
            let initializer = (start + 3)..<(range.upperBound - 1)
            guard !initializer.contains(where: { tokens[$0].text == name }),
                  SceneAuthoredShaderTokenScanner.split(
                    initializer, separator: ",", tokens: tokens
                  )?.count == 1,
                  discardable(initializer, in: vertex,
                              discardingTextureReads: discardingTextureReads),
                  !discardingTextureReads || discardableExpressionType(
                    initializer, in: vertex, work: &remainingWork
                  ) == SceneAuthoredShaderValueType(authoredName: tokens[start].text)
            else { return nil }
            return (name, range)
        }
        guard remainingWork >= 0 else { return [] }
        var localReferences: [String: [Int]] = [:]
        let localNames = Set(locals.map(\.name))
        for index in main.bodyRange where localNames.contains(tokens[index].text) {
            localReferences[tokens[index].text, default: []].append(index)
        }
        var omittedIndices = Set(omitted.flatMap { $0 })
        // Walk backward through declaration order. Every use must already be
        // deleted; a forward reference or ambiguous definition stays live.
        // This closure evaluates no values and builds no SSA/control-flow graph.
        for local in locals.reversed() {
            guard (localReferences[local.name] ?? []).allSatisfy({ index in
                local.range.contains(index) || omittedIndices.contains(index)
            }) else { continue }
            omitted.insert(local.range)
            omittedIndices.formUnion(local.range)
        }
        return omitted.sorted { $0.lowerBound < $1.lowerBound }
    }

    private static func discardable(
        _ range: Range<Int>, in unit: SceneAuthoredShaderSyntaxUnit,
        discardingTextureReads: Bool = false
    ) -> Bool {
        SceneAuthoredShaderColorTransferAnalyzer.helperCallsArePureAndUnsampled(
            fragment: unit, expressionRanges: [range], discardingExpression: true,
            discardingTextureReads: discardingTextureReads
        )
    }

    /// Deletion must not hide an invalid initializer before the compiler sees
    /// it. Type queries alone intentionally leave constructor children unchecked.
    private static func discardableExpressionType(
        _ rawRange: Range<Int>, in unit: SceneAuthoredShaderSyntaxUnit,
        work: inout Int
    ) -> SceneAuthoredShaderValueType? {
        work -= rawRange.count
        guard work >= 0, !rawRange.isEmpty else { return nil }
        let tokens = unit.tokens
        var range = rawRange
        while range.count > 1, ["+", "-"].contains(tokens[range.lowerBound].text) {
            range = (range.lowerBound + 1)..<range.upperBound
        }
        if range.count >= 2, tokens[range.lowerBound].text == "(",
           SceneAuthoredShaderTokenScanner.matchingParenthesis(
            tokens: tokens, opening: range.lowerBound
           ) == range.upperBound - 1 {
            return discardableExpressionType(
                (range.lowerBound + 1)..<(range.upperBound - 1), in: unit, work: &work
            )
        }
        if range.count > 2, tokens[range.upperBound - 2].text == ".",
           let base = discardableExpressionType(
            range.lowerBound..<(range.upperBound - 2), in: unit, work: &work
           ), let width = componentCount(base.rawValue) {
            let swizzle = tokens[range.upperBound - 1].text
            guard ["xyzw", "rgba", "stpq"].contains(where: { family in
                swizzle.allSatisfy { family.contains($0) }
            }), componentMask(swizzle, componentCount: width) != nil else { return nil }
            return SceneAuthoredShaderValueType(
                authoredName: swizzle.count == 1 ? "float" : "vec\(swizzle.count)"
            )
        }
        if range.count >= 3, tokens[range.lowerBound].kind == .identifier,
           tokens[range.lowerBound + 1].text == "(",
           SceneAuthoredShaderTokenScanner.matchingParenthesis(
            tokens: tokens, opening: range.lowerBound + 1
           ) == range.upperBound - 1 {
            let index = range.lowerBound
            let name = tokens[index].text
            guard unit.defines[name] == nil,
                  !unit.functions.contains(where: { $0.name == name }),
                  let references = SceneAuthoredShaderGlobalReferenceAnalyzer
                    .exactReferenceIndices(name, in: unit), references.contains(index),
                  !references.contains(where: { reference in
                      guard reference > 0, reference + 1 < tokens.count,
                            tokens[reference + 1].text == "(" else { return false }
                      return tokens[reference - 1].text == "void"
                          || SceneAuthoredShaderValueType(
                            authoredName: tokens[reference - 1].text
                          ) != nil
                          || SceneAuthoredShaderGlobalReferenceAnalyzer
                            .structureTypeNames(in: unit).contains(tokens[reference - 1].text)
                  }),
                  let arguments = SceneAuthoredShaderBuiltInVectorConversion.argumentRanges(
                    opening: index + 1, closing: range.upperBound - 1, tokens: tokens
                  ) else { return nil }
            if let count = SceneAuthoredShaderMetalEmitter.textureSampleArgumentCount(
                name, functionNames: []
            ) {
                guard arguments.count == count, arguments[0].count == 1 else { return nil }
                let samplerIndex = arguments[0].lowerBound
                let sampler = tokens[samplerIndex].text
                guard unit.defines[sampler] == nil,
                      unit.declarations.contains(where: {
                          $0.storage == .uniform && $0.typeName == "sampler2D"
                              && $0.name == sampler && $0.arraySize == nil
                      }), SceneAuthoredShaderGlobalReferenceAnalyzer.exactReferenceIndices(
                        sampler, in: unit
                      )?.contains(samplerIndex) == true,
                      discardableExpressionType(arguments[1], in: unit, work: &work) == .float2
                else { return nil }
                if count == 3 {
                    guard discardableExpressionType(
                        arguments[2], in: unit, work: &work
                    ) == .float || (arguments[2].count == 1
                        && tokens[arguments[2].lowerBound].kind == .number)
                    else { return nil }
                }
                return .float4
            }
            var argumentTypes: [SceneAuthoredShaderValueType] = []
            for argument in arguments {
                guard let type = discardableExpressionType(argument, in: unit, work: &work)
                else { return nil }
                argumentTypes.append(type)
            }
            if let type = SceneAuthoredShaderValueType(authoredName: name),
               let width = componentCount(type.rawValue) {
                let widths = argumentTypes.compactMap { value -> Int? in
                    if [.int, .uint].contains(value) { return 1 }
                    return componentCount(value.rawValue)
                }
                guard widths.count == arguments.count, !widths.isEmpty,
                      (widths.count == 1 && (widths[0] == 1 || widths[0] >= width))
                        || widths.reduce(0, +) == width else { return nil }
                return type
            }
        } else {
            var index = range.lowerBound
            while index + 1 < range.upperBound {
                if tokens[index].kind == .identifier, tokens[index + 1].text == "(",
                   let closing = SceneAuthoredShaderTokenScanner.matchingParenthesis(
                    tokens: tokens, opening: index + 1
                   ), closing < range.upperBound {
                    guard discardableExpressionType(index..<(closing + 1), in: unit, work: &work) != nil
                    else { return nil }
                    index = closing + 1
                } else { index += 1 }
            }
        }
        return SceneAuthoredShaderBuiltInVectorConversion.componentExpression(
            range, tokens: tokens, unit: unit
        )?.type
    }

    /// Blank proven token ranges without shifting diagnostics or fragment
    /// source. A token/source mismatch (for example macro expansion) keeps the
    /// original input instead of applying offsets to unproven text.
    static func projectSources(
        vertex: String, fragment: String, boundTextureSlots: Set<Int> = []
    ) -> (vertex: String, fragment: String) {
        let outputs = (
            vertex: SceneAuthoredShaderSyntaxAnalyzer.analyzeForTypeConversions(
                lexerOutput: SceneAuthoredShaderLexer.lex(source: vertex, stage: .vertex),
                stage: .vertex
            ),
            fragment: SceneAuthoredShaderSyntaxAnalyzer.analyzeForTypeConversions(
                lexerOutput: SceneAuthoredShaderLexer.lex(source: fragment, stage: .fragment),
                stage: .fragment
            )
        )
        guard outputs.vertex.diagnostics.isEmpty, outputs.fragment.diagnostics.isEmpty,
              let vertexUnit = outputs.vertex.unit, let fragmentUnit = outputs.fragment.unit else {
            return (vertex, fragment)
        }
        let projection = analyze(vertex: vertexUnit, fragment: fragmentUnit,
                                 boundTextureSlots: boundTextureSlots)
        return (
            projectSource(vertex, unit: vertexUnit, ranges: projection.omittedVertexStatementRanges),
            projectSource(fragment, unit: fragmentUnit, ranges: projection.omittedFragmentStatementRanges)
        )
    }

    private static func projectSource(
        _ source: String, unit: SceneAuthoredShaderSyntaxUnit, ranges omitted: [Range<Int>]
    ) -> String {
        guard !omitted.isEmpty else { return source }
        var scalars = Array(source.unicodeScalars)
        var lineStarts = [0]
        for index in scalars.indices where scalars[index] == "\n" {
            lineStarts.append(index + 1)
        }
        var ranges: [Range<Int>] = []
        for range in omitted {
            let tokens = unit.tokens[range]
            guard let first = tokens.first, let last = tokens.last,
                  lineStarts.indices.contains(first.line - 1),
                  lineStarts.indices.contains(last.line - 1) else { return source }
            let start = lineStarts[first.line - 1] + first.column - 1
            let end = lineStarts[last.line - 1] + last.column - 1 + last.text.unicodeScalars.count
            guard start >= 0, end <= scalars.count, start < end else { return source }
            for token in tokens {
                guard lineStarts.indices.contains(token.line - 1) else { return source }
                let offset = lineStarts[token.line - 1] + token.column - 1
                let spelling = Array(token.text.unicodeScalars)
                guard offset >= start, offset + spelling.count <= end,
                      Array(scalars[offset..<(offset + spelling.count)]) == spelling else {
                    return source
                }
            }
            ranges.append(start..<end)
        }
        for range in ranges {
            for index in range where scalars[index] != "\n" && scalars[index] != "\r" {
                scalars[index] = " "
            }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func varyingComponentReads(
        in unit: SceneAuthoredShaderSyntaxUnit,
        excluding omitted: [Range<Int>] = []
    ) -> [String: Set<Int>] {
        var result: [String: Set<Int>] = [:]
        for declaration in unit.declarations where declaration.storage == .varying {
            guard declaration.arraySize == nil,
                  let count = componentCount(declaration.typeName) else { continue }
            for index in referenceIndices(declaration.name, in: unit)
            where !omitted.contains(where: { $0.contains(index) }) {
                result[declaration.name, default: []].formUnion(
                    componentMask(at: index, in: unit, componentCount: count)
                )
            }
        }
        return result
    }

    private static func componentMask(
        at index: Int,
        in unit: SceneAuthoredShaderSyntaxUnit,
        componentCount: Int
    ) -> Set<Int> {
        guard index + 2 < unit.tokens.count,
              unit.tokens[index + 1].text == ".",
              let mask = componentMask(
                  unit.tokens[index + 2].text,
                  componentCount: componentCount
              ) else { return Set(0..<componentCount) }
        return mask
    }

    private static func componentMask(
        _ swizzle: String,
        componentCount: Int
    ) -> Set<Int>? {
        let mapping: [Character: Int] = [
            "x": 0, "r": 0, "s": 0,
            "y": 1, "g": 1, "t": 1,
            "z": 2, "b": 2, "p": 2,
            "w": 3, "a": 3, "q": 3,
        ]
        let values = swizzle.compactMap { mapping[$0] }
        guard values.count == swizzle.count,
              !values.isEmpty,
              values.allSatisfy({ $0 < componentCount }) else { return nil }
        return Set(values)
    }

    private static func componentCount(_ type: String) -> Int? {
        switch SceneAuthoredShaderValueType(authoredName: type) {
        case .float: 1
        case .float2: 2
        case .float3: 3
        case .float4: 4
        default: nil
        }
    }

    private static func referenced(
        _ name: String,
        in unit: SceneAuthoredShaderSyntaxUnit,
        excluding omitted: [Range<Int>] = []
    ) -> Bool {
        referenceIndices(name, in: unit).contains { index in
            !omitted.contains(where: { $0.contains(index) })
        }
    }

    private static func referenceIndices(
        _ name: String,
        in unit: SceneAuthoredShaderSyntaxUnit
    ) -> [Int] {
        let declarations = unit.declarations.filter { $0.name == name }.map(\.range)
        return unit.tokens.indices.filter { index in
            unit.tokens[index].text == name
                && !declarations.contains(where: { $0.contains(index) })
        }
    }

    private static func textureSlot(_ name: String) -> Int? {
        guard name.hasPrefix("g_Texture") else { return nil }
        return Int(name.dropFirst("g_Texture".count))
    }
}

import Foundation

nonisolated enum SceneAuthoredShaderLoopAnalyzer {
    nonisolated struct Output {
        let work: Int
        let boundedUniformReferences: [SceneAuthoredShaderToken: Int]
        let constantParameterArraysByFunctionIndex: [Int: Set<String>]
        let exactRuntimeLoopUniformArrays: Set<String>
        let diagnostics: [SceneAuthoredShaderFrontendDiagnostic]
    }

    nonisolated private struct FunctionWork {
        var loopWork = 0
        var calls: [Int: Int] = [:]
        var boundedUniformReferences: [SceneAuthoredShaderToken: Int] = [:]
        var constantParameterArrays: Set<String> = []
        var exactRuntimeLoopUniformArrays: Set<String> = []
    }

    nonisolated private struct MutableParameterFacts {
        let count: Int
        let ordinals: Set<Int>
    }

    private static let maximumLoopIterations = 256
    private static let maximumStaticLoopWork = 4_096

    static func mutableArgumentNames(
        in range: Range<Int>, unit: SceneAuthoredShaderSyntaxUnit
    ) -> Set<String> {
        mutableArgumentNames(
            in: range, tokens: unit.tokens,
            functionIndicesByName: Dictionary(grouping: unit.functions.indices) {
                unit.functions[$0].name
            },
            mutableFactsByFunctionIndex: Dictionary(uniqueKeysWithValues: unit.functions.indices.map {
                ($0, mutableParameterFacts(for: unit.functions[$0], tokens: unit.tokens))
            }), unknownCallsAreMutable: true
        )
    }

    static func analyze(
        functions: [SceneAuthoredShaderSyntaxUnit.Function],
        calleeFirst: [Int],
        indicesByName: [String: [Int]],
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        declarations: [SceneAuthoredShaderSyntaxUnit.Declaration],
        provenRuntimeLoopBounds: [String: SceneAuthoredShaderExactScalarFact],
        stage: SceneShaderContract.StageKind
    ) -> Output {
        let globalConstants = SceneAuthoredShaderStaticLoopAdmission.GlobalIntegerConstants(
            tokens: tokens, defines: defines)
        let mutableFacts = Dictionary(uniqueKeysWithValues: functions.indices.map {
            ($0, mutableParameterFacts(for: functions[$0], tokens: tokens))
        })
        var directWork: [Int: FunctionWork] = [:]
        for index in functions.indices {
            let mutableNames = mutableArgumentNames(
                in: functions[index].bodyRange,
                tokens: tokens,
                functionIndicesByName: indicesByName,
                mutableFactsByFunctionIndex: mutableFacts
            )
            let loopConstants = globalConstants.values(
                tokens: tokens, before: functions[index].headerRange.lowerBound,
                functionBody: functions[index].bodyRange,
                mutableArgumentNames: mutableNames
            ).merging(defines) { _, defined in defined }
            let result = functionWork(
                in: functions[index].bodyRange,
                functionBody: functions[index].bodyRange,
                tokens: tokens,
                defines: loopConstants,
                declarations: declarations,
                parameterArrays: SceneAuthoredShaderBoundedLoopAdmission.parameterArrays(
                    in: functions[index].parameterRange,
                    tokens: tokens
                ),
                parameterRange: functions[index].parameterRange,
                provenRuntimeLoopBounds: provenRuntimeLoopBounds,
                functionIndicesByName: indicesByName,
                mutableArgumentNames: mutableNames,
                multiplier: 1,
                stage: stage
            )
            if !result.diagnostics.isEmpty {
                return Output(
                    work: 0,
                    boundedUniformReferences: [:],
                    constantParameterArraysByFunctionIndex: [:],
                    exactRuntimeLoopUniformArrays: [],
                    diagnostics: result.diagnostics
                )
            }
            directWork[index] = result.work
        }
        guard let mainIndex = functions.indices.first(where: {
            functions[$0].name == "main"
        }) else {
            return Output(
                work: 0,
                boundedUniformReferences: [:],
                constantParameterArraysByFunctionIndex: [:],
                exactRuntimeLoopUniformArrays: [],
                diagnostics: []
            )
        }
        let total = expandedWork(for: mainIndex, directWork: directWork, calleeFirst: calleeFirst)
        guard total <= maximumStaticLoopWork else {
            return Output(
                work: total,
                boundedUniformReferences: [:],
                constantParameterArraysByFunctionIndex: [:],
                exactRuntimeLoopUniformArrays: [],
                diagnostics: [.init(
                code: .loopBudgetExceeded,
                message: "Shader expanded static work \(total) exceeds \(maximumStaticLoopWork).",
                stage: stage,
                line: nil,
                column: nil
            )])
        }
        var bounds: [SceneAuthoredShaderToken: Int] = [:]
        for work in directWork.values {
            guard SceneAuthoredShaderBoundedLoopAdmission.mergeBounds(
                work.boundedUniformReferences,
                into: &bounds
            ) else {
                return Output(
                    work: total,
                    boundedUniformReferences: [:],
                    constantParameterArraysByFunctionIndex: [:],
                    exactRuntimeLoopUniformArrays: [],
                    diagnostics: [.init(
                    code: .dynamicLoop,
                    message: "One loop-bound uniform has conflicting array extents.",
                    stage: stage,
                    line: nil,
                    column: nil
                )])
            }
        }
        let constantArrays = directWork.compactMapValues { work in
            work.constantParameterArrays.isEmpty ? nil : work.constantParameterArrays
        }
        return Output(
            work: total,
            boundedUniformReferences: bounds,
            constantParameterArraysByFunctionIndex: constantArrays,
            exactRuntimeLoopUniformArrays: Set(directWork.values.flatMap {
                $0.exactRuntimeLoopUniformArrays
            }),
            diagnostics: []
        )
    }

    nonisolated private struct FunctionWorkOutput {
        let work: FunctionWork
        let diagnostics: [SceneAuthoredShaderFrontendDiagnostic]
    }

    private static func functionWork(
        in range: Range<Int>,
        functionBody: Range<Int>,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        declarations: [SceneAuthoredShaderSyntaxUnit.Declaration],
        parameterArrays: [String: Int],
        parameterRange: Range<Int>,
        provenRuntimeLoopBounds: [String: SceneAuthoredShaderExactScalarFact],
        functionIndicesByName: [String: [Int]],
        mutableArgumentNames: Set<String>,
        multiplier: Int,
        stage: SceneShaderContract.StageKind
    ) -> FunctionWorkOutput {
        var cursor = range.lowerBound
        var result = FunctionWork()
        while cursor < range.upperBound {
            guard tokens[cursor].text == "for" else {
                if cursor + 1 < tokens.count,
                   tokens[cursor + 1].text == "(",
                   let functionIndices = functionIndicesByName[tokens[cursor].text] {
                    for functionIndex in functionIndices {
                        guard add(multiplier, to: &result.calls[functionIndex, default: 0]) else {
                            return budgetFailure(token: tokens[cursor], stage: stage)
                        }
                    }
                }
                cursor += 1
                continue
            }
            guard cursor + 1 < tokens.count,
                  tokens[cursor + 1].text == "(",
                  let close = matchingDelimiter(at: cursor + 1, tokens: tokens),
                  let body = statementRange(after: close, tokens: tokens),
                  let loop = loopAdmission(
                      header: (cursor + 2)..<close,
                      body: body,
                      functionBody: functionBody,
                      loopIndex: cursor,
                      tokens: tokens,
                      defines: defines,
                      declarations: declarations,
                      parameterArrays: parameterArrays,
                      parameterRange: parameterRange,
                      provenRuntimeLoopBounds: provenRuntimeLoopBounds,
                      mutableArgumentNames: mutableArgumentNames
                  ),
                  loop.iterations <= maximumLoopIterations,
                  SceneAuthoredShaderBoundedLoopAdmission.mergeBounds(
                      loop.boundedUniformReferences,
                      into: &result.boundedUniformReferences
                  ) else {
                return FunctionWorkOutput(work: .init(), diagnostics: [diagnostic(
                    "Shader for-loop must have a static bound of at most \(maximumLoopIterations).",
                    token: tokens[cursor],
                    stage: stage
                )])
            }
            result.constantParameterArrays.formUnion(loop.constantParameterArrays)
            result.exactRuntimeLoopUniformArrays.formUnion(
                loop.exactRuntimeLoopUniformArrays
            )
            let iterations = loop.iterations
            let (weightedIterations, overflow) = multiplier.multipliedReportingOverflow(
                by: iterations
            )
            guard !overflow,
                  add(weightedIterations, to: &result.loopWork) else {
                return budgetFailure(token: tokens[cursor], stage: stage)
            }
            let nested = functionWork(
                in: body,
                functionBody: functionBody,
                tokens: tokens,
                defines: defines,
                declarations: declarations,
                parameterArrays: parameterArrays,
                parameterRange: parameterRange,
                provenRuntimeLoopBounds: provenRuntimeLoopBounds,
                functionIndicesByName: functionIndicesByName,
                mutableArgumentNames: mutableArgumentNames,
                multiplier: weightedIterations,
                stage: stage
            )
            if !nested.diagnostics.isEmpty { return nested }
            guard merge(nested.work, into: &result) else {
                return budgetFailure(token: tokens[cursor], stage: stage)
            }
            cursor = body.upperBound
        }
        return FunctionWorkOutput(work: result, diagnostics: [])
    }

    private static func expandedWork(
        for main: Int, directWork: [Int: FunctionWork], calleeFirst: [Int]
    ) -> Int {
        let overBudget = maximumStaticLoopWork + 1
        var totals = [Int](repeating: overBudget, count: calleeFirst.count)
        for index in calleeFirst {
            guard let direct = directWork[index] else { continue }
            var total = max(1, direct.loopWork)
            // A zero-iteration call contributes zero even when its callee
            // independently exceeded the budget.
            for (callee, count) in direct.calls where count > 0 {
                let (weighted, productOverflow) = count.multipliedReportingOverflow(by: totals[callee])
                let (sum, sumOverflow) = total.addingReportingOverflow(weighted)
                if productOverflow || sumOverflow || sum > maximumStaticLoopWork {
                    total = overBudget
                    break
                }
                total = sum
            }
            totals[index] = total
            if index == main { return total }
        }
        return overBudget
    }

    private static func add(_ value: Int, to target: inout Int) -> Bool {
        let (next, overflow) = target.addingReportingOverflow(value)
        guard !overflow, next <= maximumStaticLoopWork else { return false }
        target = next
        return true
    }

    private static func merge(_ source: FunctionWork, into target: inout FunctionWork) -> Bool {
        guard add(source.loopWork, to: &target.loopWork),
              SceneAuthoredShaderBoundedLoopAdmission.mergeBounds(
                  source.boundedUniformReferences,
                  into: &target.boundedUniformReferences
              ) else { return false }
        target.constantParameterArrays.formUnion(source.constantParameterArrays)
        target.exactRuntimeLoopUniformArrays.formUnion(
            source.exactRuntimeLoopUniformArrays
        )
        for (index, count) in source.calls {
            guard add(count, to: &target.calls[index, default: 0]) else { return false }
        }
        return true
    }

    private static func budgetFailure(
        token: SceneAuthoredShaderToken,
        stage: SceneShaderContract.StageKind
    ) -> FunctionWorkOutput {
        .init(work: .init(), diagnostics: [.init(
            code: .loopBudgetExceeded,
            message: "Shader expanded static work exceeds \(maximumStaticLoopWork).",
            stage: stage,
            line: token.line,
            column: token.column
        )])
    }

    private static func loopAdmission(
        header: Range<Int>,
        body: Range<Int>,
        functionBody: Range<Int>,
        loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        declarations: [SceneAuthoredShaderSyntaxUnit.Declaration],
        parameterArrays: [String: Int],
        parameterRange: Range<Int>,
        provenRuntimeLoopBounds: [String: SceneAuthoredShaderExactScalarFact],
        mutableArgumentNames: Set<String>
    ) -> SceneAuthoredShaderBoundedLoopAdmission.Result? {
        if let iterations = SceneAuthoredShaderStaticLoopAdmission.iterations(
            header: header,
            body: body,
            functionBody: functionBody,
            loopIndex: loopIndex,
            tokens: tokens,
            defines: defines,
            mutableArgumentNames: mutableArgumentNames
        ) {
            return .init(
                iterations: iterations,
                boundedUniformReferences: [:],
                constantParameterArrays: []
            )
        }
        if let iterations = SceneAuthoredShaderStaticLoopAdmission.earlyExitIterations(
            header: header,
            functionBody: functionBody,
            loopIndex: loopIndex,
            tokens: tokens,
            defines: defines,
            mutableArgumentNames: mutableArgumentNames
        ) {
            return .init(
                iterations: iterations,
                boundedUniformReferences: [:],
                constantParameterArrays: []
            )
        }
        if let bounded = SceneAuthoredShaderBoundedLoopAdmission.compile(
            header: header,
            body: body,
            tokens: tokens,
            declarations: declarations,
            parameterArrays: parameterArrays
        ) { return bounded }
        guard let runtime = SceneAuthoredShaderRuntimeLoopAdmission.compile(
            header: header,
            body: body,
            functionBody: functionBody,
            parameterRange: parameterRange,
            tokens: tokens,
            declarations: declarations,
            provenBounds: provenRuntimeLoopBounds
        ) else { return nil }
        return .init(
            iterations: runtime.iterations,
            boundedUniformReferences: [:],
            constantParameterArrays: [],
            exactRuntimeLoopUniformArrays: runtime.uniformArrays
        )
    }

    private static func mutableParameterFacts(
        for function: SceneAuthoredShaderSyntaxUnit.Function,
        tokens: [SceneAuthoredShaderToken]
    ) -> MutableParameterFacts {
        guard !function.parameterRange.isEmpty else {
            return .init(count: 0, ordinals: [])
        }
        let parameters = SceneAuthoredShaderTokenScanner.split(
            range: function.parameterRange,
            separator: ",",
            tokens: tokens
        )
        return .init(
            count: parameters.count,
            ordinals: Set(parameters.indices.filter { ordinal in
                parameters[ordinal].contains { ["inout", "out"].contains(tokens[$0].text) }
            })
        )
    }

    /// Returns only lvalue roots passed to authored `inout`/`out` parameters.
    /// Read-only helper arguments remain valid loop inputs.
    private static func mutableArgumentNames(
        in range: Range<Int>,
        tokens: [SceneAuthoredShaderToken],
        functionIndicesByName: [String: [Int]],
        mutableFactsByFunctionIndex: [Int: MutableParameterFacts],
        unknownCallsAreMutable: Bool = false
    ) -> Set<String> {
        var result: Set<String> = []
        for index in range {
            guard tokens[index].kind == .identifier, index + 1 < range.upperBound,
                  tokens[index + 1].text == "(",
                  let close = matchingDelimiter(at: index + 1, tokens: tokens),
                  close < range.upperBound else { continue }
            let arguments = index + 2 == close ? [] : SceneAuthoredShaderTokenScanner.split(
                range: (index + 2)..<close,
                separator: ",",
                tokens: tokens
            )
            guard let functionIndices = functionIndicesByName[tokens[index].text] else {
                if unknownCallsAreMutable {
                    result.formUnion(arguments.compactMap { lvalueRoot(in: $0, tokens: tokens) })
                }
                continue
            }
            for functionIndex in functionIndices {
                guard let facts = mutableFactsByFunctionIndex[functionIndex],
                      facts.count == arguments.count else { continue }
                for ordinal in facts.ordinals {
                    if let name = lvalueRoot(
                        in: arguments[ordinal],
                        tokens: tokens
                    ) {
                        result.insert(name)
                    }
                }
            }
        }
        return result
    }

    private static func lvalueRoot(
        in initialRange: Range<Int>,
        tokens: [SceneAuthoredShaderToken]
    ) -> String? {
        var range = initialRange
        while range.count >= 2,
              tokens[range.lowerBound].text == "(",
              matchingDelimiter(at: range.lowerBound, tokens: tokens)
                == range.upperBound - 1 {
            range = (range.lowerBound + 1)..<(range.upperBound - 1)
        }
        guard let first = range.first,
              tokens[first].kind == .identifier else { return nil }
        if range.count == 1 { return tokens[first].text }
        guard first + 1 < range.upperBound,
              [".", "["].contains(tokens[first + 1].text) else { return nil }
        return tokens[first].text
    }

    private static func statementRange(
        after index: Int,
        tokens: [SceneAuthoredShaderToken]
    ) -> Range<Int>? {
        let start = index + 1
        guard start < tokens.count else { return nil }
        if tokens[start].text == "{", let close = matchingDelimiter(at: start, tokens: tokens) {
            return (start + 1)..<close
        }
        if tokens[start].text == "for",
           start + 1 < tokens.count,
           tokens[start + 1].text == "(",
           let close = matchingDelimiter(at: start + 1, tokens: tokens),
           let nested = statementRange(after: close, tokens: tokens) {
            return start..<nested.upperBound
        }
        guard let end = tokens[start...].firstIndex(where: { $0.text == ";" }) else { return nil }
        return start..<(end + 1)
    }

    private static func matchingDelimiter(
        at index: Int,
        tokens: [SceneAuthoredShaderToken]
    ) -> Int? {
        let pairs: [String: String] = ["(": ")", "[": "]", "{": "}"]
        guard let closing = pairs[tokens[index].text] else { return nil }
        var depth = 0
        for cursor in index..<tokens.count {
            if tokens[cursor].text == tokens[index].text { depth += 1 }
            if tokens[cursor].text == closing {
                depth -= 1
                if depth == 0 { return cursor }
            }
        }
        return nil
    }

    private static func diagnostic(
        _ message: String,
        token: SceneAuthoredShaderToken,
        stage: SceneShaderContract.StageKind
    ) -> SceneAuthoredShaderFrontendDiagnostic {
        .init(
            code: .dynamicLoop,
            message: message,
            stage: stage,
            line: token.line,
            column: token.column
        )
    }
}

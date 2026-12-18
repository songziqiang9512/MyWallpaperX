import Foundation

nonisolated enum SceneAuthoredShaderStaticLoopAdmission {
    /// Top-level occurrence counts and declaration positions belong to the
    /// shader, not to each function's loop proof.
    nonisolated struct GlobalIntegerConstants {
        private let unique: [String: (end: Int, value: String)]

        init(tokens: [SceneAuthoredShaderToken], defines: [String: String]) {
            var depth = 0
            var occurrences: [String: Int] = [:]
            var candidates: [String: (end: Int, value: String)] = [:]
            for index in tokens.indices {
                let text = tokens[index].text
                if text == "{" { depth += 1 }
                if depth == 0 {
                    occurrences[text, default: 0] += 1
                    if index + 5 < tokens.count,
                       text == "const", tokens[index + 1].text == "int",
                       tokens[index + 3].text == "=", tokens[index + 5].text == ";",
                       let value = integer(tokens[index + 4].text, defines: defines) {
                        candidates[tokens[index + 2].text] = (index + 5, String(value))
                    }
                }
                if text == "}" { depth -= 1 }
            }
            unique = candidates.filter { occurrences[$0.key] == 1 }
        }

        func values(
            tokens: [SceneAuthoredShaderToken], before functionStart: Int, functionBody: Range<Int>,
            mutableArgumentNames: Set<String>
        ) -> [String: String] {
            var accepted: [String: String] = [:]
            for (name, fact) in unique where fact.end < functionStart && !mutableArgumentNames.contains(name) {
                accepted[name] = fact.value
            }
            guard !accepted.isEmpty else { return [:] }
            for index in functionBody {
                let name = tokens[index].text
                guard accepted[name] != nil else { continue }
                let previous = index > functionBody.lowerBound ? tokens[index - 1].text : ""
                let next = index + 1 < functionBody.upperBound ? tokens[index + 1].text : ""
                if SceneAuthoredShaderValueType(authoredName: previous) != nil
                    || previous == "," || ["=", "+=", "-=", "*=", "/=", "%=", "++", "--"].contains(next)
                    || ["++", "--"].contains(previous) {
                    accepted[name] = nil
                    if accepted.isEmpty { break }
                }
            }
            return accepted
        }
    }

    static func iterations(
        header: Range<Int>,
        body: Range<Int>,
        functionBody: Range<Int>,
        loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        mutableArgumentNames: Set<String>
    ) -> Int? {
        let parts = SceneAuthoredShaderTokenScanner.split(range: header, separator: ";", tokens: tokens)
        guard parts.count == 3 else { return nil }

        var initialization = Array(tokens[parts[0]].map(\.text))
        if initialization.first == "int" { initialization.removeFirst() }
        guard (3 ... 4).contains(initialization.count),
              initialization[1] == "=",
              let start = SceneAuthoredShaderLoopIntegerLiteral.value(
                  Array(initialization.dropFirst(2)), defines: defines
              ) else {
            return nil
        }
        let variable = initialization[0]
        guard !isWritten(variable, in: body, tokens: tokens),
              !mutableArgumentNames.contains(variable) else {
            return nil
        }
        let condition = Array(tokens[parts[1]].map(\.text))
        guard condition.count == 3,
              condition[0] == variable,
              ["<", "<="].contains(condition[1]),
              let end = bound(
                  [condition[2]],
                  functionBody: functionBody,
                  before: loopIndex,
                  tokens: tokens,
                  defines: defines,
                  mutableArgumentNames: mutableArgumentNames
              ) else {
            return nil
        }
        guard let step = incrementStep(
            Array(tokens[parts[2]].map(\.text)),
            variable: variable, defines: defines
        ) else { return nil }
        return SceneAuthoredShaderLoopIterationCount.value(
            start: start, end: end, inclusive: condition[1] == "<=", step: step
        )
    }

    static func earlyExitIterations(
        header: Range<Int>,
        functionBody: Range<Int>,
        loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        mutableArgumentNames: Set<String>
    ) -> Int? {
        let parts = SceneAuthoredShaderTokenScanner.split(range: header, separator: ";", tokens: tokens)
        guard parts.count == 3 else { return nil }
        var initialization = Array(tokens[parts[0]].map(\.text))
        guard initialization.first == "float" else { return nil }
        initialization.removeFirst()
        guard initialization.count == 3,
              initialization[1] == "=",
              let start = integerValue(initialization[2], defines: defines) else {
            return nil
        }
        let variable = initialization[0]
        guard let condition = boundedEarlyExitCondition(
            parts[1],
            variable: variable,
            functionBody: functionBody,
            before: loopIndex,
            tokens: tokens,
            defines: defines,
            mutableArgumentNames: mutableArgumentNames
        ), !mutableArgumentNames.contains(variable), !isWritten(
            variable,
            in: functionBody,
            excluding: [parts[0], parts[2]],
            tokens: tokens
        ), let step = incrementStep(
            Array(tokens[parts[2]].map(\.text)),
            variable: variable, defines: defines
        ) else { return nil }
        return SceneAuthoredShaderLoopIterationCount.value(
            start: start, end: condition.end, inclusive: condition.inclusive, step: step
        )
    }

    nonisolated private struct BoundedCondition {
        let end: Int
        let inclusive: Bool
    }

    /// A conjunction may stop a counted loop early, but it cannot make the
    /// loop exceed the proven induction-variable bound. Keep this admission
    /// deliberately narrow: exactly one conjunct owns the bound and every
    /// other conjunct must be independent of the induction variable.
    private static func boundedEarlyExitCondition(
        _ range: Range<Int>,
        variable: String,
        functionBody: Range<Int>,
        before loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        mutableArgumentNames: Set<String>
    ) -> BoundedCondition? {
        let conjuncts = SceneAuthoredShaderTokenScanner.split(range: range, separator: "&&", tokens: tokens)
        guard conjuncts.count >= 2 else { return nil }
        var result: BoundedCondition?
        for conjunct in conjuncts {
            let condition = Array(tokens[conjunct].map(\.text))
            if condition.count == 3,
               condition[0] == variable,
               ["<", "<="].contains(condition[1]),
               let end = earlyExitBound(
                   condition[2],
                   functionBody: functionBody,
                   before: loopIndex,
                   tokens: tokens,
                   defines: defines,
                   mutableArgumentNames: mutableArgumentNames
               ) {
                guard result == nil else { return nil }
                result = .init(end: end, inclusive: condition[1] == "<=")
            } else if conjunct.contains(where: { tokens[$0].text == variable }) {
                return nil
            }
        }
        return result
    }

    private static func earlyExitBound(
        _ token: String,
        functionBody: Range<Int>,
        before loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        mutableArgumentNames: Set<String>
    ) -> Int? {
        if let value = integerValue(token, defines: defines) { return value }
        return rootInvariantFloat(
            named: token,
            functionBody: functionBody,
            before: loopIndex,
            tokens: tokens,
            defines: defines,
            mutableArgumentNames: mutableArgumentNames
        )
    }

    private static func bound(
        _ expression: [String],
        functionBody: Range<Int>,
        before loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        mutableArgumentNames: Set<String>
    ) -> Int? {
        if let value = SceneAuthoredShaderLoopIntegerLiteral.value(
            expression, defines: defines
        ) { return value }
        guard expression.count == 1 else { return nil }
        return rootConstant(
            named: expression[0],
            functionBody: functionBody,
            before: loopIndex,
            tokens: tokens,
            defines: defines,
            mutableArgumentNames: mutableArgumentNames
        )
    }

    private static func rootConstant(
        named name: String,
        functionBody: Range<Int>,
        before loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        mutableArgumentNames: Set<String>
    ) -> Int? {
        var braceDepth = 0
        var declarations: [(start: Int, end: Int, value: Int)] = []
        var cursor = functionBody.lowerBound
        while cursor < functionBody.upperBound {
            let text = tokens[cursor].text
            if text == "{" {
                braceDepth += 1
                cursor += 1
                continue
            }
            if text == "}" {
                braceDepth -= 1
                cursor += 1
                continue
            }
            if text == "int",
               cursor + 1 < functionBody.upperBound,
               tokens[cursor + 1].text == name {
                return nil
            }
            if text == "const",
               cursor + 4 < functionBody.upperBound,
               tokens[cursor + 1].text == "int",
               tokens[cursor + 2].text == name {
                guard braceDepth == 1,
                      tokens[cursor + 3].text == "=",
                      let semicolon = tokens[(cursor + 4)..<functionBody.upperBound]
                        .firstIndex(where: { $0.text == ";" }),
                      semicolon == cursor + 5,
                      let value = integer(tokens[cursor + 4].text, defines: defines) else {
                    return nil
                }
                declarations.append((cursor, semicolon + 1, value))
                cursor = semicolon + 1
                continue
            }
            cursor += 1
        }
        guard declarations.count == 1,
              let declaration = declarations.first,
              declaration.start < loopIndex,
              !mutableArgumentNames.contains(name),
              !isWritten(
                  name,
                  in: declaration.end..<functionBody.upperBound,
                  tokens: tokens
              ) else {
            return nil
        }
        return declaration.value
    }

    private static func rootInvariantFloat(
        named name: String,
        functionBody: Range<Int>,
        before loopIndex: Int,
        tokens: [SceneAuthoredShaderToken],
        defines: [String: String],
        mutableArgumentNames: Set<String>
    ) -> Int? {
        var braceDepth = 0
        var declarations: [(start: Int, end: Int, value: Int)] = []
        var cursor = functionBody.lowerBound
        while cursor < functionBody.upperBound {
            let text = tokens[cursor].text
            if text == "{" {
                braceDepth += 1
                cursor += 1
                continue
            }
            if text == "}" {
                braceDepth -= 1
                cursor += 1
                continue
            }
            let typeIndex: Int
            let nameIndex: Int
            let equalsIndex: Int
            let valueIndex: Int
            if text == "float" {
                typeIndex = cursor
                nameIndex = cursor + 1
                equalsIndex = cursor + 2
                valueIndex = cursor + 3
            } else if text == "const",
                      cursor + 1 < functionBody.upperBound,
                      tokens[cursor + 1].text == "float" {
                typeIndex = cursor + 1
                nameIndex = cursor + 2
                equalsIndex = cursor + 3
                valueIndex = cursor + 4
            } else {
                cursor += 1
                continue
            }
            guard typeIndex < functionBody.upperBound,
                  nameIndex < functionBody.upperBound else { return nil }
            guard tokens[nameIndex].text == name else {
                cursor += 1
                continue
            }
            guard braceDepth == 1,
                  valueIndex < functionBody.upperBound,
                  tokens[equalsIndex].text == "=",
                  let semicolon = tokens[valueIndex..<functionBody.upperBound]
                    .firstIndex(where: { $0.text == ";" }),
                  semicolon == valueIndex + 1,
                  let value = integerValue(tokens[valueIndex].text, defines: defines) else {
                return nil
            }
            declarations.append((cursor, semicolon + 1, value))
            cursor = semicolon + 1
        }
        guard declarations.count == 1,
              let declaration = declarations.first,
              declaration.start < loopIndex,
              !mutableArgumentNames.contains(name),
              !isWritten(
                  name,
                  in: declaration.end..<functionBody.upperBound,
                  tokens: tokens
              ) else {
            return nil
        }
        return declaration.value
    }

    private static func isWritten(
        _ name: String,
        in range: Range<Int>,
        tokens: [SceneAuthoredShaderToken]
    ) -> Bool {
        let assignments: Set<String> = ["=", "+=", "-=", "*=", "/=", "%="]
        for index in range where tokens[index].text == name {
            if index + 1 < range.upperBound,
               assignments.contains(tokens[index + 1].text) {
                // A compound loop body is a nested lexical scope. Its local
                // value may reuse the induction-variable spelling without
                // mutating the loop counter (for example `vec2 m = ...`
                // inside `for (int m = ...)`). Keep later writes conservative;
                // only the declaration initializer itself is excluded here.
                if tokens[index + 1].text == "=",
                   isLocalDeclarationName(at: index, in: range, tokens: tokens) {
                    continue
                }
                return true
            }
            if index + 1 < range.upperBound,
               ["++", "--"].contains(tokens[index + 1].text) {
                return true
            }
            if index > range.lowerBound,
               ["++", "--"].contains(tokens[index - 1].text) {
                return true
            }
        }
        return false
    }

    private static func isLocalDeclarationName(
        at index: Int,
        in range: Range<Int>,
        tokens: [SceneAuthoredShaderToken]
    ) -> Bool {
        guard index > range.lowerBound else { return false }
        return SceneAuthoredShaderValueType(
            authoredName: tokens[index - 1].text
        ) != nil
    }

    private static func isWritten(
        _ name: String,
        in range: Range<Int>,
        excluding allowedWrites: [Range<Int>],
        tokens: [SceneAuthoredShaderToken]
    ) -> Bool {
        let assignments: Set<String> = ["=", "+=", "-=", "*=", "/=", "%="]
        for index in range where tokens[index].text == name {
            if allowedWrites.contains(where: { $0.contains(index) }) { continue }
            if index + 1 < range.upperBound,
               assignments.contains(tokens[index + 1].text) {
                return true
            }
            if index + 1 < range.upperBound,
               ["++", "--"].contains(tokens[index + 1].text) {
                return true
            }
            if index > range.lowerBound,
               ["++", "--"].contains(tokens[index - 1].text) {
                return true
            }
        }
        return false
    }

    private static func incrementStep(
        _ increment: [String],
        variable: String,
        defines: [String: String]
    ) -> Int? {
        if increment == [variable, "++"] || increment == ["++", variable] {
            return 1
        }
        guard increment.count == 3,
              increment[0] == variable,
              increment[1] == "+=",
              let value = integerValue(increment[2], defines: defines),
              Int32(exactly: value) != nil,
              value > 0 else {
            return nil
        }
        return value
    }

    private static func integerValue(_ token: String, defines: [String: String]) -> Int? {
        let value = defines[token] ?? token
        if let integer = Int(value) { return integer }
        guard let floating = Double(value),
              floating.isFinite,
              floating.rounded(.towardZero) == floating else {
            return nil
        }
        return Int(exactly: floating)
    }

    private static func integer(_ token: String, defines: [String: String]) -> Int? {
        SceneAuthoredShaderLoopIntegerLiteral.value([token], defines: defines)
    }

}

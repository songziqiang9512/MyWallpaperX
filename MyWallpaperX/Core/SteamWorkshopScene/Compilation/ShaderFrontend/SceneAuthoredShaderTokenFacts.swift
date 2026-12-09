import Foundation

/// Token-level helpers shared by the opaque-accumulation analyzers.
nonisolated enum SceneAuthoredShaderTokenFacts {
    static func weightedAccumulation(
        _ range: Range<Int>,
        accumulator: String,
        sample: String,
        tokens: [SceneAuthoredShaderToken]
    ) -> Bool {
        let values = Array(tokens[range]).map(\.text)
        return values.count == 9
            && values[0] == accumulator
            && values[1] == "+="
            && values[2] == sample
            && values[3] == "."
            && ["rgb", "xyz"].contains(values[4])
            && values[5] == "*"
            && values[6] == sample
            && values[7] == "."
            && ["a", "w"].contains(values[8])
    }

    static func weightAccumulation(
        _ range: Range<Int>,
        weight: String,
        sample: String,
        tokens: [SceneAuthoredShaderToken]
    ) -> Bool {
        let values = Array(tokens[range]).map(\.text)
        return values.count == 5
            && values[0] == weight
            && values[1] == "+="
            && values[2] == sample
            && values[3] == "."
            && ["a", "w"].contains(values[4])
    }

    static func statementRanges(
        in range: Range<Int>,
        tokens: [SceneAuthoredShaderToken]
    ) -> [Range<Int>]? {
        guard !range.isEmpty else { return [] }
        var result: [Range<Int>] = []
        var start = range.lowerBound
        var depth = 0
        for index in range {
            let text = tokens[index].text
            if ["(", "["].contains(text) { depth += 1 }
            if [")", "]"].contains(text) { depth -= 1 }
            guard depth >= 0 else { return nil }
            if text == ";", depth == 0 {
                guard start < index else { return nil }
                result.append(start..<index)
                start = index + 1
            }
        }
        guard depth == 0, start == range.upperBound else { return nil }
        return result
    }

    static func isTextureCall(_ name: String) -> Bool {
        ["texSample2D", "texture2D"].contains(name)
    }

    static func firstSemicolon(
        from start: Int,
        before end: Int,
        tokens: [SceneAuthoredShaderToken]
    ) -> Int? {
        guard start < end else { return nil }
        return (start..<end).first { tokens[$0].text == ";" }
    }

    static func wordCount(
        _ name: String,
        in range: Range<Int>,
        tokens: [SceneAuthoredShaderToken]
    ) -> Int {
        range.filter { tokens[$0].text == name }.count
    }

    static func integer(_ token: SceneAuthoredShaderToken) -> Int? {
        guard let value = number(token),
              value.rounded(.towardZero) == value else { return nil }
        return Int(exactly: value)
    }

    static func number(_ token: SceneAuthoredShaderToken) -> Double? {
        var text = token.text
        if text.last.map({ "fF".contains($0) }) == true { text.removeLast() }
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }

    static func matchingDelimiter(
        at index: Int,
        tokens: [SceneAuthoredShaderToken]
    ) -> Int? {
        let pairs: [String: String] = ["(": ")", "[": "]", "{": "}"]
        guard tokens.indices.contains(index),
              let closing = pairs[tokens[index].text] else { return nil }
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

    static func topLevelStatements(
        in body: Range<Int>,
        tokens: [SceneAuthoredShaderToken]
    ) -> [Range<Int>]? {
        guard body.count >= 2,
              tokens[body.lowerBound].text == "{",
              tokens[body.upperBound - 1].text == "}" else { return nil }
        var result: [Range<Int>] = []
        var start = body.lowerBound + 1
        var depth = 0
        for index in start..<(body.upperBound - 1) {
            switch tokens[index].text {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            case "{", "}": return nil
            case ";" where depth == 0:
                guard start < index else { return nil }
                result.append(start..<index)
                start = index + 1
            default: break
            }
            guard depth >= 0 else { return nil }
        }
        return depth == 0 && start == body.upperBound - 1 ? result : nil
    }

    static func directVectorSample(
        _ statement: [SceneAuthoredShaderToken],
        fragment: SceneAuthoredShaderSyntaxUnit
    ) -> (name: String, slot: Int)? {
        guard statement.count >= 6,
              ["vec4", "float4"].contains(statement[0].text),
              statement[1].kind == .identifier,
              statement[2].text == "=",
              let slot = SceneAuthoredShaderColorTransferAnalyzer
                .directTextureSampleSlot(statement[3...]),
              fragment.declarations.filter({
                  $0.storage == .uniform && $0.arraySize == nil
                      && $0.typeName == "sampler2D"
                      && $0.name == "g_Texture\(slot)"
              }).count == 1 else { return nil }
        return (statement[1].text, slot)
    }
}

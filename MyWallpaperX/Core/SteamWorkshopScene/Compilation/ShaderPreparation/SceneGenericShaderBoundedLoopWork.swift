import Foundation

nonisolated enum SceneGenericShaderBoundedLoopWork {
    nonisolated enum Failure: Error {
        case unbounded
        case budget
    }

    nonisolated struct Consumption {
        let found: Bool
        let work: Int?
    }

    nonisolated private struct FunctionBody {
        let name: String
        let range: NSRange
        let parameters: String
    }

    static func evaluate(sources: [String]) -> Result<Int, Failure> {
        let floatLiteral = #"(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?[fF]?"#
        let zeroBasedPattern = #"\bfor\s*\(\s*(int|uint)\s+([A-Za-z_]\w*)\s*=\s*0([uU]?)\s*;\s*"#
            + #"([A-Za-z_]\w*)\s*<\s*((?:CASTU|uint)\s*\(\s*[0-9]+[uU]?\s*\)|\d+[uU]?|[A-Za-z_]\w*)\s*;\s*"#
            + #"(?:(?:\+\+\s*([A-Za-z_]\w*))|(?:([A-Za-z_]\w*)\s*\+\+))\s*\)"#
        let signedInclusivePattern = #"\bfor\s*\(\s*int\s+([A-Za-z_]\w*)\s*=\s*(-?(?:\d+|[A-Za-z_]\w*))\s*;\s*([A-Za-z_]\w*)\s*<=\s*(-?(?:\d+|[A-Za-z_]\w*))\s*;\s*(?:(?:\+\+\s*([A-Za-z_]\w*))|(?:([A-Za-z_]\w*)\s*\+\+))\s*\)"#
        var total = 0
        for source in sources {
            var body = source.replacingOccurrences(
                of: #"(?s)/\*.*?\*/|//[^\n]*"#,
                with: " ",
                options: .regularExpression
            )
            guard !containsNestedLoop(in: body) else {
                return .failure(.unbounded)
            }
            guard loopCallGraphIsSingleShot(in: body) else {
                return .failure(.unbounded)
            }
            guard let defines = numericDefines(in: body) else {
                return .failure(.unbounded)
            }
            let floatEarlyExitLoops = consumeStaticFloatEarlyExitLoops(
                in: &body,
                floatLiteral: floatLiteral
            )
            if floatEarlyExitLoops.found {
                guard let work = floatEarlyExitLoops.work else {
                    return .failure(.unbounded)
                }
                total += work
            }
            let predeclaredLoops = consumePredeclaredZeroBasedLoops(in: &body)
            if predeclaredLoops.found {
                guard let work = predeclaredLoops.work else {
                    return .failure(.unbounded)
                }
                total += work
            }
            for match in SceneShaderSourceTextFacts.matches(zeroBasedPattern, in: body).reversed() {
                guard let type = SceneShaderSourceTextFacts.capture(match, 1, in: body),
                      let declared = SceneShaderSourceTextFacts.capture(match, 2, in: body),
                      let compared = SceneShaderSourceTextFacts.capture(match, 4, in: body),
                      let limitText = SceneShaderSourceTextFacts.capture(match, 5, in: body) else {
                    return .failure(.unbounded)
                }
                let limit: Int? = if type == "uint" {
                    unsignedLiteralLimit(limitText, source: body)
                } else if SceneShaderSourceTextFacts.capture(match, 3, in: body) == "" {
                    Int(limitText) ?? rootInvariantInteger(
                        named: limitText, source: body, before: match.range.location
                    )
                } else {
                    nil
                }
                guard let limit, limit <= 64, limit >= (type == "uint" ? 0 : 1),
                      [SceneShaderSourceTextFacts.capture(match, 6, in: body), SceneShaderSourceTextFacts.capture(match, 7, in: body)]
                        .compactMap({ $0 }).contains(declared),
                      declared == compared,
                      let loopBody = loopBodyRange(
                          in: body,
                          after: NSMaxRange(match.range)
                      ),
                      !isWritten(declared, in: loopBody, source: body),
                      !isPassedToAuthoredFunction(
                          declared,
                          in: loopBody,
                          source: body
                      ),
                      let range = Range(match.range, in: body) else {
                    return .failure(.unbounded)
                }
                total += limit
                body.removeSubrange(range)
            }
            for match in SceneShaderSourceTextFacts.matches(signedInclusivePattern, in: body).reversed() {
                guard let declared = SceneShaderSourceTextFacts.capture(match, 1, in: body),
                      let startText = SceneShaderSourceTextFacts.capture(match, 2, in: body),
                      let compared = SceneShaderSourceTextFacts.capture(match, 3, in: body),
                      let endText = SceneShaderSourceTextFacts.capture(match, 4, in: body),
                      let start = signedBound(startText, defines: defines),
                      let end = signedBound(endText, defines: defines),
                      declared == compared,
                      [SceneShaderSourceTextFacts.capture(match, 5, in: body), SceneShaderSourceTextFacts.capture(match, 6, in: body)]
                        .compactMap({ $0 }).contains(declared),
                      (-64 ... 64).contains(start),
                      (-64 ... 64).contains(end),
                      (1 ... 64).contains(end - start + 1),
                      let loopBody = loopBodyRange(
                          in: body,
                          after: NSMaxRange(match.range)
                      ),
                      !isWritten(declared, in: loopBody, source: body),
                      !isPassedToAuthoredFunction(
                          declared,
                          in: loopBody,
                          source: body
                      ),
                      let range = Range(match.range, in: body) else {
                    return .failure(.unbounded)
                }
                total += end - start + 1
                body.removeSubrange(range)
            }
            let audioLoops = consumeAudioLoops(in: &body)
            if audioLoops.found {
                guard let work = audioLoops.work else {
                    return .failure(.unbounded)
                }
                total += work
            }
            if regexMatches(#"\b(for|while|do)\b"#, body) {
                return .failure(.unbounded)
            }
        }
        return total <= 256 ? .success(total) : .failure(.budget)
    }

    private static func unsignedLiteralLimit(_ bound: String, source: String) -> Int? {
        let parts = bound.split { $0 == "(" || $0 == ")" || $0.isWhitespace }
        guard let last = parts.last else { return nil }
        let digits = last.hasSuffix("u") || last.hasSuffix("U") ? last.dropLast() : last
        guard digits == "0" || !digits.hasPrefix("0") else { return nil }
        if parts.count == 2 {
            let names = parts.first == "CASTU" ? "(?:CASTU|uint)" : "uint"
            let declarations = SceneShaderSourceTextFacts.matches(
                #"(?m)^[ \t]*#[ \t]*(?:define|undef)[ \t]+"# + names + #"\b[^\r\n]*"#,
                in: source
            )
            let expected = parts.first == "CASTU"
                ? [SceneGenericShaderSourceNormalizer.unsignedCastDeclaration] : []
            guard declarations.compactMap({
                SceneShaderSourceTextFacts.capture($0, 0, in: source)
            }) == expected else { return nil }
        }
        return Int(digits)
    }

    /// GLSL also permits a loop counter declared immediately before `for`.
    /// Accept that spelling only when the counter is root-local, isolated to
    /// this loop, and still has an exact positive static step and bound.
    private static func consumePredeclaredZeroBasedLoops(
        in source: inout String
    ) -> Consumption {
        let identifier = #"([A-Za-z_]\w*)"#
        let pattern = #"\bint\s+"# + identifier
            + #"\s*;\s*for\s*\(\s*"# + identifier
            + #"\s*=\s*0\s*;\s*"# + identifier
            + #"\s*<\s*(\d+|[A-Za-z_]\w*)\s*;\s*(?:(?:\+\+\s*"#
            + identifier + #")|(?:"# + identifier
            + #"\s*\+\+)|(?:"# + identifier + #"\s*\+=\s*(\d+)))\s*\)"#
        let loops = SceneShaderSourceTextFacts.matches(pattern, in: source)
        guard !loops.isEmpty else { return .init(found: false, work: 0) }
        var work = 0
        for loop in loops.reversed() {
            let step = SceneShaderSourceTextFacts.capture(loop, 8, in: source).flatMap(Int.init) ?? 1
            guard let declared = SceneShaderSourceTextFacts.capture(loop, 1, in: source),
                  let initialized = SceneShaderSourceTextFacts.capture(loop, 2, in: source),
                  let compared = SceneShaderSourceTextFacts.capture(loop, 3, in: source),
                  let limitText = SceneShaderSourceTextFacts.capture(loop, 4, in: source),
                  let limit = Int(limitText) ?? rootInvariantInteger(
                      named: limitText,
                      source: source,
                      before: loop.range.location
                  ),
                  (1 ... 64).contains(limit),
                  let stepped = [
                      SceneShaderSourceTextFacts.capture(loop, 5, in: source),
                      SceneShaderSourceTextFacts.capture(loop, 6, in: source),
                      SceneShaderSourceTextFacts.capture(loop, 7, in: source),
                  ].compactMap({ $0 }).first,
                  (1 ... 64).contains(step),
                  declared == initialized,
                  declared == compared,
                  declared == stepped,
                  let bodyRange = loopBodyRange(
                      in: source,
                      after: NSMaxRange(loop.range)
                  ),
                  predeclaredCounterIsIsolated(
                      declared,
                      headerRange: loop.range,
                      bodyRange: bodyRange,
                      source: source
                  ),
                  !isWritten(declared, in: bodyRange, source: source),
                  !isPassedToAuthoredFunction(
                      declared,
                      in: bodyRange,
                      source: source
                  ),
                  let headerRange = Range(loop.range, in: source) else {
                return .init(found: true, work: nil)
            }
            work += limit / step + (limit % step == 0 ? 0 : 1)
            source.removeSubrange(headerRange)
        }
        return .init(found: true, work: work)
    }

    private static func predeclaredCounterIsIsolated(
        _ name: String,
        headerRange: NSRange,
        bodyRange: NSRange,
        source: String
    ) -> Bool {
        guard let functionRange = enclosingFunctionBodyRange(
            in: source,
            containing: headerRange.location
        ) else { return false }
        let functionSource = (source as NSString).substring(with: functionRange)
        guard braceDepth(
            in: functionSource,
            before: headerRange.location - functionRange.location
        ) == 0 else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let prefix = NSRange(
            location: functionRange.location,
            length: headerRange.location - functionRange.location
        )
        let suffixStart = NSMaxRange(bodyRange)
        let suffix = NSRange(
            location: suffixStart,
            length: NSMaxRange(functionRange) - suffixStart
        )
        let value = source as NSString
        return !regexMatches(
            #"\b"# + escaped + #"\b"#,
            value.substring(with: prefix)
        ) && !regexMatches(
            #"\b"# + escaped + #"\b"#,
            value.substring(with: suffix)
        )
    }

    /// A dynamic conjunct may only shorten a loop whose float induction
    /// variable has an immutable, finite local upper bound.
    private static func consumeStaticFloatEarlyExitLoops(
        in source: inout String,
        floatLiteral: String
    ) -> Consumption {
        let pattern = #"\bfor\s*\(\s*float\s+([A-Za-z_]\w*)\s*=\s*("#
            + floatLiteral
            + #")\s*;\s*([^;]+)\s*;\s*(?:(?:\+\+\s*([A-Za-z_]\w*))|(?:([A-Za-z_]\w*)\s*\+\+))\s*\)"#
        let loops = SceneShaderSourceTextFacts.matches(pattern, in: source)
        guard !loops.isEmpty else { return .init(found: false, work: 0) }
        var work = 0
        for loop in loops.reversed() {
            guard let index = SceneShaderSourceTextFacts.capture(loop, 1, in: source),
                  let initial = SceneShaderSourceTextFacts.capture(loop, 2, in: source),
                  finiteIntegral(initial) == 0,
                  let condition = SceneShaderSourceTextFacts.capture(loop, 3, in: source),
                  [SceneShaderSourceTextFacts.capture(loop, 4, in: source), SceneShaderSourceTextFacts.capture(loop, 5, in: source)]
                    .compactMap({ $0 }).contains(index),
                  let limit = staticEarlyExitBound(
                      condition: condition,
                      index: index,
                      source: source,
                      before: loop.range.location,
                      floatLiteral: floatLiteral
                  ),
                  (1 ... 64).contains(limit),
                  let bodyRange = loopBodyRange(
                      in: source,
                      after: NSMaxRange(loop.range)
                  ),
                  !isWritten(index, in: bodyRange, source: source),
                  !isPassedToAuthoredFunction(
                      index,
                      in: bodyRange,
                      source: source
                  ),
                  let headerRange = Range(loop.range, in: source) else {
                return .init(found: true, work: nil)
            }
            work += limit
            source.removeSubrange(headerRange)
        }
        return .init(found: true, work: work)
    }

    private static func staticEarlyExitBound(
        condition: String,
        index: String,
        source: String,
        before loopLocation: Int,
        floatLiteral: String
    ) -> Int? {
        let conjuncts = condition.components(separatedBy: "&&")
        guard conjuncts.count >= 2 else { return nil }
        let escapedIndex = NSRegularExpression.escapedPattern(for: index)
        let boundPattern = #"^\s*"# + escapedIndex
            + #"\s*<\s*([A-Za-z_]\w*|"# + floatLiteral + #")\s*$"#
        var bound: Int?
        for conjunct in conjuncts {
            let found = SceneShaderSourceTextFacts.matches(boundPattern, in: conjunct)
            if let match = found.first,
               let raw = SceneShaderSourceTextFacts.capture(match, 1, in: conjunct) {
                guard found.count == 1, bound == nil,
                      let value = finiteIntegral(raw)
                        ?? rootInvariantFloat(
                            named: raw,
                            source: source,
                            before: loopLocation,
                            floatLiteral: floatLiteral
                        ) else { return nil }
                bound = value
            } else if regexMatches(#"\b"# + escapedIndex + #"\b"#, conjunct) {
                return nil
            }
        }
        return bound
    }

    private static func rootInvariantFloat(
        named name: String,
        source: String,
        before loopLocation: Int,
        floatLiteral: String
    ) -> Int? {
        guard let functionRange = enclosingFunctionBodyRange(
            in: source,
            containing: loopLocation
        ) else { return nil }
        let functionSource = (source as NSString).substring(with: functionRange)
        let localLoopLocation = loopLocation - functionRange.location
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let allDeclarations = SceneShaderSourceTextFacts.matches(
            #"\b(?:const\s+)?float\s+"# + escaped + #"\b"#,
            in: functionSource
        )
        let declarations = SceneShaderSourceTextFacts.matches(
            #"\b(?:const\s+)?float\s+"# + escaped
                + #"\s*=\s*("# + floatLiteral + #")\s*;"#,
            in: functionSource
        )
        guard allDeclarations.count == 1,
              declarations.count == 1,
              let declaration = declarations.first,
              declaration.range.location < localLoopLocation,
              braceDepth(
                  in: functionSource,
                  before: declaration.range.location
              ) == 0,
              let raw = SceneShaderSourceTextFacts.capture(declaration, 1, in: functionSource),
              let value = finiteIntegral(raw) else { return nil }
        let suffix = NSRange(
            location: functionRange.location + NSMaxRange(declaration.range),
            length: (functionSource as NSString).length - NSMaxRange(declaration.range)
        )
        return isWritten(name, in: suffix, source: source)
            || isPassedToAuthoredFunction(name, in: suffix, source: source)
            ? nil : value
    }

    /// The product artifact budget accepts one root integer declaration before
    /// the loop whose value cannot be reassigned or passed to authored code.
    private static func rootInvariantInteger(
        named name: String,
        source: String,
        before loopLocation: Int
    ) -> Int? {
        guard let functionRange = enclosingFunctionBodyRange(
            in: source,
            containing: loopLocation
        ) else { return nil }
        let functionSource = (source as NSString).substring(with: functionRange)
        let localLoopLocation = loopLocation - functionRange.location
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let allDeclarations = SceneShaderSourceTextFacts.matches(
            #"\b(?:const\s+)?int\s+"# + escaped + #"\b"#,
            in: functionSource
        )
        let declarations = SceneShaderSourceTextFacts.matches(
            #"\b(?:const\s+)?int\s+"# + escaped
                + #"\s*=\s*(\d+)\s*;"#,
            in: functionSource
        )
        guard allDeclarations.count == 1,
              declarations.count == 1,
              let declaration = declarations.first,
              declaration.range.location < localLoopLocation,
              braceDepth(
                  in: functionSource,
                  before: declaration.range.location
              ) == 0,
              let raw = SceneShaderSourceTextFacts.capture(declaration, 1, in: functionSource),
              let value = Int(raw) else { return nil }
        let suffix = NSRange(
            location: functionRange.location + NSMaxRange(declaration.range),
            length: (functionSource as NSString).length - NSMaxRange(declaration.range)
        )
        return isWritten(name, in: suffix, source: source)
            || isPassedToAuthoredFunction(name, in: suffix, source: source)
            ? nil : value
    }

    private static func enclosingFunctionBodyRange(
        in source: String,
        containing location: Int
    ) -> NSRange? {
        let signature = #"\b(?:void|bool|int|uint|float|half|double|[biu]?vec[234]|mat[234](?:x[234])?)\s+[A-Za-z_]\w*\s*\([^;{}]*\)\s*\{"#
        let value = source as NSString
        return SceneShaderSourceTextFacts.matches(signature, in: source).compactMap { match in
            let opening = NSMaxRange(match.range) - 1
            guard opening < location,
                  let closing = closingBrace(
                      in: value,
                      after: opening
                  ),
                  location < closing else { return nil }
            return NSRange(location: opening + 1, length: closing - opening - 1)
        }.min { lhs, rhs in lhs.length < rhs.length }
    }

    private static func closingBrace(
        in source: NSString,
        after opening: Int
    ) -> Int? {
        var depth = 1
        var cursor = opening + 1
        while cursor < source.length {
            switch source.character(at: cursor) {
            case 123: depth += 1
            case 125:
                depth -= 1
                if depth == 0 { return cursor }
            default: break
            }
            cursor += 1
        }
        return nil
    }

    private static func containsNestedLoop(in source: String) -> Bool {
        let value = source as NSString
        for marker in SceneShaderSourceTextFacts.matches(#"\bfor\s*\("#, in: source) {
            let opening = NSMaxRange(marker.range) - 1
            guard let headerEnd = closingParenthesis(
                in: value,
                after: opening
            ),
            let bodyRange = loopBodyRange(
                in: source,
                after: headerEnd + 1
            ) else { continue }
            let body = value.substring(with: bodyRange)
            if regexMatches(#"\b(for|while|do)\b"#, body) {
                return true
            }
        }
        return false
    }

    /// Loop work is counted from definitions, so a loop-bearing helper is
    /// only safe when exactly one direct, non-loop-nested call from `main`
    /// can execute it. This deliberately rejects indirect and overloaded
    /// call graphs instead of trying to reconstruct compiler inlining.
    private static func loopCallGraphIsSingleShot(in source: String) -> Bool {
        let loopMarkers = SceneShaderSourceTextFacts.matches(#"\bfor\s*\("#, in: source)
        guard !loopMarkers.isEmpty else { return true }
        guard let functions = functionBodies(in: source),
              functions.filter({ $0.name == "main" }).count == 1 else {
            return false
        }
        let value = source as NSString
        var loopBodies: [NSRange] = []
        var loopFunctionNames: Set<String> = []
        for marker in loopMarkers {
            let opening = NSMaxRange(marker.range) - 1
            guard let headerEnd = closingParenthesis(
                in: value,
                after: opening
            ), let body = loopBodyRange(
                in: source,
                after: headerEnd + 1
            ), let function = functions
                .filter({
                    $0.range.location <= marker.range.location
                        && marker.range.location < NSMaxRange($0.range)
                })
                .min(by: { $0.range.length < $1.range.length }) else {
                return false
            }
            loopBodies.append(body)
            loopFunctionNames.insert(function.name)
        }

        for name in loopFunctionNames where name != "main" {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            var calls: [(caller: String, location: Int)] = []
            for function in functions {
                let body = value.substring(with: function.range)
                calls.append(contentsOf: SceneShaderSourceTextFacts.matches(
                    #"\b"# + escaped + #"\s*\("#,
                    in: body
                ).map {
                    (function.name, function.range.location + $0.range.location)
                })
            }
            guard calls.count == 1, calls[0].caller == "main",
                  !loopBodies.contains(where: {
                      $0.location <= calls[0].location
                          && calls[0].location < NSMaxRange($0)
                  }) else {
                return false
            }
        }
        return true
    }

    private static func functionBodies(in source: String) -> [FunctionBody]? {
        let signature = #"\b(?:void|bool|int|uint|float|half|double|[biu]?vec[234]|mat[234](?:x[234])?)\s+([A-Za-z_]\w*)\s*\(([^;{}]*)\)\s*\{"#
        let value = source as NSString
        var result: [FunctionBody] = []
        for match in SceneShaderSourceTextFacts.matches(signature, in: source) {
            guard let name = SceneShaderSourceTextFacts.capture(match, 1, in: source) else { return nil }
            let opening = NSMaxRange(match.range) - 1
            guard let closing = closingBrace(in: value, after: opening) else {
                return nil
            }
            guard let parameters = SceneShaderSourceTextFacts.capture(match, 2, in: source) else {
                return nil
            }
            result.append(.init(
                name: name,
                range: NSRange(
                    location: opening + 1,
                    length: closing - opening - 1
                ),
                parameters: parameters
            ))
        }
        guard Set(result.map(\.name)).count == result.count else { return nil }
        return result
    }

    /// Without interprocedural alias analysis, passing an induction variable
    /// or its local bound to an authored helper could mutate it through an
    /// `out`/`inout` parameter. Ordinary GLSL `in` (the default) parameters
    /// are value reads and therefore do not invalidate a bounded loop. Keep
    /// malformed signatures and arity mismatches conservative.
    private static func isPassedToAuthoredFunction(
        _ name: String,
        in range: NSRange,
        source: String
    ) -> Bool {
        guard let functions = functionBodies(in: source) else { return true }
        let value = source as NSString
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        let body = value.substring(with: range)
        for function in functions {
            let escapedFunction = NSRegularExpression.escapedPattern(
                for: function.name
            )
            for call in SceneShaderSourceTextFacts.matches(
                #"\b"# + escapedFunction + #"\s*\("#,
                in: body
            ) {
                let opening = range.location + NSMaxRange(call.range) - 1
                guard let closing = closingParenthesis(
                    in: value,
                    after: opening
                ), closing < NSMaxRange(range) else { return true }
                let arguments = value.substring(with: NSRange(
                    location: opening + 1,
                    length: closing - opening - 1
                ))
                let argumentList = splitCallArguments(arguments)
                guard let parameters = parameterList(function.parameters),
                      argumentList.count == parameters.count else {
                    return true
                }
                for (index, argument) in argumentList.enumerated()
                    where regexMatches(#"\b"# + escapedName + #"\b"#, argument)
                {
                    guard let writable = parameters[index].isWritable else {
                        return true
                    }
                    if writable { return true }
                }
            }
        }
        return false
    }

    nonisolated private struct Parameter {
        let isWritable: Bool?
    }

    /// Splits a function parameter list without interpreting types. A missing
    /// or nested delimiter remains conservative at the caller.
    private static func parameterList(_ source: String) -> [Parameter]? {
        let parts = splitTopLevel(source, separator: ",")
        if parts.isEmpty {
            return source.trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty ? [] : nil
        }
        return parts.map { part in
            let tokens = SceneShaderSourceTextFacts.matches(#"\b(?:inout|out|in)\b"#, in: part)
            if tokens.count > 1 { return Parameter(isWritable: nil) }
            if let token = tokens.first,
               let mode = SceneShaderSourceTextFacts.capture(token, 0, in: part) {
                return Parameter(isWritable: mode == "out" || mode == "inout")
            }
            // GLSL parameters default to `in`.
            return Parameter(isWritable: false)
        }
    }

    private static func splitCallArguments(_ source: String) -> [String] {
        if source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return []
        }
        return splitTopLevel(source, separator: ",")
    }

    private static func splitTopLevel(
        _ source: String,
        separator: Character
    ) -> [String] {
        var result: [String] = []
        var start = source.startIndex
        var depth = 0
        for index in source.indices {
            switch source[index] {
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth -= 1
            default: break
            }
            guard depth >= 0 else { return [] }
            if source[index] == separator, depth == 0 {
                result.append(String(source[start..<index]))
                start = source.index(after: index)
            }
        }
        guard depth == 0 else { return [] }
        result.append(String(source[start..<source.endIndex]))
        return result
    }

    private static func closingParenthesis(
        in source: NSString,
        after opening: Int
    ) -> Int? {
        var depth = 1
        var cursor = opening + 1
        while cursor < source.length {
            switch source.character(at: cursor) {
            case 40: depth += 1
            case 41:
                depth -= 1
                if depth == 0 { return cursor }
            default: break
            }
            cursor += 1
        }
        return nil
    }

    private static func braceDepth(in source: String, before location: Int) -> Int {
        let value = source as NSString
        var depth = 0
        for cursor in 0 ..< min(location, value.length) {
            switch value.character(at: cursor) {
            case 123: depth += 1
            case 125: depth -= 1
            default: break
            }
        }
        return depth
    }

    private static func finiteIntegral(_ raw: String) -> Int? {
        let normalized = raw.last.map { $0 == "f" || $0 == "F" } == true
            ? String(raw.dropLast()) : raw
        guard let value = Double(normalized), value.isFinite,
              value.rounded(.towardZero) == value else { return nil }
        return Int(exactly: value)
    }

    private static func loopBodyRange(
        in source: String,
        after headerEnd: Int
    ) -> NSRange? {
        let value = source as NSString
        var cursor = headerEnd
        while cursor < value.length,
              let scalar = UnicodeScalar(value.character(at: cursor)),
              CharacterSet.whitespacesAndNewlines.contains(scalar) {
            cursor += 1
        }
        guard cursor < value.length else { return nil }
        if value.character(at: cursor) != 123 {
            let tail = NSRange(location: cursor, length: value.length - cursor)
            let semicolon = value.range(of: ";", range: tail)
            return semicolon.location == NSNotFound
                ? nil
                : NSRange(location: cursor, length: NSMaxRange(semicolon) - cursor)
        }
        let bodyStart = cursor + 1
        var depth = 1
        cursor = bodyStart
        while cursor < value.length {
            switch value.character(at: cursor) {
            case 123: depth += 1
            case 125:
                depth -= 1
                if depth == 0 {
                    return NSRange(location: bodyStart, length: cursor - bodyStart)
                }
            default: break
            }
            cursor += 1
        }
        return nil
    }

    private static func isWritten(
        _ name: String,
        in range: NSRange,
        source: String
    ) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"(?:\b"# + escaped
            + #"\s*(?:\+=|-=|\*=|/=|%=|=(?!=)|\+\+|--)|(?:\+\+|--)\s*\b"#
            + escaped + #"\b)"#
        return !SceneShaderSourceTextFacts.matches(pattern, in: (source as NSString).substring(with: range)).isEmpty
    }

    static func consumeAudioLoops(in source: inout String) -> Consumption {
        let pattern = #"\bfor\s*\(\s*int\s+([A-Za-z_]\w*)\s*=\s*int\(g_AudioFrequencyMin\)\s*;\s*\1\s*<=\s*int\(g_AudioFrequencyMax\)\s*;\s*\+\+\s*\1\s*\)"#
        let loops = SceneShaderSourceTextFacts.matches(pattern, in: source)
        guard !loops.isEmpty else { return .init(found: false, work: 0) }
        guard let bound = audioSpectrumBound(in: source) else {
            return .init(found: true, work: nil)
        }
        for loop in loops.reversed() {
            guard let range = Range(loop.range, in: source) else {
                return .init(found: true, work: nil)
            }
            source.removeSubrange(range)
        }
        return .init(found: true, work: bound * loops.count)
    }

    private static func audioSpectrumBound(in source: String) -> Int? {
        let names = SceneShaderSourceTextFacts.matches(
            #"\b(?:float|half)\s+g_AudioSpectrum(16|32|64)(?:Left|Right)\s*\[\s*\1\s*\]"#,
            in: source
        )
        guard names.count >= 2 else { return nil }
        let bounds = names.compactMap { SceneShaderSourceTextFacts.capture($0, 1, in: source) }.compactMap(Int.init)
        guard !bounds.isEmpty, Set(bounds).count == 1 else { return nil }
        return bounds[0]
    }

    private static func numericDefines(in source: String) -> [String: Int]? {
        var result: [String: Int] = [:]
        for match in SceneShaderSourceTextFacts.matches(
            #"(?m)^\s*#define\s+([A-Za-z_]\w*)\s+(-?\d+)\s*$"#,
            in: source
        ) {
            guard let name = SceneShaderSourceTextFacts.capture(match, 1, in: source),
                  let raw = SceneShaderSourceTextFacts.capture(match, 2, in: source),
                  let value = Int(raw),
                  result.updateValue(value, forKey: name) == nil else {
                return nil
            }
        }
        return result
    }

    private static func signedBound(
        _ raw: String,
        defines: [String: Int]
    ) -> Int? {
        if let literal = Int(raw) { return literal }
        let isNegative = raw.hasPrefix("-")
        let name = isNegative ? String(raw.dropFirst()) : raw
        guard let value = defines[name] else { return nil }
        return isNegative ? -value : value
    }

    private static func regexMatches(_ pattern: String, _ source: String) -> Bool {
        source.range(of: pattern, options: .regularExpression) != nil
    }
}

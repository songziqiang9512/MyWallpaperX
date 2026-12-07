import Foundation

/// Revalidates the external compiler shape for a source-proven same-alpha RGB
/// reconstruction. Every color-slot sample crosses one straight-color
/// boundary, typed-data samples remain untouched, and the terminal mix is
/// premultiplied exactly once for compositor storage.
nonisolated enum SceneGenericShaderSameAlphaReconstructedRGBFilterLowering {
    typealias Fact =
        SceneAuthoredShaderSameAlphaReconstructedRGBFilterFact
    private typealias Projection =
        SceneAuthoredShaderSameAlphaReconstructedRGBSampleProjection

    nonisolated private struct SampleCall {
        let range: NSRange
        let slot: Int
        let projection: Projection
    }

    private static let unpremultiply = "mwxGenericUnpremultiply"
    private static let premultiply = "mwxGenericPremultiply"

    static func lower(_ source: String, fact: Fact) -> String? {
        guard (0 ..< 8).contains(fact.sourceSlot),
              !fact.auxiliarySlots.isEmpty,
              fact.auxiliarySlots.allSatisfy({ (0 ..< 8).contains($0) }),
              !fact.auxiliarySlots.contains(fact.sourceSlot),
              fact.totalSampleCallCount <= 32,
              SceneShaderSourceTextFacts.matches(#"\busing\s+namespace\s+metal\s*;"#, in: source).count == 1,
              SceneShaderSourceTextFacts.matches(#"\b"# + unpremultiply + #"\b"#, in: source).isEmpty,
              SceneShaderSourceTextFacts.matches(#"\b"# + premultiply + #"\b"#, in: source).isEmpty,
              SceneShaderSourceTextFacts.matches(
                  #"(?s)\b(?:mix|lerp)\s*\([^;{}]*\)\s*\{"#,
                  in: source
              ).isEmpty,
              let calls = sampleCalls(in: source),
              SceneShaderSourceTextFacts.matches(#"\.\s*sample\s*\("#, in: source).count == calls.count,
              calls.count == fact.totalSampleCallCount,
              observedCounts(calls, sourceSlot: fact.sourceSlot)
                == (fact.sourceSampleCallCounts, fact.dataSampleCallCounts)
        else { return nil }

        if let output = constructorOutput(source: source, fact: fact, calls: calls) {
            return insertingBoundaries(
                into: source, calls: calls, sourceSlot: fact.sourceSlot,
                output: output.range, indent: output.indent,
                expression: output.expression
            )
        }
        guard fact.preservesSnapshotAlpha
            ? fact.sourceSampleCallCounts[.greenAlpha] == nil
            : fact.sourceSampleCallCounts[.greenAlpha] == 1 else { return nil }

        let outputs = SceneShaderSourceTextFacts.matches(
            #"(?m)^([ \t]*)out\.mwxFragColor\s*=\s*((?:mix|lerp)\(\s*([A-Za-z_]\w*)\s*,\s*([A-Za-z_]\w*)\s*,\s*(?:float4\([^;]+\)|[^;]+)\))\s*;[ \t]*$"#,
            in: source
        )
        guard outputs.count == 1,
              let output = outputs.first,
              let indent = SceneShaderSourceTextFacts.capture(output, 1, in: source),
              let expression = SceneShaderSourceTextFacts.capture(output, 2, in: source),
              let snapshot = SceneShaderSourceTextFacts.capture(output, 3, in: source),
              let carrier = SceneShaderSourceTextFacts.capture(output, 4, in: source),
              snapshot != carrier,
              SceneShaderSourceTextFacts.matches(#"\bout\.mwxFragColor\b"#, in: source).count == 1,
              let body = fragmentBodyRange(
                  containing: output.range.location,
                  in: source
              ),
              contains(body, output.range),
              calls.allSatisfy({
                  contains(body, $0.range)
                      && $0.range.location < output.range.location
              }),
              terminalOutputIsProven(output: output.range, body: body, source: source),
              bodyHasNoExtraAuthority(body, output: output.range, source: source),
              snapshotAndCarrierFlowIsProven(
                  snapshot: snapshot,
                  carrier: carrier,
                  fact: fact,
                  sourceCalls: calls.filter({ $0.slot == fact.sourceSlot }),
                  output: output.range,
                  body: body,
                  source: source
              )
        else { return nil }

        return insertingBoundaries(
            into: source, calls: calls, sourceSlot: fact.sourceSlot,
            output: output.range, indent: indent, expression: expression
        )
    }

    private static func insertingBoundaries(
        into source: String,
        calls: [SampleCall],
        sourceSlot: Int,
        output: NSRange,
        indent: String,
        expression: String
    ) -> String? {
        guard let outputRange = Range(output, in: source) else { return nil }
        // Samples nested in the terminal expression must retain their original
        // ranges until they have crossed the same boundary as earlier locals.
        let expressionRange = (source as NSString).range(
            of: expression, options: [], range: output
        )
        guard expressionRange.location != NSNotFound else { return nil }
        let sourceCalls = calls.filter({ $0.slot == sourceSlot }).sorted(by: {
            $0.range.location > $1.range.location
        })
        var terminalExpression = expression
        for call in sourceCalls where contains(output, call.range) {
            guard contains(expressionRange, call.range),
                  let originalRange = Range(call.range, in: source),
                  let localRange = Range(NSRange(
                      location: call.range.location - expressionRange.location,
                      length: call.range.length
                  ), in: terminalExpression) else { return nil }
            terminalExpression.replaceSubrange(
                localRange, with: "\(unpremultiply)(\(source[originalRange]))"
            )
        }
        var transformed = source
        transformed.replaceSubrange(
            outputRange,
            with: "\(indent)out.mwxFragColor = \(premultiply)(\(terminalExpression));"
        )
        for call in sourceCalls where !contains(output, call.range) {
            guard let originalRange = Range(call.range, in: source),
                  NSMaxRange(call.range) <= output.location,
                  let transformedRange = Range(call.range, in: transformed) else {
                return nil
            }
            transformed.replaceSubrange(
                transformedRange,
                with: "\(unpremultiply)(\(source[originalRange]))"
            )
        }
        return SceneGenericShaderStraightAlphaPreservingLowering
            .insertingBoundaryHelpers(into: transformed)
    }

    private static func constructorOutput(
        source: String,
        fact: Fact,
        calls: [SampleCall]
    ) -> (range: NSRange, indent: String, expression: String)? {
        guard !fact.preservesSnapshotAlpha,
              fact.sourceSampleCallCounts[.fullVector] == 1,
              [Projection.red, .green, .blue, .alpha].allSatisfy({
                  fact.sourceSampleCallCounts[$0] == 1
              }) else { return nil }
        let outputs = SceneShaderSourceTextFacts.matches(
            #"(?m)^([ \t]*)out\.mwxFragColor\s*=\s*([^;]+);[ \t]*$"#,
            in: source
        )
        guard outputs.count == 1, let output = outputs.first,
              let indent = SceneShaderSourceTextFacts.capture(output, 1, in: source),
              let expression = SceneShaderSourceTextFacts.capture(output, 2, in: source),
              let terminal = callArguments(expression, names: ["mix", "lerp"], count: 3),
              let lanes = callArguments(terminal[1], names: ["float4"], count: 4),
              SceneShaderSourceTextFacts.matches(#"\bout\.mwxFragColor\b"#, in: source).count == 1,
              let body = fragmentBodyRange(containing: output.range.location, in: source),
              contains(body, output.range),
              calls.allSatisfy({ contains(body, $0.range) }),
              terminalOutputIsProven(output: output.range, body: body, source: source),
              bodyHasNoExtraAuthority(body, output: output.range, source: source),
              let bodyRange = Range(body, in: source),
              SceneShaderSourceTextFacts.matches(
                  #"\b(?:if|else|for|while|do|switch|case)\b|\?"#,
                  in: String(source[bodyRange])
              ).isEmpty,
              let snapshot = calls.first(where: {
                  $0.slot == fact.sourceSlot && $0.projection == .fullVector
              }),
              let snapshotRange = Range(snapshot.range, in: source),
              terminal[0] == String(source[snapshotRange]),
              contains(output.range, snapshot.range)
        else { return nil }

        let projections: [Projection] = [.red, .green, .blue, .alpha]
        let components = ["x", "y", "z", "w"]
        var names = Set<String>()
        for (index, name) in lanes.enumerated() {
            guard SceneShaderSourceTextFacts.matches(#"^[A-Za-z_]\w*$"#, in: name).count == 1,
                  names.insert(name).inserted,
                  let call = calls.first(where: {
                      $0.slot == fact.sourceSlot && $0.projection == projections[index]
                  }),
                  let callRange = Range(call.range, in: source)
            else { return nil }
            let escapedName = SceneShaderSourceTextFacts.escaped(name)
            let definitions = SceneShaderSourceTextFacts.matches(
                #"(?m)^[ \t]*(?:const[ \t]+)?float[ \t]+"# + escapedName
                    + #"\s*=\s*"# + SceneShaderSourceTextFacts.escaped(String(source[callRange]))
                    + #"\s*\.\s*"# + components[index] + #"\s*;[ \t]*$"#,
                in: source
            )
            guard definitions.count == 1,
                  let definition = definitions.first,
                  contains(body, definition.range),
                  NSMaxRange(definition.range) < output.range.location,
                  SceneShaderSourceTextFacts.matches(
                      #"\b"# + escapedName + #"\b"#,
                      in: String(source[bodyRange])
                  ).count == 2,
                  SceneShaderSourceTextFacts.matches(
                      #"\b"# + escapedName + #"\b"#, in: terminal[2]
                  ).isEmpty else { return nil }
        }
        guard calls.filter({ $0.slot != fact.sourceSlot }).allSatisfy({
            NSMaxRange($0.range) < output.range.location
        }) else { return nil }
        return (output.range, indent, expression)
    }

    private static func callArguments(
        _ expression: String, names: Set<String>, count: Int
    ) -> [String]? {
        let value = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = value.firstIndex(of: "("), value.last == ")",
              names.contains(value[..<open].trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        let end = value.index(before: value.endIndex)
        var start = value.index(after: open)
        var depth = 0
        var arguments: [String] = []
        for cursor in value.indices where cursor >= start && cursor < end {
            switch value[cursor] {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            case "," where depth == 0:
                arguments.append(value[start..<cursor].trimmingCharacters(in: .whitespacesAndNewlines))
                start = value.index(after: cursor)
            default: break
            }
            guard depth >= 0 else { return nil }
        }
        arguments.append(value[start..<end].trimmingCharacters(in: .whitespacesAndNewlines))
        return depth == 0 && arguments.count == count
            && arguments.allSatisfy({ !$0.isEmpty }) ? arguments : nil
    }

    private static func observedCounts(
        _ calls: [SampleCall],
        sourceSlot: Int
    ) -> (
        [Projection: Int],
        [Int: [Projection: Int]]
    ) {
        var sourceCounts: [Projection: Int] = [:]
        var dataCounts: [Int: [Projection: Int]] = [:]
        for call in calls {
            if call.slot == sourceSlot {
                sourceCounts[call.projection, default: 0] += 1
            } else {
                dataCounts[call.slot, default: [:]][call.projection, default: 0]
                    += 1
            }
        }
        return (sourceCounts, dataCounts)
    }

    private static func snapshotAndCarrierFlowIsProven(
        snapshot: String,
        carrier: String,
        fact: Fact,
        sourceCalls: [SampleCall],
        output: NSRange,
        body: NSRange,
        source: String
    ) -> Bool {
        let escapedSnapshot = SceneShaderSourceTextFacts.escaped(snapshot)
        let escapedCarrier = SceneShaderSourceTextFacts.escaped(carrier)
        let snapshotDefinitions = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*(?:const[ \t]+)?float4[ \t]+"#
                + escapedSnapshot + #"\s*=\s*g_Texture"#
                + String(fact.sourceSlot) + #"\.sample\([^;]+\)\s*;[ \t]*$"#,
            in: source
        )
        let carrierDeclarations = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*float4[ \t]+"# + escapedCarrier
                + #"\s*;[ \t]*$"#,
            in: source
        )
        guard snapshotDefinitions.count == 1,
              carrierDeclarations.count == 1,
              let snapshotDefinition = snapshotDefinitions.first,
              let carrierDeclaration = carrierDeclarations.first,
              contains(body, snapshotDefinition.range),
              contains(body, carrierDeclaration.range),
              snapshotDefinition.range.location < carrierDeclaration.range.location,
              carrierDeclaration.range.location < output.location else { return false }

        let fullSourceCalls = sourceCalls.filter({ $0.projection == .fullVector })
        guard fullSourceCalls.count == 1,
              contains(snapshotDefinition.range, fullSourceCalls[0].range)
        else { return false }

        let snapshotWrites = SceneShaderSourceTextFacts.matches(
            #"\b"# + escapedSnapshot
                + #"\b(?:\s*\.\s*[A-Za-z_]\w*)?\s*(?:\+=|-=|\*=|/=|=(?!=)|\+\+|--)"#,
            in: source
        )
        let snapshotPrefixWrites = SceneShaderSourceTextFacts.matches(
            #"(?:\+\+|--)\s*\b"# + escapedSnapshot + #"\b"#,
            in: source
        )
        guard snapshotWrites.count == 1,
              contains(snapshotDefinition.range, snapshotWrites[0].range),
              snapshotPrefixWrites.isEmpty else { return false }

        let wholeCarrierWrites = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + escapedCarrier + #"\s*="#,
            in: source
        )
        let carrierPrefixWrites = SceneShaderSourceTextFacts.matches(
            #"(?:\+\+|--)\s*\b"# + escapedCarrier
                + #"\b(?:\s*\.\s*[A-Za-z_]\w*)?"#,
            in: source
        )
        guard wholeCarrierWrites.isEmpty, carrierPrefixWrites.isEmpty else {
            return false
        }

        let carrierLaneWrites = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + escapedCarrier
                + #"\s*\.\s*([xyzwrgba]{1,4})\s*=\s*([^;]+)\s*;[ \t]*$"#,
            in: source
        )
        let alphaWrites = carrierLaneWrites.filter {
            guard let lanes = SceneShaderSourceTextFacts.capture($0, 1, in: source) else { return false }
            return lanes.map(normalizedLane).contains("w")
        }
        guard alphaWrites.count == 1,
              carrierDeclaration.range.location < alphaWrites[0].range.location,
              alphaWrites[0].range.location < output.location else { return false }
        if fact.preservesSnapshotAlpha {
            guard let alphaExpression = SceneShaderSourceTextFacts.capture(alphaWrites[0], 2, in: source),
                  selectedLane(alphaExpression, from: snapshot) == "w" else {
                return false
            }
        }

        var initializedLanes = Set<String>()
        for call in sourceCalls where call.projection != .fullVector {
            guard let callRange = Range(call.range, in: source) else { return false }
            let text = SceneShaderSourceTextFacts.escaped(String(source[callRange]))
            if let lane = compilerLane(call.projection) {
                let assignments = SceneShaderSourceTextFacts.matches(
                    #"(?m)^[ \t]*"# + escapedCarrier + #"\s*\.\s*"#
                        + lane + #"\s*=\s*"# + text + #"\s*\.\s*"#
                        + lane + #"\s*;[ \t]*$"#,
                    in: source
                )
                guard assignments.count == 1,
                      assignments[0].range.location < output.location else {
                    return false
                }
                initializedLanes.insert(lane)
            } else if call.projection == .greenAlpha {
                guard greenAlphaInitializationIsProven(
                    sampleText: text,
                    carrier: escapedCarrier,
                    output: output,
                    source: source
                ) else { return false }
                initializedLanes.formUnion(["y", "w"])
            } else {
                return false
            }
        }

        let snapshotColorWrites = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + escapedCarrier
                + #"\s*\.\s*([xyzrgb])\s*=\s*"# + escapedSnapshot
                + #"\s*\.\s*([xyzwrgba]{1,4})(?:\s*\.\s*([xyzwrgba]))?\s*;[ \t]*$"#,
            in: source
        )
        for write in snapshotColorWrites {
            guard let target = SceneShaderSourceTextFacts.capture(write, 1, in: source),
                  let base = SceneShaderSourceTextFacts.capture(write, 2, in: source),
                  selectedLane(base, nested: SceneShaderSourceTextFacts.capture(write, 3, in: source))
                    == normalizedLane(target)
            else { return false }
            initializedLanes.insert(normalizedLane(target))
        }
        if fact.preservesSnapshotAlpha { initializedLanes.insert("w") }
        guard initializedLanes == Set(["x", "y", "z", "w"]) else {
            return false
        }

        let alphaCompoundWrites = SceneShaderSourceTextFacts.matches(
            #"\b"# + escapedCarrier
                + #"\b\s*\.\s*(?:w|a)\s*(?:\+=|-=|\*=|/=|\+\+|--)"#,
            in: source
        )
        let alphaPrefixWrites = SceneShaderSourceTextFacts.matches(
            #"(?:\+\+|--)\s*\b"# + escapedCarrier
                + #"\b\s*\.\s*(?:w|a)"#,
            in: source
        )
        return alphaCompoundWrites.isEmpty && alphaPrefixWrites.isEmpty
    }

    private static func selectedLane(_ expression: String, from name: String) -> String? {
        let pattern = #"^\s*"# + SceneShaderSourceTextFacts.escaped(name)
            + #"\s*\.\s*([xyzwrgba]{1,4})(?:\s*\.\s*([xyzwrgba]))?\s*$"#
        guard let match = SceneShaderSourceTextFacts.matches(pattern, in: expression).first,
              let base = SceneShaderSourceTextFacts.capture(match, 1, in: expression) else { return nil }
        return selectedLane(base, nested: SceneShaderSourceTextFacts.capture(match, 2, in: expression))
    }

    private static func selectedLane(_ base: String, nested: String?) -> String? {
        let normalized = base.map(normalizedLane)
        if let nested {
            let lane = normalizedLane(nested)
            guard let index = ["x", "y", "z", "w"].firstIndex(of: lane),
                  normalized.indices.contains(index) else { return nil }
            return normalized[index]
        }
        return normalized.count == 1 ? normalized[0] : nil
    }

    private static func normalizedLane(_ raw: Character) -> String {
        normalizedLane(String(raw))
    }

    private static func normalizedLane(_ raw: String) -> String {
        switch raw {
        case "r": "x"
        case "g": "y"
        case "b": "z"
        case "a": "w"
        default: raw
        }
    }

    private static func compilerLane(_ projection: Projection) -> String? {
        switch projection {
        case .red: "x"
        case .green: "y"
        case .blue: "z"
        default: nil
        }
    }

    private static func greenAlphaInitializationIsProven(
        sampleText: String,
        carrier: String,
        output: NSRange,
        source: String
    ) -> Bool {
        let direct = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + carrier
                + #"\s*\.\s*(?:yw|ga)\s*=\s*"# + sampleText
                + #"\s*\.\s*(?:yw|ga)\s*;[ \t]*$"#,
            in: source
        )
        if direct.count == 1, direct[0].range.location < output.location {
            return true
        }
        let temporaryDefinitions = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*(?:const[ \t]+)?float2[ \t]+([A-Za-z_]\w*)\s*=\s*"#
                + sampleText + #"\s*\.\s*(?:yw|ga)\s*;[ \t]*$"#,
            in: source
        )
        guard temporaryDefinitions.count == 1,
              temporaryDefinitions[0].range.location < output.location,
              let temporary = SceneShaderSourceTextFacts.capture(temporaryDefinitions[0], 1, in: source)
        else { return false }
        let escapedTemporary = SceneShaderSourceTextFacts.escaped(temporary)
        let greenWrites = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + carrier
                + #"\s*\.\s*(?:y|g)\s*=\s*"# + escapedTemporary
                + #"\s*\.\s*(?:x|r)\s*;[ \t]*$"#,
            in: source
        )
        let alphaWrites = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + carrier
                + #"\s*\.\s*(?:w|a)\s*=\s*"# + escapedTemporary
                + #"\s*\.\s*(?:y|g)\s*;[ \t]*$"#,
            in: source
        )
        return greenWrites.count == 1
            && alphaWrites.count == 1
            && SceneShaderSourceTextFacts.matches(#"\b"# + escapedTemporary + #"\b"#, in: source).count == 3
            && greenWrites[0].range.location < output.location
            && alphaWrites[0].range.location < output.location
    }

    private static func terminalOutputIsProven(
        output: NSRange,
        body: NSRange,
        source: String
    ) -> Bool {
        let text = source as NSString
        let tail = text.substring(with: NSRange(
            location: NSMaxRange(output),
            length: NSMaxRange(body) - NSMaxRange(output)
        ))
        let clean = tail
            .replacingOccurrences(
                of: #"(?s)/\*.*?\*/"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?m)//.*$"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SceneShaderSourceTextFacts.matches(#"^return\s+out\s*;$"#, in: clean).count == 1
    }

    private static func bodyHasNoExtraAuthority(
        _ body: NSRange,
        output: NSRange,
        source: String
    ) -> Bool {
        let text = (source as NSString).substring(with: body)
        guard SceneShaderSourceTextFacts.matches(
            #"\b(?:discard_fragment|threadgroup_barrier|simdgroup_barrier|atomic_[A-Za-z_]\w*)\b"#,
            in: text
        ).isEmpty,
        SceneShaderSourceTextFacts.matches(#"\.\s*(?:read|write|gather)\s*\("#, in: text).isEmpty
        else { return false }

        let outputWrites = SceneShaderSourceTextFacts.matches(
            #"\bout\s*\.\s*([A-Za-z_]\w*)\s*(?:\+=|-=|\*=|/=|=(?!=)|\+\+|--)"#,
            in: source
        )
        let prefixWrites = SceneShaderSourceTextFacts.matches(
            #"(?:\+\+|--)\s*\bout\s*\.\s*([A-Za-z_]\w*)"#,
            in: source
        )
        return outputWrites.count == 1
            && prefixWrites.isEmpty
            && SceneShaderSourceTextFacts.capture(outputWrites[0], 1, in: source) == "mwxFragColor"
            && contains(output, outputWrites[0].range)
    }

    private static func sampleCalls(in source: String) -> [SampleCall]? {
        let starts = SceneShaderSourceTextFacts.matches(#"\bg_Texture([0-7])\s*\.\s*sample\s*\("#, in: source)
        var result: [SampleCall] = []
        for start in starts {
            guard let slotText = SceneShaderSourceTextFacts.capture(start, 1, in: source),
                  let slot = Int(slotText),
                  let startRange = Range(start.range, in: source),
                  let open = source[..<startRange.upperBound].lastIndex(of: "(")
            else { return nil }
            var depth = 0
            var close: String.Index?
            var cursor = open
            while cursor < source.endIndex {
                switch source[cursor] {
                case "(": depth += 1
                case ")":
                    depth -= 1
                    if depth == 0 { close = cursor }
                default: break
                }
                guard depth >= 0 else { return nil }
                if close != nil { break }
                cursor = source.index(after: cursor)
            }
            guard let close else { return nil }
            let range = startRange.lowerBound..<source.index(after: close)
            let suffix = String(source[range.upperBound...])
            guard let projection = compilerProjection(suffix) else { return nil }
            result.append(.init(
                range: NSRange(range, in: source),
                slot: slot,
                projection: projection
            ))
        }
        return result
    }

    private static func compilerProjection(_ suffix: String) -> Projection? {
        guard let match = SceneShaderSourceTextFacts.matches(
            #"^\s*\.\s*([xyzwrgba]{1,4})\b"#,
            in: suffix
        ).first else { return .fullVector }
        guard let raw = SceneShaderSourceTextFacts.capture(match, 1, in: suffix) else { return nil }
        let normalized = raw.map(normalizedLane).joined()
        switch normalized {
        case "x": return .red
        case "y": return .green
        case "z": return .blue
        case "w": return .alpha
        case "xy": return .redGreen
        case "yw": return .greenAlpha
        case let value where value.count == 3
            && Set(value).isSubset(of: Set("xyz")):
            return .rgbPermutation
        default: return nil
        }
    }

    private static func fragmentBodyRange(
        containing location: Int,
        in source: String
    ) -> NSRange? {
        let text = source as NSString
        let signatures = SceneShaderSourceTextFacts.matches(#"\bfragment\b[^\{]*\{"#, in: source)
            .filter { $0.range.location < location }
            .reversed()
        for signature in signatures {
            let open = NSMaxRange(signature.range) - 1
            var depth = 0
            for cursor in open..<text.length {
                switch text.character(at: cursor) {
                case 123: depth += 1
                case 125:
                    depth -= 1
                    if depth == 0, open < location, location < cursor {
                        return NSRange(
                            location: open + 1,
                            length: cursor - open - 1
                        )
                    }
                default: break
                }
                if depth < 0 { break }
            }
        }
        return nil
    }
    private static func contains(_ outer: NSRange, _ inner: NSRange) -> Bool {
        inner.location >= outer.location && NSMaxRange(inner) <= NSMaxRange(outer)
    }
}

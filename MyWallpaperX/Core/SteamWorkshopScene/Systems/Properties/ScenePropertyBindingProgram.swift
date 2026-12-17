import Foundation

nonisolated struct ScenePropertyBindingInstruction: Codable, Equatable {
    let propertyKey: String
    let path: SceneUserPropertyPath
    let target: SceneDynamicTarget
    let valueType: SceneDynamicValueType
    let condition: SceneUserPropertyValue?

    nonisolated init(
        propertyKey: String,
        path: SceneUserPropertyPath,
        target: SceneDynamicTarget,
        valueType: SceneDynamicValueType,
        condition: SceneUserPropertyValue? = nil
    ) {
        self.propertyKey = propertyKey
        self.path = path
        self.target = target
        self.valueType = valueType
        self.condition = condition
    }
}

nonisolated struct ScenePropertyBindingProgram: Codable, Equatable {
    let definitions: [SceneDynamicTargetDefinition]
    let instructions: [ScenePropertyBindingInstruction]
    /// Full authored Combo domains for admitted conditional Boolean groups.
    /// Keeping unused options is necessary because an option may intentionally
    /// disable every conditional target in the group.
    let conditionalValueDomainsByPropertyKey: [String: [String]]
    let rebuildRequiredPropertyKeys: [String]
    // Derived at the construction boundary; Codable and equality preserve the
    // authored program rather than its execution indexes.
    let validation: ScenePropertyBindingProgramValidation
    let instructionsByPropertyKey: [String: [ScenePropertyBindingInstruction]]
    let rebuildRequiredKeys: Set<String>
    private let conditionalInstructionsByPropertyKey:
        [String: [ScenePropertyBindingInstruction]]

    nonisolated init(
        definitions: [SceneDynamicTargetDefinition],
        instructions: [ScenePropertyBindingInstruction],
        conditionalValueDomainsByPropertyKey: [String: [String]] = [:],
        rebuildRequiredPropertyKeys: [String] = []
    ) {
        self.definitions = definitions
        self.instructions = instructions
        self.conditionalValueDomainsByPropertyKey =
            conditionalValueDomainsByPropertyKey
        let rebuildRequiredKeys = Set(rebuildRequiredPropertyKeys)
        self.rebuildRequiredPropertyKeys = rebuildRequiredKeys.sorted()
        self.rebuildRequiredKeys = rebuildRequiredKeys
        let validation = ScenePropertyBindingProgramValidator().validate(
            definitions: definitions, instructions: instructions
        )
        self.validation = validation
        self.instructionsByPropertyKey = Dictionary(
            grouping: validation.instructions, by: \.propertyKey
        )
        self.conditionalInstructionsByPropertyKey = Dictionary(
            grouping: validation.instructions.filter { $0.condition != nil },
            by: \.propertyKey
        )
    }

    nonisolated func evaluate(
        effectiveValues: [String: SceneUserPropertyValue]
    ) -> ScenePropertyBindingEvaluation {
        var userValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
        var diagnostics = validation.diagnostics

        apply(validation.instructions, effectiveValues: effectiveValues,
              userValues: &userValues, diagnostics: &diagnostics)

        for (propertyKey, instructions) in conditionalInstructionsByPropertyKey {
            guard validSelection(
                for: propertyKey, instructions: instructions,
                value: effectiveValues[propertyKey], userValues: userValues
            ) else {
                instructions.forEach { userValues.removeValue(forKey: $0.target) }
                if let instruction = instructions.first {
                    diagnostics.append(.runtime(
                        code: .invalidRuntimeValue,
                        instruction: instruction,
                        message: String(localized: "A Combo selection must stay within the declared domain and atomically resolve the complete Boolean target group.")
                    ))
                }
                continue
            }
        }

        return ScenePropertyBindingEvaluation(
            userValues: userValues,
            diagnostics: ScenePropertyBindingDiagnostic.sorted(diagnostics)
        )
    }

    /// Validation admits at most one writer per target. A Combo group is local
    /// to its key, so a live edit can replace complete groups in the accepted
    /// projection of this same program. A failed writer rejects the entire edit.
    nonisolated func updatingUserValues(
        _ previous: [SceneDynamicTarget: SceneDynamicValue],
        effectiveValues: [String: SceneUserPropertyValue],
        changedPropertyKeys: Set<String>
    ) -> [SceneDynamicTarget: SceneDynamicValue]? {
        var candidate = previous
        var diagnostics: [ScenePropertyBindingDiagnostic] = []
        for key in changedPropertyKeys {
            guard let instructions = instructionsByPropertyKey[key] else { continue }
            apply(instructions, effectiveValues: effectiveValues,
                  userValues: &candidate, diagnostics: &diagnostics)
            guard diagnostics.isEmpty else { return nil }
            if let group = conditionalInstructionsByPropertyKey[key],
               !validSelection(for: key, instructions: group, value: effectiveValues[key], userValues: candidate) {
                return nil
            }
        }
        return candidate
    }

    private nonisolated func apply(
        _ instructions: [ScenePropertyBindingInstruction],
        effectiveValues: [String: SceneUserPropertyValue],
        userValues: inout [SceneDynamicTarget: SceneDynamicValue],
        diagnostics: inout [ScenePropertyBindingDiagnostic]
    ) {
        let definitionsByTarget = validation.definitionsByTarget
        for instruction in instructions {
            guard let value = effectiveValues[instruction.propertyKey] else {
                diagnostics.append(.runtime(
                    code: .missingEffectiveValue,
                    instruction: instruction,
                    message: String(localized: "The property has no effective value.")
                ))
                continue
            }
            let conversion: Result<SceneDynamicValue, ValueError>
            if let condition = instruction.condition {
                if instruction.valueType == .bool,
                   case let .string(value) = value,
                   case let .string(condition) = condition {
                    conversion = .success(.bool(value == condition))
                } else {
                    conversion = .failure(.typeMismatch)
                }
            } else {
                conversion = Self.convert(
                    value,
                    for: instruction.target,
                    as: instruction.valueType
                )
            }
            switch conversion {
            case let .success(dynamicValue):
                guard definitionsByTarget[instruction.target]?
                    .acceptsUserPropertyValue(dynamicValue) == true else {
                    diagnostics.append(.runtime(
                        code: .invalidRuntimeValue,
                        instruction: instruction,
                        message: String(localized: "The property value is outside the range declared by the author.")
                    ))
                    continue
                }
                userValues[instruction.target] = dynamicValue
            case let .failure(error):
                diagnostics.append(.runtime(
                    code: error.runtimeCode,
                    instruction: instruction,
                    message: error.runtimeMessage
                ))
            }
        }
    }

    private nonisolated func validSelection(
        for propertyKey: String,
        instructions: [ScenePropertyBindingInstruction],
        value: SceneUserPropertyValue?,
        userValues: [SceneDynamicTarget: SceneDynamicValue]
    ) -> Bool {
        if let domain = conditionalValueDomainsByPropertyKey[propertyKey] {
            guard case let .string(selected)? = value, domain.contains(selected) else { return false }
            return instructions.allSatisfy { instruction in
                guard case let .string(condition)? = instruction.condition,
                      domain.contains(condition),
                      case let .bool(isVisible)? = userValues[instruction.target]
                else { return false }
                return isVisible == (selected == condition)
            }
        }
        // Legacy programs without a captured domain need exactly one selection.
        var selectedCount = 0
        for instruction in instructions {
            guard case let .bool(selected)? = userValues[instruction.target] else { return false }
            if selected { selectedCount += 1 }
        }
        return selectedCount == 1
    }

    /// Exact direct bool producers that may keep an authored effect stage in
    /// the launch graph while its current property value is false. The
    /// validated binding program remains the only property identity owner.
    nonisolated var directBoolEffectVisibilityTargets: Set<SceneDynamicTarget> {
        let definitions = validation.definitionsByTarget
        let rebuildRequired = rebuildRequiredKeys
        return Set(validation.instructions.compactMap { instruction in
            guard instruction.valueType == .bool,
                  instruction.condition == nil,
                  instructionsByPropertyKey[instruction.propertyKey]?.count == 1,
                  !rebuildRequired.contains(instruction.propertyKey),
                  case .effectVisibility = instruction.target,
                  let definition = definitions[instruction.target],
                  definition.valueType == .bool,
                  case .bool = definition.authoredValue else { return nil }
            return instruction.target
        })
    }

    /// Direct and validated Combo effect visibility share the same preparation
    /// candidates. Resource/route admission and live-state sibling readiness
    /// still decide whether the whole property can commit without rebuilding.
    /// Sibling target kinds do not change this effect's preparation demand.
    nonisolated var liveEffectVisibilityTargets:
        Set<SceneDynamicTarget> {
        guard validation.diagnostics.isEmpty else { return [] }
        let definitions = validation.definitionsByTarget
        let rebuildRequired = rebuildRequiredKeys
        return Set(validation.instructions.compactMap { instruction in
            guard instruction.valueType == .bool,
                  case .effectVisibility = instruction.target,
                  instruction.condition == nil
                    || conditionalValueDomainsByPropertyKey[instruction.propertyKey] != nil,
                  !rebuildRequired.contains(instruction.propertyKey),
                  let definition = definitions[instruction.target],
                  definition.valueType == .bool,
                  case .bool = definition.authoredValue else { return nil }
            return instruction.target
        })
    }

    /// Layer visibility producers admitted by the typed binding program. A
    /// controlling key may fan out to multiple layers; live-state still
    /// requires every sibling target to be active before committing the key.
    nonisolated var liveLayerVisibilityTargets: Set<SceneDynamicTarget> {
        let definitions = validation.definitionsByTarget
        let rebuildRequired = rebuildRequiredKeys
        return Set(validation.instructions.compactMap { instruction in
            guard !rebuildRequired.contains(instruction.propertyKey),
                  instruction.valueType == .bool,
                  case .layer(_, .visibility) = instruction.target,
                  let definition = definitions[instruction.target],
                  definition.valueType == .bool,
                  case .bool = definition.authoredValue else { return nil }
            return instruction.target
        })
    }

    nonisolated var liveConditionalLayerVisibilityTargets:
        Set<SceneDynamicTarget> {
        let conditionalTargets = Set(instructions.compactMap { instruction in
            instruction.condition == nil ? nil : instruction.target
        })
        return liveLayerVisibilityTargets.intersection(conditionalTargets)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.definitions == rhs.definitions
            && lhs.instructions == rhs.instructions
            && lhs.conditionalValueDomainsByPropertyKey
                == rhs.conditionalValueDomainsByPropertyKey
            && lhs.rebuildRequiredPropertyKeys == rhs.rebuildRequiredPropertyKeys
    }

    nonisolated private enum CodingKeys: String, CodingKey {
        case definitions
        case instructions
        case conditionalValueDomainsByPropertyKey
        case rebuildRequiredPropertyKeys
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let program = ScenePropertyBindingProgram(
            definitions: try container.decode([SceneDynamicTargetDefinition].self, forKey: .definitions),
            instructions: try container.decode([ScenePropertyBindingInstruction].self, forKey: .instructions),
            conditionalValueDomainsByPropertyKey: try container.decodeIfPresent(
                [String: [String]].self,
                forKey: .conditionalValueDomainsByPropertyKey
            ) ?? [:],
            rebuildRequiredPropertyKeys: try container.decode(
                [String].self,
                forKey: .rebuildRequiredPropertyKeys
            )
        )
        let validation = program.validation
        guard validation.diagnostics.isEmpty else {
            let codes = validation.diagnostics.map(\.code.rawValue).joined(separator: ", ")
            throw DecodingError.dataCorruptedError(
                forKey: .instructions,
                in: container,
                debugDescription: "Invalid property binding program: \(codes)"
            )
        }
        self = program
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(definitions, forKey: .definitions)
        try container.encode(instructions, forKey: .instructions)
        try container.encode(
            conditionalValueDomainsByPropertyKey,
            forKey: .conditionalValueDomainsByPropertyKey
        )
        try container.encode(rebuildRequiredPropertyKeys, forKey: .rebuildRequiredPropertyKeys)
    }

    fileprivate nonisolated static func convert(
        _ value: SceneUserPropertyValue,
        as type: SceneDynamicValueType
    ) -> Result<SceneDynamicValue, ValueError> {
        switch (type, value) {
        case let (.bool, .bool(value)):
            return .success(.bool(value))
        case let (.scalar, .number(number)):
            return number.isFinite ? .success(.scalar(number)) : .failure(.nonFinite)
        case let (.vector3, .string(string)):
            return parseNumericVector(string, componentCount: 3)
        case let (.string, .string(string)):
            return .success(.string(string))
        case (.bool, _), (.scalar, _), (.vector3, _), (.string, _):
            return .failure(.typeMismatch)
        default:
            return .failure(.unsupportedType)
        }
    }

    fileprivate nonisolated static func convert(
        _ value: SceneUserPropertyValue,
        for target: SceneDynamicTarget,
        as type: SceneDynamicValueType
    ) -> Result<SceneDynamicValue, ValueError> {
        if case .layer(_, .brightness) = target, type == .scalar,
           case let .number(number) = value {
            guard number.isFinite, Float(max(0, number)).isFinite else {
                return .failure(.nonFinite)
            }
            return .success(.scalar(number))
        }
        if type == .vector3, case let .number(component) = value {
            switch target {
            case .layer(_, .origin), .layer(_, .scale):
                guard component.isFinite else { return .failure(.nonFinite) }
                return .success(.vector3(component, component, component))
            default:
                break
            }
        }
        return convert(value, as: type)
    }

    nonisolated static func parseNumericVector(
        _ value: String,
        componentCount: Int
    ) -> Result<SceneDynamicValue, ValueError> {
        let components = value.split(whereSeparator: \Character.isWhitespace)
        let numbers = components.compactMap { Double($0) }
        guard components.count == componentCount,
              numbers.count == componentCount else {
            return .failure(.invalidFormat)
        }
        guard numbers.allSatisfy(\.isFinite) else {
            return .failure(.nonFinite)
        }
        if componentCount == 2 {
            guard numbers.allSatisfy({ Float($0).isFinite }) else {
                return .failure(.nonFinite)
            }
            return .success(.vector2(numbers[0], numbers[1]))
        }
        return .success(.vector3(numbers[0], numbers[1], numbers[2]))
    }

    nonisolated enum ValueError: Error {
        case typeMismatch
        case invalidFormat
        case nonFinite
        case unsupportedType

        var runtimeCode: ScenePropertyBindingDiagnostic.Code {
            switch self {
            case .typeMismatch, .unsupportedType: .runtimeTypeMismatch
            case .invalidFormat: .invalidRuntimeValue
            case .nonFinite: .nonFiniteRuntimeValue
            }
        }

        var runtimeMessage: String {
            switch self {
            case .typeMismatch: String(localized: "The property value type doesn’t match the target.")
            case .invalidFormat: String(localized: "A color value must be three numbers separated by whitespace.")
            case .nonFinite: String(localized: "The property value contains a non-finite number.")
            case .unsupportedType: String(localized: "The binding program doesn’t support this dynamic value type.")
            }
        }
    }
}

nonisolated struct ScenePropertyBindingCompilation: Codable, Equatable {
    let program: ScenePropertyBindingProgram
    let diagnostics: [ScenePropertyBindingDiagnostic]
}
nonisolated struct ScenePropertyBindingEvaluation: Equatable {
    let userValues: [SceneDynamicTarget: SceneDynamicValue]
    let diagnostics: [ScenePropertyBindingDiagnostic]
}

nonisolated struct ScenePropertyBindingCompiler {
    // The complete key, including separators, determines stable ordering.
    // Construct it once per row and move indices, not whole binding records.
    nonisolated static func ordered<Row>(_ rows: [Row], by key: (Row) -> String) -> [Row] {
        guard rows.count > 1 else { return rows }
        if rows.count == 2 {
            return key(rows[1]) < key(rows[0]) ? [rows[1], rows[0]] : rows
        }
        let keys = rows.map(key)
        var order = Array(rows.indices)
        order.sort { keys[$0] < keys[$1] }
        if order.elementsEqual(rows.indices) { return rows }
        return order.map { rows[$0] }
    }

    nonisolated func compile(
        report: SceneUserPropertyBindingReport,
        catalog: SceneUserPropertyCatalog,
        cameraInputLayerID: Int? = nil,
        linkedSlider: (String, Int, String) -> Bool = { _, _, _ in false }
    ) -> ScenePropertyBindingCompilation {
        var diagnostics = report.diagnostics.compactMap(Self.inputDiagnostic)
        var rebuildRequiredKeys = Set(report.diagnostics.compactMap(\.propertyKey))
        let propertiesByKey = Dictionary(grouping: catalog.definitions, by: \.key)
        let sortedBindings = Self.ordered(report.bindings, by: Self.bindingKey)
        typealias Mapped = (
            target: SceneDynamicTarget, valueType: SceneDynamicValueType, propertyKind: SceneUserPropertyKind
        )
        var mapped: [Mapped?] = []
        mapped.reserveCapacity(sortedBindings.count)
        var conditionalBindingsByKey: [String: [SceneUserPropertyBinding]] = [:]
        // Keep only the sorted diagnostic witness and whether the target collided.
        var claims: [SceneDynamicTarget: (first: Int, duplicate: Bool)] = [:]
        for (index, binding) in sortedBindings.enumerated() {
            let key = binding.reference.key
            if binding.reference.isConditional && binding.target.acceptsConditionalBoolean {
                conditionalBindingsByKey[key, default: []].append(binding)
            }
            if case let .cameraPathZoom(id) = binding.target, id != cameraInputLayerID {
                mapped.append(nil)
                continue
            }
            let definitions = propertiesByKey[key] ?? []
            let projection = Self.map(binding, propertyKind: definitions.count == 1 ? definitions[0].kind : nil)
            mapped.append(projection)
            if let target = projection?.target {
                if let slot = claims.index(forKey: target) {
                    claims.values[slot].duplicate = true
                } else {
                    claims[target] = (index, false)
                }
            }
        }
        let conditionalBooleanDomains = conditionalBindingsByKey.compactMapValues { bindings in
            Self.conditionalBooleanDomain(bindings: bindings, definitions: propertiesByKey[bindings[0].reference.key] ?? [])
        }
        var definitions: [SceneDynamicTargetDefinition] = []
        var instructions: [ScenePropertyBindingInstruction] = []

        for (binding, projection) in zip(sortedBindings, mapped) {
            if case let .cameraPathZoom(id) = binding.target, id != cameraInputLayerID {
                rebuildRequiredKeys.insert(binding.reference.key)
                diagnostics.append(Self.compileDiagnostic(code: .unsupportedTarget,
                    binding: binding, target: nil, message: String(localized: "The zoom binding has no unique valid default 2D camera.")))
                continue
            }
            let propertyDefinitions = propertiesByKey[binding.reference.key] ?? []
            let propertyKind = propertyDefinitions.count == 1
                ? propertyDefinitions[0].kind
                : nil
            guard let mapped = projection else {
                rebuildRequiredKeys.insert(binding.reference.key)
                diagnostics.append(Self.compileDiagnostic(
                    code: .unsupportedTarget,
                    binding: binding,
                    target: nil,
                    message: Self.unsupportedMessage(binding.target)
                ))
                continue
            }

            let admitsConditionalBoolean = binding.target.acceptsConditionalBoolean
                && conditionalBooleanDomains[binding.reference.key] != nil
            var isValid = true
            var validatedProjectDefault: SceneDynamicValue?
            if binding.reference.isConditional, !admitsConditionalBoolean {
                isValid = false
                diagnostics.append(Self.compileDiagnostic(
                    code: .conditionalBinding,
                    binding: binding,
                    target: mapped.target,
                    message: String(localized: "The conditional binding doesn’t form a valid Boolean combo selection group.")
                ))
            }
            switch propertyDefinitions.count {
            case 0:
                isValid = false
                diagnostics.append(Self.compileDiagnostic(
                    code: .missingPropertyDefinition,
                    binding: binding,
                    target: mapped.target,
                    message: String(localized: "The property referenced by the binding is undefined.")
                ))
            case 1:
                break
            default:
                isValid = false
                diagnostics.append(Self.compileDiagnostic(
                    code: .duplicatePropertyDefinition,
                    binding: binding,
                    target: mapped.target,
                    message: String(localized: "The property referenced by the binding isn't uniquely defined.")
                ))
            }
            if let property = propertyDefinitions.first, propertyDefinitions.count == 1 {
                if property.kind != mapped.propertyKind {
                    isValid = false
                    diagnostics.append(Self.compileDiagnostic(
                        code: .propertyKindMismatch,
                        binding: binding,
                        target: mapped.target,
                        message: String(localized: "Property kind doesn’t match the binding target.")
                    ))
                } else if let defaultValue = property.defaultValue {
                    let defaultValidation: Result<SceneDynamicValue?, ScenePropertyBindingProgram.ValueError> =
                        binding.reference.isConditional
                        && admitsConditionalBoolean
                        ? Self.validateConditionalValue(
                            defaultValue,
                            condition: binding.reference.condition,
                            propertyKind: property.kind
                        ).map { nil }
                        : ScenePropertyBindingProgram.convert(
                            defaultValue,
                            for: mapped.target,
                            as: mapped.valueType
                        ).map(Optional.some)
                    switch defaultValidation {
                    case let .success(value): validatedProjectDefault = value
                    case let .failure(error):
                        isValid = false
                        diagnostics.append(Self.compileDiagnostic(
                            code: Self.propertyDefaultCode(error),
                            binding: binding,
                            target: mapped.target,
                            message: Self.propertyDefaultMessage(error)
                        ))
                    }
                } else {
                    isValid = false
                    rebuildRequiredKeys.insert(binding.reference.key)
                    diagnostics.append(Self.compileDiagnostic(
                        code: .missingPropertyDefault,
                        binding: binding,
                        target: mapped.target,
                        message: String(localized: "The property referenced by the binding has no default value.")
                    ))
                }
            }
            let seed: Result<SceneDynamicValue, ScenePropertyBindingProgram.ValueError>
            if let fallback = binding.fallbackValue {
                // The VM input retains its independently typed authored fallback.
                let inputFallback: SceneUserPropertyValue
                switch (binding.target, propertyKind, fallback) {
                case let (.shaderValue(_, _, index, name, path?), .slider, .string(pair))
                    where Self.scalarShaderFallback(pair) == nil
                        && (try? ScenePropertyBindingProgram.parseNumericVector(pair, componentCount: 2).get()) != nil
                        && linkedSlider(path, index, name):
                    // A linked two-component editor can retain different authored
                    // endpoints. The slider's seed comes from the project.
                    inputFallback = propertyDefinitions.first?.defaultValue ?? fallback
                case (.scriptProperty, .color, .number), (.scriptProperty, .slider, .bool):
                    inputFallback = propertyDefinitions.first?.defaultValue ?? fallback
                default:
                    inputFallback = fallback
                }
                seed = Self.convertAuthoredFallback(inputFallback, target: binding.target, as: mapped.valueType)
            } else if isValid, case .materialShaderValue = binding.target,
                      let validatedProjectDefault {
                // A direct usershadervalues entry supplies only the property identity.
                seed = .success(validatedProjectDefault)
            } else if isValid, binding.hasUnspecifiedEffectSeed == true,
                      case .effectConstant = mapped.target,
                      mapped.propertyKind == .slider, mapped.valueType == .scalar,
                      let validatedProjectDefault {
                seed = .success(validatedProjectDefault)
            } else {
                rebuildRequiredKeys.insert(binding.reference.key)
                diagnostics.append(Self.compileDiagnostic(
                    code: .missingAuthoredValue,
                    binding: binding,
                    target: mapped.target,
                    message: String(localized: "The binding has no usable authored fallback.")
                ))
                continue
            }
            let authoredValue: SceneDynamicValue
            switch seed {
            case let .success(value):
                authoredValue = value
            case let .failure(error):
                rebuildRequiredKeys.insert(binding.reference.key)
                diagnostics.append(Self.compileDiagnostic(
                    code: Self.authoredCode(error),
                    binding: binding,
                    target: mapped.target,
                    message: Self.authoredMessage(error)
                ))
                continue
            }
            guard claims[mapped.target]?.duplicate == false else {
                rebuildRequiredKeys.insert(binding.reference.key)
                continue
            }
            if case .cameraPathZoom = binding.target {
                guard let range = Self.userPropertyNumericRange(propertyDefinitions.first,
                    propertyKind: mapped.propertyKind, valueType: mapped.valueType),
                      range.lowerBound >= 0.01, range.upperBound <= 100,
                      case let .scalar(zoom) = authoredValue,
                      (0.01...100).contains(zoom) else {
                    rebuildRequiredKeys.insert(binding.reference.key)
                    diagnostics.append(Self.compileDiagnostic(code: .unsupportedTarget,
                        binding: binding, target: mapped.target,
                        message: String(localized: "2D camera zoom requires a finite 0.01…100 Slider range and an authored fallback.")))
                    continue
                }
            }
            if case .text(_, .maxWidth) = mapped.target {
                // Match the existing dynamic raster width contract. A zero
                // width means unlimited in static text; do not turn it into
                // the dynamic consumer's minimum-width clamp during migration.
                guard let range = Self.userPropertyNumericRange(
                    propertyDefinitions.first, propertyKind: mapped.propertyKind,
                    valueType: mapped.valueType
                ), range.lowerBound >= 1, range.upperBound <= 16_384,
                      case let .scalar(width) = authoredValue,
                      (1...16_384).contains(width),
                      case let .number(defaultWidth)? = propertyDefinitions.first?.defaultValue,
                      range.contains(defaultWidth) else {
                    rebuildRequiredKeys.insert(binding.reference.key)
                    diagnostics.append(Self.compileDiagnostic(
                        code: .unsupportedTarget, binding: binding, target: mapped.target,
                        message: String(localized: "Dynamic text width requires a finite 1…16384 slider range and an authored fallback.")
                    ))
                    continue
                }
            }
            definitions.append(.init(
                target: mapped.target,
                valueType: mapped.valueType,
                authoredValue: authoredValue,
                userPropertyNumericRange: Self.userPropertyNumericRange(
                    propertyDefinitions.first,
                    propertyKind: mapped.propertyKind,
                    valueType: mapped.valueType
                )
            ))
            guard isValid else {
                if case .scriptedLayerTransform = binding.target { continue }
                switch mapped.target {
                case .effectConstant:
                    // This defined fallback no longer consumes startup effective values.
                    break
                default:
                    if !binding.preservesAuthoredVisibility(propertyKind: propertyKind) {
                        rebuildRequiredKeys.insert(binding.reference.key)
                    }
                }
                continue
            }
            instructions.append(.init(
                propertyKey: binding.reference.key,
                path: binding.path,
                target: mapped.target,
                valueType: mapped.valueType,
                condition: binding.reference.condition
            ))
        }

        for (target, claim) in claims where claim.duplicate {
            let binding = sortedBindings[claim.first]
            diagnostics.append(Self.compileDiagnostic(
                code: .duplicateTarget,
                binding: binding,
                target: target,
                message: String(localized: "Multiple bindings write to the same dynamic target; all were disabled.")
            ))
        }

        definitions = Self.ordered(definitions, by: Self.definitionKey)
        instructions = Self.ordered(instructions, by: Self.instructionKey)
        diagnostics = ScenePropertyBindingDiagnostic.sorted(diagnostics)
        return .init(
            program: .init(
                definitions: definitions,
                instructions: instructions,
                conditionalValueDomainsByPropertyKey:
                    conditionalBooleanDomains,
                rebuildRequiredPropertyKeys: rebuildRequiredKeys.sorted()
            ),
            diagnostics: diagnostics
        )
    }

    private nonisolated static func userPropertyNumericRange(
        _ property: SceneUserPropertyDefinition?,
        propertyKind: SceneUserPropertyKind,
        valueType: SceneDynamicValueType
    ) -> ClosedRange<Double>? {
        guard propertyKind == .slider,
              valueType == .scalar || valueType == .vector3,
              let minimum = property?.minimumValue,
              let maximum = property?.maximumValue,
              minimum.isFinite, maximum.isFinite,
              minimum <= maximum else { return nil }
        return minimum ... maximum
    }

    /// A slider remains a scalar producer even when an authored shader
    /// wrapper records the same fallback in both lanes of a float2. Preserve
    /// that producer type here; the MaterialProgram consumer owns the exact
    /// reflected scalar-to-float2 projection.
    private nonisolated static func convertAuthoredFallback(
        _ fallback: SceneUserPropertyValue,
        target: SceneUserPropertyBindingTarget,
        as valueType: SceneDynamicValueType
    ) -> Result<SceneDynamicValue, ScenePropertyBindingProgram.ValueError> {
        if case let .layerBrightness(layerID) = target {
            return ScenePropertyBindingProgram.convert(
                fallback, for: .layer(layerID: layerID, field: .brightness), as: valueType
            )
        }
        if target.isShaderValue,
           valueType == .scalar,
           case let .string(rawValue) = fallback,
           let value = scalarShaderFallback(rawValue) {
            return .success(.scalar(value))
        }
        if target.isShaderValue,
           valueType == .vector2,
           case let .string(rawValue) = fallback {
            return ScenePropertyBindingProgram.parseNumericVector(rawValue, componentCount: 2)
        }
        if case .layerScale = target, valueType == .vector3 {
            guard case let .string(rawValue) = fallback,
                  let scale = uniformVector3(rawValue) else {
                return .failure(.invalidFormat)
            }
            return .success(.vector3(scale, scale, scale))
        }
        return ScenePropertyBindingProgram.convert(fallback, as: valueType)
    }

    private nonisolated static func uniformVector3(
        _ rawValue: String
    ) -> Double? {
        let components = rawValue.split(whereSeparator: \Character.isWhitespace)
        guard components.count == 3,
              let first = Double(components[0]),
              let second = Double(components[1]),
              let third = Double(components[2]),
              first.isFinite, second.isFinite, third.isFinite,
              first.bitPattern == second.bitPattern,
              first.bitPattern == third.bitPattern else { return nil }
        return first
    }

    private nonisolated static func validateConditionalValue(
        _ value: SceneUserPropertyValue,
        condition: SceneUserPropertyValue?,
        propertyKind: SceneUserPropertyKind
    ) -> Result<Void, ScenePropertyBindingProgram.ValueError> {
        guard let condition else { return .failure(.unsupportedType) }
        switch (propertyKind, value, condition) {
        case (.combo, .string, .string):
            return .success(())
        default:
            return .failure(.typeMismatch)
        }
    }

    private nonisolated static func conditionalBooleanDomain(
        bindings: [SceneUserPropertyBinding],
        definitions: [SceneUserPropertyDefinition]
    ) -> [String]? {
        guard (1 ... 256).contains(bindings.count),
              definitions.count == 1,
              let property = definitions.first,
              property.kind == .combo,
              case let .string(defaultValue)? = property.defaultValue
        else { return nil }

        let optionValues = property.options.compactMap { option -> String? in
            guard case let .string(value) = option.value else { return nil }
            return value
        }
        let optionValueSet = Set(optionValues)
        guard !optionValues.isEmpty,
              optionValues.count == property.options.count,
              optionValueSet.count == optionValues.count,
              optionValueSet.contains(defaultValue) else { return nil }

        var targets = Set<SceneDynamicTarget>()
        for binding in bindings {
            guard binding.target.acceptsConditionalBoolean,
                  let mapped = map(binding, propertyKind: .combo),
                  mapped.valueType == .bool,
                  targets.insert(mapped.target).inserted,
                  case let .string(condition)? = binding.reference.condition,
                  optionValueSet.contains(condition),
                  case .bool? = binding.fallbackValue else {
                return nil
            }
        }
        return optionValues
    }

    private nonisolated static func bindingKey(_ binding: SceneUserPropertyBinding) -> String {
        let target = map(binding.target)?.target
        return [
            ScenePropertyBindingDiagnostic.targetKey(target),
            binding.path.description,
            binding.reference.key,
        ].joined(separator: "\u{1f}")
    }

    private nonisolated static func definitionKey(
        _ definition: SceneDynamicTargetDefinition
    ) -> String {
        ScenePropertyBindingDiagnostic.targetKey(definition.target)
    }

    nonisolated static func instructionKey(
        _ instruction: ScenePropertyBindingInstruction
    ) -> String {
        [
            ScenePropertyBindingDiagnostic.targetKey(instruction.target),
            instruction.path.description,
            instruction.propertyKey,
        ].joined(separator: "\u{1f}")
    }

}

nonisolated private extension SceneUserPropertyBindingTarget {
    nonisolated var isShaderValue: Bool {
        switch self {
        case .shaderValue, .materialShaderValue: true
        default: false
        }
    }
}

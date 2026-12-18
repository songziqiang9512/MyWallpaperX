import Foundation

extension SteamWorkshopService {
    private func resolvedWebRuntimePropertyPayload(
        for definition: SteamWorkshopWebPropertyDefinition,
        runtimeValue: SteamWorkshopWebPropertyValue,
        binding: ResolvedWebResourceBinding?,
        visibleOptions: [SteamWorkshopWebPropertyOption]
    ) -> [String: Any] {
        var payload = binding?.kind == .pathlikePreset
            ? Self.webRuntimeFallbackPropertyPayload(forKey: definition.key, value: runtimeValue)
            : Self.webRuntimePropertyPayload(for: definition, value: runtimeValue)
        if !visibleOptions.isEmpty {
            payload["options"] = Self.webRuntimeOptions(visibleOptions)
        }
        return payload
    }

    func resolvedWebRuntimePropertyPayloadJSON(
        for definition: SteamWorkshopWebPropertyDefinition,
        runtimeValue: SteamWorkshopWebPropertyValue,
        binding: ResolvedWebResourceBinding?,
        visibleOptions: [SteamWorkshopWebPropertyOption]
    ) -> String? {
        Self.encodeWebRuntimeProperties([
            definition.key: resolvedWebRuntimePropertyPayload(
                for: definition,
                runtimeValue: runtimeValue,
                binding: binding,
                visibleOptions: visibleOptions
            )
        ])
    }

    func effectiveWebPropertiesJSONString(
        for record: SteamWorkshopDownloadRecord,
        definitions: [SteamWorkshopWebPropertyDefinition]? = nil,
        valuesOverride: [String: SteamWorkshopWebPropertyValue]? = nil,
        bindingContext: WebAuthorBindingContext? = nil,
        presets: @autoclosure () -> [String: SteamWorkshopWebPropertyValue]? = nil
    ) -> String? {
        let resolvedDefinitions = definitions ?? webPropertyDefinitions(for: record)
        lazy var authoredPresets = presets() ?? Self.webPresetValues(for: record)
        let effectiveValues = valuesOverride ?? effectiveWebPropertyValues(for: record, definitions: resolvedDefinitions,
            presets: authoredPresets)
        lazy var pathlikePresetValues = bindingContext?.pathlikePresetValues
            ?? webShellResourcePathLikePresetValues(for: record, presets: authoredPresets)
        lazy var knownPathlikeKeys = bindingContext?.pathlikeKeys ?? WebAuthorBindingContext.normalizedPathlikeKeys(pathlikePresetValues)
        // Keep the values for the minimal fallback, not a separate binding
        // table. Each normal payload uses the binding while it is in scope.
        var runtimeValues = [String: SteamWorkshopWebPropertyValue](minimumCapacity: resolvedDefinitions.count)
        var normalizedProperties: [String: [String: Any]] = [:]
        lazy var conditionInputs = WebDisplayConditionInputs(values: effectiveValues, definitions: resolvedDefinitions)
        for definition in resolvedDefinitions {
            let property = resolvedWebRuntimeProperty(
                forKey: definition.key, definition: definition,
                rawValue: effectiveValues[definition.key] ?? definition.defaultValue,
                record: record, bindingContext: bindingContext, knownPathlikeKeys: knownPathlikeKeys
            )
            let previousValue = runtimeValues.updateValue(property.value, forKey: definition.key)
            precondition(previousValue == nil, "Duplicate author property key")
            if definition.kind != .label && definition.kind != .group {
                normalizedProperties[definition.key] = resolvedWebRuntimePropertyPayload(
                    for: definition, runtimeValue: property.value, binding: property.binding,
                    visibleOptions: visibleWebPropertyOptions(for: definition, inputs: conditionInputs)
                )
            }
        }

        for (key, presetValue) in pathlikePresetValues where runtimeValues[key] == nil {
            let rawValue = effectiveValues[key] ?? presetValue
            let binding = resolvedWebResourceBinding(
                forKey: key, definition: nil, rawValue: rawValue, record: record,
                bindingContext: bindingContext, knownPathlikeKeys: knownPathlikeKeys
            )
            let value = binding.flatMap { $0.resolvedPath }.map(SteamWorkshopWebPropertyValue.string) ?? rawValue
            runtimeValues[key] = value
            normalizedProperties[key] = Self.webRuntimeFallbackPropertyPayload(forKey: key, value: value)
        }

        if !normalizedProperties.isEmpty, let json = Self.encodeWebRuntimeProperties(normalizedProperties) {
            return json
        }
        return Self.webRuntimePropertyPayloadJSON(definitions: [], values: runtimeValues)
    }

    private static func encodeWebRuntimeProperties(_ payload: [String: [String: Any]]) -> String? {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func webRuntimeOptions(_ options: [SteamWorkshopWebPropertyOption]) -> [[String: Any]] {
        options.map { ["label": $0.label, "value": webRuntimeJSONValue(from: $0.value)] }
    }

    private static func webRuntimeFallbackPropertyPayload(
        forKey key: String,
        value: SteamWorkshopWebPropertyValue
    ) -> [String: Any] {
        let rawPath = value.stringValue ?? ""
        var payload: [String: Any] = [
            "type": "text",
            "value": webRuntimeJSONValue(from: value)
        ]

        guard let semantic = fallbackResourceSemantic(forKey: key, rawPath: rawPath) else {
            return payload
        }

        switch semantic {
        case .directory:
            payload["type"] = "directory"
        case let .file(fileType):
            payload["type"] = "file"
            if let fileType {
                payload["filetype"] = fileType
            }
        }

        return payload
    }

    static func webRuntimePropertyPayloadJSON(
        definitions: [SteamWorkshopWebPropertyDefinition],
        values: [String: SteamWorkshopWebPropertyValue],
        visibleOptionsByKey: [String: [SteamWorkshopWebPropertyOption]] = [:]
    ) -> String? {
        // Unlike resolved payloads, the fallback includes an explicit empty options array.
        var payload: [String: [String: Any]] = [:]
        for definition in definitions where payload[definition.key] == nil {
            let key = definition.key
            var entry = webRuntimePropertyPayload(for: definition, value: values[key] ?? definition.defaultValue)
            entry["options"] = webRuntimeOptions(visibleOptionsByKey[key] ?? [])
            payload[key] = entry
        }
        for (key, value) in values where payload[key] == nil {
            payload[key] = [
                "type": "text",
                "value": webRuntimeJSONValue(from: value),
                "options": webRuntimeOptions(visibleOptionsByKey[key] ?? [])
            ]
        }
        return encodeWebRuntimeProperties(payload)
    }

    private static func webRuntimePropertyPayload(
        for definition: SteamWorkshopWebPropertyDefinition,
        value: SteamWorkshopWebPropertyValue
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "type": definition.runtimeType,
            "value": webRuntimeJSONValue(from: value)
        ]
        if definition.kind == .combo, let option = definition.options.first(where: { $0.value == value }) {
            payload["text"] = option.label
        }
        if let minimumValue = definition.minimumValue {
            payload["min"] = minimumValue
        }
        if let maximumValue = definition.maximumValue {
            payload["max"] = maximumValue
        }
        if let fractionalPrecision = effectiveWebSliderPrecision(for: definition) {
            payload["precision"] = fractionalPrecision
        }
        if definition.kind == .slider {
            payload["fraction"] = definition.allowsFractionalValues
        }
        if let directoryMode = definition.directoryMode {
            payload["mode"] = directoryMode
        }
        if let fileType = definition.fileType {
            payload["filetype"] = fileType
        }
        return payload
    }

    private static func webRuntimeJSONValue(from value: SteamWorkshopWebPropertyValue) -> Any {
        switch value {
        case let .string(string):
            return string
        case let .number(number):
            return number
        case let .bool(bool):
            return bool
        }
    }
}

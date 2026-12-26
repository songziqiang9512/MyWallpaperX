import CoreFoundation
import Foundation

extension SteamWorkshopService {
    nonisolated static func inferWebPropertyKind(
        key: String,
        rawTitle: String?,
        value: Any?
    ) -> SteamWorkshopWebPropertyKind {
        if value is Bool { return .toggle }
        if value is NSNumber { return .slider }
        let label = "\(key) \(rawTitle ?? "")".lowercased()
        if label.contains("color") || label.contains("colour") { return .color }
        if label.contains("file") { return .file }
        if label.contains("folder") || label.contains("directory") { return .directory }
        return .text
    }

    nonisolated static func webPropertyValue(from rawValue: Any?) -> SteamWorkshopWebPropertyValue? {
        switch rawValue {
        case let value as String:
            return .string(value)
        case let value as NSString:
            return .string(value as String)
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                return .bool(value.boolValue)
            }
            return .number(value.doubleValue)
        case let value as Bool:
            return .bool(value)
        default:
            return nil
        }
    }

    nonisolated static func webPropertyTitle(key: String, rawTitle: String?) -> String {
        if let rawTitle {
            // Plain author text needs just one trim. Rich author titles still
            // pass through the same two normalization steps.
            let normalized: String
            if !rawTitle.unicodeScalars.contains(where: {
                $0.value == 0x3c || $0.value == 0x26 || CharacterSet.newlines.contains($0)
            }) {
                if let title = trimmedNonEmptyString(rawTitle) { return title }
                normalized = ""
            } else {
                normalized = normalizedWebDisplayText(rawTitle)
            }
            if !normalized.isEmpty { return normalizedWebPropertyTitleText(normalized) }
        }
        let spaced = key.replacingOccurrences(of: "_", with: " ")
        return spaced.isEmpty ? key : normalizedWebPropertyTitleText(spaced.capitalized)
    }

    nonisolated static func webPropertyNumber(from rawValue: Any?) -> Double? {
        switch rawValue {
        case let value as Double:
            return value
        case let value as Float:
            return Double(value)
        case let value as Int:
            return Double(value)
        case let value as NSNumber:
            return value.doubleValue
        case let value as String:
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    nonisolated static func webPropertyPrecision(from rawValue: Any?) -> Int? {
        switch rawValue {
        case let value as Int:
            return value
        case let value as NSNumber:
            return value.intValue
        case let value as String:
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    static func effectiveWebSliderPrecision(for definition: SteamWorkshopWebPropertyDefinition) -> Int? {
        guard definition.kind == .slider,
              definition.allowsFractionalValues else {
            return nil
        }
        return definition.fractionalPrecision ?? 2
    }

    nonisolated static func webPropertyBool(from rawValue: Any?) -> Bool? {
        switch rawValue {
        case let value as Bool:
            return value
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                return value.boolValue
            }
            return value.intValue != 0
        case let value as String:
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch normalized {
            case "1", "true", "yes", "on":
                return true
            case "0", "false", "no", "off":
                return false
            default:
                return nil
            }
        default:
            return nil
        }
    }

    nonisolated static func webObjectOptionRows(_ rawValue: Any?) -> [[String: Any]]? {
        rawValue as? [[String: Any]]
    }

    nonisolated static func webObjectOptionInputs(
        _ row: [String: Any]
    ) -> (value: SteamWorkshopWebPropertyValue, condition: String?)? {
        guard let value = webPropertyValue(from: row["value"]) else { return nil }
        return (value, trimmedNonEmptyString(row["condition"] as? String))
    }

    nonisolated static func webPropertyOptions(
        from rawValue: Any?,
        authoredResolver: WorkshopPropertyDisplayResolver,
        displayResolver: WorkshopPropertyDisplayResolver
    ) -> [SteamWorkshopWebPropertyOption] {
        if let array = webObjectOptionRows(rawValue) {
            return array.compactMap { option in
                guard let inputs = webObjectOptionInputs(option) else { return nil }
                let label = (option["label"] as? String) ?? (option["text"] as? String) ?? "\(inputs.value)"
                return webPropertyOption(label: label, value: inputs.value, condition: inputs.condition, authoredResolver: authoredResolver, resolver: displayResolver)
            }
        }
        if let dictionary = rawValue as? [String: Any] {
            return dictionary.compactMap { key, value in
                guard let normalized = webPropertyValue(from: value) else { return nil }
                return webPropertyOption(label: key, value: normalized, condition: nil, authoredResolver: authoredResolver, resolver: displayResolver)
            }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
        if let array = rawValue as? [String] {
            return array.map { webPropertyOption(label: $0, value: .string($0), condition: nil, authoredResolver: authoredResolver, resolver: displayResolver) }
        }
        return []
    }

    private nonisolated static func webPropertyOption(label: String, value: SteamWorkshopWebPropertyValue,
        condition: String?, authoredResolver: WorkshopPropertyDisplayResolver, resolver: WorkshopPropertyDisplayResolver) -> SteamWorkshopWebPropertyOption {
        var author = authoredResolver.string(label)
        var visible = resolver.string(label)
        // An ordinary literal needs identical trimming for author conditions
        // and for the panel. Rich markup or differing text keeps both paths.
        let commonPlain = author.withUTF8 { source -> Bool in
            var previousWasSpace = false
            for byte in source {
                switch byte {
                case 0..<0x20, 0x26, 0x3c, 0x7f...0xff: return false
                case 0x20:
                    if previousWasSpace { return false }
                    previousWasSpace = true
                default: previousWasSpace = false
                }
            }
            return visible.withUTF8 { other in
                source.elementsEqual(other)
            }
        }
        if commonPlain {
            let normalized = author.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(label: normalized, value: value, displayCondition: condition, displayLabel: normalized)
        }
        var option = SteamWorkshopWebPropertyOption(label: normalizedWebDisplayText(author),
            value: value, displayCondition: condition)
        option.displayLabel = WorkshopPropertyDisplayResolver.plainText(visible) ?? ""
        return option
    }
}

import CoreFoundation
import Foundation

/// Loss-preserving inputs needed by lit material programs for authored
/// directional lights. Dynamic wrappers contribute their authored fallback;
/// the live typed-input owner can replace it without changing this shape.
nonisolated enum SceneShadowCastIntent: String, Codable, Equatable {
    case omitted, enabled, disabled, invalid

    nonisolated static func parse(_ raw: Any?) -> Self {
        guard let raw else { return .omitted }
        let value = (raw as? [String: Any])?["value"] ?? raw
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return .invalid }
        return number.boolValue ? .enabled : .disabled
    }

    var modelCastsShadow: Bool { self == .omitted || self == .enabled }
}

nonisolated struct SceneDirectionalLightDefinition: Codable, Equatable {
    let colorRGB: [Float]?
    let intensity: Float?
    var shadowCastIntent: SceneShadowCastIntent? = nil

    nonisolated static func parse(
        _ root: [String: Any]
    ) -> SceneDirectionalLightDefinition? {
        guard let kind = root["light"] as? String,
              kind.localizedLowercase == "ldirectional" else {
            return nil
        }
        return SceneDirectionalLightDefinition(
            colorRGB: SceneAuthoredNumericInput.lightVector(root["color"]),
            intensity: SceneAuthoredNumericInput.lightNumber(root["intensity"]),
            shadowCastIntent: .parse(root["castshadow"])
        )
    }
}

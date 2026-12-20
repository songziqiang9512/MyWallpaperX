import Foundation

/// Parsed 2D projection inputs for authored `lspot` objects.
///
/// Parsing preserves incomplete declarations; the rendering plan owns strict
/// admission so malformed or unsupported lights remain fail-closed.
nonisolated struct SceneSpotLightDefinition: Codable, Equatable {
    let kind: String
    let colorRGB: [Float]?
    let intensity: Float?
    let radius: Float?
    let innerConeDegrees: Float?
    let outerConeDegrees: Float?
    let density: Float?
    let exponent: Float?
    let volumetricsExponent: Float?
    let castsVolumetrics: Bool?
    let castsShadow: Bool?
    let isSolid: Bool?

    nonisolated static func parse(_ root: [String: Any]) -> SceneSpotLightDefinition? {
        guard let rawKind = root["light"] as? String else { return nil }
        let kind = rawKind.lowercased()
        guard kind == "lspot" else { return nil }
        return SceneSpotLightDefinition(
            kind: kind,
            colorRGB: SceneAuthoredNumericInput.lightVector(root["color"]),
            intensity: SceneAuthoredNumericInput.lightNumber(root["intensity"]),
            radius: SceneAuthoredNumericInput.lightNumber(root["radius"]),
            innerConeDegrees: SceneAuthoredNumericInput.lightNumber(root["innercone"]),
            outerConeDegrees: SceneAuthoredNumericInput.lightNumber(root["outercone"]),
            density: SceneAuthoredNumericInput.lightNumber(root["density"]),
            exponent: SceneAuthoredNumericInput.lightNumber(root["exponent"]).flatMap { $0 >= 0 ? $0 : nil },
            volumetricsExponent: SceneAuthoredNumericInput.lightNumber(root["volumetricsexponent"]),
            castsVolumetrics: SceneAuthoredNumericInput.lightValue(root["castvolumetrics"]) as? Bool,
            castsShadow: {
                switch SceneShadowCastIntent.parse(root["castshadow"]) {
                case .enabled: true
                case .disabled: false
                case .omitted, .invalid: nil
                }
            }(),
            isSolid: SceneAuthoredNumericInput.lightValue(root["solid"]) as? Bool
        )
    }
}

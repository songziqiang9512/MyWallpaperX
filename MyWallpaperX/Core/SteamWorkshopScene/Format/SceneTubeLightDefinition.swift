import Foundation

nonisolated struct SceneTubeLightDefinition: Codable, Equatable {
    let controlPoint: SIMD3<Float>
    let colorRGB: [Float]?
    let intensity: Float?
    let radius: Float?
    var exponent: Float? = nil

    nonisolated static func parse(_ root: [String: Any]) -> Self? {
        guard let kind = root["light"] as? String,
              kind.localizedLowercase == "ltube",
              let endpoint = SceneAuthoredNumericInput.lightVector(root["controlpoint"]) else { return nil }
        return Self(
            controlPoint: SIMD3(endpoint[0], endpoint[1], endpoint[2]),
            colorRGB: SceneAuthoredNumericInput.lightVector(root["color"]),
            intensity: SceneAuthoredNumericInput.lightNumber(root["intensity"]),
            radius: SceneAuthoredNumericInput.lightNumber(root["radius"]),
            exponent: SceneAuthoredNumericInput.lightNumber(root["exponent"]).flatMap { $0 >= 0 ? $0 : nil }
        )
    }
}

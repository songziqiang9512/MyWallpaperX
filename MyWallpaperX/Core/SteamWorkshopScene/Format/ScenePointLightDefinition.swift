import Foundation

/// Loss-preserving point-light inputs consumed by the shared frame lighting
/// snapshot. `lpoint` and `point` parse identically here; consumers split by
/// kind (official: `lpoint` lights static models, `point` lights 2D lit
/// images only — own-fixture black-box, 2026-10-06).
nonisolated struct ScenePointLightDefinition: Codable, Equatable {
    nonisolated struct Volume: Codable, Equatable, Sendable {
        let density: Float
        let exponent: Float
    }

    let kind: String
    let colorRGB: [Float]?
    let intensity: Float?
    let radius: Float?
    let castsVolumetrics: Bool?
    let castsShadow: Bool?
    let isSolid: Bool?
    var exponent: Float? = nil
    var volume: Volume? = nil

    nonisolated var illuminatesStaticModels: Bool { kind != "point" }

    nonisolated func volumeContribution(withoutOccluders: Bool = false) -> Volume? {
        guard kind == "lpoint", castsVolumetrics == true, withoutOccluders || castsShadow != true,
              let volume, volume.density > 0 else { return nil }
        return volume
    }

    nonisolated static func parse(
        _ root: [String: Any]
    ) -> ScenePointLightDefinition? {
        guard let rawKind = root["light"] as? String else { return nil }
        let kind = rawKind.localizedLowercase
        guard kind == "lpoint" || kind == "point" else { return nil }
        let shadow = SceneShadowCastIntent.parse(root["castshadow"])
        let volume: Volume?
        if let density = SceneAuthoredNumericInput.lightNumber(root["density"]), density >= 0,
           let exponent = SceneAuthoredNumericInput.lightNumber(root["volumetricsexponent"]), exponent >= 0 {
            volume = Volume(density: density, exponent: exponent)
        } else {
            volume = nil
        }
        return ScenePointLightDefinition(
            kind: kind,
            colorRGB: SceneAuthoredNumericInput.lightVector(root["color"]),
            intensity: SceneAuthoredNumericInput.lightNumber(root["intensity"]),
            radius: SceneAuthoredNumericInput.lightNumber(root["radius"]),
            castsVolumetrics: SceneAuthoredNumericInput.lightValue(root["castvolumetrics"]) as? Bool,
            castsShadow: shadow == .enabled ? true : shadow == .disabled ? false : nil,
            isSolid: SceneAuthoredNumericInput.lightValue(root["solid"]) as? Bool,
            exponent: SceneAuthoredNumericInput.lightNumber(root["exponent"]).flatMap { $0 >= 0 ? $0 : nil },
            volume: volume
        )
    }
}

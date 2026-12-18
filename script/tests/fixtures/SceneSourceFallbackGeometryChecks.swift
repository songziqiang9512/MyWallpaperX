import Metal
import simd

@main enum SceneSourceFallbackGeometryChecks {
    typealias Plan = SceneLayerSourcePassthroughPlan
    typealias Effect = SceneRenderDescriptor.EffectDescriptor

    static func p(_ index: Int = 0, _ slots: [String?] = [], _ paths: [String] = [],
                  _ combos: [String: Int] = [:], _ userInputs: [SceneEffectTextureInput?] = []) -> Effect.PassDescriptor {
        .init(id: nil, passIndex: index, texturePaths: paths, textureSlots: slots,
              userTextureInputs: userInputs, combos: combos, constantShaderValues: [:], constantShaderValueKeys: [])
    }

    static func e(_ file: String, _ passes: [Effect.PassDescriptor] = [],
                  visible: Bool? = nil) -> Effect {
        .init(id: "fixture", effectID: nil, name: nil, file: file, visible: visible, passes: passes)
    }

    static func verifyCoverage() {
        let pulse = "EffEcts\\PULSE\\effect.json"
        let wave = "effects/waterwaves/effect.json"
        let blur = "effects/blur/effect.json"
        let validPulse = e(pulse, [p(0, [nil, "Util\\noise", nil], ["util/noise"], ["audioProcessing": 3])])
        let alphaPulse = e(pulse, [p(0, [nil, "util/noise"], ["util/noise"], ["pulsealpha": 1])])
        let maskedBlur = e(blur, [p(), p(), p(), p(3, [nil, "mask"])])
        let expected: [([Effect], Bool)] = [
            ([], false), ([validPulse], false), ([alphaPulse], true),
            ([validPulse, maskedBlur], true), ([validPulse, e(blur, [p(), p(), p(), p(3, [nil, ""])])], false),
            ([e(pulse, alphaPulse.passes, visible: false), e(blur, maskedBlur.passes, visible: false)], false),
            ([e(pulse, [p(0, [nil, "util/noise"], ["util/noise", "extra"])])], true),
            ([e(pulse, [p(0, [nil, "util/noise"], ["UTIL/noise"], ["PulseColor": 1, "PULSECOLOR": 1])])], true),
            ([e(wave, [p(0, [nil, "M"], ["m"], ["dualwaves": 0])])], false),
            ([e(wave, [p(0, [nil, "M"], ["m"], ["dualwaves": 0, "DUALWAVES": 0])])], true),
            ([e(wave, [p(0, [nil, "M"], ["m"], ["Perspective": 1])])], true),
            ([e(wave, [p(0, [nil, "M"], ["m"], [:], [nil])])], true),
            ([e(pulse, [p(0, [nil, "util/noise"], ["util/noise"], [:], [.init(value: "mask")])])], true),
            ([e("effects/community/waterwaves/effect.json", [p()])], true),
            ([e("effects//waterwaves/effect.json"), e("effects/../waterwaves/effect.json")], false),
            ([e("effects/waterwaves/effect.json\u{301}")], false),
        ]
        for (index, item) in expected.enumerated() {
            precondition(Plan.blocksSourceCoverage(forVisibleEffects: item.0) == item.1,
                         "authored coverage case \(index)")
        }
    }

    static func verifyGeometry() {
        let inside = Plan.projectedGeometry(for: matrix_identity_float4x4)!
        precondition(inside.ndcVertices == inside.clippedNDCVertices && inside.clippedArea == 1)
        precondition(!inside.cutsPixelCoverage(width: 100, height: 80))
        var clipped = matrix_identity_float4x4
        clipped.columns.3.x = 0.625
        let across = Plan.projectedGeometry(for: clipped)!
        precondition(across.ndcVertices.contains { $0.x > 1 })
        precondition(across.clippedNDCVertices.allSatisfy { $0.x <= 1 })
        precondition(across.clippedArea == 0.875)
        precondition(across.cutsPixelCoverage(width: 100, height: 80))
        let region = across.pixelRegion(width: 100, height: 80)!
        precondition(region.origin.x == 55 && region.origin.y == 19)
        precondition(region.size.width == 45 && region.size.height == 42)
        var outside = clipped
        outside.columns.3.x = 2
        precondition(Plan.projectedGeometry(for: outside) == nil)
        var needle = clipped
        needle.columns.0 = .zero
        precondition(Plan.projectedGeometry(for: needle) == nil)
        var invalidDepth = matrix_identity_float4x4
        invalidDepth.columns.3.z = -Float.ulpOfOne
        precondition(Plan.projectedGeometry(for: invalidDepth) == nil)
        invalidDepth.columns.3.z = .infinity
        precondition(Plan.projectedGeometry(for: invalidDepth) == nil)
        var atBoundary = matrix_identity_float4x4
        atBoundary.columns.3.x = 0.5
        let boundary = Plan.projectedGeometry(for: atBoundary)!
        precondition(boundary.ndcVertices == boundary.clippedNDCVertices && boundary.clippedArea == 1)
    }

    static func main() {
        verifyCoverage()
        verifyGeometry()
        print("source-fallback coverage and projection: OK")
    }
}

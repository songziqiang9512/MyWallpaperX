@main
enum Harness {
    static func main() throws {
        var result = namedUtilityResults()
        result.merge(programProviderResults()) { _, value in value }
        result.merge(multiProviderResults()) { _, value in value }
        result.merge(xRayResults()) { _, value in value }
        result.merge(imageBlendResults()) { _, value in value }
        result["baseMaterialNamedSource"] = baseMaterialNamedSourceChecks()
        result["authoredReadyOrder"] = authoredReadyOrderChecks()
        result["authoredSlotOrder"] = authoredSlotOrderChecks()
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}

extension Harness {
    static func authoredSlotOrderChecks() -> [String: Bool] {
        typealias Plan = SceneDependencyRenderPlan
        let passes: [SceneRenderDescriptor.EffectDescriptor.PassDescriptor] = [
            .init(passIndex: 7, texturePaths: [], textureSlots: [nil, nil],
                  userTextureInputs: [], combos: [:], constantShaderValues: [:]),
            .init(passIndex: 2, texturePaths: [], textureSlots: [nil],
                  userTextureInputs: [], combos: [:], constantShaderValues: [:]),
            .init(passIndex: 7, texturePaths: [], textureSlots: [nil, nil],
                  userTextureInputs: [], combos: [:], constantShaderValues: [:]),
        ]
        let effects: [SceneRenderDescriptor.EffectDescriptor] = [
            .init(id: "z", file: "", visible: false, passes: passes),
            .init(id: "a", file: "", visible: true, passes: passes),
        ]
        let value = SceneRenderDescriptor.Layer(
            id: 100, contentKind: "image", utilityLayer: nil, dependencyLayerIDs: [],
            childLayerIDs: [], visible: true, effects: effects
        )
        func reference(_ effectID: String, _ pass: Int, _ slot: Int, _ provider: Int) -> Plan.Reference {
            .init(consumerLayerID: value.id, providerLayerID: provider,
                  slot: .init(effectID: effectID, passIndex: pass, slotIndex: slot), variant: .primary)
        }
        let first = reference("z", 7, 1, 40)
        let same = reference("z", 7, 1, 50)
        let second = reference("z", 2, 0, 60)
        let third = reference("a", 7, 0, 70)
        let missing = reference("a", 2, 1, 80)
        let unordered = [third, same, first, second, same]
        return [
            "retainsAuthorPositionsAndSameSlotInputOrder":
                Plan.authoredReferenceOrder(for: value, references: unordered) == [same, first, same, second, third],
            "unknownSlotKeepsRejection":
                Plan.authoredReferenceOrder(for: value, references: unordered + [missing]) == nil,
            "emptyInputIsEmpty":
                Plan.authoredReferenceOrder(for: value, references: []) == [],
        ]
    }
}

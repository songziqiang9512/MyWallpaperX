import Foundation

nonisolated struct SceneResolvedMaterialNode {
    nonisolated enum TextureProvenance: String, Codable, Hashable, Sendable {
        case material
        case instance
        case userTexture
        case explicitBinding
    }

    nonisolated enum TextureSource {
        case asset(String)
        case userTexture(SceneEffectTextureInput)
        case graph(SceneAuthoredEffectRenderPlan.TextureIdentity)
    }

    nonisolated struct TextureCandidate {
        let source: TextureSource
        let provenance: TextureProvenance
    }

    nonisolated struct TextureSlot {
        let index: Int
        let candidates: [TextureCandidate]

        var source: TextureSource { candidates[candidates.count - 1].source }
        var provenance: TextureProvenance { candidates[candidates.count - 1].provenance }
    }

    nonisolated struct RenderState: Hashable, Sendable {
        let blending: String?
        let depthTest: String?
        let depthWrite: String?
        let cullMode: String?
        let alphaWriting: String?
    }

    let nodeIndex: Int
    let shaderPath: String
    let textureSlots: [TextureSlot?]
    let combos: [String: Int]
    let constants: [String: SceneDocument.ShaderValue]
    let userShaderValues: [String: String]
    let renderState: RenderState
}

nonisolated struct SceneAuthoredMaterialResolution {
    let node: SceneResolvedMaterialNode?
    let issues: [String]

    var isResolved: Bool { node != nil && issues.isEmpty }
}

nonisolated enum SceneAuthoredMaterialResolver {
    typealias Graph = SceneAuthoredEffectRenderPlan

    nonisolated private struct InstanceOverlay {
        let textureSlots: [String?]
        let userTextureInputs: [SceneEffectTextureInput?]
        let combos: [String: Int]
        let constantShaderValues: [String: SceneDocument.ShaderValue]

        static let empty = Self(
            textureSlots: [],
            userTextureInputs: [],
            combos: [:],
            constantShaderValues: [:]
        )
    }

    /// The cold catalog may resolve many passes against the same descriptor.
    /// Preserve ordered first-layer matching and all material-ID collisions.
    nonisolated struct PreparedInputs {
        fileprivate let layer: (Int) -> SceneRenderDescriptor.Layer?
        fileprivate let matchingMaterials: (String) -> [SceneRenderDescriptor.MaterialPassDescriptor]

        init(_ descriptor: SceneRenderDescriptor, passCount: Int = 1) {
            // A single lookup or small descriptor does less work by scanning.
            if passCount > 16, descriptor.materialPasses.count > 64 {
                let byID = Dictionary(descriptor.layers.lazy.map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first })
                let materialGroups = Dictionary(grouping: descriptor.materialPasses, by: \.id)
                layer = { byID[$0] }
                matchingMaterials = { materialGroups[$0] ?? [] }
            } else {
                let layers = descriptor.layers
                let materials = descriptor.materialPasses
                layer = { id in layers.first { $0.id == id } }
                matchingMaterials = { id in materials.filter { $0.id == id } }
            }
        }
    }

    nonisolated static func resolve(
        node: Graph.Node,
        graph: Graph,
        prepared: PreparedInputs
    ) -> SceneAuthoredMaterialResolution {
        guard node.kind == .material else {
            return .init(node: nil, issues: ["Node is not a material pass."])
        }
        guard let materialID = node.materialPassID else {
            return .init(node: nil, issues: ["Material pass identity is missing."])
        }
        let materialMatches = prepared.matchingMaterials(materialID)
        guard materialMatches.count == 1, let material = materialMatches.first else {
            return .init(
                node: nil,
                issues: ["Expected one material pass for \(materialID), found \(materialMatches.count)."]
            )
        }
        guard normalized(material.materialPath) == normalized(node.materialPath ?? "") else {
            return .init(node: nil, issues: ["Material path does not match the graph node."])
        }
        guard let instance = instanceOverlay(for: node, graph: graph,
            layer: prepared.layer(graph.layerID)) else {
            return .init(node: nil, issues: ["Effect instance pass does not match the graph ordinal."])
        }
        return resolve(
            material: material,
            nodeIndex: node.nodeIndex,
            instance: instance,
            bindings: node.bindings
        )
    }

    /// A source pass has no authored effect or graph bindings. The caller
    /// admits its model/material identity and rejects unsupported instances.
    nonisolated static func resolveSourceMaterial(
        material: SceneRenderDescriptor.MaterialPassDescriptor,
        directUserShaderValues: [String: String]? = nil
    ) -> SceneAuthoredMaterialResolution {
        resolve(material: material, nodeIndex: 0, instance: .empty, bindings: [],
                directUserShaderValues: directUserShaderValues)
    }

    private nonisolated static func resolve(
        material: SceneRenderDescriptor.MaterialPassDescriptor,
        nodeIndex: Int,
        instance: InstanceOverlay,
        bindings: [Graph.Binding],
        directUserShaderValues: [String: String]? = nil
    ) -> SceneAuthoredMaterialResolution {
        var issues: [String] = []
        guard let shaderPath = material.shaderPath, !shaderPath.isEmpty else {
            return .init(node: nil, issues: ["Material shader path is missing."])
        }

        let width = min(10, max(8, material.textureSlots.count, material.userTextureInputs.count,
                                instance.textureSlots.count, instance.userTextureInputs.count))
        var slots = Array<SceneResolvedMaterialNode.TextureSlot?>(repeating: nil, count: width)
        mergeAssets(
            material.textureSlots,
            provenance: .material,
            into: &slots,
            issues: &issues
        )
        mergeUserTextures(material.userTextureInputs, into: &slots, issues: &issues)
        mergeAssets(
            instance.textureSlots,
            provenance: .instance,
            into: &slots,
            issues: &issues
        )
        mergeUserTextures(instance.userTextureInputs, into: &slots, issues: &issues)
        mergeBindings(bindings, into: &slots, issues: &issues)

        var combos = material.combos
        instance.combos.forEach { combos[$0.key] = $0.value }
        var constants = material.constantShaderValues
        instance.constantShaderValues.forEach { constants[$0.key] = $0.value }
        let resolved = SceneResolvedMaterialNode(
            nodeIndex: nodeIndex,
            shaderPath: shaderPath,
            textureSlots: slots,
            combos: combos,
            constants: constants,
            userShaderValues: directUserShaderValues ?? material.userShaderValues,
            renderState: .init(
                blending: material.blending,
                depthTest: material.depthTest,
                depthWrite: material.depthWrite,
                cullMode: material.cullMode,
                alphaWriting: material.alphaWriting
            )
        )
        return .init(node: issues.isEmpty ? resolved : nil, issues: issues)
    }

    private nonisolated static func instanceOverlay(
        for node: Graph.Node,
        graph: Graph,
        layer: SceneRenderDescriptor.Layer?
    ) -> InstanceOverlay? {
        guard graph.layerID == node.effect.layerID, let layer,
              layer.effects.indices.contains(node.effect.effectIndex),
              let ordinal = node.materialOrdinal else {
            return nil
        }
        let effect = layer.effects[node.effect.effectIndex]
        guard effect.id == node.effect.descriptorID else { return nil }
        if effect.passes.isEmpty {
            return node.instancePassIndex == nil ? .empty : nil
        }
        guard effect.passes.indices.contains(ordinal) else { return nil }
        let pass = effect.passes[ordinal]
        guard node.instancePassIndex == pass.passIndex else { return nil }
        return .init(
            textureSlots: pass.textureSlots,
            userTextureInputs: pass.userTextureInputs,
            combos: pass.combos,
            constantShaderValues: pass.constantShaderValues
        )
    }

    private nonisolated static func mergeAssets(
        _ authored: [String?],
        provenance: SceneResolvedMaterialNode.TextureProvenance,
        into slots: inout [SceneResolvedMaterialNode.TextureSlot?],
        issues: inout [String]
    ) {
        for (index, value) in authored.enumerated() where value != nil {
            guard slots.indices.contains(index), let value else {
                issues.append("Texture slot \(index) is outside g_Texture0...9.")
                continue
            }
            append(
                source: .asset(value),
                provenance: provenance,
                at: index,
                into: &slots
            )
        }
    }

    private nonisolated static func mergeUserTextures(
        _ authored: [SceneEffectTextureInput?],
        into slots: inout [SceneResolvedMaterialNode.TextureSlot?],
        issues: inout [String]
    ) {
        for (index, value) in authored.enumerated() where value != nil {
            guard slots.indices.contains(index), let value else {
                issues.append("User texture slot \(index) is outside g_Texture0...9.")
                continue
            }
            append(
                source: .userTexture(value),
                provenance: .userTexture,
                at: index,
                into: &slots
            )
        }
    }

    private nonisolated static func mergeBindings(
        _ authored: [Graph.Binding],
        into slots: inout [SceneResolvedMaterialNode.TextureSlot?],
        issues: inout [String]
    ) {
        var used = Set<Int>()
        for binding in authored {
            guard let index = binding.slot, slots.indices.contains(index) else {
                issues.append("Explicit binding has an invalid texture slot.")
                continue
            }
            guard used.insert(index).inserted else {
                issues.append("Explicit binding repeats texture slot \(index).")
                continue
            }
            guard binding.texture.kind != .unresolved else {
                issues.append("Explicit binding at texture slot \(index) is unresolved.")
                continue
            }
            append(
                source: .graph(binding.texture),
                provenance: .explicitBinding,
                at: index,
                into: &slots
            )
        }
    }

    private nonisolated static func append(
        source: SceneResolvedMaterialNode.TextureSource,
        provenance: SceneResolvedMaterialNode.TextureProvenance,
        at index: Int,
        into slots: inout [SceneResolvedMaterialNode.TextureSlot?]
    ) {
        let candidate = SceneResolvedMaterialNode.TextureCandidate(
            source: source,
            provenance: provenance
        )
        let candidates = (slots[index]?.candidates ?? []) + [candidate]
        slots[index] = .init(index: index, candidates: candidates)
    }

    private nonisolated static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").lowercased()
    }
}

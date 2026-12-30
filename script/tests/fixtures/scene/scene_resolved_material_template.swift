import Foundation
private typealias Graph = SceneAuthoredEffectRenderPlan
private typealias Template = SceneResolvedMaterialTemplate
private func effectKey(_ effectIndex: Int = 2) -> Graph.EffectKey {
    .init(layerID: 42, effectIndex: effectIndex, descriptorID: "effect-\(effectIndex)")
}
private func layerSource() -> Graph.TextureIdentity {
    .init(kind: .layerSource, layerID: 42, effect: nil, name: nil)
}
private func effectOutput(_ key: Graph.EffectKey = effectKey()) -> Graph.TextureIdentity {
    .init(kind: .effectOutput, layerID: 42, effect: key, name: nil)
}
private func framebuffer(
    _ name: String,
    key: Graph.EffectKey = effectKey()
) -> Graph.TextureIdentity {
    .init(kind: .framebuffer, layerID: 42, effect: key, name: name)
}
private func node(
    index: Int = 7,
    key: Graph.EffectKey = effectKey(),
    target: Graph.TextureIdentity? = nil,
    binding: Graph.TextureIdentity? = nil,
    bindingSlot: Int? = 1,
    instancePassIndex: Int? = 3
) -> Graph.Node {
    .init(
        nodeIndex: index,
        effect: key,
        definitionPassIndex: 0,
        materialOrdinal: 0,
        instancePassIndex: instancePassIndex,
        kind: .material,
        materialPath: "materials/pass.json",
        materialPassID: "materials/pass.json#0",
        target: target ?? effectOutput(key),
        bindings: binding.map {
            [.init(slot: bindingSlot, authoredName: nil, texture: $0, conditions: nil)]
        } ?? [],
        commandSource: nil,
        commandTarget: nil,
        compose: nil,
        conditions: nil
    )
}
private func graph(
    nodes: [Graph.Node]? = nil,
    nodeIndices: [Int] = [7],
    blockers: [Graph.Blocker] = [],
    input: Graph.TextureIdentity? = nil,
    output: Graph.TextureIdentity? = nil,
    renderTargets: [Graph.RenderTarget] = []
) -> Graph {
    let key = effectKey()
    let resolvedInput = input ?? layerSource()
    let resolvedOutput = output ?? effectOutput(key)
    return Graph(
        layerID: 42,
        effects: [.init(
            key: key,
            definitionPath: "effects/test.json",
            input: resolvedInput,
            output: resolvedOutput,
            nodeIndices: nodeIndices
        )],
        renderTargets: renderTargets,
        nodes: nodes ?? [node(key: key, target: resolvedOutput, binding: resolvedInput)],
        finalOutput: resolvedOutput,
        blockers: blockers
    )
}
private func contract(
    _ identity: String,
    hasGraph: Bool = true,
    diagnostics: [SceneShaderContract.Diagnostic] = [],
    recoverableMalformedCombo: Bool = false,
    fragmentSourceOverride: String? = nil
) -> SceneShaderContract {
    let vertexSource = recoverableMalformedCombo
        ? "// [COMBO] {\"material\":\"Category\",\"combo\":\"CATEGORY\",\"type\":\"options\",\"default\":0,\"options\":{\"Color\":0}}\n"
            + "void main() { gl_Position = vec4(0.0); }"
        : "void main() { gl_Position = vec4(0.0); }"
    let fragmentSource = fragmentSourceOverride ?? (recoverableMalformedCombo
        ? "// [COMBO] {\"material\":\"Category\",\"combo\":\"CATEGORY\",\"type\":\"options\",\"default\":0,\"options\":{Color\":0}}\r\n"
            + "void main() { gl_FragColor = vec4(1.0); }"
        : "void main() { gl_FragColor = vec4(1.0); }")
    let vertexParsed = SceneShaderContractSourceParser().parse(
        vertexSource,
        stageRelativePath: "root.vert"
    )
    let fragmentParsed = SceneShaderContractSourceParser().parse(
        fragmentSource,
        stageRelativePath: "root.frag"
    )
    let stages = [
        SceneShaderContract.Stage(
            kind: .vertex,
            relativePath: "root.vert",
            source: vertexSource,
            rawSHA256: "vertex-content",
            includes: [],
            annotations: vertexParsed.annotations,
            declarations: vertexParsed.declarations
        ),
        SceneShaderContract.Stage(
            kind: .fragment,
            relativePath: "root.frag",
            source: fragmentSource,
            rawSHA256: "fragment-content",
            includes: [],
            annotations: fragmentParsed.annotations,
            declarations: fragmentParsed.declarations
        ),
    ]
    let sourceGraph = SceneShaderSourceGraph(
        roots: [
            .init(label: "vertex", virtualPath: "root.vert"),
            .init(label: "fragment", virtualPath: "root.frag"),
        ],
        nodes: [
            .init(
                virtualPath: "root.vert",
                provenance: .package,
                source: vertexSource,
                rawSHA256: "vertex-content",
                byteCount: vertexSource.utf8.count
            ),
            .init(
                virtualPath: "root.frag",
                provenance: .package,
                source: fragmentSource,
                rawSHA256: "fragment-content",
                byteCount: fragmentSource.utf8.count
            ),
        ],
        edges: [],
        diagnostics: [],
        dependencySHA256: "dependency-content"
    )
    return .init(
        identity: identity,
        sourceKind: .authoredSource,
        stages: stages,
        diagnostics: diagnostics,
        canonicalSHA256: "diagnostic:\(identity)",
        sourceGraph: hasGraph ? sourceGraph : nil
    )
}
private func material(
    shaderPath: String = "effects/test",
    slots: [SceneResolvedMaterialNode.TextureSlot?] = .emptySlots,
    constants: [String: SceneDocument.ShaderValue] = [:],
    userShaderValues: [String: String] = [:],
    blending: String = "normal",
    combos: [String: Int] = ["Z_COMBO": 2, "A_COMBO": 1]
) -> SceneResolvedMaterialNode {
    .init(
        nodeIndex: 7,
        shaderPath: shaderPath,
        textureSlots: slots,
        combos: combos,
        constants: constants,
        userShaderValues: userShaderValues,
        renderState: .init(
            blending: blending,
            depthTest: "disabled",
            depthWrite: "disabled",
            cullMode: "nocull",
            alphaWriting: nil
        )
    )
}
private extension Array where Element == SceneResolvedMaterialNode.TextureSlot? {
    static var emptySlots: Self { Array(repeating: nil, count: 8) }
}
private func compile(
    _ material: SceneResolvedMaterialNode,
    graph value: Graph = graph(),
    contract shaderContract: SceneShaderContract? = nil,
    inheritedInactiveCombos: Set<String> = [],
    provenSceneScriptValueTargets: Set<SceneDynamicTarget> = []
) -> Result<Template, SceneResolvedMaterialFailure> {
    guard case let .success(product) = admitTemplateGraph(value) else {
        preconditionFailure("invalid graphs must be checked at graph admission")
    }
    return SceneResolvedMaterialTemplateCompiler.compile(
        material: material,
        node: product.graph.nodes[0],
        graphScope: .init(effect: product.graph.effects[0], renderTargets: product.graph.renderTargets),
        shaderContract: shaderContract ?? contract(material.shaderPath),
        inheritedInactiveCombos: inheritedInactiveCombos,
        provenSceneScriptValueTargets: provenSceneScriptValueTargets
    )
}
private func template(
    _ result: Result<Template, SceneResolvedMaterialFailure>
) -> Template? {
    guard case let .success(value) = result else { return nil }
    return value
}
private func failure(
    _ result: Result<Template, SceneResolvedMaterialFailure>
) -> SceneResolvedMaterialFailure? {
    guard case let .failure(value) = result else { return nil }
    return value
}
private func compileAssetPath(_ path: String) -> Result<Template, SceneResolvedMaterialFailure> {
    var slots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
    slots[0] = .init(index: 0, candidates: [
        .init(source: .asset(path), provenance: .material),
    ])
    return compile(material(slots: slots))
}
private func sourceContracts() -> [String: Bool] {
    let colorTarget = SceneDynamicTarget.materialConstant(layerID: 123, passIndex: 5, name: "Surface", materialPath: "materials/source.json")
    let pass = SceneRenderDescriptor.MaterialPassDescriptor(
        id: "materials/source.json#5", materialPath: "materials/source.json",
        shaderPath: "images/own-flow", textureSlots: ["Textures/Base.PNG", nil, "_rt_FullFrameBuffer"],
        userTextureInputs: [nil, .init(kind: .property, value: " skin ")],
        combos: ["FLOW": 1], constantShaderValues: [
            "Static": .init(rawValue: "-0", components: [-0.0]),
            "Power": .init(rawValue: "0.99", components: [0.99]),
            "Surface": .init(rawValue: "0.2 0.6 0.8", valueKind: "binding", userBinding: "palette", components: [0.2, 0.6, 0.8], scriptSource: "export function update(value) { return value; }", bindingKeys: ["script", "user", "value"]),
            "Coverage": .init(rawValue: "0.3", userBinding: "opacity", components: [0.3], bindingKeys: ["user", "value"]),
            "Strength": .init(rawValue: "0.75", components: [0.75])
        ], userShaderValues: ["Strength": " strength "],
        blending: nil, depthTest: "disabled", depthWrite: "disabled", cullMode: nil, alphaWriting: nil
    )
    let resolution = SceneAuthoredMaterialResolver.resolveSourceMaterial(material: pass)
    guard let source = resolution.node else { return ["sourceResolved": false] }
    let state = SceneMaterialRenderState(
        rawValues: .init(blending: nil, depthTest: "disabled", depthWrite: "disabled", cullMode: nil, alphaWriting: nil),
        blending: .normal, depthTest: .disabled, depthWrite: .disabled, cullMode: .noCull, alphaWriting: .unspecified
    )
    func sourceCompile(_ node: SceneResolvedMaterialNode, path: String = "Materials/Source.JSON", passIndex: Int = 5,
                       shader: SceneShaderContract? = nil, provenTargets: Set<SceneDynamicTarget> = [],
                       authoredOnlyUniforms: Set<String> = [],
                       orthoLights: (Int, Int)? = nil, boneCount: Int? = nil) -> Result<Template, SceneResolvedMaterialFailure> {
        SceneResolvedMaterialTemplateCompiler.compileSourceMaterial(
            material: node, layerID: 123, materialPath: path, passIndex: passIndex,
            shaderContract: shader ?? contract(node.shaderPath), renderState: state,
            authoredOnlyUniforms: authoredOnlyUniforms,
            usesPuppetAtlas: boneCount != nil, puppetBoneCount: boneCount,
            orthographicLightCounts: orthoLights,
            provenSceneScriptValueTargets: provenTargets
        )
    }
    let value = template(sourceCompile(source, provenTargets: [colorTarget]))
    var bound = source.textureSlots
    bound[0] = .init(index: 0, candidates: [.init(source: .graph(layerSource()), provenance: .explicitBinding)])
    let graphBound = material(shaderPath: source.shaderPath, slots: bound)
    let staticExact: Bool = {
        guard case let .staticExact(value)? = value?.uniformDeclarations.first(where: { $0.name == "Static" })?.value else { return false }
        return value.componentBitPatterns == [Double(-0.0).bitPattern]
            && template(sourceCompile(source))?.uniformDeclarations.contains { $0.name == "Power" && $0.value == .staticExact(.init(valueKind: "number", componentBitPatterns: [Double(0.99).bitPattern], authoredBindingKeys: [], authoredScalarProjectionProven: true)) } == true
    }()
    let dynamicExact: Bool = {
        guard case let .dynamic(strength)? = value?.uniformDeclarations.first(where: { $0.name == "Strength" })?.value,
              case let .dynamic(color)? = value?.uniformDeclarations.first(where: { $0.name == "Surface" })?.value,
              case let .dynamic(alpha)? = value?.uniformDeclarations.first(where: { $0.name == "Coverage" })?.value else { return false }
        return strength.target == .materialConstant(layerID: 123, passIndex: 5, name: "Strength", materialPath: "materials/source.json")
            && strength.valueContributors == [.userProperty("strength")]
            && strength.authoredFallback?.componentBitPatterns == [Double(0.75).bitPattern]
            && color.target == colorTarget && color.valueContributors == [.sceneScript] && color.scriptAttachments.isEmpty
            && alpha.target == .materialConstant(layerID: 123, passIndex: 5, name: "Coverage", materialPath: "materials/source.json") && alpha.valueContributors == [.userProperty("opacity")] && alpha.authoredFallback?.componentBitPatterns == [Double(0.3).bitPattern]
    }()
    let wrongProof = template(sourceCompile(source, provenTargets: [.materialConstant(layerID: 124, passIndex: 5, name: "Surface", materialPath: "materials/source.json")]))
    let wrongProofUnproven = wrongProof?.uniformDeclarations.first(where: { $0.name == "Surface" }).map { if case let .dynamic(color) = $0.value { return color.target == colorTarget && color.scriptAttachments == [.unproven] && !color.valueContributors.contains(.sceneScript) }; return false } == true
    let fallback = template(sourceCompile(source, provenTargets: [colorTarget],
        authoredOnlyUniforms: ["Coverage", "Surface"]))
    let sourceAuthoredFallback: Bool = {
        guard case let .staticExact(coverage)? = fallback?.uniformDeclarations.first(where: { $0.name == "Coverage" })?.value,
              case let .dynamic(surface)? = fallback?.uniformDeclarations.first(where: { $0.name == "Surface" })?.value
        else { return false }
        return coverage.componentBitPatterns == [Double(0.3).bitPattern]
            && surface.valueContributors == [.sceneScript]
            && surface.authoredFallback?.componentBitPatterns == [0.2, 0.6, 0.8].map(\.bitPattern)
    }()
    func passUsingSlot(_ slot: Int) -> SceneRenderDescriptor.MaterialPassDescriptor {
        .init(
        id: "overflow", materialPath: pass.materialPath, shaderPath: pass.shaderPath,
        textureSlots: Array(repeating: nil, count: slot) + ["textures/overflow.png"], userTextureInputs: [],
        combos: [:], constantShaderValues: [:], userShaderValues: [:],
        blending: nil, depthTest: nil, depthWrite: nil, cullMode: nil, alphaWriting: nil
        )
    }
    let lightingShader = contract(source.shaderPath, fragmentSourceOverride: """
        // [COMBO] {"combo":"LIGHTING","default":1}
        #if SCENE_ORTHO && LIGHTING
        uniform vec3 g_LightAmbientColor;
        #endif
        void main() { gl_FragColor = vec4(1.0); }
        """)
    let direct = template(sourceCompile(source, shader: lightingShader, orthoLights: (2, 3)))
    let ambient = template(sourceCompile(source, shader: lightingShader, orthoLights: (0, 0)))
    let disabled = material(shaderPath: source.shaderPath, combos: ["LIGHTING": 0, "REFLECTION": 1])
    let unlit = template(sourceCompile(disabled, shader: lightingShader, orthoLights: (2, 3)))
    let legacy = template(sourceCompile(
        material(shaderPath: source.shaderPath, combos: ["LIGHTING": 1]), orthoLights: (2, 3)))
    return [
        "sourceLightCombosUseSceneSlotCounts": direct?.comboValues == [
            "FLOW": 1, "SCENE_ORTHO": 1, "LIGHTS_POINT": 2, "LIGHTS_SPOT": 3
        ] && direct?.sourceLighting?.pointCount == 2 && direct?.sourceLighting?.spotCount == 3,
        "sourceLightZeroCountsKeepAmbientRoute": ambient?.sourceLighting?.pointCount == 0
            && ambient?.sourceLighting?.spotCount == 0 && ambient?.comboValues["LIGHTS_POINT"] == 0,
        "sourceLightDisabledKeepsOrthographicReflection": unlit?.sourceLighting == nil
            && unlit?.comboValues == ["LIGHTING": 0, "REFLECTION": 1, "SCENE_ORTHO": 1],
        "sourceLightScopeRequiresAuthoredComboAndOrtho": legacy?.sourceLighting == nil
            && legacy?.comboValues == ["LIGHTING": 1]
            && template(sourceCompile(source, shader: lightingShader))?.comboValues == ["FLOW": 1],
        "sourcePaletteFollowsRig": value?.comboValues["SKINNING"] == nil
            && value?.comboValues["BONECOUNT"] == nil
            && [9, 181].allSatisfy { size in
                let mesh = template(sourceCompile(source, boneCount: size))
                return mesh?.comboValues["SKINNING"] == 1 && mesh?.comboValues["BONECOUNT"] == size
            },
        "sourceResolved": resolution.isResolved && source.combos == pass.combos && source.renderState.blending == nil && source.renderState.cullMode == nil,
        "sourceNoEffectIdentity": value?.effectContext == nil && value?.graphRole == .init(effectInput: .layerSource, effectOutput: .layerSource, nodeTarget: .layerSource, bindings: []) && value?.compatibilityTarget == .windowsDX11ShaderModel4,
        "sourceSharedTextureProjection": value?.textureSlots.count == 8 && value?.textureSlots[7] == nil
            && value?.textureSlots[0]?.candidates.map { referenceToken($0.reference) } == ["asset:textures/base.png"]
            && value?.textureSlots[1]?.candidates.map { referenceToken($0.reference) } == ["property:skin"]
            && value?.textureSlots[2]?.candidates.map { referenceToken($0.reference) } == ["scene-background:123"],
        "sourceSharedUniformProjection": staticExact && dynamicExact,
        "sourceUndefinedPropertiesKeepAuthoredFallbackAndScript": sourceAuthoredFallback,
        "sourceScriptProofCannotBorrowAnotherLayerIdentity": wrongProofUnproven,
        "sourceStateAuthorshipPreserved": value?.renderState == state && value?.renderState.rawValues.blending == nil && value?.renderState.rawValues.cullMode == nil,
        "sourceGraphBindingRejected": failure(sourceCompile(graphBound))?.code == .textureReferenceInvalid,
        "sourceIdentityRejected": failure(sourceCompile(source, path: "../escaped.json"))?.code == .identityInvariant && failure(sourceCompile(source, passIndex: -1))?.code == .identityInvariant && failure(sourceCompile(source, shader: contract("images/other")))?.code == .shaderIdentityMismatch,
        "sourceResolverSlotOverflowRejected": !SceneAuthoredMaterialResolver.resolveSourceMaterial(material: passUsingSlot(10)).isResolved
            && SceneAuthoredMaterialResolver.resolveSourceMaterial(material: passUsingSlot(9)).node?.textureSlots.count == 10
    ]
}
@main
enum Harness {
    static func main() throws {
        var slots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        slots[1] = .init(index: 1, candidates: [
            .init(source: .asset("./Textures\\Base.PNG"), provenance: .material),
            .init(
                source: .userTexture(.init(kind: .property, value: " skin ")),
                provenance: .userTexture
            ),
            .init(source: .graph(layerSource()), provenance: .explicitBinding),
        ])
        slots[3] = .init(index: 3, candidates: [.init(
            source: .userTexture(.init(kind: .path, value: "Masks\\Shape.PNG")),
            provenance: .userTexture
        )])
        slots[4] = .init(index: 4, candidates: [.init(
            source: .userTexture(.init(kind: .system, value: " $mediaThumbnail ")),
            provenance: .userTexture
        )])
        slots[6] = .init(index: 6, candidates: [.init(
            source: .userTexture(.init(kind: .property, value: " tintTexture ")),
            provenance: .userTexture
        )])
        let projected = template(compile(material(slots: slots)))
        let inheritedInactive = template(compile(
            material(slots: slots),
            inheritedInactiveCombos: ["ENABLEMASK", "AUXILIARY"]
        ))
        let overlappingInactive = template(compile(
            material(slots: slots),
            inheritedInactiveCombos: ["A_COMBO"]
        ))
        var namedSlots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        namedSlots[1] = .init(index: 1, candidates: [
            .init(
                source: .asset("_rt_imageLayerComposite_42_a"),
                provenance: .instance
            ),
        ])
        let namedTemplate = template(compile(material(slots: namedSlots)))
        let candidateTokens = projected?.textureSlots[1]?.candidates.map {
            referenceToken($0.reference)
        } ?? []
        let expectedRole = Template.GraphRole(
            effectInput: .layerSource,
            effectOutput: .effectOutput,
            nodeTarget: .effectOutput,
            bindings: [.init(slot: 1, texture: .layerSource)]
        )
        let unknownFailsClosed = [SceneEffectTextureInput.Kind.unknown, .userShortcut].allSatisfy { kind in
            var slots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
            slots[0] = .init(index: 0, candidates: [
                .init(source: .userTexture(.init(kind: kind, value: "mystery")), provenance: .userTexture)])
            return failure(compile(material(slots: slots)))?.code == .userTextureUnknown
        }
        var internalSystemSlots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        internalSystemSlots[0] = .init(index: 0, candidates: [.init(
            source: .userTexture(.init(kind: .system, value: "missing-material-texture")),
            provenance: .userTexture
        )])
        let internalSystemFailure = failure(compile(material(slots: internalSystemSlots)))
        var emptyCandidateSlots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        emptyCandidateSlots[5] = .init(index: 5, candidates: [])
        var wrongIndexSlots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        wrongIndexSlots[2] = .init(index: 3, candidates: [
            .init(source: .asset("textures/a.png"), provenance: .material),
        ])
        let constants: [String: SceneDocument.ShaderValue] = [
            "g_Static": .init(
                rawValue: "0 -0 0.5",
                valueKind: "vector",
                components: [0.0, -0.0, 0.5]
            ),
            "g_Strength": .init(rawValue: "0.75", components: [0.75]),
        ]
        let dynamicTemplate = template(compile(material(
            constants: constants,
            userShaderValues: ["g_Strength": " strength "]
        )))
        let materialOnlyGraph = graph(nodes: [node(
            binding: layerSource(),
            instancePassIndex: nil
        )])
        let materialOnlyStatic = template(compile(
            material(constants: [
                "g_Static": .init(rawValue: "0.5", components: [0.5]),
            ]),
            graph: materialOnlyGraph
        ))
        let malformedScalarStatic = template(compile(
            material(constants: [
                "g_Static": .init(
                    rawValue: "0.5 trailing",
                    valueKind: "string",
                    components: [0.5]
                ),
            ]),
            graph: materialOnlyGraph
        ))
        let materialOnlyDynamicFailure = failure(compile(
            material(
                constants: [
                    "g_Dynamic": .init(
                        rawValue: "0.5",
                        userBinding: "strength",
                        components: [0.5]
                    ),
                ]
            ),
            graph: materialOnlyGraph
        ))
        let staticDeclaration = dynamicTemplate?.uniformDeclarations.first {
            $0.name == "g_Static"
        }
        let dynamicDeclaration = dynamicTemplate?.uniformDeclarations.first {
            $0.name == "g_Strength"
        }
        let exactStaticBits: Bool
        if case let .staticExact(value)? = staticDeclaration?.value {
            exactStaticBits = value.componentBitPatterns == [
                Double(0.0).bitPattern,
                Double(-0.0).bitPattern,
                Double(0.5).bitPattern,
            ]
        } else { exactStaticBits = false }
        let exactScalarProjectionProven: Bool = {
            guard case let .staticExact(value)? = materialOnlyStatic?
                    .uniformDeclarations.first?.value else { return false }
            return value.authoredScalarProjectionProven
        }()
        let malformedScalarProjectionRejected: Bool = {
            guard case let .staticExact(value)? = malformedScalarStatic?
                    .uniformDeclarations.first?.value else { return false }
            return !value.authoredScalarProjectionProven
        }()
        let mergedDynamic: Bool
        if case let .dynamic(value)? = dynamicDeclaration?.value,
           value.valueContributors == [.userProperty("strength")],
           value.scriptAttachments.isEmpty,
           case .effectConstant(42, 2, 3, "g_Strength") = value.target {
            mergedDynamic = value.authoredFallback?.componentBitPatterns
                == [Double(0.75).bitPattern]
        } else { mergedDynamic = false }
        let duplicateDynamic = template(compile(material(
            constants: ["g_Strength": .init(
                rawValue: "0.5", userBinding: "legacy", components: [0.5]
            )],
            userShaderValues: ["g_Strength": "strength"]
        )))
        let boundedScriptTarget = SceneDynamicTarget.effectConstant(
            layerID: 42,
            effectIndex: 2,
            passIndex: 3,
            name: "g_Fade"
        )
        // Target proof is supplied by the producer; this gate does not execute these modules.
        let scriptTimelineRows = [
            ("media", "export function mediaThumbnailChanged(event){if(event.hasThumbnail){var animation=thisObject.getAnimation();animation.stop();animation.play();}}", true),
            ("cursor", "export function cursorClick(){thisObject.getAnimation('turn').play();}", true),
            ("renamed", "export function cursorClick(){const renamed=thisObject.getAnimation('other');renamed.play();}", true),
            ("init", "export function init(v){return new Vec2(0.7,0.8);}", true),
            ("update", "export function update(v){return v;}", true),
            ("opaque", "producer-admitted runtime module", true),
            ("noTimeline", "producer-admitted runtime module", false),
        ].map { label, source, hasTimeline in
            let key = label == "renamed" ? "otherCorner" : "g_Fade"
            let target = SceneDynamicTarget.effectConstant(layerID: 42, effectIndex: 2, passIndex: 3, name: key)
            let value = template(compile(material(constants: [key: .init(
                rawValue: "0.25 0.75", valueKind: "binding", components: [0.25,0.75],
                timeline: hasTimeline ? true : nil, scriptSource: source,
                bindingKeys: hasTimeline ? ["animation","script","value"] : ["script","value"])]),
                provenSceneScriptValueTargets: [target]))
            return (label: label, target: target, hasTimeline: hasTimeline, value: value)
        }
        let scriptTimelineProof = scriptTimelineRows.allSatisfy { row in
            guard case let .dynamic(value)? = row.value?.uniformDeclarations.first?.value else { return false }
            return value.target == row.target && value.scriptAttachments.isEmpty
                && value.valueContributors == (row.hasTimeline ? [.timeline,.sceneScript] : [.sceneScript])
                && value.primaryValueContributor == .sceneScript
                && value.authoredFallback?.componentBitPatterns == [Double(0.25).bitPattern,Double(0.75).bitPattern]
        }
        let unknownTimelineScript = template(compile(material(constants: [
            "g_Time": .init(
                rawValue: "0.5",
                components: [0.5],
                timeline: true,
                scriptSource: "return 1"
            ),
        ])))
        let boundedScriptValue = SceneDocument.ShaderValue(
            rawValue: "1",
            valueKind: "binding",
            components: [1],
            scriptSource: "project-owned bounded source",
            bindingKeys: ["script", "value"]
        )
        let boundedScriptUnproven = template(compile(material(constants: [
            "g_Fade": boundedScriptValue,
        ])))
        let boundedScriptProven = template(compile(
            material(constants: ["g_Fade": boundedScriptValue]),
            provenSceneScriptValueTargets: [boundedScriptTarget]
        ))
        let boundedPropertyScriptValue = SceneDocument.ShaderValue(
            rawValue: "1 1 1",
            valueKind: "binding",
            components: [1, 1, 1],
            scriptSource: "project-owned bounded media color source",
            bindingKeys: ["script", "scriptproperties", "value"]
        )
        let boundedPropertyScriptUnproven = template(compile(material(constants: [
            "g_Fade": boundedPropertyScriptValue,
        ])))
        let boundedPropertyScriptProven = template(compile(
            material(constants: ["g_Fade": boundedPropertyScriptValue]),
            provenSceneScriptValueTargets: [boundedScriptTarget]
        ))
        let boundedNullUserScriptValue = SceneDocument.ShaderValue(
            rawValue: "1",
            valueKind: "binding",
            userValueKind: .null,
            components: [1],
            scriptSource: "project-owned bounded time-of-day source",
            bindingKeys: ["script", "user", "value"]
        )
        let boundedNullUserScriptUnproven = template(compile(material(constants: [
            "g_Fade": boundedNullUserScriptValue,
        ])))
        let boundedNullUserScriptProven = template(compile(
            material(constants: ["g_Fade": boundedNullUserScriptValue]),
            provenSceneScriptValueTargets: [boundedScriptTarget]
        ))
        func colorUserBinding(_ user: String, proven: Bool, runtimeUser: String? = nil)
            -> SceneResolvedMaterialScriptBindingClassifier.Binding? {
            SceneResolvedMaterialScriptBindingClassifier.binding(
                authored: .init(
                    rawValue: "0.2 0.3 0.4", valueKind: "binding",
                    userBinding: user, userValueKind: .string, components: [0.2, 0.3, 0.4],
                    scriptSource: "export function update(value) { return value.multiply(2); }",
                    bindingKeys: ["script", "scriptproperties", "user", "value"]
                ), userValue: runtimeUser, target: boundedScriptTarget,
                provenSceneScriptValueTargets: proven ? [boundedScriptTarget] : []
            )
        }
        let colorUserProven = colorUserBinding("palette", proven: true, runtimeUser: "palette")
        let colorUserUnproven = colorUserBinding("palette", proven: false)
        let boundedScriptWrongTarget = template(compile(
            material(constants: ["g_Fade": boundedScriptValue]),
            provenSceneScriptValueTargets: [.effectConstant(
                layerID: 42,
                effectIndex: 2,
                passIndex: 3,
                name: "g_Other"
            )]
        ))
        let playOnlyTimelineScript = template(compile(material(constants: [
            "g_Time": .init(
                rawValue: "0.5",
                components: [0.5],
                timeline: true,
                scriptSource: """
                    export function mediaThumbnailChanged(event) {
                        if (event.hasThumbnail) {
                            let animation = thisObject.getAnimation();
                            animation.play();
                        }
                    }
                    """
            ),
        ])))
        let directPlayTimelineScript = template(compile(material(constants: [
            "g_Time": .init(
                rawValue: "0.5",
                components: [0.5],
                timeline: true,
                scriptSource: """
                    export function mediaThumbnailChanged(event) {
                        if (event.hasThumbnail) {
                            thisObject.getAnimation().play();
                        }
                    }
                    """
            ),
        ])))
        let extendedRestartScript = template(compile(material(constants: [
            "g_Time": .init(
                rawValue: "0.5",
                components: [0.5],
                timeline: true,
                scriptSource: """
                    export function mediaThumbnailChanged(event) {
                        if (event.hasThumbnail) {
                            let animation = thisObject.getAnimation();
                            animation.stop();
                            animation.play();
                        }
                    }
                    thisObject.visible = true;
                    """
            ),
        ])))
        let baseNode = node(binding: layerSource())
        let previousOutput = effectOutput(effectKey(1))
        var chainedSlots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        chainedSlots[1] = .init(index: 1, candidates: [.init(
            source: .graph(previousOutput), provenance: .explicitBinding
        )])
        let chainedTemplate = template(compile(
            material(slots: chainedSlots), graph: graph(input: previousOutput)
        ))
        let selfInputFailure = templateGraphRejection(graph(input: effectOutput(effectKey())))
        let foreignLayerInput = Graph.TextureIdentity(
            kind: .effectOutput,
            layerID: 99,
            effect: .init(layerID: 99, effectIndex: 1, descriptorID: "foreign"),
            name: nil
        )
        let foreignInputFailure = templateGraphRejection(graph(input: foreignLayerInput))
        let blockedGraph = graph(blockers: [.init(
            effect: effectKey(),
            definitionPassIndex: nil,
            reason: .invalidBinding,
            detail: "fixture"
        )])
        let duplicateNodeGraph = graph(nodes: [baseNode, baseNode])
        let orphanNodeGraph = graph(
            nodes: [baseNode, node(index: 8, binding: layerSource())],
            nodeIndices: [7]
        )
        let duplicatePartitionGraph = graph(nodeIndices: [7, 7])
        let ownerMismatchGraph = graph(nodes: [
            node(key: effectKey(9), target: effectOutput(), binding: layerSource()),
        ])
        let ghost = framebuffer("ghost")
        let invalidBindingGraph = graph(nodes: [node(binding: ghost)])
        var ghostSlots = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        ghostSlots[1] = .init(index: 1, candidates: [
            .init(source: .graph(ghost), provenance: .explicitBinding),
        ])
        var wrongBindingSlot = [SceneResolvedMaterialNode.TextureSlot?].emptySlots
        wrongBindingSlot[2] = .init(index: 2, candidates: [
            .init(source: .graph(layerSource()), provenance: .explicitBinding),
        ])
        let escapedAssets = [
            "../secret.png", "/tmp/secret.png", "C:\\..\\secret.png",
            "textures//secret.png", "textures/./secret.png", "textures/\u{7f}.png",
        ]
        let relativeAssetNames = [
            ("C:\\secret.png", "c:/secret.png"),
            ("Textures/C:/Paint.PNG", "textures/c:/paint.png"),
        ]
        let escapedShaders = [
            "../effects/a", "/effects/a", "C:\\effects\\a", "effects//a",
        ]
        let shaderNormalization = template(compile(
            material(shaderPath: " ./Effects\\A.vert "),
            contract: contract("effects/a.json")
        ))
        let shaderEscapeFailures = escapedShaders.allSatisfy {
            failure(compile(
                material(shaderPath: $0),
                contract: contract("effects/a")
            ))?.code == .shaderIdentityMismatch
        }
        let skippedMalformedMetadata = template(compile(
            material(),
            contract: contract("effects/test", diagnostics: [.init(
                code: .malformedAnnotation,
                message: "fixture malformed metadata",
                relativePath: "root.frag",
                line: 1
            )], fragmentSourceOverride: "// [COMBO] {\"combo\":\"RENAMED_MODE\",\"default\": }\r\nvoid main() { gl_FragColor = vec4(1.0); }")
        ))
        let unsafeMalformedSampler = failure(compile(
            material(),
            contract: contract(
                "effects/test",
                diagnostics: [.init(
                    code: .malformedAnnotation,
                    message: "fixture malformed sampler metadata",
                    relativePath: "root.frag",
                    line: 1
                )],
                recoverableMalformedCombo: true,
                fragmentSourceOverride:
                    "uniform sampler2D g_Texture0; // {\"default\": }"
            )
        ))
        let fatalShaderDiagnostic = failure(compile(
            material(),
            contract: contract("effects/test", diagnostics: [.init(
                code: .unterminatedBlockComment,
                message: "fixture fatal source diagnostic",
                relativePath: "root.frag",
                line: nil
            )])
        ))
        let annotationDefaultTemplate = template(compile(
            material(),
            contract: contract(
                "effects/test",
                fragmentSourceOverride: """
                // [COMBO] {"combo":"SHADER_DEFAULT","default":31}
                void main() { gl_FragColor = vec4(1.0); }
                """
            )
        ))
        let bounded = SceneResolvedMaterialFailure(
            phase: .uniform,
            code: .uniformDeclarationInvalid,
            details: (0..<10).map { "\($0):" + String(repeating: "x", count: 200) }
        )
        let stableCodes: [SceneResolvedMaterialFailure.Code] = [
            .resourceSnapshotUnresolved,
            .textureBindingInvalid, .texturePurposeUnproven, .textureMetadataIncomplete,
            .shaderPreparationFailed, .samplerBindingOrderInvalid,
            .samplerBindingDuplicateSlot, .samplerBindingIdentityMismatch,
            .samplerInternalTargetUnsupported, .activePassUnsupported,
            .samplerVariantSchemaDivergence,
            .authoredSamplerSchemaInvalid, .shaderFrontendFailed,
            .uniformBindingInvalid, .uniformContributorPolicyUnproven,
            .uniformScriptAttachmentUnproven, .colorContractUnproven,
            .frameSnapshotMismatch, .identityInvariant,
            .variantSelectionReachabilityIdentityInvariant,
            .variantSelectionKeyInvariant, .variantSelectionUnexpectedFailure,
            .finalizerUnexpectedFailure,
            .textureReadinessIdentityInvariant, .textureVariantKeyIdentityInvariant,
            .graphRoleIdentityInvariant, .programAssemblyIdentityInvariant,
        ]
        let stablePhases: [SceneResolvedMaterialFailure.Phase] = [
            .preparation, .frontend, .color,
        ]
        var result: [String: Bool] = [
            "eightSlotsPreserved": projected?.textureSlots.count == 8,
            "holesPreserved": [0, 2, 5, 7].allSatisfy {
                projected?.textureSlots[$0] == nil
            },
            "precedenceLowToHigh": candidateTokens == [
                "asset:textures/base.png", "property:skin", "graph:layerSource:42",
            ],
            "typedRequests": projected?.textureSlots[3]?.candidates.first.map {
                referenceToken($0.reference)
            } == "asset:masks/shape.png"
                && projected?.textureSlots[4]?.candidates.first.map {
                    referenceToken($0.reference)
                } == "system:$mediaThumbnail"
                && projected?.textureSlots[6]?.candidates.first.map {
                    referenceToken($0.reference)
                } == "property:tintTexture",
            "namedLayerTargetIsProvider": namedTemplate?.textureSlots[1]?
                .candidates.first.map { referenceToken($0.reference) }
                    == "named:42:a",
            "typedGraphRole": projected?.graphRole == expectedRole,
            "priorEffectOutputIsTypedIngress": chainedTemplate?.graphRole.effectInput
                == .effectOutput
                && chainedTemplate?.graphRole.bindings
                    == [.init(slot: 1, texture: .effectOutput)],
            "combosDeterministic": projected?.combos.map(\.name) == ["A_COMBO", "Z_COMBO"],
            "inheritedInactiveCombosTyped": inheritedInactive?
                .inheritedInactiveCombos == ["AUXILIARY", "ENABLEMASK"]
                && overlappingInactive == nil,
            "annotationDefaultStaysOutOfTemplate": annotationDefaultTemplate?.combos
                .map(\.name) == ["A_COMBO", "Z_COMBO"],
            "stateParsedOnly": template(compile(material(blending: "additive")))?
                .renderState.blending == .additive,
            "unknownFailsClosed": unknownFailsClosed,
            "InternalCheckerNotAuthorSelectable": internalSystemFailure?.code == .textureReferenceInvalid,
            "slotShapeFailsClosed": failure(compile(material(slots: emptyCandidateSlots)))?.code
                == .textureSlotsInvalid
                && failure(compile(material(slots: wrongIndexSlots)))?.code
                    == .textureSlotsInvalid
                && failure(compile(material(slots: Array(repeating: nil, count: 7))))?.code
                    == .textureSlotsInvalid,
            "staticExactBits": exactStaticBits,
            "exactScalarProjectionProven": exactScalarProjectionProven,
            "malformedScalarProjectionRejected":
                malformedScalarProjectionRejected,
            "materialOnlyStaticDoesNotRequireInstancePass":
                materialOnlyStatic?.uniformDeclarations.first?.name == "g_Static",
            "materialOnlyDynamicStillRequiresPassIdentity":
                materialOnlyDynamicFailure?.phase == .graph
                    && materialOnlyDynamicFailure?.boundedDetails
                        == ["pass-missing-for-dynamic-uniform"],
            "constantFallbackMergedWithDynamic": mergedDynamic,
            "multipleValueContributorsPreserved": duplicateDynamic?
                .uniformDeclarations.first.map { declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.valueContributors == [
                        .userProperty("legacy"), .userProperty("strength"),
                    ]
                        && value.scriptAttachments.isEmpty
                } == true,
            "scriptTimelinePreparedTargetProof": scriptTimelineProof,
            "unknownScriptTypedUnproven": unknownTimelineScript?
                .uniformDeclarations.first.map { declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.valueContributors == [.timeline]
                        && value.scriptAttachments == [.unproven]
                } == true,
            "boundedScriptNeedsExactProof": boundedScriptUnproven?
                .uniformDeclarations.first.map { declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.valueContributors.isEmpty
                        && value.scriptAttachments == [.unproven]
                } == true
                && boundedScriptWrongTarget?.uniformDeclarations.first.map {
                    declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.valueContributors.isEmpty
                        && value.scriptAttachments == [.unproven]
                } == true,
            "boundedScriptExactProofBecomesSoleValue": boundedScriptProven?
                .uniformDeclarations.first.map { declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.target == boundedScriptTarget
                        && value.valueContributors == [.sceneScript]
                        && value.scriptAttachments.isEmpty
                } == true,
            "boundedPropertyScriptNeedsExactProof": boundedPropertyScriptUnproven?
                .uniformDeclarations.first.map { declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.valueContributors.isEmpty
                        && value.scriptAttachments == [.unproven]
                } == true,
            "boundedPropertyScriptExactProofBecomesSoleValue":
                boundedPropertyScriptProven?.uniformDeclarations.first.map {
                    declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.target == boundedScriptTarget
                        && value.valueContributors == [.sceneScript]
                        && value.scriptAttachments.isEmpty
                } == true,
            "boundedNullUserScriptNeedsExactProof": boundedNullUserScriptUnproven?
                .uniformDeclarations.first.map { declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.valueContributors.isEmpty
                        && value.scriptAttachments == [.unproven]
                } == true,
            "colorUserScriptOwnsSingleValue": colorUserProven?.valueContributors == [.sceneScript]
                && colorUserProven?.scriptAttachments.isEmpty == true,
            "colorUserUnprovenRemainsAttached": colorUserUnproven?.valueContributors == [.userProperty("palette")]
                && colorUserUnproven?.scriptAttachments == [.unproven],
            "colorUserMalformedRejected": colorUserBinding("", proven: true) == nil
                && colorUserBinding("pal\u{01}ette", proven: true) == nil
                && colorUserBinding("palette", proven: true, runtimeUser: "") == nil,
            "boundedNullUserScriptExactProofBecomesSoleValue":
                boundedNullUserScriptProven?.uniformDeclarations.first.map {
                    declaration in
                    guard case let .dynamic(value) = declaration.value else { return false }
                    return value.target == boundedScriptTarget
                        && value.valueContributors == [.sceneScript]
                        && value.scriptAttachments.isEmpty
                } == true,
            "observedPlayShapesRemainUnproven": [
                playOnlyTimelineScript, directPlayTimelineScript,
                extendedRestartScript,
            ].allSatisfy { template in
                template?.uniformDeclarations.first.map { declaration in
                    guard case let .dynamic(value) = declaration.value else {
                        return false
                    }
                    return value.valueContributors == [.timeline]
                        && value.scriptAttachments == [.unproven]
                } == true
            },
            "blockedGraphRejected": templateGraphRejection(blockedGraph)?.code == .graphBlocked,
            "invalidEffectIngressRejected": selfInputFailure?.code == .invalidGraph
                && foreignInputFailure?.code == .invalidGraph,
            "duplicateNodeRejected": templateGraphRejection(duplicateNodeGraph)?.code == .invalidGraph,
            "orphanNodeRejected": templateGraphRejection(orphanNodeGraph)?.code == .invalidGraph,
            "duplicatePartitionRejected": templateGraphRejection(duplicatePartitionGraph)?.code == .invalidGraph,
            "ownerMismatchRejected": templateGraphRejection(ownerMismatchGraph)?.code == .invalidGraph,
            "graphUniverseRejected": templateGraphRejection(invalidBindingGraph)?.code == .prunedResourceReferenced
                && failure(compile(material(slots: ghostSlots)))?.code
                    == .textureReferenceInvalid
                && failure(compile(material(slots: wrongBindingSlot)))?.code
                    == .textureReferenceInvalid,
            "assetVFSBoundaries": escapedAssets.allSatisfy {
                failure(compileAssetPath($0))?.code == .textureReferenceInvalid
            },
            "assetDriveLikeNamesRemainRelative": relativeAssetNames.allSatisfy { raw, canonical in
                guard let value = template(compileAssetPath(raw)),
                      let slot = value.textureSlots[0],
                      case let .asset(path)? = slot.candidates.first?.reference else { return false }
                return path.value == canonical
            },
            "shaderNormalizationMatchesLoader": shaderNormalization != nil,
            "shaderEscapesRejected": shaderEscapeFailures
                && failure(compile(
                    material(shaderPath: "effects/a"),
                    contract: contract("../effects/a")
                ))?.code == .shaderIdentityMismatch,
            "sourceGraphRequired": failure(compile(
                material(), contract: contract("effects/test", hasGraph: false)
            ))?.code == .shaderSourceGraphMissing,
            "malformedMetadataSkippedButPreserved": skippedMalformedMetadata?
                .shaderContract.diagnostics.map(\.code) == [.malformedAnnotation],
            "malformedSamplerMetadataRejected": unsafeMalformedSampler?.code
                == .shaderContractInvalid,
            "otherShaderDiagnosticsRejected": fatalShaderDiagnostic?.code
                == .shaderContractInvalid,
            "failureDetailsBounded": bounded.boundedDetails.count == 8
                && bounded.boundedDetails.allSatisfy { $0.count <= 160 },
            "finalizerFailuresStable": stableCodes.map(\.rawValue) == [
                "resourceSnapshotUnresolved",
                "textureBindingInvalid", "texturePurposeUnproven", "textureMetadataIncomplete",
                "shaderPreparationFailed", "samplerBindingOrderInvalid",
                "samplerBindingDuplicateSlot", "samplerBindingIdentityMismatch",
                "samplerInternalTargetUnsupported", "activePassUnsupported",
                "samplerVariantSchemaDivergence",
                "authoredSamplerSchemaInvalid", "shaderFrontendFailed",
                "uniformBindingInvalid", "uniformContributorPolicyUnproven",
                "uniformScriptAttachmentUnproven", "colorContractUnproven",
                "frameSnapshotMismatch", "identityInvariant",
                "variantSelectionReachabilityIdentityInvariant",
                "variantSelectionKeyInvariant", "variantSelectionUnexpectedFailure",
                "finalizerUnexpectedFailure",
                "textureReadinessIdentityInvariant", "textureVariantKeyIdentityInvariant",
                "graphRoleIdentityInvariant", "programAssemblyIdentityInvariant",
            ] && stablePhases.map(\.rawValue) == ["preparation", "frontend", "color"],
        ]
        result.merge(namedScalarClassifierContracts()) { _, new in new }
        result.merge(sourceContracts()) { _, new in new }
        result.merge(preparedMaterialPairChecks()) { _, new in new }
        result.merge(declaredTextureInputChecks(shader: contract("images/renamed"))) { _, new in new }
        result.merge(declaredFramebufferBindingChecks(shader: contract("images/renamed"))) { _, new in new }
        var payload: [String: Any] = result
        payload["scriptTimelineDeclarations"] = scriptTimelineRows.map { row -> [String: Any] in
            guard case let .dynamic(value)? = row.value?.uniformDeclarations.first?.value else {
                return ["case":row.label,"missing":true]
            }
            return ["case":row.label,"target":String(describing:value.target),
                "bindingKeys":value.authoredBindingKeys,"hasTimeline":row.hasTimeline,
                "contributors":value.valueContributors.map { String(describing:$0) },
                "attachments":value.scriptAttachments.map { String(describing:$0) },
                "primary":value.primaryValueContributor.map { String(describing:$0) } ?? "nil",
                "fallback":value.authoredFallback?.componentBitPatterns.map { Double(bitPattern:$0) } ?? []]
        }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}

import Foundation

// SceneEffectTextureInput comes from the shared SOURCES (real product type).

enum SceneTextureLoadPurpose: Hashable {
    case premultipliedColor
    case normal
    case mask
}
enum SceneTextureProviderIdentity: Hashable {
    case mediaThumbnailCurrent
    case mediaThumbnailPrevious
    case videoUserProperty(property: SceneUserPropertyTextureIdentity,
                           sourceIncarnation: UUID, lifecycleEpoch: UInt64)
}
enum SceneTextureResourceIdentity: Hashable {
    case file
    case provider(SceneTextureProviderIdentity)
}
struct SceneTextureCandidate {
    let identity: SceneTextureResourceIdentity
    let purpose: SceneTextureLoadPurpose
}
struct SceneSystemProviderTextureIdentity: Hashable {
    let name: String
    let purpose: SceneTextureLoadPurpose
    var reportToken: String { name }
}
struct SceneUserPropertyTextureIdentity: Hashable {
    let propertyKey: String
    let purpose: SceneTextureLoadPurpose
    init?(propertyKey: String, purpose: SceneTextureLoadPurpose) {
        guard !propertyKey.isEmpty else { return nil }
        self.propertyKey = propertyKey
        self.purpose = purpose
    }
    var reportToken: String { propertyKey }
}
enum SceneFrameTextureIdentity: Hashable {
    case namedLayerTarget(SceneNamedTextureReference)
    case system(SceneSystemProviderTextureIdentity)
    case materialUserProperty(SceneUserPropertyTextureIdentity)
}
struct SceneVFSAssetPath: Hashable, Sendable {
    let value: String
    init?(_ rawValue: String) {
        let normalized = rawValue.replacingOccurrences(of: "\\", with: "/")
            .lowercased()
        guard !normalized.isEmpty else { return nil }
        value = normalized
    }
}
struct SceneAssetTextureIdentity: Hashable, Sendable {
    let path: SceneVFSAssetPath
    let purpose: SceneTextureLoadPurpose
    init(path: SceneVFSAssetPath, purpose: SceneTextureLoadPurpose) {
        self.path = path; self.purpose = purpose
    }
    init?(virtualPath: String, purpose: SceneTextureLoadPurpose) {
        guard let path = SceneVFSAssetPath(virtualPath) else { return nil }
        self.path = path; self.purpose = purpose
    }
}
enum SceneStockTextureSemanticRegistry {
    static func isNeutralColorCarrier(_ path: SceneVFSAssetPath) -> Bool {
        path.value == "util/white"
    }

    // Mirrors the product registry's normal-purpose stock entry.
    static func purpose(
        for path: SceneVFSAssetPath
    ) -> SceneTextureLoadPurpose? {
        switch path.value {
        case "effects/waterripplenormal": .normal
        default: nil
        }
    }
}

enum SceneBaseMaterialColorModulationCompiler {
    struct Binding {
        let modelPath: String
        let sourceLayerID: Int
        let materialPath: String
        let colorKey: String
        let scriptSource: String?
        let scriptProperties: [String: SceneJSONValue]
        let authoredColor: SIMD3<Double>
        var alphaKey: String? = nil
        var authoredAlpha: Float = 1
        var alphaUserPropertyKey: String? = nil
        var scalarUserPropertyKeys: [String: String] = [:]
        var authoredOnlyUniforms: Set<String> = []
        var canLowerToCompositor: Bool = true
        var alphaPropertyTarget: SceneDynamicTarget? {
            guard alphaUserPropertyKey != nil, let alphaKey else { return nil }
            return .materialConstant(layerID: sourceLayerID, passIndex: 0,
                name: alphaKey, materialPath: materialPath)
        }
        var colorUserPropertyKey: String? = nil
        var colorPropertyTarget: SceneDynamicTarget? {
            guard colorUserPropertyKey != nil else { return nil }
            return .materialConstant(layerID: sourceLayerID, passIndex: 0,
                name: colorKey, materialPath: materialPath)
        }
        var colorBindingPath: [SceneUserPropertyPathComponent] {
            [.key("materials"), .key(materialPath), .key("passes"), .index(0),
             .key("constantshadervalues"), .key(colorKey)]
        }
    }
}

enum SceneShaderUserValueKind { case null, string, number, object }
struct SceneDocument {
    struct ShaderValue {
        var rawValue: String = ""
        let userBinding: String?
        let components: [Double]?
        var userValueKind: SceneShaderUserValueKind? = nil
        var scriptSource: String? = nil
        var scriptProperties: [String: SceneJSONValue]? = nil
        var timeline: Int? = nil
        var timelineDiagnostics: [String] = []
        var bindingKeys: [String] = []
    }
    struct SceneLayerMaterialInstance {
        let id: Int?
        let textureSlots: [String?]
        let userTextureInputs: [SceneEffectTextureInput?]
        let hasUserTextureOverride: Bool
        let combos: [String: Int]
        let unknownKeys: [String]
        let isMalformed: Bool
        var scalarShaderValues: [String: ShaderValue]? = nil
    }
}

struct SceneRenderDescriptor {
    struct ModelMaterialLink {
        let modelPath: String
        let materialPath: String?
        var proceduralSolidSource: SceneMaterialRenderState.ProceduralSolidSource? = nil
    }
    struct MaterialPassDescriptor {
        let materialPath: String
        var passIndex: Int = 0
        var staticModelMaterialBindings: SceneStaticModelMaterialBindings? = nil
        var shaderPath: String? = nil
        var combos: [String: Int] = [:]
        let textureSlots: [String?]
        let userTextureInputs: [SceneEffectTextureInput?]
        var constantShaderValues: [String: SceneDocument.ShaderValue] = [:]
        var texturePaths: [String] = []
        var userShaderValues: [String: String] = [:]
        var blending: String? = nil
        var depthTest: String? = nil
        var depthWrite: String? = nil
        var cullMode: String? = nil
        var alphaWriting: String? = nil
    }
    struct EffectDescriptor {
        struct PassDescriptor {
            let textureSlots: [String?]
            let userTextureInputs: [SceneEffectTextureInput?]
            let combos: [String: Int]
            let constantShaderValues: [String: SceneDocument.ShaderValue]
        }
        let file: String
        var visible: Bool?
        let passes: [PassDescriptor]
    }
    struct Layer {
        let id: Int
        let puppetMeshPath: String? = nil
        let parentID: Int? = nil
        let utilityLayer: Int? = nil
        var dependencyLayerIDs: [Int] = []
        let authoredDependencies: [Int] = []
        let childLayerIDs: [Int] = []
        let colorBlendMode: Int? = nil
        let usesPerspective: Bool? = nil
        let staticModelPath: String? = nil
        let contentKind: String
        let imagePath: String?
        var effects: [EffectDescriptor]
        var proceduralSolidSource: SceneMaterialRenderState.ProceduralSolidSource? = nil
        var visible: Bool? = nil
        var isImageRenderable: Bool { contentKind == "image" || contentKind == "solid" }
    }
    var layers: [Layer]
    let hdrEnabled = false
    let modelMaterialLinks: [ModelMaterialLink]
    let materialPasses: [MaterialPassDescriptor]
    var preparedImageMaterialStatesByModelPath: [String: SceneMaterialRenderState]? = nil
    let texturePropertyKeys: [String]
}


enum SceneScriptBindingValueType { case boolean, number }
struct SceneScriptBindingOwner {
    enum Kind { case effect, object }
    let kind: Kind
    let objectID: Int?
    let effectIndex: Int?
}
enum SceneScriptBindingPathComponent { case key(String), index(Int) }
struct SceneScriptBindingIR {
    let source: String
    let owner: SceneScriptBindingOwner
    let properties: [String: SceneJSONValue]
    let valueType: SceneScriptBindingValueType
    let targetKey: String
    var targetPath: [SceneScriptBindingPathComponent] = []
}
struct SceneScriptSourceEvidenceIR {
    let source: String
    let owner: SceneScriptBindingOwner
    let targetKey: String
    let wrapperKeys: [String]
}

func effect(
    path: String = "effects/blend/effect.json",
    visible: Bool? = true,
    identity: String = "$mediaThumbnail",
    multiply: Double = 1,
    alpha: Double = 1
) -> SceneRenderDescriptor.EffectDescriptor {
    .init(
        file: path,
        visible: visible,
        passes: [.init(
            textureSlots: [nil, "authored/fallback"],
            userTextureInputs: [nil, .init(kind: .system, value: identity)],
            combos: ["BLENDMODE": 0, "TRANSFORMREPEAT": 2],
            constantShaderValues: [
                "multiply": .init(userBinding: nil, components: [multiply]),
                "alpha": .init(userBinding: nil, components: [alpha]),
            ]
        )]
    )
}

let visibilitySource = """
// comments do not change the exact stock event contract
'use strict';
// Workshop exports may carry inert package provenance before the handler.
export let __workshopId = '9876543210';
export function mediaThumbnailChanged(event) {
    thisObject.visible = event.hasThumbnail;
}
"""
let directBinding = SceneScriptBindingIR(
    source: visibilitySource,
    owner: .init(kind: .effect, objectID: 20, effectIndex: 0),
    properties: ["unrelatedUserCondition": .bool(true)],
    valueType: .boolean,
    targetKey: "visible"
)
let timedBinding = SceneScriptBindingIR(
    source: """
    export let __workshopId = '2468135790';
    var lastHideEvent;
    export function mediaThumbnailChanged(event) {
        if (lastHideEvent) {
            lastHideEvent();
            lastHideEvent = undefined;
        }
        thisObject.visible = event.hasThumbnail;
        if (event.hasThumbnail) {
            lastHideEvent = engine.setTimeout(() => {
                thisObject.visible = false;
            }, 1000);
        }
    }
    """,
    owner: .init(kind: .effect, objectID: 30, effectIndex: 0),
    properties: [:],
    valueType: .boolean,
    targetKey: "visible"
)
let unsupportedBinding = SceneScriptBindingIR(
    source: visibilitySource + "\nexport let metadata = 'different topology';",
    owner: .init(kind: .effect, objectID: 40, effectIndex: 0),
    properties: [:],
    valueType: .boolean,
    targetKey: "visible"
)
let combinedEvidence = SceneScriptSourceEvidenceIR(
    source: visibilitySource,
    owner: .init(kind: .effect, objectID: 40, effectIndex: 0),
    targetKey: "visible",
    wrapperKeys: ["script", "user", "value"]
)
let unsupportedCombinedEvidence = SceneScriptSourceEvidenceIR(
    source: visibilitySource,
    owner: .init(kind: .effect, objectID: 50, effectIndex: 0),
    targetKey: "visible",
    wrapperKeys: ["script", "user", "value", "unknown"]
)
let current = SceneEffectTextureInput(kind: .system, value: "$mediaThumbnail")
let previous = SceneEffectTextureInput(kind: .system, value: "$mediaPreviousThumbnail")
let futureCurrent = SceneEffectTextureInput(kind: .unknown, value: "$mediaThumbnail")
let customCover = SceneEffectTextureInput(kind: .property, value: "customCover")
let malformedCustomCover = SceneEffectTextureInput(
    kind: .unknown, value: "customCover"
)
let undeclaredCover = SceneEffectTextureInput(
    kind: .property, value: "undeclaredCover"
)
let currentInstance = SceneDocument.SceneLayerMaterialInstance(
    id: 7,
    textureSlots: ["util/white"],
    userTextureInputs: [current],
    hasUserTextureOverride: true,
    combos: ["version": 2],
    unknownKeys: [],
    isMalformed: false
)
let previousInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["util/white"], userTextureInputs: [previous],
    hasUserTextureOverride: true, combos: [:], unknownKeys: [], isMalformed: false
)
let badSlotInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["base", "mask"],
    userTextureInputs: [nil, current], hasUserTextureOverride: true,
    combos: [:], unknownKeys: [],
    isMalformed: false
)
let badPreviousSlotInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["base", "mask"],
    userTextureInputs: [nil, previous], hasUserTextureOverride: true,
    combos: [:], unknownKeys: [], isMalformed: false
)
let emptyOverrideInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["fallback"], userTextureInputs: [],
    hasUserTextureOverride: true, combos: [:], unknownKeys: [],
    isMalformed: false
)
let nonNeutralSolidInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["util/black"], userTextureInputs: [current],
    hasUserTextureOverride: true, combos: [:], unknownKeys: [],
    isMalformed: false
)
let customCoverInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["fallback"], userTextureInputs: [customCover],
    hasUserTextureOverride: true, combos: [:], unknownKeys: [],
    isMalformed: false
)
let litInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["fallback"], userTextureInputs: [],
    hasUserTextureOverride: true, combos: ["LIGHTING": 1], unknownKeys: [],
    isMalformed: false
)
let litNoComboInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["fallback"], userTextureInputs: [],
    hasUserTextureOverride: true, combos: [:], unknownKeys: [],
    isMalformed: false
)
let litNormalSlotInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["fallback", "effects/waterripplenormal"],
    userTextureInputs: [], hasUserTextureOverride: true, combos: [:],
    unknownKeys: [], isMalformed: false
)
let litTierTwoInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["fallback"], userTextureInputs: [],
    hasUserTextureOverride: true, combos: ["LIGHTING": 2], unknownKeys: [],
    isMalformed: false
)
let litNormalInstance = SceneDocument.SceneLayerMaterialInstance(
    id: nil, textureSlots: ["fallback", "effects/waterripplenormal"],
    userTextureInputs: [], hasUserTextureOverride: true,
    combos: ["LIGHTING": 1], unknownKeys: [], isMalformed: false
)
let descriptor = SceneRenderDescriptor(layers: [
    .init(
        id: 10, contentKind: "image", imagePath: "models/cover.json",
        effects: [effect()]
    ),
    .init(
        id: 20, contentKind: "solid", imagePath: "models/solid.json",
        effects: [effect(path: "effects/workshop/fixture/blend/effect.json", visible: true)]
    ),
    .init(
        id: 30, contentKind: "solid", imagePath: "models/previous.json",
        effects: [effect(visible: true)], proceduralSolidSource: .neutral
    ),
    .init(
        id: 40, contentKind: "image", imagePath: "models/bad-slot.json",
        effects: [effect(identity: "$unclaimedMediaTexture")]
    ),
    .init(
        id: 50, contentKind: "image", imagePath: "models/multi.json",
        effects: [effect(multiply: 0.5)]
    ),
    .init(
        id: 60, contentKind: "image", imagePath: "models/plain.json",
        effects: [effect(path: "effects/color/effect.json")]
    ),
    .init(
        id: 70, contentKind: "text", imagePath: nil,
        effects: [effect()]
    ),
    .init(
        id: 80, contentKind: "image", imagePath: "models/mismatch.json",
        effects: [effect()]
    ),
    .init(
        id: 90, contentKind: "image", imagePath: "models/future.json",
        effects: [effect()]
    ),
    .init(
        id: 100, contentKind: "solid", imagePath: "models/non-neutral.json",
        effects: [effect()], proceduralSolidSource: .neutral
    ),
    .init(
        id: 110, contentKind: "solid", imagePath: "models/stock-absent.json",
        effects: [effect()], proceduralSolidSource: .neutral
    ),
    .init(
        id: 120, contentKind: "solid", imagePath: "models/solid-multi.json",
        effects: [effect()]
    ),
    .init(
        id: 130, contentKind: "solid", imagePath: "models/solid-nil.json",
        effects: [effect()]
    ),
    .init(
        id: 140, contentKind: "solid", imagePath: "models/solid-mismatch.json",
        effects: [effect()]
    ),
    .init(
        id: 150, contentKind: "image", imagePath: "models/previous-bad-slot.json",
        effects: [effect()]
    ),
    .init(
        id: 160, contentKind: "image", imagePath: "models/previous-multi.json",
        effects: [effect()]
    ),
    .init(
        id: 170, contentKind: "image", imagePath: "models/property.json",
        effects: [effect()]
    ),
    .init(
        id: 180, contentKind: "image", imagePath: "models/property-instance.json",
        effects: [effect()]
    ),
    .init(
        id: 190, contentKind: "image", imagePath: "models/property-bad-slot.json",
        effects: [effect()]
    ),
    .init(
        id: 200, contentKind: "image", imagePath: "models/property-undeclared.json",
        effects: [effect()]
    ),
    .init(
        id: 210, contentKind: "image", imagePath: "models/property-malformed.json",
        effects: [effect()]
    ),
    .init(
        id: 220, contentKind: "image", imagePath: "models/provider-mixed.json",
        effects: [effect()]
    ),
    .init(
        id: 300, contentKind: "image", imagePath: "models/lit.json",
        effects: [effect()]
    ),
    .init(
        id: 301, contentKind: "image", imagePath: "models/lit-no-combo.json",
        effects: [effect()]
    ),
    .init(
        id: 302, contentKind: "image", imagePath: "models/lit-shader.json",
        effects: [effect()]
    ),
    .init(
        id: 303, contentKind: "image", imagePath: "models/lit-normal-slot.json",
        effects: [effect()]
    ),
    .init(
        id: 304, contentKind: "image", imagePath: "models/lit-tier-two.json",
        effects: [effect()]
    ),
    .init(
        id: 305, contentKind: "image", imagePath: "models/lit-normal.json",
        effects: [effect()]
    ),
    .init(
        id: 306, contentKind: "text", imagePath: nil,
        effects: [effect()]
    ),
], modelMaterialLinks: [
    .init(modelPath: "models/cover.json", materialPath: "materials/cover.json"),
    .init(modelPath: "models/solid.json", materialPath: "materials/solid.json"),
    .init(modelPath: "models/bad-slot.json", materialPath: "materials/bad-slot.json"),
    .init(modelPath: "models/multi.json", materialPath: "materials/multi.json"),
    .init(modelPath: "models/plain.json", materialPath: "materials/plain.json"),
    .init(modelPath: "models/future.json", materialPath: "materials/future.json"),
    .init(modelPath: "models/solid-multi.json", materialPath: "materials/solid-multi.json"),
    .init(modelPath: "models/solid-nil.json", materialPath: "materials/solid-nil.json"),
    .init(
        modelPath: "models/solid-mismatch.json",
        materialPath: "materials/solid-mismatch.json"
    ),
    .init(
        modelPath: "models/previous-bad-slot.json",
        materialPath: "materials/previous-bad-slot.json"
    ),
    .init(
        modelPath: "models/previous-multi.json",
        materialPath: "materials/previous-multi.json"
    ),
    .init(modelPath: "models/property.json", materialPath: "materials/property.json"),
    .init(
        modelPath: "models/property-instance.json",
        materialPath: "materials/property-instance.json"
    ),
    .init(
        modelPath: "models/property-bad-slot.json",
        materialPath: "materials/property-bad-slot.json"
    ),
    .init(
        modelPath: "models/property-undeclared.json",
        materialPath: "materials/property-undeclared.json"
    ),
    .init(
        modelPath: "models/property-malformed.json",
        materialPath: "materials/property-malformed.json"
    ),
    .init(
        modelPath: "models/provider-mixed.json",
        materialPath: "materials/provider-mixed.json"
    ),
    .init(modelPath: "models/lit.json", materialPath: "materials/lit.json"),
    .init(
        modelPath: "models/lit-no-combo.json",
        materialPath: "materials/lit-no-combo.json"
    ),
    .init(
        modelPath: "models/lit-shader.json",
        materialPath: "materials/lit-shader.json"
    ),
    .init(
        modelPath: "models/lit-normal-slot.json",
        materialPath: "materials/lit-normal-slot.json"
    ),
    .init(
        modelPath: "models/lit-tier-two.json",
        materialPath: "materials/lit-tier-two.json"
    ),
    .init(
        modelPath: "models/lit-normal.json",
        materialPath: "materials/lit-normal.json"
    ),
], materialPasses: [
    .init(
        materialPath: "materials/cover.json", textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/solid.json", textureSlots: ["util/white"],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/bad-slot.json", textureSlots: ["base", "mask"],
        userTextureInputs: [nil, nil]
    ),
    .init(
        materialPath: "materials/multi.json", textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/multi.json", textureSlots: ["other"],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/plain.json", textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/future.json", textureSlots: ["fallback"],
        userTextureInputs: [futureCurrent]
    ),
    .init(
        materialPath: "materials/solid-multi.json", textureSlots: ["util/white"],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/solid-multi.json", textureSlots: ["util/white"],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/solid-nil.json", textureSlots: [nil],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/solid-mismatch.json", textureSlots: ["util/black"],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/previous-bad-slot.json", textureSlots: ["base", "mask"],
        userTextureInputs: [nil, nil]
    ),
    .init(
        materialPath: "materials/previous-multi.json", textureSlots: ["fallback"],
        userTextureInputs: [previous]
    ),
    .init(
        materialPath: "materials/previous-multi.json", textureSlots: ["other"],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/property.json", textureSlots: ["fallback"],
        userTextureInputs: [customCover]
    ),
    .init(
        materialPath: "materials/property-instance.json", textureSlots: ["fallback"],
        userTextureInputs: [nil]
    ),
    .init(
        materialPath: "materials/property-bad-slot.json",
        textureSlots: ["base", "fallback"], userTextureInputs: [nil, customCover]
    ),
    .init(
        materialPath: "materials/property-undeclared.json",
        textureSlots: ["fallback"], userTextureInputs: [undeclaredCover]
    ),
    .init(
        materialPath: "materials/property-malformed.json",
        textureSlots: ["fallback"], userTextureInputs: [malformedCustomCover]
    ),
    .init(
        materialPath: "materials/provider-mixed.json",
        textureSlots: ["fallback", "mask"],
        userTextureInputs: [current, customCover]
    ),
    .init(
        materialPath: "materials/lit.json", textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/lit-no-combo.json", textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/lit-shader.json",
        shaderPath: "shaders/custom.frag",
        textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/lit-normal-slot.json",
        textureSlots: ["fallback"], userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/lit-tier-two.json", textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
    .init(
        materialPath: "materials/lit-normal.json", shaderPath: "genericimage2", textureSlots: ["fallback"],
        userTextureInputs: [current]
    ),
], texturePropertyKeys: ["customCover"])
let program = SceneBaseMaterialProviderBindingCompiler.compile(
    descriptor: descriptor,
    materialInstancesByLayerID: [
        20: currentInstance,
        30: previousInstance,
        40: badSlotInstance,
        60: emptyOverrideInstance,
        70: currentInstance,
        80: currentInstance,
        100: nonNeutralSolidInstance,
        110: currentInstance,
        120: currentInstance,
        130: currentInstance,
        140: currentInstance,
        150: badPreviousSlotInstance,
        180: customCoverInstance,
        300: litInstance,
        301: litNoComboInstance,
        302: litInstance,
        303: litNormalSlotInstance,
        304: litTierTwoInstance,
        305: litNormalInstance,
        306: litInstance,
    ],
    scriptBindings: [directBinding, timedBinding, unsupportedBinding]
, materialPropertyTargets: [])
func shortcutProviderCollisionChecks() -> [String: Bool] {
    var checks: [String: Bool] = [:]
    for (label, name) in [("system-name", "$mediaThumbnail"), ("property-name", "customCover")] {
        let input = SceneEffectTextureInput.parse(["type": "usershortcut", "name": name])!
        for useInstance in [false, true] {
            let layer = SceneRenderDescriptor.Layer(id: 801, contentKind: "solid",
                imagePath: "models/collision.json", effects: [])
            let instance = SceneDocument.SceneLayerMaterialInstance(id: nil,
                textureSlots: ["authored/fallback"], userTextureInputs: [input],
                hasUserTextureOverride: true, combos: [:], unknownKeys: [], isMalformed: false)
            let descriptor = SceneRenderDescriptor(layers: [layer], modelMaterialLinks: [
                .init(modelPath: "models/collision.json", materialPath: "materials/collision.json")],
                materialPasses: [.init(materialPath: "materials/collision.json",
                    textureSlots: ["authored/fallback"], userTextureInputs: useInstance ? [] : [input])],
                texturePropertyKeys: ["customCover"])
            let result = SceneBaseMaterialProviderBindingCompiler.compile(descriptor: descriptor,
                materialInstancesByLayerID: useInstance ? [801: instance] : [:],
                scriptBindings: [], materialPropertyTargets: [])
            checks[label + (useInstance ? "-instance" : "-material")] = input.kind == .userShortcut
                && result.baseMaterialBindings.isEmpty && result.rejectedBaseMaterialReasons.isEmpty
                && result.systemProviderDemands.isEmpty && result.userPropertyDemands.isEmpty
                && result.assetDemands.isEmpty
        }
    }
    return checks
}

func instanceFallbackChecks() -> [String: Bool] {
    func compile(_ path: String, slots: [String?]? = nil,
        combos: [String:Int] = ["version":2], neutral: Bool = true,
        stateOnlyPass: Bool = false, passes: [SceneRenderDescriptor.MaterialPassDescriptor]? = nil,
        provider: SceneEffectTextureInput = current, renamed: Bool = false) -> SceneBaseMaterialProviderBindingProgram {
        let model = renamed ? "models/renamed-cover.json" : "models/instanced-solid.json"
        let loaded = passes ?? (stateOnlyPass ? [.init(materialPath: "materials/renamed-state-only.json",
            shaderPath: "a-source-identity", textureSlots: [], userTextureInputs: [])] : [])
        let layer = SceneRenderDescriptor.Layer(id: 501, contentKind: "solid",
            imagePath: model, effects: [],
            proceduralSolidSource: neutral ? .neutral : nil)
        let instance = SceneDocument.SceneLayerMaterialInstance(id: 502,
            textureSlots: slots ?? [path], userTextureInputs: [provider],
            hasUserTextureOverride: true, combos: combos, unknownKeys: [], isMalformed: false)
        return SceneBaseMaterialProviderBindingCompiler.compile(descriptor: .init(layers:[layer],
            modelMaterialLinks: loaded.first.map { [.init(modelPath: model, materialPath: $0.materialPath)] } ?? [],
            materialPasses: loaded,
            texturePropertyKeys: []),
            materialInstancesByLayerID:[501:instance], scriptBindings:[], materialPropertyTargets:[])
    }
    let authored = compile("music")
    var checks = ["authoredAssetDemand": authored.assetDemands.count == 1
        && authored.assetDemands.first?.path.value == "music"
        && authored.assetDemands.first?.purpose == .premultipliedColor
        && authored.baseMaterialBindings[501]?.fallbackAsset == authored.assetDemands.first,
        "neutralWhiteKeepsOldCarrier": compile("util/white").assetDemands.isEmpty,
        "loadedStateOnlyMaterialKeepsNeutralWhite": compile("util/white", stateOnlyPass: true)
            .baseMaterialBindings[501] != nil,
        "loadedStateOnlyMaterialKeepsCustomFallback": compile("music", stateOnlyPass: true)
            .assetDemands.first?.path.value == "music",
        "passEmptyDoesNotGrantProceduralSource": compile("music", neutral: false)
            .baseMaterialBindings.isEmpty,
        "unprovenSourceWithMaterialRejected": compile("music", neutral: false, stateOnlyPass: true)
            .baseMaterialBindings.isEmpty]
    let builtin = SceneRenderDescriptor.MaterialPassDescriptor(materialPath: "materials/owned-default.json",
        shaderPath: "genericimage2", combos: ["VERSION":2], textureSlots: ["util/white"],
        userTextureInputs: [], texturePaths: ["util/white"], blending: "translucent",
        depthTest: "disabled", depthWrite: "disabled", cullMode: "nocull")
    for (label, provider) in [("current", current), ("previous", previous)] {
        let artwork = label == "current" ? "music" : "art/renamed-cover"
        var pass = builtin
        pass.shaderPath = label == "current" ? "genericimage2" : "GeNeRiCiMaGe4"
        pass.combos = label == "current" ? ["VERSION":2] : ["version":1]
        let result = compile(artwork, neutral: false, passes: [pass], provider: provider, renamed: true)
        let binding = result.baseMaterialBindings[501]
        checks["builtinNeutral-"+label] = binding?.provider == (label == "current" ? .current : .previous)
            && binding?.fallbackAsset?.path.value == artwork && result.assetDemands.count == 1
            && binding?.fallbackAsset?.purpose == .premultipliedColor
            && result.assetDemands.first == binding?.fallbackAsset
    }
    var unknown = builtin
    unknown.shaderPath = "effects/owned-source"
    let nonneutral = SceneRenderDescriptor.MaterialPassDescriptor(materialPath: builtin.materialPath,
        shaderPath: "genericimage2", textureSlots: ["art/base-color"], userTextureInputs: [])
    let extraSlot = SceneRenderDescriptor.MaterialPassDescriptor(materialPath: builtin.materialPath,
        shaderPath: "genericimage2", textureSlots: ["util/white", "mask"], userTextureInputs: [])
    var loadedVersion = builtin
    loadedVersion.combos = ["VERSION":3]
    var loadedBlend = builtin
    loadedBlend.combos = ["VERSION":2, "BLENDMODE":1]
    var loadedConstant = builtin
    loadedConstant.constantShaderValues = ["alpha": .init(rawValue: "0.5", userBinding: nil, components: [0.5])]
    var loadedDynamic = builtin
    loadedDynamic.userShaderValues = ["alpha": "coverAlpha"]
    for (label, passes) in [("source", [unknown]), ("nonneutral", [nonneutral]),
                            ("multi", [builtin, builtin]), ("extra-pass-slot", [extraSlot]),
                            ("version", [loadedVersion]), ("blend", [loadedBlend]),
                            ("constant", [loadedConstant]), ("dynamic", [loadedDynamic])] {
        let result = compile("music", neutral: false, passes: passes)
        checks["reject-loaded-"+label] = result.baseMaterialBindings.isEmpty && result.assetDemands.isEmpty
    }
    checks["loadedValuesKeepExactFallback"] = [loadedVersion, loadedBlend, loadedConstant, loadedDynamic]
        .allSatisfy { compile("util/white", neutral: false, passes: [$0]).baseMaterialBindings[501] != nil }
    let wrongProvider = compile("music", neutral: false, passes: [builtin],
        provider: .init(kind: .path, value: current.value))
    checks["reject-provider-kind"] = wrongProvider.baseMaterialBindings.isEmpty && wrongProvider.assetDemands.isEmpty
    for path in ["effects/waterripplenormal", "$mediaThumbnail", "_rt_imageLayerComposite_42_a"] {
        checks["reject-"+path] = [compile(path), compile(path, neutral: false, passes: [builtin])]
            .allSatisfy { $0.baseMaterialBindings.isEmpty && $0.assetDemands.isEmpty }
    }
    checks.merge(namedBaseMaterialInstanceChecks()) { _, current in current }
    for combos in [["version":3],["unsupported":1]] {
        checks["reject-combos-"+String(describing:combos)] = [compile("music", combos: combos),
            compile("music", combos: combos, neutral: false, passes: [builtin])]
            .allSatisfy { $0.baseMaterialBindings.isEmpty && $0.assetDemands.isEmpty }
    }
    checks["extraAssetSlotRejected"] = [compile("music", slots:["music","mask"]),
        compile("music", slots:["music","mask"], neutral: false, passes:[builtin])]
        .allSatisfy { $0.baseMaterialBindings.isEmpty && $0.assetDemands.isEmpty }
    return checks
}
let inactiveMediaEffects = SceneInitialMediaEffectVisibilityProjection.initiallyInactiveOwners(
    scriptBindings: [unsupportedBinding, directBinding, timedBinding, timedBinding],
    sourceEvidence: [unsupportedCombinedEvidence, combinedEvidence, combinedEvidence]
)
let projected = SceneInitialMediaEffectVisibilityProjection.apply(
    to: descriptor, owners: inactiveMediaEffects
)
let litMaterialInstancesByLayerID: [
    Int: SceneDocument.SceneLayerMaterialInstance
] = [
    300: litInstance, 301: litNoComboInstance, 302: litInstance,
    303: litNormalSlotInstance, 304: litTierTwoInstance,
    305: litNormalInstance, 306: litInstance,
]
// Authored material JSON (schema observed in legal corpus), independent of
// layer instances: both supported built-in material versions are reachable.
let materialJSON = """
{"passes":[{"shader":"genericimage2","combos":{"LIGHTING":1},"textures":["albedo"]}]}
"""
let authoredPass = (try! JSONSerialization.jsonObject(with: Data(materialJSON.utf8))
    as! [String: Any])["passes"] as! [[String: Any]]
func materialLighting(shader: String, override: Int? = nil) -> Bool {
    let combos = authoredPass[0]["combos"] as! [String: Int]
    let pass = SceneRenderDescriptor.MaterialPassDescriptor(
        materialPath: "material.json", shaderPath: shader, combos: combos,
        textureSlots: ["albedo"], userTextureInputs: []
    )
    let instance = override.map { value in
        SceneDocument.SceneLayerMaterialInstance(
            id: nil, textureSlots: [], userTextureInputs: [],
            hasUserTextureOverride: false, combos: ["LIGHTING": value],
            unknownKeys: [], isMalformed: false
        )
    }
    return SceneBaseMaterialLightingProfileCompiler.profile(
        layer: descriptor.layers.first { $0.id == 300 }!,
        materialInstance: instance, materialPasses: [pass]
    , materialPropertyTargets: []).lightingEnabled
}
let authoredMaterialLighting = [
    materialLighting(shader: authoredPass[0]["shader"] as! String),
    materialLighting(shader: "genericimage4"),
    materialLighting(shader: "shaders/custom.frag"),
    materialLighting(shader: "genericimage2", override: 0),
    materialLighting(shader: "genericimage2", override: 1),
]
let directlyCompiledProfiles = SceneBaseMaterialLightingProfileCompiler
    .profiles(
        descriptor: descriptor,
        materialInstancesByLayerID: litMaterialInstancesByLayerID
    , materialPropertyTargets: [])
let lightingProfilesMatchDirectCompiler =
    directlyCompiledProfiles == program.lightingProfileByLayerID
func authoredNormal(_ slots: [String?], instanceSlots: [String?] = [],
    combo: Int? = nil, shader: String? = "genericimage2", lighting: Int = 1) -> String {
    let pass = SceneRenderDescriptor.MaterialPassDescriptor(materialPath: "normal.json",
        shaderPath: shader, combos: ["LIGHTING": lighting], textureSlots: slots, userTextureInputs: [])
    let instance = SceneDocument.SceneLayerMaterialInstance(id: nil, textureSlots: instanceSlots,
        userTextureInputs: [], hasUserTextureOverride: false,
        combos: combo.map { ["NORMALMAP": $0] } ?? [:], unknownKeys: [], isMalformed: false)
    return SceneBaseMaterialLightingProfileCompiler.profile(layer: descriptor.layers[0],
        materialInstance: instance, materialPasses: [pass], materialPropertyTargets: []).normalAsset?.path.value ?? "absent"
}
let authoredNormals = [
    authoredNormal(["albedo", "maps/authored.png"]),
    authoredNormal(["albedo", nil, "effects/waterripplenormal"]),
    authoredNormal(["albedo", "maps/authored.png"], instanceSlots: ["alternate", nil]),
    authoredNormal(["albedo", "maps/authored.png"], instanceSlots: [nil, "maps/override.png"]),
    authoredNormal(["albedo", "maps/authored.png"], combo: 0),
    authoredNormal(["albedo"], combo: 1),
    authoredNormal(["albedo", "maps/authored.png"], shader: "genericimage4"),
    authoredNormal(["albedo", "maps/authored.png"], shader: "custom"),
    authoredNormal(["albedo", "maps/authored.png"], lighting: 0),
    authoredNormal(["albedo", "maps/authored.png"], shader: nil),
]
let unsupportedNormal = SceneBaseMaterialLightingProfileCompiler.profile(
    layer: descriptor.layers[0], materialInstance: nil, materialPasses: [.init(
        materialPath: "normal.json", shaderPath: "genericimage2", combos: ["LIGHTING": 1],
        textureSlots: ["albedo", "fallback"], userTextureInputs: [nil, current])], materialPropertyTargets: [])
let unsupportedNormalReported: Bool
if case .unsupported = unsupportedNormal.normalSource { unsupportedNormalReported = true }
else { unsupportedNormalReported = false }
let missingNormalPass = SceneBaseMaterialLightingProfileCompiler.profile(
    layer: descriptor.layers[0], materialInstance: litNormalInstance, materialPasses: [], materialPropertyTargets: [])
func scalarProfile(_ shader: String?, material: [String:SceneDocument.ShaderValue] = [:], instance: [String:SceneDocument.ShaderValue] = [:]) -> [Float] {
    var pass = SceneRenderDescriptor.MaterialPassDescriptor(materialPath: "scalar", shaderPath: shader,
        combos: ["LIGHTING":1], textureSlots: ["albedo"], userTextureInputs: [])
    pass.constantShaderValues = material
    var overlay = litInstance
    overlay.scalarShaderValues = instance
    let profile = SceneBaseMaterialLightingProfileCompiler.profile(layer: descriptor.layers[0],
        materialInstance: overlay, materialPasses: [pass], materialPropertyTargets: [])
    return profile.scalarMaterial.map { [$0.x,$0.y] } ?? []
}
let scalarProfiles = [
    scalarProfile("genericimage2"), scalarProfile("genericimage4"), scalarProfile(nil),
    scalarProfile("genericimage2",material:["metallic":.init(userBinding:nil,components:[0]),"roughness":.init(userBinding:nil,components:[1])]),
    scalarProfile("genericimage4",material:["metallic":.init(userBinding:nil,components:[0.8])],instance:["roughness":.init(userBinding:nil,components:[0.2])]),
    scalarProfile("genericimage4",material:["metallic":.init(userBinding:nil,components:[0.8])],instance:["metallic":.init(userBinding:nil,components:[Double.nan])]),
    scalarProfile("genericimage2",material:["roughness":.init(userBinding:"live",components:[0.1])]),
    scalarProfile("genericimage2",material:["metallic":.init(userBinding:nil,components:[2]),"roughness":.init(userBinding:nil,components:[-1])]),
]
func declaredTextureProviderChecks() -> [String: Bool] {
    func provider(_ key: String, declared: Bool, instance: Bool) -> String? {
        let input = SceneEffectTextureInput.parse(key,
            declaredTexturePropertyKeys: declared ? [key] : [])
        let layer = SceneRenderDescriptor.Layer(id: 910, contentKind: "image",
            imagePath: "models/renamed-cover.json", effects: [])
        let overlay = SceneDocument.SceneLayerMaterialInstance(id: 911,
            textureSlots: ["assets/renamed-cover.png"], userTextureInputs: [input],
            hasUserTextureOverride: true, combos: [:], unknownKeys: [], isMalformed: false)
        let descriptor = SceneRenderDescriptor(layers: [layer], modelMaterialLinks: [
            .init(modelPath: "models/renamed-cover.json", materialPath: "materials/renamed-cover.json")],
            materialPasses: [.init(materialPath: "materials/renamed-cover.json",
                textureSlots: ["assets/renamed-cover.png"], userTextureInputs: instance ? [] : [input])],
            texturePropertyKeys: declared ? [key] : [])
        let result = SceneBaseMaterialProviderBindingCompiler.compile(descriptor: descriptor,
            materialInstancesByLayerID: instance ? [910: overlay] : [:],
            scriptBindings: [], materialPropertyTargets: [])
        return result.baseMaterialBindings[910]?.provider.reportToken
    }
    var checks: [String: Bool] = [:]
    for instance in [false, true] {
        let route = instance ? "Instance" : "Material"
        checks[route + "DeclaredUnderscore"] = provider("_1", declared: true, instance: instance) == "user-property:_1"
        checks[route + "RenamedDeclaration"] = provider("_otherCover", declared: true, instance: instance) == "user-property:_otherCover"
        checks[route + "UndeclaredUnderscore"] = provider("_1", declared: false, instance: instance) == nil
        checks[route + "DeclaredPath"] = provider("path.png", declared: true, instance: instance) == nil
        checks[route + "DeclaredRT"] = provider("_rt_FullFrameBuffer", declared: true, instance: instance) == nil
    }
    return checks
}
let result: [String: Any] = [
    "declaredTextureProviders": declaredTextureProviderChecks(),
    "shortcutCollisions": shortcutProviderCollisionChecks(),
    "preparedImageMaterials": preparedImageMaterialChecks(),
    "instanceFallback": instanceFallbackChecks(),
    "customAlpha": customMaterialAlphaChecks(),
    "customUserColor": customMaterialUserColorChecks(),
    "customUserScalars": customMaterialUserScalarChecks(),
    "scalarProfiles": scalarProfiles,
    "authoredNormals": authoredNormals,
    "normalAdmission": [unsupportedNormalReported, unsupportedNormal.normalAsset == nil,
        missingNormalPass.lightingEnabled, missingNormalPass.normalAsset == nil],
    "accepted": program.currentLayerIDs.sorted(),
    "previousAccepted": program.previousLayerIDs.sorted(),
    "authoredMaterialLighting": authoredMaterialLighting,
    "lightingProfiles": Dictionary(uniqueKeysWithValues:
        program.lightingProfileByLayerID.map { layerID, profile in
            (
                String(layerID),
                [
                    profile.lightingEnabled ? 1 : 0,
                    profile.normalAsset == nil ? 0 : 1,
                ]
            )
        }
    ),
    "lightingProfileNormalSlotPaths": Dictionary(uniqueKeysWithValues:
        program.lightingProfileByLayerID.map { layerID, profile in
            (String(layerID), profile.normalAsset?.path.value ?? "")
        }
    ),
    "lightingProfilesMatchDirectCompiler": lightingProfilesMatchDirectCompiler,
    "propertyAccepted": program.baseMaterialBindings.compactMap {
        if case .userProperty = $0.value.provider { return $0.key }
        return nil
    }.sorted(),
    "providers": Dictionary(uniqueKeysWithValues: program.baseMaterialBindings.map {
        (String($0.key), $0.value.provider.reportToken)
    }),
    "rejected": Dictionary(uniqueKeysWithValues: program.rejectedBaseMaterialReasons.map {
        (String($0.key), $0.value)
    }),
    "demands": program.systemProviderDemands.map { "\($0.name)" }.sorted(),
    "propertyDemands": program.userPropertyDemands.map(\.propertyKey).sorted(),
    "hasConsumers": program.hasConsumers,
    "report": program.reportLines(),
    "initialMediaOwners": inactiveMediaEffects.map { "\($0.layerID):\($0.effectIndex)" }.sorted(),
    "projected": Dictionary(uniqueKeysWithValues: projected.layers.map {
        (String($0.id), $0.effects[0].visible as Any)
    }),
]
let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
print(String(decoding: data, as: UTF8.self))

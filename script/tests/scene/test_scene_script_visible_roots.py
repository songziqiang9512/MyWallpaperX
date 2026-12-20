"""Typed/script visibility prepares supported trees without revealing them."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene'

HARNESS = r'''
import Foundation
struct SceneLayerDisplayScriptOwnership {
    let visible: Bool
    let alpha: Bool
    var isEmpty: Bool { !visible && !alpha }
    var fields: [String] { [] }
}
struct SceneRenderDescriptor {
    struct Camera {
        var authoredOrthographicProjectionActive: Bool? = nil
        var orthoWidth: Float? = nil
        var orthoHeight: Float? = nil
    }
    var camera = Camera()
    struct Utility {
        enum Kind: String { case composition, fullscreen, project }
        let kind: Kind
        var copyBackground = true
        var passthrough = false
        var framebufferSource: Bool? = nil
    }
    struct Effect { let visible: Bool }
    struct Layer {
        let id: Int
        var visible: Bool? = false
        var parentID: Int? = nil
        var childLayerIDs: [Int] = []
        var dependencyLayerIDs: [Int] = []
        var contentKind: String = "image"
        var utilityLayer: Utility? = nil
        var displayScriptOwnership: SceneLayerDisplayScriptOwnership? = nil
        var authoredDependencies: [Int] = []
        var effects: [Effect] = []
        var staticModelPath: String? = nil
        var particlePath: String? = nil
        var usesPerspective: Bool? = nil
        var renderSizeWH: [Float]? = nil
    }
    let layers: [Layer]
    var renderOrderLayerIDs: [Int] { layers.map(\.id) }
}
typealias SceneUtilityLayer = SceneRenderDescriptor.Utility
struct SceneDependencyRenderPlan {
    struct Reference {
        let consumerLayerID: Int, providerLayerID: Int
        var variant: SceneNamedTextureReference.Variant = .primary
    }
    var references: [Reference] = []
    var requiredEffectConsumerLayerIDs: Set<Int> = []
    var bindingsByConsumerLayerID: [Int: Int] = [:]
    var requiredProviderLayerIDs: Set<Int> = []
    var requiredGraphOutputProviderLayerIDs: Set<Int> = []
    var staticLayerSourcePassthroughBlockedLayerIDs: Set<Int> = []
}
@main enum Harness {
    static func target(_ id: Int) -> SceneDynamicTarget {
        .layer(layerID: id, field: .visibility)
    }
    static func ids(_ descriptor: SceneRenderDescriptor, candidates: Set<SceneDynamicTarget>,
                    scripts: Bool = false) -> [Int] {
        SceneDynamicLayerVisibilityRouteAdmission.targets(in: descriptor, candidates: candidates,
            hasScriptLayerAccess: scripts).compactMap {
            if case let .layer(id, .visibility) = $0 { return id }; return nil
        }.sorted()
    }
    static func negative(_ name: String) -> SceneRenderDescriptor {
        let layers: [SceneRenderDescriptor.Layer]
        switch name {
        case "duplicate": layers = [.init(id: 10), .init(id: 10)]
        case "cycle": layers = [.init(id: 10, parentID: 11, childLayerIDs: [11], contentKind: "container"),
                                 .init(id: 11, parentID: 10, childLayerIDs: [10], contentKind: "text")]
        case "missing-parent": layers = [.init(id: 10, parentID: 999, contentKind: "text")]
        case "missing-child": layers = [.init(id: 10, childLayerIDs: [999], contentKind: "container")]
        case "child-index-mismatch": layers = [.init(id: 10, contentKind: "container"),
                                               .init(id: 11, parentID: 10, contentKind: "text")]
        case "model", "particle", "utility":
            layers = [.init(id: 10, childLayerIDs: [11], contentKind: "container"),
                      .init(id: 11, parentID: 10,
                            contentKind: name == "utility" ? "composition" : name,
                            utilityLayer: name == "utility"
                                ? .init(kind: .composition, passthrough: true) : nil)]
        case "foreign-ancestor": layers = [.init(id: 10, parentID: 11, contentKind: "text"),
                                            .init(id: 11, childLayerIDs: [10], contentKind: "model")]
        default: fatalError("unknown owned fixture")
        }
        return .init(layers: layers)
    }
    static func composition(_ violation: String? = nil, kind: SceneRenderDescriptor.Utility.Kind = .composition,
                            particles: Bool = false) -> SceneRenderDescriptor {
        var ancestor = SceneRenderDescriptor.Layer(
            id: 90, visible: true, childLayerIDs: [100], contentKind: "container")
        var root = SceneRenderDescriptor.Layer(
            id: 100, parentID: 90, childLayerIDs: [110, 120], contentKind: kind.rawValue,
            utilityLayer: .init(kind: kind, copyBackground: false))
        var inner = SceneRenderDescriptor.Layer(
            id: 110, visible: true, parentID: 100, childLayerIDs: [111, 112],
            contentKind: kind.rawValue, utilityLayer: .init(kind: kind),
            effects: [.init(visible: false)])
        var image = SceneRenderDescriptor.Layer(id: 111, visible: true, parentID: 110,
            contentKind: particles ? "particle" : "image", particlePath: particles ? "renamed-child.json" : nil)
        let text = SceneRenderDescriptor.Layer(id: 112, parentID: 110, contentKind: "text")
        let solid = SceneRenderDescriptor.Layer(id: 120, visible: true, parentID: 100,
                                               contentKind: "solid")
        let peer = SceneRenderDescriptor.Layer(id: 130, visible: true, contentKind: "solid")
        switch violation {
        case "passthrough": root.utilityLayer?.passthrough = true
        case "dependency": root.dependencyLayerIDs = [130]
        case "authored-dependency": root.authoredDependencies = [130]
        case "inner-dependency": inner.dependencyLayerIDs = [130]
        case "inner-authored-dependency": inner.authoredDependencies = [130]
        case "inner-passthrough": inner.utilityLayer?.passthrough = true
        case "inner-kind": inner.contentKind = "fullscreen"
        case "particle", "model", "container": image.contentKind = violation!
        case "fullscreen":
            image.contentKind = "fullscreen"
            image.utilityLayer = .init(kind: .fullscreen)
        case "missing-parent": ancestor.childLayerIDs = []; root.parentID = 999
        case "child-index": inner.childLayerIDs = [111]
        case nil: break
        default: fatalError("unknown owned composition fixture")
        }
        let cohort: [SceneRenderDescriptor.Layer] = particles
            ? [.init(id: 132, contentKind: "particle", particlePath: "independent-particle.json")] : []
        return .init(layers: [ancestor, root, inner, image, text, solid, peer] + cohort)
    }
    static func particleTree(_ violation: String? = nil) -> SceneRenderDescriptor {
        var root = SceneRenderDescriptor.Layer(id: 200, childLayerIDs: [201, 204],
                                               contentKind: "container")
        var inner = SceneRenderDescriptor.Layer(id: 201, visible: true, parentID: 200,
                                                childLayerIDs: [202, 203], contentKind: "container")
        var first = SceneRenderDescriptor.Layer(id: 202, visible: true, parentID: 201,
                                                contentKind: "particle", particlePath: "owned.json")
        let second = SceneRenderDescriptor.Layer(id: 203, parentID: 201,
                                                 contentKind: "particle", particlePath: "owned.json")
        let solid = SceneRenderDescriptor.Layer(id: 204, visible: true, parentID: 200,
                                                contentKind: "solid")
        let peer = SceneRenderDescriptor.Layer(id: 205, visible: true, contentKind: "solid")
        var extras: [SceneRenderDescriptor.Layer] = []
        switch violation {
        case "missing-path": first.particlePath = nil
        case "effect": first.effects = [.init(visible: false)]
        case "particle-child":
            first.childLayerIDs = [206]; extras = [.init(id: 206, parentID: 202)]
        case "unlisted-child": extras = [.init(id: 206, parentID: 202)]
        case "composition":
            root.contentKind = "composition"
            root.utilityLayer = .init(kind: .composition, copyBackground: false)
        case "nested-composition":
            inner.contentKind = "composition"
            inner.utilityLayer = .init(kind: .composition, copyBackground: false)
        case "model-ancestor": root.contentKind = "model"
        case "missing-parent": first.parentID = 999
        case "child-index": inner.childLayerIDs = [202]
        case "cycle": root.parentID = 202; first.childLayerIDs = [200]
        case "duplicate": extras = [first]
        case nil: break
        default: fatalError("unknown owned particle fixture")
        }
        return .init(layers: [root, inner, first, second, solid, peer] + extras)
    }
    static func particleRequirements(_ descriptor: SceneRenderDescriptor,
                                     candidates: Set<SceneDynamicTarget>) -> [String: [Int]] {
#if PARTICLE_REQUIREMENTS_API
#if COMBINED_PREPARATION_API
        let values = SceneDynamicLayerVisibilityRouteAdmission.preparation(
            in: descriptor, candidates: candidates, hasScriptLayerAccess: false
        )
            .particleRequirements
#else
        let values = SceneDynamicLayerVisibilityRouteAdmission.particleRequirements(in: descriptor, candidates: candidates)
#endif
        return Dictionary(uniqueKeysWithValues: values.map { (String($0.key), $0.value.sorted()) })
#else
        // The pre-fix API has no stored relation. Run the same inputs without
        // inventing a replacement algorithm for that baseline.
        return [:]
#endif
    }
    static func lightTree(_ violation: String? = nil) -> SceneRenderDescriptor {
        let root = SceneRenderDescriptor.Layer(id: 800, childLayerIDs: [801, 802, 803],
                                                contentKind: "container")
        var first = SceneRenderDescriptor.Layer(id: 801, parentID: 800,
                                                 contentKind: "pointLight")
        let spot = SceneRenderDescriptor.Layer(id: 802, visible: true, parentID: 800,
                                                contentKind: "spotLight")
        let directional = SceneRenderDescriptor.Layer(id: 803, visible: true, parentID: 800,
                                                       contentKind: "directionalLight")
        let peer = SceneRenderDescriptor.Layer(id: 804, visible: true,
                                                contentKind: "pointLight")
        var extras: [SceneRenderDescriptor.Layer] = []
        switch violation {
        case "effect": first.effects = [.init(visible: true)]
        case "dependency": first.dependencyLayerIDs = [804]
        case "authored-dependency": first.authoredDependencies = [804]
        case "nonleaf":
            first.childLayerIDs = [805]
            extras = [.init(id: 805, parentID: 801, contentKind: "text")]
        case "model-subtree":
            first.contentKind = "model"; first.staticModelPath = "owned.mdl"
        case nil: break
        default: fatalError("unknown owned light fixture")
        }
        return .init(layers: [root, first, spot, directional, peer] + extras)
    }
    static func quadFacts() -> [String: Any] {
        var output: [String: Any] = [:]
        for (key, quadID, peerID) in [("sunrays", 100, 54), ("renamedBeam", 407, 819)] {
            let parentID: Int? = key == "renamedBeam" ? 408 : nil
            let parent: [SceneRenderDescriptor.Layer] = parentID.map {
                [.init(id: $0, visible: true, childLayerIDs: [quadID], contentKind: "container")]
            } ?? []
            let d = SceneRenderDescriptor(layers: parent + [
                .init(id: quadID, parentID: parentID, contentKind: "quad", effects: [.init(visible: true)]),
                .init(id: peerID, visible: true, contentKind: "particle", particlePath: "renamed.json")])
            let candidate: Set<SceneDynamicTarget> = [target(quadID)]
            let definition = SceneDynamicTargetDefinition(target: target(quadID),
                valueType: .bool, authoredValue: .bool(false))
            let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1,
                definitions: [definition], userValues: [target(quadID): .bool(true)]).snapshot
            output[key] = ["typed": ids(d, candidates: candidate),
                "scripts": ids(d, candidates: [], scripts: true),
                "preparation": SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
                    in: d, candidates: candidate).sorted(),
                "initiallyHidden": !SceneLayerVisibility.visibleLayerIDs(in: d).contains(quadID),
                "publishedVisible": SceneLayerVisibility.visibleLayerIDs(in: d, snapshot: snapshot).contains(quadID)]
        }
        var rejected: [String: Bool] = [:]
        for violation in ["children", "unlisted-child", "dependency", "authored-dependency", "duplicate", "utility"] {
            var quad = SceneRenderDescriptor.Layer(id: 100, contentKind: "quad",
                effects: [.init(visible: true)])
            var extras: [SceneRenderDescriptor.Layer] = []
            switch violation {
            case "children":
                quad.childLayerIDs = [110]; extras = [.init(id: 110, parentID: 100)]
            case "unlisted-child": extras = [.init(id: 110, parentID: 100)]
            case "dependency": quad.dependencyLayerIDs = [200]
            case "authored-dependency": quad.authoredDependencies = [200]
            case "duplicate": extras = [quad]
            case "utility": quad.utilityLayer = .init(kind: .fullscreen)
            default: fatalError("unknown owned quad violation")
            }
            let d = SceneRenderDescriptor(layers: [quad] + extras)
            rejected[violation] = ids(d, candidates: [target(100)]).isEmpty
                && SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
                    in: d, candidates: [target(100)]).isEmpty
        }
        output["rejected"] = rejected
        return output
    }
    static func main() throws {
        if CommandLine.arguments.count > 1 {
            let name = CommandLine.arguments[1]
            let kind: SceneRenderDescriptor.Utility.Kind = name.hasPrefix("project-") ? .project : .composition
            let isGroup = name.hasPrefix("composition-") || name.hasPrefix("project-")
            let descriptor = isGroup ? composition(String(name.dropFirst(kind.rawValue.count + 1)), kind: kind) : negative(name)
            let candidates: Set<SceneDynamicTarget> = isGroup
                ? [target(100), target(110), target(111), target(130)] : [target(10)]
            let targets = ids(descriptor, candidates: candidates)
            var output: [String: Any] = ["targets": targets]
#if PREPARATION_API
            output["preparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
                in: descriptor, candidates: [isGroup ? target(100) : target(10)]).sorted()
#endif
            print(String(data: try JSONSerialization.data(withJSONObject: output), encoding: .utf8)!)
            return
        }
        let d = SceneRenderDescriptor(layers: [
            .init(id: 1), .init(id: 2, visible: true),
            .init(id: 3, contentKind: "composition", utilityLayer: .init(kind: .composition)),
            .init(id: 4, visible: true, contentKind: "composition", utilityLayer: .init(kind: .composition)),
            .init(id: 5, parentID: 6), .init(id: 6, childLayerIDs: [5]),
            .init(id: 7, contentKind: "text"), .init(id: 8, contentKind: "solid"),
            .init(id: 9, contentKind: "particle")
        ])
        let leaf = target(1)
        let definition = SceneDynamicTargetDefinition(target: leaf, valueType: .bool, authoredValue: .bool(false))
        let shown = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1, definitions: [definition], sceneScriptValues: [leaf: .bool(true)]).snapshot
        let hidden = SceneDynamicSnapshotResolver().resolve(frameIndex: 2, generation: 2, definitions: [definition], sceneScriptValues: [leaf: .bool(false)]).snapshot
        let nested = SceneRenderDescriptor(layers: [
            .init(id: 10, childLayerIDs: [11, 14], contentKind: "container"),
            .init(id: 11, visible: true, parentID: 10, childLayerIDs: [12, 13], contentKind: "container"),
            .init(id: 12, visible: true, parentID: 11, contentKind: "text"),
            .init(id: 13, parentID: 11, contentKind: "image"),
            .init(id: 14, visible: true, parentID: 10, contentKind: "solid"),
            .init(id: 20, visible: true, contentKind: "solid")])
        let parentDefinition = SceneDynamicTargetDefinition(target: target(10), valueType: .bool,
                                                            authoredValue: .bool(false))
        func visible(_ value: Bool) -> [Int] {
            let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1,
                definitions: [parentDefinition], userValues: [target(10): .bool(value)]).snapshot
            return SceneLayerVisibility.visibleLayerIDs(in: nested, snapshot: snapshot).sorted()
        }
        var output: [String: Any] = [
            "scriptRoots": ids(d, candidates: [], scripts: true),
            "noScripts": ids(d, candidates: []),
            "typedOwner": ids(d, candidates: [leaf]),
            "authoredHidden": !SceneLayerVisibility.visibleLayerIDs(in: d, snapshot: .empty(frameIndex: 0)).contains(1),
            "shown": SceneLayerVisibility.visibleLayerIDs(in: d, snapshot: shown).contains(1),
            "hiddenAgain": !SceneLayerVisibility.visibleLayerIDs(in: d, snapshot: hidden).contains(1),
            "nestedTargets": ids(nested, candidates: [target(10), target(12)]),
            "nestedInitiallyHidden": visible(false), "nestedShown": visible(true),
            "nestedHiddenAgain": visible(false), "nestedShownAgain": visible(true)
        ]
        let lightDescriptor = lightTree()
        output["lightTargets"] = ids(lightDescriptor,
            candidates: Set((800...804).map(target)))
        output["lightScriptTargets"] = ids(lightDescriptor, candidates: [], scripts: true)
        output["lightNoOwnerTargets"] = ids(lightDescriptor, candidates: [])
        func visibleLights(parent: Bool, child: Bool? = nil) -> [Int] {
            var values: [SceneDynamicTarget: SceneDynamicValue] = [target(800): .bool(parent)]
            if let child { values[target(801)] = .bool(child) }
            let snapshot = SceneDynamicSnapshotResolver().resolve(
                frameIndex: 3, generation: 3,
                definitions: lightDescriptor.layers.map {
                    .init(target: target($0.id), valueType: .bool,
                          authoredValue: .bool($0.visible ?? true))
                }, sceneScriptValues: values
            ).snapshot
            return SceneLayerVisibility.visibleLayerIDs(in: lightDescriptor, snapshot: snapshot).sorted()
        }
        output["lightParentHidden"] = visibleLights(parent: false, child: true)
        output["lightParentShown"] = visibleLights(parent: true)
        output["lightChildShown"] = visibleLights(parent: true, child: true)
        output["lightParentHiddenAgain"] = visibleLights(parent: false, child: true)
        output["lightParentRestored"] = visibleLights(parent: true)
        output["lightAndModelTargets"] = ids(lightTree("model-subtree"),
            candidates: [target(800), target(801), target(804)])
        for violation in ["effect", "dependency", "authored-dependency", "nonleaf"] {
            output["lightReject-" + violation] = ids(lightTree(violation),
                candidates: [target(800), target(801), target(804)])
        }
#if PREPARATION_API
        output["lightPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: lightDescriptor, candidates: [target(800)]).sorted()
        output["lightLeafPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: lightDescriptor, candidates: [target(801)]).sorted()
        output["nestedPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: nested, candidates: [target(10)]).sorted()
        output["leafPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: nested, candidates: [target(12)]).sorted()
        let effectDescriptor = SceneRenderDescriptor(layers: [
            .init(id: 31, parentID: 32, effects: [.init(visible: false)]),
            .init(id: 32, childLayerIDs: [31], contentKind: "container"),
            .init(id: 40, visible: true, contentKind: "fullscreen", utilityLayer: .init(kind: .fullscreen),
                  effects: [.init(visible: false)]),
            .init(id: 41, visible: true, parentID: 42, contentKind: "fullscreen", utilityLayer: .init(kind: .fullscreen),
                  effects: [.init(visible: false)]),
            .init(id: 42, visible: true, childLayerIDs: [41], contentKind: "container")])
        let childEffect = SceneDynamicTarget.effectVisibility(layerID: 31, effectIndex: 0)
        let rootFullscreen = SceneDynamicTarget.effectVisibility(layerID: 40, effectIndex: 0)
        let childFullscreen = SceneDynamicTarget.effectVisibility(layerID: 41, effectIndex: 0)
        let allEffects: Set<SceneDynamicTarget> = [childEffect, rootFullscreen, childFullscreen]
        func dormant(_ plan: SceneDependencyRenderPlan) -> Set<SceneDynamicTarget> {
            SceneDirectBoolEffectVisibilityRouteAdmission.startupInactiveTargets(
                in: effectDescriptor, candidates: allEffects, visibleLayerIDs: [31, 40, 41],
                dependencyPlan: plan)
        }
        let dormantTargets = dormant(.init())
        output["childInactiveEffectAdmitted"] = dormantTargets.contains(childEffect)
        output["rootInactiveFullscreenAdmitted"] = dormantTargets.contains(rootFullscreen)
        output["childInactiveFullscreenRejected"] = !dormantTargets.contains(childFullscreen)
        output["childProviderEffectRejected"] = !dormant(.init(requiredProviderLayerIDs: [31])).contains(childEffect)
        output["childDependencyEffectCandidate"] = dormant(.init(requiredEffectConsumerLayerIDs: [31])).contains(childEffect)
        func inactiveComposition(_ violation: String?, kind: SceneRenderDescriptor.Utility.Kind,
                                 id: Int, copyBackground: Bool) -> [String: Bool] {
            let peer = id + 11, child = id + 29
            var root = SceneRenderDescriptor.Layer(id: id, visible: true,
                contentKind: kind.rawValue,
                utilityLayer: .init(kind: kind, copyBackground: copyBackground),
                effects: [.init(visible: false)])
            var plan = SceneDependencyRenderPlan()
            var extras: [SceneRenderDescriptor.Layer] = []
            switch violation {
            case "provider": plan.requiredProviderLayerIDs = [id]
            case "graph-output-provider": plan.requiredGraphOutputProviderLayerIDs = [id]
            case "effect-consumer": plan.requiredEffectConsumerLayerIDs = [id]
            case "self-primary": plan.references = [.init(consumerLayerID: id, providerLayerID: id)]
            case "self-secondary": plan.references = [.init(consumerLayerID: id, providerLayerID: id, variant: .secondary)]
            case "binding-consumer": plan.bindingsByConsumerLayerID = [id: peer]
            case "reference-consumer": plan.references = [.init(consumerLayerID: id, providerLayerID: peer)]
            case "blocked-source": plan.staticLayerSourcePassthroughBlockedLayerIDs = [id]
            case "dependency": root.dependencyLayerIDs = [peer]
            case "authored-dependency": root.authoredDependencies = [peer]
            case "passthrough": root.utilityLayer?.passthrough = true
            case "parent": root.parentID = peer
            case "child":
                root.childLayerIDs = [child]
                extras = [.init(id: child, visible: true, parentID: id)]
            case "unlisted-child": extras = [.init(id: child, visible: true, parentID: id)]
            case "wrong-utility-kind": root.utilityLayer = .init(kind: .fullscreen)
            case "missing-utility": root.utilityLayer = nil
            case nil: break
            default: fatalError("unknown inactive utility fixture")
            }
            let descriptor = SceneRenderDescriptor(layers: [root,
                .init(id: peer, visible: true, contentKind: "solid")] + extras)
            let effect = SceneDynamicTarget.effectVisibility(layerID: id, effectIndex: 0)
            let source = try? SceneUtilityLayerSourceRoute.resolve(layer: root, descriptor: descriptor).get()
            var facts = ["isolated": source?.usesIsolatedGroupTarget == true, "subtree": source?.capturesCompositionSubtree == true]
            for mode in ["direct", "script", "union"] {
                facts[mode] = SceneDirectBoolEffectVisibilityRouteAdmission.startupInactiveTargets(
                    in: descriptor, candidates: mode == "script" ? [] : [effect], visibleLayerIDs: [id],
                    dependencyPlan: plan, scriptOwnedCandidates: mode == "direct" ? [] : [effect]).contains(effect)
            }
            return facts
        }
        let invalidCompositionCases = ["provider", "graph-output-provider", "effect-consumer",
            "self-secondary", "binding-consumer", "reference-consumer", "blocked-source",
            "dependency", "authored-dependency", "parent",
            "unlisted-child", "wrong-utility-kind", "missing-utility"]
        let utilityCases: [(String, String?, Bool)] = [("main", nil, true), ("copy-off", nil, false),
            ("self-primary", "self-primary", true),
            ("child", "child", true), ("passthrough", "passthrough", true), ("passthrough-copy-off", "passthrough", false)]
        var inactiveUtilities: [String: [String: Bool]] = [:]
        for (kind, id) in [(SceneRenderDescriptor.Utility.Kind.composition, 700), (.composition, 9107),
                           (.project, 700), (.project, 9107)] {
            for (name, violation, copy) in utilityCases + invalidCompositionCases.map({ ($0, Optional($0), true) }) {
                inactiveUtilities["\(kind.rawValue):\(id):\(name)"] = inactiveComposition(
                    violation, kind: kind, id: id, copyBackground: copy)
            }
        }
        output["inactiveUtilities"] = inactiveUtilities
        func populatedInactiveComposition(_ violation: String? = nil,
                                          ids layerIDs: [Int] = [710, 713, 719],
                                          passthrough: Bool = true, particlePath: String? = nil) -> [String: Bool] {
            let owner = layerIDs[0], childID = layerIDs[1], peer = layerIDs[2]
            var root = SceneRenderDescriptor.Layer(id: owner, visible: true,
                childLayerIDs: [childID], contentKind: "composition",
                utilityLayer: .init(kind: .composition, passthrough: passthrough),
                effects: [.init(visible: false)])
            var child = SceneRenderDescriptor.Layer(id: childID, visible: true,
                parentID: owner, contentKind: particlePath == nil ? "solid" : "particle", particlePath: particlePath)
            var extra = SceneRenderDescriptor.Layer(id: peer, visible: true, contentKind: "solid")
            var plan = SceneDependencyRenderPlan()
            var ortho = true
            var nestedLeaves: [SceneRenderDescriptor.Layer] = []
            switch violation {
            case "nested": root.parentID = peer; extra.childLayerIDs = [owner]; extra.contentKind = "container"
            case "not-orthographic": ortho = false
            case "root-perspective": root.usesPerspective = true
            case "child-perspective": child.usesPerspective = true
            case "model-member": child.contentKind = "model"; child.staticModelPath = "models/owned.mdl"
            case "spot-light-member": child.contentKind = "spotLight"
            case "missing-child": root.childLayerIDs = [childID + 1]
            case "unlisted-child": root.childLayerIDs = []
            case "wrong-parent": child.parentID = peer
            case "cycle": root.parentID = childID; child.childLayerIDs = [owner]
            case "particle-effect":
                child.contentKind = "particle"; child.particlePath = "particles/own.json"; child.effects = [.init(visible: true)]
            case "active-effect": root.effects = [.init(visible: true)]
            case "nested-background", "nested-passthrough":
                child.contentKind = "composition"
                child.utilityLayer = .init(kind: .composition,
                    copyBackground: violation == "nested-background", passthrough: violation == "nested-passthrough")
                child.childLayerIDs = [childID + 1]
                nestedLeaves = [.init(id: childID + 1, visible: true, parentID: childID)]
            case "dependency": root.dependencyLayerIDs = [peer]
            case "authored-dependency": root.authoredDependencies = [peer]
            case "provider": plan.requiredProviderLayerIDs = [owner]
            case "graph-provider": plan.requiredGraphOutputProviderLayerIDs = [owner]
            case "effect-consumer": plan.requiredEffectConsumerLayerIDs = [owner]
            case "binding-consumer": plan.bindingsByConsumerLayerID = [owner: peer]
            case "reference-consumer": plan.references = [.init(consumerLayerID: owner, providerLayerID: peer)]
            case "blocked-source": plan.staticLayerSourcePassthroughBlockedLayerIDs = [owner]
            case "transparent-nonpassthrough":
                root.utilityLayer?.passthrough = false; root.utilityLayer?.copyBackground = false
            case "background-nonpassthrough": root.utilityLayer?.passthrough = false
            case nil: break
            default: fatalError("unknown populated inactive composition fixture")
            }
            var descriptor = SceneRenderDescriptor(layers: [child, extra, root] + nestedLeaves)
            descriptor.camera.authoredOrthographicProjectionActive = ortho
            let effect = SceneDynamicTarget.effectVisibility(layerID: owner, effectIndex: 0)
            let layerTarget = target(owner)
            func inactive(_ scriptOwned: Bool) -> Bool {
                SceneDirectBoolEffectVisibilityRouteAdmission.startupInactiveTargets(
                    in: descriptor, candidates: scriptOwned ? [] : [effect], visibleLayerIDs: [owner],
                    dependencyPlan: plan, scriptOwnedCandidates: scriptOwned ? [effect] : []
                ).contains(effect)
            }
            let source = try? SceneUtilityLayerSourceRoute.resolve(layer: root, descriptor: descriptor).get()
            return ["sourceAccepted": source != nil, "local": source?.usesAuthoredLocalSource == true,
                "layer": ids(descriptor, candidates: [layerTarget]).contains(owner),
                "preparesMembers": SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
                    in: descriptor, candidates: [layerTarget]) == Set([owner, childID]),
                "inactive": inactive(false), "scriptInactive": inactive(true)]
        }
        output["populatedInactiveComposition"] = populatedInactiveComposition()
        output["renamedPopulatedInactiveComposition"] = populatedInactiveComposition(ids: [9017, 2208, 3301])
        output["backgroundNonpassthrough"] = populatedInactiveComposition("background-nonpassthrough")
        output["transparentNonpassthrough"] = populatedInactiveComposition("transparent-nonpassthrough")
        output["particleNonpassthrough"] = populatedInactiveComposition(passthrough: false, particlePath: "particles/source.json")
        output["renamedParticleNonpassthrough"] = populatedInactiveComposition(ids: [9031, 2219, 3307],
            passthrough: false, particlePath: "particles/renamed/input.json")
        output["spotLightPassthrough"] = populatedInactiveComposition("spot-light-member")
        output["spotLightNonpassthrough"] = populatedInactiveComposition("spot-light-member", passthrough: false)
        output["renamedSpotLightSource"] = populatedInactiveComposition("spot-light-member", ids: [9123, 2231, 3317], passthrough: false)
        output["activeParticleNonpassthrough"] = populatedInactiveComposition("active-effect", passthrough: false,
            particlePath: "particles/source.json")
        output["viewportNonpassthrough"] = populatedInactiveComposition("not-orthographic", passthrough: false)
        output["modelPassthrough"] = populatedInactiveComposition("model-member")
        output["modelNonpassthrough"] = populatedInactiveComposition("model-member", passthrough: false)
        let commonInactiveNeighbors = ["nested", "missing-child", "unlisted-child",
            "wrong-parent", "cycle", "particle-effect", "dependency", "authored-dependency", "provider",
            "graph-provider", "effect-consumer", "binding-consumer", "reference-consumer", "blocked-source"]
        output["populatedInactiveNeighbors"] = Dictionary(uniqueKeysWithValues:
            [true, false].flatMap { passthrough in
                (commonInactiveNeighbors + (passthrough ? ["not-orthographic", "root-perspective", "child-perspective",
                    "nested-background", "nested-passthrough"] : [])).map {
                    ((passthrough ? "passthrough:" : "composition:") + $0,
                     populatedInactiveComposition($0, passthrough: passthrough))
                }
            })
#endif
        let modelParent = SceneRenderDescriptor.Layer(id: 80, childLayerIDs: [81], contentKind: "container")
        let modelLeaf = SceneRenderDescriptor.Layer(id: 81, parentID: 80, contentKind: "model", staticModelPath: "owned.mdl")
        let models = SceneRenderDescriptor(layers: [modelParent, modelLeaf])
        output["modelTargets"] = ids(models, candidates: [target(80), target(81)])
        output["modelScriptTargets"] = ids(models, candidates: [], scripts: true)
#if PREPARATION_API
        output["modelPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: models, candidates: [target(80)]).sorted()
#endif
        var invalidModels: [String: [Int]] = [:]
        for kind in ["missing-path", "effect", "dependency", "authored-dependency", "utility", "child", "missing-parent", "bad-parent-index", "model-parent", "cycle", "duplicate"] {
            var leaf = modelLeaf, parent = modelParent
            var extras: [SceneRenderDescriptor.Layer] = []
            switch kind {
            case "missing-path": leaf.staticModelPath = nil
            case "effect": leaf.effects = [.init(visible: false)]
            case "dependency": leaf.dependencyLayerIDs = [999]
            case "authored-dependency": leaf.authoredDependencies = [999]
            case "utility": leaf.utilityLayer = .init(kind: .composition)
            case "child": leaf.childLayerIDs = [82]; extras = [.init(id: 82, parentID: 81)]
            case "missing-parent": leaf.parentID = 999
            case "bad-parent-index": parent.childLayerIDs = []
            case "model-parent": parent.contentKind = "model"
            case "cycle": parent.parentID = 81; leaf.childLayerIDs = [80]
            default: extras = [leaf]
            }
            invalidModels[kind] = ids(.init(layers: [parent, leaf] + extras), candidates: [target(80), target(81)])
        }
        output["invalidModels"] = invalidModels
        let particles = particleTree()
        let particleCandidates: Set<SceneDynamicTarget> = [target(200), target(201),
            target(202), target(203), target(204), target(205)]
        output["particleTreeTargets"] = ids(particles, candidates: particleCandidates)
        output["scriptParticleTreeTargets"] = ids(particles, candidates: [], scripts: true)
        output["launchParticles"] = launchPreparation(particles, candidates: [target(200), target(202)])
        output["launchMalformed"] = launchPreparation(particleTree("duplicate"), candidates: [target(200), target(202), target(205)])
        output["launchScriptConstruction"] = launchPreparation(
            composition(kind: .project, particles: true), candidates: [], scripts: true
        )
        output["particleRequirements"] = particleRequirements(particles, candidates: particleCandidates)
        output["particleParentOnlyRequirements"] = particleRequirements(particles, candidates: [target(200)])
        output["particleLeafOnlyRequirements"] = particleRequirements(particles, candidates: [target(202)])
#if PREPARATION_API
        output["particleTreePreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: particles, candidates: [target(200)]).sorted()
        output["particleLeafPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: particles, candidates: [target(202)]).sorted()
#endif
        let particleParentDefinition = SceneDynamicTargetDefinition(
            target: target(200), valueType: .bool, authoredValue: .bool(false))
        func particleVisible(_ value: Bool) -> [Int] {
            let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1,
                definitions: [particleParentDefinition], userValues: [target(200): .bool(value)]).snapshot
            return SceneLayerVisibility.visibleLayerIDs(in: particles, snapshot: snapshot).sorted()
        }
        output["particleParentHidden"] = particleVisible(false)
        output["particleParentShown"] = particleVisible(true)
        let rootParticleEffect = SceneRenderDescriptor(layers: [
            .init(id: 210, contentKind: "particle", effects: [.init(visible: false)],
                  particlePath: "owned-root.json"),
            .init(id: 211, visible: true, contentKind: "solid")])
        output["rootParticleEffectTargets"] = ids(rootParticleEffect,
            candidates: [target(210), target(211)])
        output["rootParticleEffectRequirements"] = particleRequirements(rootParticleEffect,
            candidates: [target(210), target(211)])
#if PREPARATION_API
        output["rootParticleEffectPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: rootParticleEffect, candidates: [target(210)]).sorted()
#endif
        var invalidParticles: [String: [String: Any]] = [:]
        for violation in ["missing-path", "effect", "particle-child", "unlisted-child", "composition",
                          "nested-composition", "model-ancestor", "missing-parent", "child-index", "cycle", "duplicate"] {
            let descriptor = particleTree(violation)
            let candidates: Set<SceneDynamicTarget> = [target(200), target(202), target(205)]
            var result: [String: Any] = ["targets": ids(descriptor, candidates: candidates),
                "requirements": particleRequirements(descriptor, candidates: candidates)]
#if PREPARATION_API
            result["preparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
                in: descriptor, candidates: [target(200), target(202)]).sorted()
#endif
            invalidParticles[violation] = result
        }
        output["invalidParticles"] = invalidParticles
        for (key, kind, particles) in [("composition", SceneRenderDescriptor.Utility.Kind.composition, false),
                                       ("compositionParticle", .composition, true), ("projectParticle", .project, true)] {
            let groups = composition(kind: kind, particles: particles)
            let groupTargets = Set(([90, 100, 110, 111, 112, 120] + (particles ? [132] : [])).map(target))
            let cohort: Set<SceneDynamicTarget> = particles ? [target(100), target(132)] : [target(100)]
            let definitions = [100] + (particles ? [132] : [])
            func groupVisible(_ value: Bool) -> [Int] {
                let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1,
                    definitions: definitions.map { .init(target: target($0), valueType: .bool, authoredValue: .bool(false)) },
                    userValues: Dictionary(uniqueKeysWithValues: definitions.map { (target($0), SceneDynamicValue.bool(value)) })).snapshot
                return SceneLayerVisibility.visibleLayerIDs(in: groups, snapshot: snapshot).sorted()
            }
            var facts: [String: Any] = ["targets": ids(groups, candidates: groupTargets),
                "scripts": ids(groups, candidates: [], scripts: true), "noOwner": ids(groups, candidates: []),
                "cycle": [groupVisible(false), groupVisible(true), groupVisible(false)],
                "requirements": particleRequirements(groups, candidates: cohort)]
#if PREPARATION_API
            for (field, candidates) in [("preparation", Set([target(100)])), ("ancestorPreparation", [target(90)]),
                                        ("leafPreparation", [target(111)]), ("cohortPreparation", cohort)] {
                facts[field] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
                    in: groups, candidates: candidates).sorted()
            }
#endif
            output[key + "Group"] = facts
        }
        let hiddenBackground = SceneRenderDescriptor(layers: [
            .init(id: 150, contentKind: "composition", utilityLayer: .init(kind: .composition),
                  effects: [.init(visible: true)]),
            .init(id: 151, visible: true, contentKind: "solid")])
        let clockShape = SceneRenderDescriptor(layers: [
            .init(id: 160, childLayerIDs: [161, 162], contentKind: "composition",
                  utilityLayer: .init(kind: .composition)),
            .init(id: 161, visible: true, parentID: 160, contentKind: "text"),
            .init(id: 162, visible: true, parentID: 160, contentKind: "composition",
                  utilityLayer: .init(kind: .composition),
                  effects: [.init(visible: true), .init(visible: true)])])
        output["hiddenBackgroundTargets"] = ids(hiddenBackground, candidates: [target(150)])
        output["clockBackgroundTargets"] = ids(clockShape,
            candidates: [target(160), target(161), target(162)])
        let clockSource = try SceneUtilityLayerSourceRoute.resolve(
            layer: clockShape.layers[2], descriptor: clockShape).get()
        output["clockChildSourceUsesEnclosingBackground"] = !clockSource.usesIsolatedGroupTarget
            && !clockSource.capturesCompositionSubtree && clockSource.triggerLayerID == 162
        func dependencyComposition(_ violation: String? = nil) -> SceneRenderDescriptor {
            var owner = SceneRenderDescriptor.Layer(
                id: 420, dependencyLayerIDs: [410], contentKind: "composition",
                utilityLayer: .init(kind: .composition), effects: [.init(visible: true)])
            var extras: [SceneRenderDescriptor.Layer] = []
            switch violation {
            case "source": owner.contentKind = "fullscreen"
            case "utility": owner.utilityLayer = .init(kind: .fullscreen)
            case "parent": owner.parentID = 410
            case "child":
                owner.childLayerIDs = [421]
                extras = [.init(id: 421, parentID: 420)]
            case "unlisted-child": extras = [.init(id: 421, parentID: 420)]
            case "duplicate": extras = [owner]
            case nil: break
            default: fatalError("unknown dependency composition fixture")
            }
            return .init(layers: [
                .init(id: 410, contentKind: "solid", effects: [.init(visible: true)]),
                owner, .init(id: 430, visible: true, contentKind: "text")
            ] + extras)
        }
        let dependencyGroup = dependencyComposition()
        output["dependencyCompositionTargets"] = ids(dependencyGroup, candidates: [target(420)])
        output["dependencyCompositionNoOwner"] = ids(dependencyGroup, candidates: [])
        let dependencySource = try SceneUtilityLayerSourceRoute.resolve(
            layer: dependencyGroup.layers[1], descriptor: dependencyGroup).get()
        output["dependencyCompositionSourceCapturesSubtree"] = dependencySource.capturesCompositionSubtree
        var invalidDependencyGroups: [String: [Int]] = [:]
        for violation in ["source", "utility", "parent", "child", "unlisted-child", "duplicate"] {
            invalidDependencyGroups[violation] = ids(
                dependencyComposition(violation), candidates: [target(420)])
        }
        output["invalidDependencyCompositionTargets"] = invalidDependencyGroups
        func backgroundVisible(_ descriptor: SceneRenderDescriptor, owner: Int, value: Bool) -> [Int] {
            let definition = SceneDynamicTargetDefinition(target: target(owner),
                valueType: .bool, authoredValue: .bool(false))
            let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1,
                definitions: [definition], userValues: [target(owner): .bool(value)]).snapshot
            return SceneLayerVisibility.visibleLayerIDs(in: descriptor, snapshot: snapshot).sorted()
        }
        func projectCapture(_ violation: String? = nil) -> SceneRenderDescriptor {
            var root = SceneRenderDescriptor.Layer(id: 940, contentKind: "project",
                utilityLayer: .init(kind: .project), effects: [.init(visible: true)])
            var extras: [SceneRenderDescriptor.Layer] = []
            switch violation {
            case "parent": root.parentID = 950
            case "unlisted-child": extras = [.init(id: 941, parentID: 940)]
            case "dependency": root.dependencyLayerIDs = [950]
            case "authored-dependency": root.authoredDependencies = [950]
            case "kind": root.contentKind = "fullscreen"
            case "utility": root.utilityLayer = .init(kind: .composition)
            case "duplicate": extras = [root]
            case nil: break
            default: fatalError("unknown project capture fixture")
            }
            return .init(layers: [root, .init(id: 950, visible: true, contentKind: "solid")] + extras)
        }
        let project = projectCapture()
        output["projectTargets"] = ids(project, candidates: [target(940)])
        output["projectNoOwner"] = ids(project, candidates: [])
        output["scriptProjectTargets"] = ids(project, candidates: [], scripts: true)
        output["projectHidden"] = backgroundVisible(project, owner: 940, value: false)
        output["projectShown"] = backgroundVisible(project, owner: 940, value: true)
        output["projectHiddenAgain"] = backgroundVisible(project, owner: 940, value: false)
        output["invalidProjectTargets"] = Dictionary(uniqueKeysWithValues:
            ["parent", "unlisted-child", "dependency", "authored-dependency",
             "kind", "utility", "duplicate"].map {
                ($0, ids(projectCapture($0), candidates: [target(940)]))
            })
#if PREPARATION_API
        output["projectPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: project, candidates: [target(940)]).sorted()
#endif
        output["hiddenBackgroundFalse"] = backgroundVisible(hiddenBackground, owner: 150, value: false)
        output["hiddenBackgroundTrue"] = backgroundVisible(hiddenBackground, owner: 150, value: true)
        output["clockBackgroundFalse"] = backgroundVisible(clockShape, owner: 160, value: false)
        output["clockBackgroundTrue"] = backgroundVisible(clockShape, owner: 160, value: true)
        output["dependencyCompositionFalse"] = backgroundVisible(dependencyGroup, owner: 420, value: false)
        output["dependencyCompositionTrue"] = backgroundVisible(dependencyGroup, owner: 420, value: true)
        output["dependencyCompositionFalseAgain"] = backgroundVisible(dependencyGroup, owner: 420, value: false)
#if PREPARATION_API
        output["hiddenBackgroundPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: hiddenBackground, candidates: [target(150)]).sorted()
        output["clockBackgroundPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: clockShape, candidates: [target(160)]).sorted()
        output["dependencyCompositionPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: dependencyGroup, candidates: [target(420)]).sorted()
#endif
#if PREPARATION_API
        let mixed = SceneRenderDescriptor(layers: [
            .init(id: 510, dependencyLayerIDs: [800], contentKind: "composition", utilityLayer: .init(kind: .composition)),
            .init(id: 520, childLayerIDs: [521], contentKind: "container"),
            .init(id: 521, parentID: 520, contentKind: "particle", particlePath: "particles/real.json"),
            .init(id: 530, childLayerIDs: [531, 531], contentKind: "container"),
            .init(id: 531, parentID: 530, contentKind: "text"),
            .init(id: 800, contentKind: "text"),
        ])
        let mixedCandidates: Set<SceneDynamicTarget> = [target(510), target(520), target(521), target(530), target(900),
            .layer(layerID: 800, field: .alpha)]
        output["mixedPreparation"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: mixed, candidates: mixedCandidates).sorted()
        output["mixedParticleRequirements"] = particleRequirements(mixed, candidates: mixedCandidates)
#endif
        output["quadFacts"] = quadFacts()
        print(String(data: try JSONSerialization.data(withJSONObject: output), encoding: .utf8)!)
    }
}
'''

class ScriptVisibleRootTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Compile the production declaration, separated from the unrelated
        # graph compiler in the same file; no copied admission algorithm.
        source_path = Path(os.environ.get('MWX_SCENE_VISIBILITY_ADMISSION_SOURCE', str(
            SCENE / 'Compilation/Material/SceneResolvedMaterialExecutionCapabilityAdmission.swift')))
        source = source_path.read_text()
        start = source.index('nonisolated enum SceneDynamicLayerVisibilityRouteAdmission {')
        end = source.index('/// Raw-graph conservation', start)
        cls.directory = tempfile.TemporaryDirectory(prefix='mwx-visible-root-test-')
        try:
            root = Path(cls.directory.name)
            admission = root / 'Admission.swift'
            admission.write_text('import Foundation\n' + source[start:end])
            direct = root / 'DirectBool.swift'
            direct_source = (SCENE / 'Compilation/Material/SceneDirectBoolEffectVisibilityRouteAdmission.swift').read_text()
            first = direct_source.index('    static func startupInactiveTargets(')
            second = direct_source.index('    static func startupInactiveTargets(', first + 1)
            direct.write_text('import Foundation\nnonisolated enum SceneDirectBoolEffectVisibilityRouteAdmission {\n'
                              + direct_source[second:])
            harness = root / 'Harness.swift'
            launch_cases = ROOT / "script/tests/fixtures/scene/SceneVisibilityLaunchCases.swift"
            harness.write_text(HARNESS + launch_cases.read_text())
            cls.binary = root / 'run'
            flags = [] if os.environ.get('MWX_SCENE_VISIBILITY_PREPARATION_API') == '0' else ['-D', 'PREPARATION_API']
            extra_sources = [str(direct)] if flags else []
            if 'static func preparation(' in source[start:end]:
                flags += ['-D', 'PARTICLE_REQUIREMENTS_API', '-D', 'COMBINED_PREPARATION_API']
            elif 'static func particleRequirements(' in source[start:end]:
                flags += ['-D', 'PARTICLE_REQUIREMENTS_API']
            extra_flags = os.environ.get('MWX_SCENE_VISIBILITY_SWIFT_FLAGS', '').split()
            built = subprocess.run(['swiftc', *extra_flags, *flags, str(SCENE / 'Systems/Properties/SceneDynamicSnapshot.swift'),
                str(SCENE / 'Resources/Textures/SceneNamedTextureReference.swift'),
                str(SCENE / 'Rendering/Geometry/SceneLayerVisibility.swift'),
                str(SCENE / 'Rendering/Composition/SceneUtilityLayerSourceRoute.swift'),
                str(admission), *extra_sources, str(harness), '-module-cache-path',
                str(root / 'module-cache'), '-o', str(cls.binary)], capture_output=True, text=True, timeout=120)
            if built.returncode:
                raise AssertionError(built.stdout + built.stderr)
            cls.result = json.loads(subprocess.check_output([str(cls.binary)], text=True))
        except BaseException:
            cls.directory.cleanup()
            raise

    @classmethod
    def tearDownClass(cls):
        cls.directory.cleanup()

    def test_arbitrary_script_layer_lookup_prepares_supported_roots(self):
        self.assertEqual(self.result['scriptRoots'], [1, 2, 3, 4, 5, 6, 7, 8])

    def test_no_script_keeps_only_explicit_typed_candidates(self):
        self.assertEqual(self.result['noScripts'], [])
        self.assertEqual(self.result['typedOwner'], [1])

    def test_root_and_parented_quad_keep_hidden_preparation_with_renamed_identity(self):
        for key, quad_id, peer_id in [('sunrays', 100, 54), ('renamedBeam', 407, 819)]:
            with self.subTest(key=key):
                value = self.result['quadFacts'][key]
                self.assertEqual(value['typed'], [quad_id])
                self.assertEqual(value['scripts'], sorted([quad_id, peer_id] + ([408] if key == 'renamedBeam' else [])))
                self.assertEqual(value['preparation'], [quad_id])
                self.assertTrue(value['initiallyHidden'])
                self.assertTrue(value['publishedVisible'])

    def test_quad_preparation_keeps_children_dependency_and_identity_boundaries(self):
        for name, passed in self.result['quadFacts']['rejected'].items():
            with self.subTest(case=name):
                self.assertTrue(passed)

    def test_preparation_does_not_force_visibility_or_prevent_hiding(self):
        for key in ['authoredHidden', 'shown', 'hiddenAgain']:
            self.assertTrue(self.result[key], key)

    def test_ordinary_parent_and_parented_leaf_are_typed_candidates(self):
        self.assertEqual(self.result['nestedTargets'], [10, 12])

    def test_preparation_keeps_fallback_and_exact_descendants_without_admitting_rejected_peers(self):
        self.assertEqual(self.result['mixedPreparation'], [510, 520, 521])
        self.assertEqual(self.result['mixedParticleRequirements'], {'520': [521], '521': [521]})

    def test_preparation_includes_the_complete_hidden_subtree(self):
        self.assertEqual(self.result['nestedPreparation'], [10, 11, 12, 13, 14])
        self.assertEqual(self.result['leafPreparation'], [12])

    def test_light_leaves_and_parent_reuse_typed_and_script_visibility_admission(self):
        self.assertEqual(self.result['lightTargets'], [800, 801, 802, 803, 804])
        self.assertEqual(self.result['lightScriptTargets'], [800, 801, 802, 803, 804])
        self.assertEqual(self.result['lightNoOwnerTargets'], [])
        self.assertEqual(self.result['lightPreparation'], [800, 801, 802, 803])
        self.assertEqual(self.result['lightLeafPreparation'], [801])
        self.assertEqual(self.result['lightParentHidden'], [804])
        self.assertEqual(self.result['lightParentShown'], [800, 802, 803, 804])
        self.assertEqual(self.result['lightChildShown'], [800, 801, 802, 803, 804])
        self.assertEqual(self.result['lightParentHiddenAgain'], [804])
        self.assertEqual(self.result['lightParentRestored'], [800, 802, 803, 804])

    def test_light_route_keeps_leaf_effect_dependency_and_hierarchy_boundaries(self):
        self.assertEqual(self.result['lightAndModelTargets'], [800, 801, 804])
        for violation in ['effect', 'dependency', 'authored-dependency', 'nonleaf']:
            with self.subTest(case=violation):
                self.assertEqual(self.result['lightReject-' + violation], [804])

    def test_parent_cycles_preserve_the_childs_own_false_and_healthy_peer(self):
        self.assertEqual(self.result['nestedInitiallyHidden'], [20])
        self.assertEqual(self.result['nestedShown'], [10, 11, 12, 14, 20])
        self.assertEqual(self.result['nestedHiddenAgain'], [20])
        self.assertEqual(self.result['nestedShownAgain'], [10, 11, 12, 14, 20])

    def test_invalid_or_unsupported_hierarchies_reject_without_trapping(self):
        for name in ('duplicate', 'cycle', 'missing-parent', 'missing-child',
                     'child-index-mismatch', 'model', 'particle', 'utility', 'foreign-ancestor'):
            with self.subTest(case=name):
                run = subprocess.run([str(self.binary), name], capture_output=True, text=True)
                self.assertEqual(run.returncode, 0, run.stderr[-3000:])
                result = json.loads(run.stdout)
                self.assertEqual(result['targets'], [])
                self.assertEqual(result['preparation'], [])

    def test_inactive_effect_candidates_keep_fullscreen_and_provider_boundaries(self):
        for key in ('childInactiveEffectAdmitted', 'rootInactiveFullscreenAdmitted',
                    'childInactiveFullscreenRejected', 'childProviderEffectRejected', 'childDependencyEffectCandidate'):
            self.assertTrue(self.result[key], key)

    def test_startup_inactive_utilities_keep_source_and_script_dependency_boundaries(self):
        sources = {'main': (False, False), 'self-primary': (False, False), 'copy-off': (True, False), 'child': (True, True),
                   'passthrough': (False, False), 'passthrough-copy-off': (True, False)}
        for name, facts in self.result['inactiveUtilities'].items():
            kind, identity, case = name.split(':')
            for mode in ('direct', 'script', 'union'):
                self.assertEqual(facts[mode], case in sources, (name, mode))
            if case in sources:
                self.assertEqual(facts['isolated'], sources[case][0 if kind == 'composition' else 1], name)
                self.assertEqual(facts['subtree'], case == 'child', name)

    def test_populated_composition_prepares_hidden_effect_and_members_with_renamed_inputs(self):
        # Real visibility/source admissions only; complete Program preparation
        # and GPU toggle results remain the integration gate's responsibility.
        for key in ('populatedInactiveComposition', 'renamedPopulatedInactiveComposition', 'backgroundNonpassthrough',
                    'transparentNonpassthrough', 'particleNonpassthrough', 'renamedParticleNonpassthrough',
                    'viewportNonpassthrough', 'spotLightPassthrough', 'spotLightNonpassthrough', 'renamedSpotLightSource',
                    'modelPassthrough', 'modelNonpassthrough'):
            with self.subTest(case=key):
                self.assertEqual(self.result[key], {
                    'sourceAccepted': True, 'local': key != 'viewportNonpassthrough', 'layer': True, 'preparesMembers': True,
                    'inactive': True, 'scriptInactive': True})
        self.assertEqual(self.result['activeParticleNonpassthrough'], {
            'sourceAccepted': True, 'local': True, 'layer': True, 'preparesMembers': True,
            'inactive': False, 'scriptInactive': False})

    def test_populated_hidden_effect_keeps_profile_hierarchy_and_dependency_boundaries(self):
        for name, facts in self.result['populatedInactiveNeighbors'].items():
            with self.subTest(case=name):
                neighbor = name.partition(':')[2]
                self.assertFalse(facts['inactive'], facts)
                self.assertFalse(facts['scriptInactive'], facts)
                if neighbor in ('missing-child', 'wrong-parent', 'cycle'):
                    self.assertFalse(facts['sourceAccepted'], facts)
                    self.assertFalse(facts['local'], facts)
                    self.assertFalse(facts['layer'], facts)
                elif neighbor in ('dependency', 'authored-dependency'):
                    self.assertTrue(facts['sourceAccepted'] and facts['local'], facts)
                    self.assertFalse(facts['layer'] or facts['preparesMembers'], facts)

    def test_model_leaf_and_parent_are_structural_demand_before_gpu_readiness(self):
        self.assertEqual(self.result['modelTargets'], [80, 81])
        self.assertEqual(self.result['modelScriptTargets'], [80, 81])
        self.assertEqual(self.result['modelPreparation'], [80, 81])
        for name, targets in self.result['invalidModels'].items():
            with self.subTest(case=name):
                self.assertEqual(targets, [])

    def test_ordinary_parent_and_particle_leaves_are_typed_and_script_candidates(self):
        self.assertEqual(self.result['particleTreeTargets'], [200, 201, 202, 203, 204, 205])
        self.assertEqual(self.result['scriptParticleTreeTargets'], [200, 201, 202, 203, 204, 205])
        self.assertEqual(self.result['particleTreePreparation'], [200, 201, 202, 203, 204])
        self.assertEqual(self.result['particleLeafPreparation'], [202])

    def test_launch_publishes_one_qualified_membership_and_particle_relation(self):
        result = self.result
        self.assertEqual(result["launchParticles"], {
            "prepared": [200, 201, 202, 203, 204], "200": [202, 203], "202": [202],
        })
        self.assertEqual(result["launchMalformed"], {"prepared": [205]})
        script = result["launchScriptConstruction"]
        self.assertIn(132, script["prepared"])
        self.assertEqual(script["100"], [111])
        self.assertEqual(script["132"], [132])

    def test_particle_requirements_belong_to_each_exact_visibility_target(self):
        self.assertEqual(self.result['particleRequirements'],
                         {'200': [202, 203], '201': [202, 203], '202': [202], '203': [203]})
        self.assertEqual(self.result['particleParentOnlyRequirements'], {'200': [202, 203]})
        self.assertEqual(self.result['particleLeafOnlyRequirements'], {'202': [202]})

    def test_particle_parent_show_keeps_the_childs_own_false_and_independent_peer(self):
        self.assertEqual(self.result['particleParentHidden'], [205])
        self.assertEqual(self.result['particleParentShown'], [200, 201, 202, 204, 205])

    def test_independent_particle_root_keeps_its_existing_inactive_effect_route(self):
        self.assertEqual(self.result['rootParticleEffectTargets'], [210, 211])
        self.assertEqual(self.result['rootParticleEffectPreparation'], [210])
        self.assertEqual(self.result['rootParticleEffectRequirements'], {'210': [210]})

    def test_particle_composition_members_prepare_and_bad_leaves_preserve_peer(self):
        for name, result in self.result['invalidParticles'].items():
            with self.subTest(case=name):
                supported = name in ('composition', 'nested-composition')
                self.assertEqual(result['targets'], [200, 202, 205] if supported else [205])
                self.assertEqual(result['preparation'], [200, 201, 202, 203, 204] if supported else [])
                self.assertEqual(result['requirements'], {'200': [202, 203], '202': [202]} if supported else {})

    def test_prepared_groups_keep_exact_resources_candidates_and_parent_visibility(self):
        for key, particles in [('composition', False), ('compositionParticle', True), ('projectParticle', True)]:
            with self.subTest(group=key):
                self.assertEqual(self.result[key + 'Group'], {
                    'targets': [90, 100, 110, 111, 112, 120] + ([132] if particles else []),
                    'scripts': [90, 100, 110, 111, 112, 120, 130] + ([132] if particles else []), 'noOwner': [],
                    'preparation': [100, 110, 111, 112, 120], 'ancestorPreparation': [90, 100, 110, 111, 112, 120],
                    'leafPreparation': [111], 'cohortPreparation': [100, 110, 111, 112, 120] + ([132] if particles else []),
                    'requirements': {'100': [111], '132': [132]} if particles else {},
                    'cycle': [[90, 130], [90, 100, 110, 111, 120, 130] + ([132] if particles else []), [90, 130]]})

    def test_hidden_childless_background_capture_prepares_without_revealing(self):
        self.assertEqual(self.result['hiddenBackgroundTargets'], [150])
        self.assertEqual(self.result['hiddenBackgroundPreparation'], [150])
        self.assertEqual(self.result['hiddenBackgroundFalse'], [151])
        self.assertEqual(self.result['hiddenBackgroundTrue'], [150, 151])

    def test_project_capture_prepares_and_uses_committed_visibility(self):
        self.assertEqual(self.result['projectTargets'], [940])
        self.assertEqual(self.result['projectNoOwner'], [])
        self.assertEqual(self.result['scriptProjectTargets'], [940, 950])
        self.assertEqual(self.result['projectPreparation'], [940])
        self.assertEqual(self.result['projectHidden'], [950])
        self.assertEqual(self.result['projectShown'], [940, 950])
        self.assertEqual(self.result['projectHiddenAgain'], [950])
        for name, targets in self.result['invalidProjectTargets'].items():
            with self.subTest(case=name):
                self.assertEqual(targets, [])

    def test_nested_childless_background_capture_keeps_parent_visibility_authority(self):
        self.assertEqual(self.result['clockBackgroundTargets'], [160, 161, 162])
        self.assertEqual(self.result['clockBackgroundPreparation'], [160, 161, 162])
        self.assertTrue(self.result['clockChildSourceUsesEnclosingBackground'])
        self.assertEqual(self.result['clockBackgroundFalse'], [])
        self.assertEqual(self.result['clockBackgroundTrue'], [160, 161, 162])

    def test_hidden_dependency_composition_prepares_its_future_visibility_owner(self):
        self.assertEqual(self.result['dependencyCompositionTargets'], [420])
        self.assertEqual(self.result['dependencyCompositionPreparation'], [420])
        self.assertEqual(self.result['dependencyCompositionNoOwner'], [])
        self.assertFalse(self.result['dependencyCompositionSourceCapturesSubtree'])
        self.assertEqual(self.result['dependencyCompositionFalse'], [430])
        self.assertEqual(self.result['dependencyCompositionTrue'], [420, 430])
        self.assertEqual(self.result['dependencyCompositionFalseAgain'], [430])

    def test_dependency_composition_keeps_source_and_hierarchy_boundaries(self):
        for name, targets in self.result['invalidDependencyCompositionTargets'].items():
            with self.subTest(case=name):
                self.assertEqual(targets, [])

    def test_unsupported_composition_subtrees_reject_locally(self):
        for kind in ('composition', 'project'):
            for name in ('passthrough', 'dependency', 'authored-dependency', 'inner-dependency',
                         'inner-authored-dependency', 'inner-passthrough', 'inner-kind',
                         'particle', 'model', 'fullscreen', 'missing-parent', 'child-index'):
                with self.subTest(group=kind, case=name):
                    run = subprocess.run([str(self.binary), kind + '-' + name],
                                         capture_output=True, text=True)
                    self.assertEqual(run.returncode, 0, run.stderr[-3000:])
                    result = json.loads(run.stdout)
                    self.assertEqual(result['targets'], [130])
                    self.assertEqual(result['preparation'], [])

    def test_composition_structural_member_keeps_visibility_and_healthy_peer(self):
        for kind in ('composition', 'project'):
            run = subprocess.run([str(self.binary), kind + '-container'], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stderr[-3000:])
            result = json.loads(run.stdout)
            self.assertEqual(result['targets'], [100, 110, 111, 130])
            self.assertEqual(result['preparation'], [100, 110, 111, 112, 120])

// Controlled launch analysis; WebKit/Metal and real file resources are not involved.
private final class AnalysisTrace {
    var steps: [String] = []
}
private let trace = AnalysisTrace()
private let expectsAnalysis = CommandLine.arguments.contains("--conditional-non-layer")
struct SceneUserPropertyValue {}
struct SceneNamedTextureReference { let providerLayerID: Int }
enum SceneDynamicTarget: Hashable { case effectVisibility }
enum SceneDesktopWallpaperHost {}
struct SceneRenderDescriptor {
    struct Layer {
        let id = 42, contentKind = "image"
        let parentID: Int? = nil, puppetMeshPath: String? = nil, displayScriptOwnership: Set<Int>? = nil
        let childLayerIDs = [Int](), effects = [Int](), dependencyLayerIDs = [Int](), authoredDependencies = [Int]()
        let puppetAnimationLayers = [Int](), timelines = [Int](), particleTimelines = [Int]()
        let scriptBindings: [Int]? = nil, textureAnimationScripts: [Int]? = nil
        let hasInlineScript = false
    }
    let layers = [Layer()]
}
struct ScenePropertyBindingProgram {
    struct Instruction {
        let target = SceneDynamicTarget.effectVisibility
        let condition: String?
    }
    let instructions: [Instruction]
    var liveConditionalLayerVisibilityTargets: Set<SceneDynamicTarget> = []
    var definitions: [Int] {
        precondition(expectsAnalysis, "fetched definitions for absent owner")
        return []
    }
    func evaluate(effectiveValues: [String: SceneUserPropertyValue]) -> (userValues: [Int], other: Bool) {
        precondition(expectsAnalysis, "projected properties for absent owner")
        trace.steps.append("properties")
        return ([], false)
    }
}
struct SceneDynamicSnapshotResolver {
    func resolve(frameIndex: Int, generation: Int, definitions: [Int], userValues: [Int]) -> (snapshot: Int, other: Bool) {
        precondition(expectsAnalysis); trace.steps.append("snapshot"); return (0, false)
    }
}
enum SceneDependencyRenderPlan {
    static func staticModelNamedTextureProviderLayerIDs(in descriptor: SceneRenderDescriptor) -> Set<Int> {
        precondition(expectsAnalysis); trace.steps.append("models"); return []
    }
}
enum SceneNamedTextureDependencyReferenceAnalysis {
    static func references(in layers: [SceneRenderDescriptor.Layer]) -> [SceneNamedTextureReference] { precondition(expectsAnalysis); trace.steps.append("named"); return [] }
    static func potentialNamedReferences(in layers: [SceneRenderDescriptor.Layer]) -> [SceneNamedTextureReference] { precondition(expectsAnalysis); trace.steps.append("potential"); return [] }
}
enum SceneDynamicLayerVisibilityRouteAdmission {
    static func layerIDs(in descriptor: SceneRenderDescriptor, candidates: Set<SceneDynamicTarget>) -> Set<Int> {
        precondition(expectsAnalysis); trace.steps.append("hierarchy"); return []
    }
}
enum SceneLayerVisibility {
    static func visibleLayerIDs(in descriptor: SceneRenderDescriptor, snapshot: Int) -> Set<Int> { precondition(expectsAnalysis); trace.steps.append("visibility"); return [] }
}
@main
enum Regression {
    static func main() {
        let instructions: [ScenePropertyBindingProgram.Instruction]
        if expectsAnalysis { instructions = [.init(condition: "keep the existing non-layer path")] }
        else if CommandLine.arguments.contains("--unconditional") { instructions = [.init(condition: nil)] }
        else { instructions = [] }
        let result = SceneDesktopWallpaperHost.deferredEffectlessBaseImageLayerIDs(
            in: .init(), bindingProgram: .init(instructions: instructions),
            effectivePropertyValues: [:], baseMaterialNamedSources: [:])
        precondition(result.isEmpty)
        let expected = expectsAnalysis ? ["properties", "snapshot", "models", "named", "potential", "hierarchy", "visibility"] : []
        precondition(trace.steps == expected, "non-layer conditional instructions must keep the same preparation chain")
    }
}

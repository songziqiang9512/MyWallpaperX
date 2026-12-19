struct FixtureProfiles {
 var lightingProfileByLayerID:[Int:SceneBaseMaterialLightingProfile]=[:]
 func lightingProfile(for layer:SceneRenderDescriptor.Layer)->SceneBaseMaterialLightingProfile? {lightingProfileByLayerID[layer.id]}
}
struct FixturePipelines {
 let litImageLayer:SceneLitImageLayerPipeline?
 let puppetReflection:MTLRenderPipelineState? = nil
}
extension SceneRenderDescriptor {
 var hdrEnabled:Bool { false }
}
extension SceneRenderDescriptor.Layer {
 var authoredDependencies:[Int] { [] }
}
extension SceneBaseImageTextureSnapshot {
 var textures:[Int:MTLTexture] { [:] }
}
extension SceneMetalRenderer {
 func puppetReflectionMaterial(_ profile:SceneBaseMaterialLightingProfile) -> (SceneTextureSlotBinding, UInt32, SceneTextureSlotBinding?)? {
  fatalError("outside named-shadow and prepared-lighting probe")
 }
}
struct SceneMediaThumbnailTextureStore {struct Snapshot {}}
struct SceneBaseMaterialTextureSelection {}
struct SceneFramePerformanceTelemetry {
 func beginStage(_ name:String) {};func endStage(_ name:String) {}
}
struct SceneEffectTextureInput:Sendable {}
struct SceneDocument {
 struct SceneLayerMaterialInstance {
  let isMalformed:Bool;let combos:[String:Int];let textureSlots:[String?]
  let userTextureInputs:[SceneEffectTextureInput?];let hasUserTextureOverride:Bool
 }
}
extension SceneRenderDescriptor {
 struct MaterialPassDescriptor {
  let shaderPath:String?;let combos:[String:Int];let textureSlots:[String?]
  let userTextureInputs:[SceneEffectTextureInput?];let passIndex:Int;let materialPath:String
 }
}
enum SceneBuiltinShaderIdentity {
 static func isImage(_ name:String)->Bool {fatalError("profile compiler is outside this prepared-profile probe")}
}
enum SceneMaterialPropertyBindingCompiler {
 static func supportsBuiltinImage(layer:SceneRenderDescriptor.Layer,instance:SceneDocument.SceneLayerMaterialInstance?,passes:[SceneRenderDescriptor.MaterialPassDescriptor])->Bool {fatalError("outside prepared-profile probe")}
 static func staticComponents(_ key:String,instance:SceneDocument.SceneLayerMaterialInstance?,pass:SceneRenderDescriptor.MaterialPassDescriptor,count:Int,fallback:[Double])->[Double]? {fatalError("outside prepared-profile probe")}
 static func emissionColor(instance:SceneDocument.SceneLayerMaterialInstance?,pass:SceneRenderDescriptor.MaterialPassDescriptor)->SIMD3<Float>? {fatalError("outside prepared-profile probe")}
 static func imageMaterialPasses(descriptor:SceneRenderDescriptor)->[Int:[SceneRenderDescriptor.MaterialPassDescriptor]] {fatalError("outside prepared-profile probe")}
}
struct SceneImageLayerDrawRequest {
 let layer:SceneRenderDescriptor.Layer;let dynamicValues:SceneDynamicSnapshot
 var baseTextureCandidate:SceneTextureCandidate?=nil
 var resolvedMaterialFrameTargetPlan:SceneResolvedMaterialFrameTargetPlan?=nil
 var geometryProduct:SceneGeometryProduct?=nil;var sourceLighting:SceneBaseMaterialLitCapturePayload?=nil
}
// This prepared-profile probe exercises real sizing/capacity and lighting
// owners; graph preflight and both admission phases remain outside its scope.
// Their signatures are synchronized, and every attempted call traps.
final class SceneResolvedMaterialRuntimeBridge {
 // No graph claim can be constructed by this plain sizing/lighting fixture.
 // New admission signatures typecheck; any attempted consumption must trap.
 enum ClaimedExecution {
  enum DependencyOwnership: Equatable {case none}
  enum SourceRoute {case capturedMainTargetTexture}
  var layerID:Int {fatalError("graph claim outside sizing probe")}
  var sourceRoute:SourceRoute {fatalError("graph claim outside sizing probe")}
  var supportsTerminalMaterialReplay:Bool {fatalError("graph claim outside sizing probe")}
  var supportsPlacementSpaceTerminalReplay:Bool {fatalError("graph claim outside sizing probe")}
  var sceneBackgroundRequirement:Never? {fatalError("graph claim outside sizing probe")}
  var dependencyOwnership:DependencyOwnership {fatalError("graph claim outside sizing probe")}
  var admittedGraphs:[SceneAuthoredEffectRenderPlan] {fatalError("graph claim outside sizing probe")}
 }
 struct FramePreparationRequest {
  var targetPlan:SceneResolvedMaterialFrameTargetPlan
  var claim:ClaimedExecution {fatalError("graph claim outside sizing probe")}
 }
 // This prepared-profile fixture has no authored environment sampler demand.
 func requiresSceneEnvironment(layerID:Int)->Bool {false}
 func prepareFrameResourceBundle(plans:[SceneResolvedMaterialFrameTargetPlan],pool:SceneOffscreenTexturePool,commandBuffer:MTLCommandBuffer)->SceneResolvedMaterialFrameResourceBundle.PreparationResult {fatalError("resource phase outside admission sizing probe")}
}
enum FixturePreflight {case ready([Int:SceneResolvedMaterialFrameTargetPlan],SceneDependencyRenderPlan.PreparationSchedule,[Int:String],[Int:SceneResolvedMaterialFrameTargetPlan],[SceneResolvedMaterialRuntimeBridge.FramePreparationRequest]),rejected(reasonCode:String)}
extension SceneMetalRenderer {
 enum ResolvedMaterialFrameAdmission {case ready(plans:[Int:SceneResolvedMaterialFrameTargetPlan],preparationSchedule:SceneDependencyRenderPlan.PreparationSchedule,preparationRequests:[SceneResolvedMaterialRuntimeBridge.FramePreparationRequest],resourceBundle:SceneResolvedMaterialFrameResourceBundle?),deferred(reasonCode:String),rejected(reasonCode:String)}
 func imageModelMatrix(for layer:SceneRenderDescriptor.Layer,worldFramesByLayerID:[Int:simd_float4x4],renderSizeOverride:[Float]?,textPlacement: (centerOffsetY: Float, rasterOffsetY: Float)? = nil,parallaxMouseNormalized:SIMD2<Float>,configuration:SceneLayerParallax.Configuration,visibleHalfExtents:SIMD2<Float>,usesPerspective:Bool,dynamicValues:SceneDynamicSnapshot)->simd_float4x4 {precondition(textPlacement == nil);return worldFramesByLayerID[layer.id] ?? matrix_identity_float4x4}
 func preflightResolvedMaterialFrameTargets(imageTextures:SceneBaseImageTextureSnapshot,observesTextureUse:Bool,performanceTelemetry:SceneFramePerformanceTelemetry?,specializedBaseTextureSamplings:[Int:SceneTextureSampling],imagePipeline:SceneImageLayerPipeline?,offscreenTexturePool:SceneOffscreenTexturePool?,frameVisibleLayerIDs:Set<Int>,sourcePlan:SceneDependencyRenderPlan.SourcePreparationPlan,frameContext:SceneFrameContext,worldFramesByLayerID:[Int:simd_float4x4],cameraFrame:SceneParticleCameraFrame,parallaxConfiguration:SceneLayerParallax.Configuration,mainTarget:MTLTexture,commandBuffer:MTLCommandBuffer,baseMaterialSelections:inout[Int:SceneBaseMaterialTextureSelection],environmentSource:((MTLCommandBuffer)->SceneFrameTextureResource?)?,frameLightSnapshot:SceneLightSnapshot?,compositionGroupRuntime:SceneCompositionGroupFrameRuntime?,layersByID:[Int:SceneRenderDescriptor.Layer],liveLayerIDs:Set<Int>,utilityExecution:SceneUtilityLayerRuntimePlanner.Execution?)->FixturePreflight {fatalError("graph preflight outside admission sizing probe")}
}
extension SceneImageLayerCompositor {
 var resolvedMaterialRuntime:SceneResolvedMaterialRuntimeBridge? {nil}
 enum Preparation {case ready,rejected}
 func installResolvedMaterialFrameLocalFallbacks(_ value:[Int:String])->Bool {fatalError("unused graph admission")}
 func recordResolvedMaterialFramePreflightFailure(_ reason:String) {fatalError("unused graph admission")}
 func endResolvedMaterialFrame(on cb:MTLCommandBuffer)->Bool {fatalError("unused graph admission")}
 func deferResolvedMaterialFrame()->Bool {fatalError("unused graph admission")}
 func prepareResolvedMaterialFrame(_ value:[SceneResolvedMaterialRuntimeBridge.FramePreparationRequest],pool:SceneOffscreenTexturePool?,commandBuffer:MTLCommandBuffer,resourceBundle:SceneResolvedMaterialFrameResourceBundle? = nil,performanceTelemetry:SceneFramePerformanceTelemetry?,executionTrace:SceneEffectExecutionFrameTrace? = nil)->Preparation {fatalError("graph finalization outside admission sizing probe")}
 func preparedResolvedMaterialOutputTexturesByLayerID()->[Int:MTLTexture]? {fatalError("unused graph admission")}
}

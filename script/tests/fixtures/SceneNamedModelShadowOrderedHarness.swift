
// This probe declares no authored framebuffer-source material role.
extension SceneUtilityLayer { var framebufferSource: Bool? { nil } }
// Transport only; production StaticModelFrame owns binding qualification.
struct SceneImageLayerTerminalDepthBinding {
 let encoder:(SceneMainPassEncoder)->MTLRenderCommandEncoder?
}
nonisolated enum SceneResolvedMaterialExecutionCapabilityCatalog {struct Token:Hashable {let capabilityID=UUID()}}
struct FixtureSource {let texture:MTLTexture;let candidate:SceneTextureCandidate;var usesAuthoredLayerColor:Bool=true}
struct SceneLayerParallax {struct Configuration {}}
final class SceneMetalRenderer {
 let device:MTLDevice;let staticModelResources:ScenePreparedStaticModelResources
 var utilityExecution=SceneUtilityLayerRuntimePlanner.Execution()
 var layersByID:[Int:SceneRenderDescriptor.Layer]=[:]
 let imageCompositor=SceneImageLayerCompositor()
 let staticModelDepthTargetPool=SceneParticleDepthTargetPool()
 let dependencyRuntime:SceneDependencyFrameRuntime;let textureRegistry=SceneFrameTextureRegistry()
 init(device:MTLDevice,resources:ScenePreparedStaticModelResources,descriptor:SceneRenderDescriptor) {
  self.device=device;staticModelResources=resources
  dependencyRuntime=SceneDependencyFrameRuntime(descriptor:descriptor,visibleLayerIDs:Set(descriptor.layers.filter{$0.visible != false}.map(\.id)),executableUtilityConsumerLayerIDs:[],device:device)
  layersByID=Dictionary(uniqueKeysWithValues:descriptor.layers.map{($0.id,$0)})
 }
 func fixtureAssetStates()->[SceneAssetTextureIdentity:SceneTextureProviderState] {
  var states:[SceneAssetTextureIdentity:SceneTextureProviderState]=[:]
  for entry in staticModelResources.entries.values.flatMap({$0}) {
   guard case let .asset(identity)=entry.albedoSource,let source=entry.fixtureAlbedo else {continue}
   states[identity] = .ready(.init(requestIdentity:.asset(identity),
    candidate:source.candidate(for:identity),contentGeneration:1))
  }
  return states
 }
 static func effectExecutionOrigin(for kind:String)->SceneEffectExecutionOrigin {.init(rawValue:kind) ?? .image}
 func baseMaterialReadyProviderUsesAuthoredLayerColor(for layer:SceneRenderDescriptor.Layer,dynamicValues:SceneDynamicSnapshot)->Bool {true}
 func baseMaterialTextureSelection(for layer:SceneRenderDescriptor.Layer,imageTextures:SceneBaseImageTextureSnapshot,readyProviderUsesAuthoredLayerColor:Bool)->FixtureImageSelection {
  .init(source:imageTextures.sources[layer.id])
 }
 // Prepared source/pose adapter only. The actual dependency runtime below
 // owns allocation, capture, publication, missing/invalid outcome and reuse.
 // Dynamic value resolution and full forward graph routing are App/G3 scope.
 func captureRawDependencyProvider(layer:SceneRenderDescriptor.Layer,source:FixtureSource?,
  imageTextures:SceneBaseImageTextureSnapshot,imagePipeline:SceneImageLayerPipeline,
  frameContext:SceneFrameContext,worldFrames:[Int:simd_float4x4],cameraFrame:SceneParticleCameraFrame,
  parallax:SceneLayerParallax.Configuration,viewportSize:CGSize,mainPass:SceneMainPassEncoder,
  preparesCapacityOnly:Bool=false)->SceneGraphOutputPublicationResult? {
  if preparesCapacityOnly {
   return dependencyRuntime.prepareCaptureCapacity(layer:layer,sourceTexture:source?.texture,
    sourceCandidate:source?.candidate,layerMVP:worldFrames[layer.id] ?? matrix_identity_float4x4,viewportSize:viewportSize,
    textureRegistry:textureRegistry) ? nil : .unavailable(reasonCode:"fixture-capacity-unavailable")
  }
  return dependencyRuntime.captureProviderIfRequired(layer:layer,sourceTexture:source?.texture,
   sourceCandidate:source?.candidate,providerAlpha:Float(layer.alpha ?? 1),
   layerMVP:worldFrames[layer.id] ?? matrix_identity_float4x4,viewportSize:viewportSize,pipeline:imagePipeline,
   textureRegistry:textureRegistry,mainPass:mainPass)
 }
 func compositionScratchDimensions(for layer:SceneRenderDescriptor.Layer,pool:SceneOffscreenTexturePool,
  imageTextures:SceneBaseImageTextureSnapshot,frameContext:SceneFrameContext,worldFrames:[Int:simd_float4x4],
  cameraFrame:SceneParticleCameraFrame,parallax:SceneLayerParallax.Configuration)->[(width:Int,height:Int)]? {
  precondition(layer.contentKind=="model","G1 excludes visible composition consumers")
  return []
 }
}

@main enum OrderedProbe {
 static func main() throws {
  guard let d=MTLCreateSystemDefaultDevice(),let q=d.makeCommandQueue() else {print("{\"metalUnavailable\":true}");return}
  var rows:[[String:Any]]=[]
  for mode in ["cold-full","cold-prefix-quota","resize-prefix-quota","partial-mesh"] {
   rows.append(try autoreleasepool {try run(mode,d,q)})
  }
  if rows.first?["mode"] as? String == "cold-full" {
   rows.append(try autoreleasepool {try run("late-mixed-model",d,q)})
   rows.append(try autoreleasepool {try run("late-group-depth",d,q)})
   rows.append(try autoreleasepool {try run("retired-group-provider",d,q)})
  }
  print(String(decoding:try JSONSerialization.data(withJSONObject:["rows":rows]),as:UTF8.self))
 }
 static func texture(_ d:MTLDevice,_ size:Int,_ rgba:[UInt8])->MTLTexture {
  let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:size,height:size,mipmapped:false)
  td.storageMode = .shared;td.usage=[.shaderRead,.renderTarget]
  let t=d.makeTexture(descriptor:td)!,p=[rgba[2],rgba[1],rgba[0],rgba[3]]
  let pixels=Array(repeating:p,count:size*size).flatMap{$0}
  pixels.withUnsafeBytes{t.replace(region:MTLRegionMake2D(0,0,size,size),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:size*4)}
  return t
 }
 static func source(_ t:MTLTexture)->FixtureSource {
  let size=CGSize(width:t.width,height:t.height)
  return .init(texture:t,candidate:.init(texture:t,identity:.builtIn(name:"own-source"),generation:.immutable(revision:1),
   purpose:.premultipliedColor,content:.color(.resolved(.premultipliedAlpha)),physicalSize:size,mappedSize:size,
   uvTransform:.identity,sampling:.linearClamp))
 }
 static func material(_ rgb:SIMD3<Float>)->SceneStaticModelMaterial {
  .init(color:rgb,opacity:1,receivesLighting:true,textureAlphaIsOpacity:true,textureAlphaIsTintMask:false,
   emissiveColor:.zero,emissiveBrightness:0,brightness:1,usesHDRBrightness:false,viewTint:nil)
 }
 static func captures()->UInt64 {ScenePerformanceCounterHub.shared.snapshot()[.offscreenEffectCaptures] ?? 0}
 static func run(_ mode:String,_ d:MTLDevice,_ q:MTLCommandQueue)throws->[String:Any] {
  let pipeline=SceneStaticModelPipeline(device:d)!,image=SceneImageLayerPipeline(device:d)!
  let white=texture(d,1,[255,255,255,255])
  // Author Y-up mesh; production local F restores this legacy screen-space ROI.
  func quad(_ x:Float)->SceneStaticModelMesh {
   let vertices=[SIMD3(x,4,0),SIMD3(x+20,4,0),SIMD3(x+20,24,0),SIMD3(x,24,0)].map {
    SceneMdlStaticModel.Vertex(position:SIMD3($0.x,-$0.y,$0.z),normal:SIMD3(0,0,1),tangent:SIMD4(1,0,0,1),uv:SIMD2(repeating:0.5))
   }
   return pipeline.makeMesh(model: SceneStaticModelFixture.model(vertices:vertices,indices:[0,2,1,0,3,2]))!
  }
  let a=quad(4),b=quad(36),reference=SceneNamedTextureReference(providerLayerID:11,variant:.primary)
  func entry(_ mesh:SceneStaticModelMesh,_ color:SIMD3<Float>,named:Bool=false)->ScenePreparedStaticModelResources.Entry {
   .init(materialPath:"materials/unseen/runtime.json",dynamicMaterialPath:"",mesh:mesh,
    albedo:named ? nil:PreparedTexture(texture:white),namedAlbedo:named ? reference:nil,material:material(color))
  }
  let partial=mode=="partial-mesh"
  let lateMixed=mode=="late-mixed-model"
  let retiredProvider=mode=="retired-group-provider"
  let separateDomain=mode=="late-group-depth" || retiredProvider
  let provider=SceneRenderDescriptor.Layer(id:11,visible:false,contentKind:"image")
  let layers:[SceneRenderDescriptor.Layer]=partial ? [.init(id:1)] : [.init(id:1),provider,.init(id:2)]
  let renderLayers:[SceneRenderDescriptor.Layer]=lateMixed
   ? [.init(id:1,modelShadowCastIntent:.disabled),.init(id:2),provider]
   : (separateDomain ? [.init(id:1),.init(id:2),provider] : layers)
  var entries:[Int:[ScenePreparedStaticModelResources.Entry]]=partial
   ? [1:[entry(a,SIMD3(1,0,0)),entry(a,SIMD3(0,1,0)),entry(b,SIMD3(0,0,1))]]
   : [1:[entry(a,SIMD3(1,0,0))],2:[entry(b,SIMD3(repeating:1),named:true)]]
  if lateMixed {entries[2]?.insert(entry(quad(26),SIMD3(0,0,1)),at:0)}
  let descriptor=SceneRenderDescriptor(layers:renderLayers,renderOrderLayerIDs:renderLayers.map(\.id),staticModelConsumerProviders:partial ? [:]:[2:11])
  let currentLayers=retiredProvider ? renderLayers.filter{$0.id != 11} : renderLayers
  let renderer=SceneMetalRenderer(device:d,resources:.init(pipeline:pipeline,entries:entries),descriptor:descriptor)
  let pool=SceneOffscreenTexturePool(device:d,pixelFormat:.bgra8Unorm,residentByteBudget:16*1024*1024)
  let light=SceneLightSnapshot.Directional(layerID:3,castsShadow:true,directionTowardLight:SIMD3(0,0,1),color:SIMD3(repeating:1),intensity:0)
  let lighting=SceneLightSnapshot(ambient:SIMD3(repeating:1),skylight:.zero,directional:[light],point:[],spot:[],overflowCount:0)
  let camera=SceneParticleCameraFrame(camera:.init(eye:[0,0,0],center:[0,0,-1],up:[0,1,0],orthoWidth:64,orthoHeight:64,
   fovDegrees:nil,perspectiveOverrideFOVDegrees:nil,nearZ:0.01,farZ:1000),viewportSize:CGSize(width:256,height:256))
  let world=Dictionary(uniqueKeysWithValues:layers.map{($0.id,matrix_identity_float4x4)})
  var final:[String:Any]=[:]
  for size in (mode=="resize-prefix-quota" ? [64,256]:[256]) {
   let output=texture(d,size,[0,0,0,255]),green=texture(d,size,[0,255,0,255]),cb=q.makeCommandBuffer()!
   let pass=SceneMainPassEncoder(commandBuffer:cb,target:output,clearColor:MTLClearColorMake(0,0,0,1),clearEnabled:true)
   let memberTarget=separateDomain ? texture(d,size,[0,0,0,255]) : nil
   let memberPass=memberTarget.map { SceneMainPassEncoder(commandBuffer:cb,target:$0,
    clearColor:MTLClearColorMake(0,0,0,1),clearEnabled:true) }
   let groups=memberPass.map { SceneCompositionGroupFrameRuntime(passesByLayer:[1:pass,2:$0,11:pass]) }
   let sources=SceneBaseImageTextureSnapshot(sources:partial ? [:]:[11:source(green)])
   let epoch=renderer.textureRegistry.beginFrame(frameIndex:UInt64(size),layerSources:[:],assetStates:renderer.fixtureAssetStates())
   let frame=SceneFrameContext(dynamicValues:.empty(frameIndex:UInt64(size),generation:1))
   let state=SceneMetalRenderer.StaticModelFrame(commandBuffer:cb,
    shadowDimensionLimit:SceneShadowQuality.high.directionalDimensionLimit)
   var leases:[SceneParticleDepthTargetLease]=[]
   let pressured=size==256 && mode != "cold-full" && !lateMixed
   let dd=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:size,height:size,mipmapped:false)
   dd.storageMode = .private;dd.usage = .renderTarget
   let nativeDepth=d.heapTextureSizeAndAlign(descriptor:dd).size
   var held=0
   if pressured {
    var free=nativeDepth
    if separateDomain {
     let provider=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:size,height:size,mipmapped:false)
     provider.storageMode = .private;provider.usage=[.renderTarget,.shaderRead]
     let map=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:1024,height:1024,mipmapped:false)
     map.storageMode = .private;map.usage=[.renderTarget,.shaderRead]
     free += d.heapTextureSizeAndAlign(descriptor:provider).size+d.heapTextureSizeAndAlign(descriptor:map).size
    }
    held=SceneResourceBudget.shared.maximumBytes-SceneResourceBudget.shared.snapshot.residentBytes-free
    precondition(SceneResourceBudget.shared.reserve(held,kind:.gpu))
   }
   defer {if held>0 {SceneResourceBudget.shared.release(held,kind:.gpu)}}
   let captureStart=captures(),rejectionStart=SceneResourceBudget.shared.snapshot.rejectionCount
   let error=renderer.prepareOrderedModelShadow(state:state,lights:[.directional(light)],lighting:lighting,orderedLayers:currentLayers,visible:Set(currentLayers.filter{$0.visible != false}.map(\.id)),
    activeNamedModels:partial ? []:[2],forwardGraphProviders:[],framePlans:[:],imageTextures:sources,imagePipeline:image,
    frameContext:frame,worldFrames:world,cameraFrame:camera,parallax:.init(),viewportSize:CGSize(width:size,height:size),
    batches:[:],particlePipeline:nil,mainPass:pass,groups:groups,utilityExecution:renderer.utilityExecution,pool:pool,commandBuffer:cb,leases:&leases,
    terminalCapacity:{true},recordsEvidence:false)
   let capturePrepared=captures()-captureStart,published = !state.shadows.isEmpty
   let preparedIDs=state.prepared?.keys.sorted() ?? []
   let preparedPartCount=state.prepared?[1]?.count ?? 0
   let prefixCount=leases.count
   let sceneDepthReady=state.sharedDepth(pass:pass,pool:renderer.staticModelDepthTargetPool,
    device:d,commandBuffer:cb,leases:&leases).lease != nil && leases.count==prefixCount
   let rejections=SceneResourceBudget.shared.snapshot.rejectionCount-rejectionStart
   let namedAbsent=state.prepared?[2] == nil
   if held>0 && !separateDomain {SceneResourceBudget.shared.release(held,kind:.gpu);held=0}
   // Replay only the original consumer calls. Ordering and stopped-prefix
   // preparation above are entirely the actual production frame owner.
   if !partial && !retiredProvider {
    let capture=renderer.captureRawDependencyProvider(layer:provider,source:sources.sources[11],imageTextures:sources,
     imagePipeline:image,frameContext:frame,worldFrames:world,cameraFrame:camera,parallax:.init(),
     viewportSize:CGSize(width:size,height:size),mainPass:pass)
    precondition(capture == .published)
   }
   let resource=renderer.textureRegistry.completeNamedLayerTargetTexture(reference:reference,frameEpoch:epoch)
   let named=partial ? nil:renderer.staticModelDraws(layer:currentLayers.first{$0.id==2}!,worldFrames:world,snapshot:frame.dynamicValues,requiresCompleteNamedInputs:true)?.first{$0.texture === resource}
   let currentIdentity=partial || (retiredProvider ? named == nil && resource == nil
    : named?.texture === resource && named?.premultiplied == true)
   let beforeDraw=leases.count
   var activePass=pass
   for layer in currentLayers where layer.contentKind=="model" {
    let modelPass=groups?.renderPass(forLayerID:layer.id) ?? pass
    if modelPass !== activePass {activePass.closeForOffscreen(); activePass=modelPass}
    _=renderer.drawStaticModel(layer:layer,state:state,worldFrames:world,frameContext:frame,cameraFrame:camera,
      lighting:lighting,pass:modelPass,commandBuffer:cb,leases:&leases)
   }
   let afterDraw=leases.count,totalCaptures=captures()-captureStart
   precondition(pass.finishEnsuringClear());pass.armCompositionPins()
   if let memberPass {precondition(memberPass.finishEnsuringClear());memberPass.armCompositionPins()}
   for lease in leases {lease.arm(on:cb)};state.arm(on:cb);cb.commit();cb.waitUntilCompleted()
   precondition(cb.status == .completed);renderer.textureRegistry.commitFramePublication()
   var bytes=[UInt8](repeating:0,count:size*size*4)
   output.getBytes(&bytes,bytesPerRow:size*4,from:MTLRegionMake2D(0,0,size,size),mipmapLevel:0)
   func pixel(_ x:Int,_ y:Int)->[Int] {let i=((y*size/64)*size+x*size/64)*4;return [Int(bytes[i+2]),Int(bytes[i+1]),Int(bytes[i]),Int(bytes[i+3])]}
   if lateMixed {
    precondition(error == nil && published && namedAbsent && currentIdentity && capturePrepared == 1,
     "A ready part of the incomplete caster must publish a map without caching partial color.")
    precondition(pixel(28,12)==[0,0,128,255] && pixel(44,12)==[0,128,0,255],
     "Color must draw both the ready part and its late named peer.")
   }
   if let memberTarget {
    var rgba=[UInt8](repeating:0,count:4)
    memberTarget.getBytes(&rgba,bytesPerRow:4,from:MTLRegionMake2D(44*size/64,12*size/64,1,1),mipmapLevel:0)
    if retiredProvider {
     precondition(prefixCount == 1 && afterDraw == 1 && published && currentIdentity && rgba == [0,0,0,255],
      "An authored provider retired this frame must not reserve depth from its stale source snapshot.")
    } else {
     precondition(prefixCount == 2 && afterDraw == 2 && !published && rejections == 1,
      "The late independent color domain must acquire depth before the optional shadow map.")
     precondition(rgba==[0,128,0,255],"The current named source must reach the independent color domain.")
    }
   }
   final=["mode":mode,"extent":size,"typedInvalid":error as Any? ?? NSNull(),"preparedIDs":preparedIDs,
    "preparedPartCount":preparedPartCount,"sceneDepthReady":sceneDepthReady,"namedUnvisited":namedAbsent,"prefixLeases":prefixCount,"beforeDrawLeases":beforeDraw,
    "afterDrawLeases":afterDraw,"capturesPrepared":capturePrepared,"capturesTotal":totalCaptures,
    "physicalRejections":rejections,"shadow":published,"currentIdentity":currentIdentity,
    "pixels":[pixel(12,12),pixel(44,12)],"completed":true,"nativeDepthBytes":nativeDepth]
  }
  return final
 }
}

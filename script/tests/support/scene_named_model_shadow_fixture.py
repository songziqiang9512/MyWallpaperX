"""Shared Scene fixtures for named model shadow probes."""

import json

from pathlib import Path

from script.tests.scene.test_scene_directional_shadow_integration import fixture_entries, make_package
from script.tests.support.scene_color_blend_capture_test_support import projection_support, completed_source_uniforms_support
REPO = Path(__file__).resolve().parents[3]
SCENE = REPO/'MyWallpaperX/Core/SteamWorkshopScene'

EXPECTED = {'shadow': [4.5] * 3, 'caster': [0,200 * (.025 + .6 / 2**.5),0], 'control': [180 * (.025 + .6 / 2**.5)] * 3,
            'peer-shadow': [4.5] * 3, 'peer-caster': [0,200 * (.025 + .6 / 2**.5),0]}  # +Z halves authored ambient: .05 * (.5 + .5 * normal.y).
TOLERANCE = 3

def named_fixture(case):
    """Keep baseline three byte-identical; two extensions change one producer."""
    dynamic = case == 'middle-image-alpha'
    scene, entries = fixture_entries(extra_valid_caster=dynamic)
    if case != 'static':
        caster = next(o for o in scene['objects'] if o['id'] == 2)
        caster['dependencies'] = [11]
        material = json.loads(entries['materials/caster.json'])
        material['passes'][0]['textures'] = ['_rt_imageLayerComposite_11_a']
        entries['materials/caster.json'] = json.dumps(material).encode()
        provider = {'id':11, 'image':'models/provider.json', 'origin':'80 48 0',
                    'size':'20 20', 'visible':False}
        entries['models/provider.json'] = json.dumps({'material':'materials/provider.json'}).encode()
        entries['materials/provider.json'] = json.dumps({'passes':[
            {'shader':'genericimage','textures':['materials/green.png']}]}).encode()
        if case == 'solid-late':
            provider.update(image='models/util/solidlayer.json',color='0 0.7843137254901961 0')
        if dynamic:
            # The peer must retain its static material; sharing the named caster
            # material would silently turn it into another named dependency.
            entries['materials/peer.json'] = json.dumps({'passes':[{
                'shader':'genericimage','textures':['materials/green.png'],
                'combos':{'LIGHTING':1},'blending':'normal','cullmode':'nocull',
                'depthtest':'enabled','depthwrite':'enabled'}]}).encode()
            from script.tests.scene.test_scene_directional_shadow_integration import quad
            entries['models/valid.mdl'] = quad(30,50,38,58,20,'materials/peer.json')
            provider['alpha'] = {'value':1,'script':
                'export function update(value) { return engine.runtime >= 2.5 && engine.runtime < 5.5 ? 0 : 1; }'}
            receiver = next(o for o in scene['objects'] if o['id'] == 1)
            peer = next(o for o in scene['objects'] if o['id'] == 5)
            lamp = next(o for o in scene['objects'] if o['id'] == 3)
            scene['objects'] = [receiver,peer,provider,caster,lamp]
        else:
            scene['objects'].insert(0 if case == 'named-early' else len(scene['objects']),provider)
    if case == 'forward-graph-neighbor':
        entries['effects/own_dim/effect.json']=json.dumps({'passes':[{'material':'materials/own_dim.json'}]}).encode()
        entries['materials/own_dim.json']=json.dumps({'passes':[{'shader':'own_dim','textures':[None],
            'blending':'normal','depthtest':'disabled','depthwrite':'disabled','cullmode':'nocull'}]}).encode()
        entries['shaders/own_dim.vert']=b'attribute vec3 a_Position;\nattribute vec2 a_TexCoord;\nvarying vec2 v_TexCoord;\nvoid main(){gl_Position=vec4(a_Position,1.0);v_TexCoord=a_TexCoord;}\n'
        entries['shaders/own_dim.frag']=b'uniform sampler2D g_Texture0;\nvarying vec2 v_TexCoord;\nvoid main(){vec4 c=texSample2D(g_Texture0,v_TexCoord);c.rgb*=0.5;gl_FragColor=c;}\n'
        entries['effects/own_sample/effect.json']=json.dumps({'passes':[{'material':'materials/own_sample.json'}]}).encode()
        entries['materials/own_sample.json']=json.dumps({'passes':[{'shader':'own_sample','textures':[None,'_rt_imageLayerComposite_31_a'],
            'blending':'normal','depthtest':'disabled','depthwrite':'disabled','cullmode':'nocull'}]}).encode()
        entries['shaders/own_sample.vert']=entries['shaders/own_dim.vert']
        entries['shaders/own_sample.frag']=b'uniform sampler2D g_Texture1;\nvarying vec2 v_TexCoord;\nvoid main(){gl_FragColor=texSample2D(g_Texture1,v_TexCoord);}'
        scene['objects'] += [
            {'id':50,'image':'models/provider.json','origin':'20 16 0','size':'8 8','dependencies':[31],
             'effects':[{'id':500,'file':'effects/own_sample/effect.json','visible':True,
                         'passes':[{'id':501,'textures':[None,'_rt_imageLayerComposite_31_a']}]}]},
            {'id':31,'image':'models/provider.json','origin':'140 16 0','size':'8 8','visible':False,
             'effects':[{'id':310,'file':'effects/own_dim/effect.json','visible':True}]}]
    if case == 'hidden-normal-consumer':
        entries['effects/own_sample/effect.json']=json.dumps({'passes':[{'material':'materials/own_sample.json'}]}).encode()
        entries['materials/own_sample.json']=json.dumps({'passes':[{'shader':'own_sample','textures':[None,'_rt_imageLayerComposite_70_a'],
            'blending':'normal','depthtest':'disabled','depthwrite':'disabled','cullmode':'nocull'}]}).encode()
        entries['shaders/own_sample.vert']=b'attribute vec3 a_Position;\nattribute vec2 a_TexCoord;\nvarying vec2 v_TexCoord;\nvoid main(){gl_Position=vec4(a_Position,1.0);v_TexCoord=a_TexCoord;}\n'
        entries['shaders/own_sample.frag']=b'uniform sampler2D g_Texture1;\nvarying vec2 v_TexCoord;\nvoid main(){gl_FragColor=texSample2D(g_Texture1,v_TexCoord);}'
        scene['objects'] += [
            {'id':70,'image':'models/util/composelayer.json','origin':'80 48 0','size':'160 96','visible':False},
            {'id':71,'image':'models/provider.json','origin':'20 16 0','size':'8 8','dependencies':[70],
             'visible':{'value':True,'script':'export function update(value) { return engine.runtime >= 3; }'},
             'effects':[{'id':710,'file':'effects/own_sample/effect.json','visible':True,
                         'passes':[{'id':711,'textures':[None,'_rt_imageLayerComposite_70_a']}]}]}]
    entries['scene.json'] = json.dumps(scene).encode()
    return scene,entries

# The load-time plan shell below supplies already-prepared bindings. Capture,
# target allocation, publication, identity validation and GPU encode are real.
# This probe does not claim to test parser/admission (the real App does that).
from script.tests.scene import test_scene_dependency_graph_output_runtime as dependency_fixture
from script.tests.scene import test_scene_frame_texture_registry as registry_fixture

DEPENDENCY_SOURCES = list(dict.fromkeys([
    *registry_fixture.SWIFT_SOURCES,
    dependency_fixture.PLAN_SOURCE,
    dependency_fixture.RUNTIME_SOURCE, dependency_fixture.STATIC_MODEL_RUNTIME_SOURCE,
    dependency_fixture.AGGREGATE_VALIDATION_RUNTIME_SOURCE,
    dependency_fixture.GEOMETRY_RUNTIME_SOURCE,
    dependency_fixture.EFFECT_INPUT_RESOLUTION_RUNTIME_SOURCE,
    dependency_fixture.BASE_IMAGE_SAMPLE_SOURCE,
    SCENE/'Rendering/Dependencies/SceneNamedRenderTargetPool.swift', SCENE/'Rendering/Dependencies/SceneDependencyCaptureFault.swift',
    SCENE/'Rendering/Metal/SceneMetalPipeline.swift', SCENE/'Runtime/Frame/SceneMaterialRenderState.swift',
    SCENE/'Rendering/Composition/SceneOffscreenEffectRenderer+Capture.swift',
    SCENE/'Rendering/Composition/SceneMainPassEncoder.swift',
    REPO / "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift",
    SCENE/'Rendering/Geometry/SceneMatrix.swift',
    SCENE/'Diagnostics/SceneGPUCompletionTelemetry.swift',
    SCENE/'Diagnostics/ScenePerformanceCounterHub.swift',
    SCENE/'Diagnostics/SceneGPUCensus.swift',
]))

def dependency_support():
    fixture=dependency_fixture.HARNESS_SOURCE
    # Reuse prepared-input scaffolding only, excluding all fake runtime owners
    # (registry, target pool, capture renderer, main pass, telemetry and textures).
    plan=dependency_fixture.PREPARED_DEPENDENCY_SUPPORT
    peripheral=fixture.split('typealias ColorBlendBinder',1)[1].split('enum SceneMatrix',1)[0]
    geometry=fixture.split('struct SceneGeometryProduct',1)[1].split('final class SceneImageLayerPipeline',1)[0]
    return ('import Foundation\nimport CoreGraphics\nimport Metal\nimport simd\n'
        +plan
        +'typealias ColorBlendBinder'+peripheral+'struct SceneGeometryProduct'+geometry
        +DEPENDENCY_EXTRA)

DEPENDENCY_EXTRA = r'''
enum SceneTextureLoadOutcome {
 case loaded(MTLTexture);case decodeFailed(String);case textureAllocationFailed(width:Int,height:Int)
}
final class SceneGraphRenderTargetResidencyPin {
 func release() {fatalError("graph residency outside this source-only probe")}
}
extension SceneLayerFragmentUniforms {
 static func neutral()->Self {
  .init(time:0,alpha:1,dependencyBlendMode:0,usesDependencyBlend:0,cursorUV:.zero,
        sourceSampling:.zero,tint:SIMD4(repeating:1),
        textureFrame0:SceneTextureUVTransform.identity.uniform0,
        textureFrame1:SceneTextureUVTransform.identity.uniform1)
 }
}
// captureSource's optional image-lighting route is outside this probe. If a
// fixture accidentally selects it, fail rather than emulate a lit algorithm.
struct UnusedLitPipeline {
 func bind(encoder:MTLRenderCommandEncoder) {fatalError("unexpected lit-image route")}
 func drawLayer(texture:MTLTexture,normalTexture:MTLTexture?,materialMapTexture:MTLTexture?,
  environmentTexture:MTLTexture?,mvp:simd_float4x4,uniforms:SceneLayerFragmentUniforms,
  litPayload:Int,encoder:MTLRenderCommandEncoder) {fatalError("unexpected lit-image route")}
}
struct SceneBaseMaterialLitCapturePayload {
 var pipeline:UnusedLitPipeline {fatalError("unexpected lit-image route")}
 var normalTexture:MTLTexture? {nil};var materialMapTexture:MTLTexture? {nil}
 var environmentTexture:MTLTexture? {nil};var lights:Int {0}
 func recordEnvironmentSample() {fatalError("unexpected lit-image route")}
 func resolvingEnvironment(for texture:MTLTexture,commandBuffer:MTLCommandBuffer)->Self? {fatalError("unexpected lit-image route")}
 func validated(for texture:MTLTexture)->Self? {fatalError("unexpected lit-image route")}
}
'''

from script.tests.scene import test_scene_directional_shadow_frame_owner as frame_fixture
from script.tests.scene import test_scene_offscreen_texture_pool as pool_fixture
from script.tests.scene.test_scene_resolved_material_runtime_bridge import RESOURCE_PHASE_UNAVAILABLE_HANDLE_SUPPORT

ORDERED_SOURCES=list(dict.fromkeys([*DEPENDENCY_SOURCES,*frame_fixture.SOURCES]))

def ordered_support():
    dep=dependency_support()
    a=dep.index('enum SceneEffectSourceExtentContract');b=dep.index('struct SceneGeometryProduct',a)
    dep=dep[:a]+dep[b:]
    descriptor=frame_fixture.SHELL.split('struct SceneLayerDisplayScriptOwnership',1)[1].split('struct SceneFrameContext',1)[0]
    descriptor='struct SceneLayerDisplayScriptOwnership'+descriptor
    descriptor=descriptor.replace('var utilityLayer:Bool? = false','var utilityLayer:SceneUtilityLayer? = nil')
    descriptor=descriptor.replace('var colorBlendMode:Int? = nil','var colorBlendMode:Int? = nil;var imageMaterialRenderState:SceneMaterialRenderState? = nil\n  var colorRGB:[Double]? = nil; var clampUVs:Bool? = nil; var noInterpolation:Bool? = nil\n  struct Effect {let visible:Bool?}; var effects:[Effect]=[]')
    descriptor=descriptor.replace(' let lighting:LightingDescriptor?;let layers:[Layer];let renderOrderLayerIDs:[Int]',
        ' struct ColorTargetFormat {let metalPixelFormat:MTLPixelFormat = .bgra8Unorm}\n'
        ' let colorTargetFormat=ColorTargetFormat();var lighting:LightingDescriptor? = nil\n'
        ' let layers:[Layer];var renderOrderLayerIDs:[Int]=[]\n'
        ' var bindings:[Int:SceneDependencyRenderPlan.Binding]=[:]\n'
        ' var graphOutputProviderLayerIDs:Set<Int>=[]\n'
        ' var aggregates:[Int:SceneDependencyRenderPlan.MultiProviderAggregate]=[:]\n'
        ' var staticModelConsumerProviders:[Int:Int]=[:]')
    dep=dep.replace(dependency_fixture.DESCRIPTOR_SUPPORT,descriptor,1)
    # Real offscreen pool sources supply the residency pin type.
    a=dep.index('final class SceneGraphRenderTargetResidencyPin');b=dep.index('extension SceneLayerFragmentUniforms',a)
    dep=dep[:a]+dep[b:]
    prepared=frame_fixture.SHELL.split('struct SceneFrameContext',1)[1].split('struct NamedAlbedo',1)[0]
    prepared=('struct SceneFrameContext'+prepared).replace('named(String)', 'named(SceneNamedTextureReference)').replace('namedAlbedo:String?=nil', 'namedAlbedo:SceneNamedTextureReference?=nil')
    group=frame_fixture.SHELL.split('struct SceneCompositionGroupFrameRuntime',1)[1].split('final class SceneMetalRenderer',1)[0]
    group=('struct SceneCompositionGroupFrameRuntime'+group).replace('struct SceneBaseImageTextureSnapshot {}','struct SceneBaseImageTextureSnapshot {let sources:[Int:FixtureSource]}')
    group=group.replace('struct FixtureImageSelection {let source:MTLTexture?}',
                        'struct FixtureImageSelection {let source:FixtureSource?}')
    stage=pool_fixture.SUPPORT.split('struct SceneEffectStageExecutionPlan',1)[1].split('nonisolated enum SceneFrameTextureIdentity',1)[0]
    return dep+prepared+group+'struct SceneEffectStageExecutionPlan'+stage+ORDERED_RENDERER

_ORDERED_HARNESS=(Path(__file__).resolve().parents[1] / 'fixtures'/'SceneNamedModelShadowOrderedHarness.swift').read_text(encoding='utf-8')
_ORDERED_MAIN_OFFSET=_ORDERED_HARNESS.index('\n@main enum OrderedProbe {')
ORDERED_RENDERER=_ORDERED_HARNESS[:_ORDERED_MAIN_OFFSET]
ORDERED_MAIN=_ORDERED_HARNESS[_ORDERED_MAIN_OFFSET:]

ADMISSION_SOURCES=list(dict.fromkeys([*ORDERED_SOURCES,
 SCENE/'Rendering/Frame/SceneResolvedMaterialFramePreflight+Admission.swift',
 SCENE/'Rendering/Frame/SceneResolvedMaterialFramePreflight+LitCapture.swift',
 SCENE/'Rendering/Metal/SceneLitImageLayerPipeline.swift',
 SCENE/'Runtime/Frame/SceneStaticModelMaterialBindings.swift',
 SCENE/'Compilation/Material/SceneBaseMaterialLightingProfile.swift',
 SCENE/'Rendering/Geometry/SceneCaptureGeometry.swift', SCENE/'Rendering/Geometry/SceneLayerCursorGeometry.swift',
 SCENE/'Rendering/Composition/SceneLayerColorBlendPipeline.swift',
 SCENE/'Rendering/Composition/SceneBlendModeShaderSource.swift']))

def admission_support():
    s=projection_support()+completed_source_uniforms_support()+ordered_support()
    s=s.replace('typealias ColorBlendBinder = () -> Void','typealias ColorBlendBinder = (MTLRenderCommandEncoder, MTLTexture, simd_float4x4) -> Void')
    s=s.replace('struct SceneGeometryProduct {','struct SceneGeometryProduct {\n typealias ColorBlendBinder = (MTLRenderCommandEncoder, MTLTexture, simd_float4x4) -> Void')
    s=s.replace('enum SceneLayerColorBlendRenderer {static func supports(_ mode:Int)->Bool {fatalError("unused snapshot-demand shell")}}','')
    a=s.index('// captureSource\'s optional image-lighting route');b=s.index('struct SceneFrameContext',a)
    s=s[:a]+s[b:]
    a=s.index('enum SceneCaptureGeometryResolver');b=s.index('enum SceneTextureLoadOutcome',a)
    s=s[:a]+s[b:]
    a=s.index(' func compositionScratchDimensions(',s.index('final class SceneMetalRenderer'))
    s=s[:a]+s[s.index('\n}',a):]
    s=s.replace('enum Kind { case composition }','enum Kind { case composition, fullscreen }')
    s=s.replace('var effects:[Effect]=[]','var effects:[Effect]=[]\n  var renderSizeWH:[Float]? = nil;var puppetMeshPath:String? = nil\n  var isImageRenderable:Bool {contentKind=="image" || contentKind=="solid"}')
    s=s.replace('struct SceneFrameContext { let dynamicValues:SceneDynamicSnapshot }',
        'struct SceneFrameContext { let dynamicValues:SceneDynamicSnapshot;var cameraParallaxPosition=SIMD2<Float>.zero;var screenSize=CGSize(width:256,height:256) }')
    s=s.replace('struct SceneBaseImageTextureSnapshot {let sources:[Int:FixtureSource]}',
        'struct SceneBaseImageTextureSnapshot {let sources:[Int:FixtureSource];var geometryProducts:[Int:SceneGeometryProduct]=[:]\n func layerSourceRenderSize(for id:Int)->[Float]? {nil};func layerSourceTextPlacement(for id:Int) -> (centerOffsetY: Float, rasterOffsetY: Float)? {nil}}')
    s=s.replace('let candidate:SceneTextureCandidate;','let candidate:SceneTextureCandidate?;')
    s=s.replace(' let imageCompositor=SceneImageLayerCompositor()',
        ' let imageCompositor=SceneImageLayerCompositor()\n var baseMaterialProviderBindings=FixtureProfiles()\n let pipelineRepository:FixturePipelines\n let renderDescriptor:SceneRenderDescriptor')
    s=s.replace('self.device=device;staticModelResources=resources',
        'self.device=device;staticModelResources=resources;renderDescriptor=descriptor\n  pipelineRepository=FixturePipelines(litImageLayer:SceneLitImageLayerPipeline(device:device))')
    s=s.replace('struct ColorTargetFormat {let metalPixelFormat:',
        ' struct ColorTargetFormat {let metalPixelFormat:')
    s=s.replace('struct SceneResolvedMaterialFrameTargetPlan {}',
        'struct SceneResolvedMaterialFrameTargetPlan {let token:SceneResolvedMaterialExecutionCapabilityCatalog.Token;let allocation:ScenePersistentGraphTargetFramePlan}')
    return s+RESOURCE_PHASE_UNAVAILABLE_HANDLE_SUPPORT+ADMISSION_EXTRA

ADMISSION_EXTRA=(Path(__file__).resolve().parents[1] / 'fixtures'/'SceneNamedModelShadowAdmissionSupport.swift').read_text(encoding='utf-8')

NAMED_RECEIVER_FUNCTIONS=r'''

 static func namedReceivers(_ mode:String,_ d:MTLDevice,_ q:MTLCommandQueue)throws->[String:Any] {
  let model=SceneStaticModelPipeline(device:d)!,image=SceneImageLayerPipeline(device:d)!
  func quad(_ x:Float,_ y:Float,_ width:Float,_ height:Float,_ z:Float)->SceneStaticModelMesh {
   let positions=[SIMD3(x,y,z),SIMD3(x+width,y,z),SIMD3(x+width,y+height,z),SIMD3(x,y+height,z)]
   return model.makeMesh(model: SceneStaticModelFixture.model(vertices:positions.map{.init(position:SIMD3($0.x,-$0.y,$0.z),normal:SIMD3(0,0,1),tangent:SIMD4(1,0,0,1),uv:SIMD2(repeating:0.5))},indices:[0,2,1,0,3,2]))!
  }
  let reference=SceneNamedTextureReference(providerLayerID:11,variant:.primary)
  let provider=SceneRenderDescriptor.Layer(id:11,visible:false,contentKind:"image")
  let caster=SceneRenderDescriptor.Layer(id:1,modelShadowCastIntent:mode=="no-caster" ? .disabled:.enabled)
  let receiverA=SceneRenderDescriptor.Layer(id:2,modelShadowCastIntent:.disabled)
  let receiverB=SceneRenderDescriptor.Layer(id:3,modelShadowCastIntent:.disabled)
  let layers=[caster,provider,receiverA,receiverB]
  let descriptor=SceneRenderDescriptor(layers:layers,renderOrderLayerIDs:layers.map(\.id),staticModelConsumerProviders:[2:11,3:11])
  let white=texture(d,1,[255,255,255,255])
  func entry(_ mesh:SceneStaticModelMesh,_ isNamed:Bool)->ScenePreparedStaticModelResources.Entry {
   .init(materialPath:"materials/unseen/runtime.json",dynamicMaterialPath:"",mesh:mesh,
    albedo:isNamed ? nil:PreparedTexture(texture:white),namedAlbedo:isNamed ? reference:nil,material:material(SIMD3(repeating:1)))
  }
  let entries=[1:[entry(quad(20,20,16,24,10),false)],
               2:[entry(quad(0,0,64,32,0),true)],
               3:[entry(quad(0,32,64,32,0),true)]]
  let renderer=SceneMetalRenderer(device:d,resources:.init(pipeline:model,entries:entries),descriptor:descriptor)
  let pool=SceneOffscreenTexturePool(device:d,pixelFormat:.bgra8Unorm,residentByteBudget:16*1024*1024)
  let light=SceneLightSnapshot.Directional(layerID:7,castsShadow:true,directionTowardLight:SIMD3(1,0,1),color:SIMD3(repeating:1),intensity:0.5)
  let lighting=SceneLightSnapshot(ambient:SIMD3(repeating:0.2),skylight:.zero,directional:[light],point:[],spot:[],overflowCount:0)
  let camera=SceneParticleCameraFrame(camera:descriptor.camera,viewportSize:CGSize(width:64,height:64))
  let frame=SceneFrameContext(dynamicValues:.empty(frameIndex:1,generation:1))
  let green=texture(d,64,[0,255,0,255]),output=texture(d,64,[0,0,0,255])
  let sources=SceneBaseImageTextureSnapshot(sources:[11:source(green)])
  let epoch=renderer.textureRegistry.beginFrame(frameIndex:1,layerSources:[:],assetStates:renderer.fixtureAssetStates())
  let cb=q.makeCommandBuffer()!,event=d.makeSharedEvent()!
  if mode=="flight" {cb.encodeWaitForEvent(event,value:1)}
  let pass=SceneMainPassEncoder(commandBuffer:cb,target:output,clearColor:MTLClearColorMake(0,0,0,1),clearEnabled:true)
  let state=SceneMetalRenderer.StaticModelFrame(commandBuffer:cb,
   shadowDimensionLimit:SceneShadowQuality.high.directionalDimensionLimit)
  var leases:[SceneParticleDepthTargetLease]=[]
  let before=captures()
  let invalid=renderer.prepareOrderedModelShadow(state:state,lights:[.directional(light)],lighting:lighting,orderedLayers:layers,
   visible:[1,2,3],activeNamedModels:[2,3],forwardGraphProviders:[],framePlans:[:],imageTextures:sources,imagePipeline:image,
   frameContext:frame,worldFrames:[:],cameraFrame:camera,parallax:.init(),viewportSize:CGSize(width:64,height:64),
   batches:[:],particlePipeline:nil,mainPass:pass,groups:nil,utilityExecution:renderer.utilityExecution,pool:pool,commandBuffer:cb,leases:&leases,
   terminalCapacity:{true},recordsEvidence:false)
  let shadowCreated = !state.shadows.isEmpty
  let current=renderer.textureRegistry.completeNamedLayerTargetTexture(reference:reference,frameEpoch:epoch)!
  let sharedCurrent=[2,3].allSatisfy{state.prepared?[$0]?.first?.texture === current}
  let noReceiverCast=[receiverA,receiverB].allSatisfy{$0.modelShadowCastIntent == .disabled}
  let depthBefore=leases.count
  var drawn:[Bool]=[]
  for layer in [caster,receiverA,receiverB] {
   drawn.append(renderer.drawStaticModel(layer:layer,state:state,worldFrames:[:],frameContext:frame,cameraFrame:camera,
    lighting:lighting,pass:pass,commandBuffer:cb,leases:&leases))
  }
  // The original provider visit must reuse the current completed publication.
  precondition(renderer.captureRawDependencyProvider(layer:provider,source:source(green),imageTextures:sources,imagePipeline:image,
   frameContext:frame,worldFrames:[:],cameraFrame:camera,parallax:.init(),viewportSize:CGSize(width:64,height:64),mainPass:pass) == .published)
  precondition(pass.finishEnsuringClear())
  let readback=texture(d,64,[0,0,0,0]),blit=cb.makeBlitCommandEncoder()!
  blit.copy(from:current,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),sourceSize:MTLSize(width:64,height:64,depth:1),to:readback,destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin(x:0,y:0,z:0));blit.endEncoding()
  let capturedOnce=captures()-before
  let originalShadowBytes=pool.residentByteCost
  let oldDepth=leases.first!.texture
  state.arm(on:cb);for lease in leases {lease.arm(on:cb)};pass.armCompositionPins()
  renderer.textureRegistry.commitFramePublication()
  let completion=DispatchSemaphore(value:0)
  cb.addCompletedHandler{_ in completion.signal()}
  cb.commit()
  var flight:[String:Any]=[:]
  if mode=="flight" {
   // No waitUntilScheduled: the hardware wait guarantees no completion until
   // the CPU releases the shared event, without sleeping or timing assumptions.
   defer {event.signaledValue=1}
   let pending=cb.status != .completed && cb.status != .error
   state.prepared=nil
   pool.reset()
   let retainedAfterReset=pool.residentByteCost
   let size=128,newOutput=texture(d,size,[0,0,0,255]),blue=texture(d,size,[0,0,255,255])
   let cancelledCB=q.makeCommandBuffer()!
   let cancelledPass=SceneMainPassEncoder(commandBuffer:cancelledCB,target:newOutput,clearColor:MTLClearColorMake(0,0,0,1),clearEnabled:true)
   let nextEpoch=renderer.textureRegistry.beginFrame(frameIndex:2,layerSources:[:],assetStates:renderer.fixtureAssetStates())
   let nextFrame=SceneFrameContext(dynamicValues:.empty(frameIndex:2,generation:1))
   let nextState=SceneMetalRenderer.StaticModelFrame(commandBuffer:cancelledCB,
    shadowDimensionLimit:SceneShadowQuality.high.directionalDimensionLimit)
   var nextLeases:[SceneParticleDepthTargetLease]=[]
   let nextSources=SceneBaseImageTextureSnapshot(sources:[11:source(blue)])
   let nextInvalid=renderer.prepareOrderedModelShadow(state:nextState,lights:[.directional(light)],lighting:lighting,orderedLayers:layers,
    visible:[1,2,3],activeNamedModels:[2,3],forwardGraphProviders:[],framePlans:[:],imageTextures:nextSources,imagePipeline:image,
    frameContext:nextFrame,worldFrames:[:],cameraFrame:camera,parallax:.init(),viewportSize:CGSize(width:size,height:size),
    batches:[:],particlePipeline:nil,mainPass:cancelledPass,groups:nil,utilityExecution:renderer.utilityExecution,pool:pool,commandBuffer:cancelledCB,leases:&nextLeases,
    terminalCapacity:{true},recordsEvidence:false)
   let resized=renderer.textureRegistry.completeNamedLayerTargetTexture(reference:reference,frameEpoch:nextEpoch)!
   let newShadow = !nextState.shadows.isEmpty
   let independentDepth=nextLeases.first!.texture !== oldDepth
   let cancelledDepth=nextLeases.first!.texture
   cancelledPass.closeForOffscreen();cancelledPass.cancelCompositionPins()
   nextState.cancel();nextState.prepared=nil;nextLeases.forEach{$0.cancel()}
   renderer.textureRegistry.discardFramePublication();pool.reset()
   let afterCancel=pool.residentByteCost
   guard case let .acquired(reused)=renderer.staticModelDepthTargetPool.acquire(device:d,width:size,height:size,on:q.makeCommandBuffer()!) else {preconditionFailure("cancelled depth")}
   let cancelledDepthReusable=reused.texture === cancelledDepth;reused.cancel()
   flight=["pending":pending,"originalShadowBytes":originalShadowBytes,"retainedAfterReset":retainedAfterReset,
    "retainedAfterCancel":afterCancel,"nextInvalid":nextInvalid as Any? ?? NSNull(),"nextShadow":newShadow,
    "resizedNamed":resized !== current && resized.width==128 && current.width==64,
    "independentDepth":independentDepth,"cancelledDepthReusable":cancelledDepthReusable,
    "cancelledCBNotSubmitted":cancelledCB.status == .notEnqueued]
  }
  // Signals the unblocked modes harmlessly as well.
  event.signaledValue=1
  precondition(completion.wait(timeout:.now()+10) == .success)
  cb.waitUntilCompleted();precondition(cb.status == .completed)
  var captured=[UInt8](repeating:0,count:4)
  readback.getBytes(&captured,bytesPerRow:4,from:MTLRegionMake2D(32,32,1,1),mipmapLevel:0)
  func rgba(_ x:Int,_ y:Int)->[UInt8] {
   var p=[UInt8](repeating:0,count:4)
   output.getBytes(&p,bytesPerRow:4,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0)
   return [p[2],p[1],p[0],p[3]]
  }
  if mode=="flight" {
   flight["residentAfterCompletion"]=pool.residentByteCost
   guard case let .acquired(completedLease)=renderer.staticModelDepthTargetPool.acquire(device:d,width:64,height:64,on:q.makeCommandBuffer()!) else {preconditionFailure("completed depth")}
   flight["completedDepthReusable"]=completedLease.texture === oldDepth;completedLease.cancel()
  }
  return ["mode":mode,"invalid":invalid as Any? ?? NSNull(),"shadow":shadowCreated,"sameCurrent":sharedCurrent,
   "receiversCastDisabled":noReceiverCast,"drawn":drawn,"copies":capturedOnce,
   "depthBefore":depthBefore,"depthAfter":leases.count,"completed":true,
   "namedRGBA":[captured[2],captured[1],captured[0],captured[3]],
   "shadowPixels":[rgba(16,28),rgba(16,36)],"healthyPixels":[rgba(8,12),rgba(8,52)],"flight":flight]
 }
'''

def named_receivers_main():
    helpers=ORDERED_MAIN[ORDERED_MAIN.index(' static func texture('):ORDERED_MAIN.index(' static func run(')]
    return r'''
@main enum NamedReceiverProbe {
 static func main() throws {
  guard let d=MTLCreateSystemDefaultDevice(),let q=d.makeCommandQueue() else {print("{\"metalUnavailable\":true}");return}
  var rows:[[String:Any]]=[]
  for mode in ["shadow","no-caster","flight"] {rows.append(try autoreleasepool{try namedReceivers(mode,d,q)})}
  print(String(decoding:try JSONSerialization.data(withJSONObject:["rows":rows]),as:UTF8.self))
 }
'''+helpers+NAMED_RECEIVER_FUNCTIONS+'}\n'

# Assertions for f5 integration. Chosen before GPU execution; geometry rays:
# receiver (16,28,0)/(16,36,0) + t*(1,0,1), t=10 => caster (26,y,10).
# Healthy (8,12,0)/(8,52,0) rays miss caster y=[20,44].
def assert_named_receiver_rows(test, rows):
    by_mode={r['mode']:r for r in rows}
    for r in rows:
        test.assertIsNone(r['invalid'])
        test.assertTrue(r['completed'] and r['sameCurrent'] and r['receiversCastDisabled'])
        test.assertEqual(r['drawn'],[True,True,True])
        test.assertEqual(r['copies'],1)
        test.assertEqual(r['depthBefore'],r['depthAfter'])
        test.assertEqual(r['namedRGBA'],[0,255,0,255])
    test.assertTrue(by_mode['shadow']['shadow'])
    test.assertFalse(by_mode['no-caster']['shadow'])
    for on,off in zip(by_mode['shadow']['shadowPixels'],by_mode['no-caster']['shadowPixels']):
        # Shadow-to-lit contrast = the spot's direct term, which the official
        # energy contract scales by k=0.30 (2026-10-06): measured 25→41 green
        # (16 levels of direct over the ramped ambient), so the positivity
        # margin tracks the contracted magnitude rather than the pre-k era.
        test.assertLess(on[1],off[1]-10)
        test.assertEqual(on[3],off[3])
    test.assertEqual(by_mode['shadow']['healthyPixels'],by_mode['no-caster']['healthyPixels'])
    flight=by_mode['flight']; test.assertTrue(flight['shadow'])
    test.assertEqual(flight['shadowPixels'],by_mode['shadow']['shadowPixels'])
    test.assertEqual(flight['healthyPixels'],by_mode['shadow']['healthyPixels'])
    r=flight['flight']
    for k in ['pending','nextShadow','resizedNamed','independentDepth','cancelledDepthReusable','cancelledCBNotSubmitted','completedDepthReusable']:
        test.assertTrue(r[k],k)
    test.assertIsNone(r['nextInvalid'])
    test.assertGreater(r['originalShadowBytes'],0)
    test.assertEqual(r['retainedAfterReset'],r['originalShadowBytes'])
    test.assertEqual(r['retainedAfterCancel'],r['originalShadowBytes'])
    test.assertEqual(r['residentAfterCompletion'],0)

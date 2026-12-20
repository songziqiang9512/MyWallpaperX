"""Shared Scene fixtures for static model parts probes."""

import json

from pathlib import Path

import struct

from script.tests.scene import test_scene_static_model_reader as reader
from script.tests.scene import test_scene_directional_shadow_frame_owner as frame
from script.tests.scene import test_scene_directional_shadow as native
from script.tests.scene import test_scene_alpha_display_builder_fixture as builder
from script.tests.scene import test_scene_puppet_playback as puppet

from script.tests.scene.test_scene_directional_shadow_integration import png, quad, make_package
from script.tests.scene.test_scene_prepared_script_resource_catalog import swift_declaration

REPO = Path(__file__).resolve().parents[3]
SCENE = REPO/'MyWallpaperX/Core/SteamWorkshopScene'
RESOURCE_SOURCE = SCENE/'Resources/Textures/ScenePreparedStaticModelResources.swift'
MODEL_METAL = SCENE/'Rendering/Composition/SceneStaticModel.metal'
PALETTE = [[255,0,0,255],[0,255,0,255],[0,0,255,255],[255,255,0,255],
           [255,0,255,255],[0,255,255,255],[255,255,255,255],[0,0,0,255]]

def join_parts(blobs):
    """Assemble complete MDLV0023 bodies, preserving file order."""
    result = bytearray(blobs[0][:-7])
    struct.pack_into('<I', result, 17, len(blobs))
    for blob in blobs[1:]:
        result.extend(b'\0'*6 + blob[21:-7])
    return bytes(result) + b'\0'*7

def native_fixture(count, *, bad=False, overlap=False, equivalent_paths=False, renamed=False):
    entries = {}
    parts = []
    expected = []
    height = max(128, ((count + 7) // 8) * 16)
    model_path = 'models/Renamed sixty-five Ω.mdl' if renamed else 'models/parts.mdl'
    for i in range(count):
        x, y = (i % 8)*16+8, (i//8)*16+8
        if overlap:
            x, y = 32, 32
        path = f'materials/Renamed Ω {i:03}.json' if renamed else f'materials/part{i:03}.json'
        spelling = path
        if equivalent_paths:
            spelling = ('./'+path, path.replace('/', '//./'), path.replace('/', '\\.\\'))[i % 3]
        geometry = quad(x-5,x+5,y-5,y+5,float(i) if overlap else 0,spelling)
        parts.append(geometry)
        # Preserve all original 64 colors; the 65th is a separate bounded color.
        rgba = [32 + (i % 4)*64, 32 + ((i//4) % 4)*64, 32+(i//16)*64, 255] if i < 64 else [255,128,255,255]
        if overlap:
            rgba = PALETTE[i % 8]
        entries[f'materials/part{i:03}.rgba'] = bytes(rgba)
        entries[f'materials/part{i:03}.png'] = png(rgba)
        entries[path] = json.dumps({'passes':[{'shader':'genericimage',
            'textures':[f'materials/part{i:03}.png'], 'combos':{'LIGHTING':0},
            'constantshadervalues':{'alpha': .5 if overlap else 1},
            'blending':'translucent' if overlap else 'normal',
            'depthwrite':'disabled' if overlap else 'enabled'}]}).encode()
        expected.append({'material':path,'point':[x,y],'rgba':rgba})
    model = join_parts(parts)
    if bad:
        model = model[:-13]
    entries[model_path] = model
    entries['models/peer.mdl'] = quad(140,152,4,16,0,'materials/peer.json')
    entries['materials/peer.rgba'] = bytes([255,255,255,255])
    entries['materials/peer.png'] = png([255,255,255,255])
    entries['materials/peer.json'] = json.dumps({'passes':[{'shader':'genericimage',
        'textures':['materials/peer.png'],'combos':{'LIGHTING':0}}]}).encode()
    scene={'version':3,'general':{'orthogonalprojection':{'width':160,'height':height}},'objects':[
        {'id':1,'model':'models/peer.mdl','origin':f'0 {height} 0','perspective':False},
        {'id':2,'model':model_path,'origin':f'0 {height} 0','perspective':False}]}
    for obj in scene['objects']:
        obj['scale']='1 -1 1'  # Legacy canonical-down quad carrier, not the basis oracle.
    entries['scene.json']=json.dumps(scene).encode()
    entries['project.json']=json.dumps({'type':'scene','file':'scene.json'}).encode()
    return entries, expected

BUILDER_MAIN = (REPO/'script/tests/fixtures/scene/model/SceneStaticModelPartsDependencyChecks.swift').read_text()

def builder_support():
    return builder.HARNESS_SOURCE.split('@main',1)[0]+BUILDER_MAIN

# Native transport only. All material flags/extraction, reader, mesh upload and
# partial allocation policy remain inside the production resource owner.
RESOURCE_TRANSPORT=(REPO/'script/tests/fixtures/scene/model/SceneStaticModelPreparationSupport.swift').read_text()

def resource_support():
    s=frame.SHELL
    s=s.replace('var default2DOriginInputLayerID:Int? = nil',
        'var default2DOriginInputLayerID:Int? = nil;var clearEnabled=true')
    start=s.index('struct ScenePreparedStaticModelResources {');end=s.index('struct NamedAlbedo',start)
    s=s[:start]+s[end:]
    start=s.index('  for entry in resources.entries.values.flatMap({$0}) {')
    end=s.index('\n }\n}',start)
    s=s[:start]+s[end:]
    s=s.replace('expectedReference:String','expectedReference:SceneNamedTextureReference')
    s=s.replace('var colorBlendMode:Int? = nil','var colorBlendMode:Int? = nil;var staticModelPath:String?=nil;'
                'var imagePath:String?=nil;var staticBaseTexturePath:String?=nil')
    s=s.replace(' let lighting:LightingDescriptor?;let layers:[Layer];let renderOrderLayerIDs:[Int]',
                ' let lighting:LightingDescriptor?;let layers:[Layer];let renderOrderLayerIDs:[Int]\n var materialPasses:[MaterialPassDescriptor]=[];'
                'var modelMaterialLinks:[ModelMaterialLink]=[];let colorTargetFormat=ColorTargetFormat();var hdrEnabled:Bool=false')
    # Pure transport additions; all matrices still come from production owners.
    s=s.replace('var anglesXYZ:[Float]? = nil', 'var anglesXYZ:[Float]? = nil;'
        'var originXYZ:[Float]?=nil;var scaleXYZ:[Float]?=nil;'
        'var attachmentName:String?=nil;var parentAttachmentBindFrame:[Float]?=nil')
    # Static preparation now shares the production immutable initial-bone
    # projection. Compile that exact pure declaration without pulling the
    # unused image PlaybackState/renderer into this static resource carrier.
    load=(SCENE/'Systems/Puppet/ScenePuppetLayerLoad.swift').read_text()
    config=load[load.index('    nonisolated struct BoneConfiguration {'):
                load.index('    /// A launch may retain this result')]
    initial=swift_declaration(load, '    static func initialBoneConfiguration(')
    bones='\nenum ScenePuppetLayerLoad {\n'+config+initial+'\n}\n'
    properties=(SCENE/'Systems/Properties/ScenePuppetAnimationPropertyPreparation.swift').read_text()
    visibility=swift_declaration(properties, '    nonisolated static func visibilityTargets(')
    targets='\nenum ScenePuppetAnimationPropertyPreparation {\n'+visibility+'\n}\n'
    source_facts=(SCENE/'Runtime/Frame/SceneRuntimeSourceFacts.swift').read_text()
    source_type='\nextension SceneMdlStaticModel {\n'+swift_declaration(source_facts, '    nonisolated struct PreparedSource {')+'\n}\n'
    prepare=swift_declaration(source_facts, '    private func directStaticModelMaterialLinks(')
    prepare=prepare.replace('    private func ', '    func ', 1)
    prepared='\nstruct SourceFactsPreparationProbe {\n'+prepare+'\n}\n'+r'''
func prepareModelSources(_ descriptor:SceneRenderDescriptor, view:SceneResourceView) throws
    -> [String:SceneMdlStaticModel.PreparedSource] {
 var sources:[String:SceneMdlStaticModel.PreparedSource]=[:]
 _ = try SourceFactsPreparationProbe().directStaticModelMaterialLinks(
    document:.init(objects:descriptor.layers),resourceView:view,
    preparedStaticModel:{sources[$0]=$1})
 return sources
}
'''
    return frame.pool_fixture.SUPPORT+s+frame.UNUSED_ORDERED_SUPPORT+RESOURCE_TRANSPORT+bones+targets+source_type+prepared

NATIVE_SOURCES=list(dict.fromkeys([*frame.SOURCES,*reader.SWIFT_SOURCES,*puppet.SWIFT_SOURCES,RESOURCE_SOURCE,
    SCENE/'Resources/Assets/SceneResourceIndex.swift',
    SCENE/'Resources/Assets/SceneResourceView.swift',
    SCENE/'Resources/Textures/SceneTexturePathResolver.swift',
    SCENE/'Rendering/Lighting/SceneAuthoredShaderLightingInputs.swift',
    SCENE/'Systems/Properties/ScenePuppetAnimationPropertyTarget.swift',
    SCENE/'Format/SceneMdlPuppetAnimationReader.swift',
    SCENE/'Format/SceneMdlPuppetAttachmentReader.swift',
    SCENE/'Format/ScenePuppetBoneCatalog.swift',
    SCENE/'Systems/Script/ScenePuppetBoneTransformBridge.swift',
    SCENE/'Runtime/Frame/SceneStaticModelMaterialBindings.swift',
    SCENE/'Runtime/Frame/SceneMaterialRenderState.swift',
    SCENE/'Compilation/Material/SceneMaterialRenderState+Compilation.swift',
    SCENE/'Compilation/Material/SceneEffectTextureInput.swift',
    SCENE/'Compilation/Material/SceneRenderTargetVocabulary.swift',
    SCENE/'Resources/Textures/SceneNamedTextureReference.swift',
    SCENE/'Rendering/Geometry/SceneLayerWorldFrameResolver.swift',
    SCENE/'Rendering/Geometry/SceneLayerDynamicWorldFrameResolver.swift',
    SCENE/'Systems/Puppet/ScenePuppetAttachmentFrameSnapshot.swift',
    REPO/'script/tests/fixtures/scene/model/SceneStaticModelAnimationAttachmentChecks.swift',
    REPO/'script/tests/fixtures/scene/model/SceneStaticModelMaterialSelectionChecks.swift',
    REPO/'script/tests/fixtures/scene/model/SceneStaticModelVertexBasisChecks.swift']))

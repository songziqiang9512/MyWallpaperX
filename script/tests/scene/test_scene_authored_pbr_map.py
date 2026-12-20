#!/usr/bin/env python3
"""Self-authored packed map data through the actual common material producer."""
import unittest
import json, math, os, struct, subprocess, tempfile
from pathlib import Path
from script.tests.scene import test_scene_authored_normal as normal

def map_vectors():
    base=dict(rgba=[192,128,77,128],bits=3,allowed=11,material=[.2,.8],source=[.5,.25,.125,1],
              emission=[.25,.5,1,2],intensity=1,opacity=1,tint=[1,1,1],light=[0,0,1],normal=[0,0,1])
    specs=[('rg',{}),('metal',dict(bits=1)),('rough',dict(bits=2)),
           ('zero-metal',dict(bits=1,rgba=[0,128,77,128])),('zero-rough',dict(bits=2,rgba=[192,0,77,128])),
           ('polished-alloy',dict(bits=2,rgba=[192,0,77,128],material=[1,.8],emission=None)),
           ('renamed-silver-surface',dict(bits=2,rgba=[192,0,77,128],material=[1,.8],emission=None)),
           ('polished-dielectric',dict(bits=2,rgba=[192,0,77,128],material=[0,.8],emission=None)),
           ('small-positive-roughness',dict(bits=2,rgba=[192,1,77,128],material=[1,.8],emission=None)),
           ('zero-map-component-disabled',dict(bits=2,allowed=0,rgba=[192,0,77,128],material=[1,.5],emission=None)),
           ('zero-scalar-preserved-without-roughness-map',dict(bits=8,material=[1,0],emission=None)),
           ('emission-only-preserves-mr',dict(bits=8)),('all-three',dict(bits=11)),
           ('components-disabled',dict(bits=11,allowed=0)),
           ('no-header',dict(bits=0)),
           ('no-light-black',dict(bits=8,intensity=0,source=[0,0,0,.5],emission=[1,1,1,1],rgba=[255]*4)),
           ('no-light-dark-orange',dict(bits=8,intensity=0,source=[.125,.03125,.0078125,.5],emission=[1,1,1,1],rgba=[255]*4)),
           ('no-light-white',dict(bits=8,intensity=0,source=[.5,.5,.5,.5],emission=[1,1,1,1],rgba=[255]*4)),
           ('coverage-quarter',dict(bits=8,intensity=0,source=[.0625,.015625,.00390625,.25],
                                    emission=[1,1,1,1],rgba=[255]*4,tint=[.5,.25,1],opacity=.5)),
           ('coverage-zero',dict(bits=11,source=[0,0,0,0])),
           ('emission-zero',dict(bits=8,intensity=0,rgba=[255,255,255,0])),
           ('brightness-zero',dict(bits=8,intensity=0,emission=[1,1,1,0])),
           ('hdr-emission',dict(bits=8,intensity=0,emission=[1,2,3,1000000])),
           ('extreme-covered',dict(bits=8,intensity=0,emission=[1e20,2e20,3e20,1e20],opacity=1e-18,tint=[1e-20]*3)),
           ('hdr-small-coverage',dict(bits=8,intensity=0,source=[2**-12,2**-14,2**-16,2**-10],
                                    emission=[1e20]*4,opacity=1e-12,tint=[1e-20]*3)),
           ('non-axis-lit',dict(light=[.6,.2,1],normal=[0,0,1])),
           ('normal-opposite-emission',dict(bits=8,intensity=0,normal=[0,0,-1])),
           ('invalid-emission-keeps-mr',dict(bits=11,emission=None))]
    vectors=[dict(base,**changes,name=name) for name,changes in specs]
    for fmt,alpha in [(7,255),(6,136),(4,128)]:
        vectors.append(dict(base,name=f'tex-format-{fmt}-rg',format=fmt,rgba=[255,0,0,alpha],bits=3))
    for name,changes in [
        ('headerless-explicit-metal',dict(allowed=1,required=1,emission=None)),
        ('headerless-explicit-rough',dict(allowed=2,required=2,material=[1,1],emission=None)),
        ('headerless-explicit-emission',dict(allowed=8,required=8,intensity=0)),
        ('renamed-headerless-forced-components',dict(allowed=3,required=3,emission=None,headerlessPath='independent/重命名-components.png')),
        ('forced-emission-conflicting-header',dict(headerless=False,bits=1,allowed=9,required=8)),
        ('explicit-cannot-enable-disallowed-component',dict(allowed=0,required=15))]:
        vectors.append(dict(base,**(dict(headerless=True,bits=0,rgba=[255,128,0,128])|changes),name=name))
    return vectors

def map_oracle(v):
    # Independent double calculation, with explicitly represented Float32 inputs.
    f=lambda x:struct.unpack('f',struct.pack('f',x))[0]
    unit=lambda a:[x/math.sqrt(sum(y*y for y in a)) for x in a]
    n,l=unit(list(map(f,v['normal']))),unit(list(map(f,v['light'])))
    view=[0,0,1];dot=lambda a,b:sum(x*y for x,y in zip(a,b))
    bits=((0 if v.get('headerless') else v['bits'])|v.get('required',0))&v['allowed'];sample=[f(x/255) for x in v['rgba']]
    m=sample[0] if bits&1 else f(v['material'][0]);r=sample[1] if bits&2 else f(v['material'][1])
    source=[struct.unpack('e',struct.pack('e',x))[0] for x in v['source']]
    if source[3]<=0:return [0,0,0,0]
    nl=max(0,min(1,dot(n,l)));nv=max(0,min(1,dot(n,view)))
    # Official 2D lit-image point contract (own-fixture, 2026-10-06): planar
    # (X/Y) falloff only and intensity amplified by k_2D=1.85.
    falloff=max(0,1-math.sqrt(sum(f(x)**2 for x in v['light'][:2]))/1000)**2
    result=[]
    for c in range(3):
        albedo=source[c]/source[3] if source[3]>0 else 0
        fresnel=.04*(1-m)+min(1,max(0,albedo))*m;spec=0
        if nl>0 and nv>0:
            h=unit([a+b for a,b in zip(l,view)])
            fresnel+=(1-fresnel)*(1-max(0,min(1,dot(view,h))))**5
            if r>0:
                nh=max(0,min(1,dot(n,h)));a=max(.01,r*r)
                D=a*a/(math.pi*(1+(a*a-1)*nh*nh)**2)
                lam=lambda x:(math.sqrt(1+a*a*(1-x*x)/(x*x))-1)/2
                G=1/(1+lam(nl)+lam(nv))
                spec=math.pi*D*G*fresnel/(4*nl*nv)*nl
        direct=((1-m)*(1-fresnel)*albedo*nl+spec)*source[3]*f(v['intensity'])*1.85*falloff
        emission=sample[3]*f(v['emission'][c])*f(v['emission'][3])*source[c] if bits&8 and v['emission'] else 0
        result.append(min(65504,max(0,(direct+emission)*f(v['tint'][c])*f(v['opacity']))))
    return result+[source[3]*f(v['opacity'])]

class SceneAuthoredPBRMapTests(unittest.TestCase):
    def test_reflection_intent_from_authored_input(self):
        from script.tests.scene import test_scene_alpha_display_builder_fixture as builder
        support=builder.HARNESS_SOURCE.split('@main',1)[0]+r'''
enum SceneTextureLoadPurpose { case normal, mask }
struct SceneAssetTextureIdentity: Equatable, Sendable {
    let path:String;let purpose:SceneTextureLoadPurpose
    init?(virtualPath:String,purpose:SceneTextureLoadPurpose) { self.path=virtualPath;self.purpose=purpose }
}
@main enum ReflectionProfileProbe {
    static func main() throws {
        let facts=try SceneRuntimeSourceFactsBuilder().build(rootURL:URL(fileURLWithPath:CommandLine.arguments[1]))
        let document=facts.sceneDocument!,descriptor=facts.renderDescriptor!
        let instances=Dictionary(uniqueKeysWithValues:document.objects.compactMap { o in o.materialInstance.map { (o.id,$0) } })
        let profiles=SceneBaseMaterialLightingProfileCompiler.profiles(descriptor:descriptor,materialInstancesByLayerID:instances,materialPropertyTargets:[])
        let disabled=SceneBaseMaterialLightingProfileCompiler.profiles(descriptor:descriptor,
            materialInstancesByLayerID:instances,materialPropertyTargets:[],defaultScreenReflectionsEnabled:false)
        let passes=SceneMaterialPropertyBindingCompiler.imageMaterialPasses(descriptor:descriptor)
        func describe(_ input: [Int: SceneBaseMaterialLightingProfile]) -> [[String:Any]] {
            descriptor.layers.map { layer in
                let p=input[layer.id]!
                let emission: [Float]?
                if case let .constant(value) = p.emission { emission = [value.x,value.y,value.z,value.w] } else { emission = nil }
                let alpha: Float?
                if case let .constant(value) = SceneMaterialPropertyBindingCompiler.sourceMaterialAlpha(
                    layer: layer, instance: instances[layer.id], passes: passes[layer.id] ?? [],
                    materialPropertyTargets: []) { alpha = value } else { alpha = nil }
                return ["id":layer.id,"direct":p.lightingEnabled,"surface":p.surfaceEnabled,
                    "reflection":p.reflection.map { [$0.x,$0.y] } as Any? ?? NSNull(),
                    "screenTangent":p.usesScreenTangentReflection,"normalDemand":p.normalAsset != nil,
                    "normalAsset":p.normalAsset?.path as Any? ?? NSNull(),
                    "mapAsset":p.mapAsset?.path as Any? ?? NSNull(),
                    "reflectionMapAllowed":p.mapAllowedComponents & 4 != 0,
                    "enabledMapChannels":p.mapAllowedComponents,
                    "emission":emission as Any? ?? NSNull(),
                    "alpha":alpha as Any? ?? NSNull()]
            }
        }
        print(String(decoding:try JSONSerialization.data(withJSONObject:["default":describe(profiles),
            "disabled":describe(disabled)]),as:UTF8.self))
    }
}
'''
        base={'shader':'genericimage2','combos':{'LIGHTING':0,'REFLECTION':1,'NORMALMAP':1},
              'textures':['materials/base.png','materials/normal.png','materials/map.tex']}
        cases=[]
        def add(name,patch=None,instance=None,reflection=(1,4),direct=False):
            material=json.loads(json.dumps(base));material.update(patch or {})
            cases.append((name,material,instance,dict(reflection=list(reflection) if reflection is not None else None,
                         direct=direct,surface=direct or reflection is not None)))
        add('generic2-default')
        add('generic4-default',{'shader':'genericimage4'})
        add('independent-both',{'combos':{'LIGHTING':1,'REFLECTION':1}},direct=True)
        add('lit-shared-map-and-alpha',{'combos':{'LIGHTING':1,'REFLECTION':1,'REFLECTION_MAP':1},
            'constantshadervalues':{'Alpha':0.5,'emissivecolor':'0 0.5 0','emissivebrightness':2}},direct=True)
        add('lit-reflection-only-map',{'combos':{'LIGHTING':1,'REFLECTION':1,'REFLECTION_MAP':1,
            'METALLIC_MAP':0,'ROUGHNESS_MAP':0,'EMISSIVE_MAP':0}},direct=True)
        add('direct-only',{'combos':{'LIGHTING':1,'REFLECTION':0}},reflection=None,direct=True)
        add('reflection-zero',{'combos':{'LIGHTING':0,'REFLECTION':0}},reflection=None)
        add('strength-zero',{'constantshadervalues':{'reflectivity':0}},reflection=None)
        add('strength-four',{'constantshadervalues':{'reflectivity':4}},reflection=(4,4))
        add('distance-zero',{'shader':'genericimage4','constantshadervalues':{'reflectivitydistance':0}},reflection=(1,0))
        add('screen-with-world-distance',{'constantshadervalues':{'reflectivitydistance':0}},reflection=(1,0))
        add('screen-invalid-world-fallback',{'constantshadervalues':{'reflectivitydistance':-1}},reflection=None)
        add('instance-inherit',{'constantshadervalues':{'reflectivity':4}},instance={'constantshadervalues':{'roughness':.7}},reflection=(4,4))
        add('instance-override',{'constantshadervalues':{'reflectivity':4}},instance={'constantshadervalues':{'reflectivity':3}},reflection=(3,4))
        add('instance-null-closes',{'constantshadervalues':{'reflectivity':4}},instance={'constantshadervalues':{'reflectivity':None}},reflection=None)
        add('null-closes',{'constantshadervalues':{'reflectivity':None}},reflection=None)
        add('negative-closes',{'constantshadervalues':{'reflectivity':-1}},reflection=None)
        add('overflow-closes',{'constantshadervalues':{'reflectivity':1e100}},reflection=None)
        add('distance-negative-closes',{'shader':'genericimage4','constantshadervalues':{'reflectivitydistance':-1}},reflection=None)
        add('catalog-wrapper-unsupported',{'constantshadervalues':{'reflectivity':{'user':'strength','value':3}}},reflection=None)
        add('instance-startup',instance={'constantshadervalues':{'reflectivity':{'user':'strength','value':3}}},reflection=(2,4))
        add('instance-authored-fallback',instance={'constantshadervalues':{'reflectivity':{'user':'absent','value':3}}},reflection=(3,4))
        add('script-unsupported',instance={'constantshadervalues':{'reflectivity':{'value':3,'script':'export function update(v){return v;}'}}},reflection=None)
        add('custom-retained',{'shader':'own_shader'},reflection=None)
        add('implicit-direct-retained',{'shader':None,'combos':{'LIGHTING':1,'REFLECTION':1}},reflection=None,direct=True)
        slot3=['materials/base.png','materials/normal.png','materials/map.tex','materials/environment.png']
        direct_reflection={'LIGHTING':1,'REFLECTION':1}
        add('slot3-material-asset',{'textures':slot3,'combos':direct_reflection},reflection=None,direct=True)
        add('slot3-material-canonical',{'textures':slot3[:3]+['_rt_MipMappedFrameBuffer'],'combos':direct_reflection},reflection=None,direct=True)
        provider=[None,None,None,{'type':'system','name':'$mediaThumbnail'}]
        add('slot3-material-provider',{'usertextures':provider,'combos':direct_reflection},reflection=None,direct=True)
        add('slot3-instance-asset',instance={'textures':[None,None,None,'materials/other.png']},reflection=None)
        add('slot3-instance-canonical',instance={'textures':[None,None,None,'_rt_MipMappedFrameBuffer']},reflection=None)
        add('slot3-instance-provider',instance={'usertextures':provider},reflection=None)
        add('slot3-null-inherits-material',{'textures':slot3,'combos':direct_reflection},instance={'textures':[None,None,None,None]},reflection=None,direct=True)
        add('slot3-null-retains-provider',{'usertextures':provider,'combos':direct_reflection},instance={'usertextures':[None,None,None,None]},reflection=None,direct=True)
        add('slot3-null-default-stays-supported',instance={'textures':[None,None,None,None],'usertextures':[None,None,None,None]})
        with tempfile.TemporaryDirectory(prefix='mwx-reflection-profile-') as temporary:
            work=Path(temporary);(work/'materials').mkdir();(work/'models').mkdir();objects=[]
            for i,(name,material,instance,_) in enumerate(cases):
                (work/f'materials/{i}.json').write_text(json.dumps({'passes':[material]}))
                (work/f'models/{i}.json').write_text(json.dumps({'material':f'materials/{i}.json','width':64,'height':64}))
                obj={'id':i+1,'image':f'models/{i}.json'}
                if instance is not None:obj['instance']=instance
                objects.append(obj)
            (work/'project.json').write_text(json.dumps({'type':'scene','file':'scene.json','general':{'properties':{'strength':{'type':'slider','value':2}}}}))
            (work/'scene.json').write_text(json.dumps({'objects':objects}))
            source=work/'Harness.swift';source.write_text(support);binary=work/'probe'
            sources=list(dict.fromkeys(builder.SWIFT_SOURCES+[builder.SOURCE_ROOT/'Compilation/Material/SceneBaseMaterialLightingProfile.swift',builder.SOURCE_ROOT/'Compilation/ShaderContract/SceneBuiltinShaderIdentity.swift']))
            compile_result=subprocess.run(['xcrun','swiftc',*map(str,sources),str(source),'-module-cache-path',str(work/'cache'),'-o',str(binary)],capture_output=True,text=True)
            self.assertEqual(compile_result.returncode,0,compile_result.stderr)
            run=subprocess.run([str(binary),str(work)],capture_output=True,text=True);self.assertEqual(run.returncode,0,run.stderr)
            rows=json.loads(run.stdout)
            result=rows["default"]
            disabled=rows["disabled"]
            self.assertEqual(len(result),len(cases))
            self.assertEqual(len(disabled),len(cases))
            report=dict(schema='f5-authored-profile-v1',cases=[c[0] for c in cases],
                        actual=result,disabled=disabled)
            print(json.dumps(report,sort_keys=True))
            if destination:=os.environ.get('MWX_REFLECTION_EVIDENCE'):
                Path(destination).mkdir(parents=True,exist_ok=True)
                (Path(destination)/'authored-profile.json').write_text(json.dumps(report,indent=2))
            for actual,off,(name,_,_,expected) in zip(result,disabled,cases,strict=True):
                with self.subTest(name=name):
                    for key,wanted in expected.items():
                        self.assertEqual(actual[key],wanted,actual)
                    if expected['reflection'] is not None:
                        self.assertTrue(actual['normalDemand'],actual)
                    if name in {'generic2-default', 'screen-with-world-distance'}:
                        self.assertTrue(actual['screenTangent'], actual)
                    if name in {'generic4-default', 'distance-zero', 'distance-negative-closes', 'screen-invalid-world-fallback'}:
                        self.assertFalse(actual['screenTangent'], actual)
                    self.assertIsNone(off["reflection"],off)
                    self.assertFalse(off['screenTangent'], off)
                    self.assertFalse(off["reflectionMapAllowed"],off)
                    self.assertEqual(off["direct"],actual["direct"],off)
                    self.assertEqual(off["surface"],actual["direct"],off)
                    self.assertEqual(off["emission"],actual["emission"],off)
                    self.assertEqual(off["alpha"],actual["alpha"],off)
                    self.assertEqual(off["normalAsset"],actual["normalAsset"] if actual["direct"] else None,off)
                    non_reflection_channels = actual["enabledMapChannels"] & ~4 if actual["direct"] else 0
                    self.assertEqual(off["enabledMapChannels"],non_reflection_channels,off)
                    self.assertEqual(off["mapAsset"],actual["mapAsset"] if non_reflection_channels else None,off)
                    if name == "lit-shared-map-and-alpha":
                        self.assertEqual(off["mapAsset"],"materials/map.tex")
                        self.assertEqual(off["normalAsset"],"materials/normal.png")
                        self.assertEqual(off["emission"],[0,0.5,0,2])
                        self.assertEqual(off["alpha"],0.5)
                    if name == "lit-reflection-only-map":
                        self.assertEqual(actual["mapAsset"],"materials/map.tex")
                        self.assertEqual(off["normalAsset"],"materials/normal.png")
                        self.assertIsNone(off["mapAsset"])


    def test_authored_map_profile_and_emission_projection(self):
        from script.tests.scene import test_scene_alpha_display_builder_fixture as builder
        support=builder.HARNESS_SOURCE.split('@main',1)[0]+r'''
enum SceneTextureLoadPurpose { case normal, mask }
struct SceneAssetTextureIdentity: Equatable, Sendable {
    let path:String;let purpose:SceneTextureLoadPurpose
    init?(virtualPath:String,purpose:SceneTextureLoadPurpose) { self.path=virtualPath;self.purpose=purpose }
}
@main enum MapProfileProbe {
    static func main() throws {
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        let facts=try SceneRuntimeSourceFactsBuilder().build(rootURL:root)
        let document=facts.sceneDocument!,descriptor=facts.renderDescriptor!
        let instances=Dictionary(uniqueKeysWithValues:document.objects.compactMap { o in o.materialInstance.map { (o.id,$0) } })
        let profiles=SceneBaseMaterialLightingProfileCompiler.profiles(descriptor:descriptor,materialInstancesByLayerID:instances,materialPropertyTargets:[])
        let result=descriptor.layers.map { layer -> [String:Any] in
            let p=profiles[layer.id]!
            let source:String
            switch p.mapSource { case .disabled:source="disabled";case .invalid:source="invalid";case .unsupported:source="unsupported";case let .asset(a):source=a.path }
            let emission: [Float]?
            if case let .constant(value) = p.emission { emission = [value.x,value.y,value.z,value.w] } else { emission = nil }
            return ["id":layer.id,"source":source,"allowed":p.mapAllowedComponents,"required":p.mapRequiredComponents,
                "emission":emission as Any? ?? NSNull(),
                "material":p.scalarMaterial.map { [$0.x,$0.y] } as Any? ?? NSNull()]
        }
        print(String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self))
    }
}
'''
        base={'shader':'genericimage2','combos':{'LIGHTING':1},'textures':['materials/base.png','materials/normal.png','materials/map.tex']}
        cases=[]
        def add(name,patch=None,instance=None,source='materials/map.tex',emission=(1,1,1,1),allowed=11,required=0):
            material=json.loads(json.dumps(base));material.update(patch or {})
            cases.append((name,material,instance,dict(source=source,emission=list(emission) if emission is not None else None,allowed=allowed if emission is not None else allowed&3,required=required)))
        add('default')
        add('null-inherit',instance={'textures':[None,None,None]})
        add('instance-map',instance={'textures':[None,None,'materials/other.tex']},source='materials/other.tex')
        add('whole-disabled',{'combos':{'LIGHTING':1,'PBRMASKS':0},'usertextures':[None,None,'u']},source='disabled')
        add('explicit-enable',{'combos':{'LIGHTING':1,'PBRMASKS':1,'METALLIC_MAP':1,'ROUGHNESS_MAP':0}},allowed=9,required=1)
        add('nonzero-whole-combo',{'combos':{'LIGHTING':1,'PBRMASKS':2}})
        add('nonzero-component-combo',{'combos':{'LIGHTING':1,'EMISSIVE_MAP':2}},required=8)
        add('material-provider',{'usertextures':[None,None,'u']},source='unsupported')
        add('empty-instance-retains-provider',{'usertextures':[None,None,'u']},{'usertextures':[]},source='unsupported')
        add('null-instance-retains-provider',{'usertextures':[None,None,'u']},{'usertextures':[None,None,None]},source='unsupported')
        add('instance-provider',instance={'usertextures':[None,None,17]},source='unsupported')
        add('other-slot-provider',{'usertextures':['u',None,None]})
        add('all-components-zero',{'combos':{'LIGHTING':1,'METALLIC_MAP':0,'ROUGHNESS_MAP':0,'EMISSIVE_MAP':0}},source='disabled',allowed=0)
        add('lighting-zero',{'combos':{'LIGHTING':0}},source='disabled',emission=None,allowed=0)
        add('custom',{'shader':'custom'},source='disabled',emission=None,allowed=0)
        add('emission-color',{'constantshadervalues':{'emissivecolor':'0.2 0.4 0.8','emissivebrightness':3}},emission=(.2,.4,.8,3))
        add('instance-zero',{'constantshadervalues':{'emissivebrightness':3}},{'constantshadervalues':{'emissivebrightness':0}},emission=(1,1,1,0))
        add('null-brightness',{'constantshadervalues':{'emissivebrightness':None}},emission=None)
        add('negative',{'constantshadervalues':{'emissivecolor':'1 -1 1'}},emission=None)
        add('overflow-float',{'constantshadervalues':{'emissivebrightness':1e100}},emission=None)
        add('material-unresolved',{'constantshadervalues':{'emissivebrightness':{'user':'brightness','value':3}}},emission=None)
        add('instance-startup',instance={'constantshadervalues':{'emissivebrightness':{'user':'brightness','value':3}}},emission=(1,1,1,2))
        add('instance-fallback',instance={'constantshadervalues':{'emissivebrightness':{'user':'absent','value':3}}},emission=(1,1,1,3))
        add('dynamic',instance={'constantshadervalues':{'emissivebrightness':{'value':3,'script':'export function update(v){return v;}'}}},emission=None)
        # Current numeric parser accepts these spellings; this is typed validation, not a stricter lexer.
        add('parser-word-compaction',{'constantshadervalues':{'emissivecolor':'1 junk 0 1'}},emission=(1,0,1,1))
        add('invalid-emission-only-no-demand',{'combos':{'LIGHTING':1,'METALLIC_MAP':0,'ROUGHNESS_MAP':0,'EMISSIVE_MAP':1},'constantshadervalues':{'emissivebrightness':None}},source='disabled',emission=None,allowed=0,required=8)
        add('parser-bool-is-not-a-number',{'constantshadervalues':{'emissivebrightness':True}},emission=None)
        for value in (1,2,-1):
            combos={'LIGHTING':1,'REFLECTION':1,'PBRMASKS':value,
                    **{key:value for key in ['METALLIC_MAP','ROUGHNESS_MAP','REFLECTION_MAP','EMISSIVE_MAP']}}
            add(f'nonzero-all-{value}',{'combos':combos},allowed=15,required=15)
            add(f'instance-nonzero-all-{value}',{'combos':{'LIGHTING':1,'PBRMASKS':0}},
                instance={'combos':combos},allowed=15,required=15)
        all_on={'LIGHTING':1,'REFLECTION':1,'PBRMASKS':1,
                **{key:1 for key in ['METALLIC_MAP','ROUGHNESS_MAP','REFLECTION_MAP','EMISSIVE_MAP']}}
        add('instance-whole-zero',{'combos':all_on},instance={'combos':{'PBRMASKS':0}},
            source='disabled',allowed=15,required=15)
        add('instance-components-zero',{'combos':all_on},
            instance={'combos':{key:0 for key in ['METALLIC_MAP','ROUGHNESS_MAP','REFLECTION_MAP','EMISSIVE_MAP']}},
            source='disabled',allowed=0)
        add('nonzero-whole-negative',{'combos':{'LIGHTING':1,'PBRMASKS':-1}})
        with tempfile.TemporaryDirectory(prefix='mwx-map-profile-') as temporary:
            work=Path(temporary);objects=[]
            for i,(name,material,instance,_) in enumerate(cases):
                (work/'materials').mkdir(exist_ok=True);(work/'models').mkdir(exist_ok=True)
                (work/f'materials/{i}.json').write_text(json.dumps({'passes':[material]}))
                (work/f'models/{i}.json').write_text(json.dumps({'material':f'materials/{i}.json','width':64,'height':64}))
                obj={'id':i+1,'image':f'models/{i}.json'}
                if instance is not None:obj['instance']=instance
                objects.append(obj)
            (work/'project.json').write_text(json.dumps({'type':'scene','file':'scene.json','general':{'properties':{'brightness':{'type':'slider','value':2}}}}))
            (work/'scene.json').write_text(json.dumps({'objects':objects}))
            source=work/'Harness.swift';source.write_text(support);binary=work/'probe'
            scene=builder.SOURCE_ROOT
            sources=list(dict.fromkeys(builder.SWIFT_SOURCES+[scene/'Compilation/Material/SceneBaseMaterialLightingProfile.swift',scene/'Compilation/ShaderContract/SceneBuiltinShaderIdentity.swift']))
            compiled=subprocess.run(['xcrun','swiftc',*map(str,sources),str(source),'-module-cache-path',str(work/'cache'),'-o',str(binary)],capture_output=True,text=True)
            self.assertEqual(compiled.returncode,0,compiled.stderr)
            run=subprocess.run([str(binary),str(work)],capture_output=True,text=True);self.assertEqual(run.returncode,0,run.stderr)
            result=json.loads(run.stdout);self.assertEqual(len(result),len(cases))
            report=dict(cases=[c[0] for c in cases],actual=result,
                        authored=[dict(name=c[0],material=c[1],instance=c[2],expected=c[3]) for c in cases])
            print(json.dumps(report,sort_keys=True))
            if destination:=os.environ.get('MWX_PBR_MAP_EVIDENCE'):
                Path(destination).mkdir(parents=True,exist_ok=True)
                (Path(destination)/'authored-profile.json').write_text(json.dumps(report,indent=2))
            for actual,(name,_,_,expected) in zip(result,cases):
                with self.subTest(case=name):
                    for key,wanted in expected.items():
                        if isinstance(wanted,list):
                            self.assertIsNotNone(actual[key],(name,actual))
                            for a,e in zip(actual[key],wanted):self.assertAlmostEqual(a,e,places=6,msg=str((name,actual)))
                        else:self.assertEqual(actual[key],wanted,(name,actual))

    def test_loader_map_sampling_and_material_output(self):
        from script.tests.scene import test_scene_texture_candidate as texture
        root=Path(__file__).resolve().parents[3];scene=root/'MyWallpaperX/Core/SteamWorkshopScene'
        with tempfile.TemporaryDirectory(prefix='mwx-pbr-map-') as temporary:
            work=Path(temporary);vectors=map_vectors()
            for v in vectors:v['expected']=map_oracle(v)
            (work/'vectors.json').write_text(json.dumps(vectors,indent=2))
            import zlib
            def chunk(k,v):return struct.pack('>I',len(v))+k+v+struct.pack('>I',zlib.crc32(k+v)&0xffffffff)
            png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',4,4,8,6,0,0,0))+chunk(b'IDAT',zlib.compress((b'\0'+bytes([255,128,0,128])*4)*4))+chunk(b'IEND',b'')
            for relative in sorted({'headerless.png'}|{v['headerlessPath'] for v in vectors if 'headerlessPath' in v}):
                path=work/relative;path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(png)
            if destination:=os.environ.get('MWX_PBR_MAP_EVIDENCE'):
                Path(destination).mkdir(parents=True,exist_ok=True)
                (Path(destination)/'vectors-prerun.json').write_text(json.dumps(vectors,indent=2))
            air=[]
            for name in ['SceneImageLayer','SceneLitImageLayer']:
                output=work/(name+'.air');subprocess.run(['xcrun','-sdk','macosx','metal','-c',str(scene/'Rendering/Composition'/(name+'.metal')),'-o',str(output)],check=True,capture_output=True);air.append(str(output))
            library=work/'test.metallib';subprocess.run(['xcrun','-sdk','macosx','metallib',*air,'-o',str(library)],check=True,capture_output=True)
            sources=list(dict.fromkeys(texture.SWIFT_SOURCES+[scene/p for p in ['Rendering/Metal/SceneLitImageLayerPipeline.swift','Rendering/Composition/SceneOffscreenEffectRenderer+Capture.swift','Diagnostics/SceneGPUCensus.swift','Resources/Assets/SceneResourceIndex.swift','Resources/Assets/SceneResourceView.swift','Resources/Textures/SceneTexturePathResolver.swift','Resources/Textures/SceneMaterialAssetTextureCatalog.swift']]))
            support=texture.HARNESS_SUPPORT_SOURCE
            support=support.replace('struct SceneRenderDescriptor {','struct SceneRenderDescriptor { struct ModelMaterialLink { let modelPath:String; let materialPath:String? }; struct MaterialPass { let materialPath:String; let texturePaths:[String] }; var modelMaterialLinks:[ModelMaterialLink]=[]; var materialPasses:[MaterialPass]=[];')
            support=support.replace('let contentKind: String\n        let brightness:', 'var imagePath:String?=nil\n        var staticBaseTexturePath:String?=nil\n        let contentKind: String\n        let brightness:')
            (work/'Support.swift').write_text(support+'\nimport simd\nenum SceneMatrix { static func scale(_ v: SIMD3<Float>) -> simd_float4x4 { simd_float4x4(diagonal: SIMD4(v,1)) } }')
            binary=work/'probe';compiled=subprocess.run(['xcrun','swiftc','-parse-as-library',*map(str,sources),str(work/'Support.swift'),str(root/'script/tests/fixtures/scene/material/ScenePBRMapHarness.swift'),'-module-cache-path',str(work/'cache'),'-o',str(binary)],capture_output=True,text=True)
            self.assertEqual(compiled.returncode,0,compiled.stderr)
            run=subprocess.run([str(binary),str(library),str(work)],capture_output=True,text=True)
            self.assertEqual(run.returncode,0,run.stderr)
            report=json.loads(run.stdout)
            if 'smallAtlasFrames' in report:
                import hashlib
                report['smallAtlasInputFiles']=[dict(path=relative,bytes=(work/relative).stat().st_size,
                    sha256=hashlib.sha256((work/relative).read_bytes()).hexdigest())
                    for relative in sorted({row['path'] for row in report['smallAtlasFrames']})]
            report['affineInputFiles']=[dict(path=relative,bytes=(work/relative).stat().st_size,
                sha256=hashlib.sha256((work/relative).read_bytes()).hexdigest())
                for relative in sorted({row[key] for row in report['affineFrames'] for key in ('path','referencePath')})]
            print(json.dumps(report,sort_keys=True))
            if destination:(Path(destination)/'gpu-report.json').write_text(json.dumps(report,indent=2))
            self.assertEqual(len(report['vectors']),len(vectors));self.assertTrue(all(report['contracts'].values()),report)
            self.assertEqual(len(report['affineFrames']),8,report)
            for row in report['affineFrames']:
                with self.subTest(kind=row['kind'],name=row['name']):
                    self.assertEqual(row['status'],'ready',row)
                    self.assertEqual(row['pixels'],row['referencePixels'],row)
                    self.assertEqual(len(row['pixels']),16,row)
                    self.assertTrue(all(math.isfinite(value) for value in row['pixels']),row)
                    self.assertGreater(len({tuple(row['referencePixels'][i:i+4]) for i in range(0,16,4)}),1,row)

def fixture_emission_rgb(color, *, brightness=1, map_alpha=255, effect_gain=1):
    # run_normal authors materials/albedo.png as opaque (128,128,128).
    return [base*c*brightness*(map_alpha/255)*effect_gain for base,c in zip((128,128,128),color)]

class SceneAuthoredPBRMapIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        normal.SceneAuthoredNormalIntegrationTests.setUpClass.__func__(cls)
        import hashlib
        cls.execution_test_sha=hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    run_normal=normal.SceneAuthoredNormalIntegrationTests.run_normal

    def check_map(self,expected,**kwargs):
        kwargs.setdefault('no_normal',True);kwargs.setdefault('light_origin','80 48 100');kwargs.setdefault('intensity',.2)
        result=self.run_normal(**kwargs)
        for frame,value in result.items():
            for channel,wanted in enumerate(expected):
                self.assertLessEqual(abs(value['roiMean'][channel]-wanted),2,(frame,value,expected))
        return result

    def test_metal_map_replaces_scalar(self):
        expected=normal.pbr_expected(light=(0,0,100),metallic=1,roughness=.5,intensity=.2)
        self.check_map([expected]*3,scalar_values={'metallic':0,'roughness':.5},
            pbr_map={'rgba':[255,0,255,0],'flags':1<<20})

    def test_rough_map_replaces_scalar(self):
        expected=normal.pbr_expected(light=(0,0,100),metallic=1,roughness=128/255,intensity=.2)
        self.check_map([expected]*3,scalar_values={'metallic':1,'roughness':1},
            pbr_map={'rgba':[0,128,255,0],'flags':1<<21})

    def test_emission_visible_without_lights(self):
        self.check_map(fixture_emission_rgb((.25,.5,.125)),no_lights=True,
            scalar_values={'emissivecolor':'0.25 0.5 0.125','emissivebrightness':1},
            pbr_map={'rgba':[255,255,0,255],'flags':1<<23})

    def test_effect_uses_same_map_and_emission(self):
        self.scenario_id='metal-effect'
        expected=normal.pbr_expected(light=(0,0,100),metallic=1,roughness=.5,intensity=.2)/2
        self.check_map([expected]*3,effect=True,scalar_values={'metallic':0,'roughness':.5},pbr_map={'rgba':[255,0,0,0],'flags':1<<20})
        self.scenario_id='emission-effect'
        self.check_map(fixture_emission_rgb((.25,.5,.125),effect_gain=.5),effect=True,no_lights=True,scalar_values={'emissivecolor':'0.25 0.5 0.125'},pbr_map={'rgba':[0,0,0,255],'flags':1<<23})

    def test_zero_components_do_not_invent_presence(self):
        for name,values,combos,headerless in [
            ('brightness-zero',{'emissivebrightness':0},{},False),
            ('whole-zero',{}, {'PBRMASKS':0},False),
            ('component-zero',{}, {'EMISSIVE_MAP':0},False)]:
            self.scenario_id=name
            self.check_map([0]*3,no_lights=True,scalar_values=values,pbr_map={'rgba':[255]*4,'flags':1<<23,'combos':combos,'headerless':headerless})

    def test_headerless_nonzero_components_match_authored_header(self):
        common=dict(no_normal=True,light_origin='80 48 100',intensity=.2,
                    scalar_values={'metallic':0,'roughness':1,'emissivebrightness':0})
        rgba=[255,128,0,255]
        self.scenario_id='authored-header-control'
        reference=self.run_normal(**common,pbr_map={'rgba':rgba,'flags':3<<20})
        for value in (1,2,-1):
            self.scenario_id=f'headerless-nonzero-{value}'
            combos={'PBRMASKS':value,'METALLIC_MAP':value,'ROUGHNESS_MAP':value,
                    'REFLECTION_MAP':0,'EMISSIVE_MAP':0}
            actual=self.run_normal(**common,pbr_map={'rgba':rgba,'flags':0,'combos':combos,'headerless':True})
            for frame in reference:
                for channel in range(3):
                    self.assertLessEqual(abs(actual[frame]['roiMean'][channel]-reference[frame]['roiMean'][channel]),2,
                                         (value,frame,actual,reference))
        expected=normal.pbr_expected(light=(0,0,100),metallic=0,roughness=1,intensity=.2)
        for name,combos in [('omitted',{}),('explicit-zero',{'PBRMASKS':0,'METALLIC_MAP':0,'ROUGHNESS_MAP':0})]:
            self.scenario_id=f'headerless-{name}'
            actual=self.check_map([expected]*3,**common,
                pbr_map={'rgba':rgba,'flags':0,'combos':combos,'headerless':True})
            for frame in reference:
                self.assertGreater(abs(reference[frame]['roiMean'][0]-actual[frame]['roiMean'][0]),10,
                                   (frame,actual,reference))

    def test_headerless_explicit_emission_reaches_effect_and_main(self):
        self.scenario_id='headerless-emission-effect'
        self.check_map(fixture_emission_rgb((.25,.5,.125),effect_gain=.5),effect=True,no_lights=True,
            scalar_values={'emissivecolor':'0.25 0.5 0.125'},
            pbr_map={'rgba':[0,0,0,255],'flags':0,'headerless':True,
                     'combos':{'PBRMASKS':-1,'EMISSIVE_MAP':2,'METALLIC_MAP':0,'ROUGHNESS_MAP':0}})

    def test_missing_corrupt_map_preserves_actual_normal_and_scalar(self):
        expected=normal.pbr_expected((1,0,0),light=(100,0,100),metallic=.2,roughness=.8,intensity=1.5)
        for failure in ['missing','corrupt']:
            self.scenario_id=failure
            self.check_map([expected]*3,no_normal=False,encoding='bc5',light_origin='180 48 100',intensity=1.5,
                scalar_values={'metallic':.2,'roughness':.8},pbr_map={'rgba':[255]*4,'flags':11<<20,failure:True})

    def test_map_mr_preserves_normal_and_invalid_emission(self):
        expected=normal.pbr_expected((1,0,0),light=(100,0,100),metallic=0,roughness=128/255,intensity=1.5)
        self.check_map([expected]*3,no_normal=False,encoding='bc5',light_origin='180 48 100',intensity=1.5,
            scalar_values={'metallic':1,'roughness':1,'emissivebrightness':None},pbr_map={'rgba':[0,128,0,255],'flags':11<<20})

    def test_instance_map_and_emission_constants_override(self):
        self.check_map(fixture_emission_rgb((.125,.25,.5)),no_lights=True,scalar_values={'emissivecolor':'1 0 0','emissivebrightness':3},
            instance_scalar={'emissivecolor':'0.125 0.25 0.5','emissivebrightness':1},
            pbr_map={'rgba':[0,0,0,0],'instance_rgba':[0,0,0,255],'flags':1<<23})

    def test_emission_animation_uses_current_map_frame(self):
        result=self.run_normal(no_normal=True,no_lights=True,scalar_values={'emissivecolor':'0.25 0.5 0.125'},
            pbr_map={'rgba':[0,0,0,0],'next_rgba':[0,0,0,255],'flags':1<<23,'animated':True})
        for key,wanted in [('scene-ready-window.png',[0,0,0]),('scene-after-window.png',fixture_emission_rgb((.25,.5,.125)))]:
            for actual,expected in zip(result[key]['roiMean'],wanted):self.assertLessEqual(abs(actual-expected),2,result)

    def test_tiny_atlas_frame_matches_independent_small_texture(self):
        color=(.25,.5,.125)
        expected=fixture_emission_rgb(color,map_alpha=128)
        common=dict(no_lights=True,scalar_values={'emissivecolor':'0.25 0.5 0.125'})
        self.scenario_id='independent-small-bc3'
        reference=self.check_map(expected,**common,
            pbr_map={'rgba':[255,0,0,128],'flags':8<<20,'format':4})
        self.scenario_id='4096-atlas-one-pixel-frame'
        actual=self.check_map(expected,**common,
            pbr_map={'rgba':[255,0,0,128],'flags':8<<20,'format':4,'atlasSize':[4096,4096],
                     'spriteFrames':[[2048,2048,1,0,0,1]]})
        for frame in reference:
            self.assertEqual(actual[frame]['center'],reference[frame]['center'])
            self.assertEqual(actual[frame]['roiMean'],reference[frame]['roiMean'])

    def test_lighting_zero_does_not_admit_emission(self):
        self.check_map([128]*3,no_lights=True,lighting=0,pbr_map={'rgba':[255]*4,'flags':11<<20})

if __name__=='__main__':unittest.main()

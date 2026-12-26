"""Exercise the production attachShadow hook and deferred observer bootstrap in Node.

Controlled DOM nodes expose attachment points and native volume/rate writes; the
real WKWebView companion fixture covers Apple media/observer integration.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"


def source(load):
    def script(name, assignment):
        return load(name).split(assignment + ' = #"""', 1)[1].rsplit('"""#', 1)[0]

    foundation = script("BootstrapFoundation", "let webCompatibilityScriptBootstrapFoundation")
    rates = foundation[foundation.index("  const applyWallpaperMediaRate =") :
                       foundation.index("  const wallpaperMediaVolumeRecord =")]
    observers = script("MediaObservers", "let webCompatibilityScriptMediaObservers")
    observers = observers.replace(r"\#(webCompatibilityScriptMediaDiagnosticState)", "")
    observers = observers.replace(r"\#(webCompatibilityScriptMediaDiagnosticListeners)", "attached.push(node.name);")
    scaffold = script("DOMLifecycleScaffold", "let webCompatibilityScriptDOMLifecycleScaffold")
    deferred = "    const wallpaperScheduleDeferredDOMBootstrap ="
    scaffold = scaffold[scaffold.index(deferred):]
    mutation = script("DOMLifecycleMutation", "let webCompatibilityScriptDOMLifecycleMutation")
    return "\n".join((rates, observers, scaffold, mutation, "});"))


DOM_CHECK = r'''
const vm=require('node:vm'), assert=require('node:assert/strict');
const attached=[], lifecycle=new Map(), work=[];
class EventTarget {}
class Element {
  constructor(tag='DIV') { this.nodeType=1; this.tagName=tag; this.shadowRoot=null; this.children=[]; }
  attachShadow(init) {
    const node=this;const root={nodeType:11, host:node, children:[], querySelectorAll(selector){return query(this,selector);}};
    if(init.mode==='open') node.shadowRoot=root;
    return root;
  }
  matches(selector){return selector==='audio,video' && ['AUDIO','VIDEO'].includes(this.tagName);}
  querySelectorAll(selector){ return query(this,selector); }
  addEventListener(){}
}
function query(root, selector) {
  const nodes=[];
  function walk(container){for(const node of container.children) {nodes.push(node);walk(node);}}
  walk(root);
  if(selector==='*') return nodes;
  if(selector==='audio,video') return nodes.filter(x=>x.matches(selector));
  if(selector==='iframe') return nodes.filter(x=>x.tagName==='IFRAME');
  return [];
}
class Observer { constructor(callback){this.callback=callback;} observe(root,opts){observed.set(root,this);} }
const observed=new Map();
const body=new Element('BODY');const document={nodeType:9,children:[body],documentElement:body,body,defaultView:null,
  addEventListener(type,callback){lifecycle.set(type,callback);},querySelectorAll(selector){return query(this,selector);}
};
const context={Element, EventTarget, wallpaperImmediateMediaNodes:()=>document.querySelectorAll('audio,video'), MutationObserver:Observer,document,attached,Node:{ELEMENT_NODE:1,DOCUMENT_NODE:9,DOCUMENT_FRAGMENT_NODE:11},
  wallpaperIsTopFrame:false,wallpaperHostVolume:()=>0.25,hostLogger:null,
  applyWallpaperMediaVolume:(node,value)=>{node.volume=value;node.__mwxMediaVolume ??= {};},
  wallpaperRefreshMediaDemand(){},
  wallpaperEnsureHostScaffold:{install(){}}, wallpaperEnsureOptionalSliderControls:{install(){}},
  requestIdleCallback(callback, options) { assert.equal(options.timeout, 1500); work.push(callback); }

};
context.setInterval=()=>{};context.setTimeout=()=>{};context.addEventListener=()=>{};context.__myWallpaperLastHostPlaybackRate=1.3;
let allocations = 0;
class ControlledWeakReference {
  constructor(root) { this.root = root; allocations++; }
  deref() { return this.root.host.abandoned ? undefined : this.root; }
}
context.WeakRef = ControlledWeakReference;
context.window=context;
document.defaultView=context;
context.makeMedia=(name)=>{
  const node=new Element('AUDIO');node.name=name;node.paused=true;
  node.ownerDocument=document;node.playbackRate=node.defaultPlaybackRate=1;
  return node;
};
vm.createContext(context);
vm.runInContext(PRODUCTION,context);
function host(mode,name){
  const h=new Element('CUSTOM-MEDIA'); h.ownerDocument=document; const root=h.attachShadow({mode});const node=context.makeMedia(name);
  root.children.push(node);return {h,root,node};
}
const plain=context.makeMedia('main');body.children.push(plain);
const malformed=host('closed','broken-query-selector');
malformed.root.querySelectorAll=()=>{throw new Error('author media query failed');};
const connected=host('open','early-connected'), detached=host('open','early-appended'), closed=host('closed','early-closed');
const nested=host('closed','early-nested-closed');
connected.root.children.push(nested.h);
const adopted=host('closed','adopted-away'), abandoned=host('closed','released-before-idle');
adopted.h.ownerDocument={};
abandoned.h.abandoned=true;
const declarative=new Element('DECLARATIVE'); declarative.ownerDocument=document;
declarative.shadowRoot={nodeType:11,host:declarative,children:[context.makeMedia('declarative')],
  querySelectorAll(selector) { return query(this,selector); }};

body.children.push(connected.h,closed.h,declarative);
assert.equal(connected.node.volume,undefined);
assert.equal(detached.node.volume,undefined);
lifecycle.get('DOMContentLoaded')();
assert.equal(plain.volume,0.25);
// Do not add synchronous observer work while the first document renders.
assert.deepEqual(attached,['main']);
assert.equal(work.length,1);
work.shift()();
assert.equal(adopted.node.volume,undefined,'a different document owns an adopted host');
assert.equal(abandoned.node.volume,undefined,'a collected root needs no replacement or observer');
assert.equal(declarative.shadowRoot.children[0].volume,0.25,'declarative open roots still use the fallback');

const container=new Element('DIV');container.children.push(detached.h);
body.children.push(container);
observed.get(body).callback([{type:'childList',addedNodes:[container],removedNodes:[]}]);
const after=host('closed','later-closed');
const late=context.makeMedia('later-closed-event')
after.root.children.push(late);
observed.get(after.root).callback([{type:'childList',addedNodes:[after.node,late],removedNodes:[]}]);
const holder=context.__mwxInstallWallpaperShadowObserver, before=allocations;
context.__mwxInstallWallpaperShadowObserver=null;
host('closed','cleared-holder');
assert.equal(allocations,before,'an overwritten holder cannot re-open the consumed parse cohort');
context.__mwxInstallWallpaperShadowObserver=holder;
assert.equal(malformed.node.volume,undefined,'a broken root does not block later roots');
const results={
  attachment: attached,
  connected: connected.node.volume===0.25 && connected.node.playbackRate===1.3,
  detached: detached.node.volume===0.25 && detached.node.playbackRate===1.3,
  closed: closed.node.volume===0.25 && closed.node.playbackRate===1.3,
  nested: nested.node.volume===0.25 && nested.node.playbackRate===1.3,
  late: after.node.volume===0.25 && late.volume===0.25
};
assert.ok(results.connected && results.late);
assert.equal(results.detached, EXPECTED);
assert.equal(results.closed, EXPECTED);
assert.equal(results.nested, EXPECTED);
assert.equal(new Set(attached).size,attached.length);
console.log(JSON.stringify(results));
'''


class WebEarlyShadowMediaTests(unittest.TestCase):
    def test_deferred_takeover_keeps_live_parser_roots_without_foreign_or_collected_roots(self):
        node = shutil.which("node")
        if not node:
            self.skipTest("Node is unavailable")
        prefix = "DedicatedWebWallpaperHostCompatibilityScript+"

        def run(load, expected):
            code = DOM_CHECK.replace("PRODUCTION", json.dumps(source(load))).replace("EXPECTED", "true" if expected else "false")
            result = subprocess.run([node, "-e", code], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stderr)
            print(result.stdout.strip())

        run(lambda name: (HOST / (prefix + name + ".swift")).read_text(), True)
        if parent := os.getenv("MWX_WEB_SHADOW_COMPARE_WITH"):
            def historical(name):
                path = HOST.relative_to(ROOT) / (prefix + name + ".swift")
                return subprocess.check_output(["git", "show", f"{parent}:{path.as_posix()}"], cwd=ROOT, text=True)
            run(historical, False)

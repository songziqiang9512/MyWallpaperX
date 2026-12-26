from __future__ import annotations

import shutil
import json
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

from script.tests.web.test_web_compat_parity import source_block


ROOT = Path(__file__).resolve().parents[3]
# 转换器 + mwx-local resolve：两类断言共用一次 swiftc 编译，覆盖 Support 层
# 的响应改写与受控读取解析（resolve 百分号合同见 harness 末段）。
TRANSFORMER_SOURCES = [
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Diagnostics/WebRuntimeDiagnosticsStore.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperLocalSchemeHandler.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperLocalSchemeHandler+Resolve.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperLocalSchemeHandler+IO.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperResponseTransformer.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperHTMLTransformer.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperCSSImportTransformer.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperTextMatching.swift",
]


def remote_stylesheet_behavior_script(production: str, debug: bool) -> str:
    """Execute the Swift-composed recovery script against controlled DOM/events."""
    return r'''
const vm = require('node:vm'), assert = require('node:assert/strict');
function page(layer = null, authoredRel = 'stylesheet') {
  let clock = 0, clockCalls = 0, nextTimer = 0, mutation;
  const timers = new Map(), scheduled = [], logs = [], capturedStates = [];
  const links = [], styles = [], documentEvents = new Map();
  const location = {href: 'mwx-local://wallpaper/index.html'};
  class Element {
    constructor(name) { this.nodeName = name.toUpperCase(); this.attributes = new Map(); this.events = new Map(); this.isConnected = false; this.sheet = null; }
    setAttribute(name, value) { this.attributes.set(name, String(value)); }
    getAttribute(name) { return this.attributes.get(name) ?? null; }
    hasAttribute(name) { return this.attributes.has(name); }
    removeAttribute(name) { this.attributes.delete(name); }
    addEventListener(type, callback) { const set = this.events.get(type) ?? new Set(); set.add(callback); this.events.set(type, set); }
    removeEventListener(type, callback) { this.events.get(type)?.delete(callback); }
    fire(type) { for (const callback of [...(this.events.get(type) ?? [])]) callback({target: this}); }
    remove() { this.isConnected = false; }
    querySelectorAll() { return []; }
    querySelector() { return null; }
  }
  class Link extends Element {
    constructor() { super('link'); this.relList = {contains: name => this.rel.split(/[\t\n\f\r ]+/).includes(name)}; }
    get rel() { return this.getAttribute('rel') ?? ''; }
    set rel(value) { this.setAttribute('rel', value); }
    get as() { return this.getAttribute('as') ?? ''; }
    set as(value) { this.setAttribute('as', value); }
    get href() { return new URL(this.getAttribute('href') ?? '', location.href).href; }
    set href(value) { this.setAttribute('href', value); }
  }
  const link = new Link();
  link.rel = 'preload'; link.as = 'style'; link.href = 'https://fonts.googleapis.com/original.css';
  link.setAttribute('data-mwx-deferred-stylesheet', authoredRel);
  link.setAttribute('crossorigin', 'anonymous'); link.setAttribute('integrity', 'sha256-authored');
  if (layer !== null) link.setAttribute('data-mwx-import-layer', layer);
  link.isConnected = true; links.push(link);
  const head = {appendChild(node) { node.isConnected = true; return node; }};
  const document = {nodeName: '#document', location, head, documentElement: head, styleSheets: [], adoptedStyleSheets: [],
    createElement(name) {
      if (name === 'link') { const node = new Link(); links.push(node); return node; }
      assert.equal(name, 'style'); const node = new Element('style'); styles.push(node); return node;
    },
    addEventListener(type, callback) { const list = documentEvents.get(type) ?? []; list.push(callback); documentEvents.set(type, list); },
    querySelectorAll(selector) { assert.equal(selector, 'link[data-mwx-deferred-stylesheet]'); return links.filter(node => node.isConnected && node.hasAttribute('data-mwx-deferred-stylesheet')); },
    querySelector() { return null; }
  };
  class ObservedWeakMap extends WeakMap { set(key, value) { capturedStates.push(value); return super.set(key, value); } }
  const context = {document, URL, HTMLLinkElement: Link, WeakMap: ObservedWeakMap,
    MutationObserver: class { constructor(callback) { mutation = callback; } observe() {} },
    performance: {now() { clockCalls++; return clock; }}, Date: {now: () => clock},
    webkit: {messageHandlers: {wallpaperHostLog: {postMessage(value) { logs.push(value); }}}},
    setTimeout(callback, delay) { const id = ++nextTimer; timers.set(id, {callback, deadline: clock + delay}); scheduled.push(delay); return id; },
    clearTimeout(id) { timers.delete(id); }
  };
  context.window = context;
  vm.createContext(context); vm.runInContext(PRODUCTION, context);
  const advance = milliseconds => {
    const target = clock + milliseconds;
    let deliveries = 0;
    while (true) {
      const next = [...timers].filter(([, timer]) => timer.deadline <= target)
        .sort((a, b) => a[1].deadline - b[1].deadline)[0];
      if (!next) break;
      assert.ok(++deliveries < 10000, 'controlled timer queue did not settle');
      timers.delete(next[0]); clock = next[1].deadline; next[1].callback();
    }
    clock = target;
  };
  return {link, links, styles, timers, scheduled, logs, capturedStates, advance,
    scanImports(rules) {
      document.styleSheets = [{cssRules: rules.map(([href, mediaText, layerName]) =>
        ({type: 3, href, media: {mediaText}, layerName}))}];
      for (const callback of documentEvents.get('DOMContentLoaded') ?? []) callback();
      advance(0);
    },
    state: () => capturedStates.at(-1), clockCalls: () => clockCalls,
    fire(type) { for (const callback of documentEvents.get(type) ?? []) callback({target: link}); },
    attribute() { mutation([{type: 'attributes', target: link}]); },
    remove() { link.remove(); mutation([{type: 'childList', removedNodes: [link], addedNodes: []}]); },
    probes: () => links.filter(node => node.hasAttribute('data-mwx-remote-stylesheet-probe')),
    activeProbes: () => links.filter(node => node.isConnected && node.hasAttribute('data-mwx-remote-stylesheet-probe'))
  };
}

const waiting = page();
assert.equal(waiting.state().phase, 'initial');
for (const field of ['startedAt', 'degraded', 'degradedTimer']) assert.equal(Object.hasOwn(waiting.state(), field), DEBUG);
assert.deepEqual(waiting.scheduled, DEBUG ? [3000] : []);
assert.equal(waiting.clockCalls(), DEBUG ? 1 : 0, 'Release must not sample an unused diagnostic start time');
waiting.advance(4000);
assert.equal(waiting.state().phase, 'initial', 'degraded logging never drives recovery');
assert.equal(waiting.logs.some(log => log.type === 'resource.remote-stylesheet.degraded'), DEBUG);
waiting.link.sheet = {}; waiting.fire('load');
assert.equal(waiting.state().phase, 'applied');
assert.equal(waiting.link.rel, 'stylesheet'); assert.equal(waiting.timers.size, 0);
assert.equal(waiting.logs.some(log => log.type === 'resource.remote-stylesheet.recovered'), DEBUG);
assert.equal(waiting.logs.length > 0, DEBUG, 'Release has no logger even when a native log handler exists');

const compoundRel = page(null, 'one\u00a0two \u0301other stylesheet');
compoundRel.link.rel = 'one\u00a0two \u0301other preload';
compoundRel.link.sheet = {}; compoundRel.fire('load');
assert.equal(compoundRel.state().phase, 'applied');
assert.equal(compoundRel.link.rel, 'one\u00a0two \u0301other stylesheet');
assert.equal(compoundRel.link.relList.contains('one\u00a0two'), true);
assert.equal(compoundRel.link.relList.contains('two'), false);

const retry = page(); retry.fire('error');
assert.equal(retry.state().phase, 'waiting-retry');
retry.advance(1999); assert.equal(retry.probes().length, 0);
retry.advance(1); assert.equal(retry.activeProbes().length, 1);
const firstProbe = retry.probes()[0];
assert.equal(firstProbe.getAttribute('crossorigin'), 'anonymous');
assert.equal(firstProbe.getAttribute('integrity'), 'sha256-authored');
retry.advance(14999); assert.equal(firstProbe.isConnected, true);
retry.advance(1); assert.equal(firstProbe.isConnected, false, 'real request deadline remains 15 seconds');
assert.equal(firstProbe.events.get('load').size, 0); assert.equal(firstProbe.events.get('error').size, 0);
retry.advance(3999); assert.equal(retry.probes().length, 1);
retry.advance(1); const secondProbe = retry.probes()[1];
assert.equal(secondProbe.isConnected, true); retry.link.sheet = {}; secondProbe.fire('load');
assert.equal(retry.state().phase, 'applied'); assert.equal(retry.link.rel, 'stylesheet');
assert.ok(new URL(retry.link.href).searchParams.get('__mwx_retry').startsWith('2_'));
assert.equal(retry.activeProbes().length, 0); assert.equal(retry.timers.size, 0);

const exhausted = page(); exhausted.fire('error');
for (const [index, delay] of [2000, 4000, 8000, 16000, 30000].entries()) {
  exhausted.advance(delay); assert.equal(exhausted.probes().length, index + 1);
  exhausted.probes()[index].fire('error');
}
assert.equal(exhausted.state().phase, 'failed'); assert.equal(exhausted.link.rel, 'stylesheet');
assert.equal(exhausted.link.hasAttribute('data-mwx-deferred-stylesheet'), false);
assert.equal(exhausted.activeProbes().length, 0); assert.equal(exhausted.timers.size, 0);

for (const layer of ['theme', '']) {
  const applied = page(layer); applied.fire('load');
  assert.equal(applied.styles.length, 1);
  const style = applied.styles[0];
  assert.equal(style.textContent, `@import url("https://fonts.googleapis.com/original.css") ${layer ? 'layer(theme)' : 'layer'};`);
  assert.equal(applied.link.rel, 'preload', 'layer recovery never applies an unlayered stylesheet');
  style.sheet = {cssRules: [{styleSheet: {cssRules: [{}]}}]}; applied.advance(50);
  assert.equal(applied.state().phase, 'applied'); assert.equal(applied.timers.size, 0);
  assert.equal(applied.link.hasAttribute('data-mwx-deferred-stylesheet'), true);
  const timedOut = page(layer); timedOut.fire('load'); timedOut.advance(4999);
  assert.equal(timedOut.state().phase, 'activating'); timedOut.advance(1);
  assert.equal(timedOut.state().phase, 'failed'); assert.equal(timedOut.link.rel, 'preload');
  assert.equal(timedOut.styles[0].isConnected, true, 'late CSS can still apply within its original layer');
  assert.equal(timedOut.timers.size, 0);
}
const activation = page(); activation.fire('load'); activation.advance(4999);
assert.equal(activation.state().phase, 'activating'); activation.advance(1);
assert.equal(activation.state().phase, 'failed'); assert.equal(activation.timers.size, 0);

const switched = page(); switched.fire('error'); switched.advance(2000);
const oldProbe = switched.probes()[0], oldLoaded = [...oldProbe.events.get('load')][0];
const oldState = switched.state(); switched.link.href = 'https://fonts.googleapis.com/replaced.css'; switched.attribute();
assert.equal(oldState.phase, 'cancelled'); assert.equal(oldProbe.isConnected, false);
oldLoaded(); assert.equal(switched.state().phase, 'initial');
switched.link.sheet = {}; switched.fire('load');
assert.equal(switched.state().phase, 'applied'); assert.equal(switched.timers.size, 0);
assert.equal(switched.link.href, 'https://fonts.googleapis.com/replaced.css');

const removed = page(); removed.fire('error'); removed.advance(2000);
const pending = removed.probes()[0], lateFailure = [...pending.events.get('error')][0];
removed.remove(); lateFailure(); removed.advance(60000);
assert.equal(removed.state().phase, 'cancelled'); assert.equal(removed.activeProbes().length, 0);
assert.equal(removed.timers.size, 0); assert.equal(removed.probes().length, 1);
const waitingRemoved = page(); waitingRemoved.fire('error'); waitingRemoved.remove(); waitingRemoved.advance(60000);
assert.equal(waitingRemoved.state().phase, 'cancelled'); assert.equal(waitingRemoved.probes().length, 0);
assert.equal(waitingRemoved.timers.size, 0, 'removal also cancels an unstarted retry');
const layerRemoved = page('theme'); layerRemoved.fire('load'); layerRemoved.styles[0].remove(); layerRemoved.advance(50);
assert.equal(layerRemoved.state().phase, 'cancelled'); assert.equal(layerRemoved.timers.size, 0);
const imports = page();
const marker = 'mwx-deferred-google-font-import';
const font = name => 'https://fonts.googleapis.com/' + name + '.css';
imports.scanImports([
  [font('disabled'), 'not all'], [font('mixed'), 'not all, print'],
  [font('combined-marker'), 'not all, ' + marker],
  [font('selected'), marker], [font('named'), marker, 'theme'], [font('anonymous'), marker, ''],
  ['https://other.invalid/outside.css', marker]
]);
assert.deepEqual(imports.links.slice(1).map(l => [l.href, l.getAttribute('data-mwx-import-layer')]),
  [[font('selected'), null], [font('named'), 'theme'], [font('anonymous'), '']]);
console.log('remote-stylesheet-state-machine-pass');
'''.replace("PRODUCTION", json.dumps(production)).replace("DEBUG", json.dumps(debug))


class WebResponseTransformerTests(unittest.TestCase):
    def test_stylesheet_rewrites_preserve_byte_and_attribute_boundaries(self) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            self.skipTest("swiftc is unavailable")
        harness = r'''
            import Foundation
            func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
                if !condition() { FileHandle.standardError.write(Data(message.utf8)); exit(1) }
            }
            let fixtureLocal = #"<link rel='stylesheet' href='images/本地.css'>"#
            let fixtureFont = #"<link rel='stylesheet' href='http://fonts.googleapis.com/css2?family=One'/>"#
            let fixtureResult = #"<link rel='preload' href='https://fonts.googleapis.com/css2?family=One' as="style" data-mwx-deferred-stylesheet="stylesheet"/>"#
            let signature = Data([0xef, 0xbb, 0xbf])
            let authoredText = "<meta charset='windows-1252'><p>星际 • 雪 🦋 é</p>"
            let htmlUTF8 = Data((fixtureFont + authoredText).utf8)
            let htmlRewritten = Data((fixtureResult + authoredText).utf8)
            let cssUTF8 = Data(#"@charset "windows-1252"; @import "http://fonts.googleapis.com/css2?family=Inter"; .x::after{content:"星际 🦋"}"#.utf8)
            let cssRewritten = Data(#"@charset "windows-1252"; @import url("https://fonts.googleapis.com/css2?family=Inter") mwx-deferred-google-font-import; .x::after{content:"星际 🦋"}"#.utf8)
            for (kind, original, expected) in [
                (WebWallpaperResponseTransformer.Kind.html, htmlUTF8, htmlRewritten),
                (.css, cssUTF8, cssRewritten)
            ] {
                expect(WebWallpaperResponseTransformer.transform(signature + original, kind: kind) == signature + expected,
                       "an actual stylesheet rewrite preserves the author's UTF-8 signature and text bytes")
                expect(WebWallpaperResponseTransformer.transform(original, kind: kind) == expected,
                       "ordinary transformed responses do not gain a signature")
                let malformed = signature + original + Data([0xff])
                expect(WebWallpaperResponseTransformer.transform(malformed, kind: kind) == malformed,
                       "a UTF-8 signature does not permit rewrites of ill-formed input")
            }
            expect(WebWallpaperResponseTransformer.transform(signature + signature + htmlUTF8, kind: .html)
                   == signature + signature + htmlRewritten, "the authored second U+FEFF is retained")
            // Keep any CSS string syntax owned by WebKit, not URLComponents.
            let fontAuthority = "https://fonts.googleapis.com/"
            for literal in ["\n", "\r", "\u{000C}", "\\\n", "\\\r\n", "\t", "\u{0000}", "\\66 "] {
                let href = fontAuthority + "a" + literal + "b.css"
                for target in ["\"\(href)\"", "url('\(href)')"] {
                    let statement = "@import \(target);"
                    expect(WebWallpaperCSSImportTransformer.transform(statement).utf8.elementsEqual(statement.utf8),
                           "CSS escape or input preprocessing must not become percent-encoded URL text")
                }
            }
            for space in ["\u{00A0}", "\u{000B}", "\u{2003}"] {
                for statement in ["@import \(space)\"\(fontAuthority)a.css\";",
                                  "@import \"\(fontAuthority)a.css\"\(space);",
                                  "@import url(\"\(fontAuthority)a.css\") \(space);",
                                  "@import url(\(fontAuthority)a\(space)b.css);"] {
                    expect(WebWallpaperCSSImportTransformer.transform(statement).utf8.elementsEqual(statement.utf8),
                           "non-CSS space must not make an invalid or conditional import unconditional")
                }
            }
            let cssSpaces = " \t\n\r\u{000C}"
            let validSpaced = "@ImPoRt\(cssSpaces)url(\(cssSpaces)\"\(fontAuthority)a%0Ab.css\"\(cssSpaces))\(cssSpaces)SCREEN\(cssSpaces);"
            expect(WebWallpaperCSSImportTransformer.transform(validSpaced)
                   == #"@import url("https://fonts.googleapis.com/a%0Ab.css") mwx-deferred-google-font-import;"#,
                   "valid CSS separators and a literal percent escape retain normal deferral")
            let mixedUnsupported = "@import \"\(fontAuthority)wrong\nline.css\";"
            let earlier = #"@import url(https://fonts.googleapis.com/earlier.css) layer(theme);"#
            let separator = "\n/* retain: 星河 e\u{0301} */\n"
            let adjacent = earlier + separator + mixedUnsupported + separator + validSpaced
            let expected = WebWallpaperCSSImportTransformer.transform(earlier) + separator + mixedUnsupported
                + separator + WebWallpaperCSSImportTransformer.transform(validSpaced)
            expect(WebWallpaperCSSImportTransformer.transform(adjacent).utf8.elementsEqual(expected.utf8),
                   "leaving one unsupported import untouched preserves bytes and the order of both eligible neighbors")

            let untouchedBOM = signature + Data((fixtureLocal + authoredText).utf8)
            expect(WebWallpaperResponseTransformer.transform(untouchedBOM, kind: .html) == untouchedBOM,
                   "a non-rewriting response retains its original signature and bytes")

            // The browser has already left comment state at either abrupt empty closer.
            let stopComment = #"<!-- literal <link rel='stylesheet' href='https://fonts.googleapis.com/hidden'> -->"#
            for closer in ["<!-->", "<!--->"] {
                for prefix in [Data(), signature] {
                    let before = prefix + Data((authoredText + closer + fixtureFont + stopComment).utf8)
                    let expected = prefix + Data((authoredText + closer + fixtureResult + stopComment).utf8)
                    expect(WebWallpaperResponseTransformer.transform(before, kind: .html) == expected,
                           "an abrupt empty comment exposes a real following link, not any later commented link")
                }
                let hiddenInRaw = #"<script type="application/json">{ "source": ""# + closer
                    + #"<link rel='stylesheet' href='https://fonts.googleapis.com/not-an-element'>" }</script>"#
                let before = Data((hiddenInRaw + fixtureFont).utf8)
                expect(WebWallpaperResponseTransformer.transform(before, kind: .html) == Data((hiddenInRaw + fixtureResult).utf8),
                       "an apparent comment opener inside raw script data is not a comment")
                // With a real comment started normally, a bare '>' at any later
                // position is not a closer. EOF still never exposes its contents.
                let stillComment = Data(("<!--x" + "> " + fixtureFont).utf8)
                expect(WebWallpaperResponseTransformer.transform(stillComment, kind: .html) == stillComment,
                       "a nonempty open comment remains opaque through EOF")
            }

            let embedded = #"<script type="application/json">{"separator":"-->", "copy":""#
                + fixtureFont + #""}</script>"#
            for prefix in [Data(), signature] {
                for ending in ["--!>", "----!>", "--->"] {
                    let before = "<!-- notice 雪 " + fixtureFont + ending + embedded
                    expect(WebWallpaperResponseTransformer.transform(prefix + Data((before + fixtureFont).utf8), kind: .html)
                           == prefix + Data((before + fixtureResult).utf8),
                           "a real comment end protects embedded payloads and still exposes the actual next link")
                }
                for retained in [
                    "<!-- note --! " + fixtureFont,
                    "<!-- note --!＞ " + fixtureFont,
                    "<!-- note --！> " + fixtureFont,
                    "<!---!>" + fixtureFont,
                    "<!-- late false " + fixtureFont + "--!>"
                ] {
                    let bytes = prefix + Data(retained.utf8)
                    expect(WebWallpaperResponseTransformer.transform(bytes, kind: .html) == bytes,
                           "a false or later comment end cannot expose a tag")
                }
                let mixedEndings = stopComment + fixtureFont + "<!-- later --!>" + fixtureFont
                expect(WebWallpaperResponseTransformer.transform(prefix + Data(mixedEndings.utf8), kind: .html)
                       == prefix + Data((stopComment + fixtureResult + "<!-- later --!>" + fixtureResult).utf8),
                       "both spellings end at the first valid terminator, not a later comment")
                let immediatelyBefore = "<!--🦋--!>"
                expect(WebWallpaperResponseTransformer.transform(prefix + Data((immediatelyBefore + fixtureFont).utf8), kind: .html)
                       == prefix + Data((immediatelyBefore + fixtureResult).utf8),
                       "the close immediately before the final link stays in bounds")
            }

            let marker = #" as="style" data-mwx-deferred-stylesheet="stylesheet""#
            let unquotedEnds = [
                (#"<link rel='stylesheet' href=http://fonts.googleapis.com/font/>"#,
                 #"<link rel='preload' href=https://fonts.googleapis.com/font/"# + marker + ">"),
                (#"<LINK REL=stylesheet HREF=//fonts.googleapis.com/font/>"#,
                 #"<LINK REL=preload HREF=https://fonts.googleapis.com/font/"# + marker + ">"),
                (#"<link rel='stylesheet' href='//fonts.googleapis.com/a' data-probe=雪🦋/>"#,
                 #"<link rel='preload' href='https://fonts.googleapis.com/a' data-probe=雪🦋/"# + marker + ">"),
                (#"<link data-mwx-defer-stylesheet rel=stylesheet href=http://127.0.0.1:6789/css/>"#,
                 #"<link data-mwx-defer-stylesheet rel=preload href=http://127.0.0.1:6789/css/"# + marker + ">"),
                (#"<link rel=stylesheet href=https://fonts.googleapis.com/a/ />"#,
                 #"<link rel=preload href=https://fonts.googleapis.com/a/ "# + marker + "/>"),
                (#"<link rel=stylesheet href='https://fonts.googleapis.com/a/'/>"#,
                 #"<link rel=preload href='https://fonts.googleapis.com/a/'"# + marker + "/>"),
                (#"<link rel=stylesheet href=https://fonts.googleapis.com/a>"#,
                 #"<link rel=preload href=https://fonts.googleapis.com/a"# + marker + ">"),
                (#"<link rel=stylesheet href=https://fonts.googleapis.com/a/ disabled>"#,
                 #"<link rel=stylesheet href=https://fonts.googleapis.com/a/ disabled>"#)
            ]
            for (input, output) in unquotedEnds {
                for prefix in [Data(), signature] {
                    let before = prefix + Data(input.utf8)
                    let expected = prefix + Data(output.utf8)
                    let transformed = WebWallpaperResponseTransformer.transform(before, kind: .html)
                    expect(transformed == expected, "slash in a final unquoted attribute must stay in the value: \(input)")
                    expect(WebWallpaperResponseTransformer.transform(transformed, kind: .html) == transformed,
                           "stylesheet boundary repair must not rewrite a transformed tag twice")
                }
            }

            let doubleQuotedFont = #"<link rel="stylesheet" href="//fonts.googleapis.com/fixtures.css">"#
            let doubleQuotedResult = #"<link rel="preload" href="https://fonts.googleapis.com/fixtures.css""# + marker + ">"
            let authorPunctuation = [
                #"<div id=apos data-author=alice's>雪🦋</div>"#,
                #"<div id=double data-author=quote"raw>作者值</div>"#,
                #"<div data-safe="a literal > with ' and &quot; stays quoted">文字</div>"#
            ]
            for prefix in [Data(), signature] {
                expect(WebWallpaperResponseTransformer.transform(
                           prefix + Data(authorPunctuation.joined(separator: doubleQuotedFont).utf8) + Data(doubleQuotedFont.utf8),
                           kind: .html) == prefix + Data(authorPunctuation.joined(separator: doubleQuotedResult).utf8)
                               + Data(doubleQuotedResult.utf8),
                       "literal quotes in unquoted values must not mask subsequent real stylesheet links")
            }
            for authorMarkup in [
                #"<div data-safe="<link rel=stylesheet href=http://fonts.googleapis.com/literal>">"#,
                #"<title>文字</title data-author=literal"quote>"#,
                #"<3 有人写 "作者原文字"#,
                #"<div /=">原值</div>"#
            ] {
                let input = authorMarkup + fixtureFont
                let expected = authorMarkup.replacingOccurrences(of: fixtureFont, with: fixtureResult) + fixtureResult
                for prefix in [Data(), signature] {
                    expect(WebWallpaperResponseTransformer.transform(prefix + Data(input.utf8), kind: .html)
                           == prefix + Data(expected.utf8), "quote boundaries must expose only actual following tags")
                }
            }
            for incompleteTag in [#"<div data-title="保持 "#, #"<textarea>文字</textarea data-title="保持 "#] {
                let input = signature + Data((incompleteTag + fixtureLocal +
                    #"<link rel=stylesheet href=http://fonts.googleapis.com/not-a-tag>"#).utf8)
                expect(WebWallpaperResponseTransformer.transform(input, kind: .html) == input,
                       "a link-looking value after the final unclosed quote must stay unmodified")
            }

            let customMarkup = [
                #"<link_theme-preview rel='stylesheet' href='https://fonts.googleapis.com/component' data-author='🦋'></link_theme-preview>"#,
                "<link\u{2002}theme-card rel='stylesheet' href='https://fonts.googleapis.com/component'>",
                #"<script_module-view></script_module-view>"#,
                #"<style_theme-card></style_theme-card>"#,
                #"<title主题-card></title主题-card>"#,
                #"<script>const text = '</script_preview><link rel=stylesheet href=https://fonts.googleapis.com/not-a-tag>';</script>"#
            ]
            for custom in customMarkup {
                let before = signature + Data((custom + fixtureFont).utf8)
                let expected = signature + Data((custom + fixtureResult).utf8)
                expect(WebWallpaperResponseTransformer.transform(before, kind: .html) == expected,
                       "only exact HTML tag names control raw text or stylesheet rewriting: \(custom)")
            }
            let rawClosers = [
                (#"<script type="application/json">{"text":"星际 </ſcript> "#, #""}</ScRiPt>"#),
                (#"<style>.cover:after { content: '</ſtyle> "#, #"'; }</STYLE>"#),
                (#"<noscript>保持 </noſcript> "#, #"</NoScRiPt>"#),
                (#"<noembed>不完整关闭 </noembed-suffix> "#, #"</nOeMbEd>"#),
                (#"<title>组合字符 </titlÉ> "#, #"</TiTlE>"#)
            ]
            let literalLink = #"<link rel='stylesheet' href='https://fonts.googleapis.com/literal'>"#
            for (head, end) in rawClosers {
                let body = head + literalLink + end
                for prefix in [Data(), signature] {
                    let closed = prefix + Data((body + fixtureFont).utf8)
                    let expected = prefix + Data((body + fixtureResult).utf8)
                    expect(WebWallpaperResponseTransformer.transform(closed, kind: .html) == expected,
                           "only the exact ASCII end tag may expose the following real stylesheet: \(head)")
                }
                let open = Data((head + literalLink).utf8)
                expect(WebWallpaperResponseTransformer.transform(open, kind: .html) == open,
                       "a lookalike end tag cannot expose literal text at EOF")
            }
            for space in ["\u{00a0}", "\u{2003}", "\u{000b}"] {
                let original = Data("<link rel='legacy\(space)stylesheet' href='http://fonts.googleapis.com/not-a-token'>".utf8)
                expect(WebWallpaperResponseTransformer.transform(original, kind: .html) == original,
                       "non-HTML whitespace does not introduce a stylesheet relationship")
            }
            let relWithNBSP = Data("<link rel='one\u{00a0}two\t \u{0301}other\u{000c}stylesheet' href='http://fonts.googleapis.com/real'>".utf8)
            let sameTokens = Data(("<link rel='one\u{00a0}two \u{0301}other preload' href='https://fonts.googleapis.com/real'" +
                " as=\"style\" data-mwx-deferred-stylesheet=\"one\u{00a0}two \u{0301}other stylesheet\">").utf8)
            expect(WebWallpaperResponseTransformer.transform(relWithNBSP, kind: .html) == sameTokens,
                   "real ASCII separators admit the stylesheet without changing its neighboring token")

            print("response-encoding-pass")
        '''
        parser_sources = [path for path in TRANSFORMER_SOURCES if path.stem in {
            "WebWallpaperResponseTransformer", "WebWallpaperHTMLTransformer",
            "WebWallpaperCSSImportTransformer", "WebWallpaperTextMatching"
        }]
        self.assertEqual(len(parser_sources), 4)
        with tempfile.TemporaryDirectory(prefix="mwx-web-response-encoding-") as directory:
            root = Path(directory)
            source = root / "main.swift"
            source.write_text(harness, encoding="utf-8")
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    binary = root / "web-response-encoding"
                    built = subprocess.run([swiftc, mode, *map(str, parser_sources), str(source),
                        "-o", str(binary)], capture_output=True, text=True, timeout=70)
                    self.assertEqual(built.returncode, 0, built.stderr)
                    run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
                    self.assertEqual(run.returncode, 0, run.stderr)
                    self.assertEqual(run.stdout.strip(), "response-encoding-pass")

    def test_production_transformers(self) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            self.skipTest("swiftc is unavailable")

        harness = textwrap.dedent(
            r'''
            import Foundation

            var responseUTF8Decodes = 0
            var fontURLNormalizations = 0
            var fontURLPreparations: [String: Int] = [:]
            func observedResponseUTF8Decode(_ data: Data) -> String? {
                responseUTF8Decodes += 1
                return String(data: data, encoding: .utf8)
            }

            func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
                guard condition() else {
                    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
                    exit(1)
                }
            }

            func markerCount(_ value: String) -> Int {
                value.components(separatedBy: "data-mwx-deferred-stylesheet").count - 1
            }

            let googleLink = #"<link rel='stylesheet' href='http://fonts.googleapis.com/css2?family=Inter'>"#
            let beforeGoogle = fontURLNormalizations
            let transformedGoogleLink = WebWallpaperHTMLTransformer.transform(googleLink)
            fontURLPreparations["google"] = fontURLNormalizations - beforeGoogle
            expect(transformedGoogleLink.contains("rel='preload'"), "Google Fonts link should become a preload")
            expect(transformedGoogleLink.contains("href='https://fonts.googleapis.com/css2?family=Inter'"), "Google Fonts HTTP links should upgrade to HTTPS")
            expect(transformedGoogleLink.contains("as=\"style\""), "deferred link should identify a style preload")
            expect(transformedGoogleLink.contains("data-mwx-deferred-stylesheet=\"stylesheet\""), "original rel should be retained")

            let protocolRelativeLink = #"<link href="//fonts.googleapis.com/css2?family=Fira+Code" rel="stylesheet">"#
            let beforeProtocolRelative = fontURLNormalizations
            let transformedProtocolRelativeLink = WebWallpaperHTMLTransformer.transform(protocolRelativeLink)
            fontURLPreparations["protocol-relative"] = fontURLNormalizations - beforeProtocolRelative
            expect(transformedProtocolRelativeLink.contains(#"href="https://fonts.googleapis.com/css2?family=Fira+Code""#), "protocol-relative Google Fonts links should become absolute HTTPS URLs")
            expect(transformedProtocolRelativeLink.contains(#"rel="preload""#), "href-before-rel links should still replace rel correctly")
            expect(markerCount(transformedProtocolRelativeLink) == 1, "protocol-relative Google Fonts links should transform once")


            let fixtureLocal = #"<link rel='stylesheet' href='images/本地.css' title='&amp;'> "#
            let fixtureFont = #"<link rel='stylesheet' href='http://fonts.googleapis.com/css2?family=One'/>"#
            let fixtureResult = #"<link rel='preload' href='https://fonts.googleapis.com/css2?family=One' as="style" data-mwx-deferred-stylesheet="stylesheet"/>"#
            let middle = "\u{feff}\r\n<!--作者 🦋--><style>.demo{color:red}</style>"
            let mixed = "🥁" + fixtureLocal + fixtureFont + middle + fixtureFont + "</head>\n"
            expect(WebWallpaperHTMLTransformer.transform(mixed).utf8.elementsEqual(
                ("🥁" + fixtureLocal + fixtureResult + middle + fixtureResult + "</head>\n").utf8),
                "multiple rewritten spans preserve the untouched UTF-8 document bytes and order")

            let quotedGreaterThan = #"<link title='a > b' rel='stylesheet' href='https://fonts.googleapis.com/css2?family=Roboto'>"#
            let transformedQuotedGreaterThan = WebWallpaperHTMLTransformer.transform(quotedGreaterThan)
            expect(transformedQuotedGreaterThan.contains("title='a > b'"), "quoted greater-than should not truncate a tag")
            expect(markerCount(transformedQuotedGreaterThan) == 1, "quoted greater-than link should transform once")

            let rawText = #"""
            <!-- <link rel="stylesheet" href="https://fonts.googleapis.com/comment"> -->
            <script>const template = '<link rel="stylesheet" href="https://fonts.googleapis.com/script">';</script>
            <style>.sample::before { content: '<link rel="stylesheet" href="https://fonts.googleapis.com/style">'; }</style>
            <textarea><link rel="stylesheet" href="https://fonts.googleapis.com/textarea"></textarea>
            <title><link rel="stylesheet" href="https://fonts.googleapis.com/title"></title>
            <link rel="stylesheet" href="https://fonts.googleapis.com/real">
            """#
            expect(markerCount(WebWallpaperHTMLTransformer.transform(rawText)) == 1, "raw text and comments must remain untouched")

            let expandedRawText = #"""
            <xmp><link rel="stylesheet" href="https://fonts.googleapis.com/xmp"></xmp>
            <iframe><link rel="stylesheet" href="https://fonts.googleapis.com/iframe-fallback"></iframe>
            <noembed><link rel="stylesheet" href="https://fonts.googleapis.com/noembed"></noembed>
            <noframes><link rel="stylesheet" href="https://fonts.googleapis.com/noframes"></noframes>
            <noscript><link rel="stylesheet" href="https://fonts.googleapis.com/noscript"></noscript>
            <link rel="stylesheet" href="https://fonts.googleapis.com/after-raw-text">
            """#
            expect(markerCount(WebWallpaperHTMLTransformer.transform(expandedRawText)) == 1, "legacy raw-text and iframe fallback content must remain untouched")

            let plaintext = #"<link rel="stylesheet" href="https://fonts.googleapis.com/before-plaintext"><plaintext><link rel="stylesheet" href="https://fonts.googleapis.com/inside-plaintext"></plaintext><link rel="stylesheet" href="https://fonts.googleapis.com/after-plaintext-close">"#
            expect(markerCount(WebWallpaperHTMLTransformer.transform(plaintext)) == 1, "plaintext should consume the rest of its parent document")

            let iframeDocument = #"<link rel="stylesheet" href="https://fonts.googleapis.com/iframe-document">"#
            expect(markerCount(WebWallpaperHTMLTransformer.transform(iframeDocument)) == 1, "an independently loaded iframe document should still transform")

            let skippedLinks = [
                #"<link rel="alternate stylesheet" href="https://fonts.googleapis.com/a">"#,
                #"<link rel="stylesheet" href="https://fonts.googleapis.com/a" disabled>"#,
                #"<link rel="stylesheet" href="https://fonts.googleapis.com/a" media="print">"#,
                #"<link rel="stylesheet" href="https://fonts.googleapis.com/a" as="style">"#,
                #"<link rel="stylesheet" href="https://fonts.googleapis.com/a" onload="ready()">"#,
                #"<link rel="stylesheet" href="https://fonts.googleapis.com/a" data-mwx-deferred-stylesheet="stylesheet">"#,
                #"<link rel="stylesheet" data-href="https://fonts.googleapis.com/a">"#,
                #"<link data-rel="stylesheet" href="https://fonts.googleapis.com/a">"#,
                #"<link rel="stylesheet" href="https://cdn.example.com/business.css">"#,
                #"<link rel="stylesheet" href="https://fonts.googleapis.com/a" type="text/plain">"#,
                #"<link rel="icon" href="https://fonts.googleapis.com/icon">"#,
                #"<link rel="stylesheet preload" href="https://fonts.googleapis.com/preload">"#,
                #"<link rel="stylesheet" href="https://fonts.googleapis.com/a" onerror="failed()">"#,
            ]
            for (index, link) in skippedLinks.enumerated() {
                let before = fontURLNormalizations
                expect(WebWallpaperHTMLTransformer.transform(link) == link, "skip boundary \(index) should remain byte-for-byte unchanged")
                fontURLPreparations["skip-\(index)"] = fontURLNormalizations - before
            }

            let optedIn = #"<link rel="stylesheet" href="http://127.0.0.1:48765/slow.css" data-mwx-defer-stylesheet>"#
            let beforeOptedIn = fontURLNormalizations
            let transformedOptedIn = WebWallpaperHTMLTransformer.transform(optedIn)
            fontURLPreparations["opt-in"] = fontURLNormalizations - beforeOptedIn
            expect(markerCount(transformedOptedIn) == 1, "explicit opt-in should defer a non-Google stylesheet")
            expect(transformedOptedIn.contains(#"href="http://127.0.0.1:48765/slow.css""#), "explicit non-Google opt-in should preserve its authored URL")

            let css = #"""
            @charset "UTF-8";
            /* leading comment */
            @layer reset;
            @import url("http://fonts.googleapis.com/css2?family=Inter");
            body { color: black; }
            @import "https://fonts.googleapis.com/css2?family=Late";
            """#
            let transformedCSS = WebWallpaperCSSImportTransformer.transform(css)
            expect(transformedCSS.contains(#"@import url("https://fonts.googleapis.com/css2?family=Inter") mwx-deferred-google-font-import;"#), "eligible Google import should be deferred and upgraded to HTTPS")
            expect(transformedCSS.contains(#"@import "https://fonts.googleapis.com/css2?family=Late";"#), "late import should remain untouched")

            let supportedGoogleImports = [
                #"@import url(https://fonts.googleapis.com/css2?family=Roboto);"#,
                #"@import "//fonts.googleapis.com/css2?family=Lato";"#,
                #"@import url('//fonts.googleapis.com/css2?family=Nunito');"#,
                #"@import url(//fonts.googleapis.com/css2?family=Oswald);"#,
            ]
            for (index, statement) in supportedGoogleImports.enumerated() {
                let transformed = WebWallpaperCSSImportTransformer.transform(statement)
                expect(transformed.hasPrefix(#"@import url("https://fonts.googleapis.com/"#), "supported Google import \(index) should normalize to HTTPS")
                expect(transformed.hasSuffix(#"") mwx-deferred-google-font-import;"#), "supported Google import \(index) should become nonblocking")
            }

            let cssStringOnly = #"body::before { content: '@import "https://fonts.googleapis.com/not-a-rule";'; }"#
            expect(WebWallpaperCSSImportTransformer.transform(cssStringOnly) == cssStringOnly, "CSS strings must remain untouched")
            let conditionalImport = #"@import url("https://fonts.googleapis.com/css2?family=Print") print;"#
            expect(WebWallpaperCSSImportTransformer.transform(conditionalImport) == conditionalImport, "conditional imports must retain their authored media semantics")
            for query in ["not all", "not all, print", "only", "layer(user) not all"] {
                let authored = "@import url(\"https://fonts.googleapis.com/disabled.css\") " + query + ";"
                expect(WebWallpaperCSSImportTransformer.transform(authored) == authored,
                       "author-disabled and invalid media are not host deferral markers")
            }
            let compoundMediaImport = #"@import url("https://fonts.googleapis.com/css2?family=Wide") screen and (min-width:400px);"#
            expect(WebWallpaperCSSImportTransformer.transform(compoundMediaImport) == compoundMediaImport, "compound media imports must retain their authored media semantics")
            // layer()/layer 是无条件层指定（非媒体条件）：改写为非阻塞时保留
            // 原段——恢复侧（RemoteStylesheets）以 <style>@import … layer(…);</style>
            // 重插，层语义不丢。
            let layeredImport = #"@import url(//fonts.googleapis.com/css2?family=Layered) layer(fonts);"#
            let transformedLayered = WebWallpaperCSSImportTransformer.transform(layeredImport)
            expect(transformedLayered == #"@import url("https://fonts.googleapis.com/css2?family=Layered") layer(fonts) mwx-deferred-google-font-import;"#, "named-layer import must defer with the authored layer segment preserved")
            let anonymousLayerImport = #"@import url(https://fonts.googleapis.com/css2?family=Anon) layer;"#
            let transformedAnonymousLayer = WebWallpaperCSSImportTransformer.transform(anonymousLayerImport)
            expect(transformedAnonymousLayer == #"@import url("https://fonts.googleapis.com/css2?family=Anon") layer mwx-deferred-google-font-import;"#, "anonymous-layer import must defer with the bare layer segment preserved")
            let unsafeLayerNameImport = #"@import url(https://fonts.googleapis.com/css2?family=Weird) layer(a)b);"#
            expect(WebWallpaperCSSImportTransformer.transform(unsafeLayerNameImport) == unsafeLayerNameImport, "layer names needing re-serialization must remain untouched")
            let emptyLayerNameImport = #"@import url(https://fonts.googleapis.com/css2?family=NoName) layer();"#
            expect(WebWallpaperCSSImportTransformer.transform(emptyLayerNameImport) == emptyLayerNameImport, "empty layer names must remain untouched")
            let layeredMediaImport = #"@import url("https://fonts.googleapis.com/css2?family=LayeredScreen") layer(base) screen;"#
            expect(WebWallpaperCSSImportTransformer.transform(layeredMediaImport) == layeredMediaImport, "layer+media compound qualifiers must retain their authored semantics")
            // 裸 screen 在壁纸 WKWebView 恒真：随禁用媒体标记丢弃无语义损失，
            // 必须与其他恒真形式一样改写为非阻塞。
            let screenQualifiedImport = #"@import url("https://fonts.googleapis.com/css2?family=ScreenOnly") screen;"#
            let transformedScreenQualified = WebWallpaperCSSImportTransformer.transform(screenQualifiedImport)
            expect(transformedScreenQualified == #"@import url("https://fonts.googleapis.com/css2?family=ScreenOnly") mwx-deferred-google-font-import;"#, "bare screen qualifier is always true in the wallpaper webview and must defer like unqualified imports")
            let screenQualifiedQuotedImport = #"@import "https://fonts.googleapis.com/css2?family=ScreenQuoted" screen;"#
            let transformedScreenQuoted = WebWallpaperCSSImportTransformer.transform(screenQualifiedQuotedImport)
            expect(transformedScreenQuoted == #"@import url("https://fonts.googleapis.com/css2?family=ScreenQuoted") mwx-deferred-google-font-import;"#, "quoted import with bare screen qualifier must defer and normalize to HTTPS")

            expect(WebWallpaperResponseTransformer.supportsTransformation(for: URL(fileURLWithPath: "/tmp/index.HTML")), "HTML should be transformable")
            expect(WebWallpaperResponseTransformer.supportsTransformation(for: URL(fileURLWithPath: "/tmp/site.css")), "CSS should be transformable")
            expect(!WebWallpaperResponseTransformer.supportsTransformation(for: URL(fileURLWithPath: "/tmp/video.mp4")), "binary media must not be transformed")

            let beforeOpaqueResources = responseUTF8Decodes
            for fileExtension in ["js", "json", "svg", "png", "bin"] {
                let url = URL(fileURLWithPath: "/fixture/resource." + fileExtension)
                for original in [Data(googleLink.utf8), Data([0xff, 0x00, 0x80])] {
                    expect(WebWallpaperResponseTransformer.transform(original, fileURL: url) == original,
                           "opaque resource bytes must pass through unchanged")
                }
            }
            expect(responseUTF8Decodes == beforeOpaqueResources, "non-transformable resources must not be UTF8 decoded")
            let transformedHTML = WebWallpaperResponseTransformer.transform(Data(googleLink.utf8), fileURL: URL(fileURLWithPath: "/fixture/index.html"))
            expect(String(data: transformedHTML, encoding: .utf8) == transformedGoogleLink, "HTML response retains real font transformation")
            let transformedCSSResponse = WebWallpaperResponseTransformer.transform(Data(screenQualifiedImport.utf8), fileURL: URL(fileURLWithPath: "/fixture/site.css"))
            expect(String(data: transformedCSSResponse, encoding: .utf8) == transformedScreenQualified, "CSS response retains authored qualifier semantics")
            expect(responseUTF8Decodes == beforeOpaqueResources + 2, "only transformable response bodies are decoded")

            let cssURL = URL(fileURLWithPath: "/fixture/site.CSS")
            let beforePlainCSS = responseUTF8Decodes
            for original in [Data(), Data([0xff, 0x80]), Data("/* 星空🌌 */ @keyframes sky {} @media print {} @".utf8)] {
                expect(WebWallpaperResponseTransformer.transform(original, fileURL: cssURL) == original,
                       "CSS without an import marker preserves the original bytes")
            }
            expect(responseUTF8Decodes == beforePlainCSS, "CSS without an import marker skips UTF8 decoding")

            let mixedImport = screenQualifiedImport.replacingOccurrences(of: "@import", with: "@ImPoRt")
            let cssSuffix = "\nbody { color: blue; }\n" + screenQualifiedImport
            let cssGap = "\n/* 🌙 e\u{301} */\n" + conditionalImport + "\n"
            for lead in ["", "/*" + String(repeating: "@media ", count: 80) + "*/\n@import 'local.css';\n"] {
                let original = lead + mixedImport + cssGap + layeredImport + cssSuffix
                let expected = lead + transformedScreenQualified + cssGap + transformedLayered + cssSuffix
                expect(WebWallpaperResponseTransformer.transform(Data(original.utf8), fileURL: cssURL) == Data(expected.utf8),
                       "mixed imports preserve comments, case-insensitive matching, conditional and late rules byte for byte")
            }

            let htmlURL = URL(fileURLWithPath: "/fixture/index.HTM")
            let noLink = Data([0xef, 0xbb, 0xbf]) + Data("<title>原作</title><script>const id = 'x';</script>".utf8)
            let beforePlainHTML = responseUTF8Decodes
            for original in [Data(), Data("<lin".utf8), noLink] {
                expect(WebWallpaperResponseTransformer.transform(original, fileURL: htmlURL) == original,
                       "HTML without a link marker must preserve the original bytes")
            }
            expect(responseUTF8Decodes == beforePlainHTML, "HTML without a link marker skips UTF8 decoding")

            let truncatedLink = Data("<LiNk".utf8)
            expect(WebWallpaperResponseTransformer.transform(truncatedLink, fileURL: htmlURL) == truncatedLink,
                   "a link prefix at the last byte boundary remains unchanged")
            expect(responseUTF8Decodes == beforePlainHTML + 1, "the last possible prefix reaches the original parser")

            let mixedCase = googleLink.replacingOccurrences(of: "<link", with: "<LiNk")
            let mixedBytes = Data(mixedCase.utf8)
            expect(WebWallpaperResponseTransformer.transform(mixedBytes, fileURL: htmlURL) != mixedBytes,
                   "a mixed-case link must reach the existing rewriter")
            let deferredMixed = transformedGoogleLink.replacingOccurrences(of: "<link", with: "<LiNk")
            let hidden = "<!--" + googleLink + "--><script>const fake = \"" + googleLink + "\";</script>"
            let tail = String(repeating: "<div>🌅 e\u{301}</div>", count: 60)
            for gap in ["", hidden, "星空🌌" + hidden + "<div title='a > b'></div>"] {
                let original = googleLink + gap + mixedCase + tail
                let expected = transformedGoogleLink + gap + deferredMixed + tail
                expect(WebWallpaperResponseTransformer.transform(Data(original.utf8), fileURL: htmlURL) == Data(expected.utf8),
                       "the final mixed-case stylesheet is rewritten without changing raw text, comments or the remaining body")
            }
            // Only candidate searches stop at the byte bound. Real links near
            // a Unicode boundary still parse their complete quoted attributes.
            let suffix = "<script>const copy = '<link';" + String(repeating: "界💫", count: 8192)
                + "</script><div title='ordinary end'>end</div>"
            let prefixedFont = "🪩e\u{301}" + fixtureFont
            let boundedHTML = prefixedFont + suffix
            expect(WebWallpaperResponseTransformer.transform(Data(boundedHTML.utf8), fileURL: htmlURL)
                   == Data(("🪩e\u{301}" + fixtureResult + suffix).utf8),
                   "raw-text closing beyond the last link bytes leaves complete suffix ownership")
            let longRealLink = "<link title='" + String(repeating: "É > 💫", count: 1024)
                + "' rel='stylesheet' href='http://fonts.googleapis.com/css2?family=Long'>"
            let longResult = longRealLink
                .replacingOccurrences(of: "rel='stylesheet'", with: "rel='preload'")
                .replacingOccurrences(of: "http://", with: "https://")
                .dropLast() + " as=\"style\" data-mwx-deferred-stylesheet=\"stylesheet\">"
            expect(WebWallpaperResponseTransformer.transform(Data(longRealLink.utf8), fileURL: htmlURL)
                   == Data(longResult.utf8), "the last eligible tag may extend well past the search bound")

            let unmodified = Data("<link rel=stylesheet href='scene.css'><script>const tag = '<link';</script>".utf8)
            let invalidUTF8 = mixedBytes + Data([0xff])
            for original in [unmodified, invalidUTF8] {
                expect(WebWallpaperResponseTransformer.transform(original, fileURL: htmlURL) == original,
                       "a link marker alone does not permit rewriting the response")
            }

            // mwx-local resolve 百分号合同：三条生产路径（入口构造、
            // randomFile/__absolute__ 逐段编码、页面 encodeURIComponent）都
            // 恰好编码一次，自定义 scheme 的 URL.path 恰好解码一次——resolve
            // 侧不得再做第二次 removingPercentEncoding，否则字面 %XX 文件名
            // 解析到错误路径或 404，且缓存键互相碰撞会静默交付错内容。
            let resolveRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("mwx-web-scheme-resolve-\(UUID().uuidString)", isDirectory: true)
            let resolveAssets = resolveRoot.appendingPathComponent("assets", isDirectory: true)
            try FileManager.default.createDirectory(at: resolveAssets, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: resolveRoot) }
            for (name, payload) in [
                ("bg%20cover.png", Data("LITERAL".utf8)),
                ("bg cover.png", Data("SPACED".utf8)),
                ("sub%2Ffile.png", Data("SLASHY".utf8)),
                ("100%.png", Data("PCT".utf8)),
                ("plain.png", Data("PLAIN".utf8)),
            ] {
                try Data(payload).write(to: resolveAssets.appendingPathComponent(name))
            }
            let schemeHandler = WebWallpaperLocalSchemeHandler(rootURL: resolveRoot)
            func resolvedLastComponent(_ urlString: String) -> String? {
                guard let url = URL(string: urlString) else { return nil }
                return schemeHandler.resolveResource(for: url).resource?.fileURL.lastPathComponent
            }
            expect(resolvedLastComponent("mwx-local://wallpaper/assets/bg%2520cover.png") == "bg%20cover.png",
                   "literal %20 filename must resolve to itself")
            expect(resolvedLastComponent("mwx-local://wallpaper/assets/bg%20cover.png") == "bg cover.png",
                   "space filename must resolve to itself")
            expect(resolvedLastComponent("mwx-local://wallpaper/assets/sub%252Ffile.png") == "sub%2Ffile.png",
                   "literal %2F filename must stay one path component")
            expect(resolvedLastComponent("mwx-local://wallpaper/assets/100%25.png") == "100%.png",
                   "invalid percent sequence filename must resolve to itself")
            expect(resolvedLastComponent("mwx-local://wallpaper/assets/plain.png") == "plain.png",
                   "plain filename must resolve to itself")
            let decodedPaths: [(String, String)] = [
                ("mwx-local://wallpaper//a///b.txt?percent=%25", "//a///b.txt"),
                ("mwx-local://wallpaper", ""),
                ("mwx-local://wallpaper/assets/sub%252Ffile.png", "/assets/sub%2Ffile.png"),
                ("mwx-local://wallpaper/assets/space%20c.png", "/assets/space c.png"),
                ("mwx-local://wallpaper/a/%FF/b%2Fc", "/a/%FF/b/c")
            ]
            for (text, expected) in decodedPaths {
                let url = URL(string: text)!
                expect(WebWallpaperLocalSchemeHandler.decodedRequestPath(for: url).utf8.elementsEqual(expected.utf8),
                       "unescaped and escaped paths preserve once-only per-segment decoding")
            }
            let missingMedia: [(String, Bool)] = [
                ("/audio/%28null%29", true), ("/about:blank/", true),
                ("/Audio/0-empty.MP3", true), ("/Sounds/missing.FLAC", true),
                ("/artwork/%53ound/deeper/missing.wav", true),
                ("/settings/performance.layout.user.js", true),
                ("/Sound/effect.webm", false), ("/Audio/real.ogg", false),
                ("/Soundtracks/missing.mp3", false), ("/art/SOUNDS/regular.png", false)
            ]
            for (path, expected) in missingMedia {
                expect(schemeHandler.isOptionalMissingMediaRequest(URL(string: "mwx-local://wallpaper" + path)!) == expected,
                       "optional media classification stays tied to original type, placeholder and directory")
            }
            expect(resolvedLastComponent("mwx-local://wallpaper/assets/bg%2520cover.png?cb=1") == "bg%20cover.png",
                   "literal %20 request with query must still resolve to the literal file")
            expect(resolvedLastComponent("mwx-local://wallpaper/assets/bg%20cover.png?cb=1") == "bg cover.png",
                   "space request with query must still resolve to the spaced file")


            let modified = Date(timeIntervalSince1970: 1_700_000_100)
            let later = modified.addingTimeInterval(120)
            let formerDateHeader = WebWallpaperLocalSchemeHandler.httpDateString(from: modified)
            let laterDateHeader = WebWallpaperLocalSchemeHandler.httpDateString(from: later)
            expect(formerDateHeader != laterDateHeader, "distinct timestamps must not share a formatted reply")
            for _ in 0..<10 {
                expect(WebWallpaperLocalSchemeHandler.httpDateString(from: later) == laterDateHeader
                       && WebWallpaperLocalSchemeHandler.parseHTTPDate(formerDateHeader) == modified,
                       "repeated Last-Modified and interleaved If-Modified-Since keep their own dates")
            }
            let headers = WebWallpaperLocalSchemeHandler.ResponseValidators(entityTag: #""original""#, modificationDate: modified)
            for (tags, date, accepted) in [
                (#""other", W/"original", "last""#, nil, true),
                (#""other", *, "last""#, nil, true),
                (" \t   ", laterDateHeader, true), (nil, formerDateHeader, true),
                (#"w/"original""#, laterDateHeader, false),
                (#""other", "last""#, laterDateHeader, false),
                (#""other""#, "not a date", false), (nil, "not a date", false),
            ] as [(String?, String?, Bool)] {
                expect(WebWallpaperLocalSchemeHandler.isNotModified(
                    ifNoneMatch: tags, ifModifiedSince: date, validators: headers) == accepted,
                    "ETag list matching preserves weak/strong/wildcard and date precedence")
            }

            print("Web response transformer tests passed")
            print("FONT_URL_PREPARATIONS " + String(data: try JSONEncoder().encode(fontURLPreparations), encoding: .utf8)!)
            '''
        )

        with tempfile.TemporaryDirectory(prefix="mwx-web-transformer-tests-") as directory:
            temporary = Path(directory)
            harness_path = temporary / "main.swift"
            binary_path = temporary / "WebResponseTransformerTests"
            grant = source_block((ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/WebWallpaperHostTypes.swift").read_text(),
                                 "struct WebWallpaperResourceGrant")
            harness_path.write_text("import Foundation\n" + grant + "\n" + harness, encoding="utf-8")
            # Observe the sole production UTF8 conversion without adding any
            # product diagnostic state. All control flow and transforms stay real.
            sources = list(TRANSFORMER_SOURCES)
            transformer = next(path for path in sources if path.name == "WebWallpaperResponseTransformer.swift")
            instrumented = Path(directory) / transformer.name
            production = transformer.read_text()
            conversion = "String(data: data, encoding: .utf8)"
            self.assertEqual(production.count(conversion), 1)
            instrumented.write_text(production.replace(conversion, "observedResponseUTF8Decode(data)"))
            sources[sources.index(transformer)] = instrumented
            html = next(path for path in sources if path.name == "WebWallpaperHTMLTransformer.swift")
            html_instrumented = Path(directory) / html.name
            production = html.read_text()
            normalization = "    private static func normalizedGoogleFontHref(_ href: String) -> String? {\n"
            self.assertEqual(production.count(normalization), 1)
            html_instrumented.write_text(production.replace(normalization,
                normalization + "        fontURLNormalizations += 1\n"))
            sources[sources.index(html)] = html_instrumented
            subprocess.run(
                [swiftc, *(str(path) for path in sources), str(harness_path), "-o", str(binary_path)],
                cwd=ROOT,
                check=True,
            )
            completed = subprocess.run(
                [str(binary_path)],
                cwd=ROOT,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn("tests passed", completed.stdout)
            preparations = json.loads(next(line.removeprefix("FONT_URL_PREPARATIONS ")
                for line in completed.stdout.splitlines() if line.startswith("FONT_URL_PREPARATIONS ")))
            budgets = {f"skip-{index}": 0 for index in range(13)}
            budgets.update({"google": 1, "protocol-relative": 1, "opt-in": 1, "skip-8": 1})
            self.assertEqual(set(preparations), set(budgets))
            for name, budget in budgets.items():
                with self.subTest(name=name):
                    self.assertGreaterEqual(preparations[name], 0)
                    self.assertLessEqual(preparations[name], budget)


if __name__ == "__main__":
    unittest.main()

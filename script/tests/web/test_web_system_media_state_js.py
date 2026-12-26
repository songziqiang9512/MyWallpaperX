"""Exercise the production system-song reducer in Node without WKWebView."""
from pathlib import Path
import json
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / 'MyWallpaperX/Core/SteamWorkshopWeb/Host'
SOURCE = HOST / 'DedicatedWebWallpaperHostCompatibilityScript+MediaState.swift'
BOOTSTRAP = HOST / 'DedicatedWebWallpaperHostCompatibilityScript+BootstrapFoundation.swift'

CHECKS = r'''
const assert = require('node:assert/strict'), vm = require('node:vm');
const calls = [];
const context = { hostLogger: null, wallpaperEngine_paused: false };
context.window = context;
context.__myWallpaperHostFrameEndpointToken = 'live';
context.__myWallpaperHostFrameDocumentNonce = 'doc';
context.__myWallpaperMediaState = {status:{}, properties:{}, thumbnail:{}, timeline:{}, playback:{}};
const order = ['Status', 'Properties', 'Thumbnail', 'Timeline', 'Playback'];
context.wallpaperPropertyListener = {};
for (const name of order) {
  // A callback observes the whole new snapshot, including nonlocal channels.
  context.wallpaperPropertyListener['updateMedia' + name] =
    value => calls.push([name, value, context.__myWallpaperMediaState.properties.title]);
  context['media' + name + 'Listeners'] = [];
}
vm.createContext(context);
vm.runInContext("const scheduleWallpaperPropertyListenerReplay = () => {};\n" + PRODUCTION
  + "\nwindow.__compareMediaCountersForFixture = wallpaperCompareMediaCounter;", context);
const wallpaperCompareProbe = context.__compareMediaCountersForFixture;
function receipt(e, r, s, title, position, thumbnail, enabled = true) {
  const result = {epoch:e, revision:r, deliverySequence:s, status:{enabled},
    properties:{title}, timeline:{position}, playback:{state:1}};
  if (thumbnail !== undefined) result.thumbnail={thumbnail};
  return result;
}
function apply(row, token = 'live', nonce = 'doc') {
  return context.__myWallpaperApplySystemMedia(row, token, nonce);
}
const epoch = '18446744073709551615';
vm.runInContext("Reflect.apply = () => { throw new Error('author shim'); };", context);
assert.equal(apply(receipt(epoch, '7', '12', 'A', 10, 'picture')), true);
assert.deepEqual(calls.map(row => row[0]), order);
assert.ok(calls.every(row => row[2] === 'A'), 'all channels see the current track');
const cover = context.__myWallpaperMediaState.thumbnail;
calls.length = 0;
context.mediaTimelineListeners.push(value => calls.push(['now-registered', value.position]));
assert.equal(apply(receipt('00'+epoch, '0007', '00013', 'A', 11)), true);
assert.deepEqual(calls.map(row => row[0]), ['Timeline', 'now-registered']);
assert.equal(context.__myWallpaperMediaState.thumbnail, cover);
assert.equal(apply(receipt(epoch, '7', '00013', 'ignored', 0)), false);
assert.equal(apply(receipt('18446744073709551614', '099', '999', 'ignored', 0)), false);
assert.equal(apply(receipt(epoch, '6', '999', 'ignored', 0)), false);
assert.equal(wallpaperCompareProbe(epoch, epoch), 0);
assert.equal(wallpaperCompareProbe('0007', '7'), 0);
assert.equal(wallpaperCompareProbe('0007', '0007'), 0);
assert.equal(wallpaperCompareProbe(epoch, '18446744073709551614'), 1);

assert.equal(apply(receipt(epoch, '7', '99', 'ignored', 0), 'live', 'old'), false);
assert.equal(apply(receipt(epoch, '7', '1e4', 'ignored', 0)), false);
context.wallpaperEngine_paused=true; calls.length=0;
assert.equal(apply(receipt(epoch, '8', '14', 'B', 12)), true);
assert.equal(apply(receipt(epoch, '8', '15', 'C', 13)), true);
assert.equal(context.__myWallpaperMediaState.properties.title, 'A');
assert.deepEqual(calls, []);
context.wallpaperEngine_paused=false; context.__myWallpaperFlushSystemMedia();
assert.equal(context.__myWallpaperMediaState.properties.title, 'C');
assert.equal(context.__myWallpaperMediaState.thumbnail, cover);
context.wallpaperEngine_paused=true;
assert.equal(apply(receipt(epoch, '9', '16', '', 0, '', false)), true);
assert.equal(context.__myWallpaperMediaState.status.enabled, false);
console.log('web-system-media-state-js-pass');
'''


REENTRANT_LISTENER_CHECKS = r'''
const assert = require('node:assert/strict'), vm = require('node:vm');
for (const from of ['first-read', 'second-read', 'legacy-callback', 'modern-callback']) {
  for (const replaceTwice of [false, true]) {
    const calls = [];
    const context = {
      hostLogger: null, __myWallpaperHostFrameEndpointToken: 'live', __myWallpaperHostFrameDocumentNonce: 'doc',
      __myWallpaperMediaState: {status:{}, properties:{}, thumbnail:{}, timeline:{}, playback:{}},
      webkit: {messageHandlers: {wallpaperHostFrameEndpoint: {postMessage() {}}}},
      mediaStatusListeners: [], mediaPropertiesListeners: [], mediaThumbnailListeners: [],
      mediaTimelineListeners: [], mediaPlaybackListeners: []
    };
    context.window = context;
    vm.createContext(context);
    vm.runInContext('const scheduleWallpaperPropertyListenerReplay = () => {};\n' + PRODUCTION, context);
    let active = false, redirected = false, reads = 0;
    function note(owner, channel, value) {
      calls.push([owner, channel, value, context.__myWallpaperMediaState.properties.title]);
    }
    function replace() {
      if (!active || redirected) return;
      redirected = true;
      context.wallpaperPropertyListener = other;
      if (replaceTwice) context.wallpaperPropertyListener = original;
    }
    const other = {
      updateMediaProperties(value) { note(this === other ? 'new' : 'lost receiver', 'song', value.title); },
      updateMediaTimeline(value) { note('new', 'time', value.position); }
    };
    const original = {
      get updateMediaProperties() {
        reads += 1;
        if (from === (reads === 1 ? 'first-read' : 'second-read')) replace();
        return function(value) {
          note(this === original ? 'old' : 'lost receiver', 'song', value.title);
          if (from === 'legacy-callback') replace();
        };
      },
      updateMediaTimeline(value) { note('old', 'time', value.position); }
    };
    context.mediaPropertiesListeners.push(value => {
      note('modern', 'song', value.title);
      if (from === 'modern-callback') replace();
    });
    context.mediaTimelineListeners.push(value => note('modern', 'time', value.position));
    context.wallpaperPropertyListener = original;
    calls.length = 0; reads = 0; active = true;
    assert.equal(context.__myWallpaperApplySystemMedia({
      epoch:'1', revision:'1', deliverySequence:'1', status:{enabled:true},
      properties:{title:'Track'}, timeline:{position:31}, playback:{state:1}
    }, 'live', 'doc'), true);
    const expected = [];
    if (from.endsWith('-callback')) expected.push(['old','song','Track','Track']);
    if (from === 'modern-callback') expected.push(['modern','song','Track','Track']);
    expected.push(['new','song','Track','Track'], ['new','time',31,'Track']);
    if (replaceTwice) expected.push(['old','song','Track','Track'], ['old','time',31,'Track']);
    if (from !== 'modern-callback') expected.push(['modern','song','Track','Track']);
    expected.push(['modern','time',31,'Track']);
    assert.deepEqual(calls, expected, [from, replaceTwice].join(':'));
    assert.equal(reads, replaceTwice ? 4 : 2, 'both original getter reads still run');
  }
}
console.log('web-system-media-legacy-replacement-pass');
'''


REENTRANT_MODERN_REGISTRATION_CHECKS = r'''
const assert = require('node:assert/strict'), vm = require('node:vm');
const context = {hostLogger:null, __myWallpaperHostFrameEndpointToken:'live',
  __myWallpaperHostFrameDocumentNonce:'doc', wallpaperEngine_paused:false,
  __myWallpaperMediaState:{status:{}, properties:{}, thumbnail:{}, timeline:{}, playback:{}},
  webkit:{messageHandlers:{wallpaperHostFrameEndpoint:{postMessage() {}}}}};
context.window = context;
vm.createContext(context);
vm.runInContext('const scheduleWallpaperPropertyListenerReplay = () => {};\n' + PRODUCTION, context);

const calls = [];
const track = (sequence, title, enabled = true) => context.__myWallpaperApplySystemMedia({
  epoch:'1', revision:'1', deliverySequence:String(sequence), status:{enabled},
  properties:{title}, thumbnail:{thumbnail:title}, timeline:{position:sequence}, playback:{state:1, title}
}, 'live', 'doc');
const watch = (name, channel, field) => context['wallpaperRegisterMedia' + channel + 'Listener'](
  value => calls.push([name, value[field], context.__myWallpaperMediaState.properties.title]));
context.wallpaperPropertyListener = {updateMediaStatus(value) {
  if (!value.enabled) return;
  watch('same-legacy', 'Status', 'enabled');
  watch('next-legacy', 'Properties', 'title');
}};
context.wallpaperRegisterMediaPropertiesListener(value => {
  if (value.title === 'A') {
    watch('same-modern', 'Properties', 'title');
    watch('next-modern', 'Timeline', 'position');
  }
  if (value.title === 'D') watch('flush-playback', 'Playback', 'title');
});
context.wallpaperRegisterMediaThumbnailListener(value => {
  if (value.thumbnail === 'A') watch('same-art', 'Thumbnail', 'thumbnail');
});
assert.equal(track(1, 'A'), true);
assert.deepEqual(calls.splice(0), [
  ['same-legacy', true, 'A'], ['next-legacy', 'A', 'A'], ['same-modern', 'A', 'A'],
  ['next-modern', 1, 'A'], ['same-art', 'A', 'A']
]);
assert.equal(track(2, 'B'), true);
assert.deepEqual(calls.splice(0), [
  ['next-legacy', 'B', 'B'], ['same-modern', 'B', 'B'], ['same-art', 'B', 'B'], ['next-modern', 2, 'B']
]);
context.wallpaperEngine_paused = true;
assert.equal(track(3, 'C'), true);
assert.equal(track(4, 'D'), true);
assert.deepEqual(calls, []);
context.wallpaperEngine_paused = false;
context.__myWallpaperFlushSystemMedia();
assert.deepEqual(calls.splice(0), [
  ['flush-playback', 'D', 'D'], ['next-legacy', 'D', 'D'], ['same-modern', 'D', 'D'],
  ['same-art', 'D', 'D'], ['next-modern', 4, 'D']
]);
const repeated = [];
const listener = value => repeated.push(value.title);
context.wallpaperRegisterMediaPropertiesListener(listener);
context.wallpaperRegisterMediaPropertiesListener(listener);
context.wallpaperRegisterMediaPropertiesListener(null);
assert.deepEqual(repeated.splice(0), ['D', 'D']);
context.wallpaperEngine_paused = true;
assert.equal(track(5, 'clear', false), true);
assert.deepEqual(repeated, ['clear', 'clear']);
console.log('web-system-media-new-registration-pass');
'''


def existing_listener_bootstrap(*, include_modern_registration: bool = False) -> str:
    text = BOOTSTRAP.read_text()
    markers = (
        ("  let wallpaperPropertyListenerValue =", "  const wallpaperHostVolume"),
        ("  let wallpaperLastMediaDemand = '';", "  window.addEventListener('pagehide'"),
        ("  try {\n    Object.defineProperty(window, 'wallpaperPropertyListener',",
         "  window.wallpaperSetPlaybackStateListener ="),
    )
    if include_modern_registration:
        markers = (
            ("  const mediaStatusListeners = [];", "  const playbackStateListeners = [];"),
            *markers,
            ("  window.wallpaperRegisterMediaStatusListener =", "  const replayWallpaperPropertyListenerState ="),
            ("  window.wallpaperRegisterMediaPlaybackListener =", '"""#'),
        )
    source = "\n".join(text[text.index(start):text.index(end, text.index(start))] for start, end in markers)
    return source


class WebSystemMediaStateJSTests(unittest.TestCase):
    def test_live_legacy_listener_replacement_does_not_repeat_retired_callbacks(self):
        node = shutil.which('node')
        if node is None:
            self.skipTest('Node is unavailable')
        media = SOURCE.read_text().split('#"""', 1)[1].rsplit('"""#', 1)[0]
        source = existing_listener_bootstrap() + media
        result = subprocess.run([node, '-e', REENTRANT_LISTENER_CHECKS.replace('PRODUCTION', json.dumps(source))],
                                text=True, capture_output=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('web-system-media-legacy-replacement-pass', result.stdout)

    def test_reentrant_modern_registration_only_replays_current_delivery_once(self):
        node = shutil.which('node')
        if node is None:
            self.skipTest('Node is unavailable')
        media = SOURCE.read_text().split('#"""', 1)[1].rsplit('"""#', 1)[0]
        source = existing_listener_bootstrap(include_modern_registration=True) + media
        result = subprocess.run(
            [node, '-e', REENTRANT_MODERN_REGISTRATION_CHECKS.replace('PRODUCTION', json.dumps(source))],
            text=True, capture_output=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('web-system-media-new-registration-pass', result.stdout)

    def test_legacy_decimal_identity_state_and_callback_order(self):
        node = shutil.which('node')
        if node is None:
            self.skipTest('Node is unavailable')
        actual = existing_listener_bootstrap() + SOURCE.read_text().split('#"""', 1)[1].rsplit('"""#', 1)[0]
        result = subprocess.run([node, '-e', CHECKS.replace('PRODUCTION', json.dumps(actual))],
                                text=True, capture_output=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('web-system-media-state-js-pass', result.stdout)

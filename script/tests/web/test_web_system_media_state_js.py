"""Exercise the production system-song reducer in Node without WKWebView."""
from pathlib import Path
import json
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / 'MyWallpaperX/Core/SteamWorkshopWeb/Host/DedicatedWebWallpaperHostCompatibilityScript+MediaState.swift'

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
vm.runInContext(PRODUCTION + "\nwindow.__compareMediaCountersForFixture = wallpaperCompareMediaCounter;", context);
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


class WebSystemMediaStateJSTests(unittest.TestCase):
    def test_legacy_decimal_identity_state_and_callback_order(self):
        node = shutil.which('node')
        if node is None:
            self.skipTest('Node is unavailable')
        actual = SOURCE.read_text().split('#"""', 1)[1].rsplit('"""#', 1)[0]
        result = subprocess.run([node, '-e', CHECKS.replace('PRODUCTION', json.dumps(actual))],
                                text=True, capture_output=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('web-system-media-state-js-pass', result.stdout)

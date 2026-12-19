
const assert = require('node:assert/strict');
const vm = require('node:vm');
const notifications = [], messages = [], getterReads = [];
let deliveryToken = '';
const window = {
  __myWallpaperMediaState: { status: 'stopped', properties: 'song', timeline: 15 },
  __myWallpaperHostFrameDocumentNonce: 'first',
  webkit: { messageHandlers: { wallpaperHostFrameEndpoint: { postMessage(value) {
    messages.push(JSON.parse(JSON.stringify(value)));
  } } } },
  get __myWallpaperHostFrameEndpointToken() { return deliveryToken; }
};
const context = { window, wallpaperPropertyListenerValue: null };
vm.createContext(context);
vm.runInContext(`
const mediaPropertiesListeners = [], mediaThumbnailListeners = [], mediaTimelineListeners = [],
      mediaPlaybackListeners = [], mediaStatusListeners = [];
` + PRODUCTION + '\nwindow.refresh = wallpaperRefreshMediaDemand;', context);
const status = function (value) { notifications.push([this, 'status', value]); };
const song = function (value) { notifications.push([this, 'song', value]); };
const legacy = { updateMediaStatus: status };
context.wallpaperPropertyListenerValue = legacy;
window.refresh(false);
assert.deepEqual(notifications.splice(0), [[legacy, 'status', 'stopped']]);
assert.equal(messages.length, 0, 'status known before hello is not yet sent to the host');
deliveryToken = 'lease-1';
window.refresh(false);
assert.equal(messages.at(-1).active, true);
assert.equal(messages.at(-1).needsMedia, false);
legacy.updateMediaProperties = song;
assert.deepEqual(notifications.splice(0), [[legacy, 'song', 'song']]);
assert.equal(messages.at(-1).needsMedia, true);
window.refresh(false);
assert.equal(notifications.length, 0, 'same callback and owner must not replay');

let recurse = false;
const inherited = {
  get updateMediaTimeline() {
    getterReads.push('get');
    if (!recurse) { recurse = true; window.refresh(false); }
    return function (value) { notifications.push([this, 'timeline', value]); };
  }
};
const panel = Object.create(inherited);
panel.updateMediaProperties = function (value) {
  notifications.push([this, 'song', value]);
  this.updateMediaProperties = null;
};
context.wallpaperPropertyListenerValue = panel;
window.refresh(false);
assert.equal(getterReads.length, 8, 'first/second access and nested callback removal each observe the actual getter');
assert.deepEqual(notifications.splice(0).map(args => [args[0] === panel, ...args.slice(1)]), [
  [true, 'song', 'song'], [true, 'timeline', 15], [true, 'timeline', 15],
  [true, 'song', 'song'], [true, 'timeline', 15], [true, 'timeline', 15]
]);
assert.equal(messages.at(-1).needsMedia, true, 'inherited listener remains after the own callback self-removes');
context.wallpaperPropertyListenerValue = {};
window.refresh(false);
assert.equal(messages.at(-1).active, false, 'replacing the author object drops legacy demand');
deliveryToken = 'lease-2';
window.refresh(false);
assert.equal(messages.at(-1).token, 'lease-2');
assert.equal(messages.at(-1).nonce, 'first');
console.log('legacy-media-demand-equivalence-pass');

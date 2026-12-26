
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
const context = { window };
vm.createContext(context);
vm.runInContext(`
const mediaPropertiesListeners = [], mediaThumbnailListeners = [], mediaTimelineListeners = [],
      mediaPlaybackListeners = [], mediaStatusListeners = [];
const scheduleWallpaperPropertyListenerReplay = () => {};
` + PRODUCTION + '\nwindow.refresh = wallpaperRefreshMediaDemand;', context);
const status = function (value) { notifications.push([this, 'status', value]); };
const song = function (value) { notifications.push([this, 'song', value]); };
const legacy = { updateMediaStatus: status };
window.wallpaperPropertyListener = legacy;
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
window.wallpaperPropertyListener = panel;
assert.equal(getterReads.length, 8, 'first/second access and nested callback removal each observe the actual getter');
assert.deepEqual(notifications.splice(0).map(args => [args[0] === panel, ...args.slice(1)]), [
  [true, 'song', 'song'], [true, 'timeline', 15], [true, 'timeline', 15],
  [true, 'song', 'song'], [true, 'timeline', 15], [true, 'timeline', 15]
]);
assert.equal(messages.at(-1).needsMedia, true, 'inherited listener remains after the own callback self-removes');
window.wallpaperPropertyListener = {};
window.refresh(false);
assert.equal(messages.at(-1).active, false, 'replacing the author object drops legacy demand');
deliveryToken = 'lease-2';
window.refresh(false);
assert.equal(messages.at(-1).token, 'lease-2');
assert.equal(messages.at(-1).nonce, 'first');
const demand = () => messages.splice(0).map(({active, needsMedia}) => [active, needsMedia]);
const sameStatus = { updateMediaStatus: status };
const replacement = {};
notifications.length = 0;
messages.length = 0;
window.wallpaperPropertyListener = sameStatus;
assert.deepEqual(demand(), [[true, false]]);
assert.deepEqual(notifications.splice(0), [[sameStatus, 'status', 'stopped']]);

// Retired getters still receive the same two reads, but cannot start capture or replay old content.
for (const current of [sameStatus, replacement]) {
  let reads = 0;
  const retired = {
    get updateMediaProperties() {
      if (++reads === 1) window.wallpaperPropertyListener = current;
      return song;
    }
  };
  window.wallpaperPropertyListener = retired;
  assert.equal(reads, 2);
  assert.deepEqual(demand(), current === sameStatus ? [] : [[false, false]]);
  assert.deepEqual(notifications.splice(0), []);
}

// A callback can replace the object after publication; stop the retiring replay batch.
let changed = false;
const callbackSwitch = {
  updateMediaStatus() { changed = true; window.wallpaperPropertyListener = sameStatus; },
  updateMediaProperties: song
};
window.wallpaperPropertyListener = callbackSwitch;
assert.equal(changed, true);
assert.deepEqual(demand(), [[true, true], [true, false]]);
assert.deepEqual(notifications.splice(0), [[sameStatus, 'status', 'stopped']]);

// A -> B -> A is a new registration; the earlier scan must not restore obsolete callback identity.
let abaReads = 0;
const older = { get updateMediaProperties() {
  if (++abaReads === 1) {
    window.wallpaperPropertyListener = replacement;
    window.wallpaperPropertyListener = older;
  }
  return abaReads === 4 ? function () { notifications.push(['obsolete']); } : song;
} };
window.wallpaperPropertyListener = older;
assert.equal(abaReads, 4);
assert.deepEqual(demand(), [[false, false], [true, true]]);
assert.deepEqual(notifications.splice(0), [[older, 'song', 'song']]);
window.refresh(false);
assert.deepEqual(notifications.splice(0), [], 'current callback identity is not overwritten by an earlier scan');

// A forced hello with unchanged demand must be answered by the replacement that displaced its scan.
const statusSwitch = { updateMediaStatus: status };
const statusReplacement = { updateMediaStatus: status };
let forceReads = 0;
Object.defineProperty(statusSwitch, 'updateMediaProperties', {
  get() {
    if (++forceReads === 2) window.wallpaperPropertyListener = statusReplacement;
    return null;
  }
});
window.wallpaperPropertyListener = statusSwitch;
assert.deepEqual(demand(), [[true, false]]);
notifications.length = 0;
window.__myWallpaperReportMediaDemand();
assert.equal(forceReads, 2);
assert.deepEqual(demand(), [[true, false]]);
assert.deepEqual(notifications.splice(0), [[statusReplacement, 'status', 'stopped']]);
window.refresh(false);
assert.deepEqual(demand(), [], 'settled demand remains deduplicated');

// Same-object nesting during forced hello does not consume the outer force.
let sameObjectReads = 0;
const nestedSameObject = { updateMediaStatus: status };
Object.defineProperty(nestedSameObject, 'updateMediaProperties', {
  get() {
    if (++sameObjectReads === 2) window.refresh(false);
    return null;
  }
});
window.wallpaperPropertyListener = nestedSameObject;
assert.deepEqual(demand(), []);
notifications.length = 0;
window.__myWallpaperReportMediaDemand();
assert.equal(sameObjectReads, 3);
assert.deepEqual(demand(), [[true, false]]);
assert.deepEqual(notifications.splice(0), []);

// No pre-ACK message may escape even if that force was displaced.
const beforeAck = { updateMediaStatus: status };
let redirectWithoutToken = false;
Object.defineProperty(beforeAck, 'updateMediaProperties', {
  get() {
    if (redirectWithoutToken) window.wallpaperPropertyListener = sameStatus;
    return null;
  }
});
deliveryToken = '';
window.wallpaperPropertyListener = beforeAck;
redirectWithoutToken = true;
window.__myWallpaperReportMediaDemand();
assert.deepEqual(demand(), []);
deliveryToken = 'lease-3';
window.__myWallpaperReportMediaDemand();
assert.deepEqual(messages.map(({token,active,needsMedia}) => [token,active,needsMedia]), [['lease-3', true, false]]);

// A late listener is called, not its author-visible .call member.
notifications.length = 0;
const replay = function (value) { notifications.push([this, 'own-call', value]); };
replay.call = () => notifications.push(['unexpected call trap']);
const ownCall = { updateMediaProperties: replay };
window.wallpaperPropertyListener = ownCall;
const callable = new Proxy(function (value) { notifications.push([this, 'proxy', value]); }, {
  get(fn, key, receiver) {
    if (key === 'call') throw new Error('call must not be read');
    return Reflect.get(fn, key, receiver);
  }
});
const proxyCall = { updateMediaProperties: callable };
window.wallpaperPropertyListener = proxyCall;
assert.deepEqual(notifications, [[ownCall, 'own-call', 'song'], [proxyCall, 'proxy', 'song']]);

console.log('legacy-media-demand-equivalence-pass');

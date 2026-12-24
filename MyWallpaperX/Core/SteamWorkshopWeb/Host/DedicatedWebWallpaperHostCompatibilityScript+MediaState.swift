//
//  DedicatedWebWallpaperHostCompatibilityScript+MediaState.swift
//  MyWallpaperX
//

let webCompatibilityScriptMediaState = #"""
  // The only writer of official media state: host-selected system songs. Page
  // audio/video events still control page playback, but cannot publish metadata.
  let wallpaperSystemMediaCursor = null;
  let wallpaperPendingSystemMediaState = null;
  const wallpaperInvokeMediaCallback = Reflect.apply;
  const wallpaperCompareMediaCounter = (first, second) => {
    if (first === second) return 0;
    let a = String(first), b = String(second);
    // Native UInt64 values are decimal without leading zeros. Replays or
    // authored probes that provide padding retain the original ordering.
    if (a.length > 1 && a.charCodeAt(0) === 48) a = a.replace(/^0+(?=\d)/, '');
    if (b.length > 1 && b.charCodeAt(0) === 48) b = b.replace(/^0+(?=\d)/, '');
    return a.length === b.length ? (a === b ? 0 : (a < b ? -1 : 1)) : (a.length < b.length ? -1 : 1);
  };
  const wallpaperSystemMediaChannels = [
    ['status', 'updateMediaStatus', mediaStatusListeners],
    ['properties', 'updateMediaProperties', mediaPropertiesListeners],
    ['thumbnail', 'updateMediaThumbnail', mediaThumbnailListeners],
    ['timeline', 'updateMediaTimeline', mediaTimelineListeners],
    ['playback', 'updateMediaPlayback', mediaPlaybackListeners]
  ];
  const wallpaperPublishSystemMediaState = (next) => {
    const previous = window.__myWallpaperMediaState;
    // Replace the entire session before invoking any author callback. A callback
    // inspecting another channel never sees artwork/properties from two tracks.
    window.__myWallpaperMediaIntegrationEnabled = next.status.enabled;
    window.__myWallpaperMediaState = next;
    const legacyRevision = wallpaperPropertyListenerRevision;
    // New registrations synchronously replay the current value themselves.
    // Read the append-only bounds before dispatching any changed channel.
    const listenerCounts = [
      mediaStatusListeners.length, mediaPropertiesListeners.length, mediaThumbnailListeners.length,
      mediaTimelineListeners.length, mediaPlaybackListeners.length
    ];
    for (let channel = 0; channel < wallpaperSystemMediaChannels.length; ++channel) {
      const [key, callback, listeners] = wallpaperSystemMediaChannels[channel];
      // Thumbnail objects are reused when the host omits unchanged artwork, so
      // timeline updates never scan/base64-serialize the cover on the JS thread.
      const changed = key === 'thumbnail'
        ? previous[key] !== next[key]
        : JSON.stringify(previous[key]) !== JSON.stringify(next[key]);
      if (!changed) continue;
      // A replacement already replays this snapshot through its setter.
      if (legacyRevision === wallpaperPropertyListenerRevision) {
        const legacy = window.wallpaperPropertyListener;
        try {
          if (legacy && typeof legacy[callback] === 'function') {
            // Keep both accessor reads and the original callback receiver.
            const handler = legacy[callback];
            if (legacyRevision === wallpaperPropertyListenerRevision) wallpaperInvokeMediaCallback(handler, legacy, [next[key]]);
          }
        } catch (error) {
          hostLogger?.post('media.' + key + '.error', error && error.message ? error.message : error);
        }
      }
      for (let index = 0; index < listenerCounts[channel]; ++index) {
        const listener = listeners[index];
        try { listener(next[key]); } catch (_) {}
      }
    }
  };
  window.__myWallpaperApplySystemMedia = (payload, expectedToken, expectedNonce) => {
    if (window.__myWallpaperHostFrameEndpointToken !== expectedToken
      || window.__myWallpaperHostFrameDocumentNonce !== expectedNonce) return false;
    if (!payload || !/^\d+$/.test(payload.epoch) || !/^\d+$/.test(payload.revision)
      || !/^\d+$/.test(payload.deliverySequence)) return false;
    if (wallpaperSystemMediaCursor && wallpaperSystemMediaCursor.token === expectedToken) {
      const epochOrder = wallpaperCompareMediaCounter(payload.epoch, wallpaperSystemMediaCursor.epoch);
      if (epochOrder < 0 || (epochOrder === 0
        && wallpaperCompareMediaCounter(payload.revision, wallpaperSystemMediaCursor.revision) < 0)
        || wallpaperCompareMediaCounter(payload.deliverySequence, wallpaperSystemMediaCursor.deliverySequence) <= 0) return false;
    }
    const previous = wallpaperPendingSystemMediaState || window.__myWallpaperMediaState;
    const next = Object.freeze({
      status: Object.freeze(payload.status),
      properties: Object.freeze(payload.properties),
      thumbnail: payload.thumbnail === undefined ? previous.thumbnail : Object.freeze(payload.thumbnail),
      timeline: Object.freeze(payload.timeline),
      playback: Object.freeze(payload.playback)
    });
    wallpaperSystemMediaCursor = { token: expectedToken, epoch: payload.epoch, revision: payload.revision, deliverySequence: payload.deliverySequence };
    if (window.wallpaperEngine_paused === true && next.status.enabled === true) {
      wallpaperPendingSystemMediaState = next;
    } else {
      wallpaperPendingSystemMediaState = null;
      wallpaperPublishSystemMediaState(next);
    }
    return true;
  };
  window.__myWallpaperFlushSystemMedia = () => {
    if (!wallpaperPendingSystemMediaState) return;
    const next = wallpaperPendingSystemMediaState;
    wallpaperPendingSystemMediaState = null;
    wallpaperPublishSystemMediaState(next);
  };
"""#

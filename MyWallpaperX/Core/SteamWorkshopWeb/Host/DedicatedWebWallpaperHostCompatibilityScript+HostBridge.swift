#if DEBUG
private let webPropertySkippedDiagnostic = #"""
  const myWallpaperReportSkippedProperty = function(signature, key, error) {
    try {
      const message = myWallpaperPropertyErrorMessage(error) || 'unknown error';
      const diagnostic = [signature, message].join('|');
      const reported = myWallpaperPropertyReplayState.reportedSkips ||= new Map();
      if (reported.get(key) === diagnostic) return;
      reported.set(key, diagnostic);
      hostLogger?.post('properties.skipped', `${key}: ${message}`);
    } catch (_) {}
  };
"""#
private let webAudioSpectrumDeliveryDiagnostic = #"""
    if (hostLogger && !hasLoggedAudioSpectrumDelivery && audioListeners.length > 0) {
      const peak = safeLevels.reduce((maximum, value) => Math.max(maximum, value), 0);
      const half = Math.floor(safeLevels.length / 2);
      const stereoDelta = half > 0
        ? safeLevels.slice(0, half).reduce(
            (total, value, index) => total + Math.abs(value - safeLevels[index + half]),
            0
          ) / half
        : 0;
      hostLogger?.post(
        'audio.spectrum.dispatched',
        `listeners=${audioListeners.length} bins=${safeLevels.length} peak=${peak.toFixed(4)} stereoDelta=${stereoDelta.toFixed(4)}`
      );
      firstDeliveredAudioSpectrum = safeLevels.slice();
      hasLoggedAudioSpectrumDelivery = true;
    } else if (
      hostLogger && !hasLoggedAudioSpectrumChange &&
      audioListeners.length > 0 &&
      firstDeliveredAudioSpectrum.length === safeLevels.length &&
      safeLevels.length > 0
    ) {
      const meanDelta = safeLevels.reduce(
        (total, value, index) => total + Math.abs(value - firstDeliveredAudioSpectrum[index]),
        0
      ) / safeLevels.length;
      if (meanDelta >= 0.001) {
        hostLogger?.post('audio.spectrum.changed', `meanDelta=${meanDelta.toFixed(4)}`);
        hasLoggedAudioSpectrumChange = true;
      }
    }
"""#
private let webAudioSpectrumErrorDiagnostic = #"""
        if (hostLogger && !(failedAudioListeners && failedAudioListeners.has(listener))) {
          if (!failedAudioListeners) failedAudioListeners = new WeakSet();
          failedAudioListeners.add(listener);
          hostLogger?.post('audio.listener.error', error && error.stack ? error.stack : String(error));
        }
"""#
private let webPropertyCountDiagnostic = "let appliedCount = 0; let skippedCount = 0;"
private let webPropertyAppliedDiagnostic = "appliedCount += 1;"
private let webPropertySkipDiagnostic = "skippedCount += 1; myWallpaperReportSkippedProperty(signatures.get(key), key, error);"
private let webPropertyResultDiagnostic = "return { appliedCount, skippedCount };"
private let webPropertyResultBindingDiagnostic = "const isolatedResult = "
private let webPropertyPartialDiagnostic = #"""
      if (isolatedResult.skippedCount > 0) {
        hostLogger?.post('properties.applied.partial', `applied=${isolatedResult.appliedCount} skipped=${isolatedResult.skippedCount}`);
      }
"""#
#else
private let webAudioSpectrumDeliveryDiagnostic = ""
private let webAudioSpectrumErrorDiagnostic = ""
private let webPropertySkippedDiagnostic = ""
private let webPropertyCountDiagnostic = ""
private let webPropertyAppliedDiagnostic = ""
private let webPropertySkipDiagnostic = ""
private let webPropertyResultDiagnostic = ""
private let webPropertyResultBindingDiagnostic = ""
private let webPropertyPartialDiagnostic = ""
#endif

let webCompatibilityScriptHostBridge = #"""
  window.__myWallpaperRegisterInteractiveRegions = function(payload) {
    const regionSource = String((payload && payload.source) || 'page-script');
    // 多 frame 注入下，子 frame 的登记（DOMLifecycleMutation 的 dom-auto 生成者，
    // 或页面显式调用）都以子 frame 自身视口归一化，而宿主按屏幕归一化做命中
    // 测试：两者坐标系不同，子 frame 登记一律丢弃并留诊断，避免污染屏幕级命中区域。
    if (wallpaperIsTopFrame !== true) {
      hostLogger?.post('interactive-regions.subframe-ignored', `${regionSource} frame=${document.location.href}`);
      return;
    }
    try {
      const rawRegions = Array.isArray(payload && payload.regions) ? payload.regions : [];
      const safeRegions = rawRegions.map((region, index) => {
        const raw = region || {};
        const normalizeNumber = (value, fallback) => {
          const numeric = Number(value);
          if (!Number.isFinite(numeric)) return fallback;
          return Math.max(0, Math.min(1, numeric));
        };
        const width = normalizeNumber(raw.width, 0);
        const height = normalizeNumber(raw.height, 0);
        return {
          id: String(raw.id || `region-${index + 1}`),
          x: normalizeNumber(raw.x, 0),
          y: normalizeNumber(raw.y, 0),
          width,
          height,
          allowsClick: raw.allowsClick !== false,
          allowsDrag: raw.allowsDrag === true
        };
      }).filter((region) => region.width > 0 && region.height > 0);
      const messagePayload = {
        source: regionSource,
        regions: safeRegions
      };
      try {
        window.webkit.messageHandlers.wallpaperHostInteractiveRegions.postMessage(messagePayload);
      } catch (error) {
        hostLogger?.post('interactive-regions.post.error', error && error.message ? error.message : error);
      }
      try {
        window.dispatchEvent(new CustomEvent('wallpaper-interactive-regions-registered', { detail: messagePayload }));
      } catch (_) {}
      try {
        // Keep the same complete projection as the DOM auto-registration check.
        window.__myWallpaperInteractiveRegionState.lastSignature = safeRegions.map((region) => {
          return [region.id, region.x, region.y, region.width, region.height, region.allowsClick ? 1 : 0, region.allowsDrag ? 1 : 0].join(':');
        }).join('|');
        window.__myWallpaperInteractiveRegionState.lastAutoRegisterAt = Date.now();
      } catch (_) {}
    } catch (error) {
      hostLogger?.post('interactive-regions.error', error && error.message ? error.message : error);
    }
  };
  window.__myWallpaperNormalizePropertyBag = function(properties) {
    const normalizedProperties = {};
    try {
      for (const [key, rawValue] of Object.entries(properties || {})) {
        if (rawValue && typeof rawValue === 'object' && Object.prototype.hasOwnProperty.call(rawValue, 'value')) {
          const boxedValue = Object.assign({}, rawValue);
          try {
            Object.defineProperty(boxedValue, 'valueOf', {
              configurable: true,
              enumerable: false,
              value: function() { return this.value; }
            });
            Object.defineProperty(boxedValue, 'toString', {
              configurable: true,
              enumerable: false,
              value: function() { return String(this.value); }
            });
          } catch (_) {}
          normalizedProperties[key] = boxedValue;
        } else {
          normalizedProperties[key] = rawValue;
        }
      }
      return normalizedProperties;
    } catch (_) {
      return properties || {};
    }
  };
  try {
    const arrayPrototype = Array.prototype;
    if (arrayPrototype.__mwxColorSplitPatched !== true) {
      const originalSplit = arrayPrototype.split;
      Object.defineProperty(arrayPrototype, 'split', {
        configurable: true,
        enumerable: false,
        value(separator) {
          if (this.length >= 3 && this.slice(0, 3).every((item) => Number.isFinite(Number(item)))) {
            return this.map((item) => String(item)).join(' ').split(separator);
          }
          if (typeof originalSplit === 'function') {
            return originalSplit.call(this, separator);
          }
          return String(this).split(separator);
        }
      });
      Object.defineProperty(arrayPrototype, '__mwxColorSplitPatched', {
        configurable: true,
        enumerable: false,
        value: true
      });
    }
  } catch (_) {}
  window.__myWallpaperStablePropertySignature = function(value) {
    try {
      const normalize = (input) => {
        if (Array.isArray(input)) return input.map(normalize);
        if (input && typeof input === 'object') {
          const output = {};
          const keys = Object.keys(input);
          // Common type/value and label/value pairs need only one UTF-16 comparison.
          if (keys.length > 2) {
            keys.sort();
          } else if (keys.length === 2 && keys[0] > keys[1]) {
            const first = keys[0];
            keys[0] = keys[1];
            keys[1] = first;
          }
          for (const key of keys) {
            const item = input[key];
            if (typeof item !== 'function') {
              output[key] = normalize(item);
            }
          }
          return output;
        }
        return input;
      };
      return JSON.stringify(normalize(value || {}));
    } catch (_) {
      try { return JSON.stringify(value || {}); } catch (_) { return ''; }
    }
  };
  const myWallpaperPropertyReplayState = window.__myWallpaperPropertyReplayState = window.__myWallpaperPropertyReplayState || {
    pending: null,
    applied: null,
    attempt: 0,
    timer: null,
    loadScheduled: false
  };
  const myWallpaperPropertyRetryDelays = [80, 140, 220, 340, 520, 780, 1100, 1400, 1800, 2200, 2600, 3000];
  const myWallpaperPropertyErrorMessage = function(error) {
    if (!error) return '';
    if (error && error.message) return String(error.message);
    try { return String(error); } catch (_) { return ''; }
  };
  const myWallpaperIsPropertyInitializationError = function(error) {
    const message = myWallpaperPropertyErrorMessage(error).toLowerCase();
    if (!message) return false;
    if (
      message.includes('audio.volume') ||
      message.includes('motionintervalmax') ||
      message.includes('.push') ||
      message.includes('push is not a function')
    ) {
      return false;
    }
    return message.includes('undefined is not an object') ||
      message.includes('null is not an object') ||
      message.includes('cannot read properties of undefined') ||
      message.includes('cannot read properties of null') ||
      message.includes('is undefined') ||
      message.includes('has no properties') ||
      message.includes('gl.canvas') ||
      message.includes('this.model.x');
  };
  const myWallpaperColorArrayCompatibleProperty = function(value) {
    try {
      if (!value || typeof value !== 'object' || typeof value.value !== 'string') return null;
      const components = value.value.trim().split(/\s+/).map((component) => Number(component));
      if ((components.length !== 3 && components.length !== 4) || !components.every(Number.isFinite)) return null;
      return Object.assign({}, value, { value: components });
    } catch (_) {
      return null;
    }
  };
  const myWallpaperColorArrayCompatibleBag = function(properties) {
    const compatibleProperties = {};
    const convertedKeys = [];
    for (const [key, value] of Object.entries(properties || {})) {
      const compatibleValue = value && value.type === 'color'
        ? myWallpaperColorArrayCompatibleProperty(value)
        : null;
      compatibleProperties[key] = compatibleValue || value;
      if (compatibleValue) convertedKeys.push(key);
    }
    return { properties: compatibleProperties, convertedKeys };
  };
  const myWallpaperIsColorArrayCompatibilityError = function(error) {
    const message = myWallpaperPropertyErrorMessage(error).toLowerCase();
    return message.includes('.push') || message.includes('push is not a function');
  };
  const myWallpaperInvokeUserPropertyCallback = function(listener, callback, properties) {
    let scheduledAsyncWork = false;
    const originalSetTimeout = window.setTimeout;
    const originalSetInterval = window.setInterval;
    const originalRequestAnimationFrame = window.requestAnimationFrame;
    try {
      window.setTimeout = function(...args) {
        scheduledAsyncWork = true;
        return wallpaperInvokeListener(originalSetTimeout, this, args);
      };
      window.setInterval = function(...args) {
        scheduledAsyncWork = true;
        return wallpaperInvokeListener(originalSetInterval, this, args);
      };
      if (typeof originalRequestAnimationFrame === 'function') {
        window.requestAnimationFrame = function(...args) {
          scheduledAsyncWork = true;
          return wallpaperInvokeListener(originalRequestAnimationFrame, this, args);
        };
      }
    } catch (_) {}
    try {
      wallpaperInvokeListener(callback, listener, [properties]);
      return { completed: true, scheduledAsyncWork };
    } catch (error) {
      return { completed: false, error, scheduledAsyncWork };
    } finally {
      try { window.setTimeout = originalSetTimeout; } catch (_) {}
      try { window.setInterval = originalSetInterval; } catch (_) {}
      try { window.requestAnimationFrame = originalRequestAnimationFrame; } catch (_) {}
    }
  };
  const myWallpaperSchedulePendingPropertyApply = function(delayMS) {
    try {
      if (myWallpaperPropertyReplayState.timer !== null) return;
      myWallpaperPropertyReplayState.timer = window.setTimeout(() => {
        if (!myWallpaperPropertyReplayState.pending) {
          myWallpaperPropertyReplayState.timer = null;
          return;
        }
        window.__myWallpaperRunAfterSettledFrames(() => {
          myWallpaperPropertyReplayState.timer = null;
          window.__myWallpaperDrainPendingProperties();
        });
      }, Math.max(0, Number(delayMS) || 0));
    } catch (_) {}
  };
  const myWallpaperDispatchResizeAfterPropertyError = function(reason) {
    try {
      window.__myWallpaperRunAfterSettledFrames(() => {
        try {
          window.dispatchEvent(new Event('resize'));
          hostLogger?.post('properties.resize-after-script-failure', reason || 'script error');
        } catch (error) {
          hostLogger?.post('properties.resize-after-script-failure.failed', myWallpaperPropertyErrorMessage(error) || error);
        }
      });
    } catch (_) {}
  };
  \#(webPropertySkippedDiagnostic)
  const myWallpaperApplyPropertiesIndividually = function(properties, listener, callback, signatures, canDeliver) {
    \#(webPropertyCountDiagnostic)
    for (const [key, value] of Object.entries(properties || {})) {
      const singleProperty = {};
      singleProperty[key] = value;
      if (!canDeliver()) break;
      try {
        wallpaperInvokeListener(callback, listener, [singleProperty]);
        \#(webPropertyAppliedDiagnostic)
      } catch (error) {
        const compatibleValue = myWallpaperIsColorArrayCompatibilityError(error)
          ? myWallpaperColorArrayCompatibleProperty(value)
          : null;
        if (compatibleValue) {
          if (!canDeliver()) break;
          try {
            wallpaperInvokeListener(callback, listener, [{ [key]: compatibleValue }]);
            \#(webPropertyAppliedDiagnostic)
            hostLogger?.post('properties.compat.color-array', key);
            continue;
          } catch (compatibleError) {
            error = compatibleError;
          }
        }
        \#(webPropertySkipDiagnostic)
      }
    }
    \#(webPropertyResultDiagnostic)
  };
  window.__myWallpaperDrainPendingProperties = function() {
    const state = myWallpaperPropertyReplayState;
    const snapshot = state.pending;
    if (!snapshot) return;
    const previouslyApplied = state.applied;
    try {
      // 与 replayWallpaperPropertyListenerState 同一应用门：DOMContentLoaded
      // 即放行，window.load 只作为二次重放兜底（`load` 可能因子资源挂起永不触发）。
      if (document.readyState !== 'interactive' && document.readyState !== 'complete') {
        if (state.loadScheduled !== true) {
          state.loadScheduled = true;
          const drainAfterReady = () => {
            state.loadScheduled = false;
            myWallpaperSchedulePendingPropertyApply(0);
          };
          document.addEventListener('DOMContentLoaded', drainAfterReady, { once: true });
          window.addEventListener('load', drainAfterReady, { once: true });
        }
        return;
      }
    } catch (_) {}
    const hasUserPropertyListener = window.wallpaperPropertyListener && typeof window.wallpaperPropertyListener.applyUserProperties === 'function';
    if (!hasUserPropertyListener) {
      myWallpaperSchedulePendingPropertyApply(80);
      return;
    }
    const listener = window.wallpaperPropertyListener;
    const revision = wallpaperPropertyListenerRevision;
    const callback = listener.applyUserProperties;
    // A getter may switch listeners before the callback starts. The setter
    // queues a replay for the final listener. An A→B→A getter must not starve A.
    if (state.pending !== snapshot ||
        (revision !== wallpaperPropertyListenerRevision && wallpaperPropertyListenerValue !== listener)) return;
    // A matched A → B → A getter was admitted above; later failures own this receipt only.
    const listenerRevision = wallpaperPropertyListenerRevision;
    const { signatures, properties } = snapshot;
    const previous = previouslyApplied?.listener === listener && previouslyApplied.callback === callback
      ? previouslyApplied.signatures : null;
    const changed = [];
    // Compare entries in the prepared order. Parse only changed values to
    // preserve isolation without copying the complete signature map.
    for (const entry of signatures) {
      if (previous?.get(entry[0]) !== entry[1]) changed.push(entry);
    }
    const consume = function(notify) {
      // Author code and the host's scheduling hooks can deliver a new receipt
      // before this call unwinds. It already owns the applied baseline and event.
      if (state.applied !== previouslyApplied) return false;
      state.applied = { listener, callback, signatures };
      if (state.pending === snapshot) {
        state.pending = null;
        state.attempt = 0;
      }
      if (notify) {
        const detail = window.__myWallpaperNormalizePropertyBag(properties);
        window.dispatchEvent(new CustomEvent('wallpaper-properties-applied', { detail }));
      }
      return true;
    };
    if (previous && changed.length === 0) {
      consume(false);
      return;
    }
    // The prepared comparison values also isolate nested data from author mutations.
    for (const entry of changed) {
      entry[1] = JSON.parse(entry[1])[0];
    }
    const authorProperties = window.__myWallpaperNormalizePropertyBag(Object.fromEntries(changed));
    const applyResult = myWallpaperInvokeUserPropertyCallback(listener, callback, authorProperties);
    if (applyResult.completed === true) {
      if (!consume(true)) return;
      hostLogger?.post('properties.applied', `count=${changed.length}`);
      return;
    }

    const error = applyResult.error;
    const isInitializationError = myWallpaperIsPropertyInitializationError(error);
    // Do not attribute a stale callback's retry budget to the latest receipt.
    const canDeliver = () => listenerRevision === wallpaperPropertyListenerRevision &&
      state.applied === previouslyApplied;
    if (state.pending !== snapshot || !canDeliver()) return;
    if (state.attempt === 0 && isInitializationError && applyResult.scheduledAsyncWork === true) {
      if (!consume(true)) return;
      hostLogger?.post('properties.deferred-side-effect', myWallpaperPropertyErrorMessage(error) || 'initialization error');
      return;
    }
    if (isInitializationError && state.attempt < myWallpaperPropertyRetryDelays.length) {
      const delay = myWallpaperPropertyRetryDelays[state.attempt] || 3000;
      state.attempt += 1;
      myWallpaperSchedulePendingPropertyApply(delay);
      return;
    }
    if (isInitializationError) {
      \#(webPropertyResultBindingDiagnostic)myWallpaperApplyPropertiesIndividually(
        authorProperties, listener, callback, signatures, canDeliver
      );
      if (!canDeliver() || !consume(true)) return;
      \#(webPropertyPartialDiagnostic)
      return;
    }

    let terminalError = error;
    if (myWallpaperIsColorArrayCompatibilityError(error)) {
      const compatibleBag = myWallpaperColorArrayCompatibleBag(authorProperties);
      if (!canDeliver()) return;
      const compatibleResult = myWallpaperInvokeUserPropertyCallback(listener, callback, compatibleBag.properties);
      if (!canDeliver()) return;
      for (const key of compatibleBag.convertedKeys) {
        hostLogger?.post('properties.compat.color-array', key);
      }
      if (!canDeliver() || !consume(true)) return;
      if (compatibleResult.completed === true) {
        hostLogger?.post('properties.applied.compatible', `colors=${compatibleBag.convertedKeys.length}`);
        return;
      }
      terminalError = compatibleResult.error;
    } else if (!canDeliver() || !consume(true)) {
      return;
    }
    const message = myWallpaperPropertyErrorMessage(terminalError) || terminalError;
    hostLogger?.post('properties.error', message);
    myWallpaperDispatchResizeAfterPropertyError(message);
  };
  const myWallpaperSamePropertySignatures = (current, previous) => {
    if (current.size !== previous.signatures.size) return false;
    for (const [key, value] of current) {
      if (previous.signatures.get(key) !== value) return false;
    }
    return true;
  };
  window.__myWallpaperApplyProperties = function(properties) {
    const snapshot = properties || {};
    window.__myWallpaperLastUserProperties = snapshot;
    const signatures = new Map(Object.entries(snapshot).map(([key, value]) =>
      [key, window.__myWallpaperStablePropertySignature([value])]));
    const state = myWallpaperPropertyReplayState;
    const last = state.applied;
    const listener = window.wallpaperPropertyListener;
    // A return to the applied value must still replace an unconsumed preview.
    if (!state.pending && last && last.listener === listener && last.callback === listener.applyUserProperties &&
        myWallpaperSamePropertySignatures(signatures, last)) return;
    state.pending = { properties: snapshot, signatures };
    state.attempt = 0;
    myWallpaperSchedulePendingPropertyApply(0);
  };
  let lastGeneralPropertiesDelivery;
  let deliveredGeneralPropertiesSeed = false;
  window.__myWallpaperApplyGeneralProperties = function() {
    if (window.__myWallpaperAwaitingGeneralProperties) return;
    try {
      const revision = wallpaperPropertyListenerRevision;
      const properties = latestGeneralProperties;
      const previousDelivery = lastGeneralPropertiesDelivery;
      const listener = window.wallpaperPropertyListener;
      const callback = listener && listener.applyGeneralProperties;
      if ((revision !== wallpaperPropertyListenerRevision && listener !== wallpaperPropertyListenerValue) ||
          properties !== latestGeneralProperties ||
          previousDelivery !== lastGeneralPropertiesDelivery) return;
      if (lastGeneralPropertiesDelivery?.properties === properties &&
          lastGeneralPropertiesDelivery.listener === listener &&
          lastGeneralPropertiesDelivery.callback === callback) return;
      const authorProperties = window.__myWallpaperNormalizePropertyBag(properties);
      // A settings getter or normalizer may synchronously replace the listener or delivery.
      if ((revision !== wallpaperPropertyListenerRevision && listener !== wallpaperPropertyListenerValue) ||
          properties !== latestGeneralProperties ||
          previousDelivery !== lastGeneralPropertiesDelivery) return;
      const receipt = { properties, listener, callback };
      lastGeneralPropertiesDelivery = receipt;
      if (typeof callback === 'function') {
        wallpaperInvokeListener(callback, listener, [authorProperties]);
      }
      // A synchronous author callback may already have published a newer delivery.
      if (lastGeneralPropertiesDelivery === receipt) {
        window.dispatchEvent(new CustomEvent('wallpaper-general-properties-applied', { detail: authorProperties }));
      }
    } catch (error) {
      hostLogger?.post('general-properties.error', error && error.message ? error.message : error);
    }
  };
  // A reused WKWebView can start a document with an older script seed.
  // Let the live frame hello supply the first author-visible general properties.
  window.__myWallpaperReceiveGeneralProperties = function(properties, beforeResume) {
    window.__myWallpaperAwaitingGeneralProperties = false;
    // Only a seed and its first live replacement need a content comparison.
    if (!deliveredGeneralPropertiesSeed ||
        window.__myWallpaperStablePropertySignature(latestGeneralProperties) !==
          window.__myWallpaperStablePropertySignature(properties)) {
      latestGeneralProperties = properties;
    }
    deliveredGeneralPropertiesSeed = false;
    if (beforeResume || document.readyState !== 'loading') {
      window.__myWallpaperApplyGeneralProperties();
    }
  };
  if (window.__myWallpaperAwaitingGeneralProperties) {
    document.addEventListener('DOMContentLoaded', function() {
      if (!window.__myWallpaperAwaitingGeneralProperties) {
        window.__myWallpaperApplyGeneralProperties();
        return;
      }
      const useSeed = () => {
        if (!window.__myWallpaperAwaitingGeneralProperties) return;
        window.__myWallpaperAwaitingGeneralProperties = false;
        deliveredGeneralPropertiesSeed = true;
        window.__myWallpaperApplyGeneralProperties();
      };
      // A paused document cannot run the settled-frame scheduler's page timers.
      if (window.wallpaperEngine_paused) useSeed();
      else window.__myWallpaperRunAfterSettledFrames(useSeed);
    }, { once: true });
  }
  const wallpaperReportDirectoryNotificationError = (error) => {
    try { hostLogger?.post('directory.notify.error', error && error.message ? error.message : error); } catch (_) {}
  };
  window.__myWallpaperNotifyDirectoryFilesChanged = function(propertyName, addedOrChangedFiles, removedFiles) {
    const safePropertyName = String(propertyName || '');
    const safeAddedOrChangedFiles = Array.isArray(addedOrChangedFiles) ? addedOrChangedFiles.map((value) => String(value || '')) : [];
    const safeRemovedFiles = Array.isArray(removedFiles) ? removedFiles.map((value) => String(value || '')) : [];
    try {
      const directoryState = window.__myWallpaperDirectoryState || {};
      const previousFiles = Array.isArray(directoryState[safePropertyName]) ? directoryState[safePropertyName] : [];
      const nextFiles = new Set(previousFiles.map((value) => String(value || '')));
      for (const path of safeAddedOrChangedFiles) {
        if (path) {
          nextFiles.add(path);
        }
      }
      for (const path of safeRemovedFiles) {
        nextFiles.delete(path);
      }
      directoryState[safePropertyName] = Array.from(nextFiles).sort();
      window.__myWallpaperDirectoryState = directoryState;
    } catch (_) {}
    try {
      if (
        safeAddedOrChangedFiles.length > 0 &&
        window.wallpaperPropertyListener &&
        typeof window.wallpaperPropertyListener.userDirectoryFilesAddedOrChanged === 'function'
      ) {
        window.wallpaperPropertyListener.userDirectoryFilesAddedOrChanged(
          safePropertyName,
          safeAddedOrChangedFiles
        );
      }
    } catch (error) {
      // The removal receipt and DOM event still belong to this committed batch.
      wallpaperReportDirectoryNotificationError(error);
    }
    try {
      if (
        safeRemovedFiles.length > 0 &&
        window.wallpaperPropertyListener &&
        typeof window.wallpaperPropertyListener.userDirectoryFilesRemoved === 'function'
      ) {
        window.wallpaperPropertyListener.userDirectoryFilesRemoved(
          safePropertyName,
          safeRemovedFiles
        );
      }
    } catch (error) {
      wallpaperReportDirectoryNotificationError(error);
    }
    try {
      window.dispatchEvent(new CustomEvent('wallpaper-directory-files-changed', {
        detail: {
          propertyName: safePropertyName,
          addedOrChangedFiles: safeAddedOrChangedFiles,
          removedFiles: safeRemovedFiles
        }
      }));
    } catch (error) {
      wallpaperReportDirectoryNotificationError(error);
    }
  };
  window.__myWallpaperNotifyDirectoryAccessError = function(propertyName, errorMessage) {
    const safePropertyName = String(propertyName || '');
    const safeErrorMessage = String(errorMessage || '');
    try {
      if (safeErrorMessage) {
        const directoryState = window.__myWallpaperDirectoryState || {};
        if (Object.prototype.hasOwnProperty.call(directoryState, safePropertyName)) {
          delete directoryState[safePropertyName];
          window.__myWallpaperDirectoryState = directoryState;
        }
      }
      window.dispatchEvent(new CustomEvent('wallpaper-directory-access-error', {
        detail: {
          propertyName: safePropertyName,
          errorMessage: safeErrorMessage
        }
      }));
      hostLogger?.post('directory.access', `${safePropertyName} ${safeErrorMessage || 'ok'}`.trim());
    } catch (error) {
      hostLogger?.post('directory.access.error', error && error.message ? error.message : error);
    }
  };
  // D5：宿主回包（网络响应 / 随机文件路径）已按发送 frame 定向 evaluateJavaScript
  // 送达（Lifecycle/RuntimeBridge 的回包捕获 message.frameInfo），旧的同源中继
  // 按其退役条款整体移除——每 frame 一个路由，避免重复推送/重复结算。
  window.__myWallpaperPushAudioSpectrum = function(levels) {
    const safeLevels = Array.isArray(levels)
      ? levels.map((value) => {
          const numeric = Number(value);
          return Number.isFinite(numeric) ? Math.max(0, numeric) : 0;
        })
      : [];
    \#(webAudioSpectrumDeliveryDiagnostic)
    try {
      window.dispatchEvent(new CustomEvent('wallpaper-audio-spectrum', { detail: safeLevels }));
    } catch (_) {}
    for (const listener of audioListeners) {
      try { listener(safeLevels); } catch (error) {
        \#(webAudioSpectrumErrorDiagnostic)
      }
    }
  };
  window.__myWallpaperSetGlobalVolume = function(value) {
    const volume = Math.max(0, Math.min(1, Number(value) || 0));
    window.__myWallpaperLastHostVolume = volume;
    for (const context of audioContextInstances) {
      if (context.__mwxAudioOutput) context.__mwxAudioOutput.gain.gain.value = volume;
    }
    const mediaNodes = wallpaperMediaNodes();
    for (const stream of audioStreams) mediaNodes.add(stream);
    for (const node of wallpaperActiveMediaNodes()) mediaNodes.add(node);
    for (const node of mediaNodes) {
      if (!node) continue;
      try { applyWallpaperMediaVolume(node, volume); } catch (_) {}
    }
    try {
      window.dispatchEvent(new CustomEvent('wallpaper-volume-changed', { detail: volume }));
    } catch (_) {}
    for (const listener of volumeListeners) {
      try { listener(volume); } catch (_) {}
    }
  };
  window.__myWallpaperSetPlaybackRate = function(value, overridesUnregisteredMedia = false) {
    const playbackRate = Math.max(0.25, Math.min(2, Number(value) || 1));
    window.__myWallpaperLastHostPlaybackRate = playbackRate;
    const registeredMedia = wallpaperMediaNodes();
    for (const stream of audioStreams) registeredMedia.add(stream);
    for (const node of registeredMedia) {
      if (!node) continue;
      try { applyWallpaperMediaRate(node, playbackRate); } catch (_) {}
    }
    for (const node of wallpaperActiveMediaNodes()) {
      if (registeredMedia.has(node)) continue;
      try {
        if (overridesUnregisteredMedia) applyWallpaperMediaRate(node, playbackRate);
        else refreshWallpaperMediaRate(node, node.__mwxMediaVolume);
      } catch (_) {}
    }
    try {
      window.dispatchEvent(new CustomEvent('wallpaper-playback-rate-changed', { detail: playbackRate }));
    } catch (_) {}
  };
  // 读取最近一次作者调用，包括本轮恢复通知里的 pause()，而非旧快照。
  const wallpaperShouldResumeMediaAfterHostPause = (node) => {
    return node.__myWallpaperAuthorPaused !== true && !wallpaperParsePausedMedia?.has(node);
  };
  const wallpaperMediaHasEnded = (() => {
    const ended = window.HTMLMediaElement &&
      Object.getOwnPropertyDescriptor(window.HTMLMediaElement.prototype, 'ended')?.get;
    const apply = Reflect.apply;
    const args = [];
    return ended ? (node) => {
      try { return apply(ended, node, args); } catch (_) { return false; }
    } : () => false;
  })();
  // Only the most recent synchronous delivery may settle this document pause.
  let wallpaperPauseDelivery = 0;
  window.__myWallpaperSetPaused = function(isPaused, options) {
    const paused = !!isPaused;
    const receipt = ++wallpaperPauseDelivery;
    window.__myWallpaperSetPagePaused?.(paused);
    if (wallpaperPauseDelivery !== receipt) return;
    const replayOptions = options || {};
    const shouldNotifyPage =
      !(replayOptions.initialReplay === true && paused === false && window.__myWallpaperLastNotifiedPaused !== true);
    window.wallpaperEngine_paused = paused;
    // Registration replays this value; only the earlier listeners need delivery.
    const playbackListenerCount = playbackStateListeners.length;
    if (shouldNotifyPage) {
      try {
        if (window.wallpaperPropertyListener && typeof window.wallpaperPropertyListener.setPaused === 'function') {
          window.wallpaperPropertyListener.setPaused(paused);
          if (wallpaperPauseDelivery !== receipt) return;
        }
        if (window.wallpaperPropertyListener && typeof window.wallpaperPropertyListener.setPlaybackState === 'function') {
          window.wallpaperPropertyListener.setPlaybackState(paused ? 'paused' : 'playing');
          if (wallpaperPauseDelivery !== receipt) return;
        }
        window.__myWallpaperLastNotifiedPaused = paused;
      } catch (error) {
        hostLogger?.post('pause.error', error && error.message ? error.message : error);
      }
    }
    if (wallpaperPauseDelivery !== receipt) return;
    try {
      window.dispatchEvent(new CustomEvent('wallpaper-pause-changed', { detail: paused }));
    } catch (_) {}
    // D5：宿主暂停/恢复经 frame 定向推送直达每个已注册 frame（含跨源），
    // 本 frame 的页面通知与媒体控制照常；播放脚本的 postMessage 暂停门仍由
    // 播放脚本自身负责。
    if (!shouldNotifyPage || wallpaperPauseDelivery !== receipt) return;
    for (let index = 0; index < playbackListenerCount; ++index) {
      const listener = playbackStateListeners[index];
      try { listener(paused); } catch (_) {}
      if (wallpaperPauseDelivery !== receipt) return;
    }
    // 暂停按「回合」而非每次应用区分：同一次宿主暂停可能被重复应用（种子期、
    // dom.ready、DCL/load 重放、applyPausedState），而宿主自己的 suspend() 生效
    // 之后再应用会观测到 suspended。若按当前观测状态重写快照，宿主挂起会被
    // 误判为作者挂起，恢复时永不 resume()。
    const hostPauseRoundAdvanced = window.__myWallpaperHostPauseApplied !== paused;
    window.__myWallpaperHostPauseApplied = paused;
    for (const context of audioContextInstances) {
      try {
        const contextState = String(context && context.state ? context.state : '').toLowerCase();
        if (wallpaperPauseDelivery !== receipt) return;
        if (contextState === 'closed') continue;
        if (paused) {
          // 暂停前快照只在本回合的第一次应用时写：作者/页面自己挂起的上下文
          // （state 已是 suspended）在恢复时不再被强制 resume()。
          if (hostPauseRoundAdvanced) {
            context.__myWallpaperResumeAudioContextAfterHostPause = contextState !== 'suspended';
          }
          if (typeof context.suspend === 'function' && contextState !== 'suspended') {
            context.suspend().catch((error) => {
              hostLogger?.post('audio.suspend.error', error && error.message ? error.message : error);
            });
          }
        } else if (typeof context.resume === 'function' && contextState !== 'running') {
          if (context.__myWallpaperResumeAudioContextAfterHostPause === false) {
            hostLogger?.post('audio.resume.skipped', `state=${contextState || 'unknown'}`);
            continue;
          }
          context.resume().catch((error) => {
            hostLogger?.post('audio.resume.error', error && error.message ? error.message : error);
          });
        }
      } catch (error) {
        hostLogger?.post('audio.context-state.error', error && error.message ? error.message : error);
      }
      if (wallpaperPauseDelivery !== receipt) return;
    }
    const mediaNodes = new Set(document.querySelectorAll('audio,video'));
    for (const stream of audioStreams) mediaNodes.add(stream);
    if (wallpaperPauseDelivery !== receipt) return;
    for (const node of mediaNodes) {
      if (!node) continue;
      try {
        if (paused) {
          // 兼容层自己的 pause() 走原始方法，避免把宿主暂停记成作者暂停。
          const originalPause = window.__mwxOriginalMediaPause;
          if (typeof originalPause === 'function') {
            originalPause.call(node);
          } else {
            node.pause();
          }
        } else if (typeof node.play === 'function') {
          if (wallpaperShouldResumeMediaAfterHostPause(node) !== true) {
            // 原生媒体门会按挂起前的播放态恢复已播放过的节点，显式作者暂停
            // 必须在门之后重新落下，不能只依赖跳过这里的 play()。
            const originalPause = window.__mwxOriginalMediaPause;
            if (typeof originalPause === 'function') {
              originalPause.call(node);
            } else {
              node.pause();
            }
            const pausedSource = String(node.currentSrc || node.src || '').trim();
            hostLogger?.post('media.resume.skipped', `author paused ${pausedSource}`.trim());
            if (wallpaperPauseDelivery !== receipt) return;
            continue;
          }
          const resolvedSource = String(node.currentSrc || node.src || '').trim();
          if (!resolvedSource) {
            continue;
          }
          // The HTML play algorithm rewinds completed media. A host resume
          // is not a new playback request for a resource that already ended.
          if (wallpaperMediaHasEnded(node)) continue;
          const playResult = node.play();
          const wrappedPlayResult = typeof window.__myWallpaperWrapMediaPlayPromise === 'function'
            ? window.__myWallpaperWrapMediaPlayPromise(playResult, node)
            : playResult;
          if (wrappedPlayResult && typeof wrappedPlayResult.catch === 'function') {
            wrappedPlayResult.catch((error) => {
              hostLogger?.post('media.play.error', error && error.message ? error.message : error);
            });
          }
        }
      } catch (error) {
        hostLogger?.post('media.control.error', error && error.message ? error.message : error);
      }
      if (wallpaperPauseDelivery !== receipt) return;
    }
    if (!paused && typeof window.__myWallpaperFlushSystemMedia === 'function') {
      window.__myWallpaperFlushSystemMedia();
    }
  };
  window.__myWallpaperApplyInitialPausedState = function(isPaused) {
    window.__myWallpaperSetPaused(!!isPaused, { initialReplay: true });
  };
  try {
    window.__myWallpaperSetGlobalVolume(window.__myWallpaperInitialVolume);
    window.__myWallpaperSetPlaybackRate(window.__myWallpaperInitialPlaybackRate);
    window.__myWallpaperApplyInitialPausedState(!!window.__myWallpaperInitialPaused);
    window.__myWallpaperNotifyPluginLoaded('led');
    window.__myWallpaperNotifyPluginLoaded('rgb');
  } catch (error) {
    hostLogger?.post('bootstrap.seed.error', error && error.message ? error.message : error);
  }
})();
"""#

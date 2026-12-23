//
//  DedicatedWebWallpaperHostCompatibilityScript+BootstrapResourceRewriting.swift
//  MyWallpaperX
//

let webCompatibilityScriptBootstrapResourceRewriting = #"""
  const wallpaperHasAssignedMediaProvider = (() => {
    const prototype = window.HTMLMediaElement?.prototype;
    const getProvider = prototype && Object.getOwnPropertyDescriptor(prototype, 'srcObject')?.get;
    const apply = Reflect.apply;
    return (node) => {
      try { return typeof getProvider === 'function' && apply(getProvider, node, []) != null; }
      catch (_) { return false; }
    };
  })();

  window.__myWallpaperRewriteLocalFileURL = function(rawValue) {
    if (rawValue === null || rawValue === undefined) return '';
    const value = String(rawValue).trim();
    if (!value) return '';
    if (value.startsWith('mwx-local://')) return value;
    if (value.startsWith('/') && !value.startsWith('//')) {
      const normalizedPath = value.replace(/\/+/g, '/');
      if (/^\/(Users|Volumes|private|tmp|var)\//.test(normalizedPath)) {
        const segments = normalizedPath
          .split('/')
          .filter(Boolean)
          .map((segment) => encodeURIComponent(segment));
        return `mwx-local://wallpaper/__absolute__/${segments.join('/')}`;
      }
    }
    if (!value.includes(':///') || !value.toLowerCase().startsWith('file:///')) return value;
    try {
      const parsed = new URL(value);
      const decodedPath = decodeURIComponent(parsed.pathname || '');
      const normalizedPath = decodedPath.startsWith('/') ? decodedPath : `/${decodedPath}`;
      const segments = normalizedPath
        .split('/')
        .filter(Boolean)
        .map((segment) => encodeURIComponent(segment));
      return `mwx-local://wallpaper/__absolute__/${segments.join('/')}`;
    } catch (_) {
      return value;
    }
  };
  const myWallpaperIsMediaOrSourceElement = (node) => {
    if (!node) return false;
    try {
      const tagName = String(node.tagName || '').toLowerCase();
      if (tagName === 'audio' || tagName === 'video' || tagName === 'source') return true;
    } catch (_) {}
    try {
      if (typeof HTMLMediaElement !== 'undefined' && node instanceof HTMLMediaElement) return true;
    } catch (_) {}
    try {
      if (typeof HTMLSourceElement !== 'undefined' && node instanceof HTMLSourceElement) return true;
    } catch (_) {}
    return false;
  };
  window.__myWallpaperIsInvalidMediaSourceValue = function(rawValue) {
    return rawValue === null || rawValue === undefined || String(rawValue).trim() === '';
  };
  const myWallpaperClearInvalidMediaSource = (node, attributeName, rawValue, automatic = false) => {
    try {
      const normalizedAttributeName = String(attributeName || 'src');
      if (typeof node.removeAttribute === 'function') {
        node.removeAttribute(normalizedAttributeName);
      }
      try { node.__mwxInvalidMediaSource = String(rawValue || ''); } catch (_) {}
      try {
        if (typeof HTMLMediaElement !== 'undefined' && node instanceof HTMLMediaElement
          && (!automatic || !wallpaperHasAssignedMediaProvider(node)) && typeof node.load === 'function') {
          node.load();
        }
      } catch (_) {}
      try {
        const parent = node.parentElement;
        if (
          parent &&
          typeof HTMLMediaElement !== 'undefined' &&
          parent instanceof HTMLMediaElement &&
          (!automatic || !wallpaperHasAssignedMediaProvider(parent)) &&
          typeof parent.load === 'function'
        ) {
          parent.load();
        }
      } catch (_) {}
      try {
        const tagName = String(node.tagName || 'media').toLowerCase();
        hostLogger?.post('resource.sanitized', `${tagName}.${normalizedAttributeName} skipped invalid media source ${String(rawValue || '')}`);
      } catch (_) {}
    } catch (_) {}
  };
  const myWallpaperMediaSourceDidChange = (node) => {
    try {
      delete node.__mwxMissingSource;
      const parent = node.parentElement;
      if (String(node.tagName || '').toLowerCase() === 'source'
        && parent instanceof HTMLMediaElement) delete parent.__mwxMissingSource;
    } catch (_) {}
  };
  const hasLocalStyleURL = (value) => {
    // Ordinary colors and animated styles can't acquire :/// by lowercasing.
    if (typeof value === 'string' && (value.length < 'file:///'.length || !value.includes(':///'))) return false;
    return value.toLowerCase().includes('file:///');
  };
  const rewriteStyleValue = (value) => {
    const normalized = String(value || '');
    if (!normalized || hasLocalStyleURL(normalized) === false) {
      return normalized;
    }
    const rewrittenURLFunctions = normalized.replace(
      /url\(\s*(?:(["'])(.*?)\1|([^)]*))\s*\)/gi,
      (match, quote, quotedValue, unquotedValue) => {
        const rawURL = String(quotedValue !== undefined ? quotedValue : unquotedValue || '').trim();
        if (rawURL.toLowerCase().startsWith('file:///') === false) return match;
        const rewritten = window.__myWallpaperRewriteLocalFileURL(rawURL);
        if (!rewritten) return 'none';
        const outputQuote = quote || '"';
        return `url(${outputQuote}${rewritten}${outputQuote})`;
      }
    );
    return rewrittenURLFunctions.replace(
      /file:\/\/\/[^\s"'()]+/gi,
      (match) => window.__myWallpaperRewriteLocalFileURL(match)
    );
  };
  const patchURLBackedProperty = (prototype, propertyName) => {
    if (!prototype) return;
    try {
      const descriptor = Object.getOwnPropertyDescriptor(prototype, propertyName);
      if (!descriptor || typeof descriptor.set !== 'function' || prototype[`__mwxPatched_${propertyName}`]) return;
      Object.defineProperty(prototype, propertyName, {
        configurable: true,
        enumerable: descriptor.enumerable === true,
        get: descriptor.get ? function() { return descriptor.get.call(this); } : undefined,
        set: function(value) {
          if (
            propertyName === 'src' &&
            myWallpaperIsMediaOrSourceElement(this) &&
            window.__myWallpaperIsInvalidMediaSourceValue(value)
          ) {
            myWallpaperClearInvalidMediaSource(this, propertyName, value);
            return;
          }
          descriptor.set.call(this, window.__myWallpaperRewriteLocalFileURL(value));
          if (propertyName === 'src' && myWallpaperIsMediaOrSourceElement(this)) {
            myWallpaperMediaSourceDidChange(this);
          }
        }
      });
      prototype[`__mwxPatched_${propertyName}`] = true;
    } catch (_) {}
  };
  const patchStyleProperty = (propertyName) => {
    try {
      const prototype = window.CSSStyleDeclaration && window.CSSStyleDeclaration.prototype;
      if (!prototype) return;
      if (prototype[`__mwxPatched_${propertyName}`]) return;
      let descriptorOwner = prototype;
      let descriptor = null;
      while (descriptorOwner && !descriptor) {
        descriptor = Object.getOwnPropertyDescriptor(descriptorOwner, propertyName);
        descriptorOwner = Object.getPrototypeOf(descriptorOwner);
      }
      const cssPropertyName = propertyName.replace(/[A-Z]/g, (match) => `-${match.toLowerCase()}`);
      const originalGetPropertyValue = prototype.getPropertyValue;
      const originalSetProperty = prototype.setProperty;
      Object.defineProperty(prototype, propertyName, {
        configurable: true,
        enumerable: descriptor ? descriptor.enumerable === true : true,
        get: descriptor && typeof descriptor.get === 'function'
          ? function() { return descriptor.get.call(this); }
          : function() {
              return typeof originalGetPropertyValue === 'function'
                ? originalGetPropertyValue.call(this, cssPropertyName)
                : '';
            },
        set: function(value) {
          const rewritten = rewriteStyleValue(value);
          if (descriptor && typeof descriptor.set === 'function') {
            descriptor.set.call(this, rewritten);
            return;
          }
          if (typeof originalSetProperty === 'function') {
            originalSetProperty.call(this, cssPropertyName, rewritten, '');
          }
        }
      });
      prototype[`__mwxPatched_${propertyName}`] = true;
    } catch (_) {}
  };
  patchURLBackedProperty(window.HTMLImageElement && window.HTMLImageElement.prototype, 'src');
  patchURLBackedProperty(window.HTMLMediaElement && window.HTMLMediaElement.prototype, 'src');
  patchURLBackedProperty(window.HTMLSourceElement && window.HTMLSourceElement.prototype, 'src');
  patchURLBackedProperty(window.HTMLAnchorElement && window.HTMLAnchorElement.prototype, 'href');
  patchURLBackedProperty(window.HTMLLinkElement && window.HTMLLinkElement.prototype, 'href');
  patchURLBackedProperty(window.HTMLVideoElement && window.HTMLVideoElement.prototype, 'poster');
  patchStyleProperty('background');
  patchStyleProperty('backgroundImage');
  try {
    const originalSetAttribute = Element.prototype.setAttribute;
    if (typeof originalSetAttribute === 'function' && Element.prototype.__mwxSetAttributePatched !== true) {
      Element.prototype.setAttribute = function(name, value) {
        const normalizedName = String(name || '').toLowerCase();
        if (
          normalizedName === 'src' &&
          myWallpaperIsMediaOrSourceElement(this) &&
          window.__myWallpaperIsInvalidMediaSourceValue(value)
        ) {
          myWallpaperClearInvalidMediaSource(this, normalizedName, value);
          return;
        }
        if (['src', 'href', 'poster'].includes(normalizedName)) {
          const result = originalSetAttribute.call(this, name, window.__myWallpaperRewriteLocalFileURL(value));
          if (normalizedName === 'src' && myWallpaperIsMediaOrSourceElement(this)) {
            myWallpaperMediaSourceDidChange(this);
          }
          return result;
        }
        if (normalizedName === 'style') {
          return originalSetAttribute.call(this, name, rewriteStyleValue(value));
        }
        return originalSetAttribute.call(this, name, value);
      };
      Element.prototype.__mwxSetAttributePatched = true;
    }
    if (typeof MutationObserver === 'function' && window.__mwxInlineStyleURLObserverInstalled !== true) {
      const rewriteInlineStyleURLs = (node) => {
        if (!node || typeof node.getAttribute !== 'function') return;
        const currentStyle = node.getAttribute('style');
        if (!currentStyle || hasLocalStyleURL(currentStyle) === false) return;
        const rewrittenStyle = rewriteStyleValue(currentStyle);
        if (rewrittenStyle !== currentStyle) {
          originalSetAttribute.call(node, 'style', rewrittenStyle);
        }
      };
      const styleObserver = new MutationObserver((records) => {
        records.forEach((record) => rewriteInlineStyleURLs(record.target));
      });
      styleObserver.observe(document, {
        attributes: true,
        attributeFilter: ['style'],
        subtree: true
      });
      window.__mwxInlineStyleURLObserverInstalled = true;
    }
  } catch (_) {}
  try {
    const sanitizePlaceholderMediaSources = () => {
      const nodes = Array.from(document.querySelectorAll('audio,video,source,link'));
      nodes.forEach((node) => {
        try {
          const attributesToNormalize = [];
          if (typeof node.getAttribute === 'function') {
            if (node.hasAttribute && node.hasAttribute('src')) {
              attributesToNormalize.push('src');
            }
            if (node.hasAttribute && node.hasAttribute('poster')) {
              attributesToNormalize.push('poster');
            }
          }
          attributesToNormalize.forEach((attributeName) => {
            const current = node.getAttribute(attributeName);
            if (current == null) return;
            if (
              attributeName === 'src' &&
              myWallpaperIsMediaOrSourceElement(node) &&
              window.__myWallpaperIsInvalidMediaSourceValue(current)
            ) {
              // Removing an empty URL need not restart an assigned media object.
              myWallpaperClearInvalidMediaSource(node, attributeName, current, true);
              return;
            }
            const rewritten = window.__myWallpaperRewriteLocalFileURL(current);
            if (rewritten === current) return;
            if (!rewritten) {
              node.removeAttribute(attributeName);
              return;
            }
            if (typeof node.setAttribute === 'function') {
              node.setAttribute(attributeName, rewritten);
            }
          });
        } catch (_) {}
      });
    };
    sanitizePlaceholderMediaSources();
    document.addEventListener('DOMContentLoaded', sanitizePlaceholderMediaSources, { once: true });
  } catch (_) {}
  try {
    const prototype = window.CSSStyleDeclaration && window.CSSStyleDeclaration.prototype;
    const originalSetProperty = prototype && prototype.setProperty;
    if (typeof originalSetProperty === 'function' && prototype.__mwxSetPropertyPatched !== true) {
      prototype.setProperty = function(name, value, priority) {
        return originalSetProperty.call(this, name, rewriteStyleValue(value), priority);
      };
      prototype.__mwxSetPropertyPatched = true;
    }
  } catch (_) {}
  const normalizeLegacyBodyBackgrounds = () => {
    try {
      if (!document.body || !document.body.style) return;
      const currentBackground = String(document.body.style.background || '');
      const currentBackgroundImage = String(document.body.style.backgroundImage || '');
      const normalizedBackground = rewriteStyleValue(currentBackground);
      const normalizedBackgroundImage = rewriteStyleValue(currentBackgroundImage);
      if (normalizedBackground !== currentBackground) {
        document.body.style.background = normalizedBackground;
      }
      if (normalizedBackgroundImage !== currentBackgroundImage) {
        document.body.style.backgroundImage = normalizedBackgroundImage;
      }
    } catch (_) {}
  };
  const installLegacyBackgroundFunctionWrappers = () => {
    try {
      const wrapNamedFunction = (name) => {
        const original = window[name];
        if (typeof original !== 'function' || original.__mwxBackgroundWrapped) {
          return;
        }
        const wrapped = function(...args) {
          const result = original.apply(this, args);
          normalizeLegacyBodyBackgrounds();
          return result;
        };
        wrapped.__mwxBackgroundWrapped = true;
        window[name] = wrapped;
      };
      wrapNamedFunction('shouldShow');
      wrapNamedFunction('changeBackground');
      wrapNamedFunction('TransitionSwith');
    } catch (_) {}
  };
  installLegacyBackgroundFunctionWrappers();
  try { window.addEventListener('DOMContentLoaded', installLegacyBackgroundFunctionWrappers, { once: true }); } catch (_) {}
  try { window.addEventListener('load', installLegacyBackgroundFunctionWrappers, { once: true }); } catch (_) {}
  try { setTimeout(installLegacyBackgroundFunctionWrappers, 0); } catch (_) {}
  try { setTimeout(installLegacyBackgroundFunctionWrappers, 250); } catch (_) {}
  const pendingRandomFiles = new Map();
  let randomFileRequestCounter = 0;
  const finishRandomFile = (requestID, value) => {
    const pending = pendingRandomFiles.get(requestID);
    if (!pending) return;
    // Retire first: author code can throw, re-enter this bridge or start a new request.
    pendingRandomFiles.delete(requestID);
    const { callback, timeoutID } = pending;
    if (timeoutID !== undefined) {
      try { window.clearTimeout(timeoutID); } catch (_) {}
    }
    try { callback(String(value || '')); } catch (_) {}
  };
  window.__myWallpaperResolveRandomFile = function(requestID, value) {
    try { finishRandomFile(String(requestID), value); } catch (_) {}
  };
  window.wallpaperRequestRandomFileForProperty = function(propertyName, callback) {
    let requestID;
    try {
      requestID = `req_${Date.now()}_${Math.random().toString(36).slice(2)}_${++randomFileRequestCounter}`;
      if (typeof callback === 'function') {
        const pending = { callback, timeoutID: undefined };
        pendingRandomFiles.set(requestID, pending);
        pending.timeoutID = window.setTimeout(() => finishRandomFile(requestID, ''), randomFileRequestTimeoutMS);
      }
      // D5 replies target the originating frame. Children wait for endpoint acknowledgement.
      const reachable = wallpaperHostReplyReachable() === true;
      if (!reachable) {
        hostLogger?.post('host-reply.unsupported', `randomFile ${String(propertyName || 'unknown')}`);
      }
      const handler = reachable
        ? window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.wallpaperHostRandomFile
        : null;
      if (handler && typeof handler.postMessage === 'function') {
        handler.postMessage({ requestID, propertyName: String(propertyName || '') });
      } else {
        finishRandomFile(requestID, '');
      }
      hostLogger?.post('runtime.randomFile', String(propertyName || 'unknown'));
    } catch (_) {
      if (requestID !== undefined) finishRandomFile(requestID, '');
      else if (typeof callback === 'function') {
        try { callback(''); } catch (_) {}
      }
    }
  };
  const updateCursorState = (event) => {
    try {
      const width = Math.max(window.innerWidth || 0, 1);
      const height = Math.max(window.innerHeight || 0, 1);
      const x = Number(event && typeof event.clientX === 'number' ? event.clientX : 0);
      const y = Number(event && typeof event.clientY === 'number' ? event.clientY : 0);
      window.wallpaperEngine_cursor = {
        x,
        y,
        normalizedX: x / width,
        normalizedY: y / height,
        buttons: Number(event && typeof event.buttons === 'number' ? event.buttons : 0)
      };
      window.wallpaperEngine_mouseover = true;
    } catch (_) {}
  };
"""#

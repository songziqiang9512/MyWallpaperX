//
//  DedicatedWebWallpaperHostCompatibilityScript+MediaObservers.swift
//  MyWallpaperX
//

// Media state logging has no Release message-handler consumer. Keep its JS
// source and event listeners out of that script; DEBUG uses this one observer.
#if DEBUG
private let webCompatibilityScriptMediaDiagnosticState = #"""
    let loggedFirstMediaNode = false;
    let loggedFirstVideoCanPlay = false;
    const mediaStateSummary = (node) => {
      const source = node.currentSrc || node.src || 'inline-media';
      const parts = [source];
      try { parts.push(`tag=${(node.tagName || 'media').toLowerCase()}`); } catch (_) {}
      try { parts.push(`readyState=${Number(node.readyState || 0)}`); } catch (_) {}
      try { parts.push(`networkState=${Number(node.networkState || 0)}`); } catch (_) {}
      try { parts.push(`paused=${node.paused ? 'true' : 'false'}`); } catch (_) {}
      try { parts.push(`ended=${node.ended ? 'true' : 'false'}`); } catch (_) {}
      try { parts.push(`muted=${node.muted ? 'true' : 'false'}`); } catch (_) {}
      try { parts.push(`currentTime=${Number(node.currentTime || 0).toFixed(3)}`); } catch (_) {}
      try { parts.push(`duration=${Number(node.duration || 0).toFixed(3)}`); } catch (_) {}
      try {
        if (typeof node.videoWidth === 'number' && typeof node.videoHeight === 'number') {
          parts.push(`videoSize=${node.videoWidth}x${node.videoHeight}`);
        }
      } catch (_) {}
      try {
        const rect = node.getBoundingClientRect();
        parts.push(`rect=${Math.round(rect.width)}x${Math.round(rect.height)}`);
      } catch (_) {}
      try { parts.push(`visibility=${document.visibilityState || 'unknown'}`); } catch (_) {}
      return parts.join(' ');
    };
    const postMediaState = (type, node) => hostLogger?.post(type, mediaStateSummary(node));
"""#
private let webCompatibilityScriptMediaDiagnosticListeners = #"""
      if (!hostLogger) return;
      if (!loggedFirstMediaNode) {
        loggedFirstMediaNode = true;
        hostLogger?.post('first-media-node-found', mediaStateSummary(node));
      }
      postMediaState('media.initial', node);
      node.addEventListener('error', () => {
        const error = node.error;
        const details = error ? `code=${error.code}` : 'unknown';
        hostLogger?.post('media.error', `${mediaStateSummary(node)} ${details}`.trim());
      });
      node.addEventListener('stalled', () => {
        postMediaState('media.stalled', node);
      });
      node.addEventListener('suspend', () => {
        postMediaState('media.suspend', node);
      });
      node.addEventListener('waiting', () => {
        postMediaState('media.waiting', node);
      });
      node.addEventListener('playing', () => {
        postMediaState('media.playing', node);
      });
      node.addEventListener('pause', () => {
        postMediaState('media.pause', node);
      });
      node.addEventListener('loadedmetadata', () => {
        postMediaState('media.loadedmetadata', node);
      });
      node.addEventListener('loadeddata', () => {
        postMediaState('media.loadeddata', node);
      });
      node.addEventListener('canplay', () => {
        if (!loggedFirstVideoCanPlay && String(node.tagName || '').toLowerCase() === 'video') {
          loggedFirstVideoCanPlay = true;
          hostLogger?.post('first-video-canplay', mediaStateSummary(node));
        }
        postMediaState('media.canplay', node);
      });
      node.addEventListener('canplaythrough', () => {
        postMediaState('media.canplaythrough', node);
      });
      node.addEventListener('ended', () => {
        postMediaState('media.ended', node);
      });
      node.addEventListener('emptied', () => {
        postMediaState('media.emptied', node);
      });
"""#
#else
private let webCompatibilityScriptMediaDiagnosticState = ""
private let webCompatibilityScriptMediaDiagnosticListeners = ""
#endif

let webCompatibilityScriptMediaObservers = #"""
  // document-start 顶层补丁区：attachShadow 包装器（F01）与
  // addEventListener/removeEventListener DOMContentLoaded 同一性补丁（F40）
  // 必须在 DCL 回调之外、页面解析期之前安装，才能覆盖解析期注册的监听器与
  // 解析期创建的 shadow root。两者的具体实现（installWallpaperShadowObserver、
  // wallpaperEnsureOptionalSliderControls）声明在下方 DCL 回调作用域内，这里
  // 经 window 级 holder（__mwxInstallWallpaperShadowObserver /
  // __mwxEnsureOptionalSliderControls）惰性桥接：包装器只读 window 属性，
  // 不直接引用回调作用域标识符，避免解析期调用命中 TDZ/未定义。
  let wallpaperPendingShadowRoots;
  try {
    const originalAttachShadow = window.Element && window.Element.prototype &&
      typeof window.Element.prototype.attachShadow === 'function'
      ? window.Element.prototype.attachShadow
      : null;
    if (originalAttachShadow && window.Element.prototype.__mwxAttachShadowWrapped !== true) {
      window.Element.prototype.attachShadow = function(init) {
        const shadowRoot = originalAttachShadow.call(this, init);
        try {
          if (typeof window.__mwxInstallWallpaperShadowObserver === 'function') {
            window.__mwxInstallWallpaperShadowObserver(shadowRoot);
          } else if (wallpaperPendingShadowRoots !== null) {
            (wallpaperPendingShadowRoots ??= []).push(new WeakRef(shadowRoot));
          }
        } catch (_) {}
        return shadowRoot;
      };
      window.Element.prototype.__mwxAttachShadowWrapped = true;
    }
  } catch (_) {}
  try {
    const originalAddEventListener = EventTarget.prototype.addEventListener;
    const originalRemoveEventListener = EventTarget.prototype.removeEventListener;
    if (
      typeof originalAddEventListener === 'function' &&
      typeof originalRemoveEventListener === 'function' &&
      EventTarget.prototype.__mwxDOMReadyGuardPatched !== true
    ) {
      const nativeApply = Reflect.apply;
      const domReadyWrappedListeners = new WeakMap();
      const wrapDOMContentLoadedListener = (listener) => {
        const existingWrappedListener = domReadyWrappedListeners.get(listener);
        if (existingWrappedListener) return existingWrappedListener;
        const wrappedListener = function(event) {
          try {
            if (
              window.__mwxEnsureOptionalSliderControls &&
              typeof window.__mwxEnsureOptionalSliderControls.install === 'function'
            ) {
              window.__mwxEnsureOptionalSliderControls.install(document);
            }
          } catch (_) {}
          return nativeApply(listener, this, [event]);
        };
        domReadyWrappedListeners.set(listener, wrappedListener);
        return wrappedListener;
      };
      // Do not pre-convert calls the platform already owns, including invalid
      // receivers/arity. For eligible calls convert exactly once with the
      // same hint as Web IDL; unlike String(Symbol()), this rejects Symbols.
      EventTarget.prototype.addEventListener = function(type, listener, options) {
        if (arguments.length < 2 || !(this === document || this === window) || typeof listener !== 'function') {
          return nativeApply(originalAddEventListener, this, arguments);
        }
        type = typeof type === 'string' ? type : `${type}`;
        if (type === 'DOMContentLoaded') {
          return originalAddEventListener.call(this, type, wrapDOMContentLoadedListener(listener), options);
        }
        return originalAddEventListener.call(this, type, listener, options);
      };
      EventTarget.prototype.removeEventListener = function(type, listener, options) {
        if (arguments.length < 2 || !(this === document || this === window) || typeof listener !== 'function') {
          return nativeApply(originalRemoveEventListener, this, arguments);
        }
        type = typeof type === 'string' ? type : `${type}`;
        if (type === 'DOMContentLoaded') {
          const wrappedListener = domReadyWrappedListeners.get(listener);
          if (wrappedListener) {
            return originalRemoveEventListener.call(this, type, wrappedListener, options);
          }
        }
        return originalRemoveEventListener.call(this, type, listener, options);
      };
      EventTarget.prototype.__mwxDOMReadyGuardPatched = true;
    }
  } catch (_) {}
  document.addEventListener('DOMContentLoaded', () => {
    // 本脚本按 frame 注入：就绪信号是宿主屏幕级状态机（applyCompatibilityState、
    // markScreenReady）的触发条件，只由顶层 frame 发出。
    if (wallpaperIsTopFrame === true) {
      try { window.webkit.messageHandlers.wallpaperHostReady.postMessage({}); } catch (_) {}
      hostLogger?.post('dom.ready', document.location.href);
    }
    try {
      // Complete the host defaults without replacing dimensions chosen by the author.
      const fillDefaultSize = (style) => {
        if (!style.width) style.width = '100%';
        if (!style.height) style.height = '100%';
      };
      fillDefaultSize(document.documentElement.style);
      if (document.body) fillDefaultSize(document.body.style);
    } catch (_) {}
    const registeredMediaNodes = new WeakSet();
    \#(webCompatibilityScriptMediaDiagnosticState)
    wallpaperMediaObserversReady = true;
    // 作者意图记录：页面自己调用 play()/pause() 才改写 __myWallpaperAuthorPaused。
    // 宿主暂停走 WebKit 原生媒体门（setAllMediaPlaybackSuspended）与兼容层的
    // 原始方法调用，都不经过这两个包装器，因此不会被误记为作者暂停。
    if (typeof HTMLMediaElement !== 'undefined' && typeof HTMLMediaElement.prototype.play === 'function') {
      const _originalPlay = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function() {
        wallpaperParsePausedMedia?.delete(this);
        try { this.__myWallpaperAuthorPaused = false; } catch (_) {}
        prepareWallpaperMediaPlayback(this);
        return _originalPlay.apply(this, arguments);
      };
    }
    // 原始 pause 交给 window 保存：宿主暂停分支必须绕过本包装器调用它，
    // 否则兼容层自己的暂停会被记成作者暂停，恢复时被错误地跳过播放。
    if (typeof HTMLMediaElement !== 'undefined' && typeof HTMLMediaElement.prototype.pause === 'function') {
      const mediaPause = HTMLMediaElement.prototype.pause;
      const _originalPause = mediaPause === wallpaperEarlyMediaPause ? wallpaperNativeMediaPause : mediaPause;
      window.__mwxOriginalMediaPause = _originalPause;
      HTMLMediaElement.prototype.pause = function() {
        try { this.__myWallpaperAuthorPaused = true; } catch (_) {}
        return _originalPause.apply(this, arguments);
      };
    }
    const attachWallpaperMediaNode = (node) => {
      if (!node || registeredMediaNodes.has(node)) return;
      registeredMediaNodes.add(node);
      try {
        applyWallpaperMediaVolume(node, wallpaperHostVolume());
        if (!node.paused) prepareWallpaperMediaPlayback(node);
      } catch (_) {}
      try {
        const record = node.__mwxMediaVolume;
        if (record) refreshWallpaperMediaRate(node, record);
      } catch (_) {}
      \#(webCompatibilityScriptMediaDiagnosticListeners)
    };
    const attachWallpaperMediaNodesFromRoot = (rootNode) => {
      if (!rootNode) return;
      const rootType = rootNode.nodeType;
      if (rootType === Node.DOCUMENT_FRAGMENT_NODE || rootType === Node.DOCUMENT_NODE) {
        if (rootNode.querySelectorAll) {
          rootNode.querySelectorAll('audio,video').forEach(attachWallpaperMediaNode);
          rootNode.querySelectorAll('iframe').forEach((element) => {
            try {
              const frameDocument = element.contentDocument;
              if (frameDocument) {
                attachWallpaperMediaNodesFromRoot(frameDocument);
              }
            } catch (_) {}
          });
        }
        return;
      }
      if (rootType !== Node.ELEMENT_NODE) return;
      if (rootNode.matches && rootNode.matches('audio,video')) {
        attachWallpaperMediaNode(rootNode);
      }
      if (rootNode.shadowRoot) {
        attachWallpaperMediaNodesFromRoot(rootNode.shadowRoot);
      }
      if (rootNode.tagName && String(rootNode.tagName).toLowerCase() === 'iframe') {
        try {
          const frameDocument = rootNode.contentDocument;
          if (frameDocument) {
            attachWallpaperMediaNodesFromRoot(frameDocument);
          }
        } catch (_) {}
      }
      if (rootNode.querySelectorAll) {
        rootNode.querySelectorAll('audio,video').forEach(attachWallpaperMediaNode);
        rootNode.querySelectorAll('iframe').forEach((element) => {
          try {
            const frameDocument = element.contentDocument;
            if (frameDocument) {
              attachWallpaperMediaNodesFromRoot(frameDocument);
            }
          } catch (_) {}
        });
      }
    };
"""#

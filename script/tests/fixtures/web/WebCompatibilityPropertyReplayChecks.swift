import Foundation

extension Scenarios {
    static func propertyReplayForwardsAuthorSchedulerCalls() async throws {
        let host = PageHost(html: #"""
        <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
        <canvas width="3" height="2"></canvas>
        <script>
          window.schedulerFacts = { render: [], body: [], inspected: 0, attempts: {} };
          const canvas = document.querySelector('canvas'), context = canvas.getContext('2d');
          const schedulerKinds = ['setTimeout', 'setInterval', 'requestAnimationFrame'];
          const previous = Object.fromEntries(schedulerKinds.map(key => [key, window[key]]));
          const explicitReceiver = { authorScheduler: true };
          const install = mode => {
            for (const key of schedulerKinds) {
              const scheduler = function(callback, ...args) {
                if (this === explicitReceiver) schedulerFacts.body.push(key);
                return Reflect.apply(previous[key], window, [callback, ...args]);
              };
              if (mode === 'getter') Object.defineProperty(scheduler, 'apply', {get() {
                ++schedulerFacts.inspected; throw Error('authored scheduler is directly callable');
              }});
              if (mode === 'method') Object.defineProperty(scheduler, 'apply', { value() {
                ++schedulerFacts.inspected; return 'a different method';
              }});
              window[key] = scheduler;
            }
          };
          window.wallpaperPropertyListener = { applyUserProperties(properties) {
            const value = properties.model?.value;
            if (!value) return;
            const [mode, slot, key] = value.split(':');
            schedulerFacts.attempts[value] = (schedulerFacts.attempts[value] || 0) + 1;
            const render = function() {
              if (key === 'setInterval') window.clearInterval(id);
              context.fillStyle = 'rgb(42,84,126)'; context.fillRect(+slot, schedulerKinds.indexOf(key)%2, 1, 1);
              schedulerFacts.render.push([value, context.getImageData(+slot, schedulerKinds.indexOf(key)%2, 1, 1).data[0]]);
            };
            const args = key === 'requestAnimationFrame' ? [render] : [render, 0];
            const id = Reflect.apply(window[key], explicitReceiver, args);
            if (typeof id !== 'number') throw Error('incorrect schedule result');
            if (mode !== 'plain') throw Error('cannot read properties of undefined (reading resize)');
          }};
          window.exercisePropertyWithScheduler = (mode, slot, key) => {
            install(mode);
            window.__myWallpaperApplyProperties({model:{type:'textinput',value:[mode,slot,key].join(':')}});
            return true;
          };
        </script>
        """#)
        defer { host.close() }
        try await host.open()
        for (mode, slot) in [("plain", 0), ("getter", 1), ("method", 2)] {
            for scheduler in ["setTimeout", "setInterval", "requestAnimationFrame"] {
                _ = try await host.script("exercisePropertyWithScheduler('\(mode)', \(slot), '\(scheduler)')")
                try await host.waitUntil("schedulerFacts.render.some(([key,pixel])=>key==='\(mode):\(slot):\(scheduler)' && pixel===42)",
                                         label: "\(mode) \(scheduler) renders after property delivery")
            }
        }
        try await host.wait(0.3)
        let passed = try await host.script("""
          schedulerFacts.inspected === 0 && schedulerFacts.body.length === 9
          && schedulerFacts.render.length === 9 && Object.values(schedulerFacts.attempts).every(count => count === 1)
          """)
        expect((passed as? Bool) == true, "the selected scheduler gets the original receiver and schedules once without inspecting .apply")
    }

    static func preserveInlineDocumentSize() async throws {
        let host = PageHost(html: #"""
        <!doctype html>
        <html style="width: 300px; height: 200px !important">
        <head><meta charset="utf-8"></head>
        <body style="margin: 0; width: 50%">
          <div id="probe" style="width: 100%; height: 100%"></div>
          <iframe id="ordinary" width="200" height="130"></iframe>
          <iframe id="sized" width="200" height="130"></iframe>
          <script>
            document.body.style.setProperty('height', '120px', 'important');
            document.getElementById('ordinary').srcdoc = '<!doctype html><body>Ordinary frame</body>';
            document.getElementById('sized').srcdoc =
              '<!doctype html><html style="width: 110px"><body style="height: fit-content">Sized frame</body></html>';
          </script>
        </body></html>
        """#)
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("""
          [...document.querySelectorAll('iframe')].every(frame =>
            frame.contentDocument?.URL === 'about:srcdoc' && frame.contentDocument.readyState === 'complete')
          """, label: "both authored iframe documents finished")
        let preserved = try await host.script("""
        (() => {
          const root = document.documentElement;
          const body = document.body;
          const probe = document.getElementById('probe').getBoundingClientRect();
          const defaults = document.getElementById('ordinary').contentDocument;
          const sized = document.getElementById('sized').contentDocument;
          return root.style.width === '300px' && root.style.height === '200px'
            && root.style.getPropertyPriority('height') === 'important'
            && body.style.width === '50%' && body.style.height === '120px'
            && body.style.getPropertyPriority('height') === 'important'
            && probe.width === 150 && probe.height === 120
            && [defaults.documentElement, defaults.body].every(node =>
              node.style.width === '100%' && node.style.height === '100%')
            && sized.documentElement.style.width === '110px' && sized.documentElement.style.height === '100%'
            && sized.body.style.width === '100%' && sized.body.style.height === 'fit-content';
        })()
        """)
        expect((preserved as? Bool) == true, "an authored dimension and priority survive the default size of its own document")
    }

    static func rgbPlaceholderKeepsCanvasAnimating() async throws {
        for authorOwnsLED in [false, true] {
            let prefix = authorOwnsLED ? #"""
            window.authorCalls = 0;
            window.authorLED = function(value, width, height) {
              if (this !== window.wpPlugins.led || value.length !== width * height * 3) throw Error('bad LED call');
              ++window.authorCalls;
              return 'author';
            };
            window.wpPlugins = { led: { setAllDevicesByImageData: window.authorLED } };
            """# : nil
            let host = PageHost(html: #"""
            <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
            <canvas width="1" height="1"></canvas>
            <script>
              window.rgbOutcome = { names: [], results: [], draws: 0, errors: [] };
              window.addEventListener('error', event => rgbOutcome.errors.push(event.error?.name || 'unknown'));
              const canvas = document.querySelector('canvas'), ctx = canvas.getContext('2d');
              let ready = false;
              window.wallpaperPluginListener = { onPluginLoaded(name) {
                rgbOutcome.names.push(name);
                if (name === 'led') ready = true;
              } };
              function paint() {
                if (!ready) return;
                const pixel = ctx.getImageData(0, 0, 1, 1).data;
                rgbOutcome.results.push(wpPlugins.led.setAllDevicesByImageData(
                    String.fromCharCode(pixel[0], pixel[1], pixel[2]), 1, 1));
                ctx.fillStyle = ++rgbOutcome.draws === 3 ? 'rgb(20,40,60)' : 'rgb(1,2,3)';
                ctx.fillRect(0, 0, 1, 1);
                if (rgbOutcome.draws < 3) requestAnimationFrame(paint);
              }
              window.advanceLED = () => {
                __myWallpaperNotifyPluginLoaded('led'); __myWallpaperNotifyPluginLoaded('rgb');
                requestAnimationFrame(paint);
              };
            </script>
            """#, beforeCompatibilityScript: prefix)
            defer { host.close() }
            try await host.open()
            let expected = authorOwnsLED ? "'author'" : "false"
            _ = try await host.script("window.advanceLED(); true")
            try await host.waitUntil("rgbOutcome.draws === 3 || rgbOutcome.errors.length > 0", label: "author animation reached third frame or received native JS error")
            let accepted = try await host.script("""
            (() => {
              const pixel = document.querySelector('canvas').getContext('2d').getImageData(0, 0, 1, 1).data;
              return rgbOutcome.names.join(',') === 'led,cue,rgb,cue'
                && !rgbOutcome.errors.length && rgbOutcome.draws === 3
                && rgbOutcome.results.every(value => value === \(expected))
                && pixel.join(',') === '20,40,60,255'
                && typeof wpPlugins.rgb.setAllDevicesByImageData === 'undefined'
                && typeof wpPlugins.cue.setAllDevicesByImageData === 'undefined'
                && \(authorOwnsLED ? "wpPlugins.led.setAllDevicesByImageData === authorLED && authorCalls === 3" : "true");
            })()
            """)
            expect((accepted as? Bool) == true, "LED placeholder cannot stop the actual author animation or replace the author's implementation")
        }
    }

    static let desktopUtilitiesAuthorProbe = #"""
    (() => {
      const current = window.wallpaperGetUtilities();
      return document.readyState === 'loading' && current.isWallpaper() === true && current.isScreensaver() === false;
    })()
    """#

    static func desktopUtilitiesAtDocumentStart() async throws {
        let probe = desktopUtilitiesAuthorProbe
        let child = """
        <!doctype html><head><script>
          parent.postMessage({desktopUtilityAtParser: window !== top && \(probe)}, '*');
        </script></head>
        """
        let host = PageHost(html: """
        <!doctype html><head><script>
          window.desktopUtilityAtParser = \(probe);
          window.addEventListener('message', event => {
            if (event.source === document.getElementById('desktop-utility-child')?.contentWindow) {
              window.desktopUtilityChild = event.data?.desktopUtilityAtParser === true;
            }
          });
        </script></head><body>
          <iframe id="desktop-utility-child" src="mwx-probe://child/index.html"></iframe>
        </body>
        """, crossOriginChildHTML: child, initiallyPaused: true)
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("window.desktopUtilityAtParser === true && window.desktopUtilityChild === true",
                                 label: "desktop utilities in initially paused top and cross-origin parser scripts")

        let retained = PageHost(html: """
        <!doctype html><head><script>
          window.retainedUtilityAtParser = window.utilityReads === 0
            && window.wallpaperGetUtilities === window.authorUtilities
            && window.wallpaperGetUtilities().custom === 7;
          window.wallpaperGetUtilities = () => ({ custom: 11 });
        </script></head>
        """, beforeCompatibilityScript: """
        window.utilityReads = 0;
        window.authorUtilities = () => ({ custom: 7 });
        Object.defineProperty(window, 'wallpaperGetUtilities', {
          configurable: true,
          get() { window.utilityReads++; return window.authorUtilities; },
          set(value) { window.authorUtilities = value; }
        });
        """)
        defer { retained.close() }
        try await retained.open()
        try await retained.waitUntil("window.retainedUtilityAtParser === true && window.wallpaperGetUtilities().custom === 11",
                                     label: "existing author accessor stays untouched and remains writable")
    }

    static func directoryNotificationFailureIsolation() async throws {
        let host = PageHost(html: "<p>Directory notification</p>")
        defer { host.close() }
        try await host.open()
        let deliveries = try await host.script(directoryNotificationIsolationProbe) as? [Bool]
        expect(deliveries == Array(repeating: true, count: 6),
               "one directory listener error must not suppress peer receipts or the DOM event")
    }

    static func lateDirectoryReplayFailureIsolation() async throws {
        for mode in ["ordinary", "throw", "replace", "replace-and-throw", "away-and-back", "getter-replaces", "earlier-general-replaces", "same-owner-method"] {
            let host = PageHost(html: #"""
            <!doctype html>
            <p>Photo album with two independently selected directories</p>
            <ul id="seen"></ul>
            """#)
            defer { host.close() }
            try await host.open()
            _ = try await host.script("""
            window.directoryReplayMode = '\(mode)';
            \(directoryReplayOwnershipProbe)
            """)
            // Wait for the real registration queue to drain; a first correct
            // count is not sufficient when the old batch may duplicate later.
            try await host.waitUntil("""
                window.directoryReplayReady === true && window.__myWallpaperPropertyReplayQueued === false
                """, label: "the last album listener receives its queued replay: \(mode)")
            let passed = try await host.script("window.verifyDirectoryReplay()") as? Bool
            expect(passed == true, "each complete album replay belongs to its registered listener: \(mode)")
        }
    }

    static let directoryReplayOwnershipProbe = #"""
    (() => {
      const mode = window.directoryReplayMode;
      const names = ['openingAlbum', 'selectedAlbum'];
      const files = ['/Opening.png', '/Second 🌊.webm'];
      const seen = [];
      let replaced = false, getterReads = 0;
      let receiverHonored = true;
      window.directoryReplayReady = false;
      window.__myWallpaperNotifyDirectoryFilesChanged(names[0], [files[0]], []);
      window.__myWallpaperNotifyDirectoryFilesChanged(names[1], [files[1]], []);
      const draw = (owner, name, paths, receiverIsCorrect) => {
        seen.push([owner, name, paths[0]]);
        receiverHonored &&= receiverIsCorrect;
        const thumbnail = document.createElement('li');
        thumbnail.textContent = owner + ':' + paths[0];
        document.getElementById('seen').appendChild(thumbnail);
        paths[0] = 'author edited the copy';
        if (name === names[1]) window.directoryReplayReady = true;
      };
      const alternate = { userDirectoryFilesAddedOrChanged(name, paths) {
        draw('B', name, paths, this === alternate);
      }};
      const listener = { userDirectoryFilesAddedOrChanged(name, paths) {
        draw('A', name, paths, this === listener);
        if (name !== names[0] || replaced) return;
        replaced = true;
        if (mode === 'replace' || mode === 'replace-and-throw' || mode === 'away-and-back') {
          window.wallpaperRegisterPropertyListener(alternate);
          if (mode === 'away-and-back') window.wallpaperRegisterPropertyListener(listener);
        } else if (mode === 'same-owner-method') {
          listener.userDirectoryFilesAddedOrChanged = function(nextName, nextPaths) {
            draw('A2', nextName, nextPaths, this === listener);
          };
        }
        if (mode === 'throw' || mode === 'replace-and-throw') throw Error('author first album');
      }};
      if (mode === 'getter-replaces') {
        const original = listener.userDirectoryFilesAddedOrChanged;
        Object.defineProperty(listener, 'userDirectoryFilesAddedOrChanged', {
          get() {
            if (++getterReads === 2) window.wallpaperRegisterPropertyListener(alternate);
            return original;
          }
        });
      }
      if (mode === 'earlier-general-replaces') {
        listener.applyGeneralProperties = () => window.wallpaperRegisterPropertyListener(alternate);
      }
      window.verifyDirectoryReplay = () => {
        const first = [names[0], files[0]], second = [names[1], files[1]];
        const A = ['A', ...first], B = ['B', ...first], B2 = ['B', ...second];
        const expected = (mode === 'getter-replaces' || mode === 'earlier-general-replaces') ? [B, B2]
          : mode === 'replace' || mode === 'replace-and-throw' ? [A, B, B2]
          : mode === 'away-and-back' ? [A, A, ['A', ...second]]
          : [A, [mode === 'same-owner-method' ? 'A2' : 'A', ...second]];
        const state = window.__myWallpaperDirectoryState;
        return receiverHonored
          && JSON.stringify(seen) === JSON.stringify(expected)
          && JSON.stringify([...document.getElementById('seen').children].map(node => node.textContent))
             === JSON.stringify(expected.map(row => row[0] + ':' + row[2]))
          && state[names[0]][0] === files[0] && state[names[1]][0] === files[1];
      };
      window.wallpaperRegisterPropertyListener(listener);
    })()
    """#

    static let directoryNotificationIsolationProbe = #"""
    (() => {
      const notify = window.__myWallpaperNotifyDirectoryFilesChanged;
      const eventName = 'wallpaper-directory-files-changed';
      return ['ordinary', 'add', 'get', 'remove', 'both', 'replace'].map(mode => {
        const name = 'slides-' + mode, older = '/old.png', newer = '/new 🌊.png';
        window.__myWallpaperDirectoryState[name] = [older];
        const facts = [];
        const recordEvent = ({detail}) => {
          if (detail.propertyName === name) facts.push('dom:' + detail.addedOrChangedFiles + ':' + detail.removedFiles);
        };
        const alternate = {
          userDirectoryFilesRemoved(property, paths) { if (this === alternate && property === name) facts.push('swap:' + paths); }
        };
        const listener = {
          userDirectoryFilesAddedOrChanged(property, paths) {
            if (this === listener && property === name && window.__myWallpaperDirectoryState[name][0] === newer) {
              facts.push('add:' + paths);
            }
            if (mode === 'replace') window.wallpaperPropertyListener = alternate;
            if (mode === 'add' || mode === 'both' || mode === 'replace') throw Error('author add');
          },
          userDirectoryFilesRemoved(property, paths) {
            if (this === listener && property === name) facts.push('remove:' + paths);
            if (mode === 'remove' || mode === 'both') throw Error('author remove');
          }
        };
        if (mode === 'get') Object.defineProperty(listener, 'userDirectoryFilesAddedOrChanged', {
          get() { throw Error('author getter'); }
        });
        window.wallpaperPropertyListener = listener;
        window.addEventListener(eventName, recordEvent);
        try {
          notify(name, [newer], [older]);
          return facts.join('|') === [(mode === 'get' ? '' : 'add:' + newer),
            (mode === 'replace' ? 'swap:' : 'remove:') + older, 'dom:' + newer + ':' + older].filter(Boolean).join('|')
            && window.__myWallpaperDirectoryState[name].length === 1;
        } finally {
          window.removeEventListener(eventName, recordEvent);
        }
      });
    })()
    """#

    static func textMutationMediaDemand() async throws {
        let host = PageHost(html: """
        <button id="control">OK</button><div id="label">Ready</div>
        <script>
        window.mediaCallbackReads = 0;
        const listener = {
          get updateMediaProperties() { window.mediaCallbackReads++; return null; }
        };
        window.wallpaperPropertyListener = listener;
        // A data descriptor isolates DOM-triggered rescans from getter-triggered legacy discovery.
        Object.defineProperty(window, 'wallpaperPropertyListener', { value: listener });
        </script>
        """, initialVolume: 0.25)
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("window.__myWallpaperInteractiveRegionState.lastSignature.startsWith('button')",
                                 label: "initial button region")
        // Deferred document bootstrap may refresh listeners up to 1.5 s after load.
        try await host.wait(1.7)
        let initialRegions = host.recorder.interactiveRegionMessageCount
        _ = try await host.script("""
        window.mediaCallbackReads = 0;
        document.getElementById('control').textContent = 'Longer title for the same control';
        document.getElementById('label').replaceChildren('Updated');
        """)
        try await host.wait(0.25)
        expect(host.recorder.interactiveRegionMessageCount > initialRegions, "text must update input geometry")
        let textReads = try await host.script("window.mediaCallbackReads") as? Int
        expect(textReads == 0, "pure text must not refresh song demand; reads=\(String(describing: textReads))")

        _ = try await host.script("""
        const fragment = document.createDocumentFragment();
        const newMedia = document.createElement('audio');
        newMedia.id = 'dynamic-audio';
        fragment.append(newMedia, 'mixed text change');
        document.getElementById('label').replaceChildren(fragment);
        """)
        try await host.waitUntil("""
        window.mediaCallbackReads > 0 &&
        window.__mwxNativeMediaVolume.get.call(document.getElementById('dynamic-audio')) === 0.25
        """, seconds: 1.5, label: "mixed fragment refresh and media takeover")
        _ = try await host.script("""
        window.mediaCallbackReads = 0;
        document.getElementById('label').textContent = 'Removed the media element';
        """)
        try await host.waitUntil("window.mediaCallbackReads > 0", seconds: 1.5, label: "element removal refresh")
    }


    static func reentrantHostPauseKeepsLatestReceipt() async throws {
        let host = PageHost(html: "<audio></audio>")
        defer { host.close() }
        try await host.open()
        let passed = try await host.script(#"""
        (() => {
          const pause = window.__mwxOriginalMediaPause;
          let phase = '', started = false, calls = 0;
          const events = [], statuses = [];
          window.__myWallpaperSetPaused(false);
          window.__mwxOriginalMediaPause = function() { calls += 1; return pause.call(this); };
          const reverse = () => {
            if (started) return;
            started = true;
            window.__myWallpaperSetPaused(false);
          };
          try {
            window.wallpaperPropertyListener = {
              setPaused(value) { if (phase === 'callback' && value) reverse(); },
              setPlaybackState(value) {
                statuses.push(value);
                if (phase === 'state' && value === 'paused') reverse();
              }
            };
            addEventListener('wallpaper-pause-changed', ({ detail }) => {
              events.push(detail);
              if (phase === 'event' && detail) reverse();
            });
            for (const name of ['callback', 'state', 'event', 'ordinary']) {
              phase = ''; window.__myWallpaperSetPaused(false);
              calls = 0; events.length = 0; statuses.length = 0; started = false;
              phase = name; window.__myWallpaperSetPaused(true);
              if (name === 'ordinary') {
                if (!window.wallpaperEngine_paused || window.__myWallpaperHostPauseApplied !== true ||
                    events.join(',') !== 'true' || calls !== 1) return false;
              } else {
                if (window.wallpaperEngine_paused || window.__myWallpaperHostPauseApplied !== false ||
                    events.join(',') !== (name === 'event' ? 'true,false' : 'false') ||
                    statuses.at(-1) !== 'playing' || calls !== 0 || !started) return false;
              }
            }
            return true;
          } finally {
            window.__mwxOriginalMediaPause = pause;
            window.__myWallpaperSetPaused(false);
          }
        })()
        """#) as? Bool
        expect(passed == true, "an older author pause must not settle or repause media after same-stack resume")
        let registration = PageHost(html: "<p>Playback state</p>")
        defer { registration.close() }
        try await registration.open()
        let deliveries = try await registration.script(newPlaybackListenerDuringDelivery) as? [Bool]
        expect(deliveries == Array(repeating: true, count: 6),
               "late playback listeners get the current state via registration and the next state via broadcast")
    }

    // This same script also runs against the production reducer in a plain JS engine.
    static let newPlaybackListenerDuringDelivery = #"""
    (() => {
      const outcomes = [];
      const set = window.__myWallpaperSetPaused;
      const register = window.wallpaperSetPlaybackStateListener;
      for (const mode of ['legacy', 'event', 'listener']) {
        for (const next of [true, false]) {
          set(!next);
          const entries = [];
          let armed = false;
          const enter = (value) => {
            if (!armed || value !== next) return;
            armed = false;
            register((observed) => entries.push(observed));
          };
          const event = ({ detail }) => enter(detail);
          if (mode === 'legacy') window.wallpaperPropertyListener = {setPaused: enter};
          if (mode === 'event') addEventListener('wallpaper-pause-changed', event);
          if (mode === 'listener') register(enter);
          armed = true;
          set(next);
          set(!next);
          if (mode === 'legacy') window.wallpaperPropertyListener = null;
          if (mode === 'event') removeEventListener('wallpaper-pause-changed', event);
          outcomes.push(entries.length === 2 && entries[0] === next && entries[1] === !next);
        }
      }
      return outcomes;
    })()
    """#

    static func synchronousGeneralPropertiesReceipt() async throws {
        let host = PageHost(html: "<p>Settings delivery</p>")
        defer { host.close() }
        try await host.open()
        let passed = try await host.script(#"""
        (() => {
          const callbacks = [], events = [];
          const receive = (name, fps) => window.__myWallpaperReceiveGeneralProperties({ name: { value: name }, fps: { value: fps } });
          let mode, deliveredFirst;
          addEventListener('wallpaper-general-properties-applied', ({ detail }) => {
            if (detail.name) events.push(detail.name.value + detail.fps.value);
            if (mode === 'event' && detail.name?.value === 'outer') receive('inner', 32);
          });
          const listener = { applyGeneralProperties(properties) {
            if (!properties.name) return;
            callbacks.push(properties.name.value + properties.fps.value);
            if (properties.name.value !== 'outer' || deliveredFirst) return;
            deliveredFirst = true;
            if (mode === 'newer' || mode === 'roundtrip' || mode === 'error') receive('inner', 32);
            if (mode === 'roundtrip' || mode === 'same') receive('outer', 45);
            if (mode === 'error') throw Error('after newer settings');
            if (mode === 'moved') window.wallpaperPropertyListener = {};
          }};
          for (const [scenario, expectedCallbacks, expectedEvents] of [
            ['newer', 'outer45,inner32', 'inner32'],
            ['same', 'outer45,outer45', 'outer45'],
            ['roundtrip', 'outer45,inner32,outer45', 'inner32,outer45'],
            ['error', 'outer45,inner32', 'inner32'],
            ['event', 'outer45,inner32', 'outer45,inner32'],
            ['moved', 'outer45', 'outer45']
          ]) {
            mode = null;
            window.wallpaperPropertyListener = listener;
            receive('reset', 60);
            callbacks.length = 0; events.length = 0;
            deliveredFirst = false; mode = scenario;
            receive('outer', 45);
            if (callbacks.join(',') !== expectedCallbacks || events.join(',') !== expectedEvents) return false;
          }
          mode = null;
          for (const kind of ['replaced', 'same', 'throws', 'transient', 'published', 'boxed-value']) {
            let armed = false;
            const B = { applyGeneralProperties(value) {
              callbacks.push((this === B ? 'B:' : 'wrong:') + value.name.value);
            }};
            const A = { get applyGeneralProperties() {
              if (armed && kind !== 'boxed-value') {
                armed = false;
                if (kind === 'throws') throw new Error('author getter');
                window.wallpaperPropertyListener = kind === 'same' ? A : B;
                if (kind === 'published') window.__myWallpaperApplyGeneralProperties();
                if (kind === 'published' || kind === 'transient') window.wallpaperPropertyListener = A;
              }
              return applyA;
            }};
            function applyA(value) { callbacks.push((this === A ? 'A:' : 'wrong:') + value.name.value); }
            window.wallpaperPropertyListener = A;
            receive('reset', 60);
            callbacks.length = 0; events.length = 0;
            armed = true;
            const name = kind === 'boxed-value' ? { get value() {
              if (armed) { armed = false; receive('nested', 32); }
              return 'outer';
            }} : { value: 'outer' };
            window.__myWallpaperReceiveGeneralProperties({ name, fps: { value: 45 } });
            if (kind === 'replaced') {
              if (callbacks.length || events.length) return false;
              window.__myWallpaperApplyGeneralProperties();
            }
            const expected = {
              replaced: ['B:outer', 'outer45'], same: ['A:outer', 'outer45'], throws: ['', ''],
              transient: ['A:outer', 'outer45'], published: ['B:outer', 'outer45'],
              'boxed-value': ['A:nested', 'nested32']
            }[kind];
            if (callbacks.join(',') !== expected[0] || events.join(',') !== expected[1]) return false;
          }
          return true;
        })()
        """#) as? Bool
        expect(passed == true, "only the current general-properties delivery may invoke its callback or dispatch its event")
    }

    static func livePropertyListenerHandoff() async throws {
        let host = PageHost(html: "<!doctype html><body></body>")
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("window.__myWallpaperHostFrameEndpointAck === true", label: "property endpoint ack")
        let adapter = host.adapter
        adapter.propertyFixtureView = host.view
        _ = try await host.script(#"""
        (() => {
          const state = window.listenerHandoff = { reads: 0, armed: false, calls: [], events: [] };
          addEventListener('wallpaper-properties-applied', event => {
            if (event.detail.mwxTone) state.events.push(event.detail.mwxTone.value);
          });
          const current = { applyUserProperties(properties) {
            if (properties.mwxTone) state.calls.push(['current', properties.mwxTone.value, this === current]);
          } };
          function retired(properties) {
            if (properties.mwxTone) state.calls.push(['old', properties.mwxTone.value, this === old]);
          }
          const old = { get applyUserProperties() {
            if (state.armed && ++state.reads === 2) wallpaperRegisterPropertyListener(current);
            return retired;
          } };
          wallpaperRegisterPropertyListener(old);
        })();
        """#)
        adapter.applyProperties(#"{"mwxTone":{"value":"first"}}"#)
        try await host.waitUntil("""
        listenerHandoff.calls.some(row => row[1] === 'first') &&
        window.__myWallpaperPropertyReplayQueued !== true &&
        window.__myWallpaperPropertyReplayState.pending === null &&
        window.__myWallpaperPropertyReplayState.timer === null
        """, label: "initial property and registration have settled")
        _ = try await host.script("listenerHandoff.armed = true;")
        adapter.applyProperties(#"{"mwxTone":{"value":"edited"}}"#)
        try await host.waitUntil("listenerHandoff.calls.some(row => row[0] === 'current' && row[1] === 'edited')",
                                 label: "current listener receives the edit")
        let received = try await host.script(#"""
        JSON.stringify({
          calls: listenerHandoff.calls.filter(row => row[1] === 'edited'),
          events: listenerHandoff.events.filter(value => value === 'edited')
        })
        """#) as? String
        expect(received == #"{"calls":[["current","edited",true]],"events":["edited"]}"#,
               "only the current listener consumes the host edit: " + (received ?? "nil"))
        let nested = try await host.script(#"""
        (() => {
          const realTimeout = window.setTimeout, realRAF = window.requestAnimationFrame;
          const previous = window.wallpaperPropertyListener;
          const calls = [], events = [];
          const capture = event => {
            if (event.detail.mwxOrder) events.push(event.detail.mwxOrder.value);
          };
          const bag = value => ({mwxOrder: {value}});
          const enterSynchronously = work => {
            window.setTimeout = callback => { callback(); return 0; };
            window.requestAnimationFrame = callback => { callback(performance.now()); return 0; };
            try { work(); } finally {
              window.setTimeout = realTimeout;
              window.requestAnimationFrame = realRAF;
            }
          };
          const listener = {applyUserProperties(properties) {
            if (!properties.mwxOrder) return;
            const value = properties.mwxOrder.value;
            calls.push([value, this === listener]);
            if (value === 'outer') enterSynchronously(() => __myWallpaperApplyProperties(bag('inner')));
          }};
          window.addEventListener('wallpaper-properties-applied', capture);
          enterSynchronously(() => {
            wallpaperRegisterPropertyListener(listener);
            __myWallpaperApplyProperties(bag('outer'));
            __myWallpaperApplyProperties(bag('inner'));
          });
          window.removeEventListener('wallpaper-properties-applied', capture);
          wallpaperRegisterPropertyListener(previous);
          return JSON.stringify({calls, events});
        })()
        """#) as? String
        expect(nested == #"{"calls":[["outer",true],["inner",true]],"events":["inner"]}"#,
               "a newer applied receipt owns the baseline and publication: " + (nested ?? "nil"))
        try await propertiesUseSelectedCallable()
    }

    private static func propertiesUseSelectedCallable() async throws {
        for style in ["ordinary", "own", "proxy"] {
            let host = PageHost(html: """
            <!doctype html><canvas width="1" height="1"></canvas>
            <script>\(propertyCallableAuthorProbe)(\(WebWallpaperHostSupport.javaScriptQuotedString(style)));</script>
            """, initialGeneralPropertiesJSON: #"{"fps":24}"#)
            defer { host.close() }
            try await host.open()
            try await host.waitUntil("window.__myWallpaperHostFrameEndpointAck === true",
                                     label: "callable property endpoint ready")
            host.adapter.propertyFixtureView = host.view
            host.adapter.applyProperties(#"{"mwxTone":{"value":15}}"#)
            try await host.waitUntil("callableFacts.events.includes(15) && callableFacts.paintedAt === 15 && callableFacts.fps[0] === 24",
                                     label: "first author property reached the canvas")
            _ = try await host.script("__myWallpaperReceiveGeneralProperties({fps: 48}, false); true")
            host.adapter.applyProperties(#"{"mwxTone":{"value":35}}"#)
            try await host.waitUntil("callableFacts.events.includes(35) && callableFacts.paintedAt === 35",
                                     label: "updated author property reached a later frame")
            let receipt = try await host.script(#"""
              (() => {
                const picture = document.querySelector('canvas').getContext('2d').getImageData(0, 0, 1, 1).data;
                return callableFacts.fps.join(',') === '24,48'
                  && callableFacts.tone.join(',') === '15,35'
                  && callableFacts.callReads === 0 && callableFacts.wrongReceiver === 0
                  && picture.join(',') === '48,35,0,255';
              })()
              """#) as? Bool
            expect(receipt == true, "\(style) property callable, receiver, later drawing and DOM receipts")
        }
    }

    static let propertyCallableAuthorProbe = #"""
    ((style) => {
      const facts = window.callableFacts = { fps: [], tone: [], events: [], callReads: 0, wrongReceiver: 0 };
      const context = document.querySelector('canvas').getContext('2d');
      function paint() {
        context.fillStyle = `rgb(${facts.fps.at(-1) || 0}, ${facts.tone.at(-1) || 0}, 0)`;
        context.fillRect(0, 0, 1, 1);
        facts.paintedAt = facts.tone.at(-1);
      }
      function accept(properties) {
        if (this !== listener) ++facts.wrongReceiver;
        if (properties.fps) facts.fps.push(properties.fps);
        if (properties.mwxTone) facts.tone.push(properties.mwxTone.value);
        requestAnimationFrame(paint);
      }
      function unneededCall() { ++facts.callReads; throw Error('author call property'); }
      if (style === 'own') Object.defineProperty(accept, 'call', { get: unneededCall });
      const callback = style === 'proxy' ? new Proxy(accept, {
        get(target, key, receiver) {
          if (key === 'call') unneededCall();
          return Reflect.get(target, key, receiver);
        }
      }) : accept;
      const listener = { applyUserProperties: callback, applyGeneralProperties: callback };
      addEventListener('wallpaper-properties-applied', ({ detail }) => {
        if (detail.mwxTone) facts.events.push(detail.mwxTone.value);
      });
      wallpaperRegisterPropertyListener(listener);
    })
    """#
}

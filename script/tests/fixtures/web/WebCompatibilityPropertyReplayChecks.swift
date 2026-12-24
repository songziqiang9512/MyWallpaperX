import Foundation

extension Scenarios {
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
    }
}

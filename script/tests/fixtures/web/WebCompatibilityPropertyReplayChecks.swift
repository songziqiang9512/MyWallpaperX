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
    }
}

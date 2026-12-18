import AppKit
import Foundation
import WebKit

extension DedicatedWebWallpaperHostPlaceholderAdapter {
    func mediaPlaybackGate(for webView: WKWebView) -> WebMediaPlaybackGate? {
        surfaces.values.first { $0.webView === webView }?.mediaPlaybackGate
    }

    func advanceNavigationGeneration() -> UInt64 {
        navigationGeneration &+= 1
        return navigationGeneration
    }

    func invalidatePresentation(on surface: HostSurface) {
        surface.mediaPlaybackGate.resetForNavigation()
        presentationInvalidationHandler?()
    }

    var presentationSurfaceIdentities: [WebDaemonSurfaceIdentity] {
        surfaces.values.map { presentationSurfaceIdentity(for: $0) }.sorted { $0.displayID < $1.displayID }
    }

    func matchesPresentationSurfaces(_ expected: [WebDaemonSurfaceIdentity]) -> Bool {
        guard surfaces.count == expected.count else { return false }
        var previousDisplay: UInt32?
        for surface in expected {
            guard previousDisplay.map({ $0 < surface.displayID }) ?? true,
                  let current = surfaces[surface.displayID],
                  presentationSurfaceIdentity(for: current) == surface else { return false }
            previousDisplay = surface.displayID
        }
        return true
    }

    private func presentationSurfaceIdentity(for surface: HostSurface) -> WebDaemonSurfaceIdentity {
        .init(displayID: surface.screenID, surfaceID: surface.id,
              navigationGeneration: navigationOwnershipByScreen[surface.screenID]?.generation ?? 0,
              windowID: UInt32(exactly: surface.window.windowNumber) ?? 0)
    }

    /// Activity is an execution grant. It does not overwrite the user's paused,
    /// volume or playback-rate policy, nor hide the retained wallpaper picture.
    func setOutputActivity(_ active: Bool, volumeOnGrant: Float? = nil) {
        // Adopt the retained activation volume before exposing output again.
        if active, let volumeOnGrant { currentVolume = volumeOnGrant }
        outputActivityRevision &+= 1
        outputActivityAllowed = active
        requiresMediaSuspension = !active
        if active { startSyntheticInputForwardingIfNeeded() }
        else {
            resetTransientMouseCaptureState()
            stopGlobalMouseForwarding()
            for surface in surfaces.values { setTransientMouseCaptureEnabled(false, for: surface) }
        }
        for surface in surfaces.values { applyVolume(currentVolume, to: surface.webView) }
        // Arming starts native work now, without installing discarded process
        // acknowledgements. The caller confirms at its original lifecycle edge.
        let suspended = effectiveMediaSuspended
        for surface in surfaces.values { surface.mediaPlaybackGate.setSuspended(suspended) }
    }

    func awaitNativeMediaPolicy(completion: @escaping (Bool) -> Void) {
        let targets = Array(surfaces.values)
        guard !targets.isEmpty else { completion(false); return }
        let identity = targets.map { presentationSurfaceIdentity(for: $0) }.sorted { $0.displayID < $1.displayID }
        let revision = outputActivityRevision
        let suspended = effectiveMediaSuspended
        var remaining = targets.count
        var succeeded = true
        for surface in targets {
            surface.mediaPlaybackGate.setSuspended(suspended) { [weak self] accepted in
                guard let self else { return }
                succeeded = succeeded && accepted && self.outputActivityRevision == revision
                    && self.effectiveMediaSuspended == suspended
                    && self.matchesPresentationSurfaces(identity)
                remaining -= 1
                if remaining == 0 { completion(succeeded) }
            }
        }
    }
}

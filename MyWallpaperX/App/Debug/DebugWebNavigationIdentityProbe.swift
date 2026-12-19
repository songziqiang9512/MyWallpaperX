//
//  DebugWebNavigationIdentityProbe.swift
//  MyWallpaperX
//

#if DEBUG
import Foundation
import WebKit

@MainActor
enum DebugWebNavigationIdentityProbe {
    struct Result {
        let currentRecoveryNavigationFinished: Bool
        let pageNavigationFinished: Bool
        let staleRecoveryNavigationIgnored: Bool
        let staleSurfaceNavigationIgnored: Bool
        let terminalNavigation: WKNavigation
        let terminalWebView: WKWebView
    }

    static func run(
        host: DedicatedWebWallpaperHostPlaceholderAdapter,
        isCurrentRequest: () -> Bool,
        requestID: UUID,
        staleNavigation: WKNavigation,
        staleWebView: WKWebView,
        baselineSurfaceCount: Int,
        failureCount: () -> Int
    ) -> Result? {
        guard let surface = host.surfaces.values.first,
              surface.webView !== staleWebView,
              let currentNavigation = host.navigationOwnershipByScreen[surface.screenID]?.navigation,
              currentNavigation !== staleNavigation else {
            return nil
        }

        host.handleNavigationFailure(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost),
            navigation: staleNavigation,
            webView: staleWebView
        )
        let staleSurfaceNavigationIgnored = ownsCurrentRequest(
            host: host,
            isCurrentRequest: isCurrentRequest,
            requestID: requestID,
            baselineSurfaceCount: baselineSurfaceCount,
            navigation: currentNavigation,
            surface: surface,
            failureCount: failureCount
        )
            && host.phase == .ready

        host.handleWebContentTermination(for: surface.webView)
        guard let recoveryWorkItem = host.webContentRecoveryByScreen[surface.screenID]?.pendingReload else { return nil }
        recoveryWorkItem.perform()
        recoveryWorkItem.cancel()
        guard let recoveryNavigation = host.navigationOwnershipByScreen[surface.screenID]?.navigation,
              recoveryNavigation !== currentNavigation else {
            return nil
        }

        // Seed demand through the current document's real frame route. The
        // stale navigation below must not retire this registered endpoint.
        guard let frame = host.frameEndpointRegistry.endpoints(in: surface.webView).first,
              let audioEndpoint = host.frameEndpointRegistry.register(
                  documentNonce: frame.documentNonce,
                  frameInfo: frame.frameInfo,
                  in: surface.webView
              ) else { return nil }
        host.handleAudioSpectrumDemand(
            ["token": audioEndpoint.token, "nonce": audioEndpoint.documentNonce, "active": true],
            nonce: audioEndpoint.documentNonce,
            webView: surface.webView
        )
        host.webView(surface.webView, didStartProvisionalNavigation: currentNavigation)
        host.webView(surface.webView, didFinish: currentNavigation)
        host.handleNavigationFailure(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost),
            navigation: currentNavigation,
            webView: surface.webView
        )
        let staleRecoveryNavigationIgnored = ownsCurrentRequest(
            host: host,
            isCurrentRequest: isCurrentRequest,
            requestID: requestID,
            baselineSurfaceCount: baselineSurfaceCount,
            navigation: recoveryNavigation,
            surface: surface,
            failureCount: failureCount
        )
            && host.phase == .launching
            && host.webContentRecoveryByScreen[surface.screenID]?.isActive == true
            && !host.readyScreenIDs.contains(surface.screenID)
            && host.frameEndpointRegistry.contains(audioEndpoint, in: surface.webView)
            && audioEndpoint.audioDemandActive
            && host.lastPublishedAudioSpectrumDemand

        host.webView(surface.webView, didFinish: recoveryNavigation)
        let currentRecoveryNavigationFinished = ownsCurrentRequest(
            host: host,
            isCurrentRequest: isCurrentRequest,
            requestID: requestID,
            baselineSurfaceCount: baselineSurfaceCount,
            navigation: recoveryNavigation,
            surface: surface,
            failureCount: failureCount
        )
            && host.phase == .ready
            && host.webContentRecoveryByScreen[surface.screenID]?.isActive != true
            && host.readyScreenIDs.contains(surface.screenID)

        guard let pageNavigation = surface.webView.reload(),
              pageNavigation !== recoveryNavigation else {
            return nil
        }
        host.webView(surface.webView, didStartProvisionalNavigation: pageNavigation)
        let pageNavigationStarted = host.phase == .launching
            && !host.readyScreenIDs.contains(surface.screenID)
            && host.navigationOwnershipByScreen[surface.screenID]?.navigation === pageNavigation
        host.webView(surface.webView, didFinish: pageNavigation)
        let pageNavigationFinished = pageNavigationStarted
            && ownsCurrentRequest(
                host: host,
                isCurrentRequest: isCurrentRequest,
                requestID: requestID,
                baselineSurfaceCount: baselineSurfaceCount,
                navigation: pageNavigation,
                surface: surface,
                failureCount: failureCount
            )
            && host.phase == .ready
            && host.readyScreenIDs.contains(surface.screenID)

        guard let terminalNavigation = surface.webView.reload(),
              terminalNavigation !== pageNavigation else {
            return nil
        }
        host.webView(surface.webView, didStartProvisionalNavigation: terminalNavigation)
        guard host.phase == .launching,
              !host.readyScreenIDs.contains(surface.screenID),
              host.navigationOwnershipByScreen[surface.screenID]?.navigation === terminalNavigation else {
            return nil
        }

        return Result(
            currentRecoveryNavigationFinished: currentRecoveryNavigationFinished,
            pageNavigationFinished: pageNavigationFinished,
            staleRecoveryNavigationIgnored: staleRecoveryNavigationIgnored,
            staleSurfaceNavigationIgnored: staleSurfaceNavigationIgnored,
            terminalNavigation: terminalNavigation,
            terminalWebView: surface.webView
        )
    }

    private static func ownsCurrentRequest(
        host: DedicatedWebWallpaperHostPlaceholderAdapter,
        isCurrentRequest: () -> Bool,
        requestID: UUID,
        baselineSurfaceCount: Int,
        navigation: WKNavigation,
        surface: DedicatedWebWallpaperHostPlaceholderAdapter.HostSurface,
        failureCount: () -> Int
    ) -> Bool {
        isCurrentRequest()
            && host.currentRequest?.id == requestID
            && host.surfaces.count == baselineSurfaceCount
            && host.navigationOwnershipByScreen[surface.screenID]?.navigation === navigation
            && failureCount() == 0
    }
}
#endif

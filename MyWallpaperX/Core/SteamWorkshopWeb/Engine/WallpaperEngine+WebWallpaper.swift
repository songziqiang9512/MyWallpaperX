//
//  WallpaperEngine+WebWallpaper.swift
//  MyWallpaperX
//

import AppKit
import Foundation
import QuartzCore

extension WallpaperEngine {
    func setWebWallpaper(
        requestID: UUID = UUID(),
        entryURL: URL,
        rootURL: URL,
        propertiesJSON: String?,
        recordID: String? = nil,
        language: String,
        runtimeProfile: WebRuntimeProfile = .standard,
        multiDisplayEnabled: Bool,
        resourceLifetime: PlaybackResourceLifetime? = nil,
        resourceGrants: [WebWallpaperResourceGrant] = [],
        allowedNetworkHosts: Set<String> = []
    ) {
        launchWebWallpaper(
            WebWallpaperLaunchRequest(
                id: requestID,
                entryURL: entryURL,
                rootURL: rootURL,
                propertiesJSON: propertiesJSON ?? "{}",
                source: .steamWorkshop,
                recordID: recordID,
                language: language,
                runtimeProfile: runtimeProfile,
                multiDisplayEnabled: multiDisplayEnabled,
                resourceLifetime: resourceLifetime,
                resourceGrants: resourceGrants, allowedNetworkHosts: allowedNetworkHosts
            )
        )
    }

    func updateWebDisplayConfiguration(multiDisplayEnabled: Bool) {
        if currentPlaybackContentKind == .web { currentMultiDisplayEnabled = multiDisplayEnabled }
        dedicatedWebHostAdapter.updateDisplayConfiguration(multiDisplayEnabled: multiDisplayEnabled)
    }

    func webPropertyRequests(recordID: String, entryURL: URL?) -> [WebWallpaperLaunchRequest] {
        (dedicatedWebHostAdapter as? WebDaemonHostAdapter)?.propertyRequests(
            recordID: recordID, entryURL: entryURL) ?? []
    }

    func updateWebWallpaperProperties(_ propertiesJSON: String?, request: WebWallpaperLaunchRequest,
                                      resourceGrants: [WebWallpaperResourceGrant]?) {
        // The page replaces its mirror, so every request gets a complete bag.
        let merged = mergedWebPropertiesJSON(baseJSON: request.propertiesJSON, deltaJSON: propertiesJSON)
        dispatchWebRuntimeCommand(.applyProperties(.init(requestID: request.id,
            revision: request.propertyRevision &+ 1,
            resourceRevision: request.resourceRevision &+ (resourceGrants == nil ? 0 : 1),
            propertiesJSON: merged,
            resourceGrants: resourceGrants ?? request.resourceGrants)))
    }

    func launchWebWallpaper(_ request: WebWallpaperLaunchRequest) {
        beginPlaybackIntent()
        prepareWebSwitch(ticket: .init(epoch: playbackIntentEpoch, id: UUID(), runtime: .web),
            requestID: request.id, entryURL: request.entryURL, rootURL: request.rootURL,
            propertiesJSON: request.propertiesJSON, recordID: request.recordID,
            language: request.language, runtimeProfile: request.runtimeProfile,
            multiDisplayEnabled: request.multiDisplayEnabled, resourceLifetime: request.resourceLifetime,
            resourceGrants: request.resourceGrants, allowedNetworkHosts: request.allowedNetworkHosts,
            listensToAudio: request.listensToAudio)
    }

    func prepareWebSwitch(ticket: PlaybackSwitchTicket, requestID: UUID,
                          entryURL: URL, rootURL: URL, propertiesJSON: String?,
                          recordID: String?, language: String, runtimeProfile: WebRuntimeProfile,
                          multiDisplayEnabled: Bool, resourceLifetime: PlaybackResourceLifetime?,
                          resourceGrants: [WebWallpaperResourceGrant] = [],
                          allowedNetworkHosts: Set<String> = [], listensToAudio: Bool = true) {
        guard ticket.runtime == .web, let adapter = dedicatedWebHostAdapter as? WebDaemonHostAdapter else {
            switchFailed?(ticket, "Web execution endpoint is unavailable"); return
        }
        adoptIntentEpoch(ticket.epoch)
        var request = WebWallpaperLaunchRequest(id: requestID, entryURL: entryURL,
            rootURL: rootURL, propertiesJSON: propertiesJSON ?? "{}", source: .steamWorkshop,
            recordID: recordID, language: language, runtimeProfile: runtimeProfile,
            multiDisplayEnabled: multiDisplayEnabled, resourceLifetime: resourceLifetime,
            resourceGrants: resourceGrants, allowedNetworkHosts: allowedNetworkHosts)
        request.listensToAudio = listensToAudio
        adapter.prepareSwitch(ticket: ticket, request: request, runtimeState: webWallpaperRuntimeState())
    }

    func updateWebAudioListening(_ enabled: Bool, recordID: String) {
        (dedicatedWebHostAdapter as? WebDaemonHostAdapter)?.updateAudioListening(enabled, recordID: recordID,
            silence: clearedWebSpectrumLevels())
    }

    func configureWebSwitchCallbacks() {
        guard let adapter = dedicatedWebHostAdapter as? WebDaemonHostAdapter else { return }
        adapter.switchPrepared = { [weak self] ticket, endpoint in
            guard let self else { endpoint.cancel({}); return }
            if let switchPrepared = self.switchPrepared { switchPrepared(ticket, endpoint) }
            else { endpoint.activate() }
        }
        adapter.switchVisible = { [weak self, weak adapter] ticket, executionID in
            guard let self else { return }
            if let switchVisible = self.switchVisible { switchVisible(ticket, executionID) }
            else if let session = adapter?.candidate,
                    session.executionID == executionID, let identity = session.activationIdentity {
                adapter?.finalizeSession(session, identity: identity)
                // Standalone debug has no product transaction to retire its old endpoint.
                if let adapter { for previous in Array(adapter.standby.values) { adapter.retireEndpoint(previous, completion: {}) } }
            }
        }
        adapter.switchFailed = { [weak self] ticket, message in self?.switchFailed?(ticket, message) }
        adapter.switchLost = { [weak self] ticket, message in self?.switchLost?(ticket, message) }
    }

    private func webWallpaperRuntimeState() -> WebWallpaperRuntimeState {
        .init(paused: playbackPaused, volume: effectiveVolumeNormalized,
              playbackRate: targetPlaybackRate, spectrumLevels: currentWebSpectrumSnapshot(),
              frameRateSuggestion: PlaybackQualityPreference.current.webFrameRateSuggestion)
    }

    func handleWebHostEvent(_ event: WebWallpaperHostEvent) {
        switch event {
        case .accepted: break
        case let .ready(requestID):
            guard let request = (dedicatedWebHostAdapter as? WebDaemonHostAdapter)?.activeRequest,
                  request.id == requestID else { return }
            // This is an engine fact emitted only after Manager.finalize.
            currentWallpaper = nil
            currentContentPath = request.entryURL.resolvingSymlinksInPath().standardizedFileURL.path
            currentPlaybackContentKind = .web
            currentWebRequestID = requestID; currentWebRecordID = request.recordID
            currentMultiDisplayEnabled = request.multiDisplayEnabled
            // Demand may arrive during preparation, before this committed ID
            // exists. Refresh after adoption even if the demand bit is unchanged.
            refreshSystemAudioSpectrumCapture()
            NotificationCenter.default.post(name: Self.webPlaybackReadyNotification,
                object: self, userInfo: ["requestID": requestID])
        case let .audioSpectrumDemandChanged(active, _): setWebAudioSpectrumRequested(active)
        case let .failed(message, requestID):
            NotificationCenter.default.post(name: Self.playbackFailedNotification, object: self,
                userInfo: ["requestID": requestID.uuidString, "message": message, "contentKind": "web"])
        case let .stopped(requestID):
            if currentWebRequestID == requestID {
                currentWebRequestID = nil
                currentWebRecordID = nil
                if currentPlaybackContentKind == .web {
                    currentPlaybackContentKind = nil
                    currentContentPath = nil
                    currentWallpaper = nil
                }
            }
            // Retiring A must not tear down the shared capture already serving
            // visible B. Live endpoint demand is independent of UI adoption.
            setWebAudioSpectrumRequested((dedicatedWebHostAdapter as? WebDaemonHostAdapter)?.audioSpectrumRequested == true)
            refreshSystemAudioSpectrumCapture()
        }
    }

    func captureWebWallpaperFrame(completion: @escaping (AppKit.NSImage?) -> Void) {
        guard let adapter = dedicatedWebHostAdapter as? WebDaemonHostAdapter else { completion(nil); return }
        adapter.captureSurfaceFrame(completion: completion)
    }


    private func mergedWebPropertiesJSON(baseJSON: String?, deltaJSON: String?) -> String {
        guard let deltaJSON,
              let deltaRoot = jsonObjectDictionary(from: deltaJSON) else {
            return baseJSON ?? "{}"
        }

        var merged = jsonObjectDictionary(from: baseJSON) ?? [:]
        for (key, value) in deltaRoot {
            merged[key] = value
        }

        guard JSONSerialization.isValidJSONObject(merged),
              let data = try? JSONSerialization.data(withJSONObject: merged),
              let json = String(data: data, encoding: .utf8) else {
            return baseJSON ?? deltaJSON
        }
        return json
    }

    private func jsonObjectDictionary(from json: String?) -> [String: Any]? {
        guard let json,
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }
}

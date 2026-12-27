"""Real author parser, cheap warm cache, binding and cancellation behavior.

Production methods run in a compiled copy; library/card/defaults/bookmark/UI
collaborators are controlled. Temporary probes observe IO/parse and option-method
entry; only IO/parse leaves pause. Parser, traversal and option filter run unchanged.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_compat_parity import source_block
from script.tests.steam.test_steam_library_transaction import SOURCES as LIBRARY_SOURCES

ROOT = Path(__file__).resolve().parents[3]
WEB = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Web/Core'
CORE = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core'

SUPPORT = r'''
import Foundation
import CoreFoundation
import CryptoKit
import UniformTypeIdentifiers
import Darwin
nonisolated enum SteamServiceClient { enum RequestError: Error { case helperError(code: String, message: String) } }

nonisolated enum RecordStatus { case ready, queued }
nonisolated enum ContentType { case web, scene, video, unknown }
nonisolated enum DependencyStatus: Equatable { case none, available(String), missing(String) }
nonisolated struct SteamWorkshopDownloadRecord: Sendable {
    let id: String
    var folderURL: URL
    var projectFileURL: URL?
    var entryURL: URL?
    var entryHTMLURL: URL? { entryURL }
    var sourceVideoURL: URL? = nil
    var exportedVideoURL: URL? = nil
    var hostRoot: URL?
    var dependencyHostFolderURL: URL?
    var explicitDependencyID: String? = nil
    var dependencyStatus: DependencyStatus = .none
    var contentType: ContentType = .web
    var status: RecordStatus = .ready
    var videoURL: URL? { exportedVideoURL ?? sourceVideoURL }
    var dependencyItemID: String? { if let explicitDependencyID { return explicitDependencyID }; if case let .available(id) = dependencyStatus { return id }; return nil }
    var webEntryURL: URL? { entryURL }
    var webHostRootURL: URL? { hostRoot ?? folderURL }
    var resolvedWebRootURL: URL? { hostRoot ?? folderURL }
    var webShellRootURL: URL { folderURL.resolvingSymlinksInPath().standardizedFileURL }
    var webDependencyHostEntryURL: URL? { isDependencyBackedWeb ? entryURL : nil }
}
nonisolated final class Trace: @unchecked Sendable {
    let lock = NSLock()
    var reads: [(String, Int, Bool)] = []
    var parses = 0
    var pathlikeKeyBuilds = 0
    var optionCalls: [String: Int] = [:]
    var readGate: Gate?
    var parseGate: Gate?
    func record(_ url: URL, _ count: Int, _ certified: Bool) {
        let gate = lock.withLock { reads.append((url.lastPathComponent, count, certified)); return readGate }
        gate?.pause()
    }
    func parse() { let gate = lock.withLock { parses += 1; return parseGate }; gate?.pause() }
    func options(_ key: String) { lock.withLock { optionCalls[key, default: 0] += 1 } }
    func pathlikeKeys() { lock.withLock { pathlikeKeyBuilds += 1 } }
    func reset() { lock.withLock { reads = []; parses = 0; pathlikeKeyBuilds = 0; optionCalls = [:]; readGate = nil; parseGate = nil } }
    var pathlikeKeyBuildCount: Int { lock.withLock { pathlikeKeyBuilds } }
    var rows: [(String, Int, Bool)] { lock.withLock { reads } }
    var parseCount: Int { lock.withLock { parses } }
    var optionsByKey: [String: Int] { lock.withLock { optionCalls } }
}
nonisolated final class Gate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let lock = NSLock(); var used = false
    func pause() {
        guard lock.withLock({ if used { return false }; used = true; return true }) else { return }
        entered.signal()
        precondition(release.wait(timeout: .now() + 10) == .success)
    }
    func wait() async { await Task.detached { precondition(self.entered.wait(timeout: .now() + 10) == .success) }.value }
}
nonisolated let trace = Trace()
@MainActor final class SteamWorkshopService {
    var removingDownloadIDs = Set<String>()
    var webProjectDescriptorCache: [String: CachedWebProjectDescriptor] = [:]
    var latest: [String: SteamWorkshopDownloadRecord] = [:]
    var builds: [String] = []
    var legacy: [String: SteamWorkshopDownloadRecord] = [:]
    var overrides: [String: SteamWorkshopWebPropertyValue] = [:]
    var bookmarks: [String: URL] = [:]
    let defaults = UserDefaults(suiteName: "mwx-author-harness-" + UUID().uuidString)!
    let steamLibraryVersionLeaseRegistry = SteamWorkshopLibraryVersionLeaseRegistry()
    var steamDownloadLibraryRootURL = URL(fileURLWithPath: "/fixture/library")
    var webLibraryRootURL = URL(fileURLWithPath: "/fixture/web")
    var sceneLibraryRootURL = URL(fileURLWithPath: "/fixture/scene")
    func latestDownloadRecord(for id: String) -> SteamWorkshopDownloadRecord? { latest[id] }
    func buildInstalledRecord(at url: URL) -> SteamWorkshopDownloadRecord? { builds.append(url.path); return legacy[url.path] }
    func webPropertyOverrides(for record: SteamWorkshopDownloadRecord) -> [String: SteamWorkshopWebPropertyValue] { overrides }
    func resolvedBookmarkedWebPropertyURL(forKey key: String, record: SteamWorkshopDownloadRecord) -> URL? { bookmarks[key] }
    func hasWebPropertyBookmark(forKey key: String, record: SteamWorkshopDownloadRecord) -> Bool { bookmarks[key] != nil }
    nonisolated static func loadWorkshopProject(from url: URL?) -> SteamWorkshopProject? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SteamWorkshopProject.self, from: data)
    }
    nonisolated static func relativePath(for url: URL, under root: URL) -> String { String(url.path.dropFirst(root.path.count + 1)) }
}
func check(_ condition: @autoclosure () -> Bool, _ message: String) { precondition(condition(), message) }
'''

FILES = [
    'SteamWorkshopWebPropertyModels.swift', 'SteamWorkshopWebResolvedRuntimeModelTypes.swift',
    'SteamWorkshopService+WebProjectSupport.swift', 'SteamWorkshopService+WebPropertyDefinitions.swift',
    'SteamWorkshopService+WebPropertyNormalizationSupport.swift', 'SteamWorkshopService+WebPropertyParsing.swift',
    'SteamWorkshopService+WebPropertySupport.swift', 'SteamWorkshopService+WebPropertyRuntimePayload.swift',
    'SteamWorkshopService+WebDisplayConditionSupport.swift', 'SteamWorkshopService+WebDisplayConditionParsing.swift',
    'SteamWorkshopService+WebRuntimeCache.swift', 'SteamWorkshopService+WebRuntimeCacheMetadata.swift',
    'SteamWorkshopService+WebRuntimeCacheValidation.swift', 'SteamWorkshopService+WebComputationCache.swift',
    'SteamWorkshopService+WebAuthorInput.swift', 'SteamWorkshopService+WebAuthorPreparation.swift',
    'SteamWorkshopWebResolvedRuntimeDiagnostics.swift',
    'SteamWorkshopService+WebValidationContentSignals.swift', 'WebStaticFileSignalScanner.swift',
    'SteamWorkshopWebResolvedRuntimeModels.swift',
]

CHECKS = r'''
@main enum Harness {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        let own = root.appendingPathComponent("own"), host = root.appendingPathComponent("host")
        for folder in [own, host] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        func write(_ value: String, _ name: String, _ folder: URL) throws { try Data(value.utf8).write(to: folder.appendingPathComponent(name)) }
        let json = #"{"file":"index.html","general":{"properties":{"speed":{"type":"slider","value":1,"text":"ui_speed"}},"localization":{"fr":{"ui_speed":"First"},"de":{"ui_speed":"Zweite"}}},"preset":{"speed":7}}"#
        try write(json, "project.json", own)
        try write("<script src='a.js'></script>", "index.html", own)
        try write("navigator.serviceWorker.register('worker'); fetch('https://CDN.Example.test./config.json');", "a.js", own)
        let record = SteamWorkshopDownloadRecord(id: "r", folderURL: own, projectFileURL: own.appendingPathComponent("project.json"), entryURL: own.appendingPathComponent("index.html"))
        let service = SteamWorkshopService(); service.steamDownloadLibraryRootURL = root.appendingPathComponent("library")
        let inputs = service.webRuntimeCacheManifestInputs(for: record)
        trace.reset()
        let captured = service.captureWebAuthorInput(record: record, inputs: inputs)!
        check(trace.rows.count == 3 && trace.rows.filter { $0.0 == "project.json" }.count == 1, "cold capture reads own/source project once plus each actual dependency once")
        try write(json.replacingOccurrences(of: "\"speed\":7", with: "\"speed\":8"), "project.json", own)
        let old = service.parseWebProjectDescriptorCore(record: record, captured: captured)!
        check(old.defaultValueMap["speed"] == .number(7), "parser consumes captured bytes instead of reopening mutable files")
        check(old.staticContentSummary.usesServiceWorkerRegistration, "real origin-risk summary signal survives captured interpretation")
        trace.reset()
        let cold = await service.prepareWebPlaybackContext(for: record)!
        check(cold.descriptor.defaultValueMap["speed"] == .number(8) && trace.parseCount == 1 && trace.rows.count == 3, "real cold interpretation")
        check(cold.context.allowedNetworkHosts == ["cdn.example.test"], "launch carries normalized hosts from the same prepared author summary")
        trace.reset()
        _ = await service.prepareWebPlaybackContext(for: record)
        let ui = service.resolvedWebProjectDescriptor(for: record)!
        check(trace.rows.isEmpty && trace.parseCount == 0 && ui == cold.descriptor, "warm playback and UI share author memo without reading or scanning bytes")

        // A stale library projection still has a readable selected HTML entry.
        // A changed author declaration is not a second playback permission gate.
        try write("<html>other</html>", "other.html", own)
        try write(#"{"file":"other.html"}"#, "project.json", own)
        let retainedEntry = await service.prepareWebPlaybackContext(for: record)!
        check(retainedEntry.context.effectiveEntryURL == record.entryURL, "selected entry remains playable without recursive rediscovery")
        try write(json, "project.json", own)

        // Direct dependencies are revised by stat, including same-size/mtime
        // replacement. Missing and retargeted references invalidate too.
        _ = await service.prepareWebPlaybackContext(for: record)
        let dependency = own.appendingPathComponent("a.js")
        let oldDate = try fm.attributesOfItem(atPath: dependency.path)[.modificationDate] as! Date
        try write("WebAssembly.instantiateStreaming(fetch('addon.wasm'));", "a.js", own)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: dependency.path)
        trace.reset()
        let changed = await service.prepareWebPlaybackContext(for: record)!
        check(changed.descriptor.staticContentSummary.usesWASMStreaming && !changed.descriptor.staticContentSummary.usesServiceWorkerRegistration && trace.parseCount == 1, "dependency mutation cannot reuse old origin-risk facts")
        check(changed.context.allowedNetworkHosts.isEmpty, "new preparation cannot retain prior author network hosts")
        try write("<script src='late.js'></script>", "index.html", own)
        let missing = await service.prepareWebPlaybackContext(for: record)!
        check(missing.descriptor.staticContentSummary.hasUncertainUserPropertyUsage, "optional missing script remains playable")
        try write("WebAssembly.instantiateStreaming(fetch('addon.wasm'));", "late.js", own)
        let added = await service.prepareWebPlaybackContext(for: record)!
        check(added.descriptor.staticContentSummary.usesWASMStreaming, "newly available dependency invalidates missing observation")
        try write("navigator.serviceWorker.register('worker');", "target.js", own)
        let link = own.appendingPathComponent("linked.js")
        try fm.createSymbolicLink(at: link, withDestinationURL: own.appendingPathComponent("late.js"))
        try write("<script src='linked.js'></script>", "index.html", own)
        let firstLink = await service.prepareWebPlaybackContext(for: record)!
        check(!firstLink.descriptor.staticContentSummary.usesServiceWorkerRegistration, "first symlink target")
        try fm.removeItem(at: link); try fm.createSymbolicLink(at: link, withDestinationURL: own.appendingPathComponent("target.js"))
        let secondLink = await service.prepareWebPlaybackContext(for: record)!
        check(secondLink.descriptor.staticContentSummary.usesServiceWorkerRegistration, "retargeted dependency resolver outcome invalidates old profile")
        let addedFolder = own.appendingPathComponent("shaders")
        try fm.createDirectory(at: addedFolder, withIntermediateDirectories: true)
        trace.reset()
        let changedDirectory = await service.prepareWebPlaybackContext(for: record)!
        check(trace.parseCount == 1 && changedDirectory.descriptor.runtimeRiskFlags == [.serviceWorkerRegistration],
            "top-level revisions still invalidate the derived cache without introducing a playback profile signal")
        try fm.removeItem(at: addedFolder)
        trace.reset()
        let changedAgain = await service.prepareWebPlaybackContext(for: record)!
        check(trace.parseCount == 1 && changedAgain.descriptor.propertyDefinitions == changedDirectory.descriptor.propertyDefinitions,
            "ordinary directory deletion invalidates the descriptor without changing authored values")

        // The v23 wire field is still authoritative for an existing cache.
        // Pre-existing summaries allow these additive booleans to be absent.
        let stored = CachedWebProjectDescriptor(identity: inputs.cacheIdentity, fileRevisions: [], dependencyReferences: [],
            product: changedAgain.descriptor, isReusable: true)
        let manifest = SteamWorkshopWebAnalysisCacheManifest(version: 23, author: stored)
        var legacyManifest = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as! [String: Any]
        var author = legacyManifest["author"] as! [String: Any]
        var product = author["product"] as! [String: Any]
        var summary = product["staticContentSummary"] as! [String: Any]
        summary["usesIframeCrossFrameAccess"] = nil
        product["staticContentSummary"] = summary
        product["runtimeRiskFlags"] = ["highLoadStructure", "iframeCrossFrameAccess", "wasmUsage"]
        author["product"] = product
        legacyManifest["author"] = author
        let decoded = try JSONDecoder().decode(SteamWorkshopWebAnalysisCacheManifest.self,
            from: JSONSerialization.data(withJSONObject: legacyManifest))
        check(decoded.version == SteamWorkshopWebAnalysisCacheManifest.currentVersion
            && !decoded.author.product.staticContentSummary.usesIframeCrossFrameAccess
            && decoded.author.product.runtimeRiskFlags == [.highLoadStructure, .iframeCrossFrameAccess, .wasmUsage],
            "already valid v23 profile facts are not inferred anew from absent optional summary data")

        // Dependency-host definitions and shell presets remain distinct.
        try write(#"{"file":"index.html","general":{"properties":{"hostValue":{"type":"textinput","value":"host"}}}}"#, "project.json", host)
        try write("<html>host</html>", "index.html", host)
        var shell = record; shell.dependencyStatus = .available("host-id")
        shell.dependencyHostFolderURL = host; shell.entryURL = host.appendingPathComponent("index.html"); shell.hostRoot = host
        let pinned = await service.prepareWebPlaybackContext(for: shell)!
        check(pinned.descriptor.propertyDefinitions.map(\.key) == ["hostValue"] && pinned.descriptor.defaultValueMap["speed"] == .number(7), "host definitions plus shell preset")
        service.latest["host-id"] = record
        check(service.webPropertyDefinitionSource(for: shell)?.folderURL == host && service.builds.isEmpty, "pinned source does not rescan installed libraries")
        service.removingDownloadIDs = ["host-id"]
        check(service.admitWebAuthorPreparation(for: shell) == nil, "deleting host cannot admit a new reader")
        var ownWithoutHost = record
        ownWithoutHost.explicitDependencyID = "host-id"
        ownWithoutHost.dependencyStatus = .missing("host-id")
        check(service.canLaunchDownloadRecord(ownWithoutHost) && ownWithoutHost.requiredDependencyID == nil,
            "declared missing dependency leaves an own entry playable")
        let ownPreparation = await service.prepareWebPlaybackContext(for: ownWithoutHost)
        check(ownPreparation?.context.effectiveEntryURL == ownWithoutHost.entryURL
            && ownPreparation?.descriptor.propertyDefinitions.map(\.key) == ["speed"]
            && ownPreparation?.descriptor.resolvedEntryURL == ownWithoutHost.entryURL,
            "a deletion unrelated to the own entry cannot revoke its prepared projection")
        ownWithoutHost.entryURL = nil
        check(!service.canLaunchDownloadRecord(ownWithoutHost) && ownWithoutHost.requiredDependencyID == "host-id",
            "a shell with no entry remains dependent on the missing host")
        service.removingDownloadIDs = []

        // Language identity participates in both the parsed input and cache key.
        var fr = inputs; fr = .init(recordID: inputs.recordID, language: inputs.language, authorLanguageKeys: ["zz", "fr", "en"],
            propertySource: inputs.propertySource, ownFolderURL: inputs.ownFolderURL, ownProjectURL: inputs.ownProjectURL,
            dependencyEntryURL: inputs.dependencyEntryURL, dependencyFolderURL: inputs.dependencyFolderURL, candidateRoots: inputs.candidateRoots,
            dependencyRole: inputs.dependencyRole, dependencyItemID: inputs.dependencyItemID, entryURL: inputs.entryURL, rootURL: inputs.rootURL,
            analysisFileURL: inputs.analysisFileURL, authorSourceAvailable: inputs.authorSourceAvailable)
        let frInput = service.captureWebAuthorInput(record: record, inputs: fr)!
        check(service.parseWebProjectDescriptorCore(record: record, captured: frInput)!.propertyDefinitions[0].title == "First", "actual ordered language parser")
        check(fr.cacheIdentity != inputs.cacheIdentity, "secondary language changes cache identity")

        // Current overrides and exact-file bookmark authority are projected only
        // after the final await. They never come from the analysis cache.
        let authFolder = root.appendingPathComponent("authority"); try fm.createDirectory(at: authFolder, withIntermediateDirectories: true)
        try write(#"{"file":"index.html","general":{"properties":{"selected":{"type":"file","value":"bundled.png"},"speed":{"type":"slider","value":1}}}}"#, "project.json", authFolder)
        try write("<html></html>", "index.html", authFolder); try write("bundled", "bundled.png", authFolder)
        let external = root.appendingPathComponent("external.png"), peer = root.appendingPathComponent("peer.png")
        try Data("external".utf8).write(to: external); try Data("peer".utf8).write(to: peer)
        let authRecord = SteamWorkshopDownloadRecord(id: "authority", folderURL: authFolder, projectFileURL: authFolder.appendingPathComponent("project.json"), entryURL: authFolder.appendingPathComponent("index.html"))
        trace.reset(); let pause = Gate(); trace.parseGate = pause
        let preparing = Task { await service.prepareWebPlaybackContext(for: authRecord) }
        await pause.wait(); service.bookmarks["selected"] = external; service.overrides["speed"] = .number(9); pause.release.signal()
        let authority = await preparing.value
        check(authority!.context.resourceGrants.contains { $0.url == external && $0.kind == .file }, "latest bookmark grants exact file")
        check(!authority!.context.resourceGrants.contains { $0.allowsCanonicalURL(peer) }, "bookmark never grants sibling")
        let payload = try JSONSerialization.jsonObject(with: Data(authority!.context.propertyPayloadJSON!.utf8)) as! [String: [String: Any]]
        check(payload["selected"]?["value"] as? String == external.path && payload["speed"]?["value"] as? Double == 9, "latest payload agrees with grants and override")
        service.bookmarks = [:]; service.overrides = [:]; trace.reset()
        let revoked = await service.prepareWebPlaybackContext(for: authRecord)!
        check(!revoked.context.resourceGrants.contains { $0.url == external } && trace.rows.isEmpty, "warm author hit respects bookmark revocation without rescanning")

        // Changes during an optional read cannot turn playback into refusal.
        trace.reset(); let mutationGate = Gate(); trace.readGate = mutationGate
        let mutating = Task.detached {
            let reader = WebAuthorFileReader()
            let captured = service.captureWebAuthorInput(record: record, inputs: inputs, reader: reader)
            return (captured, reader.unstable)
        }
        await mutationGate.wait(); try write(json.replacingOccurrences(of: "\"speed\":7", with: "\"speed\":8"), "project.json", own); mutationGate.release.signal()
        let mutation = await mutating.value
        check(mutation.0 != nil && mutation.1, "changing source remains playable and invalidates derived reuse only")

        // A FIFO dependency must be rejected before a blocking read.
        trace.reset(); try write("<script src='pipe.js'></script>", "index.html", own)
        check(mkfifo(own.appendingPathComponent("pipe.js").path, 0o600) == 0, "FIFO fixture")
        let fifo = service.captureWebAuthorInput(record: record, inputs: inputs)!
        check(fifo.summary.hasUncertainUserPropertyUsage, "FIFO never blocks preparation and stays optional")

        // The actual registry retains the sole version token through a canceled
        // worker's join and transfers it until the playback consumer releases.
        let managed = service.steamDownloadLibraryRootURL.appendingPathComponent("Web/123456", isDirectory: true)
        try fm.createDirectory(at: managed, withIntermediateDirectories: true)
        try write(#"{"file":"index.html"}"#, "project.json", managed); try write("<html>managed</html>", "index.html", managed)
        let managedCommit = SteamWorkshopLibraryCommit(version: 3, workshopId: "123456", jobId: "fixture", attempt: 1,
            directoryName: "123456", manifestId: "1", contentDigest: String(repeating: "a", count: 64), contentType: "web",
            entryPath: "index.html", committedAt: Date(), generation: UUID().uuidString.lowercased())
        try JSONEncoder().encode(managedCommit).write(to: managed.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
        let managedRecord = SteamWorkshopDownloadRecord(id: "123456", folderURL: managed, projectFileURL: managed.appendingPathComponent("project.json"), entryURL: managed.appendingPathComponent("index.html"))
        let storage = SteamWorkshopLibraryTransaction.storageIdentity(containing: managed, libraryRoot: service.steamDownloadLibraryRootURL)!
        trace.reset(); let slow = Gate(); trace.readGate = slow
        let canceled = Task { await service.prepareWebPlaybackContext(for: managedRecord) }
        await slow.wait(); canceled.cancel()
        check(service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().contains(storage), "canceled actual reader keeps lifetime until join")
        slow.release.signal(); let canceledResult = await canceled.value
        check(canceledResult == nil && service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().isEmpty, "joined cancellation releases single token and publishes nothing")
        trace.reset()
        var result = await service.prepareWebPlaybackContext(for: managedRecord)
        check(result != nil && !service.steamLibraryVersionLeaseRegistry.beginReclamation(storage), "successful consumer holds resource version")
        result = nil
        check(service.steamLibraryVersionLeaseRegistry.beginReclamation(storage), "consumer release permits reclamation")
        check(service.admitWebAuthorPreparation(for: managedRecord) == nil, "retired version cannot acquire new token")

        // The typed payload owner serializes only dictionaries, arrays and
        // scalar leaves. Exercise the actual encoder and its original fallback.
        func object(_ json: String?) throws -> NSDictionary {
            try JSONSerialization.jsonObject(with: Data(json!.utf8)) as! NSDictionary
        }
        let typedRoot = try JSONSerialization.jsonObject(with: Data(#"{"general":{"properties":{"amount":{"type":"slider","value":0.75,"min":0,"max":2,"fraction":true,"precision":3,"step":0.3},"choice":{"type":"combo","value":"b","options":[{"label":"Alpha","value":"a"},{"label":"Beta","value":"b"}]},"enabled":{"type":"bool","value":true}}}}"#.utf8)) as! [String: Any]
        let typed = SteamWorkshopService.webPropertyDefinitions(projectRoot: typedRoot)
        let amount = typed.first { $0.key == "amount" }!
        check(amount.stepValue == 0.3 && amount.defaultValue == .number(0.75), "author step preserves an off-grid default")
        let edgeRoot: [String: Any] = ["general": ["properties": [
            "integer": ["type": "slider", "value": 1, "step": 5, "fraction": false],
            "inferred": ["value": 1, "step": 0.25],
            "choice": ["type": "combo", "value": 1, "step": 0.25],
            "boolean": ["type": "slider", "value": 1, "step": true],
            "negative": ["type": "slider", "value": 1, "step": -0.5],
            "integer-fractional": ["type": "slider", "value": 1, "step": 0.25, "fraction": false]
        ]]]
        let acceptedSteps = SteamWorkshopService.webPropertyDefinitions(projectRoot: edgeRoot)
            .compactMap { entry in entry.stepValue.map { (entry.key, $0) } }
        check(acceptedSteps.count == 1 && acceptedSteps.first?.0 == "integer" && acceptedSteps.first?.1 == 5,
            "only explicit compatible positive numeric slider steps enter the editor")
        let values = Dictionary(uniqueKeysWithValues: typed.map { ($0.key, $0.defaultValue) })
        let noBindings = SteamWorkshopService.WebAuthorBindingContext(candidateRoots: [], pathlikePresetValues: [:])
        let fullJSON = service.effectiveWebPropertiesJSONString(for: record, definitions: typed,
            valuesOverride: values, bindingContext: noBindings)
        let expected = #"{"amount":{"type":"slider","value":0.75,"min":0,"max":2,"fraction":true,"precision":3},"choice":{"type":"combo","value":"b","text":"Beta","options":[{"label":"Alpha","value":"a"},{"label":"Beta","value":"b"}]},"enabled":{"type":"bool","value":true}}"#
        let fullObject = try object(fullJSON)
        let expectedObject = try object(expected)
        check(fullObject == expectedObject, "complete typed payload preserves min/max/options and all values")
        let singleJSON = service.resolvedWebRuntimePropertyPayloadJSON(for: amount,
            runtimeValue: .number(0.75), binding: nil, visibleOptions: [])
        let singleObject = try object(singleJSON)
        check(singleObject == ["amount": expectedObject["amount"]!] as NSDictionary, "single-property payload keeps complete metadata")
        let fallbackJSON = SteamWorkshopService.webRuntimePropertyPayloadJSON(definitions: [], values: values)
        let fallbackObject = try object(fallbackJSON)
        let expectedFallback = try object(#"{"amount":{"type":"text","value":0.75,"options":[]},"choice":{"type":"text","value":"b","options":[]},"enabled":{"type":"text","value":true,"options":[]}}"#)
        check(fallbackObject == expectedFallback, "minimal fallback preserves the full typed value bag")
        let choice = typed.first { $0.key == "choice" }!
        let duplicate = SteamWorkshopService.webPropertyDefinitions(projectRoot: ["general": ["properties": [
            "choice": ["type": "slider", "value": 42]
        ]]]).first!
        let fallbackTyped = try object(SteamWorkshopService.webRuntimePropertyPayloadJSON(
            definitions: [choice, duplicate, amount], values: ["extra": .bool(false)],
            visibleOptionsByKey: ["choice": [choice.options[1], choice.options[0], choice.options[1]],
                                  "unused": choice.options]))
        let expectedTyped = try object(#"{"choice":{"type":"combo","value":"b","text":"Beta","options":[{"label":"Beta","value":"b"},{"label":"Alpha","value":"a"},{"label":"Beta","value":"b"}]},"amount":{"type":"slider","value":0.75,"min":0,"max":2,"fraction":true,"precision":3,"options":[]},"extra":{"type":"text","value":false,"options":[]}}"#)
        check(fallbackTyped == expectedTyped, "fallback keeps first definition, default, supplied option order and value-only keys")
        let pathBinding = ResolvedWebResourceBinding(key: choice.key, rawValue: "images/preview.png", kind: .pathlikePreset,
            fileType: nil, resolvedURL: nil, source: .unresolved, origin: .propertyDefinition)
        let pathChoice = try object(service.resolvedWebRuntimePropertyPayloadJSON(for: choice,
            runtimeValue: .string("images/preview.png"), binding: pathBinding, visibleOptions: [choice.options[0]]))
        let expectedPathChoice = try object(#"{"choice":{"type":"file","filetype":"image","value":"images/preview.png","options":[{"label":"Alpha","value":"a"}]}}"#)
        check(pathChoice == expectedPathChoice, "pathlike presets keep visible options without ordinary combo metadata")
        for invalid in [Double.nan, Double.infinity, -Double.infinity] {
            check(service.resolvedWebRuntimePropertyPayloadJSON(for: amount, runtimeValue: .number(invalid),
                binding: nil, visibleOptions: []) == nil, "single-property nonfinite value still fails serialization")
            check(SteamWorkshopService.webRuntimePropertyPayloadJSON(definitions: [], values: ["amount": .number(invalid)]) == nil,
                "minimal fallback does not repair nonfinite values")
            check(service.effectiveWebPropertiesJSONString(for: record, definitions: [amount],
                valuesOverride: ["amount": .number(invalid)], bindingContext: noBindings) == nil,
                "full bag and fallback both reject nonfinite values")
            for field in ["min", "max", "options"] {
                var raw: [String: Any] = ["type": "slider", "value": 0.75]
                if field == "options" { raw[field] = [["label": "invalid", "value": invalid]] }
                else { raw[field] = invalid }
                let bad = SteamWorkshopService.webPropertyDefinitions(projectRoot: ["general": ["properties": ["amount": raw]]])[0]
                check(service.resolvedWebRuntimePropertyPayloadJSON(for: bad, runtimeValue: bad.defaultValue,
                    binding: nil, visibleOptions: bad.options) == nil, "single invalid metadata still fails serialization")
                check(SteamWorkshopService.webRuntimePropertyPayloadJSON(definitions: [bad], values: ["amount": bad.defaultValue],
                    visibleOptionsByKey: ["amount": bad.options]) == nil, "fallback encoder still rejects invalid typed metadata")
                let repaired = service.effectiveWebPropertiesJSONString(for: record, definitions: [bad],
                    valuesOverride: ["amount": .number(0.75)], bindingContext: noBindings)
                let repairedObject = try object(repaired)
                let expectedMinimal = try object(#"{"amount":{"type":"text","value":0.75,"options":[]}}"#)
                check(repairedObject == expectedMinimal, "invalid optional metadata retains the original minimal-value fallback")
            }
        }
        let mixedRoot = try JSONSerialization.jsonObject(with: Data(#"""
        {"general":{"properties":{
          "notice":{"type":"text","value":"Heading","options":[{"label":"Unused","value":"n","condition":"mode.text == 'Automatic'"}]},
          "section":{"type":"group","value":"Group","options":[{"label":"Unused","value":"g","condition":"enabled.value"}]},
          "enabled":{"type":"bool","value":true},
          "mode":{"type":"combo","value":"auto","options":[{"label":"Automatic","value":"auto","condition":"enabled.value == false"},{"label":"Custom","value":"custom"}]},
          "dependent":{"type":"combo","value":"yes","options":[{"label":"Matches","value":"yes","condition":"mode.text == 'Automatic'"},{"label":"Other","value":"no","condition":"mode.text == 'Custom'"}]}
        }}}
        """#.utf8)) as! [String: Any]
        let mixed = SteamWorkshopService.webPropertyDefinitions(projectRoot: mixedRoot)
        var mixedValues = Dictionary(uniqueKeysWithValues: mixed.map { ($0.key, $0.defaultValue) })
        var optionWork: [String: [String: Int]] = [:]
        trace.reset()
        let mixedObject = try object(service.effectiveWebPropertiesJSONString(for: record, definitions: mixed,
            valuesOverride: mixedValues, bindingContext: noBindings))
        optionWork["mixed"] = trace.optionsByKey
        let mixedExpected = try object(#"{"enabled":{"type":"bool","value":true},"mode":{"type":"combo","value":"auto","text":"Automatic","options":[{"label":"Custom","value":"custom"}]},"dependent":{"type":"combo","value":"yes","text":"Matches","options":[{"label":"Matches","value":"yes"}]}}"#)
        check(mixedObject == mixedExpected, "static controls are omitted while hidden selected text drives cross-property options")
        mixedValues["mode"] = .string("custom")
        trace.reset()
        let changedObject = try object(service.effectiveWebPropertiesJSONString(for: record, definitions: mixed,
            valuesOverride: mixedValues, bindingContext: noBindings))
        optionWork["changed"] = trace.optionsByKey
        let changedExpected = try object(#"{"enabled":{"type":"bool","value":true},"mode":{"type":"combo","value":"custom","text":"Custom","options":[{"label":"Custom","value":"custom"}]},"dependent":{"type":"combo","value":"yes","text":"Matches","options":[{"label":"Other","value":"no"}]}}"#)
        check(changedObject == changedExpected, "a new value updates dependent options without replacing hidden selected text")

        let staticDefinitions = mixed.filter { $0.kind == .label || $0.kind == .group }
        let staticValues = Dictionary(uniqueKeysWithValues: staticDefinitions.map { ($0.key, $0.defaultValue) })
        trace.reset()
        let staticObject = try object(service.effectiveWebPropertiesJSONString(for: record, definitions: staticDefinitions,
            valuesOverride: staticValues, bindingContext: noBindings))
        optionWork["static"] = trace.optionsByKey
        let staticExpected = try object(#"{"notice":{"type":"text","value":"Heading","options":[]},"section":{"type":"text","value":"Group","options":[]}}"#)
        check(staticObject == staticExpected, "all-static definitions preserve the original runtime-value fallback")
        trace.reset()
        let emptyObject = try object(service.effectiveWebPropertiesJSONString(for: record, definitions: [],
            valuesOverride: [:], bindingContext: noBindings))
        optionWork["empty"] = trace.optionsByKey
        check(emptyObject == NSDictionary(), "empty definitions and values still encode an empty object")

        try write("fixture", "preview.png", own)
        let presetBindings = SteamWorkshopService.WebAuthorBindingContext(
            candidateRoots: [.init(source: .recordFolder, url: own)],
            pathlikePresetValues: ["background_image": .string("preview.png")])
        trace.reset()
        let presetObject = try object(service.effectiveWebPropertiesJSONString(for: record, definitions: [],
            valuesOverride: ["background_image": .string("preview.png")], bindingContext: presetBindings))
        optionWork["preset"] = trace.optionsByKey
        let presetExpected: NSDictionary = ["background_image": ["type": "file", "filetype": "image",
            "value": own.appendingPathComponent("preview.png").path]]
        check(presetObject == presetExpected, "a definition-free pathlike preset keeps its bound file payload")

        let fallbackDefinitions = SteamWorkshopService.webPropertyDefinitions(projectRoot: ["general": ["properties": [
            "background_image": ["type": "text", "value": "authored label"],
            "badMetadata": ["type": "slider", "value": 1, "min": Double.infinity]
        ]]])
        let combinedBindings = SteamWorkshopService.WebAuthorBindingContext(
            candidateRoots: presetBindings.candidateRoots,
            pathlikePresetValues: ["background_image": .string("preview.png"), "overlay_image": .string("preview.png")])
        let combinedFallback = try object(service.effectiveWebPropertiesJSONString(for: record,
            definitions: fallbackDefinitions, valuesOverride: [:], bindingContext: combinedBindings))
        let combinedExpected = [
            "background_image": ["type": "text", "value": "authored label", "options": []],
            "badMetadata": ["type": "text", "value": 1, "options": []],
            "overlay_image": ["type": "text", "value": own.appendingPathComponent("preview.png").path, "options": []]
        ] as NSDictionary
        check(combinedFallback == combinedExpected,
            "metadata failure keeps the original label and the resolved definition-free path in the minimal fallback")


        let file = own.appendingPathComponent("water.png")
        try write("fixture", "water.png", own)
        let pathContext = SteamWorkshopService.WebAuthorBindingContext(candidateRoots: [.init(source: .recordFolder, url: own)],
            pathlikePresetValues: ["  IMÁGEN  ": .string("preview.png")])
        let pathDefs = SteamWorkshopService.webPropertyDefinitions(projectRoot: ["general": ["properties": [
            "imágen": ["type": "textinput", "value": "preview.png"],
            "caption": ["type": "textinput", "value": "Quiet sea 静かな海 🌊"],
            "heading": ["type": "textinput", "value": "Nightfall"],
            "choice": ["type": "file", "value": "preview.png"]
        ]]])
        let latest: [String: SteamWorkshopWebPropertyValue] = ["imágen": .string("water.png")]
        trace.reset()
        let fromCurrent = try object(service.effectiveWebPropertiesJSONString(for: record, definitions: pathDefs,
            valuesOverride: latest, bindingContext: pathContext))
        check(trace.pathlikeKeyBuildCount == 1, "payload builds captured pathlike keys once, not once per text")
        check((fromCurrent["imágen"] as? NSDictionary)?["value"] as? String == file.path
            && (fromCurrent["caption"] as? NSDictionary)?["value"] as? String == "Quiet sea 静かな海 🌊"
            && (fromCurrent["choice"] as? NSDictionary)?["value"] as? String == own.appendingPathComponent("preview.png").path,
            "normalized membership retains current path, unrelated text and typed file semantics")
        trace.reset()
        let currentGrants = service.resolvedWebResourceGrants(for: record, definitions: pathDefs,
            valuesOverride: latest, effectiveRootURL: own, bindingContext: pathContext)
        check(trace.pathlikeKeyBuildCount == 1 && currentGrants.contains { $0.kind == .file && $0.url == file },
            "grant projection reuses only authored membership, while resolving the actual current file")
        trace.reset()
        _ = service.effectiveWebPropertiesJSONString(for: record, definitions: pathDefs,
            valuesOverride: latest, bindingContext: noBindings)
        check(trace.pathlikeKeyBuildCount == 0, "an empty captured set does not need to be built")
        // Compare the actual payload across isolated fixture roots after its full path assertion.
        var projectedPreset = presetObject["background_image"] as! [String: Any]
        projectedPreset["value"] = String((projectedPreset["value"] as! String).dropFirst(own.path.count))
        let optionProjection = try JSONSerialization.data(withJSONObject: ["mixed": mixedObject,
            "changed": changedObject, "static": staticObject, "empty": emptyObject,
            "preset": ["background_image": projectedPreset]], options: [.sortedKeys])
        let work = try JSONSerialization.data(withJSONObject: optionWork, options: [.sortedKeys])
        print("web-option-payload-projection:" + String(decoding: optionProjection, as: UTF8.self))
        print("web-option-work:" + String(decoding: work, as: UTF8.self))
        let projection = try JSONSerialization.data(withJSONObject: ["full": fullObject, "single": singleObject,
            "fallback": fallbackObject, "nonfiniteCases": 3, "metadataCases": 9], options: [.sortedKeys])
        print("web-json-payload-projection:" + String(decoding: projection, as: UTF8.self))
        print("web-author-preparation-pass")
    }
}
'''


TEXT_PERSISTENCE_CHECKS = r'''
@MainActor func checkExactTextPersistence(in directory: URL) throws {
    let service = SteamWorkshopService(), engine = WallpaperEngine.shared
    let project = directory.appendingPathComponent("text-project.json")
    let record = SteamWorkshopDownloadRecord(id: "text-persistence", folderURL: directory,
        projectFileURL: project, entryURL: directory.appendingPathComponent("index.html"))
    let baseline = "\u{00E9}", edit = "e\u{0301}"
    let rows: [String: [String: Any]] = [
        "caption": ["type": "textinput", "value": baseline], "presetNote": ["type": "textinput", "value": ""],
        "full": ["type": "textinput", "value": baseline], "choice": ["type": "combo", "value": baseline],
        "dependent": ["type": "bool", "value": true, "condition": "full.value === 'other'"]
    ]
    try JSONSerialization.data(withJSONObject: ["general": ["properties": rows], "preset": ["presetNote": baseline]]).write(to: project)
    let definitions = Dictionary(uniqueKeysWithValues: service.webPropertyDefinitions(for: record).map { ($0.key, $0) })
    let suiteKey = "SteamWorkshop.webPropertyOverrides." + record.id
    service.usesDurableTextOverrides = true
    engine.targets[record.id] = [.init(rootURL: directory)]
    defer { engine.targets.removeValue(forKey: record.id); service.defaults.removeObject(forKey: suiteKey) }

    func delivered(_ key: String) throws -> String {
        let bag = try JSONSerialization.jsonObject(with: Data(engine.payloads.last!.utf8)) as! [String: [String: Any]]
        return bag[key]!["value"] as! String
    }
    service.previewWebPropertyValue(.string(edit), for: definitions["caption"]!, record: record)
    let preview = try delivered("caption")
    check(preview.utf8.elementsEqual(edit.utf8) && service.defaults.data(forKey: suiteKey) == nil,
          "a raw spelling can preview without writing an override")
    for key in ["caption", "presetNote", "full"] {
        let before = engine.payloads.count
        service.updateWebPropertyValue(.string(edit), for: definitions[key]!, record: record)
        let text = try delivered(key)
        let disk = try JSONDecoder().decode([String: SteamWorkshopWebPropertyValue].self,
            from: service.defaults.data(forKey: suiteKey) ?? Data("{}".utf8))
        let current = service.currentWebPropertyValue(for: definitions[key]!, record: record).stringValue
        check(disk[key]?.stringValue?.utf8.elementsEqual(edit.utf8) == true
            && current?.utf8.elementsEqual(edit.utf8) == true && text.utf8.elementsEqual(edit.utf8)
            && engine.payloads.count == before + 1, "persist and deliver exact raw text for \(key)")
    }
    let first = engine.payloads.count
    service.updateWebPropertyValue(.string(edit), for: definitions["choice"]!, record: record)
    let choice = try delivered("choice")
    check(service.webPropertyOverrides(for: record)["choice"] == nil && choice.utf8.elementsEqual(baseline.utf8)
        && engine.payloads.count == first + 1, "Combo default keeps its existing typed comparison")
    for key in ["caption", "presetNote", "full"] {
        service.updateWebPropertyValue(.string(baseline), for: definitions[key]!, record: record)
        check(service.webPropertyOverrides(for: record)[key] == nil, "the exact default removes just its override")
    }
    check(service.defaults.data(forKey: suiteKey) == nil, "the empty override domain is removed")
}
'''


def harness_source() -> str:
    api = (CORE / 'SteamWorkshopAPIModels.swift').read_text()
    props = (WEB / 'SteamWorkshopService+WebProperties.swift').read_text()
    risk = (WEB / 'SteamWorkshopWebResolvedRuntimeRiskFlags.swift').read_text()
    grant = (ROOT / 'MyWallpaperX/Core/SteamWorkshopWeb/Host/WebWallpaperHostTypes.swift').read_text()
    bridge = (ROOT / 'MyWallpaperX/Core/SteamWorkshopWeb/Host/DedicatedWebWallpaperHostPlaceholderAdapter+RuntimeBridge.swift').read_text()
    pieces = [SUPPORT, (ROOT / 'MyWallpaperX/Core/WorkshopProperties/WorkshopPropertyColor.swift').read_text(),
        (ROOT / 'MyWallpaperX/Core/WorkshopProperties/WorkshopPropertyDisplayResolver.swift').read_text(),
        'enum DedicatedWebWallpaperHostPlaceholderAdapter {\n' + source_block(bridge, 'static func normalizedNetworkBridgeHost(') + '\n}']
    query = (CORE / 'Browse/SteamWorkshopQueryClient.swift').read_text()
    pieces += [source_block(query, 'nonisolated struct ' + name + ':') for name in ('SteamWorkshopStagingLeaseIdentity', 'SteamWorkshopStagedReceipt')]
    pieces += [source_block(api, 'nonisolated struct ' + name + ':') for name in ('SteamWorkshopProjectGeneral', 'SteamWorkshopProject')]
    pieces.append(source_block(grant, 'nonisolated struct WebWallpaperResourceGrant'))
    reclamation = (CORE / 'Library/SteamWorkshopService+LibraryReclamation.swift').read_text()
    front = (WEB / 'SteamWorkshopService+WebValidation.swift').read_text()
    record = (WEB / 'SteamWorkshopDownloadRecord+Web.swift').read_text()
    access = (CORE / 'Downloads/SteamWorkshopService+DownloadAccessors.swift').read_text()
    pieces += ['nonisolated extension SteamWorkshopDownloadRecord {\n' + '\n'.join(
        [method((CORE / 'SteamWorkshopModels.swift').read_text(), 'var requiredDependencyID:'), method(record, 'var isDependencyBackedWeb:')]) + '\n}']
    pieces += ['extension SteamWorkshopService {\n' + method(front, 'func webLaunchEntryIsValid(') + '\n' + method(access, 'func canLaunchDownloadRecord(') + '\n' + method(access, 'func cachedCanLaunchDownloadRecord(') + '\n}']
    visible_options = method(props, 'nonisolated func visibleWebPropertyOptions(')
    assert visible_options.count('        definition.options.filter') == 1
    visible_options = visible_options.replace('        definition.options.filter',
        '        trace.options(definition.key)\n        return definition.options.filter', 1)
    pieces += ['extension SteamWorkshopService {\n' + method(reclamation, 'func libraryVersionLifetime(recordID:') + '\n' + visible_options + '\n' + method(props, 'nonisolated func shouldDisplayWebProperty(') + '\n' + method(risk, 'nonisolated static func webOriginRiskFlags(') + '\n}']
    for name in FILES:
        text = (WEB / name).read_text()
        if name == 'SteamWorkshopService+WebAuthorInput.swift':
            marker = "var pathlikeKeys: Set<String> { Self.normalizedPathlikeKeys("
            assert text.count(marker) == 1
            text = text.replace(marker, "var pathlikeKeys: Set<String> { trace.pathlikeKeys(); return Self.normalizedPathlikeKeys(", 1)
            receipt = '        if !revision.isCurrent { unstable = true }'
            summary_receipt = '        trace.record(url, size > 1024 * 1024 ? maximum : size, false)\n' + receipt
            project_receipt = '        trace.record(url, data.count, false)\n' + receipt
            spans = text.split(receipt, 2)
            assert len(spans) == 3
            text = spans[0] + summary_receipt + spans[1] + project_receipt + spans[2]
        if name == 'SteamWorkshopWebResolvedRuntimeModels.swift':
            text = text.replace('        let sourceRoot = Self.loadWebProjectRootStatic(data:', '        trace.parse()\n        let sourceRoot = Self.loadWebProjectRootStatic(data:', 1)
        pieces.append(text)
    return '\n'.join(pieces) + CHECKS


def run_harness(test: unittest.TestCase, source_text: str, sentinel: str, *, with_library: bool = True,
                extra_sources: tuple[Path, ...] = ()) -> str:
    with tempfile.TemporaryDirectory(prefix='mwx-web-author-') as directory:
        task = Path(directory)
        source = task / 'Harness.swift'; source.write_text(source_text)
        library = [p for p in LIBRARY_SOURCES if with_library and p.name in {
            'ScenePlaybackSource.swift', 'SteamWorkshopStorageTree.swift',
            'ScenePkgReader.swift',
            'DaemonNewlineJSON.swift', 'PlaybackResourceLifetime.swift', 'SteamServiceProtocol.swift',
            'SteamWorkshopLibraryTransaction.swift',
            'SteamWorkshopLibraryTransaction+FailedVisibility.swift',
            'SteamWorkshopLibraryPublication.swift', 'SteamWorkshopLibraryVersionLease.swift'}]
        command = ['xcrun', 'swiftc', '-swift-version', '6', '-strict-concurrency=complete', '-D', 'DEBUG', '-parse-as-library',
            *map(str, library), *map(str, extra_sources), str(source),
            '-module-cache-path', str(task / 'modules'), '-o', str(task / 'harness')]
        result = subprocess.run(command, capture_output=True, text=True, timeout=120)
        test.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        home = task / 'home'; home.mkdir()
        result = subprocess.run([str(task / 'harness')], cwd=task,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)), capture_output=True, text=True, timeout=45)
        test.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        test.assertIn(sentinel, result.stdout)
        return result.stdout


class WebAuthorPreparationTests(unittest.TestCase):
    def test_real_author_pipeline(self):
        output = run_harness(self, harness_source(), 'web-author-preparation-pass')
        print(output, end='')
        observations = json.loads(next(line.removeprefix('web-option-work:') for line in output.splitlines()
            if line.startswith('web-option-work:')))
        budgets = {'mixed': {'enabled': 1, 'mode': 1, 'dependent': 1},
                   'changed': {'enabled': 1, 'mode': 1, 'dependent': 1},
                   'static': {}, 'empty': {}, 'preset': {}}
        self.assertEqual(observations.keys(), budgets.keys())
        for scenario, calls in observations.items():
            for key, count in calls.items():
                with self.subTest(scenario=scenario, property=key):
                    self.assertGreaterEqual(count, 0, output)
                    self.assertLessEqual(count, budgets[scenario].get(key, 0), output)

if __name__ == '__main__': unittest.main()

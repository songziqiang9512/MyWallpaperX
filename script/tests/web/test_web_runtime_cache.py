"""Production warm analysis reuse, nonblocking save and publication CAS.

No parser substitutes: the shared harness compiles the real capture, JSON,
properties, assembly and playback preparation. Gates pause staging/rename only.
"""
from __future__ import annotations

import json
import unittest
from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_author_preparation import CHECKS, TEXT_PERSISTENCE_CHECKS, WEB, harness_source as author_source, run_harness

CACHE_CHECKS = r'''
@main enum CacheHarness {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("author"); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        let project = #"{"file":"index.html","general":{"properties":{"speed":{"type":"slider","value":1,"min":0,"max":20,"step":0.3},"selected":{"type":"file","value":"bundled.png"}}},"preset":{"speed":7}}"#
        try write(project, "project.json"); try write("<script src='a.js'></script>", "index.html"); try write("properties.fps", "a.js")
        try write("bundled", "bundled.png")
        let external = root.appendingPathComponent("external.png"), peerFileURL = root.appendingPathComponent("peer.png")
        try Data("external".utf8).write(to: external); try Data("peer".utf8).write(to: peerFileURL)
        let record = SteamWorkshopDownloadRecord(id: "cached", folderURL: folder,
            projectFileURL: folder.appendingPathComponent("project.json"), entryURL: folder.appendingPathComponent("index.html"))
        let service = SteamWorkshopService(); service.steamDownloadLibraryRootURL = root.appendingPathComponent("library")
        trace.reset(); let backgroundWrite = Gate(); cacheStaging.gate = backgroundWrite
        let cold = await service.prepareWebPlaybackContext(for: record)!
        await backgroundWrite.wait()
        check(!fm.fileExists(atPath: service.webAnalysisCacheFileURL(for: record).path), "playback preparation returns while optional cache publication is blocked")
        cacheStaging.gate = nil; backgroundWrite.release.signal()
        check(cold.descriptor.defaultValueMap["speed"] == .number(7) && trace.parseCount == 1, "real cold parser and final projection")
        check(trace.rows.count == 3, "cold capture plus parse plus save performs one actual read per author file")
        let analysisURL = service.webAnalysisCacheFileURL(for: record)
        func waitForAnalysis(expectedSpeed: Double = 7, at url: URL? = nil) async throws -> Data {
            for _ in 0..<200 {
                if let data = try? Data(contentsOf: url ?? analysisURL),
                   let manifest = try? JSONDecoder().decode(SteamWorkshopWebAnalysisCacheManifest.self, from: data),
                   manifest.version == SteamWorkshopWebAnalysisCacheManifest.currentVersion,
                   manifest.author.product.defaultValueMap["speed"] == .number(expectedSpeed) { return data }
                try await Task.sleep(for: .milliseconds(10))
            }
            fatalError("analysis writer did not finish")
        }
        let analysisOriginal = try await waitForAnalysis()
        // A real first editor read parses and memoizes before optional disk
        // publication, then playback reuses that author product with live edits.
        let uiRecord = SteamWorkshopDownloadRecord(id: "ui-first", folderURL: folder,
            projectFileURL: record.projectFileURL, entryURL: record.entryURL)
        let uiURL = service.webAnalysisCacheFileURL(for: uiRecord)
        let uiOwner = SteamWorkshopWebRuntimeCachePublication.shared
        let previousUIWrite = uiOwner.begin(key: uiURL.path)
        let uiStaging = Gate(); cacheStaging.gate = uiStaging; trace.reset()
        let uiCold = service.resolvedWebProjectDescriptor(for: uiRecord)!
        await uiStaging.wait()
        check(uiCold == cold.descriptor && trace.parseCount == 1 && trace.rows.count == 3
            && service.webProjectDescriptorCache[uiRecord.id]?.product == uiCold
            && !uiOwner.isCurrent(previousUIWrite) && !fm.fileExists(atPath: uiURL.path),
            "fresh editor retains the author memo and supersedes only its own optional publication")
        cacheStaging.gate = nil; uiStaging.release.signal()
        _ = try await waitForAnalysis(at: uiURL)
        service.overrides["speed"] = .number(13)
        trace.reset()
        let uiPlayback = await service.prepareWebPlaybackContext(for: uiRecord)!
        let uiPayload = try JSONSerialization.jsonObject(with: Data(uiPlayback.context.propertyPayloadJSON!.utf8))
            as! [String: [String: Any]]
        check(uiPlayback.descriptor == uiCold && uiPayload["speed"]?["value"] as? Double == 13
            && trace.rows.isEmpty && trace.parseCount == 0,
            "playback reuses the editor author product but assembles the current payload")
        service.overrides = [:]

        var legacyManifest = try JSONSerialization.jsonObject(with: analysisOriginal) as! [String: Any]
        var legacyAuthor = legacyManifest["author"] as! [String: Any]
        var legacyProduct = legacyAuthor["product"] as! [String: Any]
        // Original v23 shape before the unconsumed diagnostics were retired.
        legacyProduct["propertySource"] = ["kind": "ownProject"]
        legacyProduct["sourceKind"] = "ownProject"
        legacyProduct["declaredEntryRelativePath"] = "index.html"
        legacyProduct["entrySource"] = "declaredProjectEntry"
        legacyProduct["localization"] = ["ui_header": "Legacy labels"]
        legacyProduct["presetOverrides"] = ["speed": ["kind": "number", "number": 7]]
        legacyProduct["hostCapabilitySnapshot"] = [
            "userPropertiesLevel": "basic", "generalProperties": ["applyListenerLevel": "basic", "fpsLevel": "basic"],
            "directoryNotificationsLevel": "placeholder", "audioListenerLevel": "basic", "audioStreamLevel": "basic",
            "media": ["statusLevel": "basic", "propertiesLevel": "basic", "thumbnailLevel": "basic",
                "timelineLevel": "basic", "playbackLevel": "basic"],
            "pluginBridgeLevel": "placeholder", "rgbBridgeLevel": "placeholder",
            "pauseBridgeLevel": "basic", "volumeBridgeLevel": "basic"
        ]
        legacyProduct["sampleStructure"] = "propertyDrivenHTMLWeb"
        legacyAuthor["product"] = legacyProduct
        legacyManifest["author"] = legacyAuthor
        let legacyData = try JSONSerialization.data(withJSONObject: legacyManifest)
        try legacyData.write(to: analysisURL)
        service.webProjectDescriptorCache = [:]; trace.reset()
        let retainedTicket = uiOwner.begin(key: analysisURL.path)
        let legacyUI = service.resolvedWebProjectDescriptor(for: record)
        check(legacyUI == cold.descriptor && service.webProjectDescriptorCache[record.id]?.product == legacyUI
            && uiOwner.isCurrent(retainedTicket) && trace.rows.isEmpty && trace.parseCount == 0,
            "an editor disk hit is memoized without acquiring a write ticket or reading author bytes")
        check(service.resolvedWebProjectDescriptor(for: record) == legacyUI && uiOwner.isCurrent(retainedTicket)
            && trace.rows.isEmpty && trace.parseCount == 0,
            "an editor memo hit also leaves the existing write ticket alone")
        service.webProjectDescriptorCache = [:]; trace.reset()
        let legacyWarm = await service.prepareWebPlaybackContext(for: record)
        check(legacyWarm.map { $0 == cold } == true && trace.rows.isEmpty && trace.parseCount == 0,
            "old v23 diagnostics are ignored without decoding author files or changing the prepared payload")
        check(!uiOwner.isCurrent(retainedTicket), "playback still acquires its own publication ticket before reading disk")
        try analysisOriginal.write(to: analysisURL)
        trace.reset(); ProjectionWork.reset()
        let warmMemo = await service.prepareWebPlaybackContext(for: record)!
        check(cold == warmMemo && trace.rows.isEmpty && trace.parseCount == 0, "memo warm performs no author byte reads or scan")
        check(ProjectionWork.bindings == 4 && ProjectionWork.fallbacks == 0,
            "two current properties resolve once for values/payload and once for actual grants, without eager fallback JSON")
        let selected = warmMemo.descriptor.propertyDefinitions.first { $0.key == "selected" }!
        WallpaperEngine.shared.targets[record.id] = [.init(rootURL: record.folderURL)]; ProjectionWork.reset()
        service.previewWebPropertyValue(.string(external.path), for: selected, record: record)
        check(ProjectionWork.bindings == 3 && ProjectionWork.fallbacks == 0,
            "preview resolves the changed value once, then current grant definitions independently")
        let preview = try JSONSerialization.jsonObject(with: Data(WallpaperEngine.shared.payloads.last!.utf8)) as! [String: [String: Any]]
        check(preview["selected"]?["value"] as? String == external.path
            && !WallpaperEngine.shared.currentWebResourceGrants.contains { $0.allowsCanonicalURL(external) },
            "preview value is delivered without granting an unbookmarked external path")
        ProjectionWork.reset()
        service.updateWebPropertyValue(.string(external.path), for: selected, record: record)
        check(ProjectionWork.bindings == 3 && ProjectionWork.fallbacks == 0,
            "commit consumes its one current value binding without a payload re-resolution")
        let committedPayload = try JSONSerialization.jsonObject(with: Data(WallpaperEngine.shared.payloads.last!.utf8)) as! [String: [String: Any]]
        check((committedPayload as NSDictionary) == (preview as NSDictionary), "actual preview and commit preserve the complete delta payload")
        WallpaperEngine.shared.targets.removeAll(); service.overrides = [:]
        ProjectionWork.reset()
        let emptyPayload = service.effectiveWebPropertiesJSONString(for: record, definitions: [], valuesOverride: [:])
        check(emptyPayload == "{}" && ProjectionWork.fallbacks == 1,
            "empty payload still uses the original fallback only when returned")
        service.webProjectDescriptorCache = [:]; trace.reset()
        let warm = await service.prepareWebPlaybackContext(for: record)!
        check(cold == warm && trace.rows.isEmpty && trace.parseCount == 0, "disk warm reuses author analysis without scanning dependencies")
        // Exercise the actual property actions. Persistence/bookmark and live
        // player delivery remain the harness's existing controlled leaves.
        let speed = warm.descriptor.propertyDefinitions.first { $0.key == "speed" }!
        check(speed.stepValue == 0.3, "the warm author cache retains the declared slider step")
        let authorMemo = service.webProjectDescriptorCache[record.id]
        check(authorMemo != nil, "warm preparation has a reusable author memo")
        trace.reset()
        service.updateWebPropertyValue(.number(11), for: speed, record: record)
        check(service.webProjectDescriptorCache[record.id] == authorMemo, "property update retains author-only memo")
        service.bookmarks["selected"] = external
        let updated = await service.prepareWebPlaybackContext(for: record)!
        let updatedJSON = try JSONSerialization.jsonObject(with: Data(updated.context.propertyPayloadJSON!.utf8)) as! [String: [String: Any]]
        check(updatedJSON["speed"]?["value"] as? Double == 11 && updated.descriptor == cold.descriptor
            && trace.rows.isEmpty && trace.parseCount == 0, "actual property update keeps next preparation warm with latest override")
        check(updatedJSON["selected"]?["value"] as? String == external.path
            && updated.context.resourceGrants.contains { $0.url == external && $0.kind == .file }
            && !updated.context.resourceGrants.contains { $0.allowsCanonicalURL(peerFileURL) }, "warm author cannot cache bookmark payload or widen exact-file grants")
        service.resetWebPropertyValues(for: record)
        check(service.webProjectDescriptorCache[record.id] == authorMemo, "property reset retains author-only memo")
        trace.reset()
        let reset = await service.prepareWebPlaybackContext(for: record)!
        let resetJSON = try JSONSerialization.jsonObject(with: Data(reset.context.propertyPayloadJSON!.utf8)) as! [String: [String: Any]]
        check(resetJSON["speed"]?["value"] as? Double == 7 && trace.rows.isEmpty && trace.parseCount == 0
            && !reset.context.resourceGrants.contains { $0.url == external }, "actual reset clears current override/bookmark while author remains warm")
        let inputs = service.webRuntimeCacheManifestInputs(for: record)
        for missing in [false, true] {
            if missing { try fm.removeItem(at: analysisURL) } else { try Data("corrupt".utf8).write(to: analysisURL) }
            check(SteamWorkshopService.loadCachedAnalysisDescriptor(inputs: inputs) == nil, "missing/corrupt analysis is a cache miss, not a playback refusal")
            try analysisOriginal.write(to: analysisURL)
        }
        for wrongVersion in [false, true] {
            var json = try JSONSerialization.jsonObject(with: analysisOriginal) as! [String: Any]
            if wrongVersion { json["version"] = 22 }
            else {
                var author = json["author"] as! [String: Any]
                var identity = author["identity"] as! [String: Any]
                identity["languageKeys"] = ["different"]; author["identity"] = identity; json["author"] = author
            }
            try JSONSerialization.data(withJSONObject: json).write(to: analysisURL)
            check(SteamWorkshopService.loadCachedAnalysisDescriptor(inputs: inputs) == nil, "schema/ordered locale changes invalidate derived analysis")
            try analysisOriginal.write(to: analysisURL)
        }
        // Same size and mtime still changes ctime/replacement identity.
        let projectURL = record.projectFileURL!
        let oldDate = try fm.attributesOfItem(atPath: projectURL.path)[.modificationDate] as! Date
        try write(project.replacingOccurrences(of: "\"speed\":7", with: "\"speed\":8"), "project.json")
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: projectURL.path)
        // Saving an already captured author is optional derived work, even if
        // the source changes before publication. Its actual consumer decides
        // whether the hint is current; the writer does not reread dependencies.
        let oldAuthor = try JSONDecoder().decode(SteamWorkshopWebAnalysisCacheManifest.self, from: analysisOriginal).author
        try fm.removeItem(at: analysisURL)
        let staleTicket = SteamWorkshopWebRuntimeCachePublication.shared.begin(key: analysisURL.path)
        SteamWorkshopService.saveWebAnalysisCache(oldAuthor, inputs: inputs, publication: staleTicket)
        _ = try await waitForAnalysis()
        check(SteamWorkshopService.loadCachedAnalysisDescriptor(inputs: inputs) == nil,
            "published old hint is a miss after current author changes")
        service.webProjectDescriptorCache = [:]
        trace.reset()
        let edited = await service.prepareWebPlaybackContext(for: record)!
        check(edited.descriptor.defaultValueMap["speed"] == .number(8), "stat revisions reject stale same-size/mtime author input")
        check(trace.parseCount == 1, "stale hint returns to the actual parser for current author input")

        _ = try await waitForAnalysis(expectedSpeed: 8)

        let owner = SteamWorkshopWebRuntimeCachePublication.shared
        let target = root.appendingPathComponent("publication/analysis.json")
        let peer = root.appendingPathComponent("publication/runtime.json")
        let key = target.path
        // These tickets retire before optional work enters its next phase.
        // The early checks do not replace the later file-publication fence.
        let neverStaged = root.appendingPathComponent("retired-before-staging/analysis.json")
        let stagedTicket = owner.begin(key: neverStaged.path)
        owner.invalidate(key: neverStaged.path)
        check(!owner.publish(Data("discarded".utf8), to: neverStaged, ticket: stagedTicket)
            && !fm.fileExists(atPath: neverStaged.deletingLastPathComponent().path),
            "retired tickets do not open staging files or create cache directories")

        let retired = owner.begin(key: analysisURL.path)
        let queuedWriter = Gate()
        let writerFinished = Gate()
        cacheWorkerTrace.install(start: queuedWriter, finish: writerFinished)
        SteamWorkshopService.saveWebAnalysisCache(oldAuthor, inputs: inputs, publication: retired)
        await queuedWriter.wait()
        _ = owner.begin(key: analysisURL.path)
        queuedWriter.release.signal()
        await writerFinished.wait()
        check(cacheWorkerTrace.count == 0, "already retired optional writer must not encode the author hint")
        writerFinished.release.signal()

        // Writer already passed actor checks and completed IO outside its lock.
        // A new ticket can publish; the old rename cannot overwrite it.
        let old = owner.begin(key: key)
        let staging = Gate(); cacheStaging.gate = staging
        let late = Task.detached { owner.publish(Data("old".utf8), to: target, ticket: old) }
        await staging.wait()
        let newer = owner.begin(key: key)
        check(owner.publish(Data("new".utf8), to: target, ticket: newer), "new publication while old staging is blocked")
        staging.release.signal(); let lateResult = await late.value
        let finalData = try Data(contentsOf: target)
        check(!lateResult && finalData == Data("new".utf8), "final CAS fences check-before-IO race")
        cacheStaging.gate = nil
        // Deletion shares the same commit fence and cannot be resurrected.
        let deleted = owner.begin(key: key)
        check(owner.publish(Data("A".utf8), to: target, ticket: deleted) && owner.publish(Data("B".utf8), to: peer, ticket: deleted), "delete fixture")
        let deleteStaging = Gate(); cacheStaging.gate = deleteStaging
        let resurrection = Task.detached { owner.publish(Data("late".utf8), to: target, ticket: deleted) }
        await deleteStaging.wait(); owner.invalidate(key: key, removing: [target, peer]); deleteStaging.release.signal()
        let resurrectionResult = await resurrection.value
        check(!resurrectionResult && !fm.fileExists(atPath: target.path) && !fm.fileExists(atPath: peer.path), "delete cannot be undone by staged old save")
        cacheStaging.gate = nil
        // Exercise the service deletion owner, including memo removal and the
        // retired execution cache, while an older analysis save is staged.
        let serviceRuntime = analysisURL.deletingLastPathComponent()
            .appendingPathComponent("\(SteamWorkshopService.webRuntimeCacheFileStem(for: record.id))-runtime.json")
        let otherID = "unrelated-cache"
        let otherAnalysis = analysisURL.deletingLastPathComponent()
            .appendingPathComponent("\(SteamWorkshopService.webRuntimeCacheFileStem(for: otherID))-analysis.json")
        let otherMemo = service.webProjectDescriptorCache[record.id]
        check(otherMemo != nil, "service deletion fixture has an author memo")
        service.webProjectDescriptorCache[otherID] = otherMemo
        let otherTicket = owner.begin(key: otherAnalysis.path)
        check(owner.publish(Data("keep".utf8), to: otherAnalysis, ticket: otherTicket), "unrelated record fixture")
        let serviceDeleted = owner.begin(key: analysisURL.path)
        check(owner.publish(Data("analysis".utf8), to: analysisURL, ticket: serviceDeleted)
            && owner.publish(Data("runtime".utf8), to: serviceRuntime, ticket: serviceDeleted), "service deletion files")
        let serviceDeleteGate = Gate(); cacheStaging.gate = serviceDeleteGate
        let serviceResurrection = Task.detached {
            owner.publish(Data("late-service".utf8), to: analysisURL, ticket: serviceDeleted)
        }
        await serviceDeleteGate.wait()
        service.removeWebRuntimeCaches(for: record.id)
        check(service.webProjectDescriptorCache[record.id] == nil && !owner.isCurrent(serviceDeleted)
            && !fm.fileExists(atPath: analysisURL.path) && !fm.fileExists(atPath: serviceRuntime.path),
            "actual service deletion clears memo, invalidates old ticket and removes both cache files")
        serviceDeleteGate.release.signal(); let serviceResurrectionResult = await serviceResurrection.value
        check(!serviceResurrectionResult && !fm.fileExists(atPath: analysisURL.path)
            && !fm.fileExists(atPath: serviceRuntime.path), "staged writer cannot restore a service-deleted cache")
        let otherData = try Data(contentsOf: otherAnalysis)
        check(service.webProjectDescriptorCache[otherID] == otherMemo && owner.isCurrent(otherTicket)
            && otherData == Data("keep".utf8), "service deletion leaves unrelated memo, ticket and file intact")
        cacheStaging.gate = nil
        // Cancellation while staging is complete rejects rename and cleans only
        // this O_EXCL staging file, leaving no pending writer behind.
        let cancelTicket = owner.begin(key: key); let cancelGate = Gate(); cacheStaging.gate = cancelGate
        let canceled = Task.detached { owner.publish(Data("cancel".utf8), to: target, ticket: cancelTicket) }
        await cancelGate.wait(); canceled.cancel(); cancelGate.release.signal(); let canceledResult = await canceled.value
        check(!canceledResult && !fm.fileExists(atPath: target.path), "canceled save cannot publish")
        cacheStaging.gate = nil
        let pending = try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path).filter { $0.hasSuffix(".pending") }
        check(pending.isEmpty, "owned staging cleanup after stale/delete/cancel")
        // A publication already in rename serializes with deletion. The test
        // releases it from outside the actor instead of blocking the UI owner.
        let committed = owner.begin(key: key); let renameGate = Gate(); cacheCommit.gate = renameGate
        let writer = Task.detached { owner.publish(Data("committing".utf8), to: target, ticket: committed) }
        await renameGate.wait()
        let remover = Task.detached { owner.invalidate(key: key, removing: [target]) }
        renameGate.release.signal(); _ = await writer.value; await remover.value
        check(!fm.fileExists(atPath: target.path), "in-commit writer finishes before same-fence physical delete")
        cacheCommit.gate = nil
        // The opposite lock order: the old writer is already committing when
        // actual service deletion arrives. Release it outside the service actor.
        service.webProjectDescriptorCache[record.id] = otherMemo
        try Data("runtime-again".utf8).write(to: serviceRuntime)
        let serviceCommitted = owner.begin(key: analysisURL.path)
        let serviceCommitGate = Gate(); cacheCommit.gate = serviceCommitGate
        let serviceWriter = Task.detached {
            owner.publish(Data("committing-service".utf8), to: analysisURL, ticket: serviceCommitted)
        }
        await serviceCommitGate.wait()
        let releaseServiceCommit = Task.detached { serviceCommitGate.release.signal() }
        service.removeWebRuntimeCaches(for: record.id)
        _ = await releaseServiceCommit.value; let serviceWriterResult = await serviceWriter.value
        check(serviceWriterResult && service.webProjectDescriptorCache[record.id] == nil
            && !owner.isCurrent(serviceCommitted) && !fm.fileExists(atPath: analysisURL.path)
            && !fm.fileExists(atPath: serviceRuntime.path), "actual service delete follows in-commit writer and removes both files")
        cacheCommit.gate = nil
        // Cache clear uses the same author owner, but unlike removal it
        // retires every existing title before the Steam cache root is detached.
        try Data("retained".utf8).write(to: analysisURL)
        service.webProjectDescriptorCache[record.id] = otherMemo
        service.overrides["speed"] = .number(11)
        service.bookmarks["selected"] = external
        let staged = owner.begin(key: analysisURL.path)
        let beforeOpen = owner.begin(key: otherAnalysis.path)
        let detached = analysisURL.deletingLastPathComponent().appendingPathExtension("retired-test")
        let clearGate = Gate(); cacheStaging.gate = clearGate
        let lateAfterClear = Task.detached {
            owner.publish(Data("old-after-clear".utf8), to: analysisURL, ticket: staged)
        }
        await clearGate.wait()
        service.retireWebAuthorCachesForClear()
        try fm.moveItem(at: analysisURL.deletingLastPathComponent(), to: detached)
        clearGate.release.signal()
        let retiredByClear = await lateAfterClear.value
        cacheStaging.gate = nil
        check(service.webProjectDescriptorCache.isEmpty && !owner.isCurrent(staged) && !owner.isCurrent(beforeOpen)
            && !retiredByClear && !owner.publish(Data("before-open".utf8), to: otherAnalysis, ticket: beforeOpen)
            && !fm.fileExists(atPath: analysisURL.path) && !fm.fileExists(atPath: otherAnalysis.path),
            "clearing the cache removes the in-memory memo and prevents pending old publications")
        check(service.overrides["speed"] == .number(11) && service.bookmarks["selected"] == external,
            "clearing derived cache does not rewrite authored settings or user bookmarks")
        trace.reset()
        let nextRead = await service.prepareWebPlaybackContext(for: record)
        check(nextRead?.descriptor.defaultValueMap["speed"] == .number(8) && trace.parseCount == 1
            && trace.rows.count == 3 && service.webProjectDescriptorCache[record.id] != nil,
            "an explicit new selection after clear can prepare and memoize the live author")
        _ = try await waitForAnalysis(expectedSpeed: 8)
        check(fm.fileExists(atPath: detached.path), "the retirement owner does not delete a whole cache tree")
        try fm.removeItem(at: detached)
        service.overrides.removeAll(); service.bookmarks.removeAll()
        // An analysis that has entered the real parser may still return its
        // valid playback payload. Only its optional cache publication expires.
        try fm.removeItem(at: analysisURL)
        service.retireWebAuthorCachesForClear()
        trace.reset()
        let parseBeforeClear = Gate(); trace.parseGate = parseBeforeClear
        let playing = Task { await service.prepareWebPlaybackContext(for: record) }
        await parseBeforeClear.wait()
        service.retireWebAuthorCachesForClear()
        parseBeforeClear.release.signal()
        let preparedBeforeClear = await playing.value
        check(preparedBeforeClear?.descriptor.defaultValueMap["speed"] == .number(8)
            && service.webProjectDescriptorCache.isEmpty && !fm.fileExists(atPath: analysisURL.path),
            "the original in-flight playback can finish without recreating the retired author cache")
        trace.reset()
        let refreshed = await service.prepareWebPlaybackContext(for: record)
        check(refreshed != nil && trace.parseCount == 1, "the next request prepares the author once")
        _ = try await waitForAnalysis(expectedSpeed: 8)
        print("web-clear-author-cache-pass")

        let repeated = owner.begin(key: key)
        check(repeated.slot === committed.slot && owner.isCurrent(repeated) && !owner.isCurrent(committed),
            "live-key lookup reuses the same slot and advances its generation")
        weak var unrelatedSlot: SteamWorkshopWebRuntimeCachePublication.Slot?
        do {
            let unrelated = owner.begin(key: "unrelated-live")
            unrelatedSlot = unrelated.slot
            let next = owner.begin(key: key)
            check(owner.isCurrent(unrelated) && owner.isCurrent(next), "live hit preserves unrelated current ticket")
        }
        check(unrelatedSlot == nil, "live hit does not retain unrelated slot after its ticket is released")
        for i in 0..<500 { _ = owner.begin(key: "ephemeral-\(i)") }
        _ = owner.begin(key: "reap")
        let counts = owner.testRegistryCounts
        check(counts.stored <= counts.live + 1, "miss reaps dead historical keys, leaving at most its own weak entry")
        // No options means the actual result is empty without consulting a
        // second project/defaults source. Nonempty options still use current
        // definitions and overrides through the original record wrapper.
        let optionFolder = root.appendingPathComponent("option-author")
        try fm.createDirectory(at: optionFolder, withIntermediateDirectories: true)
        let optionProject = optionFolder.appendingPathComponent("project.json")
        let optionJSON = #"{"general":{"properties":{"mode":{"type":"slider","value":0},"pick":{"type":"combo","value":"a","options":[{"label":"Always","value":"a"},{"label":"Current","value":"b","condition":"mode == 1"}]}}}}"#
        try Data(optionJSON.utf8).write(to: optionProject)
        let optionRecord = SteamWorkshopDownloadRecord(id: "option-check", folderURL: optionFolder,
            projectFileURL: optionProject, entryURL: optionFolder.appendingPathComponent("index.html"))
        let pick = service.webPropertyDefinitions(for: optionRecord).first { $0.key == "pick" }!
        optionReads.reset()
        check(service.visibleWebPropertyOptions(for: speed, record: optionRecord).isEmpty && optionReads.urls.isEmpty,
            "empty option result does not read project definitions or presets")
        check(service.visibleWebPropertyOptions(for: pick, record: optionRecord).map(\.value) == [.string("a")],
            "nonempty options preserve current project defaults")
        service.overrides["mode"] = .number(1)
        check(service.visibleWebPropertyOptions(for: pick, record: optionRecord).map(\.value) == [.string("a"), .string("b")],
            "nonempty option conditions consume current overrides")
        service.overrides = [:]
        try Data(optionJSON.replacingOccurrences(of: "\"value\":0", with: "\"value\":1").utf8).write(to: optionProject)
        check(service.visibleWebPropertyOptions(for: pick, record: optionRecord).map(\.value) == [.string("a"), .string("b")],
            "nonempty option conditions re-read changed project defaults")
        let mode = service.webPropertyDefinitions(for: optionRecord).first { $0.key == "mode" }!
        let engine = WallpaperEngine.shared
        var updateObservations: [String: Any] = [:]
        engine.targets[optionRecord.id] = [.init(rootURL: optionRecord.folderURL)]
        optionReads.reset(); let beforeFullOff = engine.payloads.count
        service.updateWebPropertyValue(.number(0), for: mode, record: optionRecord)
        updateObservations["fullOffProjectReads"] = optionReads.urls.count
        let fullOff = try JSONSerialization.jsonObject(with: Data(engine.payloads.last!.utf8)) as! [String: [String: Any]]
        check(engine.payloads.count == beforeFullOff + 1 && Set(fullOff.keys) == ["mode", "pick"]
            && fullOff["mode"]?["value"] as? Double == 0
            && (fullOff["pick"]?["options"] as? [[String: Any]])?.compactMap { $0["value"] as? String } == ["a"],
            "full property update publishes one complete payload with current conditional options")
        updateObservations["fullOffPayload"] = fullOff
        optionReads.reset(); let beforeFullOn = engine.payloads.count
        service.updateWebPropertyValue(.number(1), for: mode, record: optionRecord)
        updateObservations["fullOnProjectReads"] = optionReads.urls.count
        let fullOn = try JSONSerialization.jsonObject(with: Data(engine.payloads.last!.utf8)) as! [String: [String: Any]]
        check(engine.payloads.count == beforeFullOn + 1 && Set(fullOn.keys) == ["mode", "pick"]
            && fullOn["mode"]?["value"] as? Double == 1
            && (fullOn["pick"]?["options"] as? [[String: Any]])?.compactMap { $0["value"] as? String } == ["a", "b"],
            "full property update restores condition-dependent options without another publication")
        updateObservations["fullOnPayload"] = fullOn
        let beforePreview = engine.payloads.count
        optionReads.reset()
        service.previewWebPropertyValue(.string("b"), for: pick, record: optionRecord)
        let optionPreview = try JSONSerialization.jsonObject(with: Data(engine.payloads.last!.utf8)) as! [String: [String: Any]]
        check(optionReads.urls.count == 2 && engine.payloads.count == beforePreview + 1
            && optionPreview["pick"]?["value"] as? String == "b" && service.overrides["pick"] == nil,
            "preview shares definitions and current defaults but must not persist the preview value")
        optionReads.reset(); let beforeDelta = engine.payloads.count
        service.updateWebPropertyValue(.string("b"), for: pick, record: optionRecord)
        updateObservations["deltaProjectReads"] = optionReads.urls.count
        let delta = try JSONSerialization.jsonObject(with: Data(engine.payloads.last!.utf8)) as! [String: [String: Any]]
        check(engine.payloads.count == beforeDelta + 1 && Set(delta.keys) == ["pick"]
            && service.overrides["pick"] == .string("b") && delta["pick"]?["value"] as? String == "b",
            "delta property update still reads the committed value and publishes once")
        updateObservations["deltaPayload"] = delta
        service.savesWebPropertyOverrides = false
        let expectedBeforeFailedSave = service.overrides
        let beforeFailedSave = engine.payloads.count
        service.updateWebPropertyValue(.string("other"), for: pick, record: optionRecord)
        let failed = try JSONSerialization.jsonObject(with: Data(engine.payloads.last!.utf8)) as! [String: [String: Any]]
        check(engine.payloads.count == beforeFailedSave + 1 && service.overrides == expectedBeforeFailedSave
            && failed["pick"]?["value"] as? String == "b",
            "an uncommitted edit cannot replace the published value")
        service.savesWebPropertyOverrides = true
        engine.targets.removeAll()
        optionReads.reset(); let beforeInactive = engine.payloads.count
        service.updateWebPropertyValue(.number(0), for: mode, record: optionRecord)
        updateObservations["inactiveProjectReads"] = optionReads.urls.count
        check(engine.payloads.count == beforeInactive && service.overrides["mode"] == .number(0),
            "inactive property update persists without preparing or publishing a live payload")

        try checkExactTextPersistence(in: root)
        // Same actual files, persisted overrides, and publication route, no remote bytes.
        let isolatedFolder = root.appendingPathComponent("edit-projection")
        try fm.createDirectory(at: isolatedFolder, withIntermediateDirectories: true)
        let isolatedProject = isolatedFolder.appendingPathComponent("project.json")
        let isolatedRecord = SteamWorkshopDownloadRecord(id: "isolated-edit", folderURL: isolatedFolder, projectFileURL: isolatedProject, entryURL: isolatedFolder.appendingPathComponent("index.html"))
        let rich = "<b>作者</b><br>Fine  control &amp; note"
        func trialProject(_ count:Int, _ form:Int) throws {
            var rows: [String:Any] = ["focus":["type":"slider","value":0,"text":"Focus","order":1]]
            for i in 0..<count {
                rows["control\(i)"] = ["type":"bool","value":true,"text":rich+" \(i)","order":i+2]
            }
            if form == 1 {
                rows["linked"] = ["type":"checkbox","value":true,"condition":"focus.value == 3","order":0]
            } else if form == 2 {
                rows["linked"] = ["type":"combo","value":"default","values":[["value":"default","label":"Linked","condition":"focus.value == 3"]],"order":0]
            } else if form == 3 {
                rows["linked"] = ["type":"combo","value":"default","options":NSNull(),
                    "values":[["value":"default","label":"Ignored","condition":"focus.value == 3"]],"order":0]
            } else if form == 4 {
                rows["linked"] = ["type":"combo","value":"default","options":["Default":"default"],"order":0]
            }
            if form == 5 {
                rows["linked"] = ["type":"checkbox","value":true,"condition":"unrelated.value == 3","order":0]
            } else if form == 6 {
                rows["linked"] = ["type":"combo","value":"a","options":[["value":NSNull(),"condition":"focus.value == 3"]],"order":0]
            } else if form == 7 {
                rows["linked"] = ["type":"radio","condition":"  focus.TEXT ==","order":0]
            } else if form == 8 {
                rows["linked"] = ["type":"label","text":"Note","options":[["value":"a","condition":"  FOCUS.value == 3  "]],"order":0]
            } else if form == 9 {
                rows["linked"] = ["type":"checkbox","value":true,"condition":"'focus.value'","order":0]
            } else if form == 10 {
                rows["linked"] = ["type":"checkbox","value":true,"condition":"focus.value ?? 3","order":0]
            } else if form == 11 {
                rows["linked"] = ["type":"combo","value":"a","options":["A":"a"],"values":[["value":"a","condition":"focus.value == 3"]],"order":0]
            } else if form == 12 {
                rows["linked"] = ["type":"slider","value":1,"condition":" \u{2003}\t ","order":0]
            } else if form == 13 {
                rows["linked"] = ["type":"checkbox","value":true,"condition":"focus.\u{200D}value == 3","order":0]
            } else if form >= 14 {
                for i in 0..<count {
                    let condition = "toggle.VALUE == true && mode.text != 'other' && sibling\(i).value >= 2"
                    rows["control\(i)"] = ["type":"combo","value":"a","text":rich+" \(i)","order":i+2,
                        "condition":condition,"options":[["value":"a","condition":condition]]]
                }
                if form == 15 {
                    rows["linked"] = ["type":"checkbox","value":true,"condition":"mode.value == '雪' && FOCUS.TEXT == 3","order":0]
                } else if form == 16 {
                    rows["linked"] = ["type":"checkbox","value":true,"condition":"prefixFocus.value == 3 || flag.value == 'focus'","order":0]
                } else if form == 17 {
                    rows["linked"] = ["type":"checkbox","value":true,"condition":"\r\nFOCUS.text == 3","order":0]
                }
            }
            try JSONSerialization.data(withJSONObject: ["general":["properties":rows],"preset":["focus":1]]).write(to:isolatedProject)
        }
        try trialProject(8,0)
        let valueDefinition = service.webPropertyDefinitions(for: isolatedRecord).first { $0.key == "focus" }!
        engine.targets[isolatedRecord.id] = [.init(rootURL:isolatedFolder)]
        for form in 0..<18 {
            try trialProject(form >= 14 ? 72 : 12,form)
            let optionsBefore=engine.payloads.count
            optionReads.reset()
            service.overrides=[:]
            service.updateWebPropertyValue(.number(3),for:valueDefinition,record:isolatedRecord)
            check(optionReads.urls == [isolatedProject,isolatedProject] && engine.payloads.count==optionsBefore+1, "exact author URLs and one publication")
            let parsed=try JSONSerialization.jsonObject(with:Data(engine.payloads.last!.utf8)) as! [String:[String:Any]]
            let full = [1, 2, 7, 8, 15, 17].contains(form)
            check((parsed["linked"] != nil) == (full && form != 8)
                && parsed["focus"]?["value"] as? Double == 3 && (parsed["control0"] != nil) == full,
                "same live condition-driven scope: \(form)")
            let normalized = try JSONSerialization.data(withJSONObject:parsed,options:.sortedKeys)
            print("EDITOR OUTPUT \(form) \(String(decoding:normalized,as:UTF8.self))")
            check(optionReads.definitionCount == (full ? 1 : 0), "only condition-dependent edits need full property definitions")
        }
        engine.targets.removeAll()
        service.overrides=[:]

        try trialProject(10,0)
        let swapProject = service.objectWillChange.sink {
            try! trialProject(10,2)
        }
        engine.targets[isolatedRecord.id] = [.init(rootURL:isolatedFolder)]
        optionReads.reset()
        service.updateWebPropertyValue(.number(3),for:valueDefinition,record:isolatedRecord)
        swapProject.cancel()
        let reentrant = try JSONSerialization.jsonObject(with:Data(engine.payloads.last!.utf8)) as! [String:[String:Any]]
        check(reentrant["linked"] != nil && reentrant["focus"]?["value"] as? Double == 3
            && optionReads.definitionCount == 1 && optionReads.urls == [isolatedProject, isolatedProject],
            "the synchronous persistence notification may change the author's live conditions")
        try trialProject(4,2)
        let capturedCombo = service.webPropertyDefinitions(for: isolatedRecord).first { $0.key == "linked" }!
        service.overrides["focus"] = .number(0)
        let deleteCondition = service.objectWillChange.sink { try! trialProject(4,4) }
        optionReads.reset()
        service.updateWebPropertyValue(.string("other"),for:capturedCombo,record:isolatedRecord)
        deleteCondition.cancel()
        let latestOptions = try JSONSerialization.jsonObject(with:Data(engine.payloads.last!.utf8)) as! [String:[String:Any]]
        check(Set(latestOptions.keys) == ["linked"] && latestOptions["linked"]?["value"] as? String == "other"
            && latestOptions["linked"]?["options"] == nil && optionReads.definitionCount == 1,
            "the edited control's captured option still uses the newly read current input")
        engine.targets.removeAll()
        service.overrides=[:]

        // Exercise the real authored parser, selection-triggered full refresh,
        // and property JSON using both standalone operators and legacy fallbacks.
        let variedOptions: [[String: Any]] = [
            ["label": "Always", "value": "base"],
            ["label": "Fast", "value": "fast", "condition": "mode.value === 1 && amount.value>=10"],
            ["label": "Slow", "value": "slow", "condition": "mode.value != 1 || amount.value > 20"],
            ["label": "Wrong type", "value": "wrong-type", "condition": "mode.value === '1'"],
            ["label": "Strict difference", "value": "different", "condition": "mode.value !== '1'"],
            ["label": "Mixed", "value": "mixed", "condition": "quoted.value == 'x&==&y'"],
            ["label": "Unicode", "value": "unicode", "condition": "颜色.value == '蓝' && mode.value <= 0"],
            ["label": "Unsupported", "value": "legacy", "condition": "false && quoted.value == 'x=y'"],
            ["label": "Malformed", "value": "malformed", "condition": "false && mode.value ==== 1"],
        ]
        let variedProject = ["general": ["properties": [
            "mode": ["type": "slider", "value": 0],
            "amount": ["type": "slider", "value": 10],
            "quoted": ["type": "textinput", "value": "x&==&y"],
            "颜色": ["type": "textinput", "value": "蓝"],
            "pick": ["type": "combo", "value": "mixed", "options": variedOptions],
        ]]] as [String: Any]
        try JSONSerialization.data(withJSONObject: variedProject).write(to: optionProject)
        let variedMode = service.webPropertyDefinitions(for: optionRecord).first { $0.key == "mode" }!
        engine.targets[optionRecord.id] = [.init(rootURL: optionFolder)]
        service.overrides = [:]
        var variedPayloads: [[String: Any]] = []
        for (value, shown) in [
            (1.0, ["base", "fast", "different", "mixed", "legacy", "malformed"]),
            (0.0, ["base", "slow", "different", "mixed", "unicode", "legacy", "malformed"]),
        ] {
            let published = engine.payloads.count
            service.updateWebPropertyValue(.number(value), for: variedMode, record: optionRecord)
            let payload = try JSONSerialization.jsonObject(with: Data(engine.payloads.last!.utf8)) as! [String: [String: Any]]
            let visible = payload["pick"]?["options"] as? [[String: Any]]
            check(engine.payloads.count == published + 1 && Set(payload.keys) == ["mode", "amount", "quoted", "颜色", "pick"]
                && payload["mode"]?["value"] as? Double == value && payload["pick"]?["text"] as? String == "Mixed"
                && visible?.compactMap { $0["value"] as? String } == shown,
                "the published property JSON keeps author option order and both fallback kinds")
            variedPayloads.append(payload)
        }
        updateObservations["variedConditionPayloads"] = variedPayloads
        service.overrides = [:]
        engine.targets.removeValue(forKey: optionRecord.id)
        // A replacement installed version may coexist with the old leased request.
        let nextRoot = service.steamDownloadLibraryRootURL.appendingPathComponent("Web/123456", isDirectory: true)
        try fm.createDirectory(at: nextRoot, withIntermediateDirectories: true)
        let newProject = nextRoot.appendingPathComponent("project.json")
        let newEntry = nextRoot.appendingPathComponent("index.html")
        try Data(project.utf8).write(to: newProject)
        try Data("<html>replacement</html>".utf8).write(to: newEntry)
        try Data("new media".utf8).write(to: nextRoot.appendingPathComponent("bundled.png"))
        let marker = SteamWorkshopLibraryCommit(version: 3, workshopId: "123456", jobId: "fixture", attempt: 1,
            directoryName: "123456", manifestId: "1", contentDigest: String(repeating: "a", count: 64), contentType: "web",
            entryPath: "index.html", committedAt: Date(), generation: UUID().uuidString.lowercased())
        try JSONEncoder().encode(marker).write(to: nextRoot.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
        let newRecord = SteamWorkshopDownloadRecord(id: "123456", folderURL: nextRoot,
            projectFileURL: newProject, entryURL: newEntry)
        let newIdentity = SteamWorkshopLibraryTransaction.storageIdentity(
            containing: nextRoot, libraryRoot: service.steamDownloadLibraryRootURL)!
        let oldLease = service.steamLibraryVersionLeaseRegistry.acquire(storageIdentities: [
            "v2:web:123456-11111111-1111-4111-8111-111111111111"
        ])!
        let newLease = service.steamLibraryVersionLeaseRegistry.acquire(storageIdentities: [newIdentity])!
        engine.targets[newRecord.id] = [.init(rootURL: folder, resourceLifetime: oldLease),
                                       .init(rootURL: nextRoot, resourceLifetime: newLease)]
        service.bookmarks["selected"] = external
        let priorPublications = engine.publicationRoots.count
        service.resetWebPropertyValues(for: newRecord)
        check(Array(engine.publicationRoots.dropFirst(priorPublications)) == [nextRoot],
            "reset only reaches the correctly leased replacement's resource namespace")
        check(engine.payloads.last?.contains("bundled.png") == true && service.bookmarks.isEmpty,
            "the replacement restores bundled media after clearing the external file")

        var legacyShell = record
        legacyShell.dependencyStatus = .available("123456")
        legacyShell.dependencyHostFolderURL = nextRoot
        legacyShell.hostRoot = folder
        engine.targets[legacyShell.id] = [.init(rootURL: folder, resourceLifetime: newLease)]
        let beforeShellReset = engine.publicationRoots.count
        service.resetWebPropertyValues(for: legacyShell)
        check(Array(engine.publicationRoots.dropFirst(beforeShellReset)) == [folder],
            "a legacy HTML shell can edit resources when its managed definition source is leased")
        // A cold local project with a wide graph must persist the same sorted
        // revision array that the old direct path comparator would produce.
        let graph = root.appendingPathComponent("revision-order")
        try fm.createDirectory(at: graph, withIntermediateDirectories: true)
        let graphEntry = graph.appendingPathComponent("index.html")
        let graphProject = graph.appendingPathComponent("project.json")
        let graphRecord = SteamWorkshopDownloadRecord(id: "revision-order", folderURL: graph,
            projectFileURL: graphProject, entryURL: graphEntry)
        let names = (0..<40).map { index in
            "asset-\(["中", "Q", "e\u{301}", "é", "q"][index % 5])-\(index).js"
        }.reversed()
        for name in names { try Data("let value = 1;".utf8).write(to: graph.appendingPathComponent(name)) }
        let links = names.map { "<script src='\($0)'></script>" }.joined()
        try Data(links.utf8).write(to: graphEntry)
        try Data(#"{"file":"index.html"}"#.utf8).write(to: graphProject)
        trace.reset()
        let revisionContext = await service.prepareWebPlaybackContext(for: graphRecord)
        let receipt = service.webProjectDescriptorCache[graphRecord.id]
        let diskFacts = Dictionary(uniqueKeysWithValues: ([graph, graphEntry, graphProject] + names.map {
            graph.appendingPathComponent($0)
        }).map { url in
            let file = url.resolvingSymlinksInPath().standardizedFileURL
            return (file, WebAuthorFileRevision(file))
        })
        let expectedRevisions = diskFacts.values.sorted { $0.url.path < $1.url.path }
        check(revisionContext != nil && trace.rows.count == 42 && receipt?.fileRevisions == expectedRevisions
            && receipt?.dependencyReferences.count == 40,
            "wide real author capture preserves ordered path facts and per-reference authority")
        trace.reset()
        _ = await service.prepareWebPlaybackContext(for: graphRecord)
        check(trace.rows.isEmpty && trace.parseCount == 0, "the same ordered receipt remains warm")
        print("web-receipt-order-pass")

        _ = try webBindingFallbackChecks()
        print("web-property-update-observations:" + String(decoding: try JSONSerialization.data(withJSONObject: updateObservations,
            options: [.sortedKeys]), as: UTF8.self))
        print("web-runtime-cache-pass")
    }
}
'''

BINDING_CHECKS = r'''
@MainActor func webBindingFallbackChecks(expectedTypedReads: Int = 0) throws -> [[String: Any]] {
    let fm = FileManager.default
    let folder = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        .standardizedFileURL.appendingPathComponent("binding-author")
    let images = folder.appendingPathComponent("images"), slides = folder.appendingPathComponent("slides")
    try fm.createDirectory(at: images, withIntermediateDirectories: true)
    try fm.createDirectory(at: slides, withIntermediateDirectories: true)
    try Data("bundled".utf8).write(to: folder.appendingPathComponent("bundled.png"))
    try Data("alternate".utf8).write(to: images.appendingPathComponent("alternate.png"))
    let project = folder.appendingPathComponent("project.json")
    try Data(#"{"preset":{"renamedMedia":"images/alternate.png"}}"#.utf8).write(to: project)
    let external = folder.deletingLastPathComponent().appendingPathComponent("external.png")
    let sibling = folder.deletingLastPathComponent().appendingPathComponent("sibling.png")
    try Data("external".utf8).write(to: external); try Data("sibling".utf8).write(to: sibling)
    let service = SteamWorkshopService()
    var record = SteamWorkshopDownloadRecord(id: "binding-shell", folderURL: folder,
        projectFileURL: project, entryURL: folder.appendingPathComponent("index.html"))
    record.dependencyStatus = .available("binding-host")
    let context = SteamWorkshopService.WebAuthorBindingContext(candidateRoots: [.init(source: .recordFolder, url: folder)],
        pathlikePresetValues: ["renamedMedia": .string("images/alternate.png")])
    var rows: [[String: Any]] = [], reads: [String: Int] = [:]
    func run(_ label: String, key: String, kind: SteamWorkshopWebPropertyKind?, raw: String,
             expectedKind: ResolvedWebResourceBindingKind?, url: URL?, bookmark: URL? = nil,
             prepared: SteamWorkshopService.WebAuthorBindingContext? = nil, usesBookmarks: Bool = true,
             expectedReads: Int) throws {
        let definition = kind.map { SteamWorkshopWebPropertyDefinition(key: key, title: key, kind: $0,
            runtimeType: $0.rawValue, order: 0, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: $0 == .directory ? "fetchall" : nil,
            fileType: nil, defaultValue: .string(raw), options: []) }
        service.bookmarks = bookmark.map { [key: $0] } ?? [:]
        optionReads.reset()
        let binding = service.resolvedWebResourceBinding(forKey: key, definition: definition,
            rawValue: .string(raw), record: record, usesBookmarks: usesBookmarks, bindingContext: prepared)
        reads[label] = optionReads.urls.count
        check(optionReads.urls.count == expectedReads, "only fallback classification reads the shell project: " + label)
        check(binding?.kind == expectedKind && binding?.resolvedPath == url?.path, "binding semantics: " + label)
        if let binding {
            check(binding.key == key && binding.rawValue == raw
                && binding.origin == (definition == nil ? .presetFallback : .propertyDefinition), "complete binding identity: " + label)
            if bookmark != nil { check(binding.source == .bookmarkedOverride, "current bookmark remains authoritative") }
        }
        let definitions = definition.map { [$0] } ?? []
        let payload = service.effectiveWebPropertiesJSONString(for: record, definitions: definitions,
            valuesOverride: [key: .string(raw)], bindingContext: prepared)!
        let payloadObject = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as! [String: [String: Any]]
        check(payloadObject[key]?["value"] as? String == (url?.path ?? raw), "runtime value retains the binding result: " + label)
        let grants = service.resolvedWebResourceGrants(for: record, definitions: definitions,
            valuesOverride: [key: .string(raw)], effectiveRootURL: folder, bindingContext: prepared)
        if bookmark == external {
            check(grants.contains { $0.kind == .file && $0.url == external }
                && !grants.contains { $0.allowsCanonicalURL(sibling) }, "exact-file bookmark cannot authorize its sibling")
        }
        let encodedBinding = try JSONSerialization.jsonObject(with: JSONEncoder().encode(binding), options: [.fragmentsAllowed])
        let encodedGrants = try JSONSerialization.jsonObject(with: JSONEncoder().encode(grants))
        rows.append(["case": label, "binding": encodedBinding, "payload": payloadObject, "grants": encodedGrants])
    }
    try run("file", key: "selected", kind: .file, raw: "bundled.png", expectedKind: .file,
        url: folder.appendingPathComponent("bundled.png"), expectedReads: expectedTypedReads)
    try run("directory", key: "chosenFolder", kind: .directory, raw: "slides", expectedKind: .directory,
        url: slides, expectedReads: expectedTypedReads)
    try run("bookmark", key: "selected", kind: .file, raw: external.path, expectedKind: .file,
        url: external, bookmark: external, expectedReads: expectedTypedReads)
    try run("selection", key: "selected", kind: .file, raw: "bundled.png", expectedKind: .file,
        url: folder.appendingPathComponent("bundled.png"), usesBookmarks: false, expectedReads: expectedTypedReads)
    try run("text", key: "plain", kind: .text, raw: "hello", expectedKind: nil, url: nil, expectedReads: 1)
    try run("unknown", key: "plain", kind: .unknown, raw: "hello", expectedKind: nil, url: nil, expectedReads: 1)
    for kind in [SteamWorkshopWebPropertyKind.text, .unknown] {
        try run("pathlike-" + kind.rawValue, key: "renamedMedia", kind: kind, raw: "images/alternate.png",
            expectedKind: .pathlikePreset, url: images.appendingPathComponent("alternate.png"), expectedReads: 1)
    }
    try run("preset", key: "renamedMedia", kind: nil, raw: "images/alternate.png", expectedKind: .pathlikePreset,
        url: images.appendingPathComponent("alternate.png"), expectedReads: 1)
    try run("prepared-file", key: "selected", kind: .file, raw: "bundled.png", expectedKind: .file,
        url: folder.appendingPathComponent("bundled.png"), prepared: context, expectedReads: 0)
    try run("prepared-preset", key: "renamedMedia", kind: nil, raw: "images/alternate.png", expectedKind: .pathlikePreset,
        url: images.appendingPathComponent("alternate.png"), prepared: context, expectedReads: 0)
    let emptyContext = SteamWorkshopService.WebAuthorBindingContext(
        candidateRoots: [.init(source: .recordFolder, url: folder)], pathlikePresetValues: [:])
    try run("prepared-empty-preset", key: "renamedMedia", kind: .text, raw: #"images\alternate.png"#,
        expectedKind: nil, url: nil, prepared: emptyContext, expectedReads: 0)
    try run("prepared-empty-explicit-file", key: "renamedMedia", kind: .file, raw: #"images\alternate.png"#,
        expectedKind: .file, url: images.appendingPathComponent("alternate.png"), prepared: emptyContext, expectedReads: 0)
    try run("prepared-empty-explicit-directory", key: "renamedMedia", kind: .directory, raw: "slides",
        expectedKind: .directory, url: slides, prepared: emptyContext, expectedReads: 0)
    try run("live-normalized-preset-key", key: " RENAMEDMEDIA ", kind: .text, raw: #"images\alternate.png"#,
        expectedKind: .pathlikePreset, url: images.appendingPathComponent("alternate.png"), expectedReads: 1)
    try run("live-whitespace-value", key: "renamedMedia", kind: .text, raw: " \n\t",
        expectedKind: nil, url: nil, expectedReads: 0)
    let liveDefinitions = (0..<120).map { index in
        SteamWorkshopWebPropertyDefinition(key: "note\(index)", title: "Note", kind: .text,
            runtimeType: "text", order: index, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .string("淡水 Lake"), options: [])
    }
    try Data("swap".utf8).write(to: images.appendingPathComponent("updated.png"))
    let authoredPaths = ["images/alternate.png", "images/updated.png"]
    for (index, path) in authoredPaths.enumerated() {
        try Data("{\"preset\":{\"renamedMedia\":\"\(path)\",\"note0\":\"Current note \(index)\"}}".utf8).write(to: project, options: .atomic)
        let expectedFile = folder.appendingPathComponent(path)
        for overrides in [nil, ["note0": SteamWorkshopWebPropertyValue.string("Preview")]] {
            optionReads.reset()
            let json = service.effectiveWebPropertiesJSONString(for: record, definitions: liveDefinitions, valuesOverride: overrides)!
            check(optionReads.urls == [project], "whole live property bag reads the authored shell only once")
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: [String: Any]]
            check(object.count == 121 && object["renamedMedia"]?["value"] as? String == expectedFile.path
                && object["note0"]?["value"] as? String == (overrides?["note0"]?.stringValue ?? "Current note \(index)"),
                "preserve authored resource, a later edit and ordinary overrides together")
            optionReads.reset()
            let grants = service.resolvedWebResourceGrants(for: record, definitions: liveDefinitions,
                valuesOverride: overrides, effectiveRootURL: folder)
            check(optionReads.urls == [project],
                "whole live grant projection reads the authored shell only once")
            check(grants.contains { $0.kind == .file && $0.url == expectedFile }
                && !grants.contains { $0.allowsCanonicalURL(sibling) },
                "only the actual current bundled target is granted")
        }
    }
    print("web-binding-projection:" + String(decoding: try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]), as: UTF8.self))
    print("web-binding-reads:" + String(decoding: try JSONSerialization.data(withJSONObject: reads, options: [.sortedKeys]), as: UTF8.self))
    return rows
}
'''


def harness_source() -> str:
    source = author_source().removesuffix(CHECKS)
    source = source.replace('import Foundation\n', 'import Foundation\nimport Combine\n', 1)
    source = source.replace('@MainActor final class SteamWorkshopService {', r'''@MainActor final class SteamWorkshopService {
    let objectWillChange = ObservableObjectPublisher()
    var savesWebPropertyOverrides = true
    var usesDurableTextOverrides = false
    func saveWebPropertyOverrides(_ values: [String: SteamWorkshopWebPropertyValue], for record: SteamWorkshopDownloadRecord) {
        if usesDurableTextOverrides { durableSaveWebPropertyOverrides(values, for: record) }
        else if savesWebPropertyOverrides { overrides = values }
    }
    func updateWebPropertyBookmark(for definition: SteamWorkshopWebPropertyDefinition,
        value: SteamWorkshopWebPropertyValue, record: SteamWorkshopDownloadRecord) {}
    func clearWebPropertyBookmarks(for record: SteamWorkshopDownloadRecord) { bookmarks.removeAll() }
''', 1)
    overrides = (WEB / 'SteamWorkshopService+WebPropertyOverridePersistence.swift').read_text()
    source = source.replace('{ overrides }', '{ usesDurableTextOverrides ? durableWebPropertyOverrides(for: record) : overrides }', 1)
    source += '\nextension SteamWorkshopService {\n' + method(overrides, '    private enum WebPropertyOverrideStore {') + '\n' + '\n'.join(
        method(overrides, '    func ' + name + '(').replace('func ' + name + '(', 'func durable' + name[0].upper() + name[1:] + '(', 1)
        for name in ('webPropertyOverrides', 'saveWebPropertyOverrides')
    ) + '\n}\n'
    properties = (WEB / 'SteamWorkshopService+WebProperties.swift').read_text()
    controls = (WEB / 'SteamWorkshopService+WebPropertyControlSupport.swift').read_text()
    source += '\nextension SteamWorkshopService {\n' + '\n'.join(method(properties, signature) for signature in (
        '    func previewWebPropertyValue(', '    func updateWebPropertyValue(', '    func resetWebPropertyValues(',
        '    func webPropertyListensToAudio(', '    func setWebPropertyAudioListening(',
        '    private func webPropertyPlaybackRequests(', '    private func webPropertyDeltaJSON(',
        '    private func deliverWebPropertyPayload(', '    private func managedWebResourceIdentities(',
        '    private func webPropertyChangesResources(',
        '    func currentWebPropertyValue(',
        '    func visibleWebPropertyOptions(',
    )) + '\n' + '    private static let webPropertyAudioDisabledPrefix = "SteamWorkshop.webPropertyAudioDisabled."\n' + method(controls, '    func shouldRefreshFullWebPropertyPayload(') + '\n}\n'
    source += r'''
@MainActor final class WallpaperEngine {
    static let shared = WallpaperEngine()
    struct WebWallpaperLaunchRequest { let rootURL: URL; var resourceLifetime: PlaybackResourceLifetime? = nil }
    var targets: [String: [WebWallpaperLaunchRequest]] = [:]
    var publicationRoots: [URL] = []
    var currentWebResourceGrants: [WebWallpaperResourceGrant] = []
    var payloads: [String] = []
    func updateWebAudioListening(_ enabled: Bool, recordID: String) {}
    func webPropertyRequests(recordID: String, entryURL: URL?) -> [WebWallpaperLaunchRequest] {
        targets[recordID] ?? []
    }
    func updateWebWallpaperProperties(_ payload: String?, request: WebWallpaperLaunchRequest,
                                      resourceGrants: [WebWallpaperResourceGrant]?) {
        if let resourceGrants { currentWebResourceGrants = resourceGrants }
        publicationRoots.append(request.rootURL)
        if let payload { payloads.append(payload) }
    }
}
'''
    source += r'''
nonisolated final class PublicationGate: @unchecked Sendable { var gate: Gate? }
nonisolated let cacheStaging = PublicationGate()
nonisolated let cacheCommit = PublicationGate()
nonisolated final class CacheWorkerTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var controls: (start: Gate, finish: Gate)?
    private var encodes = 0
    func install(start: Gate, finish: Gate) {
        lock.withLock { controls = (start, finish); encodes = 0 }
    }
    func takeControls() -> (start: Gate, finish: Gate)? {
        lock.withLock {
            let result = controls
            controls = nil
            return result
        }
    }
    func makeEncoder(record: Bool) -> JSONEncoder {
        if record { lock.withLock { encodes += 1 } }
        return JSONEncoder()
    }
    var count: Int { lock.withLock { encodes } }
}
nonisolated let cacheWorkerTrace = CacheWorkerTrace()
'''
    cacheSave = method(source, "    nonisolated static func saveWebAnalysisCache(")
    assert cacheSave.count("try? JSONEncoder().encode") == 1
    worker = "        Task.detached(priority: .utility) {"
    assert cacheSave.count(worker) == 1
    source = source.replace(cacheSave, cacheSave.replace(
        "try? JSONEncoder().encode", "try? cacheWorkerTrace.makeEncoder(record: controls != nil).encode")
        .replace(worker, worker + "\n            let controls = cacheWorkerTrace.takeControls()"
            "\n            defer { controls?.finish.pause() }\n            controls?.start.pause()"), 1)
    source = source.replace('            try handle.write(contentsOf: data)', '            try handle.write(contentsOf: data)\n            cacheStaging.gate?.pause()', 1)
    source = source.replace('            return rename(staging.path, fileURL.path) == 0', '            cacheCommit.gate?.pause()\n            return rename(staging.path, fileURL.path) == 0', 1)
    source = source.replace('    private let registryLock = NSLock()', '    var testRegistryCounts: (stored: Int, live: Int) { registryLock.withLock { (slots.count, slots.values.filter { $0.value != nil }.count) } }\n    private let registryLock = NSLock()', 1)
    # Compare complete resulting preparations without granting value types a new
    # product conformance just for this gate.
    source += r'''
@MainActor func == (lhs: ResolvedWebPlaybackPreparation, rhs: ResolvedWebPlaybackPreparation) -> Bool {
    let a = lhs.context, b = rhs.context
    let aj = a.propertyPayloadJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? NSDictionary
    let bj = b.propertyPayloadJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? NSDictionary
    return a.recordID == b.recordID && a.effectiveEntryURL == b.effectiveEntryURL && a.effectiveRootURL == b.effectiveRootURL
        && a.language == b.language && a.resourceGrants == b.resourceGrants && aj == bj && lhs.descriptor == rhs.descriptor
}
'''
    source += r'''
nonisolated final class OptionProjectReads: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    private var definitions = 0
    func recordDefinitions() { lock.withLock { definitions += 1 } }
    var definitionCount: Int { lock.withLock { definitions } }
    func record(_ url: URL?) { if let url { lock.withLock { values.append(url) } } }
    func reset() { lock.withLock { values.removeAll(); definitions = 0 } }
    var urls: [URL] { lock.withLock { values } }
}
nonisolated let optionReads = OptionProjectReads()
'''
    loader = "    nonisolated static func loadWebProjectRootStatic(projectFileURL: URL?) -> [String: Any]? {"
    if source.count(loader) != 1: raise AssertionError("One actual project URL loader required")
    source = source.replace(loader, loader + "\n        optionReads.record(projectFileURL)", 1)
    source += r'''
@MainActor enum ProjectionWork {
    static var bindings = 0
    static var fallbacks = 0
    static func reset() { bindings = 0; fallbacks = 0 }
}
'''
    definitions = method(source, "    nonisolated static func webPropertyDefinitions(projectRoot ")
    opening = "        guard let general = root"
    if definitions.count(opening) != 1: raise AssertionError("One actual full property projection required")
    source = source.replace(definitions, definitions.replace(opening,
        "        optionReads.recordDefinitions()\n" + opening, 1), 1)
    binding = method(source, "    func resolvedWebResourceBinding(")
    source = source.replace(binding, binding.replace(
        ") -> ResolvedWebResourceBinding? {", ") -> ResolvedWebResourceBinding? {\n        ProjectionWork.bindings += 1", 1), 1)
    fallback = method(source, "    static func webRuntimePropertyPayloadJSON(")
    source = source.replace(fallback, fallback.replace(
        ") -> String? {", ") -> String? {\n        ProjectionWork.fallbacks += 1", 1), 1)
    return source + TEXT_PERSISTENCE_CHECKS + BINDING_CHECKS + CACHE_CHECKS


class WebRuntimeCacheTests(unittest.TestCase):
    def test_real_preparation_and_publication_fence(self):
        output = run_harness(self, harness_source(), 'web-runtime-cache-pass')
        observations = json.loads(next(line.removeprefix('web-property-update-observations:')
            for line in output.splitlines() if line.startswith('web-property-update-observations:')))
        for name, expected in {'fullOffProjectReads': 2, 'fullOnProjectReads': 2,
                               'deltaProjectReads': 2, 'inactiveProjectReads': 1}.items():
            with self.subTest(observation=name):
                self.assertEqual(observations[name], expected, output)


if __name__ == '__main__': unittest.main()

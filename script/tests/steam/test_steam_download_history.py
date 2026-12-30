"""Exercise SK5.3 JobStore history ownership, retention and current-format recovery."""
import os
import pathlib
import subprocess
import tempfile
import unittest

from script.tests.steam.test_steam_library_transaction import CORE, SOURCES

PROJECTION = CORE / "Downloads/SteamWorkshopDownloadTaskProjection.swift"


class SteamDownloadHistoryTests(unittest.TestCase):
    def test_history_is_atomic_account_scoped_bounded_and_attempt_aggregated(self):
        harness = r'''
import Foundation

@main struct Harness {
    @MainActor static func stagedReceipt(
        job: SteamDownloadJob,
        stagingRoot: URL,
        stagingPath: String,
        manifestID: String,
        identity: SteamWorkshopStagingLeaseIdentity
    ) throws -> SteamWorkshopStagedReceipt {
        let requestID = "\(job.id)-\(job.attempt)"
        let digest = String(repeating: "a", count: 64)
        let data: [String: SteamServiceJSON] = [
            "receiptVersion": .int(2),
            "contentDigest": .string(digest),
            "stagedComplete": .bool(true),
            "jobId": .string(requestID),
            "workshopId": .string(job.workshopItemId),
            "accountSteamId": .string(job.accountSteamId),
            "manifestId": .string(manifestID),
            "projectJsonPresent": .bool(true),
            "stagingDevice": .string(String(identity.device)),
            "stagingInode": .string(String(identity.inode)),
            "stagingBirthSeconds": .string(String(identity.birthSeconds!)),
            "stagingBirthNanoseconds": .string(String(identity.birthNanoseconds!)),
            "totalBytes": .int(1),
            "verifiedBytes": .int(1),
            "stagingPath": .string(stagingPath),
        ]
        var frame = SteamServiceFrame(root: [
            "v": .int(1),
            "type": .string("result"),
            "requestId": .string(requestID),
            "accountEpoch": .int(1),
            "ok": .bool(true),
            "data": .object(data),
        ], frameType: "result")
        frame.requestId = requestID
        frame.accountEpoch = 1
        frame.ok = true
        return try SteamWorkshopStagedReceipt(
            frame: frame,
            jobId: requestID,
            workshopId: job.workshopItemId,
            accountSteamId: job.accountSteamId,
            accountEpoch: 1,
            stagingRoot: stagingRoot.path
        )
    }

    @MainActor static func main() throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let url = base.appendingPathComponent("jobs.json")
        var clock = Date(timeIntervalSince1970: 2_000_000_000)
        let store = SteamDownloadJobStore(persistenceURL: url, now: { clock })

        let retry = store.enqueue(workshopItemId: "100", title: "Retry", accountSteamId: "A").job
        clock.addTimeInterval(1)
        precondition(store.apply(.started, toID: retry.id)?.attempt == 1)
        clock.addTimeInterval(1)
        precondition(store.apply(.failed("network"), toID: retry.id) != nil)
        clock.addTimeInterval(1)
        precondition(store.apply(.started, toID: retry.id)?.attempt == 2)
        clock.addTimeInterval(1)
        precondition(store.apply(.failed("disk"), toID: retry.id) != nil)

        let other = store.enqueue(workshopItemId: "200", title: "Other", accountSteamId: "B").job
        clock.addTimeInterval(1)
        precondition(store.cancel(id: other.id) != nil)
        precondition(store.history.filter { $0.accountSteamId == "A" }.count == 2)
        precondition(store.history.filter { $0.accountSteamId == "B" }.count == 1)
        precondition(store.history.count == 3, "local terminal history does not require a current login identity")

        let latestEntries = SteamWorkshopDownloadHistoryProjection.latestEntries(
            from: store.history
        )
        precondition(latestEntries.count == 2 && Set(latestEntries.map(\.accountSteamId)) == ["A", "B"],
                     "local terminal history must remain readable without a current account")
        let latestRetry = latestEntries.first { $0.jobID == retry.id }!
        precondition(latestRetry.accountSteamId == "A" && latestRetry.attempt == 2)
        precondition(store.history.filter { $0.jobID == retry.id }.map(\.attempt) == [2, 1])
        precondition(latestRetry.outcome == .failed)
        precondition(latestRetry.failureMessage == "disk")

        let reloaded = SteamDownloadJobStore(persistenceURL: url, now: { clock })
        precondition(reloaded.history == store.history, "restart must not duplicate terminal attempts")
        let removed = try reloaded.clearHistory(forAccount: "A")
        precondition(removed == 2)
        precondition(reloaded.history.filter { $0.accountSteamId == "A" }.isEmpty)
        precondition(reloaded.failedJob(forWorkshopItemId: "100", accountSteamId: "A") != nil,
            "clearing history must not remove retryable job intent")
        precondition(reloaded.history.filter { $0.accountSteamId == "B" }.count == 1)
        let afterClearRestart = SteamDownloadJobStore(persistenceURL: url, now: { clock })
        precondition(afterClearRestart.history.filter { $0.accountSteamId == "A" }.isEmpty,
            "current restart must not resurrect explicitly cleared failed history")
        precondition(afterClearRestart.failedJob(
            forWorkshopItemId: "100", accountSteamId: "A") != nil)

        // Failed persistence cannot publish an in-memory clear.
        let retained = reloaded.history
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let clearFailure = Result { try reloaded.clearHistory(forAccount: "B") }
        let noChange = try reloaded.clearHistory(forAccount: "A")
        precondition((try? clearFailure.get()) == nil && noChange == 0,
            "a rejected save is different from an account with no matching history")
        precondition(reloaded.history == retained)
        try FileManager.default.removeItem(at: url)

        let seedURL = base.appendingPathComponent("seed-current.json")
        let seed = SteamDownloadJobStore(persistenceURL: seedURL, now: { clock })
        let seededJob = seed.enqueue(workshopItemId: "300", title: "Current", accountSteamId: "A").job
        precondition(seed.apply(.started, toID: seededJob.id) != nil)
        precondition(seed.apply(.failed("network"), toID: seededJob.id) != nil)
        let seedBytes = try Data(contentsOf: seedURL)
        let seedObject = try JSONSerialization.jsonObject(with: seedBytes) as! [String: Any]
        precondition(seedObject["version"] as? Int == 5)
        let currentPersistenceText = String(decoding: seedBytes, as: UTF8.self).lowercased()
        precondition(!currentPersistenceText.contains("password") && !currentPersistenceText.contains("token"),
            "persisted job envelope must remain credential-free")
        for version in 1...4 {
            var old = seedObject; old["version"] = version
            let bytes = try JSONSerialization.data(withJSONObject: old)
            let oldURL = base.appendingPathComponent("unsupported-\(version).json")
            try bytes.write(to: oldURL)
            let rejected = SteamDownloadJobStore(persistenceURL: oldURL, now: { clock })
            precondition(rejected.jobs.isEmpty && rejected.history.isEmpty && !rejected.lastSaveSucceeded)
            precondition(!rejected.enqueue(workshopItemId: "301", title: "Rejected", accountSteamId: "A").isNew)
            let retainedBytes = try Data(contentsOf: oldURL)
            precondition(retainedBytes == bytes, "unsupported current path stays byte-for-byte intact")
        }
        var missingHistory = seedObject; missingHistory.removeValue(forKey: "history")
        let missingHistoryURL = base.appendingPathComponent("missing-history.json")
        let missingHistoryBytes = try JSONSerialization.data(withJSONObject: missingHistory)
        try missingHistoryBytes.write(to: missingHistoryURL)
        let missingHistoryStore = SteamDownloadJobStore(persistenceURL: missingHistoryURL, now: { clock })
        precondition(!missingHistoryStore.lastSaveSucceeded && missingHistoryStore.history.isEmpty)
        precondition(!missingHistoryStore.enqueue(workshopItemId: "302", title: "Missing field", accountSteamId: "A").isNew)
        let retainedMissingHistory = try Data(contentsOf: missingHistoryURL)
        precondition(retainedMissingHistory == missingHistoryBytes)

        let home = base.appendingPathComponent("home", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        precondition(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path == home.path)
        let currentURL = SteamDownloadJobStore.defaultPersistenceURL().resolvingSymlinksInPath().standardizedFileURL
        precondition(currentURL.path.hasPrefix(home.path + "/"), "default JobStore must be isolated")
        let oldRoot = currentURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: oldRoot, withIntermediateDirectories: true)
        var oldObject = seedObject; oldObject["version"] = 4
        let legacyBytes = try JSONSerialization.data(withJSONObject: oldObject)
        let oldNames = ["jobs-v4.json", "jobs-v3.json", "jobs.json"]
        for name in oldNames { try legacyBytes.write(to: oldRoot.appendingPathComponent(name)) }
        let currentOnly = SteamDownloadJobStore(now: { clock })
        precondition(currentOnly.jobs.isEmpty && currentOnly.history.isEmpty && currentOnly.lastSaveSucceeded,
            "default owner must not discover old filenames")
        precondition(!FileManager.default.fileExists(atPath: currentURL.path))
        let freshJob = currentOnly.enqueue(workshopItemId: "400", title: "Fresh", accountSteamId: "A").job
        let restartedCurrent = SteamDownloadJobStore(now: { clock })
        precondition(restartedCurrent.jobs == [freshJob], "current queue survives restart without old intent")
        for name in oldNames {
            let bytes = try Data(contentsOf: oldRoot.appendingPathComponent(name))
            precondition(bytes == legacyBytes, "old files are neither read into state nor rewritten")
        }
        let corruptBytes = Data("not-json".utf8)

        let corruptCurrentRoot = base.appendingPathComponent(
            "corrupt-current", isDirectory: true)
        try FileManager.default.createDirectory(
            at: corruptCurrentRoot, withIntermediateDirectories: true)
        let corruptCurrent = corruptCurrentRoot.appendingPathComponent("jobs-v5.json")
        let validPredecessor = corruptCurrentRoot.appendingPathComponent("jobs-v4.json")
        try corruptBytes.write(to: corruptCurrent)
        try legacyBytes.write(to: validPredecessor)
        let currentRejected = SteamDownloadJobStore(
            persistenceURL: corruptCurrent,
            now: { clock }
        )
        precondition(currentRejected.jobs.isEmpty && currentRejected.history.isEmpty
            && !currentRejected.lastSaveSucceeded,
            "an unreadable current v5 must remain authoritative instead of importing v4")
        let currentDirectoryBefore = try FileManager.default.contentsOfDirectory(
            atPath: corruptCurrentRoot.path).sorted()
        let currentRejectedEnqueue = currentRejected.enqueue(
            workshopItemId: "402", title: "Must not overwrite", accountSteamId: "A")
        precondition(!currentRejectedEnqueue.isNew && currentRejected.jobs.isEmpty)
        let corruptCurrentBytesAfterMutation = try Data(contentsOf: corruptCurrent)
        precondition(corruptCurrentBytesAfterMutation == corruptBytes,
            "a rejected mutation must preserve the exact corrupt current bytes")
        let currentDirectoryAfter = try FileManager.default.contentsOfDirectory(
            atPath: corruptCurrentRoot.path).sorted()
        precondition(currentDirectoryAfter == currentDirectoryBefore,
            "fail-closed loading must not quarantine or create sidecar files")

        let futureCurrent = corruptCurrentRoot.appendingPathComponent("future-jobs-v5.json")
        let futureBytes = Data("{\"version\":6,\"jobs\":[],\"history\":[]}".utf8)
        try futureBytes.write(to: futureCurrent)
        let futureRejected = SteamDownloadJobStore(
            persistenceURL: futureCurrent,
            now: { clock }
        )
        precondition(!futureRejected.lastSaveSucceeded)
        let futureRejectedEnqueue = futureRejected.enqueue(
            workshopItemId: "403", title: "Future schema", accountSteamId: "A")
        precondition(!futureRejectedEnqueue.isNew && futureRejected.jobs.isEmpty)
        let futureBytesAfterMutation = try Data(contentsOf: futureCurrent)
        precondition(futureBytesAfterMutation == futureBytes,
            "a future schema must not be downgraded or overwritten")

        let symlinkCurrentRoot = base.appendingPathComponent(
            "symlink-current", isDirectory: true)
        try FileManager.default.createDirectory(
            at: symlinkCurrentRoot, withIntermediateDirectories: true)
        let symlinkCurrent = symlinkCurrentRoot.appendingPathComponent("jobs-v5.json")
        let danglingCurrentTarget = symlinkCurrentRoot.appendingPathComponent("missing-target.json")
        let symlinkCurrentV4 = symlinkCurrentRoot.appendingPathComponent("jobs-v4.json")
        try FileManager.default.createSymbolicLink(
            at: symlinkCurrent, withDestinationURL: danglingCurrentTarget)
        try legacyBytes.write(to: symlinkCurrentV4)
        let symlinkCurrentRejected = SteamDownloadJobStore(
            persistenceURL: symlinkCurrent,
            now: { clock }
        )
        precondition(symlinkCurrentRejected.jobs.isEmpty
            && !symlinkCurrentRejected.lastSaveSucceeded,
            "a dangling current entry must reject instead of replaying valid v4 intent")
        let symlinkCurrentEnqueue = symlinkCurrentRejected.enqueue(
            workshopItemId: "404", title: "Dangling current", accountSteamId: "A")
        precondition(!symlinkCurrentEnqueue.isNew && symlinkCurrentRejected.jobs.isEmpty)
        precondition(!FileManager.default.fileExists(atPath: danglingCurrentTarget.path))
        let preservedCurrentLink = try FileManager.default.destinationOfSymbolicLink(
            atPath: symlinkCurrent.path)
        precondition(preservedCurrentLink == danglingCurrentTarget.path,
            "the current symlink entry must remain unchanged")
        let symlinkCurrentV4Bytes = try Data(contentsOf: symlinkCurrentV4)
        precondition(symlinkCurrentV4Bytes == legacyBytes,
            "a current symlink must not consume or rewrite the v4 predecessor")

        // Current interrupted jobs retain complete recovery tuples. Malformed
        // tuples lose pathname authority without discarding the published commit.
        let matrixRoot = base.appendingPathComponent("current-state-matrix", isDirectory: true)
        try FileManager.default.createDirectory(at: matrixRoot, withIntermediateDirectories: true)
        let matrixV5 = matrixRoot.appendingPathComponent("jobs-v5.json")
        let matrixWriter = SteamDownloadJobStore(persistenceURL: matrixV5, now: { clock })
        let matrixAccount = "76561198000000000"
        var preparedByWorkshop: [String: SteamWorkshopLibraryCommit] = [:]
        var jobsByWorkshop: [String: String] = [:]
        for (offset, workshopID) in ["410", "411", "412", "413", "414", "415"].enumerated() {
            let enqueued = matrixWriter.enqueue(
                workshopItemId: workshopID,
                title: "State \(workshopID)",
                accountSteamId: matrixAccount
            ).job
            let running = matrixWriter.apply(.started, toID: enqueued.id)!
            jobsByWorkshop[workshopID] = running.id
            let path = matrixRoot.appendingPathComponent(
                "staging/job-" + String(repeating: String(format: "%x", offset + 1), count: 32)
            ).path
            let identity = SteamWorkshopStagingLeaseIdentity(
                device: 7,
                inode: UInt64(100 + offset),
                birthSeconds: 2_000_000_000 + Int64(offset),
                birthNanoseconds: Int64(offset)
            )
            precondition(matrixWriter.apply(.stagingAllocated(
                path: path,
                manifestId: "44",
                leaseIdentity: identity
            ), toID: running.id) != nil)
            if ["411", "412", "413", "414", "415"].contains(workshopID) {
                let current = matrixWriter.job(id: running.id)!
                let receipt = try stagedReceipt(
                    job: current,
                    stagingRoot: matrixRoot.appendingPathComponent("staging", isDirectory: true),
                    stagingPath: path,
                    manifestID: "44",
                    identity: identity
                )
                precondition(matrixWriter.apply(.staged(receipt), toID: running.id) != nil)
                if ["412", "415"].contains(workshopID) {
                    let commit = SteamWorkshopLibraryCommit(
                        version: 3,
                        workshopId: workshopID,
                        jobId: receipt.jobId,
                        attempt: 1,
                        directoryName: workshopID,
                        manifestId: "44",
                        contentDigest: receipt.contentDigest,
                        contentType: "scene",
                        entryPath: "project.json",
                        committedAt: clock,
                        generation: "11111111-1111-4111-8111-111111111111"
                    )
                    preparedByWorkshop[workshopID] = commit
                    precondition(matrixWriter.apply(.committing(commit), toID: running.id) != nil)
                    if workshopID == "415" {
                        precondition(matrixWriter.apply(.completed, toID: running.id) != nil)
                    }
                } else if workshopID == "413" {
                    precondition(matrixWriter.apply(.failed("network"), toID: running.id) != nil)
                } else if workshopID == "414" {
                    precondition(matrixWriter.cancel(id: running.id) != nil)
                }
            }
        }
        let completeBytes = try Data(contentsOf: matrixV5)
        let completeURL = matrixRoot.appendingPathComponent("complete-current.json")
        try completeBytes.write(to: completeURL)
        let completeRestart = SteamDownloadJobStore(persistenceURL: completeURL, now: { clock })
        let interrupted = completeRestart.job(id: jobsByWorkshop["410"]!)!
        precondition(interrupted.state == .failed && interrupted.stagingLeaseIdentity?.isComplete == true
            && interrupted.stagingPath != nil && interrupted.stagingManifestId == "44")
        precondition(completeRestart.history.filter { $0.jobID == interrupted.id }.count == 1)
        var publishedReads = 0
        func readPublished() -> [String: SteamWorkshopLibraryCommit] {
            publishedReads += 1
            return ["412": preparedByWorkshop["412"]!]
        }
        completeRestart.reconcileInterruptedCommits(published: readPublished())
        precondition(publishedReads == 1 && completeRestart.job(id: jobsByWorkshop["411"]!)?.state == .failed,
            "staged jobs fail without a committed pointer and committing jobs share one snapshot")
        precondition(completeRestart.job(id: jobsByWorkshop["412"]!)?.state == .completed,
            "matching current ready pointer settles an interrupted current commit")
        let completeAgain = SteamDownloadJobStore(persistenceURL: completeURL, now: { clock })
        precondition(completeAgain.history.filter { $0.jobID == interrupted.id }.count == 1)
        completeAgain.reconcileInterruptedCommits(published: readPublished())
        precondition(publishedReads == 1, "no commit left to resolve after restart")
        var matrixObject = try JSONSerialization.jsonObject(with: completeBytes) as! [String: Any]
        var matrixJobs = matrixObject["jobs"] as! [[String: Any]]
        for index in matrixJobs.indices {
            let workshopID = matrixJobs[index]["workshopItemId"] as! String
            if workshopID == "410",
               var identity = matrixJobs[index]["stagingLeaseIdentity"] as? [String: Any] {
                identity.removeValue(forKey: "birthSeconds")
                identity.removeValue(forKey: "birthNanoseconds")
                matrixJobs[index]["stagingLeaseIdentity"] = identity
            } else {
                // A partial current snapshot must revoke the whole tuple,
                // including receipts whose matching recovery fields are missing.
                matrixJobs[index].removeValue(forKey: "stagingLeaseIdentity")
            }
            if var receipt = matrixJobs[index]["receipt"] as? [String: Any] {
                receipt.removeValue(forKey: "stagingLeaseIdentity")
                matrixJobs[index]["receipt"] = receipt
            }
        }
        matrixObject["jobs"] = matrixJobs
        let matrixBytes = try JSONSerialization.data(
            withJSONObject: matrixObject, options: [.sortedKeys])
        try matrixBytes.write(to: matrixV5, options: .atomic)

        let matrix = SteamDownloadJobStore(
            persistenceURL: matrixV5,
            now: { clock }
        )
        let runningImport = matrix.job(id: jobsByWorkshop["410"]!)!
        precondition(runningImport.state == .queued
            && runningImport.stagingPath == nil
            && runningImport.stagingManifestId == nil
            && runningImport.stagingLeaseIdentity == nil)
        let stagedImport = matrix.job(id: jobsByWorkshop["411"]!)!
        precondition(stagedImport.state == .failed
            && stagedImport.receipt == nil
            && stagedImport.failureMessage?.contains("has no creation time") == true)
        let failedImport = matrix.job(id: jobsByWorkshop["413"]!)!
        precondition(failedImport.state == .failed
            && failedImport.failureMessage == "network"
            && failedImport.stagingPath == nil
            && failedImport.stagingLeaseIdentity == nil
            && failedImport.receipt == nil)
        let cancelledImport = matrix.job(id: jobsByWorkshop["414"]!)!
        precondition(cancelledImport.state == .cancelled
            && cancelledImport.stagingPath == nil
            && cancelledImport.stagingLeaseIdentity == nil
            && cancelledImport.receipt == nil)
        let completedImport = matrix.job(id: jobsByWorkshop["415"]!)!
        precondition(completedImport.state == .completed
            && completedImport.stagingPath == nil
            && completedImport.stagingLeaseIdentity == nil
            && completedImport.receipt == nil
            && completedImport.preparedCommit == preparedByWorkshop["415"])
        let committingID = jobsByWorkshop["412"]!
        let committingImport = matrix.job(id: committingID)!
        precondition(committingImport.state == .committing
            && committingImport.receipt == nil
            && committingImport.preparedCommit == preparedByWorkshop["412"],
            "published commit authority must survive removal of obsolete staging authority")
        matrix.reconcileInterruptedCommits(published: ["412": preparedByWorkshop["412"]!])
        precondition(matrix.job(id: committingID)?.state == .completed,
            "matching published metadata still settles a current interrupted commit")
        let matrixRestart = SteamDownloadJobStore(
            persistenceURL: matrixV5,
            now: { clock }
        )
        precondition(matrixRestart.job(id: jobsByWorkshop["414"]!) == nil,
            "cancelled staging cleanup authority must not survive the current restart")

        // A queued retry still has the failed attempt number until it starts.
        let batchURL = base.appendingPathComponent("batch.json")
        let batch = SteamDownloadJobStore(persistenceURL: batchURL, now: { clock })
        let a = batch.enqueue(workshopItemId: "11", title: "First", accountSteamId: "A").job
        let b = batch.enqueue(workshopItemId: "22", title: "Other", accountSteamId: "B").job
        let c = batch.enqueue(workshopItemId: "33", title: "Third", accountSteamId: "A").job
        precondition(batch.apply(.failed("network"), toID: a.id) != nil)
        precondition(batch.enqueue(workshopItemId: "11", title: "First", accountSteamId: "A").isNew)
        precondition(batch.promote(workshopItemId: "11", forAccount: "A")?.id == a.id)
        precondition(batch.popNextQueued(forAccount: "A", excluding: ["11"])?.id == c.id)
        clock.addTimeInterval(-1)
        precondition(batch.cancelAll(forAccount: "A") == ["11", "33"])
        precondition(batch.history.map(\.id) == ["\(a.id)-0", "\(c.id)-1"].sorted())
        precondition(batch.history.allSatisfy { $0.outcome == .cancelled && $0.terminalAt == clock },
                     "the new terminal outcome replaces the failed attempt even after a clock rollback")
        let reopened = SteamDownloadJobStore(persistenceURL: batchURL, now: { clock })
        precondition(reopened.jobs == [b] && reopened.history == batch.history)
        clock.addTimeInterval(1)

        // Retention is frozen at the newest 100 terminal attempts and 30 days.
        let boundedURL = base.appendingPathComponent("bounded.json")
        let bounded = SteamDownloadJobStore(persistenceURL: boundedURL, now: { clock })
        for index in 0...100 {
            let job = bounded.enqueue(
                workshopItemId: "bounded-\(index)",
                title: "Bounded \(index)",
                accountSteamId: "A"
            ).job
            clock.addTimeInterval(1)
            precondition(bounded.cancel(id: job.id) != nil)
        }
        precondition(bounded.history.count == SteamDownloadJobStore.historyLimit)
        precondition(!bounded.history.contains { $0.workshopItemId == "bounded-0" })

        let expiringURL = base.appendingPathComponent("expiring.json")
        let expiringStore = SteamDownloadJobStore(persistenceURL: expiringURL, now: { clock })
        let expiring = expiringStore.enqueue(
            workshopItemId: "old", title: "Old", accountSteamId: "A").job
        precondition(expiringStore.cancel(id: expiring.id) != nil)
        precondition(expiringStore.history.count == 1)
        clock.addTimeInterval(SteamDownloadJobStore.historyRetentionInterval + 1)
        let reloadedExpiringStore = SteamDownloadJobStore(persistenceURL: expiringURL, now: { clock })
        precondition(reloadedExpiringStore.history.isEmpty)

        // A backdated cancellation replaces a failed queued retry with the
        // same attempt ID. It must not resurrect the old outcome when expired.
        let replacementURL = base.appendingPathComponent("expired-replacement.json")
        var replacementStamps: [Date] = []
        let replacement = SteamDownloadJobStore(persistenceURL: replacementURL, now: {
            replacementStamps.isEmpty ? clock : replacementStamps.removeFirst()
        })
        let archived = replacement.enqueue(workshopItemId: "pending-failure", title: "Failure", accountSteamId: "A").job
        precondition(replacement.apply(.failed("first outcome"), toID: archived.id) != nil)
        precondition(replacement.enqueue(workshopItemId: archived.workshopItemId, title: "Retry", accountSteamId: "A").isNew)
        let prior = clock.addingTimeInterval(-SteamDownloadJobStore.historyRetentionInterval - 1)
        replacementStamps = [prior, clock]
        precondition(replacement.cancelAll(forAccount: "A") == [archived.workshopItemId] && replacementStamps.isEmpty)
        let archivedState = try JSONDecoder().decode(SteamDownloadJobStore.PersistedState.self,
            from: Data(contentsOf: replacementURL))
        precondition(archivedState.history.isEmpty && replacement.history.count == 1)
        precondition(replacement.history.first?.outcome == .cancelled && replacement.history.first?.terminalAt == prior)

        // One attempt settles against the event clock; the atomic write still
        // takes the later time sample. Exercise both directions across expiry.
        for (index, writeOffset) in [-1.0, 1.0].enumerated() {
            let url = base.appendingPathComponent("separate-clocks-\(index).json")
            let expireAt = clock.addingTimeInterval(SteamDownloadJobStore.historyRetentionInterval)
            var stamps: [Date] = []
            let store = SteamDownloadJobStore(persistenceURL: url, now: {
                stamps.isEmpty ? clock : stamps.removeFirst()
            })
            for number in 0..<SteamDownloadJobStore.historyLimit {
                let old = store.enqueue(workshopItemId: "old-\(number)", title: "Old", accountSteamId: "A").job
                precondition(store.cancel(id: old.id) != nil)
            }
            let current = store.enqueue(workshopItemId: "new", title: "New", accountSteamId: "B").job
            stamps = [expireAt.addingTimeInterval(-writeOffset), expireAt.addingTimeInterval(writeOffset)]
            precondition(store.cancel(id: current.id) != nil && stamps.isEmpty)
            let disk = try JSONDecoder().decode(SteamDownloadJobStore.PersistedState.self, from: Data(contentsOf: url))
            precondition(disk.history.first?.jobID == current.id && store.history.first?.jobID == current.id)
            let limit = SteamDownloadJobStore.historyLimit
            precondition(disk.history.count == (writeOffset < 0 ? limit : 1))
            precondition(store.history.count == (writeOffset < 0 ? 1 : limit))
        }

        // Use the real persistent store, including a legacy-admissible current
        // snapshot with duplicates; position lookup must agree with array order.
        var reads = 0
        var jobCases = 0
        for count in [0, 1, 127, 128, 512, 2048] {
            let folder = base.appendingPathComponent("active-lookups-\(count)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("jobs.json")
            let expired = SteamDownloadJobState.failed
            func seeded(_ offset: Int, _ workshop: String, _ state: SteamDownloadJobState, _ account: String) -> SteamDownloadJob {
                .init(id: "job-\(offset)", workshopItemId: workshop, title: "Job \(offset)", state: state,
                      attempt: 1, queueOrdinal: offset, accountSteamId: account, stagingPath: nil,
                      failureMessage: state == expired ? "Failed" : nil, createdAt: clock, updatedAt: clock)
            }
            var initial = (0..<count).map { seeded($0, "stale-\($0)", expired, "A") }
            if count > 6 {
                initial[2] = seeded(2, "oldest", .queued, "A")
                initial[count / 2] = seeded(count / 2, "e\u{301}", .queued, "B")
                initial[count - 2] = seeded(count - 2, "oldest", .queued, "B")
                initial[count - 1] = seeded(count - 1, "é", .queued, "A")
            }
            let bytes = try JSONEncoder().encode(SteamDownloadJobStore.PersistedState(version: 5, jobs: initial))
            try bytes.write(to: url)
            let store = SteamDownloadJobStore(persistenceURL: url, now: { clock })
            if count > 6 {
                // A fresh read stops at an early hit; later reads continue
                // through the untouched suffix and preserve its first item.
                precondition(store.activeJob(forWorkshopItemId: "oldest") == initial[2])
                precondition(store.activeJob(forWorkshopItemId: "oldest") == initial[2])
                precondition(store.activeJob(forWorkshopItemId: "é") == initial[count / 2])
                reads += 3
            }
            let targets = ["oldest", "é", "e\u{301}", "stale-0", "stale-\(count - 1)", "new", "missing", "unpublished"]
            func compare(_ owner: SteamDownloadJobStore) {
                let snapshot = owner.jobs
                let expected = targets.map { id in snapshot.first { $0.workshopItemId == id && $0.isActive } }
                for _ in 0..<19 {
                    for (id, old) in zip(targets, expected) {
                        precondition(owner.activeJob(forWorkshopItemId: id) == old)
                        precondition(owner.isQueuedOrRunning(workshopItemId: id) == (old != nil))
                        reads += 2
                    }
                }
                precondition(owner.jobs == snapshot)
                jobCases += 1
            }
            compare(store)
            if count > 6 {
                let first = store.activeJob(forWorkshopItemId: "oldest")!
                precondition(first.id == "job-2" && first.accountSteamId == "A")
                precondition(store.activeJob(forWorkshopItemId: "é")?.accountSteamId == "B")
                let stillFirst = store.enqueue(workshopItemId: "oldest", title: "Ignored", accountSteamId: "B")
                precondition(!stillFirst.isNew && stillFirst.job == first)
                precondition(store.apply(.started, toID: first.id)?.state == .running)
                compare(store)
                precondition(store.apply(.failed("first fell out"), toID: first.id) != nil)
                precondition(store.activeJob(forWorkshopItemId: "oldest")?.accountSteamId == "B")
                compare(store)
                precondition(store.cancelAll(forAccount: "B") == ["e\u{301}", "oldest"])
                precondition(store.activeJob(forWorkshopItemId: "é")?.accountSteamId == "A")
                compare(store)
            }
            precondition(store.enqueue(workshopItemId: "new", title: "New", accountSteamId: "A").isNew)
            compare(store)
            let new = store.activeJob(forWorkshopItemId: "new")!
            let durable = try Data(contentsOf: url)
            let held = folder.appendingPathComponent("parked.json")
            try FileManager.default.moveItem(at: url, to: held)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let sentinel = url.appendingPathComponent("unchanged")
            try Data([1, 2, 3]).write(to: sentinel)
            precondition(store.apply(.started, toID: new.id) == nil && !store.lastSaveSucceeded)
            precondition(!store.enqueue(workshopItemId: "unpublished", title: "Must not publish", accountSteamId: "A").isNew)
            precondition(store.activeJob(forWorkshopItemId: "new") == new)
            compare(store)
            let marker = try Data(contentsOf: sentinel)
            let parked = try Data(contentsOf: held)
            precondition(marker == Data([1, 2, 3]) && parked == durable)
            try FileManager.default.removeItem(at: sentinel)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: held, to: url)
            precondition(store.cancel(id: new.id) != nil)
            compare(store)
            compare(SteamDownloadJobStore(persistenceURL: url, now: { clock }))
        }
        precondition(jobCases == 42 && reads == 12780)
        print("Download active-job lookups: \(jobCases) persisted views, \(reads) query comparisons PASS")

        // Recovery is one cold projection, not a normal attempt transition.
        // The original history pass also admits an already-failed duplicate
        // of a newly failed job ID, including its distinct attempt.
        let repairURL = base.appendingPathComponent("startup-duplicate-attempts.json")
        let repairStamp = Date(timeIntervalSince1970: 2_010_000_000)
        func persistedJob(_ id: String, _ state: SteamDownloadJobState, attempt: Int, ordinal: Int,
                          path: String? = nil) -> SteamDownloadJob {
            .init(id: id, workshopItemId: String(900 + attempt), title: id, state: state,
                attempt: attempt, queueOrdinal: ordinal, accountSteamId: matrixAccount,
                stagingPath: path, failureMessage: state == .failed ? "Existing failure" : nil,
                createdAt: repairStamp.addingTimeInterval(-14), updatedAt: repairStamp.addingTimeInterval(-9))
        }
        var interruptedComplete = persistedJob("duplicate", .running, attempt: 2, ordinal: -2, path: "/job/persisted")
        interruptedComplete.stagingLeaseIdentity = .init(device: 11, inode: 7, birthSeconds: 16, birthNanoseconds: 0)
        interruptedComplete.stagingManifestId = "44"
        let priorFailed = persistedJob("duplicate", .failed, attempt: 1, ordinal: -4)
        let stateOnly = persistedJob("no-staging", .running, attempt: 3, ordinal: -9)
        let partialStaged = persistedJob("has-path-but-no-identity", .staged, attempt: 4, ordinal: -7, path: "/not-admitted")
        let repairInput = SteamDownloadJobStore.PersistedState(
            version: 5, jobs: [priorFailed, partialStaged, interruptedComplete, stateOnly])
        try JSONEncoder().encode(repairInput).write(to: repairURL, options: .atomic)
        var restoreReads = 0
        let normalized = SteamDownloadJobStore(persistenceURL: repairURL, now: {
            defer { restoreReads += 1 }
            return repairStamp.addingTimeInterval(Double(restoreReads))
        })
        precondition(restoreReads == 2 && normalized.lastSaveSucceeded)
        precondition(normalized.jobs.map(\.state) == [.failed, .staged, .failed, .queued])
        precondition(normalized.jobs[0] == priorFailed && normalized.jobs[1].stagingPath == nil)
        precondition(normalized.jobs[1].updatedAt == partialStaged.updatedAt && normalized.jobs[1].failureMessage == nil)
        precondition(normalized.jobs[2].updatedAt == repairStamp && normalized.jobs[2].stagingPath == interruptedComplete.stagingPath)
        precondition(normalized.jobs[3].updatedAt == stateOnly.updatedAt && normalized.jobs[3].failureMessage == nil)
        precondition(normalized.history.map(\.attempt) == [2, 1] && normalized.history[1].terminalAt == priorFailed.updatedAt)
        let durableRepair = try Data(contentsOf: repairURL)
        let decodedRepair = try JSONDecoder().decode(SteamDownloadJobStore.PersistedState.self, from: durableRepair)
        precondition(decodedRepair.jobs == normalized.jobs && decodedRepair.history == normalized.history)
        let afterRepair = SteamDownloadJobStore(persistenceURL: repairURL, now: {
            restoreReads += 1
            return repairStamp
        })
        precondition(restoreReads == 3 && afterRepair.jobs == normalized.jobs && afterRepair.history == normalized.history)
        let unchangedRepairBytes = try Data(contentsOf: repairURL)
        precondition(unchangedRepairBytes == durableRepair)
        precondition(afterRepair.enqueue(workshopItemId: "999", title: "Next", accountSteamId: matrixAccount).job.queueOrdinal == -1)
        print("Download startup projection: original ordering, duplicate attempts, queue clock and durable reopen PASS")

        print("Download history: current v5 recovery, old-format rejection, retention, account clear and atomic failure PASS")
    }
}
'''
        with tempfile.TemporaryDirectory(prefix="mwx-steam-history-") as directory:
            root = pathlib.Path(directory).resolve()
            home, temporary = root / "home", root / "tmp"
            home.mkdir(); temporary.mkdir()
            environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(temporary) + "/")
            source = root / "Harness.swift"
            source.write_text(harness)
            binary = root / "history"
            subprocess.run(
                ["xcrun", "swiftc", "-parse-as-library", *map(str, SOURCES),
                 str(PROJECTION), str(source), "-o", str(binary)],
                check=True,
                timeout=120,
            )
            subprocess.run([str(binary), str(root)], env=environment, check=True, timeout=30)

if __name__ == "__main__":
    unittest.main()

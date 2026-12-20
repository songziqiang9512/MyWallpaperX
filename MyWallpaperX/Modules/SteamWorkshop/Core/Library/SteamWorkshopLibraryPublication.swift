import Foundation
import Darwin

nonisolated extension SteamWorkshopLibraryTransaction {
    static func contentURL(for commit: SteamWorkshopLibraryCommit, libraryRoot: URL) throws -> URL {
        try require(storageIdentity(for: commit) != nil)
        return libraryRoot.appendingPathComponent(try publicTypeDirectoryName(for: commit.contentType), isDirectory: true)
            .appendingPathComponent(commit.directoryName, isDirectory: true)
    }

    static func storageIdentity(containing url: URL, libraryRoot: URL) -> String? {
        guard url.isFileURL,
              let configuredLibrary = try? configuredRoot(libraryRoot) else { return nil }
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL

        for (contentType, typeDirectoryName) in publicTypeDirectories {
            let configuredTypeRoot = configuredLibrary.appendingPathComponent(typeDirectoryName, isDirectory: true)
            let typeRoot = configuredTypeRoot.resolvingSymlinksInPath().standardizedFileURL
            let typePrefix = typeRoot.path + "/"
            guard resolvedURL.path.hasPrefix(typePrefix) else { continue }
            let remainder = resolvedURL.path.dropFirst(typePrefix.count)
            guard let first = remainder.split(separator: "/", omittingEmptySubsequences: true).first else { continue }
            let name = String(first)
            // Open through the physical configured spelling. Foundation may abbreviate
            // /private/tmp to the /tmp symlink while resolving the comparison path.
            let directoryURL = configuredTypeRoot.appendingPathComponent(name, isDirectory: true)
            guard let root = try? absoluteDirectory(directoryURL),
                  let marker = try? markerCommit(in: root),
                  marker.contentType == contentType,
                  marker.directoryName == name,
                  let identity = storageIdentity(for: marker) else { continue }
            return identity
        }
        return nil
    }


    /// Public legacy discovery must fail closed for the entire managed naming
    /// namespace, even when a v2 marker is missing or corrupt. Otherwise a bare
    /// project file could become a second ready owner after metadata publication.
    static func isReservedManagedPublicDirectory(_ url: URL, libraryRoot: URL) -> Bool {
        guard url.isFileURL,
              (managedPublicDirectoryWorkshopID(url.lastPathComponent) != nil
                || FileManager.default.fileExists(atPath: url.appendingPathComponent(ownershipMarkerName).path)),
              let configuredLibrary = try? configuredRoot(libraryRoot),
              let physicalParent = try? configuredRoot(url.deletingLastPathComponent()) else { return false }
        return publicTypeDirectories.values.contains { typeDirectoryName in
            let expected = configuredLibrary.appendingPathComponent(typeDirectoryName, isDirectory: true)
            guard let physicalExpected = try? configuredRoot(expected) else { return false }
            return physicalExpected.standardizedFileURL.path
                == physicalParent.standardizedFileURL.path
        }
    }

    private static let publicationsName = ".mywallpaperx-steam-publications"
    private struct Publication: Codable {
        let prepared: SteamWorkshopLibraryCommit
        let current: SteamWorkshopLibraryCommit
        let metadata: Data
        let previousMetadata: Data?
        let previous: SteamWorkshopLibraryCommit?
    }
    private struct MetadataPointer: Decodable { let commit: SteamWorkshopLibraryCommit }

    static func canonicalCommit(_ prepared: SteamWorkshopLibraryCommit) throws -> SteamWorkshopLibraryCommit {
        try require(prepared.version == 2 && storageIdentity(for: prepared) != nil && !prepared.removed)
        return SteamWorkshopLibraryCommit(version: 3, workshopId: prepared.workshopId,
            jobId: prepared.jobId, attempt: prepared.attempt, directoryName: prepared.workshopId,
            manifestId: prepared.manifestId, contentDigest: prepared.contentDigest,
            contentType: prepared.contentType, entryPath: prepared.entryPath, committedAt: prepared.committedAt,
            generation: String(prepared.directoryName.dropFirst(prepared.workshopId.count + 1)),
            sceneReceipt: prepared.sceneReceipt)
    }

    private static func atomicWrite(_ data: Data, name: String, in root: FD) throws {
        let temporary = ".pending-" + UUID().uuidString
        let file = try openFile(root, temporary, create: true)
        defer { unlinkat(root.value, temporary, 0) }
        try write(data, to: file)
        try require(fsync(file.value) == 0)
        try require(renameat(root.value, temporary, root.value, name) == 0)
        try require(fsync(root.value) == 0)
    }

    /// Called with playback admission fenced by the service. Preparation stays immutable;
    /// only this durable publication intent may install or replace the clean ID directory.
    static func publishCanonical(_ prepared: SteamWorkshopLibraryCommit, metadata: Data, libraryRoot: URL) throws {
        let current = try canonicalCommit(prepared)
        let library = try absoluteDirectory(libraryRoot)
        let type = try directory(library, publicTypeDirectoryName(for: current.contentType))
        let candidate = try directory(type, prepared.directoryName)
        try require(try markerCommit(in: candidate) == prepared)
        var value = stat()
        let exists = fstatat(type.value, current.directoryName, &value, AT_SYMLINK_NOFOLLOW) == 0
        if !exists { try require(errno == ENOENT) }
        let previous = exists ? try markerCommit(in: directory(type, current.directoryName)) : nil
        if let previous { try require(previous.workshopId == current.workshopId
            && previous.contentType == current.contentType && previous.directoryName == current.directoryName) }
        _ = try directory(library, metadataName, create: true)
        let previousMetadata = try publishedMetadata(libraryRoot: libraryRoot, requireComplete: true,
            matchingItemID: current.workshopId)[current.workshopId]
        let intent = Publication(prepared: prepared, current: current, metadata: metadata,
            previousMetadata: previousMetadata, previous: previous)
        let journal = try directory(library, publicationsName, create: true)
        let journalName = current.workshopId + ".json"
        try require(fstatat(journal.value, journalName, &value, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT,
                    String(localized: "This item has a pending import transaction. Rescan, then try again."))
        try atomicWrite(try JSONEncoder().encode(intent), name: journalName, in: journal)
        try finishPublication(intent, libraryRoot: libraryRoot)
    }

    private static func finishPublication(_ intent: Publication, libraryRoot: URL) throws {
        let current = try canonicalCommit(intent.prepared)
        try require(current == intent.current && intent.metadata.count <= 4 * 1024 * 1024)
        let library = try absoluteDirectory(libraryRoot)
        let type = try directory(library, publicTypeDirectoryName(for: current.contentType))
        let indexed = try publishedMetadata(libraryRoot: libraryRoot, requireComplete: true,
            matchingItemID: current.workshopId)[current.workshopId]
        let indexedCommit = indexed.flatMap { try? JSONDecoder().decode(MetadataPointer.self, from: $0).commit }
        let committed = indexed == intent.metadata || indexedCommit == current
        var deletedCommit = indexedCommit
        deletedCommit?.removed = false
        let deleted = indexedCommit?.removed == true && deletedCommit == current
        try require(indexed == intent.previousMetadata || committed || deleted,
                    String(localized: "The download index changed; refusing to overwrite another import transaction."))
        let installed = try? markerCommit(in: directory(type, current.directoryName))
        try require(!committed || installed == current)
        if !deleted && installed != current {
            try require(installed == intent.previous, String(localized: "The target ID folder changed; overwriting local content is refused."))
            let candidate = try directory(type, intent.prepared.directoryName)
            let marker = try markerCommit(in: candidate)
            try require(marker == intent.prepared || marker == current)
            try atomicWrite(try JSONEncoder().encode(current), name: ownershipMarkerName, in: candidate)
            let flags = intent.previous == nil ? RENAME_EXCL : RENAME_SWAP
            try require(renameatx_np(type.value, intent.prepared.directoryName, type.value,
                current.directoryName, UInt32(flags)) == 0, String(localized: "Publishing the download directory failed; the library transaction is kept for recovery."))
            try require(fsync(type.value) == 0)
        }
        // A crash between directory exchange and metadata publication is replayed from
        // this exact intent before the next local scan; no directory alone becomes ready.
        do {
            if !committed && !deleted {
                try publish(metadata: intent.metadata, itemID: current.workshopId, libraryRoot: libraryRoot)
            }
        } catch {
            // Ordinary write failure restores the old path synchronously. If rollback
            // itself fails, retain the durable intent for recovery instead of guessing.
            let flags = intent.previous == nil ? RENAME_EXCL : RENAME_SWAP
            if renameatx_np(type.value, current.directoryName, type.value,
                intent.prepared.directoryName, UInt32(flags)) == 0 {
                let candidate = try directory(type, intent.prepared.directoryName)
                try atomicWrite(try JSONEncoder().encode(intent.prepared), name: ownershipMarkerName, in: candidate)
                let journal = try directory(library, publicationsName)
                _ = unlinkat(journal.value, current.workshopId + ".json", 0)
                _ = fsync(type.value)
            }
            throw error
        }
        if let previous = intent.previous {
            // Retire the old generation under a hidden spelling, without deleting
            // its payload on the caller's actor. The existing version GC owns cleanup.
            try require(previous.version == 3)
            guard let generation = previous.generation else { throw Failure(message: String(localized: "The previous version is missing its generation identity.")) }
            let retired = SteamWorkshopLibraryCommit(version: 2, workshopId: previous.workshopId,
                jobId: previous.jobId, attempt: previous.attempt,
                directoryName: previous.workshopId + "-" + generation,
                manifestId: previous.manifestId, contentDigest: previous.contentDigest,
                contentType: previous.contentType, entryPath: previous.entryPath,
                committedAt: previous.committedAt, sceneReceipt: previous.sceneReceipt)
            var backupInfo = stat()
            if fstatat(type.value, intent.prepared.directoryName, &backupInfo, AT_SYMLINK_NOFOLLOW) == 0 {
                let backup = try directory(type, intent.prepared.directoryName)
                let marker = try markerCommit(in: backup)
                try require(marker == previous || marker == retired)
                if marker != retired {
                    try atomicWrite(try JSONEncoder().encode(retired), name: ownershipMarkerName, in: backup)
                }
                try require(renameatx_np(type.value, intent.prepared.directoryName, type.value,
                    retiredPrefix + retired.directoryName, UInt32(RENAME_EXCL)) == 0)
                try require(fsync(type.value) == 0)
            } else { try require(errno == ENOENT) }
        }
        if let journal = try? directory(library, publicationsName) {
            _ = unlinkat(journal.value, current.workshopId + ".json", 0)
            _ = fsync(journal.value)
        }
        // 空的事务日志目录不必常驻：读侧（recoverPublications/publishCanonical）
        // 全部按需创建。有并发新意图时 ENOTEMPTY 自动放弃，无害。
        _ = unlinkat(library.value, publicationsName, AT_REMOVEDIR)
    }


    /// Only a missing entry can skip the playback-reference walk. Release
    /// the probe descriptor before that walk; recovery still opens its own journal.
    static func mayHavePublicationJournal(libraryRoot: URL) -> Bool {
        guard let library = try? absoluteDirectory(libraryRoot) else { return true }
        var entry = stat()
        return fstatat(library.value, publicationsName, &entry, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT
    }

    static func recoverPublications(libraryRoot: URL, retaining identities: Set<String> = [],
                                    matchingItemID: String? = nil) throws {
        guard let library = try? absoluteDirectory(libraryRoot),
              let journal = try? directory(library, publicationsName) else { return }
        for name in try childNames(journal) where name.hasSuffix(".json")
            && (matchingItemID == nil || name == matchingItemID! + ".json") {
            let data = try readData(openFile(journal, name), maximumBytes: 12 * 1024 * 1024)
            let intent = try JSONDecoder().decode(Publication.self, from: data)
            try require(name == intent.current.workshopId + ".json")
            let affected = [intent.prepared, intent.current, intent.previous].compactMap { $0 }
                .compactMap(storageIdentity(for:))
            guard identities.isDisjoint(with: affected) else { continue }
            try finishPublication(intent, libraryRoot: libraryRoot)
        }
        // 重放完所有意图后尝试撤掉空日志目录（finishPublication 内部也会
        // 逐条撤）；仍有未恢复意图时 ENOTEMPTY 自动放弃。
        _ = unlinkat(library.value, publicationsName, AT_REMOVEDIR)
    }

    /// Move the current source as one entry. Recursive cleanup of a project can
    /// remove playable files before failing in a protected child directory.
    @discardableResult
    static func removeContent(
        at url: URL, itemID: String, libraryRoot: URL, expectedCommit: SteamWorkshopLibraryCommit?,
        recycle: (URL) throws -> URL? = { source in
            var result: NSURL?
            try FileManager.default.trashItem(at: source, resultingItemURL: &result)
            return result as URL?
        }
    ) throws -> URL? {
        let library = try configuredRoot(libraryRoot)
        let parentURL = url.deletingLastPathComponent().standardizedFileURL
        try require(publicTypeDirectories.values.contains(parentURL.lastPathComponent)
            && (try configuredRoot(parentURL.deletingLastPathComponent())) == library)
        let parent = try directory(absoluteDirectory(library), parentURL.lastPathComponent)
        let name = url.lastPathComponent
        var value = stat()
        guard fstatat(parent.value, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let isDirectory = (value.st_mode & S_IFMT) == S_IFDIR
        let opened: FD
        let identity: SteamWorkshopStagingLeaseIdentity?
        if isDirectory {
            try require(name == itemID || name.hasPrefix(itemID + "-"))
            identity = try validatedFilesystemIdentity(value)
            opened = try directory(parent, name)
            if let expectedCommit {
                try require(try markerCommit(in: opened) == expectedCommit,
                    String(localized: "The download version changed. Refresh and try deleting again."))
            } else {
                var marker = stat()
                try require(fstatat(opened.value, ownershipMarkerName, &marker, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT,
                    String(localized: "The download version changed. Refresh and try deleting again."))
            }
        } else {
            try require((value.st_mode & S_IFMT) == S_IFREG && expectedCommit == nil && parentURL.lastPathComponent == "Video")
            identity = nil
            opened = try openFile(parent, name)
        }
        let pinned = try info(opened, regular: !isDirectory)
        if let identity { try require(try validatedFilesystemIdentity(pinned) == identity) }
        else { try require(samePinnedFileSnapshot(pinned, value)) }

        let source = library.appendingPathComponent(parentURL.lastPathComponent, isDirectory: true)
            .appendingPathComponent(name, isDirectory: isDirectory)
        var current = stat()
        let changed = String(localized: "The download version changed. Refresh and try deleting again.")
        try require(fstatat(parent.value, name, &current, AT_SYMLINK_NOFOLLOW) == 0, changed)
        if let identity { try require(try validatedFilesystemIdentity(current) == identity, changed) }
        else { try require(samePinnedFileSnapshot(current, pinned), changed) }

        // The system can recycle this entry even when it denies direct Trash access.
        return try recycle(source)
    }
}

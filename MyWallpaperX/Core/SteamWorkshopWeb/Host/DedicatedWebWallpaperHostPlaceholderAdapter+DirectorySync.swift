//
//  DedicatedWebWallpaperHostPlaceholderAdapter+DirectorySync.swift
//  MyWallpaperX
//

import Foundation
import Darwin

extension DedicatedWebWallpaperHostPlaceholderAdapter {
    /// Authored values only. Resolve links and check grants and file state at each use.
    struct ResourceProperties {
        struct Selection {
            let path: String
            let kind: WebWallpaperResourceGrant.Kind
            let usesFetchAll: Bool
        }

        private(set) var selections: [String: Selection] = [:]
        private(set) var fetchAll: [FetchAllDirectoryProperty] = []

        init(_ json: String?) {
            guard let data = json?.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            for (name, value) in root {
                guard let payload = value as? [String: Any],
                      let type = payload["type"] as? String,
                      let kind = WebWallpaperResourceGrant.Kind(rawValue: type.lowercased()),
                      let path = payload["value"] as? String else { continue }
                // Only the exact protocol spelling shares the watcher snapshot.
                let usesFetchAll = type == "directory" && payload["mode"] as? String == "fetchall"
                if usesFetchAll {
                    fetchAll.append(FetchAllDirectoryProperty(name: name, path: path))
                }
                if !path.isEmpty {
                    selections[name] = Selection(path: path, kind: kind, usesFetchAll: usesFetchAll)
                }
            }
        }
    }

    func currentResourceProperties() -> ResourceProperties {
        if let cachedResourceProperties { return cachedResourceProperties }
        let properties = ResourceProperties(currentRequest?.propertiesJSON)
        cachedResourceProperties = properties
        return properties
    }

    // Retire the old result, but keep its queue slot until completion. A rapid
    // sequence of request/revision changes therefore schedules only the latest.
    func invalidateFetchAllDirectorySync() {
        directorySyncRequestID &+= 1
        deferredDirectorySyncWorkItem?.cancel()
        deferredDirectorySyncWorkItem = nil
        if directoryScanState == .scanAgain { directoryScanState = .scanning }
    }

    func syncFetchAllDirectoryProperties() {
        guard let request = currentRequest else { return }
        guard directoryScanState == .idle else {
            directoryScanState = .scanAgain
            return
        }
        directoryScanState = .scanning
        // A watch event after a slider edit must not force a cold decode on the main thread.
        let fetchAll = cachedResourceProperties?.fetchAll
        directorySyncRequestID &+= 1
        let requestID = directorySyncRequestID
        let previousSnapshots = directorySnapshotsByProperty
        let cancellation = directoryResourceCancellation
        directorySyncQueue.async { [weak self] in
            guard let self else { return }
            let result = self.computeFetchAllDirectorySyncResult(
                using: fetchAll ?? ResourceProperties(request.propertiesJSON).fetchAll,
                previousSnapshots: previousSnapshots,
                rootURL: request.rootURL, grants: request.resourceGrants, cancellation: cancellation
            )
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // A filesystem event is not a new authority: publish this usable
                // result first. The follow-up diffs against the committed snapshot.
                let scanAgain = self.directoryScanState == .scanAgain
                self.directoryScanState = .idle
                guard self.phase == .ready || self.phase == .launching else { return }
                if requestID == self.directorySyncRequestID {
                    self.applyFetchAllDirectorySyncResult(result)
                }
                if scanAgain { self.syncFetchAllDirectoryProperties() }
            }
        }
    }

    func computeFetchAllDirectorySyncResult(
        using properties: [FetchAllDirectoryProperty],
        previousSnapshots: [String: DirectorySnapshot],
        rootURL: URL, grants: [WebWallpaperResourceGrant],
        cancellation: WebWallpaperLocalSchemeHandler.RequestCancellation? = nil
    ) -> FetchAllDirectorySyncResult {
        var watchedDirectoryPaths = Set<String>()
        var snapshotsByProperty: [String: DirectorySnapshot] = [:]
        var hasFetchAllDirectory = false
        var changeNotifications: [FetchAllDirectoryNotification] = []
        var accessNotifications: [FetchAllDirectoryAccessNotification] = []
        var statusesByDirectoryPath: [String: DirectorySyncStatus] = [:]
        // Share the encoded list only for the same completed scan. Retain
        // each snapshot until this pass ends, even if a name is reused.
        typealias InitialList = (snapshot: DirectorySnapshot, literal: String)
        var firstDirectoryFileList: InitialList?
        var otherDirectoryFileLists: [ObjectIdentifier: InitialList] = [:]
        let initialMultipleProperties = properties.count > 1 && previousSnapshots.isEmpty

        for property in properties {
            let propertyName = property.name
            let directoryPath = property.path
            let pathIsEmpty = directoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let nextStatus: DirectorySyncStatus
            // Resolve an alias for sharing only after a scan delivered a source.
            // A miss still performs the live authorization in directorySyncStatus.
            if !pathIsEmpty, !statusesByDirectoryPath.isEmpty,
               let canonicalPath = WebWallpaperResourceGrant.authorizedURL(URL(fileURLWithPath: directoryPath),
                    kind: .directory, rootURL: rootURL, grants: grants)?.path,
               cancellation?.isCancelled != true,
               let existing = statusesByDirectoryPath[canonicalPath] {
                nextStatus = existing
            } else {
                nextStatus = directorySyncStatus(forPath: directoryPath, rootURL: rootURL,
                    grants: grants, cancellation: cancellation)
                if let sourcePath = nextStatus.snapshot.sourceDirectoryPath {
                    statusesByDirectoryPath[sourcePath] = nextStatus
                }
            }
            hasFetchAllDirectory = hasFetchAllDirectory || (!pathIsEmpty
                && nextStatus.errorMessage != "directory_not_authorized" && cancellation?.isCancelled != true)
            let nextSnapshot = nextStatus.snapshot
            let previousSnapshot = previousSnapshots[propertyName]

            if nextStatus.isAccessible, let sourcePath = nextSnapshot.sourceDirectoryPath {
                // Watch the same canonical directory that produced the value.
                // A later symlink retarget is resolved by the next synchronization.
                watchedDirectoryPaths.insert(sourcePath)
            }

            if initialMultipleProperties, nextSnapshot.filesByPath.count >= 16 {
                let literal: String
                let identity = ObjectIdentifier(nextSnapshot)
                if let firstDirectoryFileList, firstDirectoryFileList.snapshot === nextSnapshot {
                    literal = firstDirectoryFileList.literal
                } else if let previous = otherDirectoryFileLists[identity] {
                    literal = previous.literal
                } else {
                    literal = WebWallpaperHostSupport.javaScriptArrayLiteral(from: nextSnapshot.filesByPath.keys.sorted())
                    if firstDirectoryFileList == nil { firstDirectoryFileList = (nextSnapshot, literal) }
                    else { otherDirectoryFileLists[identity] = (nextSnapshot, literal) }
                }
                snapshotsByProperty[propertyName] = nextSnapshot
                changeNotifications.append(.init(propertyName: propertyName, addedLiteral: literal))
                accessNotifications.append(.init(propertyName: propertyName, errorMessage: nextStatus.errorMessage))
                continue
            }

            let previousFiles = previousSnapshot?.filesByPath ?? [:]
            let nextFiles = nextSnapshot.filesByPath

            var inserted = 0
            let addedOrChanged = nextFiles.compactMap { path, modifiedAt -> String? in
                if let previousTime = previousFiles[path] { return previousTime == modifiedAt ? nil : path }
                inserted += 1
                return path
            }.sorted()

            // Count the common keys while finding additions and edits. A
            // quiet or append-only directory has no removed keys to discover.
            let removed = previousFiles.count == nextFiles.count - inserted
                ? [] : previousFiles.keys.filter { nextFiles[$0] == nil }.sorted()

            // 变更事件只在有真实差异时投递（与 access 通知的
            // previousError != nextError 去重同纪律）：静止目录的 10s 轮询
            // 不再向每个 endpoint 派发空集事件——`wallpaper-directory-files-changed`
            // 的语义是"发生了变更"。首次同步 previousFiles 为空，非空目录的
            // added 即全量必然非空，初始投递不受影响（零文件目录首同步无事件，
            // 与 access 事件 nil==nil 去重的既有口径一致）。
            if addedOrChanged.isEmpty, removed.isEmpty,
               let previousSnapshot, previousSnapshot.sourceDirectoryPath == nextSnapshot.sourceDirectoryPath {
                // No replay or random draw needs to rebuild its index because
                // the new scan delivered the same file facts for this source.
                snapshotsByProperty[propertyName] = previousSnapshot
            } else {
                snapshotsByProperty[propertyName] = nextSnapshot
            }
            if addedOrChanged.isEmpty == false || removed.isEmpty == false {
                changeNotifications.append(
                    FetchAllDirectoryNotification(
                        propertyName: propertyName,
                        addedOrChangedFiles: addedOrChanged,
                        removedFiles: removed
                    )
                )
            }
            accessNotifications.append(
                FetchAllDirectoryAccessNotification(
                    propertyName: propertyName,
                    errorMessage: nextStatus.errorMessage
                )
            )
        }

        let obsoletePropertyNames = previousSnapshots.keys.filter { snapshotsByProperty[$0] == nil }
        for propertyName in obsoletePropertyNames {
            let removed = previousSnapshots[propertyName]?.filesByPath.keys.sorted() ?? []
            changeNotifications.append(
                FetchAllDirectoryNotification(
                    propertyName: propertyName,
                    addedOrChangedFiles: [],
                    removedFiles: removed
                )
            )
        }

        return FetchAllDirectorySyncResult(
            watchedDirectoryPaths: watchedDirectoryPaths,
            snapshotsByProperty: snapshotsByProperty,
            accessNotifications: accessNotifications.sorted { $0.propertyName < $1.propertyName },
            changeNotifications: changeNotifications.sorted { $0.propertyName < $1.propertyName },
            hasFetchAllDirectory: hasFetchAllDirectory
        )
    }

    func applyFetchAllDirectorySyncResult(_ result: FetchAllDirectorySyncResult) {
        directorySnapshotsByProperty = result.snapshotsByProperty
        let obsoleteErrorKeys = directoryAccessErrorsByProperty.keys.filter {
            result.snapshotsByProperty[$0] == nil
        }
        for key in obsoleteErrorKeys {
            directoryAccessErrorsByProperty.removeValue(forKey: key)
        }

        reconfigureDirectoryWatchers(with: result.watchedDirectoryPaths)

        if result.hasFetchAllDirectory {
            startDirectoryWatchTimer()
        } else {
            stopAllDirectoryWatchers()
            stopDirectoryWatchTimer()
        }

        // Commit each transition once, even when no document is ready yet.
        let accessUpdates = result.accessNotifications.compactMap { notification -> String? in
            let name = notification.propertyName
            let message = notification.errorMessage
            guard directoryAccessErrorsByProperty[name] != message else { return nil }
            directoryAccessErrorsByProperty[name] = message
            let property = WebWallpaperHostSupport.javaScriptQuotedString(name)
            let error = WebWallpaperHostSupport.javaScriptQuotedString(message ?? "")
            return "window.__myWallpaperNotifyDirectoryAccessError(\(property), \(error));"
        }
        forEachWebView { webView in
            for notification in result.changeNotifications {
                pushDirectoryState(notification.scriptBody, webView: webView)
            }
            for body in accessUpdates {
                pushDirectoryState(body, webView: webView)
            }
        }
    }

    func directorySyncStatus(forPath path: String, rootURL: URL, grants: [WebWallpaperResourceGrant],
                             cancellation: WebWallpaperLocalSchemeHandler.RequestCancellation? = nil) -> DirectorySyncStatus {
        guard cancellation?.isCancelled != true else {
            return DirectorySyncStatus(snapshot: DirectorySnapshot(filesByPath: [:]),
                isAccessible: false, errorMessage: "directory_request_cancelled")
        }
        // URL(fileURLWithPath: "") resolves to the process working directory.
        // Reject before URL construction: an unset author property grants no
        // directory and must never enumerate the App/repository/current folder.
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DirectorySyncStatus(snapshot: DirectorySnapshot(filesByPath: [:]),
                isAccessible: false, errorMessage: "directory_path_empty")
        }
        guard let directoryURL = WebWallpaperResourceGrant.authorizedURL(URL(fileURLWithPath: path),
            kind: .directory, rootURL: rootURL, grants: grants) else {
            return DirectorySyncStatus(snapshot: DirectorySnapshot(filesByPath: [:]),
                isAccessible: false, errorMessage: "directory_not_authorized")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) else {
            return DirectorySyncStatus(
                snapshot: DirectorySnapshot(filesByPath: [:]),
                isAccessible: false,
                errorMessage: "directory_not_found"
            )
        }
        guard isDirectory.boolValue else {
            return DirectorySyncStatus(
                snapshot: DirectorySnapshot(filesByPath: [:]),
                isAccessible: false,
                errorMessage: "directory_path_is_not_directory"
            )
        }
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .isHiddenKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return DirectorySyncStatus(
                snapshot: DirectorySnapshot(filesByPath: [:]),
                isAccessible: false,
                errorMessage: "directory_enumerator_unavailable"
            )
        }

        var filesByPath: [String: TimeInterval] = [:]
        for case let url as URL in enumerator {
            guard cancellation?.isCancelled != true else {
                return DirectorySyncStatus(snapshot: DirectorySnapshot(filesByPath: [:]),
                    isAccessible: false, errorMessage: "directory_request_cancelled")
            }
            guard let authorized = WebWallpaperResourceGrant.authorizedURL(url,
                rootURL: rootURL, grants: grants) else { continue }
            let values = try? authorized.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .isHiddenKey])
            guard values?.isRegularFile == true, values?.isHidden != true else { continue }
            let modifiedAt = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            filesByPath[authorized.path] = modifiedAt
        }
        return DirectorySyncStatus(
            snapshot: DirectorySnapshot(sourceDirectoryPath: directoryURL.path, filesByPath: filesByPath),
            isAccessible: true,
            errorMessage: nil
        )
    }

    func startDirectoryWatchTimer() {
        guard directoryWatchTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .seconds(10), repeating: .seconds(10))
        timer.setEventHandler { [weak self] in
            self?.pollFetchAllDirectoryProperties()
        }
        directoryWatchTimer = timer
        timer.resume()
    }

    func stopDirectoryWatchTimer() {
        directoryWatchTimer?.setEventHandler {}
        directoryWatchTimer?.cancel()
        directoryWatchTimer = nil
    }

    func reconfigureDirectoryWatchers(with paths: Set<String>) {
        let obsoletePaths = Set(directoryWatchersByDirectory.keys).subtracting(paths)
        for path in obsoletePaths {
            stopDirectoryWatcher(at: path)
        }

        for path in paths where directoryWatchersByDirectory[path] == nil {
            startDirectoryWatcher(at: path)
        }
    }

}

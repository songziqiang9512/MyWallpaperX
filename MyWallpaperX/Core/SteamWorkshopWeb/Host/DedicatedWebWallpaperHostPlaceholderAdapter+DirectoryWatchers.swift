import Foundation
import WebKit
import Darwin

extension DedicatedWebWallpaperHostPlaceholderAdapter {
    func startDirectoryWatcher(at path: String) {
        guard let request = currentRequest,
              let authorized = WebWallpaperResourceGrant.authorizedURL(URL(fileURLWithPath: path), kind: .directory,
                rootURL: request.rootURL, grants: request.resourceGrants) else { return }
        let canonicalPath = authorized.path
        guard directoryWatchersByDirectory[canonicalPath] == nil else { return }
        let fileDescriptor = open(authorized.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .delete, .rename, .attrib, .extend, .link, .revoke],
            queue: .main
        )
        let watcher = DirectoryWatcher(fileDescriptor: fileDescriptor, source: source)
        source.setEventHandler { [weak self, weak watcher] in
            guard let self, let watcher,
                  self.directoryWatchersByDirectory[canonicalPath] === watcher else { return }
            let events = watcher.source.data
            if !events.isDisjoint(with: [.delete, .rename, .revoke]) {
                // A vnode can leave while the selected path stays the same.
                // The next authorized scan must open the path again.
                self.stopDirectoryWatcher(at: canonicalPath)
            }
            self.pollFetchAllDirectoryProperties()
        }
        source.setCancelHandler {
            close(fileDescriptor)
        }
        directoryWatchersByDirectory[canonicalPath] = watcher
        source.resume()
    }

    func stopDirectoryWatcher(at path: String) {
        guard let watcher = directoryWatchersByDirectory.removeValue(forKey: path) else { return }
        watcher.source.setEventHandler {}
        watcher.source.cancel()
    }

    func stopAllDirectoryWatchers() {
        for path in Array(directoryWatchersByDirectory.keys) {
            stopDirectoryWatcher(at: path)
        }
    }

    /// fetchall 目录的事件入口（DispatchSource 事件与 10s 定时器共用）：
    /// 同一时间窗只安排一次，不让持续写入一直把截止时间推迟。装载和资源变更直接同步。
    func pollFetchAllDirectoryProperties() {
        guard phase == .ready || phase == .launching,
              let request = currentRequest, deferredDirectorySyncWorkItem == nil else { return }
        let requestID = request.id
        let resourceRevision = request.resourceRevision
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let current = self.currentRequest,
                  current.id == requestID, current.resourceRevision == resourceRevision else { return }
            self.deferredDirectorySyncWorkItem = nil
            if current.propertiesJSON != nil { self.syncFetchAllDirectoryProperties() }
        }
        deferredDirectorySyncWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.directorySyncDebounceInterval,
            execute: workItem
        )
    }

    func pushDirectoryState(_ body: String, webView: WKWebView) {
        deliverStatePush(to: webView) { endpoint in
            sequencedPushScript(body, sequence: endpoint.advancePushSequence())
        }
    }
}

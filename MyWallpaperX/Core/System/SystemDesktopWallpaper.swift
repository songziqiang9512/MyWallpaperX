import AppKit

/// NSWorkspace retains file URLs. A temporary capture can be transferred to
/// the desktop, but a video preview must remain available to its cache.
@MainActor final class SystemDesktopWallpaper {
    enum Source {
        case still(URL)
        case videoPreview(URL)
        case capture(URL)
    }

    private struct DisplayWrite {
        let originalURL: URL?
        let originalOptions: [NSWorkspace.DesktopImageOptionKey: Any]
        var lastWrittenURL: URL
        var lastWrittenOptions: [NSWorkspace.DesktopImageOptionKey: Any]
    }

    private let directory: URL
    private var writes: [UInt32: DisplayWrite] = [:]
    private var appliedStill = false

    // Discover copies left by earlier runs once. Subsequent writes only retire our own files.
    private lazy var desktopCopies: Set<String> = {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("system-wallpaper-active-") })
    }()

    init(directory: URL) {
        self.directory = directory
    }

    func apply(_ source: Source) throws {
        let url: URL
        switch source {
        case .still(let image):
            try write(image, requireAllDisplays: true)
            appliedStill = true
            return
        case .videoPreview(let preview):
            url = newDesktopURL()
            try FileManager.default.copyItem(at: preview, to: url)
        case .capture(let temporary):
            url = newDesktopURL()
            try FileManager.default.moveItem(at: temporary, to: url)
        }
        do {
            try write(url, requireAllDisplays: false)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        removePreviousCopies(keeping: url)
    }

    // macOS may reuse old pixels when the same URL is written again.
    private func newDesktopURL() -> URL {
        directory.appendingPathComponent("system-wallpaper-active-\(UUID().uuidString).jpg")
    }

    private func write(_ url: URL, requireAllDisplays: Bool) throws {
        let workspace = NSWorkspace.shared
        let previous = NSScreen.screens.map { screen in
            (screen, workspace.desktopImageURL(for: screen), workspace.desktopImageOptions(for: screen) ?? [:])
        }
        var applied: [Int] = []
        var failures: [String] = []
        for (index, (screen, _, _)) in previous.enumerated() {
            do {
                try workspace.setDesktopImageURL(url, for: screen, options: [:])
                applied.append(index)
            } catch {
                failures.append(error.localizedDescription)
            }
        }

        // Static selection is transactional. Dynamic sync keeps each success.
        let rollback = requireAllDisplays && !failures.isEmpty
        for index in applied {
            let (screen, oldURL, options) = previous[index]
            if rollback {
                if let oldURL {
                    do {
                        try workspace.setDesktopImageURL(oldURL, for: screen, options: options)
                        continue
                    } catch { failures.append(String(localized: "Restore failed: \(error.localizedDescription)")) }
                } else { failures.append(String(localized: "Couldn’t restore the original system wallpaper")) }
                // Failed rollback leaves a real App write, even though playback did not commit.
                appliedStill = true
            }
            guard let id = displayID(screen) else { continue }
            let actualOptions = workspace.desktopImageOptions(for: screen) ?? [:]
            if writes[id] == nil {
                writes[id] = DisplayWrite(originalURL: oldURL, originalOptions: options,
                    lastWrittenURL: url, lastWrittenOptions: actualOptions)
            } else {
                writes[id]?.lastWrittenURL = url
                writes[id]?.lastWrittenOptions = actualOptions
            }
        }
        if rollback || applied.isEmpty {
            let failureDetail = failures.joined(separator: "; ")
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "Couldn’t set the system wallpaper: \(failureDetail)")])
        }
    }

    func restoreOnTermination(syncEnabled: Bool) {
        defer { writes.removeAll(); appliedStill = false }
        guard appliedStill, !syncEnabled else { return }
        let workspace = NSWorkspace.shared
        for screen in NSScreen.screens {
            guard let id = displayID(screen), let saved = writes[id], let original = saved.originalURL,
                  workspace.desktopImageURL(for: screen) == saved.lastWrittenURL,
                  NSDictionary(dictionary: workspace.desktopImageOptions(for: screen) ?? [:])
                    .isEqual(NSDictionary(dictionary: saved.lastWrittenOptions)) else { continue }
            do { try workspace.setDesktopImageURL(original, for: screen, options: saved.originalOptions) }
            catch { NSLog("MWX desktop restoration failed: %@", error.localizedDescription) }
        }
    }

    private func displayID(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// A previous run or the user can have selected a file before our first write.
    /// Cleanup enumerates the cache root, so retain the containing slot as well.
    var protectedCacheEntries: Set<String> {
        let current = NSScreen.screens.compactMap { NSWorkspace.shared.desktopImageURL(for: $0) }
        let saved = writes.values.flatMap { [$0.originalURL, $0.lastWrittenURL].compactMap { $0 } }
        let root = directory.standardizedFileURL.pathComponents
        return Set((current + saved).compactMap { url in
            let path = url.standardizedFileURL.pathComponents
            guard path.count > root.count, path.starts(with: root) else { return nil }
            return path[root.count]
        })
    }

    private func removePreviousCopies(keeping current: URL) {
        let protected = protectedCacheEntries
        for name in desktopCopies where name != current.lastPathComponent && !protected.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            desktopCopies.remove(name)
        }
        desktopCopies.insert(current.lastPathComponent)
    }
}

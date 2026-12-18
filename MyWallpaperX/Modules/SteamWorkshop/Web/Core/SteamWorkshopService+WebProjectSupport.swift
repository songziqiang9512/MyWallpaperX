import Foundation

/// The author project used for property definitions, independent of download
/// status, previews, media discovery and the current installed-library pointer.
nonisolated struct SteamWorkshopWebPropertyDefinitionSource: Equatable, Sendable {
    let id: String
    let folderURL: URL
    let projectFileURL: URL?

    init(id: String, folderURL: URL, projectFileURL: URL?) {
        self.id = id
        self.folderURL = folderURL.resolvingSymlinksInPath().standardizedFileURL
        self.projectFileURL = projectFileURL?.resolvingSymlinksInPath().standardizedFileURL
    }

    init(record: SteamWorkshopDownloadRecord) {
        self.init(id: record.id, folderURL: record.folderURL, projectFileURL: record.projectFileURL)
    }
}

extension SteamWorkshopService {
    enum WebFallbackResourceSemantic {
        case file(fileType: String?)
        case directory
    }

    nonisolated static let webResourcePathPrefixes = [
        "files/",
        "directories/",
        "images/",
        "image/",
        "img/",
        "background/",
        "backgrounds/",
        "bg/",
        "audio/",
        "video/"
    ]

    nonisolated static let webFallbackDirectoryKeyAliases: Set<String> = [
        "customdirectory",
        "directory",
        "folder"
    ]

    nonisolated static let webFallbackVideoKeyAliases: Set<String> = [
        "bgvideo",
        "customvideo",
        "selectvideo",
        "video"
    ]

    nonisolated static let webFallbackImageKeyAliases: Set<String> = [
        "image",
        "background_image",
        "foreground_image",
        "backgroundimage",
        "backgroundimageb",
        "customimagebackgroundimg",
        "bgimage"
    ]

    nonisolated static func fallbackResourceSemantic(forKey key: String, rawPath: String) -> WebFallbackResourceSemantic? {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedKey.contains("color") || normalizedKey.contains("colour") {
            return nil
        }
        let normalizedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .lowercased()
        if parseWebColorComponents(from: normalizedPath) != nil {
            return nil
        }

        if normalizedPath.hasPrefix("directories/")
            || webFallbackDirectoryKeyAliases.contains(normalizedKey)
            || normalizedKey.contains("directory")
            || normalizedKey.contains("folder") {
            return .directory
        }

        let looksLikeResourcePath = webResourcePathPrefixes.contains(where: { normalizedPath.hasPrefix($0) })
        let prefersVideo = webFallbackVideoKeyAliases.contains(normalizedKey)
            || normalizedKey.contains("video")
            || normalizedKey.contains("movie")
        let prefersAudio = normalizedKey.contains("audio")
            || normalizedKey.contains("music")
            || normalizedKey.contains("sound")
        let prefersImage = webFallbackImageKeyAliases.contains(normalizedKey)
            || normalizedKey.contains("image")
            || normalizedKey.contains("img")
            || normalizedKey.contains("background")
            || normalizedKey.contains("bg")
        guard looksLikeResourcePath || prefersVideo || prefersAudio || prefersImage else { return nil }
        let pathExtension = URL(fileURLWithPath: normalizedPath).pathExtension.lowercased()
        guard looksLikeResourcePath || normalizedPath.contains("/") || !pathExtension.isEmpty else { return nil }

        switch pathExtension {
        case "jpg", "jpeg", "png", "pnga", "bmp", "gif", "svg", "webp": return .file(fileType: "image")
        case "webm", "ogv", "mp4", "mov", "m4v": return .file(fileType: "video")
        case "mp3", "wav", "flac", "m4a", "aac": return .file(fileType: "audio")
        case "ogg": return .file(fileType: prefersAudio ? "audio" : "video")
        default: break
        }
        if prefersImage {
            return .file(fileType: "image")
        }
        if prefersAudio {
            return .file(fileType: "audio")
        }
        if prefersVideo {
            return .file(fileType: "video")
        }
        return .file(fileType: nil)
    }
}

extension SteamWorkshopService {
    enum WebResourceReference {
        case local(String)
        case external(String)
    }


    nonisolated static func loadWebProjectRootStatic(for record: SteamWorkshopDownloadRecord) -> [String: Any]? {
        loadWebProjectRootStatic(projectFileURL: record.projectFileURL)
    }

    nonisolated static func loadWebProjectRootStatic(projectFileURL: URL?) -> [String: Any]? {
        guard let projectFileURL,
              let data = try? Data(contentsOf: projectFileURL),
              let root = loadWebProjectRootStatic(data: data) else { return nil }
        return root
    }

    nonisolated static func loadWebProjectRootStatic(data: Data?) -> [String: Any]? {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else {
            return nil
        }
        return root
    }

    nonisolated static func declaredWebEntryRelativePath(data: Data?) -> String? {
        guard let data, let project = try? JSONDecoder().decode(SteamWorkshopProject.self, from: data),
              let file = project.file?.trimmingCharacters(in: .whitespacesAndNewlines), !file.isEmpty else { return nil }
        return file.replacingOccurrences(of: "\\", with: "/")
    }

    func webPropertyDefinitionSource(for record: SteamWorkshopDownloadRecord) -> SteamWorkshopWebPropertyDefinitionSource? {
        guard record.contentType == .web else { return nil }
        let ownSource = SteamWorkshopWebPropertyDefinitionSource(record: record)
        guard record.isDependencyBackedWeb else { return ownSource }
        guard case let .available(itemID) = record.dependencyStatus else { return ownSource }
        if let pinnedFolder = record.dependencyHostFolderURL {
            // The caller already selected and leased this concrete host tree.
            // Its stable item ID is not the managed directory's generation name.
            return Self.webPropertyDefinitionSource(id: itemID, folderURL: pinnedFolder)
        }
        // Unpinned legacy records retain the original discovery authority and
        // priority. That compatibility branch can still scan installed content.
        let dependencyRecord = latestDownloadRecord(for: itemID)
            ?? buildInstalledRecord(at: webLibraryRootURL.appendingPathComponent(itemID, isDirectory: true))
            ?? buildInstalledRecord(at: sceneLibraryRootURL.appendingPathComponent(itemID, isDirectory: true))
        guard let dependencyRecord, dependencyRecord.contentType == .web,
              dependencyRecord.webEntryURL != nil else { return ownSource }
        return SteamWorkshopWebPropertyDefinitionSource(id: itemID, folderURL: dependencyRecord.folderURL,
            projectFileURL: dependencyRecord.projectFileURL)
    }

    /// Only verifies the known folder and its optional standard project. The
    /// pinned path must never trigger library, HTML, video or preview discovery.
    nonisolated private static func webPropertyDefinitionSource(
        id: String, folderURL: URL
    ) -> SteamWorkshopWebPropertyDefinitionSource? {
        let folder = folderURL.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let project = folder.appendingPathComponent("project.json")
        let hasProject = (try? project.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        return SteamWorkshopWebPropertyDefinitionSource(id: id, folderURL: folder,
            projectFileURL: hasProject ? project : nil)
    }

    nonisolated static func webSampleStructure(record: SteamWorkshopDownloadRecord,
        propertyCount: Int, fileNames: Set<String>) -> SteamWorkshopWebSampleStructure {
        if record.isDependencyBackedWeb { return .dependencyBackedShell }
        if fileNames.contains("spine-player.js") || fileNames.contains("spine-player4.1.js") { return .spineWebCharacter }
        if fileNames.contains("shaders") { return .shaderOrCanvasWeb }
        if propertyCount > 150 { return .megaConfigDashboardWeb }
        if fileNames.contains("audio") || fileNames.contains("video") { return .multimediaDashboardWeb }
        if propertyCount > 0 { return .propertyDrivenHTMLWeb }
        return .basicHTMLWeb
    }

    func webPresetValues(for record: SteamWorkshopDownloadRecord) -> [String: SteamWorkshopWebPropertyValue] {
        Self.webPresetValues(for: record)
    }

    nonisolated static func webPresetValues(for record: SteamWorkshopDownloadRecord) -> [String: SteamWorkshopWebPropertyValue] {
        guard record.contentType == .web,
              let root = Self.loadWebProjectRootStatic(for: record) else { return [:] }
        return webPresetValues(projectRoot: root)
    }

    nonisolated static func webPresetValues(projectRoot: [String: Any]?) -> [String: SteamWorkshopWebPropertyValue] {
        guard let preset = projectRoot?["preset"] as? [String: Any] else {
            return [:]
        }

        var values: [String: SteamWorkshopWebPropertyValue] = [:]
        for (key, rawValue) in preset {
            guard let value = Self.webPropertyValue(from: rawValue) else {
                continue
            }
            values[key] = value
        }
        return values
    }

    /// 纯 URL/record 推导，无 actor 状态：运行时缓存的签名扫描在后台线程
    /// 复用（nonisolated），不要往这里加任何 self 可变状态访问。
    nonisolated func effectiveWebRootURL(for record: SteamWorkshopDownloadRecord, entryURL: URL) -> URL {
        let standardizedEntryDirectory = entryURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .deletingLastPathComponent()

        if let hostRoot = record.webHostRootURL {
            let standardizedHostRoot = hostRoot.resolvingSymlinksInPath().standardizedFileURL
            if standardizedEntryDirectory.path == standardizedHostRoot.path
                || standardizedEntryDirectory.path.hasPrefix(standardizedHostRoot.path + "/") {
                return standardizedHostRoot
            }
        }

        if let projectFileURL = record.projectFileURL {
            let projectRootURL = projectFileURL
                .deletingLastPathComponent()
                .resolvingSymlinksInPath()
                .standardizedFileURL
            if standardizedEntryDirectory.path == projectRootURL.path
                || standardizedEntryDirectory.path.hasPrefix(projectRootURL.path + "/") {
                return projectRootURL
            }
        }

        let standardizedRecordFolder = record.folderURL.resolvingSymlinksInPath().standardizedFileURL
        if standardizedEntryDirectory.path == standardizedRecordFolder.path
            || standardizedEntryDirectory.path.hasPrefix(standardizedRecordFolder.path + "/") {
            return standardizedRecordFolder
        }

        return standardizedEntryDirectory
    }

    nonisolated func webRelativePath(for fileURL: URL, under rootURL: URL) -> String {
        let normalizedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let normalizedFile = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard Self.isWebPath(normalizedFile, insideRootPath: normalizedRoot) else {
            return fileURL.lastPathComponent
        }
        let relativeURL = fileURL.resolvingSymlinksInPath().standardizedFileURL
            .path.replacingOccurrences(of: normalizedRoot, with: "", options: [.anchored])
        let relative = relativeURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return relative.isEmpty ? fileURL.lastPathComponent : relative
    }

    private nonisolated static let localResourceReferencePattern = try? NSRegularExpression(
        pattern: #"(?:^|[\s<])(?:src|href)\s*=\s*(?:\"([^\"]+)\"|'([^']+)'|([^\s\"'=<>`]+))|url\(\s*['\"]?([^'\")]+)['\"]?\s*\)|import\s+[\"']([^\"']+)[\"']"#, options: [.caseInsensitive])
    private nonisolated static let externalResourceReferencePattern = try? NSRegularExpression(
        pattern: #"\bhttps?://[^\s"'`<>\\]+"#, options: [.caseInsensitive])
    private nonisolated static let trailingExternalReferencePunctuation = CharacterSet(charactersIn: ".,;:!?)]}")

    // Consume matches in their original two-pass order, without retaining the
    // NSTextCheckingResult arrays and a second external-reference array.
    nonisolated static func enumerateWebResourceReferences(in content: String, receive: @escaping (WebResourceReference) -> Void) {
        guard let localResourceReferencePattern else { return }
        let fullRange = NSRange(content.startIndex..<content.endIndex, in: content)
        localResourceReferencePattern.enumerateMatches(in: content, range: fullRange) { match, _, _ in
            guard let match else { return }
            for index in 1..<match.numberOfRanges {
                let capture = match.range(at: index)
                guard capture.location != NSNotFound, let range = Range(capture, in: content) else { continue }
                let raw = content[range].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                let lowered = raw.lowercased()
                if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("//")
                    || lowered.hasPrefix("data:") || lowered.hasPrefix("javascript:") || lowered.hasPrefix("about:") {
                    receive(.external(raw))
                } else if !raw.hasPrefix("#") {
                    receive(.local(raw))
                }
                return
            }
        }
        externalResourceReferencePattern?.enumerateMatches(in: content, range: fullRange) { match, _, _ in
            guard let match, let range = Range(match.range, in: content) else { return }
            let raw = content[range].trimmingCharacters(in: trailingExternalReferencePunctuation)
            if !raw.isEmpty { receive(.external(raw)) }
        }
    }

    nonisolated static func resolveWebResourceURL(_ path: String, relativeTo fileURL: URL, rootURL: URL) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        if let fragmentIndex = normalized.firstIndex(of: "#") {
            normalized = String(normalized[..<fragmentIndex])
        }
        if let queryIndex = normalized.firstIndex(of: "?") {
            normalized = String(normalized[..<queryIndex])
        }
        normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.isEmpty == false else { return nil }
        let candidate: URL
        if normalized.hasPrefix("/") {
            candidate = rootURL.appendingPathComponent(String(normalized.dropFirst()))
        } else {
            candidate = fileURL.deletingLastPathComponent().appendingPathComponent(normalized)
        }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard isWebPath(resolved.path, insideRootPath: rootPath) else { return nil }
        return resolved
    }

    nonisolated static func shouldScanWebDependencyFile(named fileName: String) -> Bool {
        // Ordinary ASCII paths are unambiguous. Leave dotfiles, extra
        // punctuation, Unicode and Foundation path quirks on the old rule.
        if let ordinary = fileName.utf8.withContiguousStorageIfAvailable({ bytes -> Bool? in
            var lastDot: Int?
            var component = 0
            for (index, byte) in bytes.enumerated() {
                switch byte {
                case 65...90, 97...122, 48...57, 45, 95: break
                case 46: lastDot = index
                case 47: lastDot = nil; component = index + 1
                default: return nil
                }
            }
            guard let lastDot, lastDot > component, bytes[component] != 46,
                  (2...4).contains(bytes.count - lastDot - 1) else { return nil }
            let suffix = fileName.utf8.index(fileName.utf8.startIndex, offsetBy: lastDot + 1)
            return isWebDependencyExtension(fileName[suffix...].lowercased())
        }) ?? nil {
            return ordinary
        }
        return isWebDependencyExtension(URL(fileURLWithPath: fileName).pathExtension.lowercased())
    }

    private nonisolated static func isWebDependencyExtension(_ ext: String) -> Bool {
        switch ext {
        case "html", "htm", "css", "js", "json": true
        default: false
        }
    }

    private nonisolated static func isWebPath(_ path: String, insideRootPath rootPath: String) -> Bool {
        let normalizedRoot = rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath
        guard path == normalizedRoot || path.hasPrefix(normalizedRoot + "/") else {
            return false
        }
        return true
    }
}

import Foundation

nonisolated extension SteamWorkshopDownloadRecord {
    var webEntryURL: URL? {
        guard let entryHTMLURL,
              FileManager.default.fileExists(atPath: entryHTMLURL.path) else {
            return nil
        }
        return entryHTMLURL
    }

    var webHostRootURL: URL? {
        guard let resolvedWebRootURL,
              FileManager.default.fileExists(atPath: resolvedWebRootURL.path) else {
            return nil
        }
        return resolvedWebRootURL
    }

    var webShellRootURL: URL {
        folderURL.resolvingSymlinksInPath().standardizedFileURL
    }

    var webOwnEntryURL: URL? {
        guard let ownEntryHTMLURL,
              FileManager.default.fileExists(atPath: ownEntryHTMLURL.path) else {
            return nil
        }
        return ownEntryHTMLURL
    }

    var webDependencyHostEntryURL: URL? {
        guard let dependencyHostEntryHTMLURL,
              FileManager.default.fileExists(atPath: dependencyHostEntryHTMLURL.path) else {
            return nil
        }
        return dependencyHostEntryHTMLURL
    }



    var isDependencyBackedWeb: Bool {
        guard contentType == .web, dependencyItemID != nil else { return false }
        if case .missing = dependencyStatus { return entryHTMLURL == nil }
        return true
    }

    var requiredWebDependencyID: String? {
        guard contentType == .web, entryHTMLURL == nil,
              case let .missing(id) = dependencyStatus else { return nil }
        return id
    }
}

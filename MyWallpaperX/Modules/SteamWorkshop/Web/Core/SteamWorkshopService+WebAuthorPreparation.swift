import Foundation

extension SteamWorkshopService {
    struct WebAuthorPreparationAdmission {
        let inputs: WebRuntimeCacheManifestInputs
        let lifetime: PlaybackResourceLifetime?
    }

    func admitWebAuthorPreparation(for record: SteamWorkshopDownloadRecord) -> WebAuthorPreparationAdmission? {
        guard !Task.isCancelled, record.contentType == .web else { return nil }
        let inputs = webRuntimeCacheManifestInputs(for: record)
        guard inputs.authorSourceAvailable, !removingDownloadIDs.contains(record.id),
              inputs.dependencyItemID.map(removingDownloadIDs.contains) != true else { return nil }
        // Each consumed tree is protected once. Entry/project paths inside these
        // roots do not need to reopen and decode the same version marker again.
        let roots = Set([inputs.ownFolderURL, inputs.propertySource?.folderURL, inputs.rootURL].compactMap { $0 })
        let distinctTrees = roots.filter { candidate in
            !roots.contains { other in other != candidate && candidate.path.hasPrefix(other.path + "/") }
        }
        do {
            let lifetime = try libraryVersionLifetime(recordID: record.id, consumedRoots: Array(distinctTrees))
            return WebAuthorPreparationAdmission(inputs: inputs, lifetime: lifetime)
        } catch { return nil }
    }

    private func webAuthorPreparationIsCurrent(_ inputs: WebRuntimeCacheManifestInputs) -> Bool {
        !Task.isCancelled && !removingDownloadIDs.contains(inputs.recordID)
            && inputs.dependencyItemID.map(removingDownloadIDs.contains) != true
            && inputs.authorLanguageKeys == WorkshopPropertyDisplayResolver.languageVersion
            && inputs.language == Self.resolvedWebWallpaperLanguage()
    }

    nonisolated enum WebAuthorReadOrigin { case memo, disk, parsed }

    // One author-only read order for synchronous inspection and playback.
    // The caller still owns memo publication and the optional write ticket.
    nonisolated func readWebAuthorProduct(for record: SteamWorkshopDownloadRecord,
        inputs: WebRuntimeCacheManifestInputs, memo: CachedWebProjectDescriptor?,
        recheckCancellationAfterParse: Bool) -> (author: CachedWebProjectDescriptor, origin: WebAuthorReadOrigin)? {
        if let memo, memo.matches(inputs) { return (memo, .memo) }
        if let disk = Self.loadCachedAnalysisDescriptor(inputs: inputs) { return (disk, .disk) }
        let reader = WebAuthorFileReader()
        guard let captured = captureWebAuthorInput(record: record, inputs: inputs, reader: reader),
              let product = parseWebProjectDescriptorCore(record: record, captured: captured),
              !recheckCancellationAfterParse || !Task.isCancelled else { return nil }
        return (reader.cachedProduct(product, inputs: inputs), .parsed)
    }

    func resolvedWebAuthorProduct(for record: SteamWorkshopDownloadRecord,
        admission: WebAuthorPreparationAdmission) async -> ResolvedWebProjectDescriptor? {
        let inputs = admission.inputs
        let memo = webProjectDescriptorCache[record.id]
        let publication = SteamWorkshopWebRuntimeCachePublication.shared.begin(key: inputs.analysisFileURL.path)
        let work = Task.detached(priority: .userInitiated) { [weak self] () -> CachedWebProjectDescriptor? in
            guard let self, !Task.isCancelled,
                  let read = self.readWebAuthorProduct(for: record, inputs: inputs, memo: memo,
                      recheckCancellationAfterParse: true) else { return nil }
            if read.origin == .parsed {
                Self.saveWebAnalysisCache(read.author, inputs: inputs, publication: publication)
            }
            return read.author
        }
        // Even cancellation waits for the actual reader to finish before the
        // caller's single version lifetime can be released.
        let author = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard let author, webAuthorPreparationIsCurrent(inputs) else { return nil }
        if author.isReusable, SteamWorkshopWebRuntimeCachePublication.shared.isCurrent(publication) {
            webProjectDescriptorCache[record.id] = author
        }
        return author.product
    }
}

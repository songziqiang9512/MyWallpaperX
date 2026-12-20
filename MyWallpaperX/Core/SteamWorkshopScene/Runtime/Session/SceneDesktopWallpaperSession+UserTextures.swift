import Foundation
import Metal
import QuartzCore

extension SceneDesktopWallpaperSession {
    final class PendingUserTextureUpdate {
        let updatedKeys: Set<String>
        let promotedKey: String?
        var blocksScriptFrame: Bool
        let cancellation = SceneWallpaperLaunchCancellation()
        var resourceTask: Task<Void, Never>?
        private var retirementDrain: DispatchGroup?
        var completion: (@MainActor (ScenePlaybackTextureUpdateOutcome) -> Void)?

        init(updatedKeys: Set<String> = [], promotedKey: String? = nil, blocksScriptFrame: Bool = false,
             retirementDrain: DispatchGroup,
             completion: (@MainActor (ScenePlaybackTextureUpdateOutcome) -> Void)? = nil) {
            self.updatedKeys = updatedKeys
            self.promotedKey = promotedKey
            self.blocksScriptFrame = blocksScriptFrame
            self.completion = completion
            self.retirementDrain = retirementDrain
            retirementDrain.enter()
        }

        func finishResourceWork() {
            let drain = retirementDrain
            retirementDrain = nil
            drain?.leave()
        }

        func finish(_ outcome: ScenePlaybackTextureUpdateOutcome) {
            let callback = completion
            completion = nil
            callback?(outcome)
        }
    }

    // Cancellation cannot interrupt every decoder. A pending loader needs
    // these four inputs, never the old Scene's complete prepared graph.
    nonisolated private struct UserTextureLoadInput: Sendable {
        let device: MTLDevice
        let queue: SceneTextureUploadCommandQueue
        let cache: SceneTextureDecodeCacheBudget
        let mediaDirectory: URL

        @MainActor init(_ context: SceneDesktopWallpaperLaunchContext) {
            let resources = context.preparedDeviceResources
            device = resources.device
            queue = resources.baseImages.textureLoader.uploadCommandQueue
            cache = resources.baseImages.textureLoader.decodeCacheBudget
            mediaDirectory = context.privateMediaCacheDirectory
        }
    }

    func applyUserTextureUpdate(
        _ update: ScenePlaybackTextureUpdate,
        resolvedURLs: [String: URL],
        completion: @escaping @MainActor (ScenePlaybackTextureUpdateOutcome) -> Void
    ) {
        guard !drainStarted, let context = launchContext, context.recordID == update.recordID,
              let registry = videoTextureSourceRegistry else {
            completion(.unavailable)
            return
        }
        let selectedKeys = Set(update.references.keys)
        let keys = selectedKeys.union(update.resetKeys)
        // One selected/reset key is one failure and supersession atom. The
        // control plane sends a whole-panel reset as individual key requests.
        guard keys.count == 1, selectedKeys.isDisjoint(with: update.resetKeys),
              Set(update.values.keys) == keys, Set(resolvedURLs.keys) == selectedKeys,
              update.values.values.allSatisfy({ $0.stringValue != nil }) else {
            completion(.failed("texture-update-invalid-payload"))
            return
        }
        let demands = context.userTextureDemands
        let admittedKeys = Set(demands.map(\.propertyKey))
        var candidateState = context.liveState
        guard keys.isSubset(of: admittedKeys), candidateState.apply(
            replacements: update.values, changedPropertyKeys: keys,
            unavailableConsumerTargets: unavailableLiveConsumerTargets(in: context),
            retiredScriptCallbackTargets: retiredPropertyCallbackTargets(
                in: context, propertyKeys: keys),
            preparedTexturePropertyKeys: admittedKeys
        ) else {
            completion(.unavailable)
            return
        }
        guard keys.allSatisfy({ update.revision > latestUserTextureRevisions[$0, default: 0] }),
              nextUserTextureGeneration < UInt64.max else {
            completion(.superseded)
            return
        }
        for pending in pendingUserTextureUpdates.values
            where !pending.updatedKeys.isDisjoint(with: keys) {
            pending.cancellation.cancel()
        }
        keys.forEach { latestUserTextureRevisions[$0] = update.revision }
        nextUserTextureGeneration += 1
        let generation = nextUserTextureGeneration
        let pending = PendingUserTextureUpdate(updatedKeys: keys, retirementDrain: retiringSurfaceDrain, completion: completion)
        pendingUserTextureUpdates[generation] = pending
        let token = pending.cancellation
        let device = context.preparedDeviceResources.device
        let scriptGeneration = context.propertyVectorScriptProgram.generation
        let identities = Set(demands.filter { keys.contains($0.propertyKey) })
        let selectedIdentities = Set(identities.filter { selectedKeys.contains($0.propertyKey) })
            .union(selectedKeys.compactMap {
                SceneUserPropertyTextureIdentity(propertyKey: $0, purpose: .premultipliedColor)
            })

        pending.resourceTask = Task { @MainActor [weak self] in
            defer { pending.finishResourceWork() }
            guard let self else { pending.finish(.superseded); return }
            defer { self.pendingUserTextureUpdates.removeValue(forKey: generation) }
            @MainActor func isCurrent() -> Bool {
                guard let current = self.launchContext else { return false }
                return current.recordID == update.recordID
                    && current.propertyVectorScriptProgram.generation == scriptGeneration
                    && current.preparedDeviceResources.device.registryID == device.registryID
                    && self.videoTextureSourceRegistry === registry
                    && keys.allSatisfy { self.latestUserTextureRevisions[$0] == update.revision }
                    && !token.isCancelled && !Task.isCancelled
            }
            let input: UserTextureLoadInput
            let budget: SceneUserPropertyTextureLoader.ColorBudget
            do {
                guard isCurrent(), let context = self.launchContext else {
                    pending.finish(.superseded); return
                }
                input = .init(context)
                budget = context.userTextureColorBudget.merging(
                    SceneUserPropertyTextureLoader.projectedColorBudget(
                        context.userTextureProjection, keys: selectedKeys,
                        cover: self.currentUserTextureCover(in: context))
                ) { _, projected in projected }
            }
            var loaded = await self.loadUserTextures(
                urls: resolvedURLs, identities: identities, input: input,
                generation: generation, budget: budget, token: token
            )
            let replacementInput: UserTextureLoadInput?
            do {
                guard isCurrent(), let context = self.launchContext else {
                    pending.finish(.superseded); return
                }
                let needsReload = loaded.projectionReloadURLs.keys.contains { key in
                    guard let use = context.userTextureProjection[key],
                          let candidate = loaded.textureCandidates[key] else { return true }
                    return use.maximumCoverScale(forMappedSize: candidate.mappedSize)
                        < self.currentUserTextureCover(in: context)
                }
                replacementInput = needsReload ? .init(context) : nil
            }
            if let replacementInput {
                // Geometry overtook preparation. Retry under the same access scope.
                loaded = await self.loadUserTextures(
                    urls: resolvedURLs, identities: identities, input: replacementInput, generation: generation,
                    replacingGeneration: loaded.textureCandidates.values.first?.generation, token: token
                )
                guard isCurrent() else { pending.finish(.superseded); return }
            }
            guard loaded.hasPreparedResources(for: selectedIdentities) else {
                pending.finish(.failed("texture-update-resource-unavailable")); return
            }
            var candidates: [SceneVideoTextureSourceRegistry.UserPropertyCandidate] = []
            for declaration in loaded.videoDeclarations.values {
                guard let candidate = registry.makeUserPropertyCandidate(declaration: declaration, device: device),
                      await candidate.source.primeInitialFrame(isCancelled: {
                          token.isCancelled || Task.isCancelled
                      }) else {
                    pending.finish(isCurrent() ? .failed("texture-update-video-unavailable") : .superseded)
                    return
                }
                candidates.append(candidate)
            }
            guard isCurrent(), var current = self.launchContext else {
                pending.finish(.superseded); return
            }
            var liveState = current.liveState
            guard liveState.apply(
                replacements: update.values, changedPropertyKeys: keys,
                unavailableConsumerTargets: self.unavailableLiveConsumerTargets(in: current),
                retiredScriptCallbackTargets: self.retiredPropertyCallbackTargets(
                    in: current, propertyKeys: keys),
                preparedTexturePropertyKeys: admittedKeys
            ), candidates.allSatisfy(registry.canAdoptUserPropertyCandidate) else {
                pending.finish(.failed("texture-update-consumer-unavailable")); return
            }
            // One key, one candidate, no suspension point from admission
            // through every surface's immutable binding replacement.
            let hostTime = CACurrentMediaTime()
            for candidate in candidates {
                guard registry.adoptUserPropertyCandidate(candidate,
                    hostTime: hostTime, isPaused: self.sceneClock.isPaused) else {
                    pending.finish(.failed("texture-update-video-adoption-failed")); return
                }
            }
            if candidates.isEmpty { registry.retireUserPropertySources(propertyKeys: keys) }
            self.userPropertyTextureLoad = self.userPropertyTextureLoad.replacing(propertyKeys: keys, with: loaded)
            current.liveState = liveState
            self.launchContext = current
            self.publishUserPropertyTextureBindings(registry: registry, device: device)
            if self.sceneClock.isPaused { self.startFrameDriver() }
            pending.finish(.applied)
        }
    }

    private func loadUserTextures(
        urls: [String: URL], identities: Set<SceneUserPropertyTextureIdentity>,
        input: UserTextureLoadInput, generation: UInt64,
        budget: SceneUserPropertyTextureLoader.ColorBudget? = nil,
        replacingGeneration: SceneTextureResourceGeneration? = nil,
        opensScope: Bool = false,
        token: SceneWallpaperLaunchCancellation
    ) async -> SceneUserPropertyTextureLoadResult {
        await withCheckedContinuation { continuation in
            userTexturePreparationQueue.async {
                // Direct edits already hold the caller's scope through the transaction.
                let scopes = !opensScope ? [] :
                    urls.values.filter { $0.startAccessingSecurityScopedResource() }
                let loaded = SceneUserPropertyTextureLoader().load(
                    urlsByPropertyKey: urls, requestedIdentities: identities,
                    textureUploadCommandQueue: input.queue, textureDecodeCacheBudget: input.cache,
                    device: input.device, contentGeneration: generation, colorBudget: budget,
                    replacingGeneration: replacingGeneration, videoCacheDirectory: input.mediaDirectory,
                    isCancelled: { token.isCancelled }
                )
                scopes.forEach { $0.stopAccessingSecurityScopedResource() }
                continuation.resume(returning: loaded)
            }
        }
    }

    func promoteAutomaticUserTexturesIfNeeded() {
        guard !userPropertyTextureLoad.projectionReloadURLs.isEmpty, let context = launchContext else { return }
        let cover = currentUserTextureCover(in: context)
        let keys = userPropertyTextureLoad.projectionReloadURLs.keys.filter { key in
            guard let use = context.userTextureProjection[key],
                  let candidate = userPropertyTextureLoad.textureCandidates[key] else { return true }
            return use.maximumCoverScale(forMappedSize: candidate.mappedSize) < cover
        }
        promoteAutomaticUserTextures(keys: Set(keys))
    }

    func promoteAutomaticUserTextures(keys: Set<String>, blocksScriptFrame: Bool = false) {
        guard !drainStarted, let context = launchContext, let registry = videoTextureSourceRegistry else { return }
        for key in keys {
            if let work = pendingUserTextureUpdates.values.first(where: { $0.promotedKey == key }) {
                work.blocksScriptFrame = work.blocksScriptFrame || blocksScriptFrame
                continue
            }
            guard nextUserTextureGeneration < UInt64.max,
                  let identity = SceneUserPropertyTextureIdentity(propertyKey: key, purpose: .premultipliedColor),
                  case let .ready(inHand)? = userPropertyTextureLoad.providerStates[identity],
                  let url = userPropertyTextureLoad.projectionReloadURLs.removeValue(forKey: key) else { continue }
            nextUserTextureGeneration += 1
            let generation = nextUserTextureGeneration
            let work = PendingUserTextureUpdate(promotedKey: key, blocksScriptFrame: blocksScriptFrame,
                retirementDrain: retiringSurfaceDrain)
            pendingUserTextureUpdates[generation] = work
            let input = UserTextureLoadInput(context)
            work.resourceTask = Task { @MainActor [weak self] in
                defer { work.finishResourceWork() }
                guard let self else { return }
                let loaded = await self.loadUserTextures(
                    urls: [key: url], identities: [identity], input: input, generation: generation,
                    replacingGeneration: inHand.candidate.generation, opensScope: true, token: work.cancellation
                )
                self.pendingUserTextureUpdates.removeValue(forKey: generation)
                guard !self.drainStarted, !work.cancellation.isCancelled, !Task.isCancelled else { return }
                var published = false
                if case let .ready(current)? = self.userPropertyTextureLoad.providerStates[identity],
                   current.isSameAtom(as: inHand), loaded.hasCompletePublications(for: [identity]) {
                    self.userPropertyTextureLoad = self.userPropertyTextureLoad.replacing(
                        propertyKeys: [key], with: loaded)
                    self.publishUserPropertyTextureBindings(registry: registry,
                        device: input.device, resetsPausedColorHistory: true)
                    published = true
                }
                self.promoteAutomaticUserTexturesIfNeeded()
                if work.blocksScriptFrame || (published && self.sceneClock.isPaused) { self.startFrameDriver() }
            }
        }
    }

    func cancelPendingUserTextureUpdates(includingPromotions: Bool = true) {
        // Completion stays attached to the worker until it stops reading the
        // selected file, so daemon-owned security scope outlives the read.
        for pending in pendingUserTextureUpdates.values where includingPromotions || pending.promotedKey == nil {
            pending.cancellation.cancel()
            pending.resourceTask?.cancel()
        }
        latestUserTextureRevisions.removeAll()
    }

    func publishUserPropertyTextureBindings(registry: SceneVideoTextureSourceRegistry, device: MTLDevice,
        resetsPausedColorHistory: Bool = false) {
        let sources = registry.userPropertySources(
            declarations: userPropertyTextureLoad.videoDeclarations, device: device
        )
        for surface in surfaces.values {
            let view = surface.metalView
            view.adoptUserPropertyTextures(userPropertyTextureLoad, videoSources: sources)
            if resetsPausedColorHistory, sceneClock.isPaused, view.keepsSceneColorHistory {
                view.invalidateResolvedMaterialRuntime(reason: .allocationReprepare, notifyRender: false)
            }
            surface.didSubmitSimulationFrame = false
        }
    }

    func prepareInitialVideos() -> Bool {
        guard !drainStarted, let context = launchContext,
              let registry = videoTextureSourceRegistry else { return false }
        let pendingMetadata = registry.pendingSceneScriptMetadataSources
        let declarations = evaluationTransaction.committedSnapshot == nil
            ? userPropertyTextureLoad.videoDeclarations : [:]
        let device = context.preparedDeviceResources.device
        let domain = context.propertyVectorScriptProgram.domain
        if pendingMetadata.isEmpty && declarations.isEmpty {
            return releaseInitialVideoPreparation(device: device, domain: domain, registry: registry, candidates: [])
        }
        // AV may not return immediately on cancellation. It does not borrow
        // anything else from the retiring launch's prepared graph.
        let recordID = context.recordID
        let retirementDrain = retiringSurfaceDrain
        retirementDrain.enter()
        initialVideoPreparation = Task { @MainActor [weak self] in
            defer { retirementDrain.leave() }
            for source in pendingMetadata {
                guard !Task.isCancelled else { return }
                _ = await source.preparePlaybackMetadata()
            }
            var candidates: [SceneVideoTextureSourceRegistry.UserPropertyCandidate] = []
            for declaration in declarations.values {
                guard !Task.isCancelled,
                      let candidate = registry.makeUserPropertyCandidate(declaration: declaration, device: device),
                      await candidate.source.primeInitialFrame(isCancelled: { Task.isCancelled }) else {
                    if !Task.isCancelled, let self, let screen = self.surfaces.keys.first {
                        self.initialVideoPreparation = nil
                        self.onFirstFrameCompletion?(screen, false)
                    }
                    return
                }
                candidates.append(candidate)
            }
            guard !Task.isCancelled, let self, self.videoTextureSourceRegistry === registry,
                  self.launchContext?.recordID == recordID else { return }
            if !self.releaseInitialVideoPreparation(device: device, domain: domain,
                registry: registry, candidates: candidates),
               let screen = self.surfaces.keys.first {
                self.initialVideoPreparation = nil
                self.onFirstFrameCompletion?(screen, false)
            }
        }
        return true
    }

    private func releaseInitialVideoPreparation(
        device: MTLDevice, domain: SceneScriptQuickJSDomain?,
        registry: SceneVideoTextureSourceRegistry,
        candidates: [SceneVideoTextureSourceRegistry.UserPropertyCandidate]
    ) -> Bool {
        registry.completeSceneScriptMetadataPreparation()
        do {
            try domain?.configurePreparedVideoSources(registry.preparedVideoSourceReferences)
        } catch { return false }
        guard candidates.allSatisfy(registry.canAdoptUserPropertyCandidate) else { return false }
        let hostTime = CACurrentMediaTime()
        if evaluationTransaction.committedSnapshot == nil {
            let remainsPaused = sceneClock.isPaused
            sceneClock.reset(hostTime: hostTime)
            if remainsPaused { sceneClock.pause(hostTime: hostTime) }
        }
        for candidate in candidates {
            guard registry.adoptUserPropertyCandidate(candidate,
                hostTime: hostTime, isPaused: sceneClock.isPaused) else { return false }
        }
        initialVideoPreparation = nil
        if !candidates.isEmpty {
            publishUserPropertyTextureBindings(registry: registry, device: device)
        }
        startFrameDriver()
        return true
    }
}

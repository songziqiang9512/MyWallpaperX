import Foundation
import Metal

nonisolated enum SceneVideoCommandApplicationFailure: Error, Equatable {
    case unavailableLayer(Int)
    case invalidCommand(Int)
}

final class SceneVideoTextureSourceRegistry {
    nonisolated fileprivate struct SourceIdentity: Hashable {
        let owner: SceneVideoTexturePlaybackOwner
        let source: SceneTextureLoader.SourceKey
        let deviceRegistryID: UInt64
    }
    nonisolated private struct RegisteredSource {
        let source: SceneVideoTextureSource
        var observationIndex: Int?
        var consumerCount = 0
    }

    /// Pending preparation never enters `sources`. The request owns this
    /// candidate until the synchronous Session adoption transfers its source.
    final class UserPropertyCandidate {
        let source: SceneVideoTextureSource
        let identity: SceneUserPropertyTextureIdentity
        fileprivate weak var registry: SceneVideoTextureSourceRegistry?
        fileprivate let declaration: SceneUserPropertyVideoDeclaration
        fileprivate let sourceIdentity: SourceIdentity
        fileprivate let epoch: UInt64
        fileprivate var transferred = false
        fileprivate var cancelled = false

        fileprivate init(
            source: SceneVideoTextureSource,
            declaration: SceneUserPropertyVideoDeclaration,
            registry: SceneVideoTextureSourceRegistry,
            deviceRegistryID: UInt64,
            epoch: UInt64
        ) {
            self.source = source
            identity = declaration.identity
            self.declaration = declaration
            self.registry = registry
            sourceIdentity = .init(owner: .userProperty(declaration.identity),
                source: declaration.source, deviceRegistryID: deviceRegistryID)
            self.epoch = epoch
        }

        func cancel() {
            guard !transferred, !cancelled else { return }
            cancelled = true
            source.stop()
        }

        deinit {
            if !transferred && !cancelled {
                let source = source
                DispatchQueue.main.async { source.stop() }
            }
        }
    }

    nonisolated private final class PendingCandidate {
        weak var value: UserPropertyCandidate?
        init(_ value: UserPropertyCandidate) { self.value = value }
    }

    private let epoch: UInt64
    private let capturesLifecycleObservations: Bool
    private let webMPayloadDrain: DispatchGroup?
    private var sources: [SourceIdentity: RegisteredSource] = [:]
    /// Source rows stay stable for this launch; native incarnations prevent handle ABA.
    private var ordinarySources: [SceneVideoTextureSource?] = []
    private var preparedSourceIdentitiesByModel: [String: [SourceIdentity]] = [:]
    private var pendingUserPropertyCandidates: [SceneUserPropertyTextureIdentity: PendingCandidate] = [:]
    private var nextUserPropertyEpoch: UInt64
    private var isStopped = false
    private var pausedHostTime: TimeInterval?
    private var sourceIdentitiesByLayer: [Int: [SourceIdentity]] = [:]
    /// Frozen per-device draw bindings. Only topology changes write this COW
    /// projection; AV readiness and script metadata do not own render bindings.
    private var renderSourcesByDevice: [UInt64: [Int: SceneVideoTextureSource]] = [:]
    /// Copy-on-write projection of the first-device script observation.
    /// Membership and device order change only with source bindings.
    private var observationIndexByLayer: [Int: Int] = [:]

    init(
        epoch: UInt64,
        capturesLifecycleObservations: Bool = false,
        pausedHostTime: TimeInterval? = nil,
        webMPayloadDrain: DispatchGroup? = nil
    ) {
        self.epoch = epoch
        nextUserPropertyEpoch = epoch
        self.capturesLifecycleObservations = capturesLifecycleObservations
        self.webMPayloadDrain = webMPayloadDrain
        self.pausedHostTime = pausedHostTime
    }

    func makeUserPropertyCandidate(
        declaration: SceneUserPropertyVideoDeclaration,
        device: MTLDevice
    ) -> UserPropertyCandidate? {
        guard !isStopped, nextUserPropertyEpoch < UInt64.max else { return nil }
        // Consume an epoch even when this attempt fails. A later source must
        // never reuse a lifecycle identity that may have reached preparation.
        nextUserPropertyEpoch += 1
        let candidateEpoch = nextUserPropertyEpoch
        pendingUserPropertyCandidates.removeValue(forKey: declaration.identity)?.value?.cancel()
        guard declaration.identity.purpose == .premultipliedColor,
              currentUserFileMatches(declaration),
              let source = SceneVideoTextureSource(
                owner: .userProperty(declaration.identity), preparedFile: declaration.file,
                device: device, capturesLifecycleObservations: capturesLifecycleObservations
              ) else { return nil }
        guard currentUserFileMatches(declaration) else {
            source.stop()
            return nil
        }
        source.adoptLifecycleEpoch(candidateEpoch)
        let candidate = UserPropertyCandidate(source: source, declaration: declaration,
            registry: self, deviceRegistryID: device.registryID, epoch: candidateEpoch)
        pendingUserPropertyCandidates[declaration.identity] = PendingCandidate(candidate)
        return candidate
    }

    /// Boundary-only validation; ordinary frame lookup never stats a file.
    func canAdoptUserPropertyCandidate(_ candidate: UserPropertyCandidate) -> Bool {
        !isStopped && candidate.registry === self
            && !candidate.transferred && !candidate.cancelled
            && pendingUserPropertyCandidates[candidate.identity]?.value === candidate
            && candidate.identity.purpose == .premultipliedColor
            && candidate.epoch > epoch && candidate.epoch <= nextUserPropertyEpoch
            && candidate.source.owner == .userProperty(candidate.identity)
            && candidate.sourceIdentity.owner == candidate.source.owner
            && candidate.sourceIdentity.source == candidate.declaration.source
            && currentUserFileMatches(candidate.declaration)
            && candidate.source.hasCompletePrimedPublication(for: candidate.identity)
    }

    func adoptUserPropertyCandidate(
        _ candidate: UserPropertyCandidate,
        hostTime: TimeInterval, isPaused: Bool
    ) -> Bool {
        guard hostTime.isFinite,
              canAdoptUserPropertyCandidate(candidate),
              candidate.source.activatePrimed(
                hostTime: hostTime, isPaused: isPaused
              ) else {
            if candidate.registry === self { candidate.cancel() }
            return false
        }
        let replaced = sources.keys.filter {
            if case let .userProperty(property) = $0.owner {
                return property.propertyKey == candidate.identity.propertyKey
            }
            return false
        }
        // All fallible work ended above. Transfer ownership before retiring
        // the former decoder; no failed replacement may stop the live source.
        let retired = replaced.compactMap { sources.removeValue(forKey: $0)?.source }
        sources[candidate.sourceIdentity] = .init(source: candidate.source, observationIndex: nil)
        pendingUserPropertyCandidates.removeValue(forKey: candidate.identity)
        candidate.transferred = true
        retired.forEach { $0.stop() }
        return true
    }

    /// Immutable declarations select already-adopted sources without frame-time file I/O.
    func userPropertySources(
        declarations: [String: SceneUserPropertyVideoDeclaration], device: MTLDevice
    ) -> [SceneUserPropertyTextureIdentity: SceneVideoTextureSource] {
        guard !isStopped else { return [:] }
        var result: [SceneUserPropertyTextureIdentity: SceneVideoTextureSource] = [:]
        for (key, declaration) in declarations {
            guard declaration.identity.propertyKey == key,
                  declaration.identity.purpose == .premultipliedColor else { continue }
            let identity = SourceIdentity(owner: .userProperty(declaration.identity),
                source: declaration.source, deviceRegistryID: device.registryID)
            guard let source = sources[identity]?.source, source.owner == identity.owner else { continue }
            result[declaration.identity] = source
        }
        return result
    }

    func retireUserPropertySources(propertyKeys: Set<String>) {
        let pending = pendingUserPropertyCandidates.keys.filter { propertyKeys.contains($0.propertyKey) }
        for identity in pending {
            pendingUserPropertyCandidates.removeValue(forKey: identity)?.value?.cancel()
        }
        let retired = sources.keys.filter {
            if case let .userProperty(property) = $0.owner {
                return propertyKeys.contains(property.propertyKey)
            }
            return false
        }
        for identity in retired { sources.removeValue(forKey: identity)?.source.stop() }
    }

    func source(
        from url: SceneResourceView.FileInput,
        layerID: Int,
        cacheDirectory: URL,
        device: MTLDevice,
        loader: SceneTextureLoader,
        onSourceCreationFailure: (() -> Void)? = nil
    ) throws -> SceneVideoTextureSource? {
        guard !isStopped else { return nil }
        if case let .resource(handle) = url, handle.wasSelectedEntry,
           handle.owner.packageBacking != nil, url.pathExtension.lowercased() == "tex" {
            let sourceKey = try url.currentIdentity(checkCancellation: { try Task.checkCancellation() })
            if case .package = sourceKey {
                return try source(sourceKey: sourceKey, owner: .ordinary, layerID: layerID,
                    cacheDirectory: cacheDirectory, device: device,
                    loader: loader, makeDeclaration: { try loader.videoSourceDeclaration(from: url) },
                    onSourceCreationFailure: onSourceCreationFailure)
            }
        }
        guard let declaration = try loader.videoSourceDeclaration(from: url) else { return nil }
        // Loader selected and read this request's snapshot. Only independently
        // supplied declarations need the separate entry's current-source check.
        return try source(sourceKey: declaration.source, owner: .ordinary, layerID: layerID,
            cacheDirectory: cacheDirectory, device: device,
            loader: loader, makeDeclaration: { declaration }, onSourceCreationFailure: onSourceCreationFailure)
    }

    func source(
        declaration: SceneTextureLoader.VideoSourceDeclaration,
        owner: SceneVideoTexturePlaybackOwner,
        layerID: Int? = nil,
        cacheDirectory: URL,
        device: MTLDevice,
        loader: SceneTextureLoader,
        onSourceCreationFailure: (() -> Void)? = nil
    ) throws -> SceneVideoTextureSource? {
        guard !isStopped else { return nil }
        guard try declaration.input.currentIdentity(checkCancellation: { try Task.checkCancellation() })
                == declaration.source else { throw SceneResourceView.ReadError.sourceChanged }
        return try source(sourceKey: declaration.source, owner: owner, layerID: layerID,
            cacheDirectory: cacheDirectory, device: device,
            loader: loader, makeDeclaration: { declaration }, onSourceCreationFailure: onSourceCreationFailure)
    }

    func source(
        sourceKey: SceneTextureLoader.SourceKey,
        preparedFile: SceneVideoOwnedFile,
        owner: SceneVideoTexturePlaybackOwner,
        layerID: Int? = nil,
        device: MTLDevice,
        onSourceCreationFailure: (() -> Void)? = nil
    ) throws -> SceneVideoTextureSource? {
        try source(sourceKey: sourceKey, owner: owner, layerID: layerID, device: device) {
            let source = SceneVideoTextureSource(owner: owner, preparedFile: preparedFile,
                device: device, capturesLifecycleObservations: capturesLifecycleObservations)
            if source == nil { onSourceCreationFailure?() }
            return source
        }
    }

    private func source(
        sourceKey: SceneTextureLoader.SourceKey,
        owner: SceneVideoTexturePlaybackOwner,
        layerID: Int? = nil,
        cacheDirectory: URL,
        device: MTLDevice,
        loader: SceneTextureLoader,
        makeDeclaration: () throws -> SceneTextureLoader.VideoSourceDeclaration?,
        onSourceCreationFailure: (() -> Void)?
    ) throws -> SceneVideoTextureSource? {
        try source(sourceKey: sourceKey, owner: owner, layerID: layerID, device: device) {
            var completedFile: SceneVideoOwnedFile?
            var packageIdentity: SceneResourceView.PackageIdentity?
            var onWebMPrepared: (@Sendable (SceneVideoOwnedFile.Writer) throws -> Void)? = nil
            if case let .package(identity) = sourceKey {
                packageIdentity = identity
                completedFile = try SceneVideoOwnedFile.borrowCompletedAuthorVideo(
                    identity: identity, cacheDirectory: cacheDirectory,
                    checkCancellation: { try Task.checkCancellation() }
                )
                onWebMPrepared = { writer in
                    try SceneVideoOwnedFile.publishCompletedAuthorVideo(
                        writer, identity: identity,
                        cacheDirectory: cacheDirectory, checkCancellation: { try Task.checkCancellation() }
                    )
                }
            }
            let source: SceneVideoTextureSource?
            if let completedFile {
                source = SceneVideoTextureSource(owner: owner, preparedFile: completedFile,
                    device: device, capturesLifecycleObservations: capturesLifecycleObservations)
            } else {
                let declaration = try makeDeclaration()
                try Task.checkCancellation()
                guard let declaration else { return nil }
                guard declaration.source == sourceKey else { throw SceneResourceView.ReadError.sourceChanged }
                source = SceneVideoTextureSource(
                    owner: owner, mp4PayloadData: try declaration.loadPayload(using: loader), isWebM: declaration.isWebM,
                    cacheDirectory: cacheDirectory, device: device,
                    capturesLifecycleObservations: capturesLifecycleObservations,
                    packageIdentity: packageIdentity,
                    webMPayloadDrain: webMPayloadDrain,
                    onWebMPrepared: onWebMPrepared
                )
            }
            if source == nil {
                try Task.checkCancellation()
                onSourceCreationFailure?()
            }
            return source
        }
    }

    /// Every input shares the owner/device cache and lifecycle epoch.
    /// Materialize a payload or file lease only on a true miss.
    private func source(
        sourceKey: SceneTextureLoader.SourceKey,
        owner: SceneVideoTexturePlaybackOwner,
        layerID: Int? = nil,
        device: MTLDevice,
        makeSource: () throws -> SceneVideoTextureSource?
    ) throws -> SceneVideoTextureSource? {
        guard !isStopped else { return nil }
        try Task.checkCancellation()
        let identity = SourceIdentity(
            owner: owner,
            source: sourceKey,
            deviceRegistryID: device.registryID
        )
        if let entry = sources[identity] {
            try Task.checkCancellation()
            if owner == .ordinary, let layerID { bind(identity, to: layerID) }
            return entry.source
        }
        guard let source = try makeSource() else { return nil }
        try Task.checkCancellation()
        source.adoptLifecycleEpoch(epoch)
        if let pausedHostTime { source.pause(hostTime: pausedHostTime) }
        let index = owner == .ordinary ? ordinarySources.firstIndex(where: { $0 == nil }) ?? ordinarySources.count : nil
        if let index {
            if index == ordinarySources.count { ordinarySources.append(source) }
            else { ordinarySources[index] = source }
        }
        sources[identity] = .init(source: source, observationIndex: index)
        if owner == .ordinary, let layerID { bind(identity, to: layerID) }
        return source
    }

    private func bind(_ identity: SourceIdentity, to layerID: Int) {
        var bound = sourceIdentitiesByLayer[layerID] ?? []
        if let index = bound.firstIndex(where: { $0.deviceRegistryID >= identity.deviceRegistryID }) {
            if bound[index].deviceRegistryID == identity.deviceRegistryID {
                guard bound[index] != identity else { return }
                bound[index] = identity
            } else {
                bound.insert(identity, at: index)
            }
        } else {
            bound.append(identity)
        }
        replaceBindings(bound, for: layerID)
    }

    private func replaceBindings(_ identities: [SourceIdentity], for layerID: Int) {
        let previous = sourceIdentitiesByLayer[layerID] ?? []
        guard previous != identities else { return }
        for identity in previous where !identities.contains(identity) {
            sources[identity]?.consumerCount -= 1
            let device = identity.deviceRegistryID
            renderSourcesByDevice[device]?[layerID] = nil
            if renderSourcesByDevice[device]?.isEmpty == true { renderSourcesByDevice[device] = nil }
        }
        for identity in identities where !previous.contains(identity) {
            guard let source = sources[identity]?.source else { continue }
            sources[identity]?.consumerCount += 1
            renderSourcesByDevice[identity.deviceRegistryID, default: [:]][layerID] = source
        }
        sourceIdentitiesByLayer[layerID] = identities.isEmpty ? nil : identities
        observationIndexByLayer[layerID] = identities.first.flatMap { sources[$0]?.observationIndex }
    }

    private func currentUserFileMatches(_ declaration: SceneUserPropertyVideoDeclaration) -> Bool {
        do { return try SceneResourceView.FileInput.externalFile(declaration.file.url).currentIdentity() == declaration.source }
        catch { return false }
    }

    /// Preparation boundary only. The qualified catalog supplies eligibility;
    /// model aliases share this launch's existing file lease and Source.
    func prepareDynamicVideoSources(
        resources: [String: ScenePreparedDynamicImageResource],
        modelPaths: Set<String>, device: MTLDevice
    ) throws {
        for path in modelPaths.sorted() {
            guard case let .video(key, file, _)? = resources[path]?.product,
                  try source(sourceKey: key, preparedFile: file, owner: .ordinary, device: device) != nil else { continue }
            let identity = SourceIdentity(owner: .ordinary, source: key, deviceRegistryID: device.registryID)
            var identities = preparedSourceIdentitiesByModel[path] ?? []
            identities.removeAll { $0.deviceRegistryID == device.registryID }
            identities.append(identity)
            identities.sort { $0.deviceRegistryID < $1.deviceRegistryID }
            preparedSourceIdentitiesByModel[path] = identities
        }
    }

    var preparedVideoSourceReferences: [String: Int] {
        preparedSourceIdentitiesByModel.compactMapValues {
            $0.first.flatMap { sources[$0]?.observationIndex }
        }
    }

    func bindPreparedVideoConsumers(_ consumers: [Int: String]) {
        for (layerID, path) in consumers {
            if let identities = preparedSourceIdentitiesByModel[path.lowercased()] {
                replaceBindings(identities, for: layerID)
            }
        }
    }

    func retire(layerIDs: Set<Int>) {
        var affected: Set<SourceIdentity> = []
        for layerID in layerIDs {
            affected.formUnion(sourceIdentitiesByLayer[layerID] ?? [])
            replaceBindings([], for: layerID)
        }
        // Births and ordered actions have settled. Same-Source replacement
        // retains demand, so per-frame destroy/create never pauses a decoder.
        for identity in affected where sources[identity]?.consumerCount == 0 {
            sources[identity]?.source.suspendUnusedBackend()
        }
    }

    func layerSources(deviceRegistryID: UInt64) -> [Int: SceneVideoTextureSource] {
        renderSourcesByDevice[deviceRegistryID] ?? [:]
    }

    func sourceIncarnations(for layerIDs: Set<Int>, deviceRegistryID: UInt64) -> Set<UUID> {
        guard !layerIDs.isEmpty, let renderSources = renderSourcesByDevice[deviceRegistryID] else { return [] }
        var incarnations: Set<UUID> = []
        for layerID in layerIDs {
            if let source = renderSources[layerID] { incarnations.insert(source.sourceIncarnation) }
        }
        return incarnations
    }

    func pause(hostTime: TimeInterval) {
        guard pausedHostTime == nil else { return }
        pausedHostTime = hostTime
        sources.values.forEach {
            $0.source.pause(hostTime: hostTime)
        }
    }

    var pendingSceneScriptMetadataSources: [SceneVideoTextureSource] {
        ordinarySources.compactMap { source in
            source?.isPreparingItem == true ? source : nil
        }
    }

    func completeSceneScriptMetadataPreparation() {
        var invalidated: Set<Int> = []
        for (identity, entry) in sources {
            guard let index = entry.observationIndex,
                  !entry.source.hasPlaybackMetadata else { continue }
            ordinarySources[index] = nil
            sources[identity]?.observationIndex = nil
            invalidated.insert(index)
        }
        if !invalidated.isEmpty {
            observationIndexByLayer = observationIndexByLayer.filter { !invalidated.contains($0.value) }
        }
    }

    func sceneScriptSnapshots(
        hostTime: TimeInterval
    ) -> SceneScriptVideoFrameSnapshot {
        .init(sources: ordinarySources.map { $0?.playbackSnapshot(hostTime: hostTime) },
            layerBindings: observationIndexByLayer)
    }

    /// The fixed-point owner barrier already admitted the binding and payload.
    func applyAdmitted(_ command: SceneScriptMediaPlaybackCommand, timing: SceneFrameTiming) {
        for identity in sourceIdentitiesByLayer[command.layerID] ?? [] {
            sources[identity]?.source.apply(command.action, timing: timing)
        }
    }

    func validate(
        _ commands: [SceneScriptMediaPlaybackCommand],
        createdConsumers: [Int: String] = [:],
        timing: SceneFrameTiming
    ) -> Result<Void, SceneVideoCommandApplicationFailure> {
        var sourcesByLayer: [Int: [SceneVideoTextureSource]] = [:]
        for (index, command) in commands.enumerated() {
            if sourcesByLayer[command.layerID] == nil {
                let identities = sourceIdentitiesByLayer[command.layerID]
                    ?? createdConsumers[command.layerID].flatMap { preparedSourceIdentitiesByModel[$0.lowercased()] }
                sourcesByLayer[command.layerID] = identities?.compactMap { sources[$0]?.source }
            }
            guard let targets = sourcesByLayer[command.layerID],
                  let first = targets.first,
                  command.videoSourceIncarnation == first.sourceIncarnation else {
                return .failure(.unavailableLayer(command.layerID))
            }
            guard targets.allSatisfy({ $0.canApply(command.action) }) else {
                return .failure(.invalidCommand(index))
            }
        }
        return .success(())
    }

    func resume(hostTime: TimeInterval) {
        pausedHostTime = nil
        sources.values.forEach {
            $0.source.resume(hostTime: hostTime)
        }
    }

    /// Resolve one shared decode publication after all display consumers have
    /// sampled this simulation frame. GPU submission belongs to each consumer.
    func commitPreparedFrame() {
        sources.values.forEach { $0.source.commitPreparedFrame() }
    }

    func discardPreparedFrame() {
        sources.values.forEach { $0.source.discardPreparedFrame() }
    }

    func stop() {
        isStopped = true
        pendingUserPropertyCandidates.values.forEach { $0.value?.cancel() }
        pendingUserPropertyCandidates.removeAll()
        sources.values.forEach { $0.source.stop() }
        renderSourcesByDevice.removeAll()
        sources.removeAll()
        ordinarySources.removeAll()
        preparedSourceIdentitiesByModel.removeAll()
        sourceIdentitiesByLayer.removeAll()
        observationIndexByLayer.removeAll()
    }

    deinit {
        // Owner teardown stops the registry on the main actor before releasing it. Releasing the
        // dictionaries here is safe; this deinit must not touch main-actor decoder state.
    }
}

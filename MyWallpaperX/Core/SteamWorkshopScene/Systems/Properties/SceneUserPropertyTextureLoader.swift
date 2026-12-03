import Foundation
import Metal

/// Preparation owns the frozen file; only the video Source can publish frames.
nonisolated struct SceneUserPropertyVideoDeclaration {
    let identity: SceneUserPropertyTextureIdentity
    let file: SceneVideoOwnedFile
    let source: SceneTextureLoader.SourceKey
}

nonisolated struct SceneUserPropertyTextureLoadResult {
    let textures: [String: MTLTexture]
    let textureCandidates: [String: SceneTextureCandidate]
    let providerStates: [SceneUserPropertyTextureIdentity: SceneTextureProviderState]
    let videoDeclarations: [String: SceneUserPropertyVideoDeclaration]
    var projectionReloadURLs: [String: URL]
    let reportLines: [String]

    init(textures: [String: MTLTexture], textureCandidates: [String: SceneTextureCandidate],
         providerStates: [SceneUserPropertyTextureIdentity: SceneTextureProviderState],
         videoDeclarations: [String: SceneUserPropertyVideoDeclaration] = [:],
         projectionReloadURLs: [String: URL] = [:], reportLines: [String]) {
        self.textures = textures
        self.textureCandidates = textureCandidates
        self.providerStates = providerStates
        self.videoDeclarations = videoDeclarations
        self.projectionReloadURLs = projectionReloadURLs
        self.reportLines = reportLines
    }

    static let empty = Self(textures: [:], textureCandidates: [:], providerStates: [:], reportLines: [])

    func replacing(propertyKeys: Set<String>, with replacement: Self) -> Self {
        Self(
            textures: textures.filter { !propertyKeys.contains($0.key) }
                .merging(replacement.textures) { _, new in new },
            textureCandidates: textureCandidates.filter { !propertyKeys.contains($0.key) }
                .merging(replacement.textureCandidates) { _, new in new },
            providerStates: providerStates.filter { !propertyKeys.contains($0.key.propertyKey) }
                .merging(replacement.providerStates) { _, new in new },
            videoDeclarations: videoDeclarations.filter { !propertyKeys.contains($0.key) }
                .merging(replacement.videoDeclarations) { _, new in new },
            projectionReloadURLs: projectionReloadURLs.filter { !propertyKeys.contains($0.key) }
                .merging(replacement.projectionReloadURLs) { _, new in new },
            reportLines: replacement.reportLines
        )
    }

    func hasPreparedResources(for identities: Set<SceneUserPropertyTextureIdentity>) -> Bool {
        identities.allSatisfy {
            hasCompletePublications(for: [$0]) || videoDeclarations[$0.propertyKey]?.identity == $0
        }
    }

    func hasCompletePublications(for identities: Set<SceneUserPropertyTextureIdentity>) -> Bool {
        identities.allSatisfy {
            guard case let .ready(publication)? = providerStates[$0] else { return false }
            return publication.requestIdentity == .materialUserProperty($0)
                && publication.isComplete && publication.generationIsCurrent
        }
    }

    func satisfiesRequiredProperties(
        _ keys: Set<String>, selectedKeys: Set<String>,
        demands: Set<SceneUserPropertyTextureIdentity>
    ) -> Bool {
        satisfiesProperties(keys, selectedKeys: selectedKeys, demands: demands,
                            selectedResourcesReady: hasCompletePublications)
    }

    func satisfiesPreparedProperties(
        _ keys: Set<String>, selectedKeys: Set<String>,
        demands: Set<SceneUserPropertyTextureIdentity>
    ) -> Bool {
        satisfiesProperties(keys, selectedKeys: selectedKeys, demands: demands,
                            selectedResourcesReady: hasPreparedResources)
    }

    private func satisfiesProperties(
        _ keys: Set<String>, selectedKeys: Set<String>,
        demands: Set<SceneUserPropertyTextureIdentity>,
        selectedResourcesReady: (Set<SceneUserPropertyTextureIdentity>) -> Bool
    ) -> Bool {
        guard keys.isSubset(of: Set(demands.map(\.propertyKey))) else { return false }
        let identities = Set(demands.filter { keys.contains($0.propertyKey) })
            .union(keys.compactMap {
                SceneUserPropertyTextureIdentity(propertyKey: $0, purpose: .premultipliedColor)
            })
        let selected = Set(identities.filter { selectedKeys.contains($0.propertyKey) })
        return selectedResourcesReady(selected)
            && identities.subtracting(selected).allSatisfy {
                if case .absent? = providerStates[$0] { return true }
                return false
            }
    }

    var straightAlbedoTextures: [String: MTLTexture] {
        publishedTextures(for: .straightAlbedo)
    }

    var preservedTextures: [String: MTLTexture] {
        publishedTextures(for: .preservedChannels)
    }

    var publications: [
        SceneUserPropertyTextureIdentity: SceneTextureProviderPublication
    ] {
        providerStates.reduce(into: [:]) { result, pair in
            guard case let .ready(publication) = pair.value else { return }
            result[pair.key] = publication
        }
    }

    private func publishedTextures(
        for purpose: SceneTextureLoadPurpose
    ) -> [String: MTLTexture] {
        publications.reduce(into: [:]) { result, pair in
            guard pair.key.purpose == purpose else { return }
            result[pair.key.propertyKey] = pair.value.texture
        }
    }
}

nonisolated struct SceneUserPropertyTextureLoader {
    typealias ColorBudget = [String: SceneOrdinaryImageMipSelection]

    static func projectedColorBudget(
        _ projection: [String: SceneAutomaticTextureProjection.Source],
        keys: some Sequence<String>, cover: Double
    ) -> ColorBudget {
        keys.reduce(into: [:]) { budget, key in
            if let extent = projection[key]?.minimumExtent(for: cover) {
                budget[key] = .minimumExtent(extent)
            }
        }
    }

    private static let supportedFileExtensions: Set<String> = ["png", "jpg", "jpeg"]

    static func isVideo(url: URL) -> Bool {
        SceneVideoPayloadPreparation.supportsLocalVideo(url: url)
    }

    static func supports(url: URL) -> Bool {
        supportedFileExtensions.contains(url.pathExtension.localizedLowercase) || isVideo(url: url)
    }

    func load(
        urlsByPropertyKey: [String: URL],
        requestedIdentities: Set<SceneUserPropertyTextureIdentity> = [],
        textureUploadCommandQueue: SceneTextureUploadCommandQueue = .init(),
        textureDecodeCacheBudget: SceneTextureDecodeCacheBudget = .init(
            maximumBytes: 1_024 * 1_024 * 1_024
        ),
        device: MTLDevice,
        contentGeneration: UInt64 = 1,
        colorBudget: ColorBudget? = nil,
        replacingGeneration: SceneTextureResourceGeneration? = nil,
        videoCacheDirectory: URL? = nil,
        isCancelled: () -> Bool = { false }
    ) -> SceneUserPropertyTextureLoadResult {
        guard !urlsByPropertyKey.isEmpty || !requestedIdentities.isEmpty else {
            return SceneUserPropertyTextureLoadResult(
                textures: [:],
                textureCandidates: [:],
                providerStates: [:],
                reportLines: []
            )
        }
        return withoutActuallyEscaping(isCancelled) { isCancelled in
            let checkCancellation: () throws -> Void = {
                if isCancelled() { throw CancellationError() }
            }
            let loader = SceneTextureLoader(
                uploadCommandQueue: textureUploadCommandQueue,
                decodeCacheBudget: textureDecodeCacheBudget
            )
            var textures: [String: MTLTexture] = [:]
            var textureCandidates: [String: SceneTextureCandidate] = [:]
            var videoDeclarations: [String: SceneUserPropertyVideoDeclaration] = [:]
            var projectionReloadURLs: [String: URL] = [:]
            var providerStates: [
                SceneUserPropertyTextureIdentity: SceneTextureProviderState
            ] = [:]
            for identity in requestedIdentities {
                providerStates[identity] = urlsByPropertyKey[identity.propertyKey] == nil
                    ? .absent : .unavailable
            }
            var reportLines = ["sceneUserTextureRequestedCount: \(urlsByPropertyKey.count)"]
            for key in urlsByPropertyKey.keys.sorted() {
                guard !isCancelled(), let url = urlsByPropertyKey[key] else { break }
                let purposes = Set(requestedIdentities.filter { $0.propertyKey == key }.map(\.purpose))
                    .union([.premultipliedColor])
                for purpose in purposes {
                    if let identity = SceneUserPropertyTextureIdentity(propertyKey: key, purpose: purpose) {
                        providerStates[identity] = .unavailable
                    }
                }
                guard Self.supports(url: url) else {
                    reportLines.append("scene user texture \(key): unsupported \(url.pathExtension.lowercased())")
                    continue
                }
                if Self.isVideo(url: url) {
                    do {
                        guard purposes == [.premultipliedColor], let videoCacheDirectory,
                              let identity = SceneUserPropertyTextureIdentity(propertyKey: key, purpose: .premultipliedColor),
                              let source = try loader.sourceKey(for: .externalFile(url), checkCancellation: checkCancellation) else {
                            reportLines.append("scene user texture \(key): video-purpose-or-source-unavailable")
                            continue
                        }
                        let file = try SceneVideoOwnedFile.snapshot(
                            from: url, cacheDirectory: videoCacheDirectory, isCancelled: isCancelled,
                            isSourceCurrent: { try loader.sourceKey(for: .externalFile(url)) == source }
                        )
                        guard !isCancelled(), let frozenSource = try loader.sourceKey(for: .externalFile(file.url),
                            checkCancellation: checkCancellation) else { continue }
                        videoDeclarations[key] = .init(identity: identity, file: file, source: frozenSource)
                        reportLines.append("scene user texture \(key): video-prepared-awaiting-first-frame")
                    } catch {
                        reportLines.append("scene user texture \(key): video-prepare-failed (\(error))")
                    }
                    continue
                }
                do {
                    let outcomes = try loader.loadDirectImageCandidates(
                        from: .externalFile(url), purposes: purposes, device: device,
                        opaqueColorSelection: colorBudget?[key],
                        replacingGeneration: replacingGeneration,
                        isCancelled: isCancelled, checkCancellation: checkCancellation)
                    for purpose in purposes.sorted(by: { $0.reportToken < $1.reportToken }) {
                        guard !isCancelled(), let outcome = outcomes[purpose] else { break }
                        switch outcome {
                        case let .loaded(candidate):
                            if purpose == .premultipliedColor {
                                textures[key] = candidate.texture
                                textureCandidates[key] = candidate
                                if candidate.ordinaryMipReason == .resampledColor,
                                   case .minimumExtent? = colorBudget?[key] {
                                    projectionReloadURLs[key] = url
                                }
                            }
                            publish(candidate, propertyKey: key, contentGeneration: contentGeneration,
                                    into: &providerStates)
                            reportLines.append("scene user texture \(key) \(purpose.reportToken): OK "
                                + "\(url.lastPathComponent) -> \(candidate.texture.width)x\(candidate.texture.height)"
                                + " bytes=\(candidate.texture.allocatedSize)")
                        case let .failed(outcome):
                            reportLines.append("scene user texture \(key) \(purpose.reportToken): "
                                + failureDescription(outcome))
                        }
                    }
                } catch {
                    reportLines.append("scene user texture \(key): resource-read-failed (\(error))")
                }
            }
            reportLines.append("sceneUserTextureLoadedCount: \(textures.count)")
            let readyPurposeCount: (SceneTextureLoadPurpose) -> Int = { purpose in
                providerStates.reduce(into: 0) { count, pair in
                    guard pair.key.purpose == purpose,
                          case .ready = pair.value else { return }
                    count += 1
                }
            }
            reportLines.append(
                "sceneUserTextureStraightAlbedoLoadedCount: \(readyPurposeCount(.straightAlbedo))"
            )
            reportLines.append(
                "sceneUserTexturePreservedLoadedCount: \(readyPurposeCount(.preservedChannels))"
            )
            return SceneUserPropertyTextureLoadResult(
                textures: textures,
                textureCandidates: textureCandidates,
                providerStates: providerStates,
                videoDeclarations: videoDeclarations,
                projectionReloadURLs: projectionReloadURLs,
                reportLines: reportLines
            )
        }
    }

    private func failureDescription(_ outcome: SceneTextureLoadOutcome) -> String {
        switch outcome {
        case let .decodeFailed(message): "decode failed (\(message))"
        case let .resourceReadFailed(error): "resource read failed (\(error))"
        case let .textureAllocationFailed(width, height): "allocation failed at \(width)x\(height)"
        case .unsupportedFormat, .unsupportedTexFormat, .texNoEmbeddedImage, .texContainsVideoPayload:
            "unsupported image payload"
        case .loaded: "typed candidate unavailable"
        }
    }

    private func publish(
        _ candidate: SceneTextureCandidate,
        propertyKey: String,
        contentGeneration: UInt64,
        into states: inout [
            SceneUserPropertyTextureIdentity: SceneTextureProviderState
        ]
    ) {
        guard let identity = SceneUserPropertyTextureIdentity(
            propertyKey: propertyKey,
            purpose: candidate.purpose
        ) else { return }
        let publication = SceneTextureProviderPublication(
            requestIdentity: .materialUserProperty(identity),
            candidate: candidate, contentGeneration: contentGeneration
        )
        states[identity] = publication.isComplete ? .ready(publication) : .unavailable
    }
}

import CoreGraphics
import Foundation
import Metal
import simd

nonisolated enum SceneTextureCandidateLoadOutcome {
    case loaded(SceneTextureCandidate)
    case failed(SceneTextureLoadOutcome)
}

nonisolated struct SceneAnimatedTextureCandidate {
    let candidate: SceneTextureCandidate
    let frames: [SceneTexContainer.SpriteFrame]
}

nonisolated enum SceneAnimatedTextureCandidateLoadOutcome {
    case loaded(SceneAnimatedTextureCandidate)
    case invalidFrameMetadata
    case failed(SceneTextureLoadOutcome)
}

nonisolated private enum SceneAnimatedMaterialAtlasAdmission {
    case valid([SceneTexContainer.SpriteFrame])
    case invalidFrameMetadata
    case unsupportedStructure
}

nonisolated extension SceneTextureLoader {
    /// One request-local decoded image serves every representation even when
    /// the persistent decode budget declines admission. Nothing is published
    /// until the source snapshot and all requested candidates are complete.
    func loadDirectImageCandidates(
        from input: Input, purposes: Set<SceneTextureLoadPurpose>, device: MTLDevice,
        colorSelection: SceneOrdinaryImageMipSelection? = nil,
        replacingGeneration: SceneTextureResourceGeneration? = nil,
        isCancelled: () -> Bool = { false },
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> [SceneTextureLoadPurpose: SceneTextureCandidateLoadOutcome] {
        try checkCancellation?()
        guard !isCancelled(), let source = try sourceKey(for: input, checkCancellation: checkCancellation),
              replacingGeneration.map({ $0 == Self.textureIdentity(for: source).generation }) != false,
              let snapshot = try sourceSnapshot(input, source: source, checkCancellation: checkCancellation) else {
            return Dictionary(uniqueKeysWithValues: purposes.map {
                ($0, .failed(.decodeFailed("image source unavailable")))
            })
        }
        func upload(_ image: CGImage, purpose: SceneTextureLoadPurpose,
                    maxDimension: Int = SceneTextureLoader.maxTextureDimension) throws -> SceneTextureCandidateLoadOutcome {
            let outcome = SceneImageTextureUploader.upload(
                image: image, purpose: purpose, maxDimension: maxDimension,
                uploadCommandQueue: uploadCommandQueue, device: device
            )
            guard case let .loaded(texture) = outcome else { return .failed(outcome) }
            return try makeCandidate(texture: texture, resource: nil, source: source,
                purpose: purpose, decodedSourceImage: image, checkCancellation: checkCancellation)
        }
        let budget: (longEdge: Int?, extent: SIMD2<Int>?)?
        switch purposes == [.premultipliedColor] ? colorSelection : nil {
        case let .maximumLongEdge(limit): budget = (limit, nil)
        case let .minimumExtent(extent): budget = (nil, extent)
        case .modelAlbedo, nil: budget = nil
        }
        let png = budget != nil && snapshot.data.starts(with: SceneImageTextureUploader.pngSignature)
        if let budget, !png,
           let image = SceneImageTextureUploader.decodeBoundedOpaqueColor(snapshot.data,
            maxDimension: budget.longEdge, minimumExtent: budget.extent,
            maximumUploadDimension: Self.maxTextureDimension) {
            try checkCancellation?()
            if isCancelled() { return [:] }
            recordDirectImageDecodeAttempt()
            if case var .loaded(candidate) = try upload(image, purpose: .premultipliedColor) {
                candidate.ordinaryMipReason = .resampledColor
                return [.premultipliedColor: .loaded(candidate)]
            }
            try checkCancellation?()
            if isCancelled() { return [:] }
        }
        let image = SceneImageTextureUploader.decodeSourceImage(snapshot.data)
        try checkCancellation?()
        guard let image else {
            return Dictionary(uniqueKeysWithValues: purposes.map {
                ($0, .failed(.decodeFailed("image source unavailable")))
            })
        }
        recordDirectImageDecodeAttempt()
        if png, let budget, image.bitsPerComponent == 8,
           let space = image.colorSpace, space.model == .rgb, !space.isWideGamutRGB,
           let limit = SceneImageTextureUploader.boundedColorLongEdge(
               CGSize(width: image.width, height: image.height), maxDimension: budget.longEdge,
               minimumExtent: budget.extent, maximumUploadDimension: Self.maxTextureDimension) {
            let extent = SceneImageTextureUploader.uploadExtent(image, maxDimension: limit)
            if budget.extent.map({ extent.x >= $0.x && extent.y >= $0.y }) != false {
                if isCancelled() { return [:] }
                if case var .loaded(candidate) = try upload(image, purpose: .premultipliedColor, maxDimension: limit) {
                    candidate.ordinaryMipReason = .resampledColor
                    return [.premultipliedColor: .loaded(candidate)]
                }
            }
        }
        var results: [SceneTextureLoadPurpose: SceneTextureCandidateLoadOutcome] = [:]
        for purpose in purposes.sorted(by: { $0.reportToken < $1.reportToken }) {
            try checkCancellation?()
            guard !isCancelled() else { break }
            results[purpose] = try upload(image, purpose: purpose)
        }
        try checkCancellation?()
        return results
    }

    func loadDirectImageCandidates(
        from url: URL, purposes: Set<SceneTextureLoadPurpose>, device: MTLDevice,
        isCancelled: () -> Bool = { false }, checkCancellation: (() throws -> Void)? = nil
    ) throws -> [SceneTextureLoadPurpose: SceneTextureCandidateLoadOutcome] {
        try loadDirectImageCandidates(from: .externalFile(url), purposes: purposes, device: device,
            isCancelled: isCancelled, checkCancellation: checkCancellation)
    }

    func loadCandidate(
        from input: Input, purpose: SceneTextureLoadPurpose, device: MTLDevice,
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneTextureCandidateLoadOutcome {
        let isTex = input.pathExtension.lowercased() == "tex"
        if isTex {
            guard let source = try sourceKey(for: input, checkCancellation: checkCancellation) else {
                return .failed(.decodeFailed("TEX source unavailable: \(input.lastPathComponent)"))
            }
            if let (texture, layout) = cachedRawCandidateLayout(source: source, device: device) {
                return try makeCandidate(texture: texture, resource: nil, source: source, purpose: purpose,
                    preparedLayout: layout, checkCancellation: checkCancellation)
            }
            guard let prepared = try prepareTexSource(from: input, capturedSource: source,
                                                      checkCancellation: checkCancellation) else {
                return .failed(.decodeFailed("TEX source unavailable: \(input.lastPathComponent)"))
            }
            return try loadCandidate(from: prepared, purpose: purpose, device: device,
                                     checkCancellation: checkCancellation)
        }
        guard let prepared = try prepareDirectImageSource(from: input, checkCancellation: checkCancellation) else {
            return .failed(.decodeFailed("image source unavailable: \(input.lastPathComponent)"))
        }
        return try loadCandidate(from: prepared, purpose: purpose, device: device,
                                 checkCancellation: checkCancellation)
    }

    func loadCandidate(
        from url: URL, purpose: SceneTextureLoadPurpose, device: MTLDevice,
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneTextureCandidateLoadOutcome {
        try loadCandidate(from: .externalFile(url), purpose: purpose, device: device,
                          checkCancellation: checkCancellation)
    }

    func loadCandidate(
        from prepared: PreparedTexSource, purpose: SceneTextureLoadPurpose, device: MTLDevice,
        conditionalVariantIDs: Set<UInt32>? = nil,
        mipSelection: SceneOrdinaryImageMipSelection? = nil,
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneTextureCandidateLoadOutcome {
        try loadCandidate(from: prepared.input, source: prepared.source, prepared: prepared,
            purpose: purpose, device: device, conditionalVariantIDs: conditionalVariantIDs,
            mipSelection: mipSelection,
            checkCancellation: checkCancellation)
    }

    func loadCandidate(
        from prepared: PreparedDirectImageSource, purpose: SceneTextureLoadPurpose, device: MTLDevice,
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneTextureCandidateLoadOutcome {
        try loadCandidate(from: prepared.input, source: prepared.source, prepared: nil,
            preparedDirect: prepared, purpose: purpose, device: device, checkCancellation: checkCancellation)
    }

    private func loadCandidate(
        from input: Input, source: SourceKey, prepared: PreparedTexSource?,
        preparedDirect: PreparedDirectImageSource? = nil,
        purpose: SceneTextureLoadPurpose, device: MTLDevice,
        conditionalVariantIDs: Set<UInt32>? = nil,
        mipSelection: SceneOrdinaryImageMipSelection? = nil,
        checkCancellation: (() throws -> Void)?
    ) throws -> SceneTextureCandidateLoadOutcome {
        let isTex = input.pathExtension.lowercased() == "tex"
        let container = prepared?.container
        let indexedColor = prepared?.resource.indexedColor?.index
        guard !isTex || container != nil || indexedColor != nil else {
            return .failed(.decodeFailed("typed slot candidate requires parsed TEX metadata"))
        }
        let spriteFrame: SceneTexContainer.SpriteFrame?
        if let prepared, let container, container.isAnimated || !container.spriteFrames.isEmpty {
            guard container.spriteFrames.count == 1,
                  case let .valid(frames) = preparedMaterialFrames(prepared.resource) else {
                return .failed(.decodeFailed("typed slot candidate requires one valid constant sprite frame"))
            }
            spriteFrame = frames[0]
        } else {
            guard container?.imageCount ?? 1 == 1 else {
                return .failed(.decodeFailed("typed slot candidate requires one static image"))
            }
            spriteFrame = nil
        }
        let indexedOriginalSize = prepared?.indexedColorSize
        var mip: OrdinaryUploadMip = (0, nil, nil)
        if let mipSelection, let prepared, purpose == .straightAlbedo,
           spriteFrame == nil, conditionalVariantIDs == nil {
            mip = ordinaryUploadMip(prepared.resource, selection: mipSelection, device: device)
        }
        var outcome: SceneTextureLoadOutcome
        if let prepared, let conditionalVariantIDs {
            try checkCancellation?()
            outcome = loadConditionalAtlas(from: prepared, selectedIDs: conditionalVariantIDs,
                purpose: purpose, device: device)
        } else {
            outcome = try load(from: input, source: source, purpose: purpose, device: device,
                preparedTexSource: prepared, preparedDirectImageSource: preparedDirect,
                authoredBaseMip: mip.index,
                checkCancellation: checkCancellation)
        }
        if mip.index > 0 {
            switch outcome {
            case .loaded: break
            case .decodeFailed where indexedColor != nil:
                // The full chain would consume the same broken level.
                return .failed(outcome)
            default:
                mip = (0, .smallerMipUnavailable, nil)
                outcome = try load(from: input, source: source, purpose: purpose, device: device,
                    preparedTexSource: prepared, checkCancellation: checkCancellation)
            }
        }
        guard case .loaded(let texture) = outcome else { return .failed(outcome) }
        let layout = indexedColor.flatMap { index in
            indexedOriginalSize.map { original in
                CandidateLayout(mappedSize: mip.mappedSize ?? (mip.index == 0 ? original :
                    CGSize(width: texture.width, height: texture.height)), flags: index.flags, format: index.format)
            }
        }
        let candidate = try makeCandidate(texture: texture, resource: prepared?.resource, source: source,
            purpose: purpose, preparedLayout: layout, spriteFrame: spriteFrame, authoredBaseMip: mip.index,
            authoredMappedMipSize: mip.mappedSize,
            checkCancellation: checkCancellation)
        guard case .loaded(var loaded) = candidate else { return candidate }
        loaded.ordinaryMipReason = mip.reason
        if mip.index > 0 {
            loaded.originalMappedSize = indexedOriginalSize ?? container.map {
                CGSize(width: $0.imageWidth, height: $0.imageHeight)
            }
        }
        if spriteFrame == nil, let container, container.rawMetalPixelFormat != nil {
            storeRawCandidateLayout(.init(mappedSize: CGSize(width: container.imageWidth,
                height: container.imageHeight), flags: container.flags, format: container.format),
                source: source, device: texture.device)
        }
        return .loaded(loaded)
    }

    /// Catalog-only admission shares the exact source/device cache and typed
    /// candidate geometry with ordinary static texture loading.
    func loadAnimatedMaterialCandidate(
        from input: Input, purpose: SceneTextureLoadPurpose, device: MTLDevice,
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneAnimatedTextureCandidateLoadOutcome {
        guard let prepared = try prepareTexSource(from: input, checkCancellation: checkCancellation) else {
            return .failed(.decodeFailed("animated material candidate requires one 2D atlas"))
        }
        return try loadAnimatedMaterialCandidate(from: prepared, purpose: purpose, device: device,
                                                 checkCancellation: checkCancellation)
    }

    func loadAnimatedMaterialCandidate(
        from url: URL, purpose: SceneTextureLoadPurpose, device: MTLDevice,
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneAnimatedTextureCandidateLoadOutcome {
        try loadAnimatedMaterialCandidate(from: .externalFile(url), purpose: purpose, device: device,
                                         checkCancellation: checkCancellation)
    }

    func loadAnimatedMaterialCandidate(
        from prepared: PreparedTexSource, purpose: SceneTextureLoadPurpose, device: MTLDevice,
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneAnimatedTextureCandidateLoadOutcome {
        try checkCancellation?()
        let frames: [SceneTexContainer.SpriteFrame]
        switch preparedMaterialFrames(prepared.resource) {
        case let .valid(preparedFrames): frames = preparedFrames
        case .invalidFrameMetadata: return .invalidFrameMetadata
        case .unsupportedStructure:
            return .failed(.decodeFailed("animated material candidate requires one 2D atlas"))
        }
        let outcome = try load(from: prepared.input, source: prepared.source, purpose: purpose,
            device: device, preparedTexSource: prepared, checkCancellation: checkCancellation)
        guard case let .loaded(texture) = outcome else { return .failed(outcome) }
        guard case let .loaded(candidate) = try makeCandidate(texture: texture, resource: prepared.resource,
            source: prepared.source, purpose: purpose,
            checkCancellation: checkCancellation) else {
            return .failed(.decodeFailed("animated material candidate has inconsistent texture geometry"))
        }
        return .loaded(.init(candidate: candidate, frames: frames))
    }

    private func makeCandidate(
        texture: MTLTexture,
        resource: TexResource?,
        source: SourceKey,
        purpose: SceneTextureLoadPurpose,
        preparedLayout: CandidateLayout? = nil,
        decodedSourceImage: CGImage? = nil,
        spriteFrame: SceneTexContainer.SpriteFrame? = nil,
        authoredBaseMip: Int = 0,
        authoredMappedMipSize: CGSize? = nil,
        checkCancellation: (() throws -> Void)?
    ) throws -> SceneTextureCandidateLoadOutcome {
        guard texture.textureType == .type2D else {
            return .failed(.decodeFailed(
                "typed slot candidate requires a 2D texture"
            ))
        }
        let container = resource?.container
        let physicalSize: CGSize
        let mappedSize: CGSize
        if let preparedLayout {
            physicalSize = CGSize(width: texture.width, height: texture.height)
            mappedSize = preparedLayout.mappedSize
        } else if let resource, let container {
            guard let firstMip = container.mips.first,
                  container.textureWidth > 0,
                  container.textureHeight > 0,
                  container.imageWidth > 0,
                  container.imageHeight > 0,
                  container.imageWidth <= container.textureWidth,
                  container.imageHeight <= container.textureHeight,
                  let sourcePhysicalSize = candidateSourcePhysicalSize(
                      container: container, resource: resource,
                      firstMip: firstMip,
                      purpose: purpose
                  ),
                  let outputGeometry = candidateOutputGeometry(
                      texture: texture,
                      container: container, resource: resource,
                      sourcePhysicalSize: sourcePhysicalSize,
                      purpose: purpose, authoredBaseMip: authoredBaseMip,
                      authoredMappedMipSize: authoredMappedMipSize
                  ) else {
                return .failed(.decodeFailed(
                    "typed slot candidate has inconsistent physical/mapped dimensions"
                ))
            }
            physicalSize = outputGeometry.physical
            mappedSize = outputGeometry.mapped
        } else {
            physicalSize = CGSize(width: texture.width, height: texture.height)
            mappedSize = physicalSize
        }
        try checkCancellation?()
        let content: SceneTextureContent
        switch purpose {
        case .premultipliedColor:
            content = .color(.resolved(
                preparedLayout == nil && sourceIsProvenOpaque(
                    source: source,
                    resource: resource,
                    physicalSize: physicalSize,
                    mappedSize: mappedSize,
                    decodedSourceImage: decodedSourceImage
                ) ? .opaque : .premultipliedAlpha
            ))
        case .straightAlbedo:
            content = .color(.resolved(.straightAlpha))
        case .preservedChannels, .mask, .noise, .flow, .phase, .normal,
             .depth, .lookupTable:
            content = .data
        }
        let sourceIdentity = Self.textureIdentity(for: source)
        return .loaded(SceneTextureCandidate(
            texture: texture,
            identity: sourceIdentity.identity,
            generation: sourceIdentity.generation,
            purpose: purpose,
            content: content,
            physicalSize: physicalSize,
            mappedSize: mappedSize,
            uvTransform: spriteFrame.map {
                SceneTextureUVTransform(origin: $0.origin, xAxis: $0.xAxis, yAxis: $0.yAxis)
            } ?? SceneTextureUVTransform(
                origin: .zero,
                xAxis: SIMD2(Float(mappedSize.width / physicalSize.width), 0),
                yAxis: SIMD2(0, Float(mappedSize.height / physicalSize.height))
            ),
            isSpriteSheet: spriteFrame != nil,
            sampling: (preparedLayout?.flags ?? container?.flags).map { SceneTextureSampling(texFlags: $0) }
                ?? .directImageFallback,
            authoredFormat: (preparedLayout?.format ?? container?.format).flatMap(SceneShaderTextureFormat.init(rawValue:)),
            authoredBaseMip: authoredBaseMip
        ))
    }

    private static func textureIdentity(for source: SourceKey)
        -> (identity: SceneTextureResourceIdentity, generation: SceneTextureResourceGeneration) {
        switch source {
        case let .file(file):
            let revision = SceneTextureFileRevision(fileSystemID: file.fileSystemID, fileID: file.fileID,
                statusChangedAtSeconds: file.statusChangedAtSeconds,
                statusChangedAtNanoseconds: file.statusChangedAtNanoseconds)
            return (.file(path: file.path),
                    .file(byteCount: file.size, modifiedAtBits: file.modifiedAtBits, revision: revision))
        case let .package(entry):
            let file = entry.fileRevision
            let revision = SceneTexturePackageRevision(fileSystemID: file.fileSystemID, fileID: file.fileID,
                fileByteCount: file.byteCount, modifiedSeconds: file.modifiedSeconds,
                modifiedNanoseconds: file.modifiedNanoseconds, changedSeconds: file.changedSeconds,
                changedNanoseconds: file.changedNanoseconds, dataStartOffset: entry.dataStartOffset,
                offset: entry.offset, byteCount: entry.byteCount)
            return (.package(.init(packagePath: entry.packagePath, rawEntryPath: entry.rawEntryPath)), .package(revision))
        }
    }

    private func sourceIsProvenOpaque(
        source: SourceKey,
        resource: TexResource?,
        physicalSize: CGSize,
        mappedSize: CGSize,
        decodedSourceImage: CGImage? = nil
    ) -> Bool {
        let container = resource?.container
        if container == nil {
            if let decodedSourceImage {
                return SceneImageTextureUploader.imageHasNoAlpha(decodedSourceImage)
            }
            return directImageFacts[source]?.isOpaque ?? false
        }
        guard let container else { return false }
        return container.format == 0
            && container.containerVersion == .texb0003
            && container.freeImageFormat == 2
            && physicalSize == mappedSize
            && resource?.hasValidTexb3EmbeddedMipChain == true
    }

    private func preparedMaterialFrames(
        _ resource: TexResource
    ) -> SceneAnimatedMaterialAtlasAdmission {
        let tolerance: Float = 0.000_001
        guard let container = resource.container,
              container.imageCount == 1,
              container.isAnimated,
              !container.isVolume,
              !container.spriteFrames.isEmpty,
              container.textureWidth > 0,
              container.textureHeight > 0,
              container.imageWidth > 0,
              container.imageHeight > 0,
              let firstMip = container.mips.first else {
            return .unsupportedStructure
        }
        let mipSize = CGSize(width: firstMip.width, height: firstMip.height)
        // TEXS uses mip-table coordinates, which can differ from legacy embedded pixels.
        let sourceSize = resource.firstEmbeddedMipSize ?? mipSize
        let projectsSource = sourceSize != mipSize
        let scale = projectsSource
            ? SIMD2(Float(firstMip.width) / Float(sourceSize.width),
                    Float(firstMip.height) / Float(sourceSize.height))
            : SIMD2<Float>(repeating: 1)
        var frames = container.spriteFrames
        for index in frames.indices {
            var frame = frames[index]
            if projectsSource {
                frame = .init(imageIndex: frame.imageIndex, duration: frame.duration,
                    origin: frame.origin * scale, xAxis: frame.xAxis * scale,
                    yAxis: frame.yAxis * scale)
            }
            let transform = SceneTextureUVTransform(origin: frame.origin,
                xAxis: frame.xAxis, yAxis: frame.yAxis)
            let lower = frame.origin + simd_min(frame.xAxis, .zero) + simd_min(frame.yAxis, .zero)
            let upper = frame.origin + simd_max(frame.xAxis, .zero) + simd_max(frame.yAxis, .zero)
            guard transform.isFiniteAndNondegenerate,
                  lower.x >= -tolerance, lower.y >= -tolerance,
                  upper.x <= 1 + tolerance, upper.y <= 1 + tolerance else {
                return .invalidFrameMetadata
            }
            if projectsSource { frames[index] = frame }
        }
        return .valid(frames)
    }

    private func candidateSourcePhysicalSize(
        container: SceneTexContainer, resource: TexResource,
        firstMip: SceneTexContainer.Mip,
        purpose: SceneTextureLoadPurpose
    ) -> CGSize? {
        let headerPhysical = CGSize(
            width: container.textureWidth,
            height: container.textureHeight
        )
        let mapped = CGSize(
            width: container.imageWidth,
            height: container.imageHeight
        )
        let firstMipSize = CGSize(width: firstMip.width, height: firstMip.height)
        let embeddedSize = resource.firstEmbeddedMipSize
        if container.format == 0,
           container.containerVersion == .texb0003,
           embeddedSize != nil
            || container.freeImageFormat == 2
            || container.freeImageFormat == 13,
           !resource.hasValidTexb3EmbeddedMipChain {
            return nil
        }
        if firstMipSize == headerPhysical {
            guard embeddedSize == nil
                    || embeddedSize == headerPhysical
                    || ((purpose == .premultipliedColor || purpose == .straightAlbedo)
                        && embeddedSize == mapped) else {
                return nil
            }
            // Legacy embedded color may already contain only mapped pixels.
            // Straight sampling uses that decoded physical extent directly.
            return purpose == .straightAlbedo && embeddedSize == mapped ? mapped : headerPhysical
        }
        guard container.format == 0,
              container.containerVersion == .texb0003,
              firstMipSize == mapped,
              embeddedSize == mapped else {
            return nil
        }
        // TEXB0003 embedded PNG/JPEG resources can declare a header texture
        // extent that differs from the encoded image dimensions in the mip table.
        // The mip is the actual physical pixel source; the exact
        // mapped-size match keeps raw and BC metadata mismatches fail-closed.
        return mapped
    }

    private typealias OrdinaryUploadMip = (index: Int, reason: SceneTextureUse.Reason?, mappedSize: CGSize?)

    func canSelectOrdinaryMip(from prepared: PreparedTexSource, selection: SceneOrdinaryImageMipSelection,
                              device: MTLDevice) -> Bool {
        ordinaryUploadMip(prepared.resource, selection: selection, device: device).index > 0
    }

    private func ordinaryUploadMip(
        _ resource: TexResource, selection: SceneOrdinaryImageMipSelection, device: MTLDevice
    ) -> OrdinaryUploadMip {
        if let index = resource.indexedColor?.index {
            return selectOrdinaryMip(dimensions: index.mips.map { ($0.width, $0.height) },
                mappedWidth: index.imageWidth, mappedHeight: index.imageHeight,
                usesNativeBC: index.format != 0, usesRawRGBA: index.format == 0, selection: selection)
        }
        guard let container = resource.container, container.conditionalVariants.isEmpty,
              !container.isVolume, let base = container.mips.first, container.mips.count > 1
        else { return (0, .noEligibleMip, nil) }
        let usesEmbeddedImage = container.containerVersion == .texb0003 && resource.hasValidTexb3EmbeddedMipChain
        let usesRawRGBA = container.format == 0 && container.freeImageFormat == -1
            && !SceneTexContainer.isEmbeddedImagePayload(base.data)
            && !SceneTexContainer.isVideoPayload(base.data)
        let usesNativeBC = SceneBCTextureDecoder.Format(texFormat: container.format) != nil
            && device.supportsBCTextureCompression
        guard usesEmbeddedImage || usesRawRGBA || usesNativeBC else { return (0, .noEligibleMip, nil) }
        guard usesEmbeddedImage || (base.width == container.textureWidth && base.height == container.textureHeight)
        else { return (0, .preservedPixels, nil) }
        return selectOrdinaryMip(dimensions: container.mips.map { ($0.width, $0.height) },
            mappedWidth: container.imageWidth, mappedHeight: container.imageHeight,
            usesNativeBC: usesNativeBC, usesRawRGBA: usesRawRGBA, selection: selection)
    }

    private func selectOrdinaryMip(
        dimensions: [(width: Int, height: Int)], mappedWidth: Int, mappedHeight: Int,
        usesNativeBC: Bool, usesRawRGBA: Bool, selection: SceneOrdinaryImageMipSelection
    ) -> OrdinaryUploadMip {
        let base = dimensions[0]
        var mappedMipSize: CGSize?
        if base.width != mappedWidth || base.height != mappedHeight {
            if case .modelAlbedo = selection { return (0, .preservedPixels, nil) }
            let projectsRawPadding = if case .minimumExtent = selection { usesRawRGBA } else { false }
            guard usesNativeBC || projectsRawPadding,
                  let mappedTail = SceneTexContainer.halvedMappedSize(
                      CGSize(width: CGFloat(mappedWidth), height: CGFloat(mappedHeight)),
                      physical: base, next: dimensions[1])
            else { return (0, .preservedPixels, nil) }
            mappedMipSize = mappedTail
            if case let .minimumExtent(minimum) = selection,
               mappedTail.width < CGFloat(minimum.x) || mappedTail.height < CGFloat(minimum.y) {
                return (0, .projection, nil)
            }
        }
        let index = selection.baseIndex(in: dimensions,
            maximumSingleLevelDimension: Self.maxTextureDimension)
        if index > 0 {
            if let mappedMipSize {
                if index >= 2, case let .minimumExtent(minimum) = selection {
                    if let mappedSecond = SceneTexContainer.halvedMappedSize(
                        mappedMipSize, physical: dimensions[1], next: dimensions[2]),
                       mappedSecond.width >= CGFloat(minimum.x), mappedSecond.height >= CGFloat(minimum.y) {
                        return (2, .authoredMip, mappedSecond)
                    }
                }
                return (1, .authoredMip, mappedMipSize)
            }
            if usesNativeBC, case .maximumLongEdge = selection { return (1, .authoredMip, nil) }
            return (index, .authoredMip, nil)
        }
        switch selection {
        case let .minimumExtent(minimum):
            let firstTail = dimensions[1]
            let meetsProjection = firstTail.width >= minimum.x && firstTail.height >= minimum.y
            return (0, meetsProjection ? .noEligibleMip : .projection, nil)
        case let .maximumLongEdge(limit):
            return (0, max(base.width, base.height) <= limit ? .alreadyFits : .noEligibleMip, nil)
        case let .modelAlbedo(minimum):
            return (0, max(base.width, base.height) < minimum ? .alreadyFits : .noEligibleMip, nil)
        }
    }

    private func candidateOutputGeometry(
        texture: MTLTexture,
        container: SceneTexContainer, resource: TexResource,
        sourcePhysicalSize: CGSize,
        purpose: SceneTextureLoadPurpose, authoredBaseMip: Int, authoredMappedMipSize: CGSize?
    ) -> (physical: CGSize, mapped: CGSize)? {
        let output = CGSize(width: texture.width, height: texture.height)
        let sourceMapped = CGSize(
            width: container.imageWidth,
            height: container.imageHeight
        )
        if authoredBaseMip > 0 {
            let base = container.mips[authoredBaseMip]
            return output == CGSize(width: base.width, height: base.height)
                ? (output, authoredMappedMipSize ?? output) : nil
        }
        if output == sourcePhysicalSize {
            return (sourcePhysicalSize, sourceMapped)
        }
        let sourceMappedEmbeddedImage = container.format == 0
            && sourcePhysicalSize == sourceMapped
            && ((container.containerVersion == .texb0003
                && [2, 13].contains(container.freeImageFormat)
                && resource.hasValidTexb3EmbeddedMipChain)
                || (container.containerVersion == .texb0002
                    && resource.firstEmbeddedMipSize == sourceMapped))
        let mayNormalizeMappedColor = purpose == .premultipliedColor
            || (purpose == .straightAlbedo && sourceMappedEmbeddedImage)
        guard mayNormalizeMappedColor else {
            return nil
        }
        let normalizedMapped = normalizedSize(
            sourceMapped,
            maxDimension: Self.maxTextureDimension
        )
        guard output == sourceMapped
                || output == normalizedMapped else {
            return nil
        }
        // Color uploads may crop authored padding or proportionally normalize
        // the mapped image to the loader budget. The successful straight
        // uploader has preserved each source channel during bounded resizing
        // without an intermediate premultiplied image. Padded
        // straight/data roles still require the exact physical extent.
        // In every accepted case the resulting texture contains only mapped
        // pixels, so its consumer UV is identity.
        return (output, output)
    }

    private func normalizedSize(
        _ size: CGSize,
        maxDimension: Int
    ) -> CGSize {
        let scale = min(
            1,
            Double(maxDimension) / Double(max(size.width, size.height))
        )
        return CGSize(
            width: max(1, Int(Double(size.width) * scale)),
            height: max(1, Int(Double(size.height) * scale))
        )
    }
}

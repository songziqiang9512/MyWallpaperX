import Foundation
import ImageIO
import Metal

nonisolated final class SceneMediaThumbnailTextureStore: @unchecked Sendable {
    nonisolated private enum ContentAvailability {
        case absent
        case present
        case unavailable
    }

    private static let currentColorIdentity = SceneSystemProviderTextureIdentity(
        name: SceneBaseMaterialProviderBindingProgram.currentIdentity,
        purpose: .premultipliedColor
    )
    private static let currentPreservedIdentity = SceneSystemProviderTextureIdentity(
        name: SceneBaseMaterialProviderBindingProgram.currentIdentity,
        purpose: .preservedChannels
    )
    private static let currentMaskIdentity = SceneSystemProviderTextureIdentity(
        name: SceneBaseMaterialProviderBindingProgram.currentIdentity,
        purpose: .mask
    )
    private static let previousColorIdentity = SceneSystemProviderTextureIdentity(
        name: SceneBaseMaterialProviderBindingProgram.previousIdentity,
        purpose: .premultipliedColor
    )
    private static let previousPreservedIdentity = SceneSystemProviderTextureIdentity(
        name: SceneBaseMaterialProviderBindingProgram.previousIdentity,
        purpose: .preservedChannels
    )
    private static let previousMaskIdentity = SceneSystemProviderTextureIdentity(
        name: SceneBaseMaterialProviderBindingProgram.previousIdentity,
        purpose: .mask
    )

    nonisolated private final class DecodeRequest: @unchecked Sendable {
        let input: SceneMediaThumbnailInbox.Snapshot
        let willRotatePrevious: Bool

        private let lock = NSLock()
        private var cancelled = false

        init(
            input: SceneMediaThumbnailInbox.Snapshot,
            willRotatePrevious: Bool
        ) {
            self.input = input
            self.willRotatePrevious = willRotatePrevious
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    nonisolated struct Snapshot {
        let generation: UInt64
        let pendingGeneration: UInt64?
        let pendingIdentities: Set<SceneSystemProviderTextureIdentity>
        let current: SceneTextureProviderPublication?
        let preservedCurrent: SceneTextureProviderPublication?
        let previous: SceneTextureProviderPublication?
        let preservedPrevious: SceneTextureProviderPublication?
        let providerStates: [
            SceneSystemProviderTextureIdentity: SceneTextureProviderState
        ]
        let systemTextures: [SceneSystemProviderTextureIdentity: MTLTexture]
        let publications: [
            SceneSystemProviderTextureIdentity: SceneTextureProviderPublication
        ]

        static let empty = Snapshot(
            generation: 0,
            pendingGeneration: nil,
            pendingIdentities: [],
            current: nil,
            preservedCurrent: nil,
            previous: nil,
            preservedPrevious: nil,
            providerStates: [
                SceneMediaThumbnailTextureStore.currentColorIdentity: .absent,
                SceneMediaThumbnailTextureStore.currentPreservedIdentity: .absent,
                SceneMediaThumbnailTextureStore.currentMaskIdentity: .absent,
                SceneMediaThumbnailTextureStore.previousColorIdentity: .absent,
                SceneMediaThumbnailTextureStore.previousPreservedIdentity: .absent,
                SceneMediaThumbnailTextureStore.previousMaskIdentity: .absent,
            ],
            systemTextures: [:],
            publications: [:]
        )
    }

    private let device: MTLDevice
    private let textureUploadCommandQueue: SceneTextureUploadCommandQueue
    private let queue: DispatchQueue
    private let imageDecoder: (Data) -> CGImage?
    private let lock = NSLock()
    private let onPublication: (@Sendable (SceneMediaThumbnailTextureStore) -> Void)?
    private var requestedGeneration: UInt64 = 0
    private var readyGeneration: UInt64 = 0
    private var currentTextures: [SceneTextureLoadPurpose: MTLTexture] = [:]
    private var previousTextures: [SceneTextureLoadPurpose: MTLTexture] = [:]
    private var currentAvailability: ContentAvailability = .absent
    private var previousAvailability: ContentAvailability = .absent
    private var lastSuccessfulTextures: [SceneTextureLoadPurpose: MTLTexture] = [:]
    private var lastSuccessfulEncodedCurrent: Data?
    private var reportedPendingGeneration: UInt64?
    private var pendingRequest: DecodeRequest?
    private var cachedSnapshot: Snapshot?
    private var snapshotDirty = true

    init(
        device: MTLDevice,
        textureUploadCommandQueue: SceneTextureUploadCommandQueue = .init(),
        decodingQueue: DispatchQueue? = nil,
        imageDecoder: @escaping (Data) -> CGImage? =
            SceneMediaThumbnailTextureStore.decodeColorImage,
        onPublication: (@Sendable (SceneMediaThumbnailTextureStore) -> Void)? = nil
    ) {
        self.device = device
        self.textureUploadCommandQueue = textureUploadCommandQueue
        self.imageDecoder = imageDecoder
        self.onPublication = onPublication
        self.queue = decodingQueue ?? DispatchQueue(
            label: "com.mywallpaperx.scene.media-thumbnail",
            qos: .userInitiated
        )
    }

    func update(from input: SceneMediaThumbnailInbox.Snapshot) {
        lock.lock()
        guard input.generation != requestedGeneration else {
            lock.unlock()
            return
        }
        requestedGeneration = input.generation
        pendingRequest?.cancel()
        snapshotDirty = true

        // Artwork and its derived colors share the inbox generation so the
        // authored media event remains ordered.  A color-only publication is
        // nevertheless value-only for this resource owner: retain the last
        // decoded atoms and advance their publication generation without
        // re-decoding or reopening a pending provider window.
        if let current = input.current,
           current == lastSuccessfulEncodedCurrent,
           case .present = currentAvailability,
           !currentTextures.isEmpty,
           !lastSuccessfulTextures.isEmpty {
            pendingRequest = nil
            readyGeneration = input.generation
            reportedPendingGeneration = nil
            lock.unlock()
            onPublication?(self)
            return
        }
        let request = DecodeRequest(
            input: input,
            willRotatePrevious: input.current != nil
                && input.current != lastSuccessfulEncodedCurrent
                && !lastSuccessfulTextures.isEmpty
        )
        pendingRequest = request
        // The pending slot owns bytes until the worker starts. A cancelled
        // queued closure must not pin an obsolete cover behind a busy decoder.
        queue.async { [weak self, weak request] in
            if let request { self?.decode(request) }
        }
        lock.unlock()
    }

    func cancelAndDrain(completion: @escaping @Sendable () -> Void) {
        lock.lock()
        pendingRequest?.cancel()
        pendingRequest = nil
        snapshotDirty = true
        queue.async { [self] in
            withExtendedLifetime(self) { completion() }
        }
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return makeSnapshotLocked()
    }

    private func makeSnapshotLocked() -> Snapshot {
#if DEBUG
        if readyGeneration != requestedGeneration,
           readyGeneration > 0,
           reportedPendingGeneration != requestedGeneration {
            reportedPendingGeneration = requestedGeneration
            print(
                "MWX media thumbnail store: phase=pending-last-ready"
                    + " requestedGeneration=\(requestedGeneration)"
                    + " readyGeneration=\(readyGeneration)"
                    + " hasColor=\(currentTextures[.premultipliedColor] != nil)"
                    + " hasPreserved=\(currentTextures[.preservedChannels] != nil)"
                    + " hasPreviousColor=\(previousTextures[.premultipliedColor] != nil)"
                    + " hasPreviousPreserved=\(previousTextures[.preservedChannels] != nil)"
            )
        }
#endif
        if !snapshotDirty, let cachedSnapshot { return cachedSnapshot }
        let publication: (
            String,
            SceneTextureProviderIdentity,
            [SceneTextureLoadPurpose: MTLTexture],
            SceneTextureLoadPurpose,
            SceneTextureContent
        ) -> SceneTextureProviderPublication? = {
            name, providerIdentity, textures, purpose, content in
            // Mask samplers read source channels just like preserved-data
            // samplers. Publish their exact typed view of the same upload;
            // the PMA color upload must never supply mask channel values.
            let storagePurpose: SceneTextureLoadPurpose = purpose == .mask
                ? .preservedChannels : purpose
            guard let texture = textures[storagePurpose] else { return nil }
            let identity = SceneSystemProviderTextureIdentity(
                name: name,
                purpose: purpose
            )
            let size = CGSize(width: texture.width, height: texture.height)
            return SceneTextureProviderPublication(
                requestIdentity: .system(identity),
                candidate: SceneTextureCandidate(
                    texture: texture,
                    identity: .provider(providerIdentity),
                    generation: .provider(contentGeneration: self.readyGeneration),
                    purpose: purpose,
                    content: content,
                    physicalSize: size,
                    mappedSize: size,
                    uvTransform: .identity,
                    sampling: .linearClamp
                ),
                contentGeneration: self.readyGeneration
            )
        }
        let current = publication(
            SceneBaseMaterialProviderBindingProgram.currentIdentity,
            .mediaThumbnailCurrent,
            currentTextures,
            .premultipliedColor,
            .color(.resolved(.premultipliedAlpha))
        )
        let preservedCurrent = publication(
            SceneBaseMaterialProviderBindingProgram.currentIdentity,
            .mediaThumbnailCurrent,
            currentTextures,
            .preservedChannels,
            .data
        )
        let currentMask = publication(
            SceneBaseMaterialProviderBindingProgram.currentIdentity,
            .mediaThumbnailCurrent, currentTextures, .mask, .data
        )
        let previous = publication(
            SceneBaseMaterialProviderBindingProgram.previousIdentity,
            .mediaThumbnailPrevious,
            previousTextures,
            .premultipliedColor,
            .color(.resolved(.premultipliedAlpha))
        )
        let preservedPrevious = publication(
            SceneBaseMaterialProviderBindingProgram.previousIdentity,
            .mediaThumbnailPrevious,
            previousTextures,
            .preservedChannels,
            .data
        )
        let previousMask = publication(
            SceneBaseMaterialProviderBindingProgram.previousIdentity,
            .mediaThumbnailPrevious, previousTextures, .mask, .data
        )
        let readyPublications = [
            current, preservedCurrent, currentMask,
            previous, preservedPrevious, previousMask,
        ].compactMap { $0 }
        var textures: [SceneSystemProviderTextureIdentity: MTLTexture] = [:]
        var publications: [
            SceneSystemProviderTextureIdentity: SceneTextureProviderPublication
        ] = [:]
        for publication in readyPublications {
            guard case let .system(identity) = publication.requestIdentity else {
                continue
            }
            textures[identity] = publication.texture
            publications[identity] = publication
        }
        let pendingIdentities: Set<SceneSystemProviderTextureIdentity>
        if pendingRequest == nil {
            pendingIdentities = []
        } else {
            var identities: Set<SceneSystemProviderTextureIdentity> = [
                Self.currentColorIdentity,
                Self.currentPreservedIdentity,
                Self.currentMaskIdentity,
            ]
            if pendingRequest?.willRotatePrevious == true {
                identities.insert(Self.previousColorIdentity)
                identities.insert(Self.previousPreservedIdentity)
                identities.insert(Self.previousMaskIdentity)
            }
            pendingIdentities = identities
        }
        let exactIdentities: [
            SceneSystemProviderTextureIdentity: ContentAvailability
        ] = [
            Self.currentColorIdentity: currentAvailability,
            Self.currentPreservedIdentity: currentAvailability,
            Self.currentMaskIdentity: currentAvailability,
            Self.previousColorIdentity: previousAvailability,
            Self.previousPreservedIdentity: previousAvailability,
            Self.previousMaskIdentity: previousAvailability,
        ]
        let providerStates = exactIdentities.reduce(into: [
            SceneSystemProviderTextureIdentity: SceneTextureProviderState
        ]()) { states, pair in
            if let publication = publications[pair.key] {
                states[pair.key] = .ready(publication)
            } else if pendingIdentities.contains(pair.key) {
                states[pair.key] = .pending
            } else {
                states[pair.key] = switch pair.value {
                case .absent: .absent
                case .present, .unavailable: .unavailable
                }
            }
        }
        let snapshot = Snapshot(
            generation: readyGeneration,
            pendingGeneration: pendingRequest?.input.generation,
            pendingIdentities: pendingIdentities,
            current: current,
            preservedCurrent: preservedCurrent,
            previous: previous,
            preservedPrevious: preservedPrevious,
            providerStates: providerStates,
            systemTextures: textures,
            publications: publications
        )
        cachedSnapshot = snapshot
        snapshotDirty = false
        return snapshot
    }

    private func decode(_ request: DecodeRequest) {
        guard shouldContinue(request) else { return }
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-evidence-dir"),
           let raw = ProcessInfo.processInfo.environment["MWX_SCENE_DEBUG_MEDIA_THUMBNAIL_DELAY"],
           let delay = Double(raw), delay.isFinite, delay > 0, delay <= 5 {
            Thread.sleep(forTimeInterval: delay)
        }
#endif
        guard shouldContinue(request) else { return }
        let input = request.input
        let currentImage = input.current.flatMap(imageDecoder)
        guard shouldContinue(request) else { return }
        let preservedTexture: MTLTexture?
        if let encodedSource = input.current,
           case let .success(texture) =
               SceneImageTextureUploader.uploadEncodedPreservedChannels(
                   encodedSource,
                   uploadCommandQueue: textureUploadCommandQueue,
                   device: device
               ) {
            preservedTexture = texture
        } else {
            preservedTexture = nil
        }
        guard shouldContinue(request) else { return }
        var decodedTextures: [SceneTextureLoadPurpose: MTLTexture] = [:]
        if let currentImage,
           let texture = makeColorTexture(currentImage) {
            decodedTextures[.premultipliedColor] = texture
        }
        if let preservedTexture {
            decodedTextures[.preservedChannels] = preservedTexture
        }
        guard !request.isCancelled else { return }
        lock.lock()
        guard pendingRequest === request,
              requestedGeneration == input.generation else {
            lock.unlock()
            return
        }
        if input.current == nil {
            currentTextures.removeAll(keepingCapacity: true)
            previousTextures.removeAll(keepingCapacity: true)
            currentAvailability = .absent
            previousAvailability = .absent
            lastSuccessfulTextures.removeAll(keepingCapacity: true)
            lastSuccessfulEncodedCurrent = nil
        } else if !decodedTextures.isEmpty {
            if request.willRotatePrevious {
                previousTextures = lastSuccessfulTextures
                previousAvailability = .present
            } else if previousTextures.isEmpty {
                previousAvailability = .absent
            }
            currentTextures = decodedTextures
            currentAvailability = .present
            lastSuccessfulTextures = decodedTextures
            lastSuccessfulEncodedCurrent = input.current
        } else {
            // A malformed replacement must restore the authored fallback,
            // not expose either stale side of a transition. Keep only the
            // private last-successful atom so a later valid cover can still
            // identify the actual previous cover.
            currentTextures.removeAll(keepingCapacity: true)
            previousTextures.removeAll(keepingCapacity: true)
            currentAvailability = .unavailable
            previousAvailability = lastSuccessfulTextures.isEmpty
                ? .absent : .unavailable
        }
        readyGeneration = input.generation
        reportedPendingGeneration = nil
        pendingRequest = nil
        snapshotDirty = true
#if DEBUG
        NSLog("%@",
            "MWX media thumbnail store: phase=ready"
                + " generation=\(input.generation)"
                + " hasColor=\(decodedTextures[.premultipliedColor] != nil)"
                + " hasPreserved=\(decodedTextures[.preservedChannels] != nil)"
                + " hasPreviousColor=\(previousTextures[.premultipliedColor] != nil)"
                + " hasPreviousPreserved=\(previousTextures[.preservedChannels] != nil)"
        )
#endif
        lock.unlock()
        onPublication?(self)
    }

    private func shouldContinue(_ request: DecodeRequest) -> Bool {
        guard !request.isCancelled else { return false }
        lock.lock()
        defer { lock.unlock() }
        return pendingRequest === request
            && requestedGeneration == request.input.generation
    }

    private func makeColorTexture(_ image: CGImage) -> MTLTexture? {
        guard case let .loaded(texture) = SceneImageTextureUploader.upload(
            image: image,
            purpose: .premultipliedColor,
            maxDimension: 256,
            uploadCommandQueue: textureUploadCommandQueue,
            device: device
        ) else { return nil }
        return texture
    }

    nonisolated private static func decodeColorImage(_ data: Data) -> CGImage? {
        guard data.count <= SceneMediaThumbnailInbox.maximumEncodedByteCount,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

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
        let providerStates: [
            SceneSystemProviderTextureIdentity: SceneTextureProviderState
        ]

        static let empty = Snapshot(
            generation: 0,
            pendingGeneration: nil,
            providerStates: [
                SceneMediaThumbnailTextureStore.currentColorIdentity: .absent,
                SceneMediaThumbnailTextureStore.currentPreservedIdentity: .absent,
                SceneMediaThumbnailTextureStore.currentMaskIdentity: .absent,
                SceneMediaThumbnailTextureStore.previousColorIdentity: .absent,
                SceneMediaThumbnailTextureStore.previousPreservedIdentity: .absent,
                SceneMediaThumbnailTextureStore.previousMaskIdentity: .absent,
            ]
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
        let pendingGeneration = pendingRequest?.input.generation
        let pendingPrevious = pendingRequest?.willRotatePrevious == true
        func state(
            _ identity: SceneSystemProviderTextureIdentity,
            _ provider: SceneTextureProviderIdentity,
            _ textures: [SceneTextureLoadPurpose: MTLTexture],
            _ availability: ContentAvailability,
            _ isPending: Bool
        ) -> SceneTextureProviderState {
            // Mask reads source channels from the preserved upload, not the
            // premultiplied color texture. Ready atoms outrank replacement work.
            let purpose = identity.purpose
            let storagePurpose: SceneTextureLoadPurpose = purpose == .mask
                ? .preservedChannels : purpose
            if let texture = textures[storagePurpose] {
                let size = CGSize(width: texture.width, height: texture.height)
                return .ready(SceneTextureProviderPublication(
                    requestIdentity: .system(identity),
                    candidate: SceneTextureCandidate(
                        texture: texture, identity: .provider(provider),
                        generation: .provider(contentGeneration: readyGeneration),
                        purpose: purpose,
                        content: purpose == .premultipliedColor
                            ? .color(.resolved(.premultipliedAlpha)) : .data,
                        physicalSize: size, mappedSize: size,
                        uvTransform: .identity, sampling: .linearClamp
                    ),
                    contentGeneration: readyGeneration
                ))
            }
            if isPending { return .pending }
            switch availability {
            case .absent: return .absent
            case .present, .unavailable: return .unavailable
            }
        }
        let pendingCurrent = pendingGeneration != nil
        let snapshot = Snapshot(
            generation: readyGeneration,
            pendingGeneration: pendingGeneration,
            providerStates: [
                Self.currentColorIdentity: state(Self.currentColorIdentity,
                    .mediaThumbnailCurrent, currentTextures, currentAvailability, pendingCurrent),
                Self.currentPreservedIdentity: state(Self.currentPreservedIdentity,
                    .mediaThumbnailCurrent, currentTextures, currentAvailability, pendingCurrent),
                Self.currentMaskIdentity: state(Self.currentMaskIdentity,
                    .mediaThumbnailCurrent, currentTextures, currentAvailability, pendingCurrent),
                Self.previousColorIdentity: state(Self.previousColorIdentity,
                    .mediaThumbnailPrevious, previousTextures, previousAvailability, pendingPrevious),
                Self.previousPreservedIdentity: state(Self.previousPreservedIdentity,
                    .mediaThumbnailPrevious, previousTextures, previousAvailability, pendingPrevious),
                Self.previousMaskIdentity: state(Self.previousMaskIdentity,
                    .mediaThumbnailPrevious, previousTextures, previousAvailability, pendingPrevious),
            ]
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

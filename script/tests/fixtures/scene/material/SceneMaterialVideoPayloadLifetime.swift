import Foundation

struct SceneAssetTextureIdentity: Hashable { let name: String }
struct MTLDevice { let registryID: UInt64 }

final class PayloadLifetime { static var releasedBytes = 0 }
final class FixtureInput {
    var revision = 1
    var canRead = true
    var isWebM = false
    var identityChecks = 0
    var reads = 0
    let payloadBytes: Int

    init(_ bytes: Int) { payloadBytes = bytes }

    func currentIdentity(checkCancellation: () throws -> Void) throws -> Int {
        try checkCancellation()
        identityChecks += 1
        return revision
    }

    func read() -> Data {
        reads += 1
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: payloadBytes, alignment: 16)
        bytes.initializeMemory(as: UInt8.self, repeating: UInt8(revision), count: payloadBytes)
        return Data(bytesNoCopy: bytes, count: payloadBytes, deallocator: .custom { pointer, count in
            PayloadLifetime.releasedBytes += count
            pointer.deallocate()
        })
    }
}

enum SceneResourceView { enum ReadError: Error { case sourceChanged } }

final class SceneTextureLoader {
    typealias Input = FixtureInput
    typealias SourceKey = Int
    // LOAD_DECLARATION_FROM_PRODUCT
    struct Prepared { let input: Input; let payload: Data; let source: SourceKey }

    func prepareTexSource(from input: Input, source: SourceKey, checkCancellation: () throws -> Void) throws -> Prepared? {
        try checkCancellation()
        guard input.revision == source else { throw SceneResourceView.ReadError.sourceChanged }
        guard input.canRead else { return nil }
        return Prepared(input: input, payload: input.read(), source: source)
    }

    func videoSourceDeclaration(from prepared: Prepared) throws -> VideoSourceDeclaration? {
        .init(input: prepared.input, source: prepared.source, payload: prepared.payload, isWebM: prepared.input.isWebM)
    }
}

final class SceneMaterialAssetTextureCatalog {
    var videoDeclarations: [SceneAssetTextureIdentity: SceneTextureLoader.VideoSourceDeclaration] = [:]
    // RELEASE_PAYLOAD_FROM_PRODUCT
}

enum SceneVideoTexturePlaybackOwner: Hashable { case asset, ordinary }
final class SceneVideoTextureSource {
    let isWebM: Bool
    let consumedFirstByte: UInt8?
    var pendingWriter: Data?

    init(payload: Data, isWebM: Bool) {
        self.isWebM = isWebM
        consumedFirstByte = payload.first
        pendingWriter = isWebM ? payload : nil
    }
}

final class SceneVideoTextureSourceRegistry {
    struct Key: Hashable { let source: Int; let device: UInt64; let owner: SceneVideoTexturePlaybackOwner }
    var sources: [Key: SceneVideoTextureSource] = [:]
    var failsSources = Set<Int>()
    var isStopped = false
    // DECLARATION_ENTRY_FROM_PRODUCT

    func source(sourceKey: Int, owner: SceneVideoTexturePlaybackOwner, layerID: Int? = nil,
                cacheDirectory: URL, device: MTLDevice, loader: SceneTextureLoader,
                makeDeclaration: () throws -> SceneTextureLoader.VideoSourceDeclaration?,
                onSourceCreationFailure: (() -> Void)?) throws -> SceneVideoTextureSource? {
        let key = Key(source: sourceKey, device: device.registryID, owner: owner)
        if let existing = sources[key] { return existing }
        if failsSources.contains(sourceKey) { onSourceCreationFailure?(); return nil }
        guard let declaration = try makeDeclaration() else { return nil }
        // READ_PAYLOAD_FROM_PRODUCT
        let source = SceneVideoTextureSource(payload: payload, isWebM: declaration.isWebM)
        sources[key] = source
        return source
    }
}

struct SceneDesktopWallpaperSession {
    // PREPARE_FROM_PRODUCT
}

@main struct PayloadLifetimeTest {
    static func main() throws {
        let loader = SceneTextureLoader(), catalog = SceneMaterialAssetTextureCatalog()
        let registry = SceneVideoTextureSourceRegistry(), session = SceneDesktopWallpaperSession()
        let cache = URL(fileURLWithPath: "/fixture-not-read")
        let device = MTLDevice(registryID: 11)
        let mp4 = FixtureInput(16 * 1_048_576), webm = FixtureInput(10 * 1_048_576)
        let failed = FixtureInput(3 * 1_048_576)
        webm.revision = 2; webm.isWebM = true; failed.revision = 3
        let main = SceneAssetTextureIdentity(name: "main")
        let alias = SceneAssetTextureIdentity(name: "alias")
        let async = SceneAssetTextureIdentity(name: "async")
        let retry = SceneAssetTextureIdentity(name: "retry")
        func put(_ input: FixtureInput, at key: SceneAssetTextureIdentity) {
            catalog.videoDeclarations[key] = .init(input: input, source: input.revision,
                payload: input.read(), isWebM: input.isWebM)
        }
        put(mp4, at: main); catalog.videoDeclarations[alias] = catalog.videoDeclarations[main]
        put(webm, at: async); put(failed, at: retry); registry.failsSources.insert(3)
        let first = session.prepareMaterialVideoSources(catalog: catalog, registry: registry,
            cacheDirectory: cache, device: device, loader: loader)
        var checks: [String: Bool] = [:]
        checks["samePhysicalDecoder"] = first[main] === first[alias] && first[main]?.consumedFirstByte == 1
        checks["successfulMP4BytesActuallyDeallocated"] = PayloadLifetime.releasedBytes == mp4.payloadBytes
        // Test raw byte deallocation, not a field or a process RSS surrogate.
        checks["webmWorkerHoldsOnlyItsPendingBytes"] = first[async]?.pendingWriter?.count == webm.payloadBytes
            && first[async]?.isWebM == true
        first[async]?.pendingWriter = nil
        checks["webmDeallocatesWhenWriterFinishes"] =
            PayloadLifetime.releasedBytes == mp4.payloadBytes + webm.payloadBytes
        checks["firstFailureRemainsLocal"] = first[retry] == nil && first.count == 3 && catalog.videoDeclarations.count == 4
        checks["noRereadOnSuccessfulFirstInstall"] = mp4.reads == 1 && webm.reads == 1 && failed.reads == 1
        mp4.canRead = false; webm.canRead = false; failed.canRead = false
        registry.failsSources.removeAll()
        let next = session.prepareMaterialVideoSources(catalog: catalog, registry: registry,
            cacheDirectory: cache, device: device, loader: loader)
        checks["warmSurfaceDoesNotReadAndFailedSourceRetriesOriginal"] = next[main] === first[main]
            && next[alias] === first[alias] && next[async] === first[async] && next[retry]?.consumedFirstByte == 3
            && mp4.reads == 1 && webm.reads == 1 && failed.reads == 1
        checks["successfulRetryReleasesItsPayload"] =
            PayloadLifetime.releasedBytes == mp4.payloadBytes + webm.payloadBytes + failed.payloadBytes
        let replacement = SceneVideoTextureSourceRegistry()
        mp4.canRead = true; webm.canRead = true; failed.canRead = true
        // Changed revision or inconsistent media kind never establishes a new decoder.
        webm.revision = 4; failed.isWebM = true
        let other = session.prepareMaterialVideoSources(catalog: catalog, registry: replacement,
            cacheDirectory: cache, device: .init(registryID: 12), loader: loader)
        checks["exactRevisionRereadsOnlyIfNewSourceActuallyNeeded"] = other[main] !== first[main]
            && other[main] === other[alias] && other[main]?.consumedFirstByte == 1 && mp4.reads == 2
        checks["changedRevisionDoesNotReadOrReuse"] = other[async] == nil && webm.reads == 1
        checks["unexpectedCodecCannotReplacePreparedContract"] = other[retry] == nil && failed.reads == 2
        print(String(decoding: try JSONSerialization.data(withJSONObject: checks), as: UTF8.self))
    }
}

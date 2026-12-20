import Foundation
import Metal
import simd

@main
enum Harness {
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let commandBuffer = queue.makeCommandBuffer() else {
            print("{\"metalAvailable\":false}")
            return
        }
        let provider = SceneRenderDescriptor.Layer(
            id: 400,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let binding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 401,
            providerLayerID: 400,
            slot: .init(effectID: "blend", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .visibleImageGraphOutput
        )
        let descriptor = SceneRenderDescriptor(
            layers: [provider],
            bindings: [401: binding],
            graphOutputProviderLayerIDs: [400]
        )
        let runtime = SceneDependencyFrameRuntime(
            descriptor: descriptor,
            visibleLayerIDs: [400, 401],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        let source = texture(device, label: "provider-source")
        let candidate = SceneTextureCandidate(
            texture: source,
            purpose: .premultipliedColor,
            content: .init(isResolved: true),
            sampling: .linearClamp,
            uvTransform: .identity
        )
        var result = checkProviderReservations(device: device, commandBuffer: commandBuffer, source: source, candidate: candidate)

        // Geometry providers reserve an authored-local target, but graph
        // output remains only a sampling source. Publication must execute the
        // typed GeometryProduct on the current command buffer and must reject
        // stale identity, placement, pose, and encode state.
        let geometryProvider = SceneRenderDescriptor.Layer(
            id: 800,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let geometrySibling = SceneRenderDescriptor.Layer(
            id: 801,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let geometryBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 802,
            providerLayerID: 800,
            slot: .init(effectID: "geometry", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .geometryLayer,
            requiresResolvedMaterialProgram: true
        )
        let geometrySiblingBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 802,
            providerLayerID: 801,
            slot: .init(effectID: "flat", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .imageLayerBlend,
            requiresResolvedMaterialProgram: true
        )
        let geometryAggregate = SceneDependencyRenderPlan.MultiProviderAggregate(
            consumerLayerID: 802,
            bindings: [geometryBinding, geometrySiblingBinding]
        )
        func geometryRuntime() -> SceneDependencyFrameRuntime {
            SceneDependencyFrameRuntime(
                descriptor: .init(
                    layers: [geometryProvider, geometrySibling],
                    bindings: [:],
                    graphOutputProviderLayerIDs: [800],
                    aggregates: [802: geometryAggregate]
                ),
                visibleLayerIDs: [800, 802],
                executableUtilityConsumerLayerIDs: [802],
                device: device
            )
        }
        let geometryAtlas = texture(
            device,
            width: 3,
            height: 2,
            label: "geometry-atlas"
        )
        let geometryGraphOutput = texture(
            device,
            width: 3,
            height: 2,
            label: "geometry-graph-output"
        )
        let geometryGraphBytes = [UInt8](
            repeating: 211,
            count: geometryGraphOutput.width * geometryGraphOutput.height * 4
        )
        geometryGraphOutput.replace(
            region: MTLRegionMake2D(
                0, 0, geometryGraphOutput.width, geometryGraphOutput.height
            ),
            mipmapLevel: 0,
            withBytes: geometryGraphBytes,
            bytesPerRow: geometryGraphOutput.width * 4
        )
        var encodedGeometrySource: MTLTexture?
        var encodedGeometryAssociation: UInt32 = 99
        let geometryProduct = SceneGeometryProduct(
            ownerLayerID: 800,
            samplingTexture: geometryAtlas,
            resourceGeneration: 7,
            isPreparedForPublication: { candidate in
                candidate === commandBuffer
            },
            encode: { _, sourceTexture, _, _, uniforms, _ in
                encodedGeometrySource = sourceTexture
                encodedGeometryAssociation = uniforms.sourceSampling.y
                return true
            },
            authoredSize: SIMD2(4, 3),
            effectSourceExtentContract: .exactSamplingTexture
        )
        let geometrySuccessRuntime = geometryRuntime()
        var geometryReservationFailure: String?
        let geometryInput = geometrySuccessRuntime.reserveEffectInput(
            for: geometryBinding,
            providerLayer: geometryProvider,
            providerTexture: geometryAtlas,
            providerCandidate: nil,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 16, height: 9),
            preparedOutputExtent: (width: 3, height: 2),
            geometryProduct: geometryProduct,
            frameEpoch: 19,
            failureReason: &geometryReservationFailure
        )
        let geometryPreparedOutputInstalled = geometrySuccessRuntime
            .installPreparedGraphOutputs([800: geometryGraphOutput], frameEpoch: 19)
        let geometryRegistry = SceneFrameTextureRegistry(frameEpoch: 19)
        let geometryPublished = geometrySuccessRuntime
            .publishGraphOutputIfRequired(
                layerID: 800,
                texture: geometryGraphOutput,
                publicationRole: .visibleMainLoop,
                textureRegistry: geometryRegistry,
                commandBuffer: commandBuffer,
                geometryProduct: geometryProduct,
                content: .color(.resolved(.straightAlpha))
            ) == .published
        let geometryStraightAssociatedExactlyOnce = encodedGeometryAssociation == 1
            && geometryRegistry.completeNamedLayerTargetResource(
                reference: .init(providerLayerID: 800, variant: .primary),
                frameEpoch: 19
            )?.publication.candidate.content == .color(.resolved(.premultipliedAlpha))
        let geometryPublishedExactReservation = geometryRegistry
            .completeNamedLayerTargetTexture(
                reference: .init(providerLayerID: 800, variant: .primary),
                frameEpoch: 19
            ) === geometryInput?.texture
        let oversizedGeometryProduct = SceneGeometryProduct(
            ownerLayerID: 800,
            samplingTexture: geometryAtlas,
            resourceGeneration: 9,
            isPreparedForPublication: { _ in true },
            encode: { _, _, _, _, _, _ in true },
            authoredSize: SIMD2(2_667, 1_500),
            effectSourceExtentContract: .exactSamplingTexture
        )
        let oversizedGeometryRuntime = geometryRuntime()
        var oversizedGeometryFailure: String?
        let oversizedGeometryInput = oversizedGeometryRuntime.reserveEffectInput(
            for: geometryBinding,
            providerLayer: geometryProvider,
            providerTexture: geometryAtlas,
            providerCandidate: nil,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 16, height: 9),
            preparedOutputExtent: (width: 3, height: 2),
            geometryProduct: oversizedGeometryProduct,
            frameEpoch: 20,
            failureReason: &oversizedGeometryFailure
        )
        let oversizedGeometryMVP = SceneDependencyFrameRuntime
            .geometryPublicationMVP(oversizedGeometryProduct)
        let oversizedGeometryNormalized = oversizedGeometryInput?.texture.width == 2_048
            && oversizedGeometryInput?.texture.height == 1_152
            && oversizedGeometryFailure == nil
        let oversizedGeometryKeepsAuthoredLocalProjection =
            abs((oversizedGeometryMVP?[0][0] ?? 0) - (2 / 2_667)) < 0.000001
            && abs((oversizedGeometryMVP?[1][1] ?? 0) - (2 / 1_500)) < 0.000001

        func geometryReservationRejected(
            product: SceneGeometryProduct,
            providerTexture: MTLTexture,
            expectedReason: String
        ) -> Bool {
            let runtime = geometryRuntime()
            var reason: String?
            return runtime.reserveEffectInput(
                for: geometryBinding,
                providerLayer: geometryProvider,
                providerTexture: providerTexture,
                providerCandidate: nil,
                layerMVP: matrix_identity_float4x4,
                viewportSize: CGSize(width: 16, height: 9),
                preparedOutputExtent: (width: 3, height: 2),
                geometryProduct: product,
                frameEpoch: 20,
                failureReason: &reason
            ) == nil && reason == expectedReason
        }
        let wrongLayerGeometryProduct = SceneGeometryProduct(
            ownerLayerID: 899,
            samplingTexture: geometryAtlas,
            resourceGeneration: 7,
            isPreparedForPublication: { _ in true },
            encode: { _, _, _, _, _, _ in true },
            authoredSize: SIMD2(4, 3),
            effectSourceExtentContract: .exactSamplingTexture
        )
        let wrongGenerationGeometryProduct = SceneGeometryProduct(
            ownerLayerID: 800,
            samplingTexture: geometryAtlas,
            resourceGeneration: 0,
            isPreparedForPublication: { _ in true },
            encode: { _, _, _, _, _, _ in true },
            authoredSize: SIMD2(4, 3),
            effectSourceExtentContract: .exactSamplingTexture
        )
        let geometryWrongLayerRejected = geometryReservationRejected(
            product: wrongLayerGeometryProduct,
            providerTexture: geometryAtlas,
            expectedReason: "geometry-provider-source-identity-invalid"
        )
        let geometryWrongSourceRejected = geometryReservationRejected(
            product: geometryProduct,
            providerTexture: geometryGraphOutput,
            expectedReason: "geometry-provider-source-identity-invalid"
        )
        let geometryWrongGenerationRejected = geometryReservationRejected(
            product: wrongGenerationGeometryProduct,
            providerTexture: geometryAtlas,
            expectedReason: "geometry-provider-source-identity-invalid"
        )
        let geometryInvalidAuthoredExtentRejected = [
            SIMD2<Float>(.nan, 3), SIMD2<Float>(4, .infinity),
            SIMD2<Float>(-.infinity, 3), SIMD2<Float>(0, 3),
            SIMD2<Float>(4, -1)
        ].allSatisfy { extent in
            geometryReservationRejected(
                product: SceneGeometryProduct(
                    ownerLayerID: 800, samplingTexture: geometryAtlas,
                    resourceGeneration: 7, isPreparedForPublication: { _ in true },
                    encode: { _, _, _, _, _, _ in true }, authoredSize: extent,
                    effectSourceExtentContract: .exactSamplingTexture),
                providerTexture: geometryAtlas,
                expectedReason: "geometry-provider-source-identity-invalid"
            )
        }
        let geometryFractionalAuthoredExtentRejected = geometryReservationRejected(
            product: SceneGeometryProduct(
                ownerLayerID: 800, samplingTexture: geometryAtlas,
                resourceGeneration: 7, isPreparedForPublication: { _ in true },
                encode: { _, _, _, _, _, _ in true }, authoredSize: SIMD2(4.25, 3),
                effectSourceExtentContract: .exactSamplingTexture),
            providerTexture: geometryAtlas,
            expectedReason: "geometry-provider-publication-extent-invalid"
        )

        let geometryUnrepresentableExtentRejected = [
            SIMD2<Float>(Float(Int.max), 3), SIMD2<Float>(4, .greatestFiniteMagnitude)
        ].allSatisfy { extent in
            geometryReservationRejected(
                product: SceneGeometryProduct(
                    ownerLayerID: 800, samplingTexture: geometryAtlas,
                    resourceGeneration: 7, isPreparedForPublication: { _ in true },
                    encode: { _, _, _, _, _, _ in true }, authoredSize: extent,
                    effectSourceExtentContract: .exactSamplingTexture),
                providerTexture: geometryAtlas,
                expectedReason: "geometry-provider-publication-extent-invalid"
            )
        }

        let staleGeometryRuntime = geometryRuntime()
        var staleGeometryFailure: String?
        _ = staleGeometryRuntime.reserveEffectInput(
            for: geometryBinding,
            providerLayer: geometryProvider,
            providerTexture: geometryAtlas,
            providerCandidate: nil,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 16, height: 9),
            preparedOutputExtent: (width: 3, height: 2),
            geometryProduct: geometryProduct,
            frameEpoch: 21,
            failureReason: &staleGeometryFailure
        )
        let staleGeometryRegistry = SceneFrameTextureRegistry(frameEpoch: 22)
        let staleGeometryRejected = staleGeometryRuntime
            .publishGraphOutputIfRequired(
                layerID: 800,
                texture: geometryGraphOutput,
                publicationRole: .visibleMainLoop,
                textureRegistry: staleGeometryRegistry,
                commandBuffer: commandBuffer,
                geometryProduct: geometryProduct
            ) == .invalid(
                reasonCode: "named-provider-reservation-missing"
            )

        func failedGeometryPublication(
            prepared: Bool,
            encodeResult: Bool,
            frameEpoch: UInt64
        ) -> Bool {
            let product = SceneGeometryProduct(
                ownerLayerID: 800,
                samplingTexture: geometryAtlas,
                resourceGeneration: 8,
                isPreparedForPublication: { _ in prepared },
                encode: { _, _, _, _, _, _ in encodeResult },
                authoredSize: SIMD2(4, 3),
                effectSourceExtentContract: .exactSamplingTexture
            )
            let runtime = geometryRuntime()
            var reason: String?
            guard runtime.reserveEffectInput(
                for: geometryBinding,
                providerLayer: geometryProvider,
                providerTexture: geometryAtlas,
                providerCandidate: nil,
                layerMVP: matrix_identity_float4x4,
                viewportSize: CGSize(width: 16, height: 9),
                preparedOutputExtent: (width: 3, height: 2),
                geometryProduct: product,
                frameEpoch: frameEpoch,
                failureReason: &reason
            ) != nil, reason == nil else { return false }
            let registry = SceneFrameTextureRegistry(frameEpoch: frameEpoch)
            return runtime.publishGraphOutputIfRequired(
                layerID: 800,
                texture: geometryGraphOutput,
                publicationRole: .visibleMainLoop,
                textureRegistry: registry,
                commandBuffer: commandBuffer,
                geometryProduct: product
            ) == .unavailable(
                reasonCode: prepared
                    ? "geometry-provider-encode-unavailable"
                    : "geometry-provider-pose-unavailable"
            ) && registry.readyPublicationCount == 0
        }
        let geometryPoseNotReadyRejected = failedGeometryPublication(
            prepared: false,
            encodeResult: true,
            frameEpoch: 23
        )
        let geometryEncodeFailureRejected = failedGeometryPublication(
            prepared: true,
            encodeResult: false,
            frameEpoch: 24
        )
        // The production GeometryProduct requires its caller to own auxiliary
        // releases. A missing retainer must reject before prepare or color
        // encode, leave the reservation unpublished, and permit a later retry.
        var auxiliaryOrder: [String] = [], auxiliaryExtent = SIMD2<Int>.zero
        var auxiliaryReleases: [() -> Void] = []
        defer { auxiliaryReleases.forEach { $0() } }
        let auxiliaryProduct = SceneGeometryProduct(
            ownerLayerID: 800, samplingTexture: geometryAtlas, resourceGeneration: 8,
            prepare: { submitted, extent, _, retain in
                precondition(submitted === commandBuffer)
                let blit = submitted.makeBlitCommandEncoder()!
                blit.endEncoding()
                auxiliaryOrder.append("prepare"); auxiliaryExtent = extent
                retain({})
            },
            isPreparedForPublication: { _ in true },
            encode: { _, _, _, _, _, _ in auxiliaryOrder.append("encode"); return true },
            authoredSize: SIMD2(4, 3), effectSourceExtentContract: .exactSamplingTexture
        )
        let auxiliaryRuntime = geometryRuntime()
        var auxiliaryFailure: String?
        let auxiliaryInput = auxiliaryRuntime.reserveEffectInput(
            for: geometryBinding, providerLayer: geometryProvider,
            providerTexture: geometryAtlas, providerCandidate: nil,
            layerMVP: matrix_identity_float4x4, viewportSize: CGSize(width: 16, height: 9),
            preparedOutputExtent: (width: 3, height: 2), geometryProduct: auxiliaryProduct,
            frameEpoch: 25, failureReason: &auxiliaryFailure
        )
        let auxiliaryRegistry = SceneFrameTextureRegistry(frameEpoch: 25)
        let missingAuxiliaryOwnerRejected = auxiliaryInput != nil && auxiliaryFailure == nil
            && auxiliaryRuntime.publishGraphOutputIfRequired(
                layerID: 800, texture: geometryGraphOutput, publicationRole: .visibleMainLoop,
                textureRegistry: auxiliaryRegistry, commandBuffer: commandBuffer,
                geometryProduct: auxiliaryProduct
            ) == .unavailable(reasonCode: "geometry-provider-auxiliary-owner-unavailable")
            && auxiliaryOrder.isEmpty && auxiliaryRegistry.readyPublicationCount == 0
        let ownedAuxiliaryPreparedBeforeColor = auxiliaryRuntime.publishGraphOutputIfRequired(
            layerID: 800, texture: geometryGraphOutput, publicationRole: .visibleMainLoop,
            textureRegistry: auxiliaryRegistry, commandBuffer: commandBuffer,
            geometryProduct: auxiliaryProduct, retainAuxiliary: { auxiliaryReleases.append($0) }
        ) == .published && auxiliaryOrder == ["prepare", "encode"]
            && auxiliaryExtent == SIMD2(4, 3) && auxiliaryReleases.count == 1
            && auxiliaryRegistry.completeNamedLayerTargetTexture(
                reference: .init(providerLayerID: 800, variant: .primary), frameEpoch: 25
            ) === auxiliaryInput?.texture
        var reservationFailure: String?
        let provisionalInput = runtime.reserveEffectInput(
            for: binding,
            providerLayer: provider,
            providerTexture: source,
            providerCandidate: candidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            frameEpoch: 13,
            failureReason: &reservationFailure
        )
        let compositionProvider = SceneRenderDescriptor.Layer(
            id: 450,
            contentKind: "composition",
            utilityLayer: .init(kind: .composition),
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let compositionBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 451,
            providerLayerID: 450,
            slot: .init(effectID: "clipping", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .resolvedMaterial
        )
        let compositionRuntime = SceneDependencyFrameRuntime(
            descriptor: .init(
                layers: [compositionProvider],
                bindings: [451: compositionBinding],
                graphOutputProviderLayerIDs: []
            ),
            visibleLayerIDs: [450, 451],
            executableUtilityConsumerLayerIDs: [451],
            device: device
        )
        var compositionReservationFailure: String?
        let compositionInput = compositionRuntime.reserveEffectInput(
            for: compositionBinding,
            providerLayer: compositionProvider,
            providerTexture: nil,
            providerCandidate: nil,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 3, height: 4),
            frameEpoch: 13,
            failureReason: &compositionReservationFailure
        )
        let resolvedMaterialReservesFromGeometryWithoutBaseSource =
            compositionInput?.texture.width == 3
                && compositionInput?.texture.height == 4
                && compositionReservationFailure == nil
        let output = texture(device, label: "provider-graph-output")
        let expectedOutputBytes: [UInt8] = [
            251, 17, 29, 5,
            41, 253, 67, 23,
            79, 83, 197, 91,
            101, 113, 127, 159,
        ]
        output.replace(
            region: MTLRegionMake2D(0, 0, output.width, output.height),
            mipmapLevel: 0,
            withBytes: expectedOutputBytes,
            bytesPerRow: output.width * 4
        )
        let registry = SceneFrameTextureRegistry(frameEpoch: 13)
        let unavailableBeforePublication: Bool
        switch runtime.resolvedMaterialEffectInputResolution(
            for: 401,
            textureRegistry: registry
        ) {
        case let .unavailable(reasonCode):
            unavailableBeforePublication =
                reasonCode == "external-primary-provider-capture-unavailable"
        case .ready, .invalid:
            unavailableBeforePublication = false
        }
        let installed = runtime.installPreparedGraphOutputs(
            [400: output],
            frameEpoch: 13
        )
        let rawCaptureRefused = runtime.captureProviderIfRequired(
            layer: provider,
            sourceTexture: source,
            sourceCandidate: candidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            pipeline: .init(),
            textureRegistry: registry,
            mainPass: .init(texture: source, commandBuffer: commandBuffer)
        ) == .unavailable(reasonCode: "graph-provider-raw-capture-unavailable")
        let fallbackRuntime = SceneDependencyFrameRuntime(
            descriptor: descriptor,
            visibleLayerIDs: [400, 401],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        var fallbackReservationFailure: String?
        let fallbackReservation = fallbackRuntime.reserveEffectInput(
            for: binding,
            providerLayer: provider,
            providerTexture: source,
            providerCandidate: candidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            frameEpoch: 13,
            failureReason: &fallbackReservationFailure
        )
        let fallbackRegistry = SceneFrameTextureRegistry(frameEpoch: 13)
        let sourceFallbackPublished = fallbackRuntime
            .captureGraphSourceFallbackIfRequired(
                layer: provider,
                sourceTexture: source,
                sourceCandidate: candidate,
                layerMVP: matrix_identity_float4x4,
                viewportSize: CGSize(width: 2, height: 2),
                pipeline: .init(),
                textureRegistry: fallbackRegistry,
                mainPass: .init(
                    texture: source,
                    commandBuffer: commandBuffer
                )
            ) == .published
        let sourceFallbackReady: Bool
        switch fallbackRuntime.resolvedMaterialEffectInputResolution(
            for: 401,
            textureRegistry: fallbackRegistry
        ) {
        case let .ready(value):
            sourceFallbackReady = value.texture === fallbackReservation?.texture
                && value.texture !== source
                && fallbackReservationFailure == nil
                && fallbackRegistry.readyPublicationCount == 1
        case .unavailable, .invalid:
            sourceFallbackReady = false
        }
        let wrongObjectRejected = runtime.publishGraphOutputIfRequired(
            layerID: 400,
            texture: provisionalInput!.texture,
            publicationRole: .visibleMainLoop,
            textureRegistry: registry,
            commandBuffer: commandBuffer
        ) == .invalid(
            reasonCode: "named-provider-publication-identity-invalid"
        )
        let failedPublicationLeftReservationUnpublished =
            registry.readyPublicationCount == 0
        let published = runtime.publishGraphOutputIfRequired(
            layerID: 400,
            texture: output,
            publicationRole: .visibleMainLoop,
            textureRegistry: registry,
            commandBuffer: commandBuffer,
            content: .data
        ) == .published
        // A second owner phase may ask the same provider to publish the same
        // graph ticket after the first publication has already completed. It
        // must reuse the typed reservation without requiring another blit.
        let completedQueue = device.makeCommandQueue()!
        let completedBuffer = completedQueue.makeCommandBuffer()!
        completedBuffer.commit()
        completedBuffer.waitUntilCompleted()
        let repeatedPublicationReusesCompletedReservation = runtime
            .publishGraphOutputIfRequired(
                layerID: 400,
                texture: output,
                publicationRole: .namedProviderPrepass,
                textureRegistry: registry,
                commandBuffer: completedBuffer,
                content: .data
            ) == .published
        let readyInput: SceneDependencyEffectInput?
        switch runtime.resolvedMaterialEffectInputResolution(
            for: 401,
            textureRegistry: registry
        ) {
        case let .ready(value): readyInput = value
        case .unavailable, .invalid: readyInput = nil
        }
        let directInput = runtime.effectInput(
            for: 401,
            textureRegistry: registry
        )
        let capturedUV = SceneTextureUVTransform(
            uniform0: SIMD4(0.125, 0.25, 0.5, 0),
            uniform1: SIMD4(0, 0.75, 0, 0)
        )
        let captureProvider = SceneRenderDescriptor.Layer(
            id: 500,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let captureBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 501,
            providerLayerID: 500,
            slot: .init(effectID: "blend", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .imageLayerBlend
        )
        let captureRuntime = SceneDependencyFrameRuntime(
            descriptor: .init(
                layers: [captureProvider],
                bindings: [501: captureBinding],
                graphOutputProviderLayerIDs: []
            ),
            visibleLayerIDs: [500, 501],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        var missingImageSourceFailure: String?
        let imageProviderStillRequiresExactSource = captureRuntime
            .reserveEffectInput(
                for: captureBinding,
                providerLayer: captureProvider,
                providerTexture: nil,
                providerCandidate: nil,
                layerMVP: matrix_identity_float4x4,
                viewportSize: CGSize(width: 2, height: 2),
                frameEpoch: 13,
                failureReason: &missingImageSourceFailure
            ) == nil
            && missingImageSourceFailure == "image-provider-invalid"
        let captureRegistry = SceneFrameTextureRegistry(frameEpoch: 13)
        let captureCandidate = SceneTextureCandidate(
            texture: source,
            purpose: .premultipliedColor,
            content: .init(isResolved: true),
            sampling: .nearestRepeat,
            uvTransform: capturedUV
        )
        let capturedNonDefaultSourceAtom = captureRuntime.captureProviderIfRequired(
            layer: captureProvider,
            sourceTexture: source,
            sourceCandidate: captureCandidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            pipeline: .init(),
            textureRegistry: captureRegistry,
            mainPass: .init(texture: source, commandBuffer: commandBuffer)
        ) == .published
            && SceneOffscreenEffectRenderer.lastTextureFrame0
                == capturedUV.uniform0
            && SceneOffscreenEffectRenderer.lastTextureFrame1
                == capturedUV.uniform1
            && SceneOffscreenEffectRenderer.lastSourceSampling == SIMD2(3, 0)
            && captureRegistry.readyPublicationCount == 1
            && captureRegistry.typedPublicationCount == 1
        let modelSolidProvider = SceneRenderDescriptor.Layer(
            id: 500,
            contentKind: "solid",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let modelRuntime = SceneDependencyFrameRuntime(
            descriptor: .init(
                layers: [modelSolidProvider],
                bindings: [:],
                graphOutputProviderLayerIDs: [],
                staticModelConsumerProviders: [610: 500]
            ),
            visibleLayerIDs: [],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        let modelRegistry = SceneFrameTextureRegistry(frameEpoch: 13)
        let inactiveModelProviderDoesNotCapture = !modelRuntime.requiresCapture(
            for: 500,
            activeStaticModelConsumerLayerIDs: []
        )
        let activeModelProviderCaptures = modelRuntime.requiresCapture(
            for: 500,
            activeStaticModelConsumerLayerIDs: [610]
        ) && modelRuntime.captureProviderIfRequired(
            layer: modelSolidProvider,
            sourceTexture: source,
            sourceCandidate: nil,
            providerAlpha: 0.25,
            providerColor: SIMD3(0.2, 0.4, 0.6),
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            pipeline: .init(),
            textureRegistry: modelRegistry,
            mainPass: .init(texture: source, commandBuffer: commandBuffer)
        ) == .published
        let modelInput = modelRuntime.staticModelNamedAlbedo(
            for: 610,
            materialPath: "materials/unseen/runtime.json",
            expectedReference: .init(
                providerLayerID: 500,
                variant: .primary
            ),
            textureRegistry: modelRegistry
        )
        let modelProviderCarriesDynamicAppearance = activeModelProviderCaptures
            && SceneOffscreenEffectRenderer.lastAlpha == 0.25
            && SceneOffscreenEffectRenderer.lastTint == SIMD4(0.2, 0.4, 0.6, 1)
            && modelInput?.texture !== source
            && modelInput?.frameEpoch == 13
            && modelInput?.isPremultiplied == true
        let wrongSize = texture(
            device,
            width: 3,
            height: 2,
            label: "wrong-sized-output"
        )
        let wrongSizeRejected = !runtime.installPreparedGraphOutputs(
            [400: wrongSize],
            frameEpoch: 13
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let gpuCompleted = commandBuffer.status == .completed
            && commandBuffer.error == nil
        var publishedBytes = [UInt8](
            repeating: 0,
            count: expectedOutputBytes.count
        )
        provisionalInput?.texture.getBytes(
            &publishedBytes,
            bytesPerRow: output.width * 4,
            from: MTLRegionMake2D(0, 0, output.width, output.height),
            mipmapLevel: 0
        )
        let copiedGraphOutputBytes = gpuCompleted
            && publishedBytes == expectedOutputBytes
        var geometryPublicationBytes = [UInt8](repeating: 255, count: 4 * 3 * 4)
        geometryInput?.texture.getBytes(
            &geometryPublicationBytes,
            bytesPerRow: 4 * 4,
            from: MTLRegionMake2D(0, 0, 4, 3),
            mipmapLevel: 0
        )
        let geometryGraphOutputWasRasterInput = gpuCompleted
            && encodedGeometrySource === geometryGraphOutput
            && geometryPublicationBytes.allSatisfy { $0 == 0 }
        registry.frameEpoch = 14
        let epochAdvanceClearsReservation: Bool
        switch runtime.resolvedMaterialEffectInputResolution(
            for: 401,
            textureRegistry: registry
        ) {
        case let .invalid(reasonCode):
            epochAdvanceClearsReservation =
                reasonCode == "external-primary-reservation-missing"
        case .ready, .unavailable:
            epochAdvanceClearsReservation = false
        }
        let inactiveProviderNeedsNoReservation = runtime.installPreparedGraphOutputs(
            [400: output], frameEpoch: 14
        ) && !runtime.requiresDemandedGraphOutputCapture(for: 400)
        result.merge([
            "metalAvailable": true,
            "inactiveProviderNeedsNoReservation": inactiveProviderNeedsNoReservation,
            "reserved": provisionalInput != nil && reservationFailure == nil,
            "geometryReservation": geometryInput?.texture.width == 4
                && geometryInput?.texture.height == 3
                && geometryReservationFailure == nil,
            "geometryPreparedOutputInstalled": geometryPreparedOutputInstalled,
            "geometryPublished": geometryPublished,
            "geometryStraightAssociatedExactlyOnce": geometryStraightAssociatedExactlyOnce,
            "geometryPublishedExactReservation":
                geometryPublishedExactReservation,
            "oversizedGeometryNormalized": oversizedGeometryNormalized,
            "oversizedGeometryKeepsAuthoredLocalProjection":
                oversizedGeometryKeepsAuthoredLocalProjection,
            "geometryGraphOutputWasRasterInput":
                geometryGraphOutputWasRasterInput,
            "geometryWrongLayerRejected": geometryWrongLayerRejected,
            "geometryWrongSourceRejected": geometryWrongSourceRejected,
            "geometryWrongGenerationRejected": geometryWrongGenerationRejected,
            "geometryInvalidAuthoredExtentRejected": geometryInvalidAuthoredExtentRejected,
            "geometryFractionalAuthoredExtentRejected": geometryFractionalAuthoredExtentRejected,
            "geometryUnrepresentableExtentRejected": geometryUnrepresentableExtentRejected,
            "staleGeometryRejected": staleGeometryRejected,
            "geometryPoseNotReadyRejected": geometryPoseNotReadyRejected,
            "geometryEncodeFailureRejected": geometryEncodeFailureRejected,
            "missingAuxiliaryOwnerRejected": missingAuxiliaryOwnerRejected,
            "ownedAuxiliaryPreparedBeforeColor": ownedAuxiliaryPreparedBeforeColor,
            "resolvedMaterialReservesFromGeometryWithoutBaseSource":
                resolvedMaterialReservesFromGeometryWithoutBaseSource,
            "imageProviderStillRequiresExactSource":
                imageProviderStillRequiresExactSource,
            "graphCaptureRequired": runtime.requiresGraphOutputCapture(
                for: 400
            ),
            "unavailableBeforePublication": unavailableBeforePublication,
            "installed": installed,
            "rawCaptureRefused": rawCaptureRefused,
            "sourceFallbackPublished": sourceFallbackPublished,
            "sourceFallbackReady": sourceFallbackReady,
            "wrongObjectRejected": wrongObjectRejected,
            "failedPublicationLeftReservationUnpublished":
                failedPublicationLeftReservationUnpublished,
            "published": published,
            "repeatedPublicationReusesCompletedReservation":
                repeatedPublicationReusesCompletedReservation,
            "publicationCount": registry.readyPublicationCount,
            "gpuCompleted": gpuCompleted,
            "copiedGraphOutputBytes": copiedGraphOutputBytes,
            "namedDataRetained": readyInput?.content == .data
                && directInput?.content == .data,
            "readyUsesDistinctNamedTarget":
                readyInput?.texture === provisionalInput?.texture
                && readyInput?.texture !== output,
            "directInputUsesDistinctNamedTarget":
                directInput?.texture === provisionalInput?.texture
                && directInput?.texture !== output,
            "capturedNonDefaultSourceAtom": capturedNonDefaultSourceAtom,
            "graphOutputTypedPublication": registry.typedPublicationCount == 1,
            "captureTypedPublication": captureRegistry.typedPublicationCount == 1,
            "inactiveModelProviderDoesNotCapture":
                inactiveModelProviderDoesNotCapture,
            "modelProviderCarriesDynamicAppearance":
                modelProviderCarriesDynamicAppearance,
            "wrongSizeRejected": wrongSizeRejected,
            "epochAdvanceClearsReservation": epochAdvanceClearsReservation,
        ]) { _, new in new }
        let data = try JSONSerialization.data(
            withJSONObject: result,
            options: [.sortedKeys]
        )
        print(String(decoding: data, as: UTF8.self))
    }
}

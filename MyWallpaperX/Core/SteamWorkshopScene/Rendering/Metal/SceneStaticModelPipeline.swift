import Metal
import simd

nonisolated struct SceneStaticModelMesh {
    let vertexBuffer: MTLBuffer
    fileprivate let indexBuffer: MTLBuffer
    let boundsMinimum: SIMD3<Float>
    let boundsMaximum: SIMD3<Float>
    let vertexCount: Int
    let indexCount: Int
    fileprivate let indexType: MTLIndexType

    func replacingVertices(
        buffer: MTLBuffer,
        boundsMinimum: SIMD3<Float>,
        boundsMaximum: SIMD3<Float>
    ) -> SceneStaticModelMesh {
        SceneStaticModelMesh(
            vertexBuffer: buffer, indexBuffer: indexBuffer,
            boundsMinimum: boundsMinimum, boundsMaximum: boundsMaximum,
            vertexCount: vertexCount, indexCount: indexCount, indexType: indexType
        )
    }
}

nonisolated private struct SceneModelTubeUniforms {
    var positionRadius: SIMD4<Float>
    var directionLength: SIMD4<Float>
    var colorIntensity: SIMD4<Float>
}

nonisolated private struct SceneStaticModelUniforms {
    var modelMatrix: simd_float4x4
    var viewProjectionMatrix: simd_float4x4
    var normalMatrix: simd_float3x3
    var textureFrame0: SIMD4<Float>
    var textureFrame1: SIMD4<Float>
    var componentTextureFrame0: SIMD4<Float>
    var componentTextureFrame1: SIMD4<Float>
    var materialColorAndOpacity: SIMD4<Float>
    var emissiveColorAndBrightness: SIMD4<Float>
    var viewTintFrontAndExponent: SIMD4<Float>
    var viewTintBackAndEnabled: SIMD4<Float>
    var cameraPosition: SIMD4<Float> // eye.xyz, authored HDR brightness
    var materialFlags: SIMD4<UInt32>
    var lightCounts: SIMD4<UInt32>
    var ambientColor: SIMD4<Float>
    var skylightColor: SIMD4<Float>
    var distanceFogColor: SIMD4<Float>
    var distanceFogRange: SIMD4<Float>
    var lightDirectionIntensity0: SIMD4<Float>
    var lightDirectionIntensity1: SIMD4<Float>
    var lightDirectionIntensity2: SIMD4<Float>
    var lightDirectionIntensity3: SIMD4<Float>
    var lightColor0: SIMD4<Float>
    var lightColor1: SIMD4<Float>
    var lightColor2: SIMD4<Float>
    var lightColor3: SIMD4<Float>
    var pointPositionRadius0: SIMD4<Float>
    var pointPositionRadius1: SIMD4<Float>
    var pointPositionRadius2: SIMD4<Float>
    var pointPositionRadius3: SIMD4<Float>
    var pointColorIntensity0: SIMD4<Float>
    var pointColorIntensity1: SIMD4<Float>
    var pointColorIntensity2: SIMD4<Float>
    var pointColorIntensity3: SIMD4<Float>
    var spotPositionRadius0: SIMD4<Float>
    var spotPositionRadius1: SIMD4<Float>
    var spotPositionRadius2: SIMD4<Float>
    var spotPositionRadius3: SIMD4<Float>
    var spotDirectionInnerCosine0: SIMD4<Float>
    var spotDirectionInnerCosine1: SIMD4<Float>
    var spotDirectionInnerCosine2: SIMD4<Float>
    var spotDirectionInnerCosine3: SIMD4<Float>
    var spotColorIntensity0: SIMD4<Float>
    var spotColorIntensity1: SIMD4<Float>
    var spotColorIntensity2: SIMD4<Float>
    var spotColorIntensity3: SIMD4<Float>
    var spotOuterCosines: SIMD4<Float>
    var shadow0: SceneModelShadowUniforms
    var shadow1: SceneModelShadowUniforms
    var shadow2: SceneModelShadowUniforms
    var shadow3: SceneModelShadowUniforms
    var surfaceMaterial: SIMD4<Float>
    var pointFalloffExponents: SIMD4<Float>
    var normalTextureFrame0: SIMD4<Float>
    var normalTextureFrame1: SIMD4<Float>
    var gradientTextureFrame: SIMD4<Float>
    var rimParameters: SIMD4<Float>
    var specularTintAndColorMode: SIMD4<Float>
    var pigmentTextureFrame0: SIMD4<Float>
    var pigmentTextureFrame1: SIMD4<Float>
    var spotFalloffExponents: SIMD4<Float>
    var pigmentFramePixels: SIMD4<Float>
    var tube0: SceneModelTubeUniforms
    var tube1: SceneModelTubeUniforms
    var tube2: SceneModelTubeUniforms
    var tube3: SceneModelTubeUniforms
    var tubeFalloffExponents: SIMD4<Float>
    var tubeCount: UInt32
    var meshIndexElementSize: UInt32
}

/// Fixed, bounded pipeline for decoded static-model triangles. It consumes the
/// caller's current encoder and projection; target lifetime and publication
/// stay with the renderer that owns that encoder.
nonisolated struct SceneStaticModelPipeline {
    typealias ShadowBinding = (shadow: SceneStaticModelShadow, lightIndex: Int)
    typealias ShadowBindingObserver = (ArraySlice<ShadowBinding>) -> Void

    let state: MTLRenderPipelineState
    let rasterSampleCount: Int
    private let multisampleState: MTLRenderPipelineState?
    private let multisampleAdditiveState: MTLRenderPipelineState?
    let hasMissingMultisampleAdditive: Bool
    private let reflectionState: MTLRenderPipelineState?
    private let additiveState: MTLRenderPipelineState?
    private let additiveReflectionState: MTLRenderPipelineState?
    private let multisampleReflectionState: MTLRenderPipelineState?
    private let multisampleAdditiveReflectionState: MTLRenderPipelineState?
    private let cameraDepthState: MTLRenderPipelineState?
    var supportsReflection: Bool { reflectionState != nil || additiveReflectionState != nil }
    var supportsCameraDepth: Bool { cameraDepthState != nil }
    var hasMissingMultisampleReflection: Bool {
        !preservesReflectionInMultisample(additiveRGB: false)
            || !preservesReflectionInMultisample(additiveRGB: true)
    }

    func supportsReflection(additiveRGB: Bool) -> Bool {
        reflectionStates(additiveRGB: additiveRGB).single != nil
    }

    func preservesReflectionInMultisample(additiveRGB: Bool) -> Bool {
        let states = reflectionStates(additiveRGB: additiveRGB)
        return states.single == nil || states.multisample != nil
    }

    private func reflectionStates(additiveRGB: Bool) -> (
        single: MTLRenderPipelineState?, multisample: MTLRenderPipelineState?
    ) {
        additiveRGB ? (additiveReflectionState, multisampleAdditiveReflectionState)
            : (reflectionState, multisampleReflectionState)
    }

    private let device: MTLDevice
    private let writingDepthState: MTLDepthStencilState
    private let nonwritingDepthState: MTLDepthStencilState
    private let disabledDepthState: MTLDepthStencilState
    private let writeOnlyDepthState: MTLDepthStencilState?
    private let samplerStates: SceneTextureSamplerStateSet
    private let shadowState, spotShadowState, pointShadowState: MTLRenderPipelineState?
    private let shadowDepthState: MTLDepthStencilState?
    var supportsShadowTiers: Bool {
        shadowDepthState != nil && shadowState != nil && spotShadowState != nil && pointShadowState != nil
    }

    init?(
        device: MTLDevice,
        colorPixelFormat: MTLPixelFormat = .bgra8Unorm,
        depthPixelFormat: MTLPixelFormat = .depth32Float,
        preparesReflection: Bool = false,
        preparesAdditive: Bool = false,
        preparesAdditiveReflection: Bool = false,
        preparesCameraDepth: Bool = false,
        preparesShadows: Bool = true,
        rasterSampleCount: Int = 1
    ) {
        guard Self.hasExpectedUniformABI,
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "sceneStaticModelVertex") else {
            return nil
        }
        func fragment(reflection: Bool) -> MTLFunction? {
            let values = MTLFunctionConstantValues()
            var enabled = reflection
            values.setConstantValue(&enabled, type: .bool, index: 0)
            return try? library.makeFunction(name: "sceneStaticModelFragment", constantValues: values)
        }
        guard let baseFragment = fragment(reflection: false) else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Scene static model"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = baseFragment
        descriptor.depthAttachmentPixelFormat = depthPixelFormat

        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = colorPixelFormat
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        let writingDepthDescriptor = MTLDepthStencilDescriptor()
        writingDepthDescriptor.label = "Scene static model writing depth"
        writingDepthDescriptor.depthCompareFunction = .greaterEqual
        writingDepthDescriptor.isDepthWriteEnabled = true

        let nonwritingDepthDescriptor = MTLDepthStencilDescriptor()
        nonwritingDepthDescriptor.label = "Scene static model nonwriting depth"
        nonwritingDepthDescriptor.depthCompareFunction = .greaterEqual
        nonwritingDepthDescriptor.isDepthWriteEnabled = false

        // Metal validation (Xcode Debug runs) rejects `setDepthStencilState(nil)`
        // with "depthStencilState must not be nil"; a no-test, no-write state is
        // the supported way to leave the encoder without depth configuration.
        let disabledDepthDescriptor = MTLDepthStencilDescriptor()
        disabledDepthDescriptor.label = "Scene static model disabled depth"
        disabledDepthDescriptor.depthCompareFunction = .always
        disabledDepthDescriptor.isDepthWriteEnabled = false

        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor),
              let writingDepthState = device.makeDepthStencilState(
                  descriptor: writingDepthDescriptor
              ),
              let nonwritingDepthState = device.makeDepthStencilState(
                  descriptor: nonwritingDepthDescriptor
              ),
              let disabledDepthState = device.makeDepthStencilState(
                  descriptor: disabledDepthDescriptor
              ),
              let samplerStates = SceneTextureSamplerStateSet(device: device) else {
            return nil
        }
        self.device = device
        self.state = state
        let canMultisample = rasterSampleCount > 1 && device.supportsTextureSampleCount(rasterSampleCount)
        func makeMultisampleState() -> MTLRenderPipelineState? {
            guard canMultisample else { return nil }
            descriptor.rasterSampleCount = rasterSampleCount
            defer { descriptor.rasterSampleCount = 1 }
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        multisampleState = makeMultisampleState()
        self.rasterSampleCount = multisampleState == nil ? 1 : rasterSampleCount
        let reflectiveFragment = preparesReflection || preparesAdditiveReflection ? fragment(reflection: true) : nil
        if preparesReflection, let reflectiveFragment {
            descriptor.label = "Scene static model reflection"
            descriptor.fragmentFunction = reflectiveFragment
            reflectionState = try? device.makeRenderPipelineState(descriptor: descriptor)
            multisampleReflectionState = multisampleState != nil && reflectionState != nil ? makeMultisampleState() : nil
        } else {
            reflectionState = nil
            multisampleReflectionState = nil
        }
        if preparesAdditive {
            attachment.destinationRGBBlendFactor = .one
            descriptor.label = "Scene additive model"
            descriptor.fragmentFunction = baseFragment
            additiveState = try? device.makeRenderPipelineState(descriptor: descriptor)
            multisampleAdditiveState = multisampleState == nil ? nil : makeMultisampleState()
            if preparesAdditiveReflection, let reflectiveFragment {
                descriptor.label = "Scene additive model reflection"
                descriptor.fragmentFunction = reflectiveFragment
                additiveReflectionState = try? device.makeRenderPipelineState(descriptor: descriptor)
                multisampleAdditiveReflectionState = multisampleAdditiveState != nil && additiveReflectionState != nil
                    ? makeMultisampleState() : nil
            } else {
                additiveReflectionState = nil
                multisampleAdditiveReflectionState = nil
            }
        } else {
            additiveState = nil
            multisampleAdditiveState = nil
            additiveReflectionState = nil
            multisampleAdditiveReflectionState = nil
        }
        hasMissingMultisampleAdditive = preparesAdditive && multisampleAdditiveState == nil
        self.writingDepthState = writingDepthState
        self.nonwritingDepthState = nonwritingDepthState
        self.disabledDepthState = disabledDepthState
        let writeOnlyDepthDescriptor = MTLDepthStencilDescriptor()
        writeOnlyDepthDescriptor.label = "Scene static model write-only depth"
        writeOnlyDepthDescriptor.depthCompareFunction = .always
        writeOnlyDepthDescriptor.isDepthWriteEnabled = true
        writeOnlyDepthState = device.makeDepthStencilState(descriptor: writeOnlyDepthDescriptor)
        self.samplerStates = samplerStates
        if preparesCameraDepth,
           let vertex = library.makeFunction(name: "sceneStaticModelCameraDepthVertex") {
            let depthDescriptor = MTLRenderPipelineDescriptor()
            depthDescriptor.label = "Scene opaque model camera depth"
            depthDescriptor.vertexFunction = vertex
            depthDescriptor.depthAttachmentPixelFormat = depthPixelFormat
            cameraDepthState = try? device.makeRenderPipelineState(descriptor: depthDescriptor)
        } else { cameraDepthState = nil }
        if preparesShadows {
            let shadowDescriptor = MTLRenderPipelineDescriptor()
            shadowDescriptor.depthAttachmentPixelFormat = .depth32Float
            // Each model shadow needs its fragment for coverage and the chosen
            // depth domain. Metal also accepts a vertex-only depth descriptor.
            func shadowPipeline(_ label: String, vertex: MTLFunction?, fragment: String) -> MTLRenderPipelineState? {
                guard let vertex, let fragment = library.makeFunction(name: fragment) else { return nil }
                shadowDescriptor.label = label
                shadowDescriptor.vertexFunction = vertex
                shadowDescriptor.fragmentFunction = fragment
                return try? device.makeRenderPipelineState(descriptor: shadowDescriptor)
            }
            shadowState = shadowPipeline("Scene directional model shadow",
                vertex: library.makeFunction(name: "sceneStaticModelShadowVertex"),
                fragment: device.supportsShaderBarycentricCoordinates
                    ? "sceneStaticModelCoveredShadowFragment" : "sceneStaticModelShadowFragment")
            let localLightVertex = library.makeFunction(name: "sceneStaticModelSpotShadowVertex")
            spotShadowState = shadowPipeline("Scene spot model shadow",
                vertex: localLightVertex, fragment: "sceneStaticModelSpotShadowFragment")
            pointShadowState = shadowPipeline("Scene point model shadow",
                vertex: localLightVertex, fragment: "sceneStaticModelPointShadowFragment")
            let shadowDepth = MTLDepthStencilDescriptor()
            shadowDepth.depthCompareFunction = .lessEqual
            shadowDepth.isDepthWriteEnabled = true
            shadowDepthState = device.makeDepthStencilState(descriptor: shadowDepth)
        } else {
            shadowState = nil
            spotShadowState = nil
            pointShadowState = nil
            shadowDepthState = nil
        }
    }

    /// Uploads the Reader's immutable geometry. Format owns nonempty triangles
    /// and index ranges; this owner checks the Swift/MSL ABI and GPU allocation.
    func makeMesh(model: SceneMdlStaticModel) -> SceneStaticModelMesh? {
        Self.makeMesh(model: model, device: device)
    }

    static func makeMesh(model: SceneMdlStaticModel, device: MTLDevice) -> SceneStaticModelMesh? {
        guard Self.hasExpectedVertexABI else { return nil }
        let vertices = model.vertices
        let indices = model.indices
        let vertexLength = vertices.count * MemoryLayout<SceneStaticModelGPUVertex>.stride
        let usesWideIndices = model.indexElementSize == 4 && indices.contains { $0 > UInt16.max }
        guard let vertexBuffer = device.makeSceneBuffer(length: vertexLength) else { return nil }
        let indexBuffer: MTLBuffer
        if usesWideIndices {
            guard let buffer = indices.withUnsafeBytes({
                device.makeSceneBuffer(bytes: $0.baseAddress!, length: $0.count)
            }) else { return nil }
            indexBuffer = buffer
        } else {
            guard let buffer = device.makeSceneBuffer(length: indices.count * MemoryLayout<UInt16>.stride)
            else { return nil }
            let destination = buffer.contents().bindMemory(to: UInt16.self, capacity: indices.count)
            for (index, value) in indices.enumerated() {
                destination.advanced(by: index).initialize(to: UInt16(value))
            }
            indexBuffer = buffer
        }
        vertexBuffer.label = "Scene static model vertices"
        indexBuffer.label = "Scene static model indices"
        var boundsMinimum = vertices[0].position
        var boundsMaximum = boundsMinimum
        let output = vertexBuffer.contents().bindMemory(
            to: SceneStaticModelGPUVertex.self, capacity: vertices.count
        )
        output.initialize(to: SceneStaticModelGPUVertex(vertices[0]))
        for index in 1..<vertices.count {
            let vertex = vertices[index]
            output.advanced(by: index).initialize(to: SceneStaticModelGPUVertex(vertex))
            boundsMinimum = simd_min(boundsMinimum, vertex.position)
            boundsMaximum = simd_max(boundsMaximum, vertex.position)
        }
        return SceneStaticModelMesh(
            vertexBuffer: vertexBuffer,
            indexBuffer: indexBuffer,
            boundsMinimum: boundsMinimum,
            boundsMaximum: boundsMaximum,
            vertexCount: vertices.count,
            indexCount: indices.count,
            indexType: usesWideIndices ? .uint32 : .uint16
        )
    }

    /// One layer/surface owns this stream; immutable indices remain shared.
    /// Allocate all slots once under the existing Scene resource budget.
    func makeVertexStream(
        mesh: SceneStaticModelMesh
    ) -> Result<SceneStaticModelVertexStream, SceneStaticModelVertexStream.Failure> {
        guard Self.hasExpectedVertexABI else { return .failure(.invalidVertexABI) }
        let (byteCount, overflow) = mesh.vertexCount.multipliedReportingOverflow(
            by: MemoryLayout<SceneStaticModelGPUVertex>.stride
        )
        guard !overflow, mesh.vertexCount > 0,
              mesh.vertexBuffer.length >= byteCount,
              mesh.vertexBuffer.device === device, mesh.indexBuffer.device === device else {
            return .failure(.invalidMesh)
        }
        var buffers: [MTLBuffer] = []
        for index in 0..<SceneStaticModelVertexStream.maximumSlots {
            guard let buffer = device.makeSceneBuffer(
                length: byteCount, options: .storageModeShared
            ) else { return .failure(.allocationFailed) }
            buffer.label = "Scene model vertex stream slot \(index)"
            buffers.append(buffer)
        }
        return .success(SceneStaticModelVertexStream(
            mesh: mesh, buffers: buffers, device: device
        ))
    }

    /// Encodes into the caller's current render pass. A singular/non-finite
    /// transform is rejected before bindings or render state are mutated.
    @discardableResult
    func draw(
        mesh: SceneStaticModelMesh,
        texture: MTLTexture,
        colorTextureIsPremultiplied: Bool,
        materialMap: SceneStaticModelMaterialMap? = nil,
        normalMap: SceneStaticModelNormalMap? = nil,
        gradient: SceneStaticModelGradient? = nil,
        pigment: SceneStaticModelPigment? = nil,
        modelMatrix: simd_float4x4,
        // The renderer carries this from the same current world transform
        // admitted before depth/shadow preparation; standalone draws derive it.
        normalMatrix preparedNormalMatrix: simd_float3x3? = nil,
        viewProjection: simd_float4x4,
        frontFacing: MTLWinding = .counterClockwise,
        cameraPosition: SIMD3<Float>,
        textureFrame: SceneTextureUVTransform,
        sampling: SceneTextureSampling,
        layerAlpha: Float,
        material: SceneStaticModelMaterial,
        materialColorIsOpaque: Bool = false,
        additiveRGB: Bool = false,
        lighting: SceneLightSnapshot,
        writesDepth: Bool,
        testsDepth: Bool = true,
        shadows: [SceneStaticModelShadow] = [],
        reflectionTexture: MTLTexture? = nil,
        frameEpoch: UInt64 = 0,
        commandBuffer: MTLCommandBuffer? = nil,
        rasterSampleCount: Int = 1,
        observeShadowBindings: ShadowBindingObserver? = nil,
        observeReflectionBinding: (() -> Void)? = nil,
        encoder: MTLRenderCommandEncoder
    ) -> Bool {
        guard Self.isFinite(modelMatrix),
              Self.isFinite(viewProjection),
              textureFrame.isFiniteAndNondegenerate,
              sampling.isResolvedForMaterialProgram,
              !sampling.usesClampBorderFallback,
              layerAlpha.isFinite,
              material.emissiveBrightness.isFinite,
              (!material.usesHDRBrightness || material.brightness.isFinite),
              material.color.x.isFinite,
              material.color.y.isFinite,
              material.color.z.isFinite,
              material.emissiveColor.x.isFinite,
              material.emissiveColor.y.isFinite,
              material.emissiveColor.z.isFinite,
              cameraPosition.x.isFinite,
              cameraPosition.y.isFinite,
              cameraPosition.z.isFinite,
              Self.isValid(material.viewTint),
              let normalMatrix = material.requiresSurfaceNormal
                ? (preparedNormalMatrix ?? Self.normalMatrix(for: modelMatrix))
                : matrix_identity_float3x3 else {
            return false
        }
        let reflection = reflectionTexture != nil && (material.surfaceProfile?.reflectivity ?? 0) > 0
            ? reflectionStates(additiveRGB: additiveRGB) : nil
        let colorState: MTLRenderPipelineState?
        let reflectiveState: MTLRenderPipelineState?
        if rasterSampleCount == 1 {
            colorState = additiveRGB ? additiveState : state
            reflectiveState = reflection?.single
        } else {
            guard rasterSampleCount == self.rasterSampleCount,
                  reflection?.single == nil || reflection?.multisample != nil else { return false }
            colorState = additiveRGB ? multisampleAdditiveState : multisampleState
            reflectiveState = reflection?.multisample
        }
        guard let colorState else { return false }
        let depthState: MTLDepthStencilState? = testsDepth
            ? (writesDepth ? writingDepthState : nonwritingDepthState)
            : (writesDepth ? writeOnlyDepthState : disabledDepthState)
        guard let depthState else { return false }
        let legacy = material.legacyLighting
        // Modern shadow indices and color uniforms use the same light order.
        let staticModelPoints = legacy == nil ? lighting.point.filter(\.illuminatesStaticModels)
            : Array(lighting.point.lazy.filter { !$0.illuminatesStaticModels }.prefix(SceneLightSnapshot.maximumLightCount))
        let acceptedShadows = (legacy == nil ? shadows : []).compactMap { value -> ShadowBinding? in
            guard value.frameEpoch == frameEpoch, value.commandBuffer === commandBuffer else { return nil }
            let index: Int?
            switch value.projection {
            case .directional:
                index = lighting.directional.firstIndex { $0.layerID == value.lightLayerID && $0.castsShadow }
            case .spot:
                index = lighting.spot.firstIndex { $0.layerID == value.lightLayerID && $0.castsShadow }
            case .point:
                index = staticModelPoints.firstIndex { $0.layerID == value.lightLayerID && $0.castsShadow }
            }
            return index.map { (value, $0) }
        }
        let maps = (0..<SceneLightSnapshot.maximumLightCount).map { index in
            acceptedShadows.indices.contains(index)
                ? SceneModelShadowUniforms(acceptedShadows[index].shadow, lightIndex: acceptedShadows[index].lightIndex)
                : SceneModelShadowUniforms()
        }
        let lightEnergyScale: Float = material.surfaceProfile == nil && legacy == nil
            ? Self.staticModelLightEnergyScale : 1
        let lights = Self.encodedLights(lighting.directional, energyScale: lightEnergyScale)
        let points = Self.encodedPoints(staticModelPoints, energyScale: lightEnergyScale)
        let spots = Self.encodedSpots(lighting.spot, energyScale: lightEnergyScale)
        let tubes = material.surfaceProfile == nil ? [] : lighting.tube
        let tube0 = Self.encodedTube(tubes, at: 0)
        let tube1 = Self.encodedTube(tubes, at: 1)
        let tube2 = Self.encodedTube(tubes, at: 2)
        let tube3 = Self.encodedTube(tubes, at: 3)
        let brightness = material.usesHDRBrightness
            ? max(material.brightness, 0)
            : 1
        let chroma = material.surfaceProfile?.kind == .chroma4
        let colorBrightness: Float = material.surfaceProfile == nil && legacy == nil ? brightness : 1
        let hdrEmissiveGain = material.usesHDRBrightness && material.surfaceProfile != nil
            && (material.receivesLighting || material.surfaceProfile?.reflectionEnabled == true)
        // Opaque material RGB is independent of its authored fragment alpha.
        // Project it into the existing PMA target using geometric coverage;
        // keep the layer fade separate from material/texture opacity.
        let coverage = materialColorIsOpaque ? layerAlpha : material.opacity * layerAlpha
        var uniforms = SceneStaticModelUniforms(
            modelMatrix: modelMatrix,
            viewProjectionMatrix: viewProjection,
            normalMatrix: normalMatrix,
            textureFrame0: textureFrame.uniform0,
            textureFrame1: textureFrame.uniform1,
            componentTextureFrame0: (materialMap?.textureFrame ?? textureFrame).uniform0,
            componentTextureFrame1: (materialMap?.textureFrame ?? textureFrame).uniform1,
            materialColorAndOpacity: SIMD4(
                max(material.color.x * colorBrightness, 0),
                max(material.color.y * colorBrightness, 0),
                max(material.color.z * colorBrightness, 0),
                min(max(coverage, 0), 1)
            ),
            emissiveColorAndBrightness: SIMD4(
                max(material.emissiveColor.x, 0),
                max(material.emissiveColor.y, 0),
                max(material.emissiveColor.z, 0),
                max(material.emissiveBrightness, 0)
            ),
            viewTintFrontAndExponent: SIMD4(
                material.viewTint?.front.x ?? 1,
                material.viewTint?.front.y ?? 1,
                material.viewTint?.front.z ?? 1,
                max(material.viewTint?.exponent ?? 1, 0.01)
            ),
            viewTintBackAndEnabled: SIMD4(
                material.viewTint?.back.x ?? 1,
                material.viewTint?.back.y ?? 1,
                material.viewTint?.back.z ?? 1,
                material.viewTint == nil ? 0 : 1
            ),
            cameraPosition: SIMD4(
                cameraPosition.x, cameraPosition.y, cameraPosition.z, brightness
            ),
            materialFlags: SIMD4(
                (!materialColorIsOpaque && material.textureAlphaIsOpacity ? 1 : 0)
                    | (colorTextureIsPremultiplied ? 2 : 0)
                    | (hdrEmissiveGain ? 4 : 0) | (legacy == nil ? 0 : 8),
                ((materialMap?.components ?? 0) << 2)
                    | (material.receivesLighting ? 0 : 2),
                normalMap?.encoding.rawValue ?? 0,
                material.textureAlphaIsTintMask ? 1 : 0
            ),
            lightCounts: SIMD4(
                UInt32(lighting.directional.count),
                UInt32(staticModelPoints.count),
                UInt32(lighting.spot.count),
                gradient.map { $0.replicatesRed ? 1 : 2 } ?? 0
            ),
            ambientColor: SIMD4(lighting.ambient, 0),
            skylightColor: SIMD4(lighting.skylight, 0),
            distanceFogColor: legacy == nil ? lighting.distanceFogColor : .zero,
            distanceFogRange: lighting.distanceFogRange,
            lightDirectionIntensity0: lights[0].directionIntensity,
            lightDirectionIntensity1: lights[1].directionIntensity,
            lightDirectionIntensity2: lights[2].directionIntensity,
            lightDirectionIntensity3: lights[3].directionIntensity,
            lightColor0: lights[0].color,
            lightColor1: lights[1].color,
            lightColor2: lights[2].color,
            lightColor3: lights[3].color,
            pointPositionRadius0: points[0].positionRadius,
            pointPositionRadius1: points[1].positionRadius,
            pointPositionRadius2: points[2].positionRadius,
            pointPositionRadius3: points[3].positionRadius,
            pointColorIntensity0: points[0].colorIntensity,
            pointColorIntensity1: points[1].colorIntensity,
            pointColorIntensity2: points[2].colorIntensity,
            pointColorIntensity3: points[3].colorIntensity,
            spotPositionRadius0: spots[0].positionRadius,
            spotPositionRadius1: spots[1].positionRadius,
            spotPositionRadius2: spots[2].positionRadius,
            spotPositionRadius3: spots[3].positionRadius,
            spotDirectionInnerCosine0: spots[0].directionInnerCosine,
            spotDirectionInnerCosine1: spots[1].directionInnerCosine,
            spotDirectionInnerCosine2: spots[2].directionInnerCosine,
            spotDirectionInnerCosine3: spots[3].directionInnerCosine,
            spotColorIntensity0: spots[0].colorIntensity,
            spotColorIntensity1: spots[1].colorIntensity,
            spotColorIntensity2: spots[2].colorIntensity,
            spotColorIntensity3: spots[3].colorIntensity,
            spotOuterCosines: SIMD4(
                spots[0].outerCosine,
                spots[1].outerCosine,
                spots[2].outerCosine,
                spots[3].outerCosine
            ),
            shadow0: maps[0], shadow1: maps[1], shadow2: maps[2], shadow3: maps[3],
            surfaceMaterial: material.surfaceProfile.map {
                SIMD4($0.metallic, $0.roughness, 1, $0.reflectivity)
            } ?? .zero,
            pointFalloffExponents: SIMD4(
                points[0].falloffExponent, points[1].falloffExponent,
                points[2].falloffExponent, points[3].falloffExponent
            ),
            normalTextureFrame0: normalMap?.textureFrame.uniform0 ?? .zero,
            normalTextureFrame1: SIMD4(normalMap?.textureFrame.uniform1.x ?? 0,
                normalMap?.textureFrame.uniform1.y ?? 0,
                normalMap != nil && simd_determinant(normalMatrix) < 0 ? -1 : 1, 0),
            gradientTextureFrame: gradient?.sampleLine ?? .zero,
            rimParameters: legacy.map { SIMD4($0.halfLambert, $0.rimStrength, $0.highlightExponent, $0.highlightStrength) }
                ?? SIMD4(material.surfaceProfile?.rimAmount ?? 0,
                material.surfaceProfile?.rimExponent ?? 4, 0, 0),
            specularTintAndColorMode: SIMD4(material.surfaceProfile?.specularTint ?? .init(repeating: 1),
                chroma ? 1 : 0),
            pigmentTextureFrame0: pigment.map {
                SIMD4($0.pixelFrame.origin.x, $0.pixelFrame.origin.y,
                    $0.pixelFrame.xAxis.x, $0.pixelFrame.xAxis.y)
            } ?? .zero,
            pigmentTextureFrame1: pigment.map {
                SIMD4($0.pixelFrame.yAxis.x, $0.pixelFrame.yAxis.y,
                    material.surfaceProfile?.pigmentAmount ?? 0,
                    Float(($0.replicatesRed ? 1 : 0)
                        | ($0.framePixels.x > 0 && $0.sampling.addressMode == .repeatWrap ? 2 : 0)))
            } ?? .zero,
            spotFalloffExponents: SIMD4(spots[0].falloffExponent, spots[1].falloffExponent,
                spots[2].falloffExponent, spots[3].falloffExponent),
            pigmentFramePixels: pigment?.framePixels ?? .zero,
            tube0: tube0.parameters, tube1: tube1.parameters,
            tube2: tube2.parameters, tube3: tube3.parameters,
            tubeFalloffExponents: SIMD4(tube0.exponent, tube1.exponent, tube2.exponent, tube3.exponent),
            tubeCount: UInt32(tubes.count),
            meshIndexElementSize: mesh.indexType == .uint32 ? 4 : 2
        )
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
        encoder.setRenderPipelineState(reflectiveState ?? colorState)
        encoder.setDepthStencilState(depthState)
        encoder.setFrontFacing(frontFacing)
        encoder.setCullMode(material.cullMode)
        defer {
            encoder.setCullMode(.none)
            encoder.setDepthStencilState(disabledDepthState)
        }
        encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setFragmentBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setFragmentBuffer(mesh.indexBuffer, offset: 0, index: 2)
        encoder.setVertexBytes(
            &uniforms,
            length: MemoryLayout<SceneStaticModelUniforms>.stride,
            index: 1
        )
        for index in 0..<SceneLightSnapshot.maximumLightCount {
            // Unused slots are never sampled. Reuse an already-pinned depth
            // binding when available; the no-shadow draw needs no allocation.
            let texture = acceptedShadows.indices.contains(index)
                ? acceptedShadows[index].shadow.texture : acceptedShadows.first?.shadow.texture
            encoder.setFragmentTexture(texture, index: 2 + index)
        }
        encoder.setFragmentTexture(texture, index: 0)
        // Keep the fixed Metal ABI bound even when this optional channel is
        // absent; the material flag prevents the placeholder from sampling.
        encoder.setFragmentTexture(materialMap?.texture ?? texture, index: 1)
        encoder.setFragmentTexture(normalMap?.texture ?? texture, index: 7)
        encoder.setFragmentTexture(gradient?.texture ?? texture, index: 8)
        encoder.setFragmentSamplerState(
            samplerStates.state(for: gradient?.sampling ?? sampling), index: 3)
        encoder.setFragmentTexture(pigment?.texture ?? texture, index: 9)
        encoder.setFragmentSamplerState(
            samplerStates.state(for: pigment?.sampling ?? sampling), index: 4)
        encoder.setFragmentSamplerState(
            samplerStates.state(for: normalMap?.sampling ?? sampling), index: 2)
        encoder.setFragmentSamplerState(
            samplerStates.state(for: sampling),
            index: 0
        )
        encoder.setFragmentSamplerState(
            samplerStates.state(for: materialMap?.sampling ?? sampling),
            index: 1
        )
        encoder.setFragmentBytes(
            &uniforms,
            length: MemoryLayout<SceneStaticModelUniforms>.stride,
            index: 1
        )
        if reflectiveState != nil {
            encoder.setFragmentTexture(reflectionTexture, index: 6)
            observeReflectionBinding?()
        }
        encoder.drawIndexedPrimitives(
            type: .triangle,
            indexCount: mesh.indexCount,
            indexType: mesh.indexType,
            indexBuffer: mesh.indexBuffer,
            indexBufferOffset: 0
        )
        #if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
                ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: true)
#endif
        if legacy == nil && material.receivesLighting {
            observeShadowBindings?(acceptedShadows.prefix(SceneLightSnapshot.maximumLightCount))
        }
        return true
    }

    @discardableResult
    func drawCameraDepth(
        mesh: SceneStaticModelMesh, modelToClip: simd_float4x4,
        frontFacing: MTLWinding, cullMode: MTLCullMode,
        testsDepth: Bool = true, encoder: MTLRenderCommandEncoder
    ) -> Bool {
        guard let cameraDepthState else { return false }
        let depthState: MTLDepthStencilState? = testsDepth ? writingDepthState : writeOnlyDepthState
        guard let depthState else { return false }
        var transform = modelToClip
        encoder.setRenderPipelineState(cameraDepthState)
        encoder.setDepthStencilState(depthState)
        encoder.setFrontFacing(frontFacing)
        encoder.setCullMode(cullMode)
        encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount,
            indexType: mesh.indexType, indexBuffer: mesh.indexBuffer, indexBufferOffset: 0)
#if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
        ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: true)
#endif
        return true
    }

    /// Uses the same validated mesh and alpha contract as the color draw.
    /// The frame owner supplies the light target and closes this encoder before reads.
    func drawShadow(
        mesh: SceneStaticModelMesh, texture: MTLTexture,
        textureFrame: SceneTextureUVTransform, sampling: SceneTextureSampling,
        modelMatrix: simd_float4x4, projection: SceneStaticModelShadowProjection,
        face: Int, viewport: MTLViewport,
        layerAlpha: Float, material: SceneStaticModelMaterial,
        encoder: MTLRenderCommandEncoder,
        frontFacing: MTLWinding = .counterClockwise
    ) -> Bool {
        let pipeline: MTLRenderPipelineState?
        var clip = matrix_identity_float4x4, light = matrix_identity_float4x4
        var positionRadius = SIMD4<Float>.zero, parameters = SIMD4<Float>.zero
        switch projection {
        case .directional(let value):
            pipeline = shadowState
            clip = value.worldToClip * modelMatrix
        case .spot(let value):
            pipeline = spotShadowState
            light = value.worldToLight
            positionRadius = SIMD4(value.position, value.radius)
            parameters.x = value.tanHalfAngle
        case .point(let value):
            pipeline = pointShadowState
            light = ScenePointShadowProjection.worldToFaces[face]
            positionRadius = SIMD4(value.position, value.radius)
            parameters.x = 1
        }
        guard let pipeline, let shadowDepthState,
              Self.isFinite(modelMatrix), Self.isFinite(clip),
              textureFrame.isFiniteAndNondegenerate, sampling.isResolvedForMaterialProgram,
              !sampling.usesClampBorderFallback, layerAlpha.isFinite,
              texture.device === device else { return false }
        var uniforms = SceneStaticModelShadowUniforms(
            modelToLightClip: clip, modelMatrix: modelMatrix, worldToLight: light,
            positionRadius: positionRadius, projectionParameters: parameters,
            viewport: SIMD4(Float(viewport.originX), Float(viewport.originY), Float(viewport.width), Float(viewport.height)),
            textureFrame0: textureFrame.uniform0, textureFrame1: textureFrame.uniform1,
            coverage: SIMD4(min(max(material.opacity * layerAlpha, 0), 1),
                            material.textureAlphaIsOpacity ? 1 : 0, 0, 0))
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(shadowDepthState)
        encoder.setFrontFacing(frontFacing)
        encoder.setCullMode(material.cullMode)
        encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<SceneStaticModelShadowUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SceneStaticModelShadowUniforms>.stride, index: 1)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(samplerStates.state(for: sampling), index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount,
            indexType: mesh.indexType, indexBuffer: mesh.indexBuffer, indexBufferOffset: 0)
        #if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
                ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: true)
#endif
        return true
    }

    static func normalMatrix(
        for modelMatrix: simd_float4x4
    ) -> simd_float3x3? {
        // The world entry checks the complete matrix once; normals consume
        // only its linear axes. Prepared frame draws retain this finite result.
        // Absolute determinant thresholds reject small, nonsingular authored
        // models (uniform scale 0.001 has determinant 1e-9). Compute in Double
        // so Float-scale products cannot underflow, then retain direction only:
        // the vertex shader normalizes the transformed normal independently.
        let linear = simd_double3x3(columns: (
            SIMD3<Double>(Double(modelMatrix.columns.0.x), Double(modelMatrix.columns.0.y), Double(modelMatrix.columns.0.z)),
            SIMD3<Double>(Double(modelMatrix.columns.1.x), Double(modelMatrix.columns.1.y), Double(modelMatrix.columns.1.z)),
            SIMD3<Double>(Double(modelMatrix.columns.2.x), Double(modelMatrix.columns.2.y), Double(modelMatrix.columns.2.z))
        ))
        let determinant = simd_determinant(linear)
        guard determinant.isFinite, determinant != 0 else { return nil }
        let inverseTranspose = simd_transpose(simd_inverse(linear))
        let magnitude = max(
            simd_reduce_max(abs(inverseTranspose.columns.0)),
            simd_reduce_max(abs(inverseTranspose.columns.1)),
            simd_reduce_max(abs(inverseTranspose.columns.2))
        )
        guard magnitude.isFinite, magnitude > 0 else { return nil }
        let result = simd_float3x3(columns: (
            SIMD3<Float>(inverseTranspose.columns.0 / magnitude),
            SIMD3<Float>(inverseTranspose.columns.1 / magnitude),
            SIMD3<Float>(inverseTranspose.columns.2 / magnitude)
        ))
        return isFinite(result) ? result : nil
    }

    private static func isValid(_ viewTint: SceneStaticModelViewTint?) -> Bool {
        guard let viewTint else { return true }
        return viewTint.front.x.isFinite && viewTint.front.y.isFinite
            && viewTint.front.z.isFinite && viewTint.back.x.isFinite
            && viewTint.back.y.isFinite && viewTint.back.z.isFinite
            && viewTint.exponent.isFinite && viewTint.exponent > 0
    }

    private static let hasExpectedVertexABI =
        MemoryLayout<SceneStaticModelGPUVertex>.stride == 48
        && MemoryLayout<SceneStaticModelGPUVertex>.offset(of: \.positionAndU) == 0
        && MemoryLayout<SceneStaticModelGPUVertex>.offset(of: \.normalAndV) == 16
        && MemoryLayout<SceneStaticModelGPUVertex>.offset(of: \.tangent) == 32

    /// Swift/MSL constant-buffer ABI. The paired Metal source compiles in the
    /// same test that executes this gate; host-side drift rejects pipeline
    /// preparation before any draw can be encoded.
    static let hasExpectedUniformABI =
        MemoryLayout<SceneStaticModelUniforms>.stride == 1728
        && MemoryLayout<SceneModelTubeUniforms>.stride == 48
        && MemoryLayout<SceneModelTubeUniforms>.offset(of: \.directionLength) == 16
        && MemoryLayout<SceneModelTubeUniforms>.offset(of: \.colorIntensity) == 32
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.tube0) == 1504
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.tube3) == 1648
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.tubeFalloffExponents) == 1696
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.tubeCount) == 1712
        && SceneModelShadowUniforms.hasExpectedABI
        && SceneStaticModelShadowUniforms.hasExpectedABI
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.shadow0) == 880
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.shadow3) == 1216
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.surfaceMaterial) == 1328
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pointFalloffExponents) == 1344
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.normalTextureFrame0) == 1360
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.normalTextureFrame1) == 1376
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.gradientTextureFrame) == 1392
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.rimParameters) == 1408
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.specularTintAndColorMode) == 1424
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pigmentTextureFrame0) == 1440
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pigmentTextureFrame1) == 1456
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotFalloffExponents) == 1472
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pigmentFramePixels) == 1488
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.modelMatrix) == 0
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.viewProjectionMatrix) == 64
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.normalMatrix) == 128
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.textureFrame0) == 176
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.materialFlags) == 320
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.lightCounts) == 336
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.ambientColor) == 352
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.skylightColor) == 368
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.lightDirectionIntensity0) == 416
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.lightDirectionIntensity3) == 464
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.lightColor0) == 480
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.lightColor3) == 528
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pointPositionRadius0) == 544
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pointPositionRadius3) == 592
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pointColorIntensity0) == 608
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.pointColorIntensity3) == 656
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotPositionRadius0) == 672
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotPositionRadius3) == 720
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotDirectionInnerCosine0) == 736
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotDirectionInnerCosine3) == 784
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotColorIntensity0) == 800
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotColorIntensity3) == 848
        && MemoryLayout<SceneStaticModelUniforms>.offset(of: \.spotOuterCosines) == 864

    /// Preserve legacy diffuse units for materials without an admitted surface
    /// profile. Admitted generic4 model lights upload raw intensity; the shared
    /// surface response supplies its one normalization factor.
    static let staticModelLightEnergyScale: Float = 0.30

    private static func encodedLights(
        _ lights: [SceneLightSnapshot.Directional], energyScale: Float
    ) -> [(directionIntensity: SIMD4<Float>, color: SIMD4<Float>)] {
        (0..<SceneLightSnapshot.maximumLightCount).map { index in
            guard lights.indices.contains(index) else {
                return (.zero, .zero)
            }
            let light = lights[index]
            return (
                SIMD4(light.directionTowardLight, max(light.intensity, 0) * energyScale),
                SIMD4(light.color, 0)
            )
        }
    }

    private static func encodedSpots(
        _ lights: [SceneLightSnapshot.Spot], energyScale: Float
    ) -> [(
        positionRadius: SIMD4<Float>,
        directionInnerCosine: SIMD4<Float>,
        colorIntensity: SIMD4<Float>,
        outerCosine: Float,
        falloffExponent: Float
    )] {
        (0..<SceneLightSnapshot.maximumLightCount).map { index in
            guard lights.indices.contains(index) else {
                return (.zero, .zero, .zero, 0, 2)
            }
            let light = lights[index]
            return (
                SIMD4(light.position, light.radius),
                SIMD4(light.directionFromLight, light.innerConeCosine),
                SIMD4(light.color, light.intensity * energyScale),
                light.outerConeCosine,
                light.falloffExponent
            )
        }
    }

    private static func encodedPoints(
        _ lights: [SceneLightSnapshot.Point], energyScale: Float
    ) -> [(
        positionRadius: SIMD4<Float>,
        colorIntensity: SIMD4<Float>,
        falloffExponent: Float
    )] {
        (0..<SceneLightSnapshot.maximumLightCount).map { index in
            guard lights.indices.contains(index) else {
                return (.zero, .zero, 2)
            }
            let light = lights[index]
            return (
                SIMD4(light.position, light.radius),
                SIMD4(light.color, light.intensity * energyScale),
                light.falloffExponent
            )
        }
    }

    private static func encodedTube(
        _ lights: [SceneLightSnapshot.Tube], at index: Int
    ) -> (parameters: SceneModelTubeUniforms, exponent: Float) {
        guard lights.indices.contains(index) else {
            return (SceneModelTubeUniforms(positionRadius: .zero,
                directionLength: .zero, colorIntensity: .zero), 2)
        }
        let light = lights[index]
        return (SceneModelTubeUniforms(
            positionRadius: SIMD4(light.position, light.radius),
            directionLength: SIMD4(light.direction, light.length),
            colorIntensity: SIMD4(light.color, light.intensity)
        ), light.falloffExponent)
    }

    static func isFinite(_ matrix: simd_float4x4) -> Bool {
        matrix.columns.0.x.isFinite && matrix.columns.0.y.isFinite
            && matrix.columns.0.z.isFinite && matrix.columns.0.w.isFinite
            && matrix.columns.1.x.isFinite && matrix.columns.1.y.isFinite
            && matrix.columns.1.z.isFinite && matrix.columns.1.w.isFinite
            && matrix.columns.2.x.isFinite && matrix.columns.2.y.isFinite
            && matrix.columns.2.z.isFinite && matrix.columns.2.w.isFinite
            && matrix.columns.3.x.isFinite && matrix.columns.3.y.isFinite
            && matrix.columns.3.z.isFinite && matrix.columns.3.w.isFinite
    }

    private static func isFinite(_ matrix: simd_float3x3) -> Bool {
        matrix.columns.0.x.isFinite && matrix.columns.0.y.isFinite
            && matrix.columns.0.z.isFinite && matrix.columns.1.x.isFinite
            && matrix.columns.1.y.isFinite && matrix.columns.1.z.isFinite
            && matrix.columns.2.x.isFinite && matrix.columns.2.y.isFinite
            && matrix.columns.2.z.isFinite
    }

}

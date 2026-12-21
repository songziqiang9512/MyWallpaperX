import Foundation
import simd

nonisolated enum SceneResolvedMaterialUniformEncoder {
    typealias Program = SceneResolvedMaterialProgram

    nonisolated enum HostResolution: Equatable {
        case encoded(Data)
        case inputUnavailable
        case invalid
    }

    static func encodeHost(
        _ host: Program.HostUniform,
        type: SceneAuthoredShaderValueType,
        inputs: SceneAuthoredShaderUniformInputs,
        slots: [Program.TextureSlot?]
    ) -> Data? {
        guard case let .encoded(value) = resolveHost(
            host, type: type, inputs: inputs, slots: slots
        ) else { return nil }
        return value
    }

    /// Only the new optional ordinary-effect inputs can be unavailable.
    /// ABI errors and failures of established required hosts remain invalid.
    static func resolveHost(
        _ host: Program.HostUniform,
        type: SceneAuthoredShaderValueType,
        inputs: SceneAuthoredShaderUniformInputs,
        slots: [Program.TextureSlot?]
    ) -> HostResolution {
        let value: Data?
        switch host {
        case .effectModelMatrix:
            guard type == .float4x4 else { return .invalid }
            guard let model = inputs.effectUnitModelMatrix,
                  let world = inputs.lighting.worldFromRenderWorld else {
                return .inputUnavailable
            }
            let size = inputs.vertexInputSize ?? inputs.renderSize
            guard valid(size) else { return .invalid }
            let width = Float(size.width)
            let height = Float(size.height)
            guard width.isFinite, height.isFinite, width > 0, height > 0 else {
                return .invalid
            }
            let pixelsToUnit = simd_float4x4(diagonal: SIMD4(
                1 / width, 1 / height, 1, 1
            ))
            value = encodeMatrix(world * model * pixelsToUnit, type: type)
        case .lightsPosition:
            guard type == .float3 else { return .invalid }
            guard let values = inputs.lighting.positions else { return .inputUnavailable }
            guard values.count == 4 else { return .invalid }
            value = encodeVectorArray(values.map {
                [Double($0.x), Double($0.y), Double($0.z)]
            }, type: type)
        case .lightsColorPremultiplied:
            guard type == .float4 else { return .invalid }
            guard let values = inputs.lighting.colorsPremultiplied else {
                return .inputUnavailable
            }
            guard values.count == 3 else { return .invalid }
            value = encodeVectorArray(values.map {
                [Double($0.x), Double($0.y), Double($0.z), Double($0.w)]
            }, type: type)
        case .sourceDrawColor4:
            guard type == .float4 else { return .invalid }
            guard let color = inputs.sourceDrawColor4 else { return .inputUnavailable }
            value = encodeComponents([Double(color.x), Double(color.y), Double(color.z), Double(color.w)], as: type)
        case .sourceModel, .sourceNormalModel, .sourceViewProjection, .sourceEyePosition,
             .sourceModelViewProjection, .sourceModelViewProjectionInverse, .sourceRasterProjection:
            guard let transforms = inputs.sourceTransforms else { return .inputUnavailable }
            value = switch host {
            case .sourceModel: encodeMatrix(transforms.model, type: type)
            case .sourceViewProjection: encodeMatrix(transforms.viewProjection, type: type)
            case .sourceModelViewProjection: encodeMatrix(transforms.modelViewProjection, type: type)
            case .sourceModelViewProjectionInverse: encodeMatrix(transforms.modelViewProjection.inverse, type: type)
            case .sourceRasterProjection: encodeMatrix(transforms.rasterProjection, type: type)
            case .sourceEyePosition:
                type == .float3 ? encodeComponents([transforms.eyePosition.x, transforms.eyePosition.y,
                    transforms.eyePosition.z].map(Double.init), as: type) : nil
            case .sourceNormalModel:
                type == .float3x3 ? encodeComponents([
                    transforms.normalModel.columns.0.x, transforms.normalModel.columns.0.y, transforms.normalModel.columns.0.z,
                    transforms.normalModel.columns.1.x, transforms.normalModel.columns.1.y, transforms.normalModel.columns.1.z,
                    transforms.normalModel.columns.2.x, transforms.normalModel.columns.2.y, transforms.normalModel.columns.2.z,
                ].map(Double.init), as: type) : nil
            default: nil
            }
        case .lightAmbientColor:
            guard type == .float3 else { return .invalid }
            guard let ambient = inputs.lighting.ambient else { return .inputUnavailable }
            value = encodeComponents(
                [Double(ambient.x), Double(ambient.y), Double(ambient.z)], as: type
            )
        case let .sourceDirectLight(field):
            let lighting = inputs.lighting.directLights
            let bytes = switch field {
            case .pointColor: lighting.pointColor
            case .pointOrigin: lighting.pointOrigin
            case .spotColor: lighting.spotColor
            case .spotOrigin: lighting.spotOrigin
            case .spotDirection: lighting.spotDirection
            }
            return bytes.isEmpty ? .inputUnavailable : .encoded(bytes)
        default:
            value = encodeRequiredHost(host, type: type, inputs: inputs, slots: slots)
        }
        guard let value else { return .invalid }
        return .encoded(value)
    }

    private static func encodeRequiredHost(
        _ host: Program.HostUniform,
        type: SceneAuthoredShaderValueType,
        inputs: SceneAuthoredShaderUniformInputs,
        slots: [Program.TextureSlot?]
    ) -> Data? {
        switch host {
        case .effectDrawAlpha:
            guard type == .float else { return nil }
            return encodeScalar(inputs.effectDrawAlpha, type: type)
        case .effectDrawColor, .effectDrawColor4:
            guard type == (host == .effectDrawColor ? .float3 : .float4) else { return nil }
            let color = inputs.effectDrawColor
            var components = [Double(color.x), Double(color.y), Double(color.z)]
            if host == .effectDrawColor4 { components.append(Double(inputs.effectDrawAlpha)) }
            return encodeComponents(components, as: type)
        case .textureReductionScale:
            guard type == .float else { return nil }
            // The current host has no global texture-quality reduction. Local
            // resource caps, padding and authored FBO scales do not define it.
            return encodeScalar(1, type: type)
        case .premultipliedColorInputMask:
            guard type == .uint, SceneResolvedMaterialTemplate.slotCounts.contains(slots.count) else { return nil }
            // The shader color boundary uses two eight-bit fields. Extra samplers are data inputs.
            let mask = slots.prefix(8).enumerated().reduce(UInt32(0)) { mask, entry in
                switch entry.element?.resource.publication.candidate.content {
                case .color(.resolved(.premultipliedAlpha)):
                    return mask | (UInt32(1) << UInt32(entry.offset))
                case .color(.resolved(.independentAlphaSignal)):
                    return mask | (UInt32(1) << UInt32(8 + entry.offset))
                default: return mask
                }
            }
            return packed([mask], byteSize: 4)
        case .renderSize:
            return encodeSize(inputs.vertexInputSize ?? inputs.renderSize, type: type)
        case .vertexCoordinates01, .vertexCoordinates23:
            guard type == .float4 else { return nil }
            let coordinates = host == .vertexCoordinates01
                ? inputs.vertexCoordinates.packed01 : inputs.vertexCoordinates.packed23
            return encodeComponents([Double(coordinates.x), Double(coordinates.y),
                                     Double(coordinates.z), Double(coordinates.w)], as: type)
        case .modelViewProjection:
            return encodeMatrix(inputs.modelViewProjection, type: type)
        case .modelViewProjectionInverse:
            return encodeMatrix(inputs.modelViewProjection.inverse, type: type)
        case .layerModelMatrix:
            return encodeMatrix(inputs.layerModelMatrix, type: type)
        case .effectModelMatrix, .lightsPosition,
             .lightsColorPremultiplied, .lightAmbientColor, .sourceDirectLight, .sourceDrawColor4,
             .sourceModel, .sourceNormalModel, .sourceViewProjection, .sourceEyePosition,
             .sourceModelViewProjection, .sourceModelViewProjectionInverse, .sourceRasterProjection:
            // Optional ordinary inputs are resolved by the typed entry point.
            return nil
        case .effectModelViewProjection:
            let size = inputs.vertexInputSize ?? inputs.renderSize
            guard valid(size) else { return nil }
            let targetPixelsToLayer = simd_float4x4(diagonal: SIMD4(
                1 / Float(size.width),
                1 / Float(size.height),
                1,
                1
            ))
            return encodeMatrix(
                inputs.effectOutputModelViewProjection * targetPixelsToLayer,
                type: type
            )
        case .effectTextureProjectionMatrix:
            return encodeMatrix(
                inputs.effectTextureProjectionMatrixInverse.inverse,
                type: type
            )
        case .effectTextureProjectionMatrixInverse:
            return encodeMatrix(
                inputs.effectTextureProjectionMatrixInverse,
                type: type
            )
        case .time:
            return encodeScalar(inputs.sceneTime, type: type)
        case .dayTime:
            guard (0 ... 1).contains(inputs.dayTime) else { return nil }
            return encodeScalar(inputs.dayTime, type: type)
        case .frameTime:
            guard inputs.frameTime >= 0 else { return nil }
            return encodeScalar(inputs.frameTime, type: type)
        case .pointerPosition:
            return encodePointer(inputs.pointerCurrentNDC, type: type)
        case .pointerPositionLast:
            return encodePointer(inputs.pointerPreviousNDC, type: type)
        case .pointerState:
            return encodeComponents(
                [0, 0, inputs.pointerPrimaryButtonDown ? 1 : 0, 0],
                as: type
            )
        case .parallaxPosition:
            guard type == .float2 else { return nil }
            // Parallax uses centered Y-up coordinates with mouse influence
            // already applied. Pointer uniforms instead use top-left UV.
            return encodeComponents([
                Double(inputs.parallaxPositionNDC.x * 0.5 + 0.5),
                Double(inputs.parallaxPositionNDC.y * 0.5 + 0.5),
            ], as: type)
        case .screen:
            guard type == .float3, valid(inputs.screenSize) else { return nil }
            let width = Double(inputs.screenSize.width)
            let height = Double(inputs.screenSize.height)
            return encodeComponents([width, height, width / height], as: type)
        case let .texelSize(scaleBits):
            guard type == .float2, valid(inputs.screenSize) else { return nil }
            let scale = Double(bitPattern: scaleBits)
            return encodeComponents([
                scale / Double(inputs.screenSize.width),
                scale / Double(inputs.screenSize.height),
            ], as: type)
        case let .textureResolution(slot):
            guard type == .float4,
                  slots.indices.contains(slot),
                  let candidate = slots[slot]?.resource.publication.candidate else {
                return nil
            }
            return encodeComponents([
                candidate.physicalSize.width,
                candidate.physicalSize.height,
                candidate.mappedSize.width,
                candidate.mappedSize.height,
            ].map(Double.init), as: type)
        case let .textureMipLevelCount(slot):
            guard slots.indices.contains(slot), let texture = slots[slot]?.resource.publication.candidate.texture else {
                return nil
            }
            return encodeScalar(Float(texture.mipmapLevelCount), type: type)
        case let .textureRotation(slot):
            guard type == .float4,
                  slots.indices.contains(slot),
                  let candidate = slots[slot]?.resource.publication.candidate else {
                return nil
            }
            let transform = candidate.uvTransform
            return encodeComponents(candidate.isSpriteSheet ? [
                Double(transform.xAxis.x), Double(transform.xAxis.y),
                Double(transform.yAxis.x), Double(transform.yAxis.y),
            ] : [0, 0, 0, 0], as: type)
        case let .textureTranslation(slot):
            guard type == .float2,
                  slots.indices.contains(slot),
                  let candidate = slots[slot]?.resource.publication.candidate else {
                return nil
            }
            return encodeComponents(candidate.isSpriteSheet ? [
                Double(candidate.uvTransform.origin.x),
                Double(candidate.uvTransform.origin.y),
            ] : [0, 0], as: type)
        case let .audioSpectrumLeft(count):
            return encodeSpectrum(
                inputs.audioSpectrum,
                left: true,
                count: count,
                type: type
            )
        case let .audioSpectrumRight(count):
            return encodeSpectrum(
                inputs.audioSpectrum,
                left: false,
                count: count,
                type: type
            )
        }
    }

    static func encode(
        _ value: SceneResolvedMaterialTemplate.StaticUniformValue,
        as type: SceneAuthoredShaderValueType
    ) -> Data? {
        encodeComponents(
            value.componentBitPatterns.map { Double(bitPattern: $0) },
            as: type
        )
    }

    static func encode(
        _ value: SceneDynamicValue,
        as type: SceneAuthoredShaderValueType
    ) -> Data? {
        let components: [Double]
        switch value {
        case let .scalar(x): components = [x]
        case let .vector2(x, y): components = [x, y]
        case let .vector3(x, y, z): components = [x, y, z]
        case let .vector4(x, y, z, w): components = [x, y, z, w]
        case .bool, .string: return nil
        }
        return encodeComponents(components, as: type)
    }

    static func acceptsDynamicType(
        _ type: SceneDynamicValueType, field: SceneAuthoredShaderUniformLayout.Field
    ) -> Bool {
        guard field.arrayCount == nil else { return false }
        return switch (type, field.type) {
        case (.scalar, .float), (.vector2, .float2), (.vector3, .float3), (.vector4, .float4): true
        default: false
        }
    }

    static func encodeComponents(
        _ components: [Double],
        as type: SceneAuthoredShaderValueType
    ) -> Data? {
        guard components.count == componentCount(type),
              components.allSatisfy(\.isFinite) else { return nil }
        switch type {
        case .bool:
            return nil
        case .int, .int2, .int3, .int4:
            guard components.allSatisfy({
                $0.rounded(.towardZero) == $0
                    && $0 >= Double(Int32.min) && $0 <= Double(Int32.max)
            }) else { return nil }
            return packed(components.map { Int32($0) }, byteSize: type.byteSize)
        case .uint, .uint2, .uint3, .uint4:
            guard components.allSatisfy({
                $0.rounded(.towardZero) == $0
                    && $0 >= 0 && $0 <= Double(UInt32.max)
            }) else { return nil }
            return packed(components.map { UInt32($0) }, byteSize: type.byteSize)
        case .float, .float2, .float3, .float4, .float2x2, .float4x4:
            let values = components.map(Float.init)
            guard values.allSatisfy(\.isFinite) else { return nil }
            return packed(values, byteSize: type.byteSize)
        case .float3x3:
            let values = components.map(Float.init)
            guard values.allSatisfy(\.isFinite) else { return nil }
            return packed([
                SIMD4(values[0], values[1], values[2], 0),
                SIMD4(values[3], values[4], values[5], 0),
                SIMD4(values[6], values[7], values[8], 0),
            ], byteSize: type.byteSize)
        }
    }

    private static func encodeSize(
        _ size: CGSize,
        type: SceneAuthoredShaderValueType
    ) -> Data? {
        guard type == .float2, valid(size) else { return nil }
        let extent = SIMD2<Float>(Float(size.width), Float(size.height))
        guard extent.x.isFinite, extent.y.isFinite else { return nil }
        return withUnsafeBytes(of: extent) { Data($0) }
    }

    private static func encodeMatrix(
        _ matrix: simd_float4x4,
        type: SceneAuthoredShaderValueType
    ) -> Data? {
        guard type == .float4x4 else { return nil }
        let columns = matrix.columns
        guard isFinite(columns.0), isFinite(columns.1),
              isFinite(columns.2), isFinite(columns.3) else { return nil }
        return withUnsafeTemporaryAllocation(of: SIMD4<Float>.self, capacity: 4) { scratch in
            scratch.initializeElement(at: 0, to: columns.0)
            scratch.initializeElement(at: 1, to: columns.1)
            scratch.initializeElement(at: 2, to: columns.2)
            scratch.initializeElement(at: 3, to: columns.3)
            return Data(UnsafeRawBufferPointer(scratch))
        }
    }

    private static func isFinite(_ value: SIMD4<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite && value.w.isFinite
    }

    private static func encodeScalar(
        _ value: Float,
        type: SceneAuthoredShaderValueType
    ) -> Data? {
        guard type == .float, value.isFinite else { return nil }
        return withUnsafeBytes(of: value) { Data($0) }
    }

    private static func encodePointer(
        _ value: SIMD2<Float>,
        type: SceneAuthoredShaderValueType
    ) -> Data? {
        guard type == .float2, value.x.isFinite, value.y.isFinite else { return nil }
        let coordinates = SIMD2<Float>(
            (min(1, max(-1, value.x)) + 1) * 0.5,
            (1 - min(1, max(-1, value.y))) * 0.5
        )
        return withUnsafeBytes(of: coordinates) { Data($0) }
    }

    private static func encodeSpectrum(
        _ inputs: SceneAuthoredShaderAudioSpectrumInputs,
        left: Bool,
        count: Int,
        type: SceneAuthoredShaderValueType
    ) -> Data? {
        guard type == .float else { return nil }
        let low = left ? inputs.left16 : inputs.right16
        let medium = left ? inputs.left32 : inputs.right32
        let extended = left ? inputs.left64 : inputs.right64
        let values: [Float]
        switch count {
        case 16: values = low
        case 32: values = medium
        case 64: values = extended
        default: return nil
        }
        guard values.count == count, values.allSatisfy(\.isFinite) else { return nil }
        return packed(values, byteSize: type.byteSize * count)
    }

    private static func encodeVectorArray(
        _ vectors: [[Double]], type: SceneAuthoredShaderValueType
    ) -> Data? {
        var data = Data()
        for vector in vectors {
            guard let encoded = encodeComponents(vector, as: type) else { return nil }
            data.append(encoded)
        }
        return data
    }

    private static func valid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private static func packed<T>(_ values: [T], byteSize: Int) -> Data? {
        values.withUnsafeBytes { source in
            guard source.count <= byteSize else { return nil }
            var data = Data(source)
            if source.count < byteSize { data.count = byteSize }
            return data
        }
    }

    private static func componentCount(_ type: SceneAuthoredShaderValueType) -> Int {
        switch type {
        case .bool, .int, .uint, .float: 1
        case .int2, .uint2, .float2: 2
        case .int3, .uint3, .float3: 3
        case .int4, .uint4, .float4, .float2x2: 4
        case .float3x3: 9
        case .float4x4: 16
        }
    }
}

import Foundation

nonisolated struct SceneScriptModelGeometry: Equatable, Sendable {
    nonisolated struct Stream: Equatable, Sendable {
        let revision: UInt64
        let bytes: Data
    }

    let identity: UInt64
    let vertexStride: Int
    let materialIndex: Int
    var vertices: Stream?
    var indices: Stream?

    init(identity: UInt64, vertexStride: Int = 28, materialIndex: Int = 0, vertices: Stream? = nil, indices: Stream? = nil) {
        self.identity = identity
        self.vertexStride = vertexStride
        self.materialIndex = materialIndex
        self.vertices = vertices
        self.indices = indices
    }

    func merging(with newer: Self?) -> Self {
        guard let newer else { return self }
        return Self(identity: identity, vertexStride: vertexStride, materialIndex: materialIndex, vertices: newer.vertices ?? vertices,
                    indices: newer.indices ?? indices)
    }
}

nonisolated extension SceneScriptModelGeometry {
    init(copying streams: MWXSceneQuickJSModelStreams) {
        self.init(identity: streams.identity, vertexStride: Int(streams.vertex_stride),
            materialIndex: Int(streams.material_index),
            vertices: streams.vertices.map { .init(revision: streams.vertex_revision,
                bytes: Data(bytes: $0, count: streams.vertex_bytes)) },
            indices: streams.indices.map { .init(revision: streams.index_revision,
                bytes: Data(bytes: $0, count: streams.index_bytes)) })
    }
}

extension MWXSceneQuickJSParticleValues: Equatable {
    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.alpha == rhs.alpha && lhs.rate == rhs.rate && lhs.count == rhs.count &&
        lhs.size == rhs.size && lhs.speed == rhs.speed && lhs.lifetime == rhs.lifetime &&
        lhs.brightness == rhs.brightness && lhs.colorn == rhs.colorn &&
        (0..<8).allSatisfy { lhs[point: $0] == rhs[point: $0] }
    }

    nonisolated subscript(point index: Int) -> SIMD3<Double> {
        get {
            withUnsafeBytes(of: points) { bytes in
                let p = bytes.bindMemory(to: Double.self)
                return .init(p[3 * index], p[3 * index + 1], p[3 * index + 2])
            }
        }
        set {
            withUnsafeMutableBytes(of: &points) { bytes in
                let p = bytes.bindMemory(to: Double.self)
                for axis in 0..<3 { p[3 * index + axis] = newValue[axis] }
            }
        }
    }
}

nonisolated struct SceneScriptLayerMutation: Equatable, Sendable {
    static let imageAlignmentNames = ["", "center", "top", "topright", "right",
                                      "bottomright", "bottom", "bottomleft", "left", "topleft"]

    static func imageAlignmentCode(for name: String) -> UInt32 {
        UInt32(imageAlignmentNames.dropFirst().firstIndex(of: name) ?? 1)
    }

    static let maximumTextUTF8Bytes = 4_096

    /// Dynamic layer text crosses a length-delimited, NUL-terminated C ABI.
    static func acceptsDynamicText(_ text: String) -> Bool {
        text.utf8.count <= maximumTextUTF8Bytes && !text.utf8.contains(0)
    }

    nonisolated enum Kind: Equatable, Sendable { case upsert, destroy, modelUpdate }

    nonisolated struct Fields: OptionSet, Equatable, Sendable {
        let rawValue: UInt32

        static let origin = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ORIGIN.rawValue
        ))
        static let scale = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_SCALE.rawValue
        ))
        static let angles = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ANGLES.rawValue
        ))
        static let visibility = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_VISIBILITY.rawValue
        ))
        static let solid = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_SOLID.rawValue))
        static let text = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_TEXT.rawValue
        ))
        static let font = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_FONT.rawValue
        ))
        static let pointSize = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_POINT_SIZE.rawValue
        ))
        static let created = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_CREATED.rawValue))
        static let effectProperty = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_EFFECT_PROPERTY.rawValue))
        static let effectVisibility = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_EFFECT_VISIBILITY.rawValue))

        static let perspective = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PERSPECTIVE.rawValue))

        static let particlePoints = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_POINTS.rawValue))
        static func point(_ index: Int) -> Self { Self(rawValue: 1 << (24 + index)) }
        static let particleAlpha = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA.rawValue))
        static let particleRate = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE.rawValue))
        static let particleCount = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COUNT.rawValue))
        static let particleSize = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE.rawValue))
        static let particleSpeed = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SPEED.rawValue))
        static let particleLifetime = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_LIFETIME.rawValue))
        static let particleBrightness = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_BRIGHTNESS.rawValue))
        static let particleColorn = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COLORN.rawValue))
        static let particleInstance = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_INSTANCE.rawValue))

        static let imageAlignment = Self(rawValue: UInt32(
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_IMAGE_ALIGNMENT.rawValue
        ))

        static let volume = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_VOLUME.rawValue))

        static let authoredFields: Self = [
            .origin, .scale, .angles, .visibility, .solid, .text, .font, .pointSize, .alpha, .color, .effectVisibility, .effectProperty, .particleInstance, .perspective, .volume, .imageAlignment,
        ]
        static let alpha = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ALPHA.rawValue))
        static let color = Self(rawValue: UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_COLOR.rawValue))
    }

    let kind: Kind
    let isDynamic: Bool
    var fields: Fields
    var isNewborn: Bool { fields.contains(.created) }
    let layerID: Int
    let orderIndex: Int
    let visible: Bool
    let solid: Bool
    let perspective: Bool?
    let imageAlignment: String?
    let size: SIMD2<Double>?
    let alpha: Double
    let particle: MWXSceneQuickJSParticleValues
    let volume: Double
    let origin: SIMD3<Double>
    let scale: SIMD3<Double>
    let angles: SIMD3<Double>
    let color: SIMD3<Double>
    let pointSize: Double
    let text: String
    let font: String
    let assetPath: String?
    let ownerTarget: SceneDynamicTarget?
    nonisolated struct EffectProperty: Hashable, Sendable {
        let index: Int
        let name: String
    }
    let effectProperties: [EffectProperty: Double]
    let effectVisibilities: [Int: Bool]
    /// Identity of an admitted wrapper in the domain's prepared catalog.
    /// Zero denotes the existing literal-String dynamic layer path.
    let textTemplateIdentity: UInt64
    var modelGeometry: SceneScriptModelGeometry?
    var modelUpdateIdentity: UInt64? { kind == .modelUpdate ? modelGeometry?.identity : nil }

    static func modelUpdate(_ geometry: SceneScriptModelGeometry, owner: SceneDynamicTarget) -> Self {
        .init(kind: .modelUpdate, isDynamic: true, fields: [], layerID: 0, orderIndex: 0,
              visible: false, alpha: 0, origin: .zero, scale: .zero, angles: .zero, color: .zero,
              pointSize: 0, text: "", font: "", assetPath: nil, ownerTarget: owner, modelGeometry: geometry)
    }

    init(
        kind: Kind,
        isDynamic: Bool,
        fields: Fields,
        layerID: Int,
        orderIndex: Int,
        visible: Bool,
        alpha: Double,
        origin: SIMD3<Double>,
        scale: SIMD3<Double>,
        angles: SIMD3<Double>,
        color: SIMD3<Double>,
        pointSize: Double,
        text: String,
        font: String,
        assetPath: String?,
        ownerTarget: SceneDynamicTarget? = nil,
        effectVisibilities: [Int: Bool] = [:],
        effectProperties: [EffectProperty: Double] = [:],
        solid: Bool = true,
        particle: MWXSceneQuickJSParticleValues = .init(
            alpha: 1, rate: 1, count: 1, size: 1, speed: 1, lifetime: 1, brightness: 1, colorn: (1, 1, 1), points: MWXSceneQuickJSParticleValues().points),
        volume: Double = 0,
        perspective: Bool? = nil,
        imageAlignment: String? = nil,
        size: SIMD2<Double>? = nil,
        textTemplateIdentity: UInt64 = 0,
        modelGeometry: SceneScriptModelGeometry? = nil
    ) {
        self.kind = kind
        self.isDynamic = isDynamic
        self.fields = fields
        self.layerID = layerID
        self.orderIndex = orderIndex
        self.solid = solid
        self.perspective = perspective
        self.imageAlignment = imageAlignment
        self.size = size
        self.visible = visible
        self.alpha = alpha
        self.particle = particle
        self.volume = volume
        self.origin = origin
        self.scale = scale
        self.angles = angles
        self.color = color
        self.pointSize = pointSize
        self.text = text
        self.font = font
        self.assetPath = assetPath
        self.ownerTarget = ownerTarget
        self.effectVisibilities = effectVisibilities
        self.effectProperties = effectProperties
        self.textTemplateIdentity = textTemplateIdentity
        self.modelGeometry = modelGeometry
    }

    func owned(by target: SceneDynamicTarget) -> Self {
        .init(
            kind: kind, isDynamic: isDynamic, fields: fields,
            layerID: layerID, orderIndex: orderIndex, visible: visible,
            alpha: alpha, origin: origin, scale: scale, angles: angles,
            color: color, pointSize: pointSize, text: text, font: font,
            assetPath: assetPath, ownerTarget: target, effectVisibilities: effectVisibilities,
            effectProperties: effectProperties, solid: solid,
            particle: particle,
            volume: volume, perspective: perspective, imageAlignment: imageAlignment, size: size, textTemplateIdentity: textTemplateIdentity, modelGeometry: modelGeometry
        )
    }

    func resolvingAssetPath(to resolved: String) -> Self {
        .init(
            kind: kind, isDynamic: isDynamic, fields: fields,
            layerID: layerID, orderIndex: orderIndex, visible: visible,
            alpha: alpha, origin: origin, scale: scale, angles: angles,
            color: color, pointSize: pointSize, text: text, font: font,
            assetPath: resolved, ownerTarget: ownerTarget, effectVisibilities: effectVisibilities,
            effectProperties: effectProperties, solid: solid,
            particle: particle,
            volume: volume, perspective: perspective, imageAlignment: imageAlignment, size: size, textTemplateIdentity: textTemplateIdentity, modelGeometry: modelGeometry
        )
    }

    func selectingAuthoredFields(_ selected: Fields) -> Self {
        .init(
            kind: kind, isDynamic: isDynamic, fields: selected,
            layerID: layerID, orderIndex: orderIndex, visible: visible,
            alpha: alpha, origin: origin, scale: scale, angles: angles,
            color: color, pointSize: pointSize, text: text, font: font,
            assetPath: assetPath, ownerTarget: ownerTarget,
            effectVisibilities: selected.contains(.effectVisibility) ? effectVisibilities : [:],
            effectProperties: selected.contains(.effectProperty) ? effectProperties : [:], solid: solid,
            particle: particle,
            volume: volume, perspective: perspective, imageAlignment: imageAlignment, size: size, textTemplateIdentity: textTemplateIdentity, modelGeometry: modelGeometry
        )
    }

    /// Coalesces repeated writes emitted by init/events/update for one owner.
    /// Dynamic upserts carry a complete current record, while authored writes
    /// retain untouched fields from the earlier mutation.
    static func coalescing(_ mutations: [Self]) -> [Self] {
        guard mutations.count > 1 else { return mutations }
        var indices: [Int: Int] = [:]
        var modelIndices: [UInt64: Int] = [:]
        var output: [Self] = []
        output.reserveCapacity(mutations.count)
        for mutation in mutations {
            if let identity = mutation.modelUpdateIdentity {
                if let index = modelIndices[identity] {
                    output[index] = output[index].merging(with: mutation)
                } else {
                    modelIndices[identity] = output.count
                    output.append(mutation)
                }
            } else if let index = indices[mutation.layerID] {
                output[index] = output[index].merging(with: mutation)
            } else {
                indices[mutation.layerID] = output.count
                output.append(mutation)
            }
        }
        return output
    }

    func merging(with newer: Self) -> Self {
        if kind == .modelUpdate {
            var merged = self
            merged.modelGeometry = modelGeometry?.merging(with: newer.modelGeometry)
            return merged
        }
        guard kind != .destroy, kind == .upsert, newer.kind == .upsert,
              !isDynamic, !newer.isDynamic else {
            var selected = kind == .destroy ? self : newer
            if isDynamic && newer.isDynamic {
                selected.fields.formUnion(fields.intersection(.created))
                selected.modelGeometry = modelGeometry ?? newer.modelGeometry
            }
            return selected
        }
        let mergedFields = fields.union(newer.fields)
        var mergedParticle = particle
        if !newer.fields.intersection(.particleInstance).isEmpty {
            if newer.fields.contains(.particleAlpha) { mergedParticle.alpha = newer.particle.alpha }
            if newer.fields.contains(.particleRate) { mergedParticle.rate = newer.particle.rate }
            if newer.fields.contains(.particleCount) { mergedParticle.count = newer.particle.count }
            if newer.fields.contains(.particleSize) { mergedParticle.size = newer.particle.size }
            if newer.fields.contains(.particleSpeed) { mergedParticle.speed = newer.particle.speed }
            if newer.fields.contains(.particleLifetime) { mergedParticle.lifetime = newer.particle.lifetime }
            if newer.fields.contains(.particleBrightness) { mergedParticle.brightness = newer.particle.brightness }
            if newer.fields.contains(.particleColorn) { mergedParticle.colorn = newer.particle.colorn }
            for index in 0..<8 where newer.fields.contains(.point(index)) {
                mergedParticle[point: index] = newer.particle[point: index]
            }
        }
        return .init(
            kind: .upsert,
            isDynamic: false,
            fields: mergedFields,
            layerID: newer.layerID,
            orderIndex: newer.orderIndex,
            visible: newer.fields.contains(.visibility) ? newer.visible : visible,
            alpha: newer.fields.contains(.alpha) ? newer.alpha : alpha,
            origin: newer.fields.contains(.origin) ? newer.origin : origin,
            scale: newer.fields.contains(.scale) ? newer.scale : scale,
            angles: newer.fields.contains(.angles) ? newer.angles : angles,
            color: newer.fields.contains(.color) ? newer.color : color,
            pointSize: newer.fields.contains(.pointSize) ? newer.pointSize : pointSize,
            text: newer.fields.contains(.text) ? newer.text : text,
            font: newer.fields.contains(.font) ? newer.font : font,
            assetPath: newer.assetPath ?? assetPath,
            ownerTarget: newer.ownerTarget ?? ownerTarget,
            effectVisibilities: effectVisibilities.merging(newer.effectVisibilities) { _, new in new },
            effectProperties: effectProperties.merging(newer.effectProperties) { _, new in new },
            solid: newer.fields.contains(.solid) ? newer.solid : solid,
            particle: mergedParticle,
            volume: newer.fields.contains(.volume) ? newer.volume : volume,
            perspective: newer.fields.contains(.perspective) ? newer.perspective : perspective,
            imageAlignment: newer.fields.contains(.imageAlignment) ? newer.imageAlignment : imageAlignment,
            textTemplateIdentity: newer.textTemplateIdentity != 0 ? newer.textTemplateIdentity : textTemplateIdentity
        )
    }
}

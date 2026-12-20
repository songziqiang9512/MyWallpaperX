import Foundation
import simd

/// Immutable light publication consumed by lit material producers in the
/// shared frame. It carries scene data only; it owns no renderer or targets.
nonisolated struct SceneLightSnapshot {
    static let maximumLightCount = 4

    nonisolated struct Directional {
        var layerID: Int? = nil
        var castsShadow: Bool = false
        let directionTowardLight: SIMD3<Float>
        let color: SIMD3<Float>
        let intensity: Float
    }

    nonisolated struct Point {
        var layerID: Int? = nil
        var castsShadow: Bool = false
        /// Raw `lpoint` class for modern static models and LightingV1 imagery.
        /// Legacy image and generic2 materials consume raw `point` instead.
        var illuminatesStaticModels: Bool = true
        let position: SIMD3<Float>
        let color: SIMD3<Float>
        let intensity: Float
        let radius: Float
        var falloffExponent: Float = 2
        var volume: ScenePointLightDefinition.Volume? = nil
    }

    nonisolated struct Spot {
        var layerID: Int? = nil
        var castsShadow: Bool = false
        let position: SIMD3<Float>
        let directionFromLight: SIMD3<Float>
        let color: SIMD3<Float>
        let intensity: Float
        let radius: Float
        let innerConeCosine: Float
        let outerConeCosine: Float
        /// Authored off-axis angle, rather than the complete cone opening.
        let outerConeDegrees: Float
        var falloffExponent: Float = 2
    }

    nonisolated struct Tube {
        var layerID: Int? = nil
        let position: SIMD3<Float>
        let direction: SIMD3<Float>
        let length: Float
        let color: SIMD3<Float>
        let intensity: Float
        let radius: Float
        var falloffExponent: Float = 2
    }

    nonisolated enum ShadowLight {
        case directional(Directional)
        case spot(Spot)
        case point(Point)

        var layerID: Int? {
            switch self {
            case .directional(let light): light.layerID
            case .spot(let light): light.layerID
            case .point(let light): light.layerID
            }
        }
    }

    /// Preserve directional and spot priority before complete point atlases.
    /// Each group keeps this snapshot's already-admitted author order.
    var shadowLights: [ShadowLight] {
        var result: [ShadowLight] = []
        if let light = directional.first(where: { $0.castsShadow }) {
            result.append(.directional(light))
        }
        for light in spot where light.castsShadow { result.append(.spot(light)) }
        for light in point where light.castsShadow && light.illuminatesStaticModels {
            result.append(.point(light))
        }
        return result
    }

    var hasShadowLights: Bool {
        directional.contains { $0.castsShadow } || spot.contains { $0.castsShadow }
            || point.contains { $0.castsShadow && $0.illuminatesStaticModels }
    }

    let ambient: SIMD3<Float>
    let skylight: SIMD3<Float>
    let directional: [Directional]
    let point: [Point]
    let spot: [Spot]
    var tube: [Tube] = []
    let overflowCount: Int
    var distanceFogColor: SIMD4<Float> = .zero
    var distanceFogRange: SIMD4<Float> = .zero
    var authoredShaderLighting: SceneAuthoredShaderLightingInputs = .unavailable

    static func make(
        descriptor: SceneRenderDescriptor,
        worldFramesByLayerID: [Int: simd_float4x4],
        dynamicLayerColors: [Int: SIMD3<Float>]? = nil,
        dynamicSnapshot: SceneDynamicSnapshot? = nil,
        candidateLayerIDs: [Int]? = nil,
        layersByID: [Int: SceneRenderDescriptor.Layer]? = nil,
        visibleLayerIDs: Set<Int>? = nil,
        directLightSlots: (point: Int, spot: Int) = (0, 0),
        pointVolumeWithoutOccluders: Bool = false,
        includesPointVolume: Bool = true
    ) -> SceneLightSnapshot {
        let resolvedLayersByID = layersByID ?? Dictionary(
            uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) }
        )
        let lightLayerIDs = candidateLayerIDs ?? orderedLightLayerIDs(
            descriptor: descriptor,
            layersByID: resolvedLayersByID
        )
        let visibleLayerIDs = visibleLayerIDs ?? dynamicSnapshot.map {
            SceneLayerVisibility.visibleLayerIDs(
                in: descriptor, layersByID: resolvedLayersByID, snapshot: $0
            )
        } ?? SceneLayerVisibility.visibleLayerIDs(in: descriptor)
        var directionalLights: [Directional] = []
        var pointLights: [Point] = []
        var spotLights: [Spot] = []
        var tubeLights: [Tube] = []
        var acceptedCount = 0
        var overflowCount = 0
        var authoredLighting = SceneAuthoredShaderLightingInputs.Builder(
            orthographicHeight: descriptor.camera.orthoHeight,
            ambient: descriptor.lighting?.ambientColorRGB,
            directLightSlots: directLightSlots
        )
        for layerID in lightLayerIDs {
            guard let layer = resolvedLayersByID[layerID] else { continue }
            // The same current visibility authority gates direct light,
            // shadow publication and the model-light budget. Launch candidates
            // remain complete so a later show can use its prepared producers.
            guard visibleLayerIDs.contains(layer.id) else { continue }
            let isTubeLight = layer.tubeLight != nil
            guard let frame = worldFramesByLayerID[layer.id] else {
                if !isTubeLight { authoredLighting.rejectUnsupportedLight() }
                continue
            }
            // general.lightconfig gates the modern light classes per
            // scene: an absent author field leaves directional/lpoint/spot
            // inert for models in the official client (own-fixture N-series
            // and SP1/SP2 black-box, 2026-10-06). The legacy image consumer
            // is NOT config-gated — `point` lights illuminate images with no
            // lightconfig at all (corpus 2815826216 and the IMG6 own-fixture
            // pair) — so legacy `point` lights always enter the snapshot.
            // They bypass the modern model budget. Each legacy consumer
            // selects its own first four authored light slots.
            let isLegacyPoint = layer.pointLight?.kind == "point"
            // Tube does not participate in the separate legacy point ABI.
            if !isLegacyPoint && !isTubeLight {
                authoredLighting.rejectUnsupportedLight()
            }
            let admitted: Bool
            if isLegacyPoint {
                admitted = true
            } else if layer.pointLight != nil {
                admitted = descriptor.lighting?.lightClasses.point ?? false
            } else if layer.directionalLight != nil {
                admitted = descriptor.lighting?.lightClasses.directional ?? false
            } else if layer.spotLight != nil {
                admitted = descriptor.lighting?.lightClasses.spot ?? false
            } else if isTubeLight {
                admitted = descriptor.lighting?.lightClasses.tube ?? false
            } else {
                admitted = true
            }
            guard admitted else { continue }
            let colorField = dynamicSnapshot?[.layer(layerID: layer.id, field: .color)]?.value
            let dynamicColor: SIMD3<Float>?
            if let dynamicLayerColors {
                dynamicColor = dynamicLayerColors[layer.id]
            } else if dynamicSnapshot != nil {
                dynamicColor = SceneDynamicLayerValues.color(colorField, authoredValue: layer.colorRGB)
            } else {
                dynamicColor = nil
            }
            let intensity = dynamicSnapshot.flatMap {
                SceneDynamicLayerValues.lightIntensity(
                    layerID: layer.id,
                    authoredValue: layer.authoredLightIntensity,
                    snapshot: $0
                )
            } ?? layer.authoredLightIntensity
            let authoredRadius = layer.pointLight?.radius ?? layer.tubeLight?.radius
            let radius = layer.pointLight != nil || isTubeLight
                ? dynamicSnapshot.flatMap {
                    SceneDynamicLayerValues.lightRadius(
                        layerID: layer.id, authoredValue: authoredRadius,
                        snapshot: $0
                    )
                } ?? authoredRadius : nil
            if isLegacyPoint {
                // Native colors above retain their normalized contract. The
                // ordinary ABI validates the same frame's raw typed value;
                // a present invalid target must not fall back to authored white.
                let sourceColor: SIMD3<Float>?
                if let colorField {
                    if case let .vector3(red, green, blue) = colorField {
                        sourceColor = SIMD3(Float(red), Float(green), Float(blue))
                    } else {
                        sourceColor = nil
                    }
                } else if let authored = layer.pointLight?.colorRGB {
                    sourceColor = authored.count == 3
                        ? SIMD3(authored[0], authored[1], authored[2]) : nil
                } else {
                    sourceColor = SIMD3(repeating: 1)
                }
                authoredLighting.appendPoint(
                    renderWorldPosition: position(of: frame),
                    color: sourceColor,
                    intensity: intensity, radius: radius
                )
            }
            if isLegacyPoint, let light = point(
                layer: layer, frame: frame, dynamicColor: dynamicColor,
                intensity: intensity, radius: radius,
                volumeWithoutOccluders: pointVolumeWithoutOccluders, includesVolume: includesPointVolume
            ) {
                pointLights.append(light)
                continue
            }
            if let light = directional(
                layer: layer, frame: frame,
                dynamicColor: dynamicColor,
                intensity: intensity
            ) {
                if acceptedCount < maximumLightCount {
                    directionalLights.append(light)
                    acceptedCount += 1
                } else {
                    overflowCount += 1
                }
            } else if let light = point(
                layer: layer, frame: frame, dynamicColor: dynamicColor,
                intensity: intensity, radius: radius,
                volumeWithoutOccluders: pointVolumeWithoutOccluders, includesVolume: includesPointVolume
            ) {
                authoredLighting.appendDirectPoint(position: light.position, color: light.color,
                    intensity: light.intensity, radius: light.radius, exponent: light.falloffExponent)
                if acceptedCount < maximumLightCount {
                    pointLights.append(light)
                    acceptedCount += 1
                } else {
                    overflowCount += 1
                }
            } else if let light = spot(
                layer: layer, frame: frame, dynamicColor: dynamicColor,
                intensity: intensity
            ) {
                authoredLighting.appendDirectSpot(position: light.position, direction: light.directionFromLight,
                    color: light.color, intensity: light.intensity, radius: light.radius,
                    innerConeCosine: light.innerConeCosine, outerConeCosine: light.outerConeCosine)
                if acceptedCount < maximumLightCount {
                    spotLights.append(light)
                    acceptedCount += 1
                } else {
                    overflowCount += 1
                }
            } else if let light = tube(
                layer: layer, frame: frame, dynamicColor: dynamicColor,
                intensity: intensity, radius: radius
            ) {
                if acceptedCount < maximumLightCount {
                    tubeLights.append(light)
                    acceptedCount += 1
                } else {
                    overflowCount += 1
                }
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["MWX_SCENE_DEBUG_LIGHT_TRACE"] == "1" {
            nonisolated struct LightTraceThrottle {
                static var count: Int = 0
                static var lock = NSLock()
            }
            LightTraceThrottle.lock.lock()
            LightTraceThrottle.count += 1
            let traceThisCall = LightTraceThrottle.count <= 3
                || LightTraceThrottle.count % 120 == 0
            LightTraceThrottle.lock.unlock()
            if traceThisCall {
                for light in directionalLights {
                    NSLog("MWX DEBUG LIGHT TRACE: kind=directional layer=%d direction=%.4f %.4f %.4f intensity=%.3f",
                        light.layerID ?? -1,
                        light.directionTowardLight.x, light.directionTowardLight.y,
                        light.directionTowardLight.z, light.intensity)
                }
                for light in pointLights {
                    NSLog("MWX DEBUG LIGHT TRACE: kind=point layer=%d position=%.4f %.4f %.4f radius=%.3f intensity=%.3f",
                        light.layerID ?? -1,
                        light.position.x, light.position.y, light.position.z,
                        light.radius, light.intensity)
                }
                for light in tubeLights {
                    NSLog("MWX DEBUG LIGHT TRACE: kind=tube layer=%d position=%.4f %.4f %.4f direction=%.4f %.4f %.4f length=%.4f radius=%.3f intensity=%.3f",
                        light.layerID ?? -1, light.position.x, light.position.y, light.position.z,
                        light.direction.x, light.direction.y, light.direction.z,
                        light.length, light.radius, light.intensity)
                }
            }
        }
        #endif
        let fog = descriptor.lighting?.distanceFog
        var ambient = color(descriptor.lighting?.ambientColorRGB)
        var skylight = color(descriptor.lighting?.skylightColorRGB)
        if let height = descriptor.camera.orthoHeight, height > 0 {
            // Canvas model normals reflect Y; reflect the two hemisphere
            // coefficients into the same world basis before any draw consumes them.
            swap(&ambient, &skylight)
        }
        // An unauthored ambient stays black: official renders gated-away or
        // lightless scenes black for lit static models (own-fixture N-series
        // and ambient-omitted ADEF probes, 2026-10-06), and every corpus
        // sample that lights models authors ambient or skylight, so the
        // historical white unlit default is retired.
        return SceneLightSnapshot(
            ambient: ambient,
            skylight: skylight,
            directional: directionalLights,
            point: pointLights,
            spot: spotLights,
            tube: tubeLights,
            overflowCount: overflowCount,
            distanceFogColor: fog.map { SIMD4($0.color[0], $0.color[1], $0.color[2], 1) } ?? .zero,
            distanceFogRange: fog.map { SIMD4($0.start, $0.end, $0.startDensity, $0.endDensity) } ?? .zero,
            authoredShaderLighting: authoredLighting.finish()
        )
    }

    /// Projects light candidates from the same current authored order used by
    /// layer encoding. Storage order is not an execution-order authority.
    static func orderedLightLayerIDs(
        descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer]
    ) -> [Int] {
        descriptor.renderOrderLayerIDs.compactMap { layerID in
            guard let layer = layersByID[layerID],
                  layer.pointLight != nil || layer.spotLight != nil
                    || layer.directionalLight != nil || layer.tubeLight != nil else { return nil }
            return layerID
        }
    }

    /// Declares launch-stable typed inputs for every authored light candidate.
    /// Frame visibility remains the snapshot consumer's authority, but it may
    /// change through a typed producer after launch. Reserving the candidate
    /// set here prevents authored-hidden lights or hidden parent chains from
    /// losing their color/intensity lanes when they later become visible.
    static func liveConsumerTargets(
        descriptor: SceneRenderDescriptor
    ) -> Set<SceneDynamicTarget> {
        let layersByID = Dictionary(
            uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) }
        )
        return orderedLightLayerIDs(
            descriptor: descriptor,
            layersByID: layersByID
        ).reduce(into: Set<SceneDynamicTarget>()) { targets, layerID in
            guard let layer = layersByID[layerID] else { return }
            targets.insert(.layer(layerID: layerID, field: .color))
            if layer.authoredLightIntensity != nil {
                targets.insert(.layer(layerID: layerID, field: .intensity))
            }
            if let point = layer.pointLight,
               point.kind == "point" || point.kind == "lpoint",
               point.radius != nil {
                targets.insert(.layer(layerID: layerID, field: .radius))
            }
            if layer.tubeLight?.radius != nil {
                targets.insert(.layer(layerID: layerID, field: .radius))
            }
        }
    }

    private static func directional(
        layer: SceneRenderDescriptor.Layer,
        frame: simd_float4x4,
        dynamicColor: SIMD3<Float>?,
        intensity: Float?
    ) -> Directional? {
        // Light emission follows the same world-frame +X axis as a spot.
        // Direct lighting and shadows consume its opposite, toward the light.
        // Parent transforms, typed angles and orthographic reflection are
        // already resolved by the shared world-frame owner.
        guard let definition = layer.directionalLight,
              let direction = normalized(-SIMD3(
                  frame.columns.0.x, frame.columns.0.y, frame.columns.0.z
              )),
              let intensity,
              intensity.isFinite, intensity >= 0 else { return nil }
        return Directional(
            layerID: layer.id, castsShadow: definition.shadowCastIntent == .enabled,
            directionTowardLight: direction,
            color: dynamicColor
                ?? color(definition.colorRGB, fallback: SIMD3(1, 1, 1)),
            intensity: intensity
        )
    }

    private static func tube(
        layer: SceneRenderDescriptor.Layer,
        frame: simd_float4x4,
        dynamicColor: SIMD3<Float>?,
        intensity: Float?, radius: Float?
    ) -> Tube? {
        guard let definition = layer.tubeLight,
              let intensity, intensity.isFinite, intensity >= 0,
              let radius, radius.isFinite, radius > 0,
              let position = position(of: frame) else { return nil }
        let vector = frame * SIMD4(definition.controlPoint, 0)
        let segment = SIMD3(vector.x, vector.y, vector.z)
        let length = simd_length(segment)
        guard length.isFinite else { return nil }
        return Tube(
            layerID: layer.id, position: position,
            direction: length > 0 ? segment / length : .zero, length: length,
            color: dynamicColor ?? color(definition.colorRGB, fallback: SIMD3(repeating: 1)),
            intensity: intensity, radius: radius,
            falloffExponent: definition.exponent ?? 2
        )
    }

    private static func point(
        layer: SceneRenderDescriptor.Layer,
        frame: simd_float4x4,
        dynamicColor: SIMD3<Float>?,
        intensity: Float?,
        radius: Float?,
        volumeWithoutOccluders: Bool, includesVolume: Bool
    ) -> Point? {
        guard let definition = layer.pointLight,
              let intensity,
              let radius,
              intensity.isFinite, intensity >= 0,
              radius.isFinite, radius > 0,
              let position = position(of: frame) else { return nil }
        return Point(
            layerID: layer.id, castsShadow: definition.castsShadow == true,
            illuminatesStaticModels: definition.illuminatesStaticModels,
            position: position,
            color: dynamicColor
                ?? color(definition.colorRGB, fallback: SIMD3(1, 1, 1)),
            intensity: intensity,
            radius: radius,
            falloffExponent: definition.exponent ?? 2,
            volume: includesVolume && intensity > 0
                ? definition.volumeContribution(withoutOccluders: volumeWithoutOccluders) : nil
        )
    }

    private static func spot(
        layer: SceneRenderDescriptor.Layer,
        frame: simd_float4x4,
        dynamicColor: SIMD3<Float>?,
        intensity: Float?
    ) -> Spot? {
        guard let definition = layer.spotLight,
              let direction = normalized(SIMD3(
                  frame.columns.0.x,
                  frame.columns.0.y,
                  frame.columns.0.z
              )),
              let intensity,
              let radius = definition.radius,
              let innerCone = definition.innerConeDegrees,
              let outerCone = definition.outerConeDegrees,
              intensity.isFinite, intensity >= 0,
              radius.isFinite, radius > 0,
              innerCone.isFinite, outerCone.isFinite,
              innerCone > 0, innerCone <= outerCone, outerCone < 180,
              let position = position(of: frame) else { return nil }
        // Own-fixture official black-box cones (2026-10-09) establish that
        // authored inner/outer values measure away from the light axis.
        let degreesToRadians = Float.pi / 180
        return Spot(
            layerID: layer.id, castsShadow: definition.castsShadow == true,
            position: position,
            directionFromLight: direction,
            color: dynamicColor
                ?? color(definition.colorRGB, fallback: SIMD3(1, 1, 1)),
            intensity: intensity,
            radius: radius,
            innerConeCosine: cos(innerCone * degreesToRadians),
            outerConeCosine: cos(outerCone * degreesToRadians),
            outerConeDegrees: outerCone,
            falloffExponent: definition.exponent ?? 2
        )
    }

    private static func position(of frame: simd_float4x4) -> SIMD3<Float>? {
        let position = SIMD3(
            frame.columns.3.x,
            frame.columns.3.y,
            frame.columns.3.z
        )
        return position.x.isFinite && position.y.isFinite && position.z.isFinite
            ? position : nil
    }

    private static func color(
        _ values: [Float]?,
        fallback: SIMD3<Float> = .zero
    ) -> SIMD3<Float> {
        guard let values, values.count == 3,
              values.allSatisfy(\.isFinite) else { return fallback }
        return SIMD3(
            max(values[0], 0),
            max(values[1], 0),
            max(values[2], 0)
        )
    }

    private static func normalized(_ value: SIMD3<Float>) -> SIMD3<Float>? {
        let lengthSquared = simd_length_squared(value)
        guard lengthSquared.isFinite, lengthSquared > 1e-8 else { return nil }
        return value / sqrt(lengthSquared)
    }
}

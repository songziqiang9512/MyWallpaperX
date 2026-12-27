import Foundation
import simd

@main
enum LightSnapshotHarness {
    static func main() {
        checkSpotFalloff()
        checkAuthoredDirectLights()
        let spot = SceneSpotLightDefinition(
            kind: "lspot", colorRGB: [1, 1, 1], intensity: 3,
            radius: 6000, innerConeDegrees: 60, outerConeDegrees: 90,
            density: nil, exponent: nil, volumetricsExponent: nil,
            castsVolumetrics: nil, castsShadow: true, isSolid: true
        )
        let point = ScenePointLightDefinition(
            kind: "lpoint", colorRGB: [0.8, 0.6, 0.4], intensity: 2,
            radius: 40, castsVolumetrics: false, castsShadow: false,
            isSolid: true
        )
        let descriptor = SceneRenderDescriptor(
            lighting: .init(
                ambientColorRGB: [0.1, 0.2, 0.3],
                skylightColorRGB: [0.2, 0.1, 0],
                lightClasses: .init(directional: false, point: true, spot: true),
                distanceFog: .init(color: [0.1, 0.2, 0.3], start: 10, end: 100,
                                   startDensity: 0.2, endDensity: 0.8)
            ),
            layers: [
                .init(
                    id: 6, visible: true, pointLight: point,
                    spotLight: nil, directionalLight: nil
                ),
                .init(
                    id: 7, visible: true, pointLight: nil,
                    spotLight: spot, directionalLight: nil
                ),
            ]
        )
        let frame = simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(10, 20, 30, 1)
        ))
        let dynamicSnapshot = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 1,
            generation: 1,
            definitions: [
                .init(
                    target: .layer(layerID: 6, field: .intensity),
                    valueType: .scalar,
                    authoredValue: .scalar(2)
                ),
                .init(
                    target: .layer(layerID: 7, field: .intensity),
                    valueType: .scalar,
                    authoredValue: .scalar(3)
                ),
                .init(target: .layer(layerID: 6, field: .color),
                      valueType: .vector3, authoredValue: .vector3(0.8, 0.6, 0.4)),
                .init(target: .layer(layerID: 7, field: .color),
                      valueType: .vector3, authoredValue: .vector3(1, 1, 1)),
            ],
            userValues: [
                .layer(layerID: 6, field: .intensity): .scalar(4),
                .layer(layerID: 6, field: .color): .vector3(1, 0.5, 0.25),
            ],
            sceneScriptValues: [
                .layer(layerID: 7, field: .intensity): .scalar(5),
                .layer(layerID: 7, field: .color): .vector3(0.25, 0.5, 1),
            ]
        ).snapshot
        precondition(dynamicSnapshot[.layer(layerID: 6, field: .color)]?.source == .userProperty)
        precondition(dynamicSnapshot[.layer(layerID: 7, field: .color)]?.source == .sceneScript)
        let snapshot = SceneLightSnapshot.make(
            descriptor: descriptor,
            worldFramesByLayerID: [6: frame, 7: frame],
            dynamicSnapshot: dynamicSnapshot
        )
        let explicitBlack = SceneRenderDescriptor(
            lighting: .init(ambientColorRGB: [0, 0, 0], skylightColorRGB: [0, 0, 0]),
            layers: []
        )
        precondition(SceneLightSnapshot.make(
            descriptor: explicitBlack, worldFramesByLayerID: [:]
        ).ambient == .zero)
        let omittedAmbient = SceneRenderDescriptor(lighting: nil, layers: [])
        precondition(SceneLightSnapshot.make(
            descriptor: omittedAmbient, worldFramesByLayerID: [:]
        ).ambient == .zero)
        // An unadmitted spot class (lightconfig.spot absent) must stay inert.
        let ungatedSpotDescriptor = SceneRenderDescriptor(
            lighting: .init(
                ambientColorRGB: [0, 0, 0], skylightColorRGB: [0, 0, 0],
                lightClasses: .init(directional: false, point: false, spot: false)
            ),
            layers: [
                .init(
                    id: 12, visible: true, pointLight: nil,
                    spotLight: spot, directionalLight: nil
                ),
            ]
        )
        precondition(SceneLightSnapshot.make(
            descriptor: ungatedSpotDescriptor,
            worldFramesByLayerID: [12: frame]
        ).spot.isEmpty)
        // Official fixed-normal probes (2026-10-09) identify toward-light
        // opposite the shared world-frame +X emission axis, including zero.
        let directionalDescriptor = SceneRenderDescriptor(
            lighting: .init(
                ambientColorRGB: [0, 0, 0], skylightColorRGB: [0, 0, 0],
                lightClasses: .init(directional: true, point: false, spot: false)
            ),
            layers: [
                .init(
                    id: 13, visible: true, pointLight: nil, spotLight: nil,
                    directionalLight: .init(colorRGB: [1, 1, 1], intensity: 4)
                ),
                .init(
                    id: 14, visible: true, anglesXYZ: [0, 1, 0],
                    pointLight: nil, spotLight: nil,
                    directionalLight: .init(colorRGB: [1, 1, 1], intensity: 4)
                ),
            ]
        )
        let directionalSnapshot = SceneLightSnapshot.make(
            descriptor: directionalDescriptor,
            worldFramesByLayerID: SceneLayerWorldFrameResolver.compute(
                descriptor: directionalDescriptor,
                byID: Dictionary(uniqueKeysWithValues: directionalDescriptor.layers.map { ($0.id, $0) })
            )
        )
        precondition(directionalSnapshot.directional.count == 2)
        precondition(directionalSnapshot.directional[0].directionTowardLight
            == SIMD3(-1, 0, 0))
        let yawed = directionalSnapshot.directional[1].directionTowardLight
        precondition(abs(yawed.x + 0.5403023) < 1e-4
            && abs(yawed.y) < 1e-4
            && abs(yawed.z - 0.84147096) < 1e-4)
        // An owner for another field also reserves the authored angles lane.
        // Every producer publishes canonical radians into this typed lane.
        let angleTarget = SceneDynamicTarget.layer(layerID: 14, field: .angles)
        let angleDefinitions = [SceneDynamicTargetDefinition(
            target: angleTarget, valueType: .vector3, authoredValue: .vector3(0, 1, 0)
        )]
        // Same canonical value as the real VM angle boundary regression:
        // script Vec3(0, 0.15, 90) publishes radians before light consumption.
        let scriptAngles = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 1, generation: 1, definitions: angleDefinitions,
            sceneScriptValues: [angleTarget: .vector3(0, 0.15 * .pi / 180, .pi / 2)]
        ).snapshot
        let directionalLayers = Dictionary(uniqueKeysWithValues:
            directionalDescriptor.layers.map { ($0.id, $0) })
        let directionalFrames = SceneLayerWorldFrameResolver.compute(
            descriptor: directionalDescriptor, byID: directionalLayers)
        func dynamicDirectional(_ angles: SceneDynamicSnapshot) -> SIMD3<Float> {
            let frames = SceneLayerDynamicWorldFrameResolver.resolve(
                descriptor: directionalDescriptor, byID: directionalLayers,
                snapshot: angles, staticFrames: directionalFrames)
            return SceneLightSnapshot.make(
                descriptor: directionalDescriptor, worldFramesByLayerID: frames,
                dynamicSnapshot: angles).directional[1].directionTowardLight
        }
        let scriptDirection = dynamicDirectional(scriptAngles)
        let scriptYaw = Float(0.15 * Double.pi / 180)
        precondition(simd_length(scriptDirection - SIMD3(0, -cos(scriptYaw), sin(scriptYaw))) < 1e-4,
            "light-angle-canonical-script-value: \(scriptDirection)")
        for source in [SceneDynamicSource.authored, .userProperty, .timeline, .sceneScript] {
            let value = SceneDynamicValue.vector3(0, 1, 0)
            let angles = SceneDynamicSnapshotResolver().resolve(
                frameIndex: 1, generation: 1, definitions: angleDefinitions,
                userValues: source == .userProperty ? [angleTarget: value] : [:],
                timelineValues: source == .timeline ? [angleTarget: value] : [:],
                sceneScriptValues: source == .sceneScript ? [angleTarget: value] : [:]
            ).snapshot
            let published = dynamicDirectional(angles)
            precondition(simd_length(published - yawed) < 1e-4,
                "light-angle-source-\(source.rawValue)")
        }
        func parentedDirectional(parentYaw: Float, childAngles: [Float], ortho: Float? = nil,
                                 snapshot: SceneDynamicSnapshot? = nil) -> SceneLightSnapshot {
            let layers: [SceneRenderDescriptor.Layer] = [
                .init(id: 90, visible: true, anglesXYZ: [0, parentYaw, 0],
                      spotLight: nil, directionalLight: nil, originXYZ: [30, 40, 50]),
                .init(id: 91, visible: true, anglesXYZ: childAngles,
                      spotLight: spot, directionalLight: .init(colorRGB: [1, 1, 1], intensity: 1),
                      parentID: 90, scaleXYZ: [2, 3, 4]),
            ]
            let scene = SceneRenderDescriptor(lighting: directionalDescriptor.lighting,
                layers: layers, sceneOrthoHeight: ortho)
            let index = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
            let base = SceneLayerWorldFrameResolver.compute(descriptor: scene, byID: index)
            let world = snapshot.map {
                SceneLayerDynamicWorldFrameResolver.resolve(descriptor: scene, byID: index,
                    snapshot: $0, staticFrames: base)
            } ?? base
            return SceneLightSnapshot.make(descriptor: scene, worldFramesByLayerID: world,
                                          dynamicSnapshot: snapshot)
        }
        let rootHalf = Float(0.7071067811865476)
        let identityParent = parentedDirectional(parentYaw: 0, childAngles: [0, .pi / 4, 0])
        let rotatedParent = parentedDirectional(parentYaw: .pi / 2, childAngles: [0, .pi / 4, 0])
        precondition(simd_length(identityParent.directional[0].directionTowardLight
            - SIMD3(-rootHalf, 0, rootHalf)) < 1e-6)
        precondition(simd_length(rotatedParent.directional[0].directionTowardLight
            - SIMD3(rootHalf, 0, rootHalf)) < 1e-6)
        let parentTarget = SceneDynamicTarget.layer(layerID: 90, field: .angles)
        let dynamicParent = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 2, generation: 1,
            definitions: [.init(target: parentTarget, valueType: .vector3, authoredValue: .vector3(0, 0, 0))],
            sceneScriptValues: [parentTarget: .vector3(0, .pi / 2, 0)]).snapshot
        precondition(simd_length(parentedDirectional(parentYaw: 0, childAngles: [0, .pi / 4, 0],
            snapshot: dynamicParent).directional[0].directionTowardLight
            - rotatedParent.directional[0].directionTowardLight) < 1e-6)
        precondition(simd_length(identityParent.directional[0].directionTowardLight
            - SIMD3(-rootHalf, 0, rootHalf)) < 1e-6, "prior snapshot remains immutable")
        let perspectiveRoll = parentedDirectional(parentYaw: 0, childAngles: [0, 0, .pi / 2])
        let orthoRoll = parentedDirectional(parentYaw: 0, childAngles: [0, 0, .pi / 2], ortho: 100)
        precondition(simd_length(perspectiveRoll.directional[0].directionTowardLight - SIMD3(0, -1, 0)) < 1e-6)
        precondition(simd_length(orthoRoll.directional[0].directionTowardLight - SIMD3(0, 1, 0)) < 1e-6)
        // Both light classes read one already-reflected parent/world frame.
        let paired = SceneRenderDescriptor(lighting: .init(ambientColorRGB: [0, 0, 0], skylightColorRGB: [0, 0, 0]),
            layers: [.init(id: 91, visible: true, spotLight: spot,
                directionalLight: .init(colorRGB: [1, 1, 1], intensity: 1)),
                .init(id: 92, visible: true, spotLight: spot, directionalLight: nil)])
        let pairedFrame = SceneMatrix.eulerXYZ(SIMD3(0.4, 1.2, 0.6)) * SceneMatrix.scale(SIMD3(2, 3, 4))
        let pairedLights = SceneLightSnapshot.make(descriptor: paired,
            worldFramesByLayerID: [91: pairedFrame, 92: pairedFrame])
        precondition(simd_length(pairedLights.directional[0].directionTowardLight
            + pairedLights.spot[0].directionFromLight) < 1e-6)
        // An unsafe/degenerate emission axis rejects only its light. The
        // independent spot still has the unchanged valid world transform.
        for invalidAxis in [SIMD4<Float>.zero, SIMD4<Float>(.infinity, 0, 0, 0)] {
            var invalidFrame = pairedFrame
            invalidFrame.columns.0 = invalidAxis
            let rejected = SceneLightSnapshot.make(descriptor: paired,
                worldFramesByLayerID: [91: invalidFrame, 92: pairedFrame])
            precondition(rejected.directional.isEmpty && rejected.spot.count == 1
                && rejected.overflowCount == 0)
        }
        precondition(snapshot.ambient == SIMD3(0.1, 0.2, 0.3))
        precondition(snapshot.skylight == SIMD3(0.2, 0.1, 0))
        precondition(snapshot.distanceFogColor == SIMD4(0.1, 0.2, 0.3, 1))
        precondition(snapshot.distanceFogRange == SIMD4(10, 100, 0.2, 0.8))
        precondition(snapshot.directional.isEmpty)
        precondition(snapshot.point.count == 1)
        precondition(snapshot.point[0].position == SIMD3(10, 20, 30))
        precondition(snapshot.point[0].color == SIMD3(1, 0.5, 0.25))
        precondition(snapshot.point[0].intensity == 4)
        precondition(snapshot.point[0].radius == 40)
        precondition(snapshot.spot.count == 1)
        precondition(snapshot.overflowCount == 0)
        let light = snapshot.spot[0]
        precondition(light.position == SIMD3(10, 20, 30))
        precondition(light.directionFromLight == SIMD3(1, 0, 0))
        // Official own-scene probes: a spot at +Z reaches the sphere after
        // +pi/2 yaw, not at zero or -pi/2. Parent yaw has the same effect.
        // Exercise the existing matrix utility, rather than a second angle
        // converter inside the lighting snapshot.
        func aimedSpot(_ frame: simd_float4x4) -> SIMD3<Float> {
            SceneLightSnapshot.make(
                descriptor: descriptor, worldFramesByLayerID: [7: frame]
            ).spot[0].directionFromLight
        }
        let positiveYaw = SceneMatrix.eulerXYZ(SIMD3(0, .pi / 2, 0))
        precondition(simd_length(aimedSpot(positiveYaw) - SIMD3(0, 0, -1)) < 1e-6)
        precondition(simd_length(aimedSpot(SceneMatrix.eulerXYZ(
            SIMD3(0, -.pi / 2, 0)
        )) - SIMD3(0, 0, 1)) < 1e-6)
        precondition(simd_length(aimedSpot(positiveYaw * frame)
            - SIMD3(0, 0, -1)) < 1e-6)
        // Off-axis target separates Euler +X from a spherical yaw/elevation
        // replacement; roll at yaw pi/2 alone cannot distinguish the two.
        let offAxis = SceneMatrix.eulerXYZ(SIMD3(0, 1.2, 0.6))
        precondition(simd_length(aimedSpot(offAxis)
            - SIMD3(0.29906676, 0.20460258, -0.93203909)) < 1e-6)
        precondition(simd_length(aimedSpot(SceneMatrix.eulerXYZ(
            SIMD3(0.4, 1.2, 0.6)
        )) - aimedSpot(offAxis)) < 1e-6)
        // A same-frame transform update reaches the same consumer, while
        // the previous immutable snapshot keeps its original direction.
        precondition(simd_length(aimedSpot(positiveYaw) - light.directionFromLight) > 1)
        precondition(light.directionFromLight == SIMD3(1, 0, 0))
        precondition(light.color == SIMD3(0.25, 0.5, 1))
        precondition(light.intensity == 5 && light.radius == 6000)
        precondition(abs(light.innerConeCosine - 0.5) < 1e-6)
        precondition(abs(light.outerConeCosine) < 1e-6)
        let liveTargets = SceneLightSnapshot.liveConsumerTargets(
            descriptor: descriptor
        )
        precondition(liveTargets == [
            .layer(layerID: 6, field: .color),
            .layer(layerID: 6, field: .intensity),
            .layer(layerID: 6, field: .radius),
            .layer(layerID: 7, field: .color),
            .layer(layerID: 7, field: .intensity),
        ])
        let hiddenParentDescriptor = SceneRenderDescriptor(
            lighting: .init(
                ambientColorRGB: [0, 0, 0], skylightColorRGB: [0, 0, 0],
                lightClasses: .init(directional: true, point: true, spot: true)
            ),
            layers: [
                .init(
                    id: 8, visible: false, pointLight: nil,
                    spotLight: nil, directionalLight: nil
                ),
                .init(
                    id: 9, visible: false, pointLight: nil,
                    spotLight: nil,
                    directionalLight: .init(
                        colorRGB: [1, 1, 1], intensity: 11
                    ),
                    parentID: 8
                ),
            ]
        )
        precondition(SceneLightSnapshot.liveConsumerTargets(
            descriptor: hiddenParentDescriptor
        ) == [
            .layer(layerID: 9, field: .color),
            .layer(layerID: 9, field: .intensity),
        ])
        let activatedSnapshot = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 2,
            generation: 2,
            definitions: [
                .init(
                    target: .layer(layerID: 8, field: .visibility),
                    valueType: .bool, authoredValue: .bool(false)
                ),
                .init(
                    target: .layer(layerID: 9, field: .visibility),
                    valueType: .bool, authoredValue: .bool(false)
                ),
                .init(
                    target: .layer(layerID: 9, field: .intensity),
                    valueType: .scalar, authoredValue: .scalar(11)
                ),
            ],
            userValues: [
                .layer(layerID: 8, field: .visibility): .bool(true),
                .layer(layerID: 9, field: .visibility): .bool(true),
                .layer(layerID: 9, field: .intensity): .scalar(19),
            ]
        ).snapshot
        let hiddenLayersByID = Dictionary(uniqueKeysWithValues:
            hiddenParentDescriptor.layers.map { ($0.id, $0) }
        )
        // Launch candidates retain their producers while current visibility
        // gates illumination. A published show can reveal a hidden child
        // only when its parent is also visible.
        precondition(SceneLightSnapshot.make(
            descriptor: hiddenParentDescriptor,
            worldFramesByLayerID: [9: frame]
        ).directional.isEmpty)
        let activated = SceneLightSnapshot.make(
            descriptor: hiddenParentDescriptor,
            worldFramesByLayerID: [9: frame],
            dynamicSnapshot: activatedSnapshot
        )
        precondition(activated.directional.map(\.intensity) == [19])
        let parentHidden = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 3, generation: 3,
            definitions: [
                .init(target: .layer(layerID: 8, field: .visibility),
                      valueType: .bool, authoredValue: .bool(false)),
                .init(target: .layer(layerID: 9, field: .visibility),
                      valueType: .bool, authoredValue: .bool(false)),
            ],
            sceneScriptValues: [
                .layer(layerID: 8, field: .visibility): .bool(false),
                .layer(layerID: 9, field: .visibility): .bool(true),
            ]
        ).snapshot
        precondition(SceneLightSnapshot.make(
            descriptor: hiddenParentDescriptor,
            worldFramesByLayerID: [9: frame],
            dynamicSnapshot: parentHidden
        ).directional.isEmpty)
        precondition(activated.directional.map(\.intensity) == [19])

        func makePoint(_ intensity: Float, radius: Float = 40)
            -> ScenePointLightDefinition {
            .init(
                kind: "lpoint", colorRGB: [1, 1, 1], intensity: intensity,
                radius: radius, castsVolumetrics: nil, castsShadow: true,
                isSolid: nil
            )
        }
        func direction(_ intensity: Float)
            -> SceneDirectionalLightDefinition {
            .init(colorRGB: [1, 1, 1], intensity: intensity,
                  shadowCastIntent: .enabled)
        }
        func cone(_ intensity: Float) -> SceneSpotLightDefinition {
            .init(
                kind: "lspot", colorRGB: [1, 1, 1], intensity: intensity,
                radius: 40, innerConeDegrees: 60, outerConeDegrees: 90,
                density: nil, exponent: nil, volumetricsExponent: nil,
                castsVolumetrics: nil, castsShadow: true, isSolid: nil
            )
        }
        let orderedDescriptor = SceneRenderDescriptor(
            lighting: .init(
                ambientColorRGB: [0, 0, 0], skylightColorRGB: [0, 0, 0],
                lightClasses: .init(directional: true, point: true, spot: true)
            ),
            layers: [
                .init(id: 1, visible: true, pointLight: nil,
                      spotLight: nil, directionalLight: direction(11)),
                .init(id: 2, visible: false, pointLight: makePoint(12),
                      spotLight: nil, directionalLight: nil),
                .init(id: 3, visible: true, pointLight: nil,
                      spotLight: cone(13), directionalLight: nil,
                      parentID: 30),
                .init(id: 4, visible: true, pointLight: nil,
                      spotLight: nil, directionalLight: direction(14)),
                .init(id: 5, visible: true, pointLight: makePoint(15),
                      spotLight: nil, directionalLight: nil),
                .init(id: 6, visible: true, pointLight: nil,
                      spotLight: cone(16), directionalLight: nil,
                      displayScriptOwnership: .init(
                          visible: true, alpha: false
                      )),
                .init(id: 7, visible: true, pointLight: makePoint(17),
                      spotLight: nil, directionalLight: nil),
                .init(id: 30, visible: false, pointLight: nil,
                      spotLight: nil, directionalLight: nil),
            ],
            renderOrderLayerIDs: [7, 6, 5, 4, 30, 3, 2, 1]
        )
        let orderedByID = Dictionary(
            uniqueKeysWithValues: orderedDescriptor.layers.map { ($0.id, $0) }
        )
        let orderedIDs = SceneLightSnapshot.orderedLightLayerIDs(
            descriptor: orderedDescriptor, layersByID: orderedByID
        )
        precondition(orderedIDs == [7, 6, 5, 4, 3, 2, 1])
        let hiddenScriptLight = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 4, generation: 4,
            definitions: [.init(
                target: .layer(layerID: 6, field: .visibility),
                valueType: .bool, authoredValue: .bool(true)
            )],
            sceneScriptValues: [.layer(layerID: 6, field: .visibility): .bool(false)]
        ).snapshot
        // Authored-hidden, script-hidden and inherited-hidden lamps remain
        // launch candidates but consume no slot, overflow or shadow map.
        let bounded = SceneLightSnapshot.make(
            descriptor: orderedDescriptor,
            worldFramesByLayerID: Dictionary(
                uniqueKeysWithValues: (1...7).map { ($0, frame) }
            ),
            dynamicSnapshot: hiddenScriptLight,
            candidateLayerIDs: orderedIDs,
            layersByID: orderedByID
        )
        precondition(bounded.directional.map(\.intensity) == [14, 11])
        precondition(bounded.point.map(\.intensity) == [17, 15])
        precondition(bounded.spot.isEmpty)
        precondition(bounded.overflowCount == 0)
        precondition(bounded.shadowLights.compactMap(\.layerID) == [4, 7, 5])
        let orderedLiveTargets = SceneLightSnapshot.liveConsumerTargets(
            descriptor: orderedDescriptor
        )
        precondition(orderedLiveTargets.count == 17)
        precondition(Set(orderedLiveTargets.compactMap { target -> Int? in
            guard case let .layer(layerID, .radius) = target else { return nil }
            return layerID
        }) == [2, 5, 7])

        let visibilityDescriptor = SceneRenderDescriptor(
            lighting: orderedDescriptor.lighting,
            layers: [
                .init(id: 60, visible: true, pointLight: nil, spotLight: nil,
                      directionalLight: nil),
                .init(id: 61, visible: false, pointLight: makePoint(2),
                      spotLight: nil, directionalLight: nil, parentID: 60),
                .init(id: 62, visible: true, pointLight: nil, spotLight: cone(3),
                      directionalLight: nil, parentID: 60),
                .init(id: 63, visible: true, pointLight: nil, spotLight: nil,
                      directionalLight: direction(4), parentID: 60),
                .init(id: 64, visible: false, pointLight: .init(
                    kind: "point", colorRGB: [1, 1, 1], intensity: 5,
                    radius: 40, castsVolumetrics: nil, castsShadow: true, isSolid: nil
                ), spotLight: nil, directionalLight: nil, parentID: 60),
            ]
        )
        let visibilityLayers = Dictionary(uniqueKeysWithValues:
            visibilityDescriptor.layers.map { ($0.id, $0) })
        let visibilityFrames = Dictionary(uniqueKeysWithValues:
            (61...64).map { ($0, frame) })
        func visibilitySnapshot(parent: Bool, children: Bool) -> SceneDynamicSnapshot {
            SceneDynamicSnapshotResolver().resolve(
                frameIndex: 5, generation: 5,
                definitions: visibilityDescriptor.layers.map {
                    .init(target: .layer(layerID: $0.id, field: .visibility),
                          valueType: .bool, authoredValue: .bool($0.visible ?? true))
                },
                sceneScriptValues: Dictionary(uniqueKeysWithValues:
                    visibilityDescriptor.layers.map {
                        (.layer(layerID: $0.id, field: .visibility),
                         .bool($0.id == 60 ? parent : children))
                    })
            ).snapshot
        }
        func lights(_ dynamic: SceneDynamicSnapshot?, precomputed: Set<Int>? = nil)
            -> SceneLightSnapshot {
            SceneLightSnapshot.make(
                descriptor: visibilityDescriptor,
                worldFramesByLayerID: visibilityFrames,
                dynamicSnapshot: dynamic,
                layersByID: visibilityLayers,
                visibleLayerIDs: precomputed
            )
        }
        func noLights(_ value: SceneLightSnapshot) -> Bool {
            value.directional.isEmpty && value.point.isEmpty && value.spot.isEmpty
                && value.shadowLights.isEmpty && value.overflowCount == 0
        }
        let authoredVisibility = lights(nil)
        precondition(authoredVisibility.point.isEmpty)
        precondition(authoredVisibility.spot.compactMap(\.layerID) == [62])
        precondition(authoredVisibility.directional.compactMap(\.layerID) == [63])
        let allShown = visibilitySnapshot(parent: true, children: true)
        let shownLights = lights(allShown)
        precondition(shownLights.point.compactMap(\.layerID) == [61, 64])
        precondition(shownLights.spot.compactMap(\.layerID) == [62])
        precondition(shownLights.directional.compactMap(\.layerID) == [63])
        precondition(shownLights.shadowLights.compactMap(\.layerID) == [63, 62, 61])
        let precomputed = SceneLayerVisibility.visibleLayerIDs(
            in: visibilityDescriptor, layersByID: visibilityLayers, snapshot: allShown)
        precondition(lights(allShown, precomputed: precomputed).shadowLights.compactMap(\.layerID)
            == shownLights.shadowLights.compactMap(\.layerID))
        precondition(noLights(lights(allShown, precomputed: [])))
        precondition(noLights(lights(visibilitySnapshot(parent: true, children: false))))
        precondition(noLights(lights(visibilitySnapshot(parent: false, children: true))))
        precondition(lights(allShown).point.compactMap(\.layerID) == [61, 64])
        precondition(shownLights.point.compactMap(\.layerID) == [61, 64])

        let invalidRadiusDescriptor = SceneRenderDescriptor(
            lighting: nil,
            layers: [
                .init(id: 8, visible: true, pointLight: makePoint(1, radius: 0),
                      spotLight: nil, directionalLight: nil),
                .init(id: 9, visible: true, pointLight: makePoint(1, radius: -1),
                      spotLight: nil, directionalLight: nil),
            ]
        )
        let invalidRadius = SceneLightSnapshot.make(
            descriptor: invalidRadiusDescriptor,
            worldFramesByLayerID: [8: frame, 9: frame]
        )
        precondition(invalidRadius.point.isEmpty)
        precondition(invalidRadius.ambient == .zero)

        checkPointVolume(layerID: 101, parentID: 90, name: "Beacon")
        checkPointVolume(layerID: 13, parentID: 27, name: "Renamed emitter")
    }

    static func checkAuthoredDirectLights() {
        let point = ScenePointLightDefinition.parse([
            "light": "lpoint", "color": "0.25 0.5 0.75", "intensity": 4,
            "radius": 80, "exponent": 3, "castvolumetrics": true, "castshadow": true,
            "density": 2, "volumetricsexponent": 3,
        ])!
        let spot = SceneSpotLightDefinition.parse([
            "light": "lspot", "color": "0.75 0.5 0.25", "intensity": 2,
            "radius": 90, "innercone": 30, "outercone": 60,
        ])!
        let layers: [SceneRenderDescriptor.Layer] = [
            .init(id: 51, visible: true, pointLight: point, spotLight: nil,
                  directionalLight: nil, originXYZ: [120, 160, 80]),
            .init(id: 52, visible: true, pointLight: point, spotLight: nil,
                  directionalLight: nil, originXYZ: [90, 162, 81]),
            .init(id: 70, visible: true, anglesXYZ: [0, 0, 30], pointLight: nil,
                  spotLight: spot, directionalLight: nil, originXYZ: [400, 240, 100]),
        ]
        let descriptor = SceneRenderDescriptor(lighting: .init(
            ambientColorRGB: [0.125, 0.25, 0.5], skylightColorRGB: [0.625, 0.75, 1],
            lightClasses: .init(directional: false, point: true, spot: true)
        ), layers: layers, sceneOrthoHeight: 360)
        let layerMap = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        let frames = SceneLayerWorldFrameResolver.compute(descriptor: descriptor, byID: layerMap)
        func snapshot(visible: Set<Int>, includesPointVolume: Bool = true) -> SceneLightSnapshot {
            SceneLightSnapshot.make(descriptor: descriptor, worldFramesByLayerID: frames,
                visibleLayerIDs: visible, directLightSlots: (2, 1), pointVolumeWithoutOccluders: true,
                includesPointVolume: includesPointVolume)
        }
        func vector(_ data: Data, slot: Int = 0) -> SIMD4<Float> {
            data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: slot * 16, as: SIMD4<Float>.self) }
        }
        let original = snapshot(visible: [51, 70])
        let direct = original.authoredShaderLighting.directLights
        precondition(original.authoredShaderLighting.ambient == SIMD3(0.125, 0.25, 0.5))
        precondition(direct.pointOrigin.count == 32 && direct.spotColor.count == 16)
        precondition(vector(direct.pointColor) == SIMD4(1, 2, 3, 80))
        precondition(vector(direct.pointOrigin) == SIMD4(120, 160, 80, 3))
        precondition(vector(direct.pointColor, slot: 1) == .zero && vector(direct.pointOrigin, slot: 1) == .zero)
        precondition(vector(direct.spotColor) == SIMD4(1.5, 1, 0.5, 90))
        precondition(simd_length(vector(direct.spotOrigin) - SIMD4(400, 240, 100, 0.8660254)) < 0.0001)
        precondition(simd_length(vector(direct.spotDirection) - SIMD4(0.15425145, -0.9880316, 0, 0.5)) < 0.0001)
        let moved = snapshot(visible: [52, 70]).authoredShaderLighting.directLights
        precondition(vector(moved.pointOrigin) == SIMD4(90, 162, 81, 3))
        precondition(vector(moved.pointOrigin, slot: 1) == .zero)
        let both = snapshot(visible: [51, 52, 70]).authoredShaderLighting.directLights
        precondition(vector(both.pointOrigin) == vector(direct.pointOrigin))
        precondition(vector(both.pointOrigin, slot: 1) == vector(moved.pointOrigin))
        let disabled = snapshot(visible: [51, 70], includesPointVolume: false)
        let restored = snapshot(visible: [51, 70])
        precondition(original.point.first?.volume?.density == 2 && disabled.point.first?.volume == nil
            && restored.point.first?.volume == original.point.first?.volume)
        for frame in [original, disabled, restored] {
            precondition(frame.point.map(\.intensity) == [4] && frame.spot.map(\.intensity) == [2]
                && frame.shadowLights.compactMap(\.layerID) == [51])
            let current = frame.authoredShaderLighting.directLights
            precondition(current.pointColor == direct.pointColor && current.pointOrigin == direct.pointOrigin
                && current.spotColor == direct.spotColor && current.spotOrigin == direct.spotOrigin
                && current.spotDirection == direct.spotDirection)
        }
        let noConsumer = SceneLightSnapshot.make(descriptor: descriptor, worldFramesByLayerID: frames)
        precondition(noConsumer.authoredShaderLighting.directLights.pointOrigin.isEmpty)
        precondition(noConsumer.authoredShaderLighting.directLights.spotColor.isEmpty)
    }

    static func checkSpotFalloff() {
        func definition(_ value: Any?) -> SceneSpotLightDefinition {
            var input: [String: Any] = ["light": "lspot", "color": "1 0.5 0.25",
                "intensity": 3, "radius": 16, "innercone": 20, "outercone": 30]
            if let value { input["exponent"] = value }
            return SceneSpotLightDefinition.parse(input)!
        }
        func snapshot(_ light: SceneSpotLightDefinition, moved: Bool = false) -> SceneLightSnapshot.Spot {
            let layer = SceneRenderDescriptor.Layer(id: 84, visible: true,
                pointLight: nil, spotLight: light, directionalLight: nil, colorRGB: light.colorRGB)
            let descriptor = SceneRenderDescriptor(lighting: .init(
                ambientColorRGB: nil, skylightColorRGB: nil,
                lightClasses: .init(directional: false, point: false, spot: true)), layers: [layer])
            var frame = SceneMatrix.eulerXYZ(SIMD3(0, moved ? 1 : 0, 0))
            frame.columns.3 = SIMD4(moved ? 3 : 0, 4, 7, 1)
            let color = SceneDynamicTarget.layer(layerID: 84, field: .color)
            let dynamic = moved ? SceneDynamicSnapshotResolver().resolve(
                frameIndex: 1, generation: 1,
                definitions: [.init(target: color, valueType: .vector3, authoredValue: .vector3(1, 0.5, 0.25))],
                sceneScriptValues: [color: .vector3(0.25, 0.5, 1)]
            ).snapshot : nil
            return SceneLightSnapshot.make(descriptor: descriptor, worldFramesByLayerID: [84: frame],
                dynamicSnapshot: dynamic).spot[0]
        }
        let valid: [(Any, Float)] = [(0, 0), (0.54, 0.54), (2, 2), (5, 5),
            (["value": 0.54], 0.54), (["value": 0.54, "user": "amount"], 0.54),
            (["value": 0.54, "script": "export function update(v){return v;}"], 0.54)]
        for (raw, expected) in valid {
            let value = definition(raw)
            precondition(value.exponent == expected)
            let initial = snapshot(value), current = snapshot(value, moved: true)
            precondition(initial.falloffExponent == expected && current.falloffExponent == expected)
            precondition(initial.position == SIMD3(0, 4, 7) && current.position == SIMD3(3, 4, 7))
            precondition(initial.color == SIMD3(1, 0.5, 0.25) && current.color == SIMD3(0.25, 0.5, 1))
            precondition(initial.directionFromLight != current.directionFromLight)
            precondition(current.intensity == 3 && current.radius == 16)
            precondition(current.innerConeCosine == initial.innerConeCosine
                && current.outerConeCosine == initial.outerConeCosine)
        }
        let bad: [Any?] = [nil, NSNull(), true, -1, Double.nan, Double.infinity,
            Double.greatestFiniteMagnitude, "0.54", ["value": -1], ["value": true]]
        for raw in bad {
            let value = definition(raw)
            precondition(value.exponent == nil && snapshot(value).falloffExponent == 2)
        }
    }

    static func checkPointVolume(layerID: Int, parentID: Int, name: String) {
        let authored: [String: Any] = [
            "id": layerID, "name": name, "light": "lpoint",
            "color": "0.75 0.5 0.25", "intensity": 6, "radius": 14,
            "exponent": 3, "castvolumetrics": true, "castshadow": false,
            "density": 2.5, "volumetricsexponent": 7,
        ]
        func parse(_ changes: [String: Any] = [:]) -> ScenePointLightDefinition {
            ScenePointLightDefinition.parse(authored.merging(changes) { _, new in new })!
        }
        let emitter = parse()
        precondition(emitter.volume?.density == 2.5 && emitter.volume?.exponent == 7)
        precondition(emitter.exponent == 3 && emitter.isSolid == nil)

        let intensity = SceneDynamicTarget.layer(layerID: layerID, field: .intensity)
        let radius = SceneDynamicTarget.layer(layerID: layerID, field: .radius)
        let color = SceneDynamicTarget.layer(layerID: layerID, field: .color)
        let visibility = SceneDynamicTarget.layer(layerID: parentID, field: .visibility)
        let definitions: [SceneDynamicTargetDefinition] = [
            .init(target: intensity, valueType: .scalar, authoredValue: .scalar(6)),
            .init(target: radius, valueType: .scalar, authoredValue: .scalar(14)),
            .init(target: color, valueType: .vector3, authoredValue: .vector3(0.75, 0.5, 0.25)),
            .init(target: visibility, valueType: .bool, authoredValue: .bool(false)),
        ]
        let shown = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 7, generation: 7, definitions: definitions,
            userValues: [radius: .scalar(8), visibility: .bool(true)],
            sceneScriptValues: [intensity: .scalar(4), color: .vector3(0.25, 0.75, 0.5)]
        ).snapshot
        let hidden = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 8, generation: 8, definitions: definitions,
            userValues: [visibility: .bool(false)]
        ).snapshot

        func snapshot(
            _ point: ScenePointLightDefinition, parentVisible: Bool = true,
            dynamic: SceneDynamicSnapshot? = nil
        ) -> SceneLightSnapshot {
            let descriptor = SceneRenderDescriptor(
                lighting: .init(ambientColorRGB: nil, skylightColorRGB: nil),
                layers: [
                    .init(id: parentID, visible: parentVisible, spotLight: nil,
                          directionalLight: nil, originXYZ: [7, 3, 2]),
                    .init(id: layerID, visible: true, pointLight: point, spotLight: nil,
                          directionalLight: nil, parentID: parentID, colorRGB: point.colorRGB, originXYZ: [2, -1, -7]),
                ]
            )
            let layers = Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) })
            let frames = SceneLayerWorldFrameResolver.compute(descriptor: descriptor, byID: layers)
            return SceneLightSnapshot.make(descriptor: descriptor, worldFramesByLayerID: frames,
                dynamicSnapshot: dynamic)
        }

        let direct = snapshot(emitter).point[0]
        precondition(direct.layerID == layerID && direct.position == SIMD3(9, 2, -5))
        precondition(direct.color == SIMD3(0.75, 0.5, 0.25) && direct.intensity == 6)
        precondition(direct.radius == 14 && direct.falloffExponent == 3)
        precondition(direct.volume?.density == 2.5 && direct.volume?.exponent == 7)
        precondition(snapshot(emitter, parentVisible: false).point.isEmpty)
        let current = snapshot(emitter, parentVisible: false, dynamic: shown).point[0]
        precondition(current.position == direct.position && current.falloffExponent == 3)
        precondition(current.intensity == 4 && current.radius == 8
            && current.color == SIMD3(0.25, 0.75, 0.5))
        precondition(current.volume?.density == 2.5 && current.volume?.exponent == 7)
        precondition(snapshot(emitter, parentVisible: false, dynamic: hidden).point.isEmpty)

        let switchedOff = snapshot(parse(["castvolumetrics": false])).point[0]
        precondition(switchedOff.volume == nil && switchedOff.intensity == direct.intensity
            && switchedOff.falloffExponent == direct.falloffExponent)
        let shadowed = snapshot(parse(["castshadow": true]))
        precondition(shadowed.point[0].volume == nil && shadowed.point[0].intensity == direct.intensity)
        precondition(shadowed.shadowLights.compactMap(\.layerID) == [layerID])
        let legacy = snapshot(parse(["light": "point"])).point[0]
        precondition(!legacy.illuminatesStaticModels && legacy.volume == nil)
    }
}

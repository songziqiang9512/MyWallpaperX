import Foundation

nonisolated extension SceneParticleDefinitionParser {
    nonisolated func parseOperator(
        _ root: [String: Any],
        diagnostics: inout [SceneParticleDiagnostic]
    ) -> SceneParticleOperator {
        let name = Self.componentName(root)
        let controlPoint = Self.integer(root["controlpoint"])
        let origin = Self.numericValue(root["origin"])
        let audioResponse = Self.audioResponse(root)
        let rawFlags = name == "remapvalue" ? SceneParticleRemapPlan.flags(root["flags"]) : Self.integer(root["flags"])
        let kind: SceneParticleOperatorKind
        switch name {
        case "movement": kind = .movement
        case "alphafade": kind = .alphaFade
        case "alphachange": kind = .alphaChange
        case "sizechange": kind = .sizeChange
        case "colorchange": kind = .colorChange
        case "angularmovement": kind = .angularMovement
        case "oscillateposition": kind = .oscillatePosition
        case "oscillatealpha": kind = .oscillateAlpha
        case "oscillatesize": kind = .oscillateSize
        case "controlpointattract": kind = .controlPointAttract
        case "maintaindistancetocontrolpoint":
            kind = .controlPointRadius(Self.controlPointRadius(root, controlPoint: controlPoint))
        case "maintaindistancebetweencontrolpoints":
            kind = .maintainControlPointDistance(Self.maintainControlPointDistance(root))
        case "turbulence": kind = .turbulence
        case "boids": kind = .boids(Self.boids(root))
        case "vortex", "vortex_v2": kind = .vortex(Self.vortex(root,
            version: name == "vortex" ? .classic : .v2))
        case "capvelocity": kind = .capVelocity(Self.capVelocity(root))
        case "remapvalue":
            kind = .remapValue(audioResponse.isEnabled ? nil : .init(root: root, flags: rawFlags))
        case "reducemovementnearcontrolpoint":
            kind = .reduceMovement(.init(root: root))
        case "collisionplane": kind = .collisionPlane(.init(root: root))
        case "collisionsphere":
            kind = .collisionSphere(audioResponse.isEnabled ? nil : .init(root: root, origin: origin))
        case "collisionbounds":
            let responseFields = ["collisionbehavior", "bouncefactor", "controlpoint",
                                  "blendinstart", "blendinend", "blendoutstart", "blendoutend"]
            let configured = responseFields.contains { key in
                root[key].map { !($0 is NSNull) } ?? false
            }
            kind = .collisionBounds(defaultResponse: !audioResponse.isEnabled && !configured
                && (root["flags"] == nil || root["flags"] is NSNull || rawFlags == 0))
        case "inheritvaluefromevent":
            kind = .inheritEventValue(.init(root: root))
        default:
            kind = .unsupported(name)
            diagnostics.append(.init(
                kind: .unsupportedOperator, path: "operator", componentName: name
            ))
        }
        return SceneParticleOperator(
            id: Self.integer(root["id"]), kind: kind,
            rawFlags: rawFlags ?? 0,
            gravity: Self.numericValue(root["gravity"]), drag: Self.number(root["drag"]),
            force: Self.numericValue(root["force"]),
            fadeInTime: Self.number(root["fadeintime"]),
            fadeOutTime: Self.number(root["fadeouttime"]),
            startTime: Self.number(root["starttime"]), endTime: Self.number(root["endtime"]),
            startValue: Self.numericValue(root["startvalue"]),
            endValue: Self.numericValue(root["endvalue"]),
            frequencyMinimum: Self.number(root["frequencymin"]),
            frequencyMaximum: Self.number(root["frequencymax"]),
            scaleMinimum: Self.numericValue(root["scalemin"]),
            scaleMaximum: Self.numericValue(root["scalemax"]),
            phaseMinimum: Self.number(root["phasemin"]),
            phaseMaximum: Self.number(root["phasemax"]),
            mask: Self.numericValue(root["mask"]),
            blendInStart: Self.number(root["blendinstart"]),
            blendInEnd: Self.number(root["blendinend"]),
            blendOutStart: Self.number(root["blendoutstart"]),
            blendOutEnd: Self.number(root["blendoutend"]),
            controlPoint: controlPoint,
            origin: origin, scale: Self.numericValue(root["scale"]),
            timeScale: Self.number(root["timescale"]),
            threshold: Self.number(root["threshold"]),
            hasMalformedThreshold: root["threshold"] != nil
                && Self.number(root["threshold"]).map({ $0.isFinite }) != true,
            speedMinimum: Self.number(root["speedmin"]),
            speedMaximum: Self.number(root["speedmax"]),
            audioResponse: audioResponse
        )
    }

    private nonisolated static func controlPointRadius(
        _ root: [String: Any], controlPoint: Int?
    ) -> SceneParticleControlPointRadiusPlan? {
        let rawPoint = root["controlpoint"]
        let point: Int? = rawPoint == nil || rawPoint is NSNull ? 0 : controlPoint
        let rawDistance = root["distance"]
        let rawStrength = root["variablestrength"]
        let distance: Double? = rawDistance == nil || rawDistance is NSNull ? 200 : number(rawDistance)
        let strength: Double? = rawStrength == nil || rawStrength is NSNull ? 0 : number(rawStrength)
        guard let point, (0 ... 7).contains(point),
              let distance, distance.isFinite,
              let strength, strength.isFinite else { return nil }
        return .init(controlPoint: point, distance: distance, variableStrength: strength)
    }

    private nonisolated static func maintainControlPointDistance(
        _ root: [String: Any]
    ) -> SceneParticleMaintainControlPointDistancePlan? {
        let rawStart = root["controlpointstart"]
        let rawEnd = root["controlpointend"]
        let start: Int? = rawStart == nil || rawStart is NSNull ? 0 : integer(rawStart)
        let end: Int? = rawEnd == nil || rawEnd is NSNull ? 1 : integer(rawEnd)
        guard let start, let end,
              (0 ... 7).contains(start), (0 ... 7).contains(end) else { return nil }
        return .init(start: start, end: end)
    }

    private nonisolated static func boids(_ root: [String: Any]) -> SceneParticleBoids {
        let scalarFields = [
            "neighborthreshold", "separationfactor", "cohesionfactor", "alignmentfactor"
        ]
        let supportedFields = Set([
            "id", "name", "flags", "neighborthreshold", "separationfactor",
            "cohesionfactor", "alignmentfactor"
        ])
        return .init(
            neighborThreshold: number(root["neighborthreshold"]),
            separationFactor: number(root["separationfactor"]),
            cohesionFactor: number(root["cohesionfactor"]),
            alignmentFactor: number(root["alignmentfactor"]),
            hasMalformedFields: scalarFields.contains {
                root[$0] != nil && !(root[$0] is NSNull) && number(root[$0]) == nil
            } || (root["flags"] != nil && integer(root["flags"]) == nil),
            unsupportedFieldNames: root.keys.filter { !supportedFields.contains($0) }.sorted()
        )
    }

    private nonisolated static func vortex(
        _ root: [String: Any], version: SceneParticleVortex.Version
    ) -> SceneParticleVortex {
        let flags = integer(root["flags"])
        let controlPoint = integer(root["controlpoint"])
        let scalarFields = ["distanceinner", "distanceouter", "speedinner", "speedouter"]
        var supportedFields = Set([
            "id", "name", "axis", "distanceinner", "distanceouter", "flags",
            "speedinner", "speedouter", "audioprocessingmode"
        ])
        if version == .classic {
            supportedFields.formUnion([
                "blendinstart", "blendinend", "blendoutstart", "blendoutend",
                "audioprocessingbounds", "audioprocessingexponent",
                "audioprocessingfrequencystart", "audioprocessingfrequencyend"
            ])
        } else {
            supportedFields.insert("controlpoint")
            if flags == 2, let controlPoint, (1 ... 7).contains(controlPoint) {
                supportedFields.formUnion(["ringradius", "ringwidth", "ringpulldistance"])
            }
        }
        return .init(
            version: version,
            axis: numericValue(root["axis"]),
            distanceInner: number(root["distanceinner"]),
            distanceOuter: number(root["distanceouter"]),
            speedInner: number(root["speedinner"]),
            speedOuter: number(root["speedouter"]),
            hasMalformedFields: (root["axis"] != nil && !(root["axis"] is NSNull)
                && numericValue(root["axis"]) == nil)
                || scalarFields.contains {
                    root[$0] != nil && !(root[$0] is NSNull) && number(root[$0]) == nil
                }
                || (root["flags"] != nil && flags == nil)
                || (root["controlpoint"] != nil && controlPoint == nil)
                || (version == .v2 && root["audioprocessingmode"] != nil
                    && !(root["audioprocessingmode"] is NSNull)
                    && integer(root["audioprocessingmode"]) == nil),
            unsupportedFieldNames: root.keys.filter { !supportedFields.contains($0) }.sorted()
        )
    }

    private nonisolated static func capVelocity(
        _ root: [String: Any]
    ) -> SceneParticleCapVelocity {
        let supportedFields = Set([
            "id", "name", "flags", "maxspeed", "blendinstart", "blendinend",
            "blendoutstart", "blendoutend"
        ])
        return .init(
            maximumSpeed: number(root["maxspeed"]),
            hasMalformedFields: (root["maxspeed"] != nil
                && !(root["maxspeed"] is NSNull)
                && number(root["maxspeed"]) == nil)
                || (root["flags"] != nil && integer(root["flags"]) == nil)
                || ["blendinstart", "blendinend", "blendoutstart", "blendoutend"].contains {
                    root[$0] != nil && !(root[$0] is NSNull) && number(root[$0]) == nil
                },
            unsupportedFieldNames: root.keys.filter { !supportedFields.contains($0) }.sorted()
        )
    }
}

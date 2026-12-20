import Foundation

// Only the module roots are shell types. The extensions, all four light
// definitions and the particle definition/parser are production sources.
nonisolated enum SceneDocumentLoader {}
nonisolated enum SceneDocument {}

@main enum SceneAuthoredNumericInputHarness {
    static func parts(_ input: String) -> [Substring] {
        input.split { $0 == " " || $0 == "," || $0 == "\t" }
    }

    static func particleBits(_ value: SceneParticleNumericValue?) -> [UInt64]? {
        switch value {
        case .none: nil
        case let .scalar(number): [number.bitPattern]
        case let .vector(numbers): numbers.map(\.bitPattern)
        }
    }

    static func verify(_ input: String) {
        let parts = parts(input)
        let numbers = parts.compactMap(Double.init)
        let float = parts.compactMap { Float($0) }
        let strictDouble = numbers.count == parts.count && !numbers.isEmpty
        let doc = strictDouble ? numbers.map(SceneDocumentLoader.saturatingFloat).map(\.bitPattern) : nil
        let rgb = float.count == 3 && parts.count == 3 && float.allSatisfy(\.isFinite)
            ? float.map(\.bitPattern) : nil
        assertValue(SceneDocumentLoader.floatVector(input)?.map(\.bitPattern) == doc, "document exact")
        let vector = SceneParticleDefinitionParser.numericValue(input)
        assertValue(particleBits(vector) == (strictDouble ? numbers.map(\.bitPattern) : nil), "particle exact")
        assertValue(vector?.scalarValue != nil ? parts.count == 1 : !strictDouble || parts.count != 1,
                    "particle scalar/vector tag")
        let material = SceneDocument.ShaderValue.projection(from: input)
        assertValue(material.rawValue == input && material.valueKind == (numbers.count > 1 ? "vector" : "string"),
                    "material source identity")
        assertValue(material.components?.map(\.bitPattern) == (numbers.isEmpty ? nil : numbers.map(\.bitPattern)),
                    "material partial projection")
        for wrapped in [false, true] {
            let authored: Any = wrapped ? ["value": input, "user": "color"] : input
            let direct = SceneDirectionalLightDefinition.parse(["light": "LDIRECTIONAL", "color": authored])
            let point = ScenePointLightDefinition.parse(["light": "lpoint", "color": authored])
            let spot = SceneSpotLightDefinition.parse(["light": "LSPOT", "color": authored])
            let tube = SceneTubeLightDefinition.parse(["light": "ltube", "controlpoint": authored, "color": authored])
            assertValue(direct?.colorRGB?.map(\.bitPattern) == rgb && direct != nil, "directional light triple")
            assertValue(point?.colorRGB?.map(\.bitPattern) == rgb && point?.kind == "lpoint", "point light triple")
            assertValue(spot?.colorRGB?.map(\.bitPattern) == rgb && spot?.kind == "lspot", "spot light triple")
            assertValue(tube?.colorRGB?.map(\.bitPattern) == rgb, "tube light triple")
            assertValue(tube.map { [$0.controlPoint.x, $0.controlPoint.y, $0.controlPoint.z].map(\.bitPattern) } == rgb,
                        "tube required endpoint")
        }
    }

    static func assertValue(_ condition: @autoclosure () -> Bool, _ context: String) {
        guard condition() else {
            FileHandle.standardError.write(Data((context + "\n").utf8))
            Foundation.exit(1)
        }
    }

    static func main() {
        let numbers = ["1", "-0", "+0", "-0.0", "0x1.3p2", "inf", "-infinity", "nan", "NaN",
                       "1.25", "-1e-49", "1e-100", "-1e40", "1e39", "2.003e18", "1e309", "+1",
                       "+", "1e", "1e+2", "α", "𝟙", "6\u{FE0F}", "1\u{FEFF}"]
        let separators = [" ", "\t", ",", " ,\t", "\n", "\r\n", "\u{A0}", ",\u{FE0F}",
                          "\t\u{301}", " \u{301}", "", "\0", "\u{2003}", "\u{2028}", "\u{200B}"]
        var count = 0
        for a in numbers { for b in numbers { for delimiter in separators {
            verify(a + delimiter + b)
            verify(delimiter + a + delimiter + b + ",3" + delimiter)
            count += 2
        } } }
        for input in ["", " ,\t", "1", "1,a,2,3", String(repeating: "1 ", count: 512),
                      String(repeating: "1,", count: 512) + "surplus"] {
            verify(input)
            count += 1
        }
        let wrappers: [Any] = [
            1 as NSNumber, true as NSNumber, ["value": 2.5, "user": "intensity"], ["value": true],
            ["value": 1e39], ["value": ["value": 4]], "5", NSNull(), ["script": "x"],
            ["value": Double.infinity], ["value": -0.0 as Double], ["value": 0.75],
        ]
        let expected: [Float?] = [1, nil, 2.5, nil, nil, nil, nil, nil, nil, nil, -0.0, 0.75]
        for (value, number) in zip(wrappers, expected) {
            let directional = SceneDirectionalLightDefinition.parse(["light": "ldirectional", "intensity": value])
            let point = ScenePointLightDefinition.parse(["light": "point", "intensity": value, "radius": value])
            let spot = SceneSpotLightDefinition.parse(["light": "lspot", "intensity": value, "density": value])
            let tube = SceneTubeLightDefinition.parse(["light": "ltube", "controlpoint": "1 2 3", "radius": value])
            let expected = number?.bitPattern
            assertValue(directional?.intensity?.bitPattern == expected, "directional authored fallback")
            assertValue(point?.intensity?.bitPattern == expected && point?.radius?.bitPattern == expected,
                        "point authored fallback")
            assertValue(spot?.intensity?.bitPattern == expected && spot?.density?.bitPattern == expected,
                        "spot authored fallback")
            assertValue(tube?.radius?.bitPattern == expected, "tube authored fallback")
            count += 1
        }
        // These non-string policies must not be unified by the token reader.
        assertValue(SceneDocumentLoader.floatVector(["value": ["value": [1, "bad", 2]]]) == [1, 2], "document array")
        assertValue(SceneParticleDefinitionParser.numericValue([1, "bad"]) == .scalar(1), "particle array scalar")
        assertValue(SceneParticleDefinitionParser.numericValue([1, "bad", 2]) == nil, "particle array rejects mixed vector")
        let material = SceneDocument.ShaderValue.projection(from: [1, "bad", 2])
        assertValue(material.valueKind == "unknown" && material.components == nil, "material array rejects mixed numeric")
        assertValue(SceneDirectionalLightDefinition.parse(["light": "ldirectional", "color": [1, 2, 3]])?.colorRGB == nil,
                    "lights continue to require authored text")
        assertValue(SceneDirectionalLightDefinition.parse(["light": "ldirectional", "color": ["value": ["value": "1 2 3"]]])?.colorRGB == nil,
                    "lights do not recursively unwrap")
        assertValue(SceneDocumentLoader.floatVector(["value": ["value": "1 2 3"]]) == [1, 2, 3], "document recursively unwraps")
        assertValue(SceneParticleDefinitionParser.numericValue(["value": ["value": "1 2 3"]]) == .vector([1, 2, 3]),
                    "particles recursively unwrap")
        count += 8
        print("\(count) authored numeric projections matched")
    }
}

import Foundation

@main enum SceneRuntimeLoopBoundProducerChecks {
    typealias Template = SceneResolvedMaterialTemplate
    typealias Value = SceneShaderAnnotationValue
    typealias Resolver = SceneResolvedMaterialRuntimeLoopBoundResolver

    static func declaration(_ name: String, _ line: Int, path: String = "fx/source",
                            type: String = "float", array: Int? = nil,
                            kind: SceneShaderContract.DeclarationKind = .uniform) -> SceneShaderActiveDeclaration {
        .init(sourcePath: path, declaration: .init(kind: kind, type: type, name: name,
            arraySuffix: array.map { "[\($0)]" }, arraySize: array, raw: "", line: line))
    }

    static func annotation(_ line: Int, _ value: Value, path: String = "fx/source",
                           marker: String? = nil) -> SceneShaderActiveAnnotation {
        .init(sourcePath: path, annotation: .init(marker: marker, value: .null, variantValue: value,
            raw: "", line: line))
    }

    static func producer(_ name: String, _ value: Double, keys: [String] = [],
                         extra: Double? = nil) -> Template.UniformDeclaration {
        let bits = [value.bitPattern] + (extra.map { [$0.bitPattern] } ?? [])
        return .init(name: name, value: .staticExact(.init(valueKind: "scalar",
             componentBitPatterns: bits, authoredBindingKeys: keys)))
    }

    static func verify() {
        let declarations = [
            declaration("size", 5, type: "lowp Float"), declaration("direct", 6),
            declaration("differentFile", 7), declaration("conflict", 8),
            declaration("invalid", 9), declaration("first", 10),
            declaration("dup", 11), declaration("dup", 12, path: "fx/include"),
            declaration("array", 13, array: 3), declaration("attribute", 15, kind: .attribute),
            declaration("water", 16), declaration("whitespace", 17),
            declaration("vector", 18, type: "vec2"), declaration("missing", 19),
            declaration("notIntegral", 20), declaration("negativeZero", 21),
            declaration("outsideLimit", 22), declaration("unicodeAlias", 27),
        ]
        let annotations = [
            annotation(5, .object(["material": .string("radius")])),
            annotation(5, .object(["material": .string("radius")])),
            annotation(5, .object(["material": .string("skip"), "combo": .string("X")])),
            annotation(7, .object(["material": .string("skip")]), path: "fx/wrong"),
            annotation(8, .object(["material": .string("radius")])),
            annotation(8, .object(["material": .string("direct")])),
            annotation(9, .object(["material": .string("  radius")])),
            annotation(16, .object(["material": .integer(8)])),
            annotation(16, .object(["material": .string("skip")]), marker: "[cOmBo]"),
            annotation(17, .object(["material": .string("one\u{7f}two")])),
            annotation(27, .object(["material": .string("e\u{301}")])),
            annotation(27, .object(["material": .string("é")])),
        ]
        let template = Template(uniformDeclarations: [
            producer("radius", 4, keys: ["first", "second"]), producer("direct", 3),
            producer("differentFile", 1), producer("conflict", 1),producer("invalid", 1),
            .init(name: "first", value: .dynamic(.init())), producer("first", 21),
            producer("dup", 2), producer("array", 1), producer("attribute", 1),
            producer("water", 5, extra: 5), producer("whitespace", 2),producer("vector", 3),
            producer("notIntegral", 2.5), producer("negativeZero", -0.0),
            producer("outsideLimit", 2147483648), producer("é", 7),
        ])
        let prepared = SceneShaderPreparedProgram(
            vertex: .init(stage: .vertex, activeAnnotations: annotations, activeDeclarations: declarations),
            fragment: .init(stage: .fragment, activeAnnotations: [], activeDeclarations: [declaration("direct", 30)]))
        let facts = Resolver.resolve(template: template, prepared: prepared)
        precondition(Set(facts.vertex.keys) == ["size","direct","differentFile","negativeZero","unicodeAlias"])
        precondition(Set(facts.fragment.keys) == ["direct"])
        precondition(facts.vertex["size"]?.producerName == "radius")
        precondition(facts.vertex["size"]?.producerBindingKeys == ["first", "second"])
        precondition(facts.vertex["size"]?.shaderBindingKeys == ["radius"])
        precondition(facts.vertex["size"]?.value == 4 && facts.vertex["size"]?.float32BitPattern == Float(4).bitPattern)
        precondition(facts.vertex["negativeZero"]?.float32BitPattern == 0x80000000)
        precondition(facts.vertex["differentFile"]?.value == 1 && facts.vertex["direct"]?.declarationLine == 6)
        precondition(facts.fragment["direct"]?.value == 3 && facts.fragment["direct"]?.declarationLine == 30)
        precondition(facts.fragment["direct"]?.stage == .fragment)
        precondition(facts.fragment["direct"]?.sourcePath == "fx/source")
        let unicode = facts.vertex["unicodeAlias"]!
        precondition(Array(unicode.producerName.utf8) == Array("é".utf8))
        precondition(Array(unicode.shaderBindingKeys[0].utf8) == Array("e\u{301}".utf8))
    }

    static func main() {
        verify()
        print("runtime loop producer checks passed")
    }
}

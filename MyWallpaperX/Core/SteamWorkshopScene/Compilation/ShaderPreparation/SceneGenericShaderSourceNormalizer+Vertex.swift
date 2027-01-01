import Foundation

nonisolated extension SceneGenericShaderSourceNormalizer {
    static func injectVertexMain(
        _ source: String,
        usesTargetPixelPosition: Bool,
        sourceRasterProjection: String?
    ) -> String? {
        let regex = try! NSRegularExpression(pattern: #"\bvoid\s+main\s*\(\s*\)\s*\{"#)
        let range = NSRange(source.startIndex..., in: source)
        guard regex.numberOfMatches(in: source, range: range) == 1 else { return nil }
        let positionExpression = usesTargetPixelPosition
            ? "(mwxPosition - vec2(0.5)) * mwxRenderSize"
            : "mwxPosition * 2.0 - vec2(1.0)"
        let entry = sourceRasterProjection == nil ? "main" : "mwxSourceAuthorVertex"
        let injected = regex.stringByReplacingMatches(
            in: source,
            range: range,
            withTemplate: """
void \(entry)() {
    vec2 mwxCoordinates[4] = vec2[4](
        mwxVertexCoordinates01.xy, mwxVertexCoordinates01.zw,
        mwxVertexCoordinates23.xy, mwxVertexCoordinates23.zw);
    vec2 a_TexCoord = mwxCoordinates[gl_VertexIndex];
    vec2 mwxPosition = vec2(a_TexCoord.x, 1.0 - a_TexCoord.y);
    vec3 a_Position = vec3(\(positionExpression), 0.0);
"""
        )
        guard let sourceRasterProjection else { return injected }
        return injected + """


void main() {
    \(entry)();
    gl_Position = \(sourceRasterProjection) * gl_Position;
}
"""
    }

    /// UV-driven geometry has already placed its vertices in the layer.
    /// A skinned source instead writes atlas space for the terminal mesh.
    static func meshVertex(_ source: String, buildsLayer: Bool, readsBones: Bool, projection: String?) -> String? {
        let position = buildsLayer
            ? (projection.map { "gl_Position = \($0) * gl_Position;" } ?? "")
            : "gl_Position = vec4(a_TexCoord.x * 2.0 - 1.0, 1.0 - a_TexCoord.y * 2.0, 0.0, 1.0);"
        let main = #"\bvoid\s+main\s*\(\s*(?:void\s*)?\)\s*\{"#
        guard let range = source.range(of: main, options: .regularExpression) else { return nil }
        let skin = readsBones ? """
        layout(location = 2) in uvec4 a_BlendIndices;
        layout(location = 3) in vec4 a_BlendWeights;
        layout(location = 4) in vec3 a_Normal;
        layout(location = 5) in vec4 a_Tangent4;
        layout(std430, set = 0, binding = 2) readonly buffer MWXSkin { mat4x3 g_Bones[]; };
        """ : ""
        return """
        \(skin)
        layout(location = 0) in vec3 a_Position;
        layout(location = 1) in vec2 a_TexCoord;
        \(source.replacingCharacters(in: range, with: "void mwxAtlasVertex() {"))
        void main() {
            mwxAtlasVertex();
            \(position)
        }
        """
    }

    /// Renames only the vertex output identities that would collide with
    /// a fragment uniform injected by the common std140 block.
    static func isolateVertexVaryings(
        _ body: String, declarations: [String], names: Set<String>, reserved: Set<String>
    ) -> (body: String, names: [String: String])? {
        let source = (declarations + [body]).joined(separator: "\n")
        let analysis = SceneAuthoredShaderSyntaxAnalyzer.analyzeForTypeConversions(
            lexerOutput: SceneAuthoredShaderLexer.lex(source: source, stage: .vertex), stage: .vertex
        )
        guard analysis.diagnostics.isEmpty, let unit = analysis.unit else { return nil }
        var taken = reserved.union(unit.defines.keys)
        taken.formUnion(unit.tokens.lazy.filter { $0.kind == .identifier }.map(\.text))
        var aliases: [String: String] = [:]
        var scalars = Array(body.unicodeScalars)
        var lineStarts = [0]
        for index in scalars.indices where scalars[index] == "\n" {
            lineStarts.append(index + 1)
        }
        var edits: [(range: Range<Int>, alias: String)] = []
        for name in names.sorted() {
            var alias = "mwxVarying_\(name)"
            while !taken.insert(alias).inserted { alias += "_" }
            aliases[name] = alias
            guard let references = SceneAuthoredShaderGlobalReferenceAnalyzer.exactReferenceIndices(name, in: unit)
            else { return nil }
            for index in references {
                let token = unit.tokens[index]
                let line = token.line - declarations.count - 1
                guard lineStarts.indices.contains(line) else { return nil }
                let offset = lineStarts[line] + token.column - 1
                let end = offset + name.unicodeScalars.count
                // A macro-expanded token can report the location of a different spelling.
                guard offset >= 0, end <= scalars.count,
                      scalars[offset..<end].elementsEqual(name.unicodeScalars) else { return nil }
                edits.append((offset..<end, alias))
            }
        }
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            scalars.replaceSubrange(edit.range, with: edit.alias.unicodeScalars)
        }
        return (String(String.UnicodeScalarView(scalars)), aliases)
    }
}

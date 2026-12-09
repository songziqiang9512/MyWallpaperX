import Foundation

/// Compares repeated parses of one authored source (memo hit) against parses of
/// distinct sources (memo miss). Full-regression only; no AppKit or GPU.
@main struct SceneAuthoredShaderParseReuseBenchmark {
    static func main() {
        let fragment = """
        uniform sampler2D g_Texture0;
        varying vec2 v_TexCoord;
        void main() {
            vec4 sampled = texture2D(g_Texture0, v_TexCoord);
            gl_FragColor = vec4(sampled.rgb, sampled.a);
        }
        """
        let iterations = 200
        _ = SceneAuthoredShaderFragmentSyntax.parse(fragment)
        let cachedStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations { _ = SceneAuthoredShaderFragmentSyntax.parse(fragment) }
        let cachedSeconds = CFAbsoluteTimeGetCurrent() - cachedStart

        let variants = (0..<iterations).map { "\(fragment)\n// variant \($0)" }
        _ = SceneAuthoredShaderFragmentSyntax.parse(variants[0])
        let uncachedStart = CFAbsoluteTimeGetCurrent()
        for variant in variants { _ = SceneAuthoredShaderFragmentSyntax.parse(variant) }
        let uncachedSeconds = CFAbsoluteTimeGetCurrent() - uncachedStart

        let result: [String: Any] = [
            "iterations": iterations,
            "cachedSeconds": cachedSeconds,
            "uncachedSeconds": uncachedSeconds,
            "speedup": uncachedSeconds / max(cachedSeconds, 1e-9),
        ]
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(data: data, encoding: .utf8)!)
    }
}

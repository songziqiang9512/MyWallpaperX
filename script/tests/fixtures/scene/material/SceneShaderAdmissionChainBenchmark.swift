import Foundation

/// Measures the authored-shader admission chain that asks several analyzers
/// about one source. The memo is shared by `SceneAuthoredShaderFragmentSyntax`,
/// so only the first analyzer in a chain pays the lex+parse cost.
@main struct SceneShaderAdmissionChainBenchmark {
    static func main() {
        let fragment = """
        uniform sampler2D g_Texture0;
        varying vec2 v_TexCoord;
        void main() {
            vec4 sampled = texture2D(g_Texture0, v_TexCoord);
            gl_FragColor = vec4(sampled.rgb, sampled.a);
        }
        """
        let iterations = 40

        func runChain(_ source: String) {
            _ = SceneAuthoredShaderSameAlphaReconstructedRGBFilterAnalyzer.analyze(fragmentSource: source)
            _ = SceneAuthoredShaderAlphaAttenuationAnalyzer.analyze(fragmentSource: source)
            _ = SceneAuthoredShaderSameSlotColorBlendAlphaUnionAnalyzer.analyze(fragmentSource: source)
            _ = SceneAuthoredShaderAssociatedOverBlendAnalyzer.analyze(fragmentSource: source)
            _ = SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(fragmentSource: source)
        }

        runChain(fragment)
        let sameStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations { runChain(fragment) }
        let sameSeconds = CFAbsoluteTimeGetCurrent() - sameStart

        let variants = (0..<iterations).map { "\(fragment)\n// chain \($0)" }
        runChain(variants[0])
        let distinctStart = CFAbsoluteTimeGetCurrent()
        for variant in variants { runChain(variant) }
        let distinctSeconds = CFAbsoluteTimeGetCurrent() - distinctStart

        let result: [String: Any] = [
            "iterations": iterations,
            "sameSourceSeconds": sameSeconds,
            "distinctSourceSeconds": distinctSeconds,
            "speedup": distinctSeconds / max(sameSeconds, 1e-9),
        ]
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(data: data, encoding: .utf8)!)
    }
}

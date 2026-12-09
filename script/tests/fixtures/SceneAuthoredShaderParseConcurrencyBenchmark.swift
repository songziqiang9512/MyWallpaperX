import Foundation

/// Concurrency pressure on the single-entry parse memo: eight threads either
/// repeat one source (lock-heavy, parse-free) or walk distinct sources (memo
/// thrash), and every result must equal the single-threaded reference.
@main struct SceneAuthoredShaderParseConcurrencyBenchmark {
    static func main() {
        let base = """
        uniform sampler2D g_Texture0;
        varying vec2 v_TexCoord;
        void main() {
            vec4 sampled = texture2D(g_Texture0, v_TexCoord);
            gl_FragColor = vec4(sampled.rgb, sampled.a * 0.5);
        }
        """
        let variants = (0..<8).map { "\(base)\n// concurrency variant \($0)" }
        let expectedTokens = variants.map { SceneAuthoredShaderFragmentSyntax.parse($0)?.tokens.count ?? -1 }
        let lock = NSLock()
        var mismatches = 0

        func measure(_ body: () -> Void) -> Double {
            let start = CFAbsoluteTimeGetCurrent()
            body()
            return CFAbsoluteTimeGetCurrent() - start
        }

        // Single-thread control: alternate eight sources for 50 rounds. The
        // memo holds one entry, so every parse is a miss except repeats.
        let single = measure {
            for _ in 0..<50 {
                for source in variants { _ = SceneAuthoredShaderFragmentSyntax.parse(source) }
            }
        }
        // Eight threads, each pinned to its own source: memo stays hot per
        // thread, so the lock comparison is the contended section.
        let distinct = measure {
            DispatchQueue.concurrentPerform(iterations: variants.count) { index in
                for _ in 0..<50 {
                    let unit = SceneAuthoredShaderFragmentSyntax.parse(variants[index])
                    if (unit?.tokens.count ?? -1) != expectedTokens[index] {
                        lock.lock(); mismatches += 1; lock.unlock()
                    }
                }
            }
        }
        // Eight threads all parsing the same source: pure lock ping-pong.
        let same = measure {
            DispatchQueue.concurrentPerform(iterations: variants.count) { _ in
                for _ in 0..<50 {
                    let unit = SceneAuthoredShaderFragmentSyntax.parse(base)
                    if (unit?.tokens.count ?? -1) != expectedTokens[0] {
                        lock.lock(); mismatches += 1; lock.unlock()
                    }
                }
            }
        }
        let result: [String: Any] = [
            "concurrencyCorrect": mismatches == 0,
            "singleSeconds": single,
            "distinctSeconds": distinct,
            "sameSeconds": same,
            "threads": variants.count,
            "callsPerThread": 50,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), encoding: .utf8)!)
        if mismatches != 0 { exit(1) }
    }
}

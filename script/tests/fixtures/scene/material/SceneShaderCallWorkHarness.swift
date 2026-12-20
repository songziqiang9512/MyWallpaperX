import Foundation

/// Exercises the production syntax and loop analysis without a Metal device.
@main enum SceneShaderCallWorkHarness {
    static func main() throws {
        let sources = try JSONDecoder().decode([String].self,
            from: FileHandle.standardInput.readDataToEndOfFile())
        let results = sources.map { source in
            let lexer = SceneAuthoredShaderLexer.lex(source: source, stage: .fragment)
            let bounded = SceneAuthoredShaderSyntaxAnalyzer.analyze(lexerOutput: lexer, stage: .fragment)
            let typeOnly = SceneAuthoredShaderSyntaxAnalyzer.analyzeForTypeConversions(
                lexerOutput: lexer, stage: .fragment)
            return [bounded, typeOnly].map { result -> [String] in
                if let unit = result.unit { return ["accepted", String(unit.staticLoopWork)] }
                return result.diagnostics.flatMap {
                    [$0.code.rawValue, $0.message, String($0.line ?? 0)]
                }
            }
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(results))
    }
}

import Foundation

nonisolated extension SceneResolvedMaterialPassEncoder {
    nonisolated enum PreparationFailure: Error, Equatable {
        case fragmentOutputRejected
        case targetRejected
        case uniformsRejected
        case bindingsRejected
        case compileStateKeyRejected
        case renderStateRejected
        case pipelineNotPrepared
        case libraryCompilationRejected(diagnostic: String)
        case vertexFunctionRejected
        case fragmentFunctionRejected
        case pipelineCompilationRejected(diagnostic: String)

        var code: String {
            switch self {
            case .fragmentOutputRejected: "fragment-output"
            case .targetRejected: "target"
            case .uniformsRejected: "uniforms"
            case .bindingsRejected: "bindings"
            case .compileStateKeyRejected: "compile-state-key"
            case .renderStateRejected: "render-state"
            case .pipelineNotPrepared: "pipeline-not-prepared"
            case .libraryCompilationRejected: "library-compilation"
            case .vertexFunctionRejected: "vertex-function"
            case .fragmentFunctionRejected: "fragment-function"
            case .pipelineCompilationRejected: "pipeline-compilation"
            }
        }

        var effectLocalPreEncodeReasonCode: String? {
            switch self {
            case .pipelineNotPrepared,
                 .libraryCompilationRejected,
                 .vertexFunctionRejected,
                 .fragmentFunctionRejected,
                 .pipelineCompilationRejected:
                "material-pass-preparation-\(code)"
            case .fragmentOutputRejected,
                 .targetRejected,
                 .uniformsRejected,
                 .bindingsRejected,
                 .compileStateKeyRejected,
                 .renderStateRejected:
                nil
            }
        }
    }
}

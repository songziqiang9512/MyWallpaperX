import Foundation

/// Builds the pure source-graph IR from the concrete Scene virtual filesystem.
nonisolated struct SceneShaderSourceGraphBuilder {
    nonisolated struct Limits: Equatable, Sendable {
        let maximumFileBytes: Int
        let maximumTotalBytes: Int
        let maximumNodes: Int
        let maximumIncludeDepth: Int

        nonisolated init(
            maximumFileBytes: Int = 512 * 1_024,
            maximumTotalBytes: Int = 8 * 1_024 * 1_024,
            maximumNodes: Int = 256,
            maximumIncludeDepth: Int = 64
        ) {
            self.maximumFileBytes = max(0, maximumFileBytes)
            self.maximumTotalBytes = max(0, maximumTotalBytes)
            self.maximumNodes = max(0, maximumNodes)
            self.maximumIncludeDepth = max(0, maximumIncludeDepth)
        }
    }

    private nonisolated struct State {
        typealias File = SceneShaderSourceResolver.ResolvedFile
        typealias Resolution = SceneShaderSourceResolver.Resolution
        typealias ResolutionSet = SceneShaderSourceResolver.ResolutionSet

        let limits: Limits
        let resolver: SceneShaderSourceResolver
        let resourceView: SceneResourceView
        let capturedRootStages: [SceneShaderSourceResolver.CapturedRootStage]
        let checkCancellation: (() throws -> Void)?
        var nodesByIdentity: [String: SceneShaderSourceGraph.Node] = [:]
        var edges: [SceneShaderSourceGraph.Edge] = []
        var completed: Set<String> = []
        var stack: [(path: String, identity: String)] = []
        var totalBytes = 0
        var resolutionsByPath: [String: ResolutionSet] = [:]
        var capturedByteCount = 0

        mutating func loadRoot(_ root: SceneShaderSourceGraph.RootRequest) throws {
            let request = safeRootRequest(root.virtualPath)
            let resolutionSet = try resolve(root.virtualPath)
            let resolution = resolutionSet.selected
            var outcome = outcome(for: resolution)
            var selected: File?
            if case let .resolved(file) = resolution {
                if admit(file) {
                    selected = file
                } else {
                    outcome = .graphBudgetExceeded
                }
            }
            var candidateEvidence: [SceneShaderSourceGraph.Candidate] = []
            appendCandidates(path: request, set: resolutionSet, to: &candidateEvidence)
            edges.append(edge(
                parent: nil,
                line: nil,
                request: request,
                candidates: candidateEvidence,
                outcome: outcome
            ))
            if let selected { try visit(selected, depth: 0) }
        }

        mutating func visit(_ file: File, depth: Int) throws {
            let identity = SceneShaderSourceResolver.identity(file.virtualPath)
            guard !completed.contains(identity) else { return }
            stack.append((file.virtualPath, identity))
            defer {
                stack.removeLast()
                completed.insert(identity)
            }

            let includes = file.parsedIncludes ?? SceneShaderContractSourceParser().parse(
                file.source,
                stageRelativePath: file.virtualPath
            ).includes
            for include in includes {
                let result = try resolveInclude(
                    request: include.relativePath,
                    parent: file.virtualPath,
                    line: include.line,
                    depth: depth
                )
                edges.append(result.edge)
                if let selected = result.selected {
                    try visit(selected, depth: depth + 1)
                }
            }
        }

        mutating func resolveInclude(
            request: String,
            parent: String,
            line: Int,
            depth: Int
        ) throws -> (edge: SceneShaderSourceGraph.Edge, selected: File?) {
            guard case let .paths(paths) = resolver.includeCandidatePaths(
                request: request,
                parentVirtualPath: parent
            ) else {
                return (edge(
                    parent: parent,
                    line: line,
                    request: "<invalid-path>",
                    candidates: [],
                    outcome: .failed(.invalidPath)
                ), nil)
            }
            guard depth < limits.maximumIncludeDepth else {
                let candidates = paths.flatMap { path in
                    resourceView.roots.map { root in
                        SceneShaderSourceGraph.Candidate(
                            virtualPath: path,
                            provenance: SceneShaderSourceResolver.provenance(root.source),
                            outcome: .graphBudgetExceeded
                        )
                    }
                }
                return (edge(
                    parent: parent,
                    line: line,
                    request: request,
                    candidates: candidates,
                    outcome: .graphBudgetExceeded
                ), nil)
            }

            var candidateEvidence: [SceneShaderSourceGraph.Candidate] = []
            var selected: File?
            var conflictingPath: String?
            var hardFailure: SceneShaderSourceGraph.ResourceFailure?
            // Both interpretations must still be read in order: a later hard
            // failure overrides a successful first source.
            for path in paths {
                let resolution = try resolve(path)
                appendCandidates(path: path, set: resolution, to: &candidateEvidence)
                switch resolution.selected {
                case let .resolved(file):
                    if let selected {
                        if file.rawSHA256 != selected.rawSHA256 { conflictingPath = file.virtualPath }
                    } else { selected = file }
                case let .failed(failure):
                    if hardFailure == nil, failure != .missing { hardFailure = failure }
                }
            }
            if let hardFailure {
                return (edge(
                    parent: parent,
                    line: line,
                    request: request,
                    candidates: candidateEvidence,
                    outcome: .failed(hardFailure)
                ), nil)
            }
            guard let selected else {
                return (edge(
                    parent: parent,
                    line: line,
                    request: request,
                    candidates: candidateEvidence,
                    outcome: .missing
                ), nil)
            }
            if let conflictingPath {
                return (edge(
                    parent: parent,
                    line: line,
                    request: request,
                    candidates: candidateEvidence,
                    outcome: .ambiguous(virtualPaths: [selected.virtualPath, conflictingPath])
                ), nil)
            }
            if let cycle = cyclePath(to: selected.virtualPath) {
                return (edge(
                    parent: parent,
                    line: line,
                    request: request,
                    candidates: candidateEvidence,
                    outcome: .cycle(virtualPaths: cycle)
                ), nil)
            }
            guard admit(selected) else {
                return (edge(
                    parent: parent,
                    line: line,
                    request: request,
                    candidates: candidateEvidence,
                    outcome: .graphBudgetExceeded
                ), nil)
            }
            return (edge(
                parent: parent,
                line: line,
                request: request,
                candidates: candidateEvidence,
                outcome: .resolved(virtualPath: selected.virtualPath)
            ), selected)
        }

        mutating func admit(_ file: File) -> Bool {
            let identity = SceneShaderSourceResolver.identity(file.virtualPath)
            if nodesByIdentity[identity] != nil { return true }
            guard nodesByIdentity.count < limits.maximumNodes,
                  file.byteCount <= limits.maximumTotalBytes - totalBytes else {
                return false
            }
            nodesByIdentity[identity] = .init(
                virtualPath: file.virtualPath,
                provenance: file.provenance,
                source: file.source,
                rawSHA256: file.rawSHA256,
                byteCount: file.byteCount
            )
            totalBytes += file.byteCount
            return true
        }

        mutating func resolve(_ path: String) throws -> ResolutionSet {
            try checkCancellation?()
            let key = SceneShaderSourceResolver.normalizedShaderVirtualPath(path) ?? path
            if let captured = resolutionsByPath[key] { return captured }
            let captured = try resolver.resolveWithEvidence(
                virtualPath: key, resourceView: resourceView,
                maximumBytes: limits.maximumFileBytes,
                capturedRootStage: capturedRootStages.first { $0.file.virtualPath.utf8.elementsEqual(key.utf8) },
                checkCancellation: checkCancellation)
            let byteCost: Int
            if case let .resolved(file) = captured.selected { byteCost = file.byteCount }
            else { byteCost = 0 }
            if resolutionsByPath.count < limits.maximumNodes,
               byteCost <= limits.maximumTotalBytes - capturedByteCount {
                resolutionsByPath[key] = captured
                capturedByteCount += byteCost
            }
            return captured
        }

        func cyclePath(to path: String) -> [String]? {
            let identity = SceneShaderSourceResolver.identity(path)
            guard let index = stack.firstIndex(where: { $0.identity == identity }) else { return nil }
            return stack[index...].map(\.path) + [path]
        }

        func appendCandidates(
            path: String,
            set: ResolutionSet,
            to output: inout [SceneShaderSourceGraph.Candidate]
        ) {
            for candidate in set.candidates {
                let outcome: SceneShaderSourceGraph.CandidateOutcome
                switch candidate.resolution {
                case let .resolved(file): outcome = .resolved(rawSHA256: file.rawSHA256)
                case let .failed(failure): outcome = .failed(failure)
                }
                output.append(.init(
                    virtualPath: path,
                    provenance: candidate.provenance,
                    outcome: outcome
                ))
            }
        }

        func outcome(for resolution: Resolution) -> SceneShaderSourceGraph.Outcome {
            switch resolution {
            case let .resolved(file): return .resolved(virtualPath: file.virtualPath)
            case .failed(.missing): return .missing
            case let .failed(failure): return .failed(failure)
            }
        }

        func safeRootRequest(_ request: String) -> String {
            SceneShaderSourceResolver.normalizedShaderVirtualPath(request) ?? "<invalid-path>"
        }

        func edge(
            parent: String?,
            line: Int?,
            request: String,
            candidates: [SceneShaderSourceGraph.Candidate],
            outcome: SceneShaderSourceGraph.Outcome
        ) -> SceneShaderSourceGraph.Edge {
            .init(
                parentVirtualPath: parent,
                line: line,
                request: request,
                candidates: candidates,
                outcome: outcome
            )
        }
    }

    let limits: Limits

    nonisolated init(limits: Limits = .init()) {
        self.limits = limits
    }

    nonisolated func build(
        roots: [SceneShaderSourceGraph.RootRequest],
        resourceView: SceneResourceView,
        capturedRootStages: [SceneShaderSourceResolver.CapturedRootStage] = [],
        checkCancellation: (() throws -> Void)? = nil
    ) throws -> SceneShaderSourceGraph {
        try checkCancellation?()
        let roots = roots.sorted {
            ($0.virtualPath.lowercased(), $0.label)
                < ($1.virtualPath.lowercased(), $1.label)
        }
        var state = State(
            limits: limits,
            resolver: SceneShaderSourceResolver(),
            resourceView: resourceView, capturedRootStages: capturedRootStages,
            checkCancellation: checkCancellation
        )
        for root in roots { try state.loadRoot(root) }
        let nodes = state.nodesByIdentity.values.sorted {
            ($0.virtualPath.lowercased(), $0.virtualPath)
                < ($1.virtualPath.lowercased(), $1.virtualPath)
        }
        let edges = state.edges.sorted(by: edgeOrder)
        let diagnostics = edges.flatMap(diagnostics)
        return .init(
            roots: roots,
            nodes: nodes,
            edges: edges,
            diagnostics: diagnostics,
            dependencySHA256: SceneShaderSourceGraph.dependencySHA256(
                nodes: nodes,
                edges: edges
            )
        )
    }

    nonisolated private func edgeOrder(
        _ lhs: SceneShaderSourceGraph.Edge,
        _ rhs: SceneShaderSourceGraph.Edge
    ) -> Bool {
        (lhs.parentVirtualPath ?? "", lhs.line ?? 0, lhs.request)
            < (rhs.parentVirtualPath ?? "", rhs.line ?? 0, rhs.request)
    }

    nonisolated private func diagnostics(
        _ edge: SceneShaderSourceGraph.Edge
    ) -> [SceneShaderSourceGraph.Diagnostic] {
        var result: [SceneShaderSourceGraph.Diagnostic] = []
        let code: SceneShaderSourceGraph.DiagnosticCode?
        switch edge.outcome {
        case .resolved: code = nil
        case .missing: code = .missing
        case .ambiguous: code = .ambiguous
        case .cycle: code = .cycle
        case .graphBudgetExceeded: code = .graphBudgetExceeded
        case let .failed(failure):
            code = .init(rawValue: failure.rawValue) ?? .unreadable
        }
        if let code { result.append(diagnostic(code, edge: edge, path: nil)) }

        return result
    }

    nonisolated private func diagnostic(
        _ code: SceneShaderSourceGraph.DiagnosticCode,
        edge: SceneShaderSourceGraph.Edge,
        path: String?
    ) -> SceneShaderSourceGraph.Diagnostic {
        .init(
            code: code,
            parentVirtualPath: edge.parentVirtualPath,
            line: edge.line,
            request: edge.request,
            candidateVirtualPath: path
        )
    }
}

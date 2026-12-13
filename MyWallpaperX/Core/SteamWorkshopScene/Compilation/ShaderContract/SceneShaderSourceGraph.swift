import CryptoKit
import Foundation

nonisolated struct SceneShaderLexicalLine {
    nonisolated enum SegmentKind { case code, quoted, blockComment, lineComment }
    nonisolated struct Segment { let kind: SegmentKind; var text: String }

    let segments: [Segment]

    var code: String {
        segments.map { segment in
            switch segment.kind {
            case .code, .quoted: segment.text
            case .blockComment:
                String(repeating: " ", count: segment.text.count)
            case .lineComment: ""
            }
        }.joined()
    }

    var lineCommentRaw: String? {
        segments.first { $0.kind == .lineComment }?.text
    }
}

nonisolated enum SceneShaderLexicalScanner {
    static func scan(_ line: String, inBlockComment: inout Bool) -> SceneShaderLexicalLine {
        if !inBlockComment, !line.isEmpty, line.utf8.allSatisfy({
            $0 < 128 && $0 != UInt8(ascii: "/") && $0 != UInt8(ascii: "\"") && $0 != UInt8(ascii: "'")
        }) {
            return .init(segments: [.init(kind: .code, text: line)])
        }
        var segments: [SceneShaderLexicalLine.Segment] = []
        var start = line.startIndex
        func emit(_ kind: SceneShaderLexicalLine.SegmentKind, to end: String.Index) {
            guard start < end else { return }
            let text = line[start..<end]
            if segments.last?.kind == kind {
                segments[segments.count - 1].text.append(contentsOf: text)
            } else {
                segments.append(.init(kind: kind, text: String(text)))
            }
            start = end
        }

        // Advance by Character as before, but copy only at segment boundaries.
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            let next = line.index(after: index)
            if inBlockComment {
                index = next
                if character == "*", next < line.endIndex, line[next] == "/" {
                    index = line.index(after: next)
                    emit(.blockComment, to: index)
                    inBlockComment = false
                }
                continue
            }
            if character == "/", next < line.endIndex {
                if line[next] == "/" {
                    emit(.code, to: index)
                    emit(.lineComment, to: line.endIndex)
                    break
                }
                if line[next] == "*" {
                    emit(.code, to: index)
                    index = line.index(after: next)
                    inBlockComment = true
                    continue
                }
            }
            if character == "\"" || character == "'" {
                emit(.code, to: index)
                var escaped = false
                repeat {
                    let value = line[index]
                    index = line.index(after: index)
                    if escaped { escaped = false }
                    else if value == "\\" { escaped = true }
                    else if value == character, index > next { break }
                } while index < line.endIndex
                emit(.quoted, to: index)
                continue
            }
            index = next
        }
        emit(inBlockComment ? .blockComment : .code, to: line.endIndex)
        return .init(segments: segments)
    }
}

nonisolated extension SceneShaderLexicalScanner {
    /// Only compiler includes and diagnostic pragmas are non-semantic here.
    /// Keep comments/line positions so the shared lexer still owns all tokens.
    static func compilerMetalSource(_ source: String) -> String? {
        var inBlock = false
        var lines: [String] = []
        for line in source.components(separatedBy: "\n") {
            let scanned = scan(line, inBlockComment: &inBlock)
            let visible = scanned.segments.filter { $0.kind == .code || $0.kind == .quoted }
                .map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if visible.hasPrefix("#") {
                guard visible.range(of: #"^#include\s*<(?:metal_stdlib|simd/simd\.h)>\s*$"#,
                    options: .regularExpression) != nil
                    || visible.range(of: #"^#pragma\s+clang\s+diagnostic\s+ignored\s+\"-W[A-Za-z0-9_-]+\"\s*$"#,
                        options: .regularExpression) != nil else { return nil }
                lines.append(scanned.segments.map { segment in
                    if segment.kind == .code || segment.kind == .quoted {
                        return segment.text.unicodeScalars.map { $0 == "\r" ? "\r" : " " }.joined()
                    }
                    return segment.text
                }.joined())
            } else { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }
}

nonisolated enum SceneShaderContractPath {
    nonisolated static func normalizedRelativePath(
        base: String,
        path: String
    ) -> String? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.hasPrefix("/") else { return nil }

        var components = base.split(separator: "/").map(String.init)
        for component in normalized.split(separator: "/", omittingEmptySubsequences: false) {
            switch component {
            case "", ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default: components.append(String(component))
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }

}

nonisolated enum SceneShaderMetadataIdentity {
    static func annotation(
        _ value: SceneShaderContract.Annotation,
        path: String
    ) -> String {
        [path.lowercased(), String(value.line), value.raw]
            .joined(separator: "\u{1f}")
    }

    static func declaration(
        _ value: SceneShaderContract.Declaration,
        path: String
    ) -> String {
        [
            path.lowercased(), String(value.line), value.kind.rawValue,
            value.type, value.name, value.arraySuffix ?? "",
            value.arraySize.map(String.init) ?? "", value.raw,
        ].joined(separator: "\u{1f}")
    }
}

/// A deterministic, read-only snapshot of authored shader sources and includes.
/// Diagnostics are a complete census; the preprocessor decides which include
/// edges are active and therefore fatal for a particular variant.
nonisolated struct SceneShaderSourceGraph: Codable, Equatable, Sendable {
    private nonisolated struct DependencyNode: Encodable {
        let virtualPath: String
        let provenance: Provenance
        let rawSHA256: String
        let byteCount: Int
    }

    private nonisolated struct DependencyPayload: Encodable {
        let nodes: [DependencyNode]
        let edges: [Edge]
    }

    nonisolated enum Provenance: String, Codable, Equatable, Hashable, Sendable {
        case package
        case loose
        case stock
    }

    nonisolated enum ResourceFailure: String, Codable, Equatable, Sendable {
        case invalidPath
        case missing
        case symlinkEscape
        case unreadable
        case invalidUTF8
        case fileTooLarge
        case sourceChanged
    }

    nonisolated struct RootRequest: Codable, Equatable, Sendable {
        let label: String
        let virtualPath: String
    }

    nonisolated struct Node: Codable, Equatable, Sendable {
        let virtualPath: String
        let provenance: Provenance
        let source: String
        let rawSHA256: String
        let byteCount: Int
    }

    nonisolated enum CandidateOutcome: Codable, Equatable, Sendable {
        case resolved(rawSHA256: String)
        case failed(ResourceFailure)
        case graphBudgetExceeded
    }

    nonisolated struct Candidate: Codable, Equatable, Sendable {
        let virtualPath: String
        let provenance: Provenance
        let outcome: CandidateOutcome
    }

    nonisolated enum Outcome: Codable, Equatable, Sendable {
        case resolved(virtualPath: String)
        case missing
        case ambiguous(virtualPaths: [String])
        case cycle(virtualPaths: [String])
        case failed(ResourceFailure)
        case graphBudgetExceeded
    }

    nonisolated struct Edge: Codable, Equatable, Sendable {
        let parentVirtualPath: String?
        let line: Int?
        let request: String
        let candidates: [Candidate]
        let outcome: Outcome
    }

    nonisolated enum DiagnosticCode: String, Codable, Equatable, Sendable {
        case missing
        case ambiguous
        case cycle
        case invalidPath
        case symlinkEscape
        case unreadable
        case invalidUTF8
        case fileTooLarge
        case sourceChanged
        case graphBudgetExceeded
        /// Legacy serialized evidence; new graphs do not read shadowed roots.
        case shadowedRootContentConflict
    }

    nonisolated struct Diagnostic: Codable, Equatable, Sendable {
        let code: DiagnosticCode
        let parentVirtualPath: String?
        let line: Int?
        let request: String
        let candidateVirtualPath: String?
    }

    let roots: [RootRequest]
    let nodes: [Node]
    let edges: [Edge]
    let diagnostics: [Diagnostic]
    let dependencySHA256: String

    nonisolated var recomputedDependencySHA256: String {
        Self.dependencySHA256(nodes: nodes, edges: edges)
    }

    nonisolated static func dependencySHA256(
        nodes: [Node],
        edges: [Edge]
    ) -> String {
        let payload = DependencyPayload(
            nodes: nodes.map {
                .init(
                    virtualPath: $0.virtualPath,
                    provenance: $0.provenance,
                    rawSHA256: $0.rawSHA256,
                    byteCount: $0.byteCount
                )
            },
            edges: edges
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // The payload is a fixed projection of strings, enums and counts; the
        // encoder has no failing case for it, and an empty-data digest would
        // collapse every graph onto one dependency identity.
        let data = try! encoder.encode(payload)
        return SHA256.hash(data: data).map {
            String(format: "%02x", $0)
        }.joined()
    }

    nonisolated func node(at virtualPath: String) -> Node? {
        let identity = Self.identity(virtualPath)
        return nodes.first { Self.identity($0.virtualPath) == identity }
    }

    nonisolated func edge(parentVirtualPath: String, line: Int) -> Edge? {
        let identity = Self.identity(parentVirtualPath)
        return edges.first {
            $0.line == line && $0.parentVirtualPath.map(Self.identity) == identity
        }
    }

    nonisolated func provenances(at virtualPaths: [String]) -> Set<Provenance> {
        Set(virtualPaths.compactMap { node(at: $0)?.provenance })
    }

    nonisolated private static func identity(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").lowercased()
    }
}

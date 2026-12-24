import Foundation

/// Shared model alias identity. This preserves the authored-model matching
/// contract; safe VFS path admission and resource resolution remain separate.
nonisolated struct SceneModelResourceIdentity: Hashable, Sendable {
    let value: String

    init(_ path: String) {
        // Without U+005C there is no slash substitution to perform.
        let slashNormalized = path.utf8.contains(UInt8(ascii: "\\"))
            ? path.replacingOccurrences(of: "\\", with: "/") : path
        value = slashNormalized.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
    }
}

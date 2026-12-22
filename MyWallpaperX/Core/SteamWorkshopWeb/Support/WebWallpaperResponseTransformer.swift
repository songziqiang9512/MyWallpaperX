//
//  WebWallpaperResponseTransformer.swift
//  MyWallpaperX
//

import Foundation

enum WebWallpaperResponseTransformer {
    private static let utf8Signature: [UInt8] = [0xef, 0xbb, 0xbf]

    enum Kind: Equatable {
        case html, css, passthrough

        init(pathExtension: String) {
            switch pathExtension.lowercased() {
            case "html", "htm": self = .html
            case "css": self = .css
            default: self = .passthrough
            }
        }
    }

    static func transform(_ data: Data, fileURL: URL) -> Data {
        transform(data, kind: Kind(pathExtension: fileURL.pathExtension))
    }

    static func transform(_ data: Data, kind: Kind) -> Data {
        var lastHTMLLink: Int?
        switch kind {
        case .html:
            lastHTMLLink = WebWallpaperHTMLTransformer.lastLinkByteOffset(in: data)
            guard lastHTMLLink != nil else { return data }
        case .css:
            guard WebWallpaperCSSImportTransformer.mayContainImport(in: data) else { return data }
        case .passthrough: return data
        }
        let hasSignature = data.starts(with: Self.utf8Signature)
        // Decode the content only. Swift's strict decoder does not consume an
        // additional authored U+FEFF if it follows the file signature.
        let source = hasSignature
            ? String(validating: data.dropFirst(Self.utf8Signature.count), as: UTF8.self)
            : String(data: data, encoding: .utf8)
        guard let source else { return data }
        let transformed: String
        if let lastHTMLLink {
            transformed = WebWallpaperHTMLTransformer.transform(source, lastLinkByteOffset: lastHTMLLink)
        } else {
            transformed = WebWallpaperCSSImportTransformer.transform(source)
        }
        guard transformed != source else { return data }
        guard hasSignature else { return transformed.data(using: .utf8) ?? data }
        // The signature carries the original encoding even when there is no
        // charset declaration, and takes priority over a conflicting one.
        var encoded = Data(Self.utf8Signature)
        encoded.append(contentsOf: transformed.utf8)
        return encoded
    }

    static func supportsTransformation(for fileURL: URL) -> Bool {
        Kind(pathExtension: fileURL.pathExtension) != .passthrough
    }
}

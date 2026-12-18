//
//  WebWallpaperResponseTransformer.swift
//  MyWallpaperX
//

import Foundation

enum WebWallpaperResponseTransformer {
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
        guard let source = String(data: data, encoding: .utf8) else { return data }
        let transformed: String
        if let lastHTMLLink {
            transformed = WebWallpaperHTMLTransformer.transform(source, lastLinkByteOffset: lastHTMLLink)
        } else {
            transformed = WebWallpaperCSSImportTransformer.transform(source)
        }
        guard transformed != source else { return data }
        return transformed.data(using: .utf8) ?? data
    }

    static func supportsTransformation(for fileURL: URL) -> Bool {
        Kind(pathExtension: fileURL.pathExtension) != .passthrough
    }
}

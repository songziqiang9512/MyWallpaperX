//
//  WebWallpaperResponseTransformer.swift
//  MyWallpaperX
//

import Foundation

enum WebWallpaperResponseTransformer {
    static func transform(_ data: Data, fileURL: URL) -> Data {
        let type = fileURL.pathExtension.lowercased()
        switch type {
        case "html", "htm":
            guard WebWallpaperHTMLTransformer.mayContainLink(in: data) else { return data }
        case "css":
            guard WebWallpaperCSSImportTransformer.mayContainImport(in: data) else { return data }
        default: return data
        }
        guard let source = String(data: data, encoding: .utf8) else { return data }
        let transformed: String
        if type == "css" {
            transformed = WebWallpaperCSSImportTransformer.transform(source)
        } else {
            transformed = WebWallpaperHTMLTransformer.transform(source)
        }
        guard transformed != source else { return data }
        return transformed.data(using: .utf8) ?? data
    }

    static func supportsTransformation(for fileURL: URL) -> Bool {
        ["html", "htm", "css"].contains(fileURL.pathExtension.lowercased())
    }
}

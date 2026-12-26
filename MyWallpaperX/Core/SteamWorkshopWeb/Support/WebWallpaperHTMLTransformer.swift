//
//  WebWallpaperHTMLTransformer.swift
//  MyWallpaperX
//

import Foundation

enum WebWallpaperHTMLTransformer {
    private struct Attribute {
        let value: String?
        let valueRange: NSRange?
    }

    private enum RawTextTag: String {
        case iframe, noembed, noframes, noscript, plaintext
        case script, style, textarea, title, xmp

        static func at(_ start: Int, length: Int, in source: NSString) -> Self? {
            switch (length, source.character(at: start) | 0x20) {
            case (3, 120): return source.prefixAt("xmp", start) ? .xmp : nil
            case (5, 115): return source.prefixAt("style", start) ? .style : nil
            case (5, 116): return source.prefixAt("title", start) ? .title : nil
            case (6, 105): return source.prefixAt("iframe", start) ? .iframe : nil
            case (6, 115): return source.prefixAt("script", start) ? .script : nil
            case (7, 110): return source.prefixAt("noembed", start) ? .noembed : nil
            case (8, 110):
                if source.prefixAt("noframes", start) { return .noframes }
                return source.prefixAt("noscript", start) ? .noscript : nil
            case (8, 116): return source.prefixAt("textarea", start) ? .textarea : nil
            case (9, 112): return source.prefixAt("plaintext", start) ? .plaintext : nil
            default: return nil
            }
        }
    }

    static func lastLinkByteOffset(in data: Data) -> Int? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.count >= 5, let start = bytes.baseAddress else { return nil }
            let end = start + bytes.count - 4
            var cursor = start
            var lastOffset: Int?
            while cursor < end,
                  let match = memchr(cursor, 60, end - cursor) {
                cursor = UnsafeRawPointer(match) + 1
                // The parser accepts ASCII tag names. Its existing pass owns
                // the rest of the name, quoting, comments and raw text.
                if cursor.load(as: UInt8.self) | 0x20 == 108,
                   cursor.load(fromByteOffset: 1, as: UInt8.self) | 0x20 == 105,
                   cursor.load(fromByteOffset: 2, as: UInt8.self) | 0x20 == 110,
                   cursor.load(fromByteOffset: 3, as: UInt8.self) | 0x20 == 107 {
                    lastOffset = UnsafeRawPointer(match) - start
                }
            }
            return lastOffset
        }
    }

    static func transform(_ html: String, lastLinkByteOffset: Int = .max) -> String {
        let source = html as NSString
        var rewritten: String?
        var copiedThrough = 0
        forEachLinkTag(in: source, lastLinkByteOffset: lastLinkByteOffset,
                       lastBangCloseByteOffset: { lastBangCloseByteOffset(in: html, before: lastLinkByteOffset) }) { range in
            guard let link = rewriteLinkTag(source.substring(with: range)) else { return }
            if rewritten == nil { rewritten = "" }
            rewritten?.append(source.substring(with: NSRange(location: copiedThrough, length: range.location - copiedThrough)))
            rewritten?.append(link)
            copiedThrough = NSMaxRange(range)
        }
        guard var rewritten else { return html }
        rewritten += source.substring(from: copiedThrough)
        return rewritten
    }

    private static func forEachLinkTag(
        in source: NSString, lastLinkByteOffset: Int, lastBangCloseByteOffset: () -> Int, _ visit: (NSRange) -> Void
    ) {
        // Like the link offset, this byte position bounds the UTF-16 position.
        lazy var bangCloseLimit = lastBangCloseByteOffset()
        var nextBangClose = NSRange(location: -1, length: 0)
        var cursor = 0
        var rawTextElementName: RawTextTag?

        // A UTF-8 start offset is an upper bound on the UTF-16 position.
        // Bound searches for candidate starts, not parsing an actual tag. In
        // particular, a closing raw-text tag after the bound cannot expose a link.
        let searchEnd = lastLinkByteOffset < source.length ? lastLinkByteOffset + 1 : source.length
        while cursor < searchEnd {
            if let rawName = rawTextElementName {
                if rawName == .plaintext { break }
                guard let closingOffset = rawTextClosingOffset(
                    named: rawName.rawValue,
                    in: source,
                    from: cursor,
                    before: searchEnd
                ) else {
                    break
                }
                cursor = consumeTag(in: source, at: closingOffset)
                    .map { NSMaxRange($0.range) } ?? closingOffset + 2
                rawTextElementName = nil
                continue
            }

            let nextRange = NSRange(location: cursor, length: searchEnd - cursor)
            let lessThan = source.range(of: "<", options: [], range: nextRange).location
            guard lessThan != NSNotFound else { break }

            if WebWallpaperTextMatching.hasPrefix("<!--", in: source, at: lessThan, caseInsensitive: false) {
                let start = lessThan + 4
                // WebKit accepts both abrupt empty-comment endings. Never
                // scan later markup to find '-->' for an already closed comment.
                if start < source.length, source.character(at: start) == 62 {
                    cursor = start + 1
                    continue
                }
                if start + 1 < source.length, source.character(at: start) == 45,
                   source.character(at: start + 1) == 62 {
                    cursor = start + 2
                    continue
                }
                let searchRange = NSRange(location: start, length: source.length - start)
                var commentEnd = source.range(of: "-->", options: [], range: searchRange)
                if start < searchEnd, start <= bangCloseLimit {
                    // Advance this search only when the parser passes the previous
                    // match. A match in a script or attribute must not close a comment.
                    if nextBangClose.location < start {
                        nextBangClose = source.range(of: "--!>", options: .literal,
                            range: NSRange(location: start, length: searchEnd - start))
                    }
                    if nextBangClose.location < commentEnd.location {
                        commentEnd = nextBangClose
                    }
                }
                guard commentEnd.location != NSNotFound else { break }
                cursor = NSMaxRange(commentEnd)
                continue
            }

            guard let tag = consumeTag(in: source, at: lessThan) else {
                cursor = lessThan + 1
                continue
            }
            cursor = NSMaxRange(tag.range)
            if tag.isLink { visit(tag.range) }
            rawTextElementName = tag.rawText
        }
    }

    private static func lastBangCloseByteOffset(in html: String, before byteOffset: Int) -> Int {
        html.utf8.withContiguousStorageIfAvailable { bytes -> Int in
            let count = min(bytes.count, byteOffset)
            guard count >= 4, let base = bytes.baseAddress else { return -1 }
            var last = -1
            var cursor = base + 2
            let end = base + count - 1
            while cursor < end, let found = memchr(cursor, 33, end - cursor) {
                let bang = found.assumingMemoryBound(to: UInt8.self)
                if bang[-2] == 45, bang[-1] == 45, bang[1] == 62 { last = base.distance(to: UnsafePointer(bang)) - 2 }
                cursor = UnsafePointer(bang) + 1
            }
            return last
        } ?? Int.max
    }

    private static func consumeTag(
        in source: NSString,
        at offset: Int
    ) -> (range: NSRange, isLink: Bool, rawText: RawTextTag?)? {
        guard offset < source.length, source.character(at: offset) == 60 else { return nil }
        var index = offset + 1
        guard index < source.length else { return nil }

        let firstCharacter = source.character(at: index)
        if firstCharacter == 33 || firstCharacter == 63 {
            guard let end = tagClosingOffset(in: source, from: index + 1) else { return nil }
            return (NSRange(location: offset, length: end - offset + 1), false, nil)
        }

        let isClosing = firstCharacter == 47
        if isClosing { index += 1 }
        let length = source.length
        guard index < length else { return nil }
        let initialLetter = source.character(at: index) | 0x20
        guard (97...122).contains(initialLetter) else {
            // A non-letter after '<' does not start an element. Keep the existing
            // handling of other closers, outside normal element tag scanning.
            guard isClosing, let end = tagClosingOffset(in: source, from: index) else { return nil }
            return (NSRange(location: offset, length: end - offset + 1), false, nil)
        }
        let nameStart = index
        index += 1
        while index < length, isTagNameCharacter(source.character(at: index)) { index += 1 }
        let nameEnd = index
        // A punctuation or Unicode suffix is still part of an HTML tag name.
        while index < length, !isTagBoundary(source.character(at: index)) { index += 1 }
        guard let end = elementTagClosingOffset(in: source, from: index, before: length) else {
            // An unfinished element tag, including any quoted value, runs through EOF.
            return (NSRange(location: offset, length: length - offset), false, nil)
        }
        let range = NSRange(location: offset, length: end - offset + 1)
        guard !isClosing, nameEnd == index else { return (range, false, nil) }
        let nameLength = nameEnd - nameStart
        if nameLength == 4 && source.prefixAt("link", nameStart) { return (range, true, nil) }
        return (range, false, RawTextTag.at(nameStart, length: nameLength, in: source))
    }

    private static func tagClosingOffset(in source: NSString, from offset: Int) -> Int? {
        var index = offset
        var quote: unichar?
        while index < source.length {
            let character = source.character(at: index)
            if let activeQuote = quote {
                if character == activeQuote { quote = nil }
            } else if character == 34 || character == 39 {
                quote = character
            } else if character == 62 {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func elementTagClosingOffset(in source: NSString, from offset: Int, before length: Int) -> Int? {
        var index = offset
        var hasAttributeName = false
        while index < length {
            let character = source.character(at: index)
            if character == 62 { return index }
            index += 1
            if character == 47 {
                hasAttributeName = false
            } else if character == 61, hasAttributeName {
                // A quote is a delimiter only at the start of an attribute value.
                while index < length, isWhitespace(source.character(at: index)) { index += 1 }
                guard index < length else { return nil }
                let first = source.character(at: index)
                if first == 34 || first == 39 {
                    index += 1
                    while index < length, source.character(at: index) != first { index += 1 }
                    guard index < length else { return nil }
                    index += 1
                } else {
                    while index < length {
                        let value = source.character(at: index)
                        if value == 62 { return index }
                        if isWhitespace(value) { break }
                        index += 1
                    }
                }
                hasAttributeName = false
            } else if !hasAttributeName, !isWhitespace(character) {
                hasAttributeName = true
            }
        }
        return nil
    }

    private static func rawTextClosingOffset(
        named name: String,
        in source: NSString,
        from offset: Int,
        before searchEnd: Int
    ) -> Int? {
        let needle = "</\(name)"
        var searchStart = offset
        while searchStart < searchEnd {
            let searchRange = NSRange(location: searchStart, length: searchEnd - searchStart)
            let match = source.range(of: needle, options: [.caseInsensitive], range: searchRange)
            guard match.location != NSNotFound else { return nil }
            let boundary = NSMaxRange(match)
            // Foundation can fold Unicode letters (such as long s), but
            // HTML raw-text and RCDATA end tags only fold ASCII letters.
            if match.length == needle.utf8.count,
               (boundary >= source.length || isTagBoundary(source.character(at: boundary))),
               name.utf8.enumerated().allSatisfy({ offset, letter in
                   source.character(at: match.location + 2 + offset) | 0x20 == UInt16(letter)
               }) {
                return match.location
            }
            searchStart = match.location + 2
        }
        return nil
    }

    private static func rewriteLinkTag(_ tag: String) -> String? {
        guard let (attributes, terminalAttributeIsUnquoted) = parseAttributes(in: tag),
              let hrefAttribute = attributes["href"],
              let href = hrefAttribute.value,
              let hrefValueRange = hrefAttribute.valueRange,
              let relAttribute = attributes["rel"],
              let rel = relAttribute.value,
              let relValueRange = relAttribute.valueRange else {
            return nil
        }

        let relTokens = rel.utf8.split { isWhitespace(UInt16($0)) }
            .map { String(decoding: $0, as: UTF8.self) }
        let loweredTokens = relTokens.map { $0.lowercased() }
        guard loweredTokens.contains("stylesheet"),
              !loweredTokens.contains("alternate"),
              !loweredTokens.contains("preload"),
              attributes["disabled"] == nil,
              attributes["media"] == nil,
              attributes["as"] == nil,
              attributes["data-mwx-deferred-stylesheet"] == nil,
              attributes["onload"] == nil,
              attributes["onerror"] == nil else {
            return nil
        }
        if let type = attributes["type"]?.value,
           type.caseInsensitiveCompare("text/css") != .orderedSame {
            return nil
        }
        let normalizedGoogleFontHref = normalizedGoogleFontHref(href)
        guard normalizedGoogleFontHref != nil || shouldDeferExplicitly(
            href: href,
            attributes: attributes
        ) else {
            return nil
        }

        let deferredRel = zip(relTokens, loweredTokens)
            .map { $0.1 == "stylesheet" ? "preload" : $0.0 }
            .joined(separator: " ")
        let originalRel = relTokens.joined(separator: " ")
        let mutableTag = NSMutableString(string: tag)
        var replacements = [(range: relValueRange, value: deferredRel)]
        if let normalizedGoogleFontHref, normalizedGoogleFontHref != href {
            replacements.append((range: hrefValueRange, value: normalizedGoogleFontHref))
        }
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            mutableTag.replaceCharacters(in: replacement.range, with: replacement.value)
        }
        // An adjacent slash belongs to the final unquoted attribute, not to the tag closing syntax.
        let closingWidth = !terminalAttributeIsUnquoted && mutableTag.hasSuffix("/>") ? 2 : 1
        let closingOffset = mutableTag.length - closingWidth
        let marker = " as=\"style\" data-mwx-deferred-stylesheet=\"\(escapeAttribute(originalRel))\""
        mutableTag.insert(marker, at: closingOffset)
        return mutableTag as String
    }

    private static func parseAttributes(in tag: String) -> ([String: Attribute], terminalAttributeIsUnquoted: Bool)? {
        let source = tag as NSString
        guard source.length >= 6,
              WebWallpaperTextMatching.hasPrefix("<link", in: source, at: 0, caseInsensitive: true) else {
            return nil
        }

        var attributes: [String: Attribute] = [:]
        var terminalAttributeIsUnquoted = false
        var index = 5
        let contentEnd = source.length - 1
        while index < contentEnd {
            while index < contentEnd, isWhitespace(source.character(at: index)) { index += 1 }
            if index >= contentEnd || source.character(at: index) == 47 { break }

            let nameStart = index
            while index < contentEnd, isAttributeNameCharacter(source.character(at: index)) {
                index += 1
            }
            guard index > nameStart else { return nil }
            let nameRange = NSRange(location: nameStart, length: index - nameStart)
            let name = source.substring(with: nameRange).lowercased()
            guard attributes[name] == nil else { return nil }

            while index < contentEnd, isWhitespace(source.character(at: index)) { index += 1 }
            guard index < contentEnd, source.character(at: index) == 61 else {
                attributes[name] = Attribute(value: nil, valueRange: nil)
                continue
            }

            index += 1
            while index < contentEnd, isWhitespace(source.character(at: index)) { index += 1 }
            guard index < contentEnd else { return nil }
            let quote = source.character(at: index)
            let valueStart: Int
            let valueEnd: Int
            if quote == 34 || quote == 39 {
                valueStart = index + 1
                index = valueStart
                while index < contentEnd, source.character(at: index) != quote { index += 1 }
                guard index < contentEnd else { return nil }
                valueEnd = index
                index += 1
            } else {
                valueStart = index
                while index < contentEnd, !isWhitespace(source.character(at: index)) {
                    let character = source.character(at: index)
                    guard character != 34, character != 39, character != 60,
                          character != 61, character != 62, character != 96 else {
                        return nil
                    }
                    index += 1
                }
                valueEnd = index
                guard valueEnd > valueStart else { return nil }
                terminalAttributeIsUnquoted = valueEnd == contentEnd
            }
            let valueRange = NSRange(location: valueStart, length: valueEnd - valueStart)
            attributes[name] = Attribute(
                value: source.substring(with: valueRange),
                valueRange: valueRange
            )
        }
        return (attributes, terminalAttributeIsUnquoted)
    }

    private static func normalizedGoogleFontHref(_ href: String) -> String? {
        let normalizedHref: String
        if href.hasPrefix("//") {
            normalizedHref = "https:\(href)"
        } else if href.range(of: "http://", options: [.anchored, .caseInsensitive]) != nil {
            normalizedHref = "https://\(href.dropFirst(7))"
        } else if href.range(of: "https://", options: [.anchored, .caseInsensitive]) != nil {
            normalizedHref = "https://\(href.dropFirst(8))"
        } else {
            return nil
        }
        guard let components = URLComponents(string: normalizedHref),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "fonts.googleapis.com" else {
            return nil
        }
        return normalizedHref
    }

    private static func shouldDeferExplicitly(
        href: String,
        attributes: [String: Attribute]
    ) -> Bool {
        guard attributes["data-mwx-defer-stylesheet"] != nil,
              let url = URL(string: href),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return false
        }
        return true
    }

    private static func escapeAttribute(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func isWhitespace(_ character: unichar) -> Bool {
        character == 9 || character == 10 || character == 12 || character == 13 || character == 32
    }

    private static func isTagNameCharacter(_ character: unichar) -> Bool {
        isASCIIAlphaNumeric(character) || character == 45 || character == 58
    }

    private static func isAttributeNameCharacter(_ character: unichar) -> Bool {
        !isWhitespace(character) &&
            character != 34 && character != 39 && character != 47 &&
            character != 60 && character != 61 && character != 62 && character != 96
    }

    private static func isTagBoundary(_ character: unichar) -> Bool {
        isWhitespace(character) || character == 47 || character == 62
    }

    private static func isASCIIAlphaNumeric(_ character: unichar) -> Bool {
        (character >= 48 && character <= 57) ||
            (character >= 65 && character <= 90) ||
            (character >= 97 && character <= 122)
    }
}

private extension NSString {
    func prefixAt(_ needle: StaticString, _ start: Int) -> Bool {
        needle.withUTF8Buffer { letters in
            for offset in 0..<letters.count where (character(at: start + offset) | 0x20) != UInt16(letters[offset]) {
                return false
            }
            return true
        }
    }
}

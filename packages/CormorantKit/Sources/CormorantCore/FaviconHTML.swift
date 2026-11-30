import Foundation

extension FaviconSelector {
    /// The icon links in a page's HTML, read without a web view (for a site whose page isn't open
    /// here): every `<link>` whose rel mentions an icon, as `FaviconStore`'s script reads them from a
    /// loaded page, at most 32. Only the head is read, with comments, scripts and styles taken out
    /// first, and `href`s are resolved against `<base href>` if there is one, else `baseURL`.
    public static func links(inHTML html: String, baseURL: URL) -> [FaviconCandidate] {
        // Comments and scripts first: a "<body" or "</head>" in one doesn't end the head. Each pattern
        // runs in linear time, even on a hostile page (unclosed tags, a head of nothing but "<link").
        var text = html.replacing(/<!--[\s\S]*?(-->|$)/, with: "")
        for tag in [/(?i)<script\b[\s\S]*?(<\/script\s*>|$)/, /(?i)<style\b[\s\S]*?(<\/style\s*>|$)/,
                    /(?i)<template\b[\s\S]*?(<\/template\s*>|$)/] {
            text = text.replacing(tag, with: "")
        }
        if let end = text.range(of: #"</head\s*>|<body[\s>]"#, options: [.regularExpression, .caseInsensitive]) {
            text = String(text[..<end.lowerBound])
        }

        var base = baseURL
        var sawBase = false
        var candidates: [FaviconCandidate] = []
        // `[^<>]`, not `[^>]`: with no ">" after it, each "<link" would otherwise scan to the end.
        for tag in text.matches(of: /(?i)<(base|link)\b([^<>]*)>/) {
            let attributes = Self.attributes(in: String(tag.output.2))
            if tag.output.1.lowercased() == "base" {
                // Only the first <base href> counts, as in a browser.
                if !sawBase, let href = attributes["href"] {
                    sawBase = true
                    if let url = Self.resolve(href, against: baseURL) { base = url }
                }
                continue
            }
            guard let rel = attributes["rel"], rel.lowercased().contains("icon"),
                  let href = attributes["href"], let url = Self.resolve(href, against: base) else { continue }
            candidates.append(FaviconCandidate(url: url, rel: rel, sizes: attributes["sizes"], type: attributes["type"]))
            if candidates.count == 32 { break }
        }
        return candidates
    }

    /// A tag's attributes, names lowercased, values with their character references decoded. The
    /// first of a repeated name wins, as in a browser.
    static func attributes(in text: String) -> [String: String] {
        var attributes: [String: String] = [:]
        let pattern = /([^\s"'>\/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/
        for match in text.matches(of: pattern) {
            let name = match.output.1.lowercased()
            guard attributes[name] == nil else { continue }
            let value = match.output.2 ?? match.output.3 ?? match.output.4 ?? ""
            attributes[name] = decodeReferences(String(value))
        }
        return attributes
    }

    private static func resolve(_ href: String, against base: URL) -> URL? {
        let href = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty else { return nil }
        return URL(string: href, relativeTo: base)?.absoluteURL
    }

    /// The character references an attribute value is likely to hold: numeric ones and the few named
    /// ones URLs use.
    static func decodeReferences(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacing(/&(#[xX][0-9a-fA-F]+|#[0-9]+|amp|quot|apos|lt|gt);/) { match in
            let name = match.output.1
            switch name {
            case "amp": return "&"
            case "quot": return "\""
            case "apos": return "'"
            case "lt": return "<"
            case "gt": return ">"
            default:
                let isHex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let digits = name.dropFirst(isHex ? 2 : 1)
                guard let code = UInt32(digits, radix: isHex ? 16 : 10), let scalar = Unicode.Scalar(code)
                else { return String(match.output.0) }
                return String(Character(scalar))
            }
        }
    }
}

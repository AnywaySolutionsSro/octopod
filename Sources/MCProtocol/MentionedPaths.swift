import Foundation

/// File paths an agent writes in its messages (A2): the host lists the ones inside the
/// project or the session's scratchpad as artifacts, and the client puts chips under the
/// message for those the host listed. Only candidates are found here; whether a path may
/// be served is the host's `ArtifactScope` check, every time.
///
/// A candidate is a token with at least two components whose last one has an extension:
/// absolute (`/…`), home-relative (`~/…`) or relative to the project (`docs/report.md`,
/// `./out/x.pdf`). In code (`` `index.html` ``) or a Markdown link target
/// (`[index.html](/abs/index.html)`, `<…>` and `%20` allowed) a bare file name counts too,
/// which is how Codex cites files. `file://` is dropped, and so are trailing punctuation, a
/// `:line[:col]` suffix and a `#Lline[Ccol]` anchor. URLs, `..` and control characters are
/// never candidates.
public enum MentionedPaths {
    /// Candidates taken from one text.
    public static let maxPerText = 32
    static let maxExtensionLength = 12
    static let trailing: Set<Character> = [".", ":", ";", "!", "?"]
    static let fileScheme = "file://"

    /// The distinct candidates in `text`, in order of appearance.
    public static func extract(from text: String) -> [String] {
        // Every candidate has an extension. Markdown link targets may
        // percent-encode even the dot and the path separators.
        guard text.utf8.contains(UInt8(ascii: ".")) || text.utf8.contains(UInt8(ascii: "%")),
              text.utf8.contains(UInt8(ascii: "/")) || text.utf8.contains(UInt8(ascii: "`")) || text.contains("](")
        else { return [] }
        var seen: Set<String> = []
        var found: [String] = []
        // A Markdown link target, a code span, or a word between separators.
        let pieces = /\]\((?<link><[^>\n]*>|[^()\s]*)\)|`(?<code>[^`\n]*)`|(?<word>[^\s`"'<>()\[\]{}|*,]+)/
        for match in text.matches(of: pieces) {
            guard found.count < maxPerText else { break }
            let piece = match.output
            if let path = candidate(link: piece.link, code: piece.code, word: piece.word), seen.insert(path).inserted {
                found.append(path)
            }
        }
        return found
    }

    private static func candidate(link: Substring?, code: Substring?, word: Substring?) -> String? {
        if let link { return linkTarget(String(link)).flatMap { candidate($0, bare: true) } }
        if let code {
            guard code.utf8.contains(UInt8(ascii: ".")), !code.contains(where: \.isWhitespace) else { return nil }
            return candidate(String(code), bare: true)
        }
        guard let word, word.utf8.contains(UInt8(ascii: "/")), word.utf8.contains(UInt8(ascii: ".")) else { return nil }
        return candidate(String(word))
    }

    /// A link target without its `<…>`, percent-decoded; nil when the encoding is invalid.
    static func linkTarget(_ target: String) -> String? {
        let inner = target.hasPrefix("<") ? String(target.dropFirst().dropLast()) : target
        return inner.removingPercentEncoding
    }

    /// The path a token names, or nil when it is not a candidate. A `bare` file name (one
    /// component) counts only when the token is code or a link target.
    static func candidate(_ token: String, bare: Bool = false) -> String? {
        let scheme = token.hasPrefix(fileScheme) ? String(token.dropFirst(fileScheme.count)) : token
        var path = trimmed(withoutLine(withoutAnchor(trimmed(scheme))))
        if path.hasPrefix("./") { path = String(path.dropFirst(2)) }
        guard (1...ArtifactLimits.maxPathBytes).contains(path.utf8.count), !path.contains("://"),
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count >= (bare ? 1 : 2), !parts.contains(".."), hasExtension(parts[parts.count - 1]) else { return nil }
        // `~user/…` is someone else's home.
        return path.hasPrefix("~") && !path.hasPrefix("~/") ? nil : path
    }

    /// `path#L12`, `path#L12C3` or `path#L12-L20` without the anchor.
    private static func withoutAnchor(_ text: String) -> String {
        guard text.contains("#L"), let match = text.firstMatch(of: /#L[0-9]+(C[0-9]+)?(-L?[0-9]+(C[0-9]+)?)?$/) else { return text }
        return String(text[..<match.range.lowerBound])
    }

    private static func trimmed(_ text: String) -> String {
        var text = Substring(text)
        while let last = text.last, trailing.contains(last) { text = text.dropLast() }
        return String(text)
    }

    /// `path:12` or `path:12:4` without the line (and column).
    private static func withoutLine(_ text: String) -> String {
        guard text.contains(":"), let match = text.firstMatch(of: /:[0-9]+(:[0-9]+)?$/) else { return text }
        return String(text[..<match.range.lowerBound])
    }

    /// `name.ext` with 1...12 letters or digits after the last dot, the name not empty.
    static func hasExtension(_ name: Substring) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...]
        return (1...maxExtensionLength).contains(ext.count) && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

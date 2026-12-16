import Foundation
import MCProtocol

/// OPEN1: Claude's artifact links (`https://claude.ai/artifact/…`, `https://claude.ai/code/artifact/…`)
/// in a tool's output, which a tool's detail offers to open in this Mac's browser. Only that
/// exact host and those paths: other links in a tool's output stay plain text, since a web page
/// or a file can fill it.
enum ArtifactLinks {
    static let maxLinks = 4

    /// The distinct artifact links in `text`, in order, at most `maxLinks`.
    static func find(in text: String?) -> [URL] {
        guard let text else { return [] }
        var found: [URL] = []
        for match in text.matches(of: /https:\/\/claude\.ai\/(?:code\/)?artifact\/[A-Za-z0-9\-_]+(?:\?[A-Za-z0-9\-_=&]*)?/) where found.count < maxLinks {
            if let url = URL(string: String(match.output)), !found.contains(url) { found.append(url) }
        }
        return found
    }

    /// The button's words: "Open claude.ai/artifact/…".
    static func label(_ url: URL) -> String {
        "Open " + OpenRequests.shortened(url.absoluteString)
    }
}

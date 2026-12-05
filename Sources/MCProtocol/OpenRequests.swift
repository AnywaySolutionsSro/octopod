import Foundation

/// OPEN1: a web page a session's agent asked to open. The agent runs on the Studio, so its
/// `BROWSER` is Octopod's helper (`octopod-open`), which hands the URL to the host instead
/// of opening a browser there. The host sends it as `ServerMessage.openRequest` and the
/// conversation shows it with **Open**: the page opens on the Mac in use, and only on a click.
///
/// Only a plain web page is ever a request: `http` or `https`, a host, no user or password,
/// printable ASCII only (no spaces, controls or look-alike characters), at most
/// `OpenRequests.maxURLBytes`. Anything else is dropped.
public struct OpenPageRequest: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let sessionId: String
    public let url: String

    /// Nil unless `url` is a plain web page (`OpenRequests.isOpenable`) and `sessionId` names one.
    public init?(id: UUID = UUID(), sessionId: String, url: String) {
        guard !sessionId.isEmpty, OpenRequests.isOpenable(url) else { return nil }
        self.id = id
        self.sessionId = sessionId
        self.url = url
    }

    /// What a client checks again before showing a request it was sent.
    public var isValid: Bool {
        OpenPageRequest(id: id, sessionId: sessionId, url: url) == self
    }

    /// The page as the chip shows it (`OpenRequests.shortened`).
    public var shown: String { OpenRequests.shortened(url) }
}

public enum OpenRequests {
    public static let maxURLBytes = 4_096
    /// The longest a chip shows a page, the ellipsis included.
    public static let maxShownLength = 64
    static let schemes: Set<String> = ["http", "https"]

    /// Whether `url` is a plain web page that may be offered to open.
    public static func isOpenable(_ url: String) -> Bool {
        guard url.utf8.count <= maxURLBytes, url.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }),
              let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), schemes.contains(scheme),
              parts.user == nil, parts.password == nil, let host = parts.host, !host.isEmpty
        else { return false }
        return true
    }

    /// `host[:port]/path`, without the scheme, query or fragment, cut to `maxShownLength`
    /// with an ellipsis. Text that is not a URL is cut the same way.
    public static func shortened(_ url: String) -> String {
        var shown = url
        if let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty {
            let port = parts.port.map { ":\($0)" } ?? ""
            let path = parts.percentEncodedPath == "/" ? "" : parts.percentEncodedPath
            shown = host + port + path
        }
        guard shown.count > maxShownLength else { return shown }
        return String(shown.prefix(maxShownLength - 1)) + "…"
    }
}

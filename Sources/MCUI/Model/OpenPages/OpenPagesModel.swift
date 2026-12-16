import Foundation
import MCProtocol
import Observation

/// OPEN1: the web pages the sessions' agents asked to open (`ServerMessage.openRequest`),
/// shown as chips in each conversation. Nothing opens on its own: **Open** opens the page in
/// this Mac's default browser, on a laptop and on the Studio alike. Each request is checked
/// again here (`OpenPageRequest.isValid`); only the newest few per session are kept.
@MainActor
@Observable
public final class OpenPagesModel {
    nonisolated public static let maxPerSession = 3

    /// The requests each session shows, oldest first.
    public private(set) var requests: [String: [OpenPageRequest]] = [:]
    @ObservationIgnored let opener: any URLOpening

    public init(opener: any URLOpening) {
        self.opener = opener
    }

    public func requests(for sessionId: String) -> [OpenPageRequest] {
        requests[sessionId] ?? []
    }

    public func apply(_ message: ServerMessage) {
        switch message {
        case .openRequest(let request):
            guard request.isValid else { return }
            // The same page again moves to the end instead of showing twice.
            let kept = requests(for: request.sessionId).filter { $0.url != request.url } + [request]
            requests[request.sessionId] = Array(kept.suffix(Self.maxPerSession))
        case .event(_, .sessionRemoved(let id)):
            requests[id] = nil
        default:
            return
        }
    }

    /// Opens the page in this Mac's browser and puts its chip away.
    public func open(_ request: OpenPageRequest) {
        guard request.isValid, let url = URL(string: request.url) else { return }
        opener.open(url)
        dismiss(request)
    }

    public func dismiss(_ request: OpenPageRequest) {
        let left = requests(for: request.sessionId).filter { $0.id != request.id }
        requests[request.sessionId] = left.isEmpty ? nil : left
    }
}

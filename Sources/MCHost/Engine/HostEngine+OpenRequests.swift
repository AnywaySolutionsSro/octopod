import Foundation
import MCProtocol

/// OPEN1: a web page a session's agent opens reaches the Mac in use. The agent runs here,
/// on the Studio, so its `BROWSER` and `GH_BROWSER` are `octopod-open`, which leaves the URL
/// in the session's folder (`OpenDrop`). Every `openPollInterval` the engine takes what was
/// left there and sends each web page as `ServerMessage.openRequest` to the clients that
/// announced `ClientFeature.openRequests`. Nothing opens on its own: a client offers the page
/// with **Open**. Anything that is not a plain web page of a known session is dropped.
extension HostEngine {
    public static let openPollInterval: Duration = .milliseconds(500)

    /// The variables that make `octopod-open` a session's browser, with its folder. Empty when
    /// the helper or the folder cannot be written: the agent then keeps the app's own.
    func openEnvironment(for sessionId: String) -> [String: String] {
        do {
            try paths.installOpenHelper()
            let folder = try OpenDrop(root: paths.openDropDir).folder(for: sessionId)
            let helper = paths.openHelper.path
            return ["BROWSER": helper, "GH_BROWSER": helper, OpenDrop.folderVariable: folder.path]
        } catch {
            log("host: session \(sessionId) opens pages without Octopod: \(error)")
            return [:]
        }
    }

    /// `environment` with `openEnvironment(for:)` set over it.
    func withOpener(_ environment: [String: String], for sessionId: String) -> [String: String] {
        var result = environment
        for (name, value) in openEnvironment(for: sessionId) {
            result[name] = value
        }
        return result
    }

    /// Runs until its task is cancelled, offering what the sessions' agents opened.
    public func relayOpenRequests(every interval: Duration = HostEngine.openPollInterval) async {
        while (try? await Task.sleep(for: interval)) != nil {
            offerOpenedPages()
        }
    }

    /// Takes the pages left in the sessions' folders and offers each web page to the clients
    /// that read them. The folders of sessions that are gone are removed.
    func offerOpenedPages() {
        guard let sessions = try? store.sessions() else { return }
        let found = OpenDrop(root: paths.openDropDir).collect(keeping: Set(sessions.map(\.id)))
        for page in found {
            guard let request = OpenPageRequest(sessionId: page.sessionId, url: page.url) else {
                log("host: session \(page.sessionId) asked to open something that is not a web page; dropped")
                continue
            }
            log("host: session \(page.sessionId) asked to open a page; offered to \(openReaders.count) client(s)")
            broadcast(.openRequest(request), only: openReaders)
        }
    }
}

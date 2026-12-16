import Foundation
import MCProtocol

/// TERM1: opening a terminal on the Studio, from the menu, the palette or a session. The
/// terminal itself lives in `StudioTerminals` and shows in a window of its own.
extension AppModel {
    static let terminalUnsupported = "This Studio's Octopod can't open terminals. Update Octopod on the Studio."
    static let terminalOffline = "Not opened: Octopod is not connected to the Studio."
    static let terminalTooMany = "Not opened: too many terminals are open. Close one first."
    static let homeTerminalTitle = "Home"

    /// The host serves terminals and the link is up: the commands are enabled.
    public var canOpenStudioTerminal: Bool {
        hostFeatures.contains(.studioTerminals) && connection == .connected
    }

    /// A session is shown, so its folder has a terminal to open.
    public var canOpenSessionTerminal: Bool {
        canOpenStudioTerminal && isShowingSession && selectedSession != nil
    }

    /// File › New Terminal: a login shell in the Studio user's home folder.
    public func openHomeTerminal() {
        openStudioTerminal(.home, title: Self.homeTerminalTitle)
    }

    /// Session › Open Terminal in Session Folder: a login shell in the shown session's folder.
    public func openSessionTerminal() {
        guard isShowingSession, let session = selectedSession else { return }
        openSessionTerminal(session)
    }

    public func openSessionTerminal(_ session: SessionRowModel) {
        openStudioTerminal(.session(id: session.id), title: session.name)
    }

    /// The palette's terminal rows (typed only, like the app's own rows): the session's folder
    /// over a session, and the home folder.
    func terminalPaletteRows(for sessionId: String?) -> [PaletteRow] {
        guard canOpenStudioTerminal else { return [] }
        let home = PaletteRow(
            id: "app:terminal-home", title: "New terminal on the Studio", summary: "A shell in the Studio's home folder",
            section: AppLockPaletteRow.section, action: .studioTerminal(.home), caution: nil)
        guard let sessionId else { return [home] }
        let session = PaletteRow(
            id: "app:terminal-session", title: "Terminal on the Studio", summary: "A shell in this session's folder",
            section: AppLockPaletteRow.section, action: .studioTerminal(.session(id: sessionId)), caution: nil)
        return [session, home]
    }

    /// A palette row's terminal.
    func openTerminal(from place: TerminalPlace) {
        switch place {
        case .home: openHomeTerminal()
        case .session(let id):
            guard let session = sessionRows.first(where: { $0.id == id }) else { return }
            openSessionTerminal(session)
        }
    }

    /// Opens a terminal of `place` in its window, or brings the one already open to the front.
    func openStudioTerminal(_ place: TerminalPlace, title: String) {
        guard hostFeatures.contains(.studioTerminals) else { return showToast(.error, Self.terminalUnsupported) }
        guard connection == .connected else { return showToast(.error, Self.terminalOffline) }
        if case .session = place, let open = terminals.live(at: place) {
            return terminals.present(open.id)
        }
        guard let id = terminals.begin(place, title: title) else { return showToast(.error, Self.terminalTooMany) }
        terminals.present(id)
    }
}

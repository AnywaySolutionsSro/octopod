import Foundation
import MCProtocol
import Observation

/// TERM1: the Studio terminals this Mac opened, each in a window of its own
/// (`StudioTerminalWindows`). A terminal asks the host for its folder, is confirmed with Touch
/// ID on a laptop for exactly that terminal and folder, then runs until it is closed, its
/// shell exits, its session ends or the link drops.
///
/// Output never passes through observed state: it goes straight to the terminal view's feed
/// (`attach(_:feed:)`), so a busy terminal redraws only itself.
@MainActor
@Observable
public final class StudioTerminals {
    /// Where one terminal stands.
    public enum Phase: Equatable, Sendable {
        /// Waiting for the host to name the folder.
        case locating
        /// Waiting for Touch ID (on a laptop) or the host's start.
        case opening
        case running
        /// Ended: the words say how.
        case ended(String)

        public var isLive: Bool {
            if case .ended = self { return false }
            return true
        }
    }

    public struct Terminal: Equatable, Identifiable, Sendable {
        public let id: UUID
        public let place: TerminalPlace
        /// The window's title: the session's name, or "Home".
        public let title: String
        public internal(set) var directory: String?
        public internal(set) var phase: Phase = .locating
        /// The foreground program other than the shell, if one runs.
        public internal(set) var program: String?
        /// The host refused a piece of input: what was typed or pasted after it was not sent
        /// either. Shown until the next input.
        public internal(set) var notice: String?
    }

    /// The open terminals, oldest first.
    public private(set) var terminals: [Terminal] = []

    /// Each terminal's view: where its output goes.
    @ObservationIgnored private var feeds: [UUID: (Data) -> Void] = [:]
    /// Output that arrived before the view did, per terminal; at most `heldBytes`.
    @ObservationIgnored private var held: [UUID: Data] = [:]
    /// Each terminal's size as its view laid it out, and as last sent.
    @ObservationIgnored private var sizes: [UUID: TerminalSize] = [:]
    @ObservationIgnored private var sentSizes: [UUID: TerminalSize] = [:]
    /// Terminals whose input the host refused: the next input says it resumes.
    @ObservationIgnored private var halted: Set<UUID> = []
    /// The app lock is on: nothing is typed into or resized in any terminal
    /// (`StudioTerminalWindows` sets it from the lock).
    @ObservationIgnored public var isLocked: () -> Bool = { false }
    /// Shows terminal `id`'s window, making it if needed (`StudioTerminalWindows`).
    @ObservationIgnored public var present: (UUID) -> Void = { _ in }
    @ObservationIgnored let send: (ClientMessage) -> Void
    @ObservationIgnored let prove: Proving

    /// Signs `statement` (on a laptop) and runs the closure with the proof, nil on the Studio;
    /// runs `declined` instead when the person did not confirm.
    public typealias Proving = (
        _ statement: PresenceStatement, _ reason: String, _ declined: @escaping @MainActor () -> Void,
        _ body: @escaping @MainActor (PresenceProof?) -> Void
    ) -> Void

    nonisolated static let heldBytes = 256 << 10
    nonisolated static let declinedText = "Not opened: Touch ID was not given."
    nonisolated static let droppedText = "The connection to the Studio dropped, and the shell with it."
    nonisolated static let closedText = "The terminal was closed."
    nonisolated static let sessionEndedText = "The session ended, and its terminal with it."
    nonisolated static let hostStoppingText = "Octopod on the Studio quit, and the shell with it."
    nonisolated static let otherEndText = "The shell ended."
    nonisolated static let inputCutText = "Part of what you typed or pasted was not sent, nor anything after it. Type or paste it again."

    public init(send: @escaping (ClientMessage) -> Void, prove: @escaping Proving) {
        self.send = send
        self.prove = prove
    }

    public func terminal(_ id: UUID) -> Terminal? {
        terminals.first { $0.id == id }
    }

    /// A live terminal of `place` already open, if any: asking again shows that one.
    public func live(at place: TerminalPlace) -> Terminal? {
        terminals.first { $0.place == place && $0.phase.isLive }
    }

    public var liveCount: Int {
        terminals.filter(\.phase.isLive).count
    }

    /// Starts a terminal of `place`: asks the host for its folder. Nil when this Mac already
    /// has `TerminalLimits.maxPerClient` open.
    func begin(_ place: TerminalPlace, title: String) -> UUID? {
        guard liveCount < TerminalLimits.maxPerClient else { return nil }
        let terminal = Terminal(id: UUID(), place: place, title: title)
        terminals.append(terminal)
        send(.readTerminalDirectory(place: place))
        return terminal.id
    }

    // MARK: The host's messages

    public func apply(_ message: ServerMessage) {
        switch message {
        case .terminalDirectory(let place, let directory):
            for terminal in terminals where terminal.place == place && terminal.phase == .locating {
                confirm(terminal.id, place: place, directory: directory)
            }
        case .terminalOpened(let id, let directory):
            update(id) { terminal in
                guard terminal.phase == .opening else { return }
                terminal.phase = .running
                terminal.directory = directory
            }
            sendSize(id)
        case .terminalOutput(let id, let data):
            output(id, data)
        case .terminalBusy(let id, let program):
            update(id) { $0.program = program.map { CardText.plain($0, maxLength: 64) } }
        case .terminalEnded(let id, let end):
            finish(id, Self.text(for: end))
        default:
            return
        }
    }

    /// The words for how a terminal ended.
    static func text(for end: TerminalEnd) -> String {
        switch end.reason {
        case .exited: "The shell exited" + (end.status.map { $0 == 0 ? "." : " with status \($0)." } ?? ".")
        case .closed: closedText
        case .sessionEnded: sessionEndedText
        case .hostStopping: hostStoppingText
        case .failed: CardText.plain(end.message ?? otherEndText, maxLength: 200)
        case .unknown: otherEndText
        }
    }

    /// A refused request: the terminal it names, or every one still waiting for the folder of
    /// that session (or of the home folder), ends with the host's words. True when one did.
    func failed(_ subject: HostErrorSubject, _ message: String) -> Bool {
        let reason = CardText.plain(message, maxLength: 200)
        if subject.answers(RequestName.readTerminalDirectory) {
            let place: TerminalPlace = subject.sessionId.map { .session(id: $0) } ?? .home
            let waiting = terminals.filter { $0.place == place && $0.phase == .locating }
            waiting.forEach { finish($0.id, reason) }
            return !waiting.isEmpty
        }
        guard subject.answers(RequestName.openTerminal, RequestName.terminalInput, RequestName.resizeTerminal),
              let id = subject.itemId.flatMap(UUID.init(uuidString:)), terminal(id)?.phase.isLive == true
        else { return false }
        // A refused open ends it. Refused input: the host refuses everything after it too, until
        // the next input resumes; the window says so. A refused size leaves it as it is.
        if subject.answers(RequestName.openTerminal) { finish(id, reason) }
        if subject.answers(RequestName.terminalInput) {
            halted.insert(id)
            update(id) { $0.notice = Self.inputCutText }
        }
        return true
    }

    /// The link dropped or came back with a new snapshot: the host ended every terminal of the
    /// old connection.
    func linkLost() {
        for terminal in terminals where terminal.phase.isLive {
            finish(terminal.id, Self.droppedText)
        }
    }

    // MARK: The view's side

    /// The view of terminal `id` draws its output: what came before it does first.
    public func attach(_ id: UUID, feed: @escaping (Data) -> Void) {
        feeds[id] = feed
        if let early = held.removeValue(forKey: id) { feed(early) }
    }

    /// Bytes typed or pasted: sent in pieces the host takes, only while the shell runs.
    /// Nothing while the app is locked. The first piece after a refusal resumes the host's input.
    public func input(_ id: UUID, _ bytes: Data) {
        guard !isLocked(), terminal(id)?.phase == .running else { return }
        var resume = halted.remove(id) != nil
        update(id) { $0.notice = nil }
        var offset = bytes.startIndex
        while offset < bytes.endIndex {
            let end = bytes.index(offset, offsetBy: TerminalLimits.maxInputBytes, limitedBy: bytes.endIndex) ?? bytes.endIndex
            send(.terminalInput(terminalId: id, data: Data(bytes[offset..<end]), resume: resume ? true : nil))
            resume = false
            offset = end
        }
    }

    /// The view laid out at `size`: the host hears of it once the shell runs, and of each change.
    public func resized(_ id: UUID, to size: TerminalSize) {
        guard !isLocked(), size.isValid else { return }
        sizes[id] = size
        sendSize(id)
    }

    /// The window closed: the host ends the shell, and the terminal is forgotten.
    public func close(_ id: UUID) {
        guard let terminal = terminal(id) else { return }
        if terminal.phase == .running || terminal.phase == .opening { send(.closeTerminal(terminalId: id)) }
        terminals.removeAll { $0.id == id }
        feeds[id] = nil
        held[id] = nil
        sizes[id] = nil
        sentSizes[id] = nil
        halted.remove(id)
    }

    // MARK: Steps

    private func confirm(_ id: UUID, place: TerminalPlace, directory: String) {
        update(id) { terminal in
            terminal.directory = directory
            terminal.phase = .opening
        }
        let statement = PresenceStatement.studioTerminal(terminalId: id, place: place, directory: directory)
        prove(statement, Self.reason(directory), { [weak self] in self?.finish(id, Self.declinedText) }) { [weak self] proof in
            guard let self, self.terminal(id)?.phase == .opening else { return }
            send(.openTerminal(
                terminalId: id, place: place, directory: directory, size: sizes[id] ?? .standard, proof: proof))
            sentSizes[id] = sizes[id] ?? .standard
        }
    }

    /// What the Touch ID prompt says.
    static func reason(_ directory: String) -> String {
        "open a terminal on the Studio in \(CardText.plain(directory, maxLength: AppModel.shellReasonLength))"
    }

    private func sendSize(_ id: UUID) {
        guard terminal(id)?.phase == .running, let size = sizes[id], sentSizes[id] != size else { return }
        sentSizes[id] = size
        send(.resizeTerminal(terminalId: id, size: size))
    }

    private func output(_ id: UUID, _ data: Data) {
        guard terminal(id)?.phase == .running else { return }
        if let feed = feeds[id] {
            feed(data)
        } else {
            let early = held[id] ?? Data()
            held[id] = early + data.prefix(max(Self.heldBytes - early.count, 0))
        }
    }

    private func finish(_ id: UUID, _ text: String) {
        update(id) { terminal in
            guard terminal.phase.isLive else { return }
            terminal.phase = .ended(text)
            terminal.program = nil
        }
    }

    private func update(_ id: UUID, _ change: (inout Terminal) -> Void) {
        guard let index = terminals.firstIndex(where: { $0.id == id }) else { return }
        var next = terminals[index]
        change(&next)
        if next != terminals[index] { terminals[index] = next }
    }
}

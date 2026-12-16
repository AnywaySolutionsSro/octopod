import Foundation
import MCProtocol

/// One `!` command of a session as its card in the conversation draws it (CMD1, CMD2): the command, the folder, the
/// output so far and how it ended. The host's text is the command's own output, so it is
/// cleaned here (`TextSanitizer.multiline`), once per update, before anything draws it.
public struct ShellRunView: Equatable, Identifiable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Sent; the host has not answered yet (Touch ID, the folder read, the link).
        case starting
        case running
        case exited(Int32)
        case timedOut
        case stopped
        /// Refused or not started: the host's words.
        case failed(String)
    }

    public let id: UUID
    public let sessionId: String
    /// As typed, cleaned to one line for the card's title.
    public let command: String
    /// The conversation's newest row when it was run: the run is drawn after that row, and
    /// the rows that came later below it (`ConversationEntry.merge`). Nil when there was none.
    public let after: String?
    public private(set) var directory: String
    public private(set) var phase: Phase
    /// The output as received, at most `ShellLimits.maxOutputBytes`.
    private var raw: String = ""
    /// `raw`, cleaned for display.
    public private(set) var output: String = ""
    public private(set) var truncated = false
    public var isExpanded = true
    public var isStopping = false

    public init(id: UUID, sessionId: String, command: String, directory: String = "", after: String? = nil) {
        self.id = id
        self.sessionId = sessionId
        self.command = command
        self.after = after
        self.directory = directory
        phase = .starting
    }

    public var isRunning: Bool { phase == .starting || phase == .running }

    /// The card's status line.
    public var status: String {
        switch phase {
        case .starting: "Starting…"
        case .running: isStopping ? "Stopping…" : "Running…"
        case .exited(0): "Done"
        case .exited(let code): "Exit status \(code)"
        case .timedOut: "Stopped after \(ShellLimits.timeoutSeconds / 60) minutes"
        case .stopped: "Stopped"
        case .failed(let reason): reason
        }
    }

    /// What it printed goes to the agent with the session's next message (the card says so;
    /// × keeps it back). A run that never started printed nothing.
    public var goesToAgent: Bool {
        switch phase {
        case .exited, .timedOut, .stopped: true
        case .starting, .running, .failed: false
        }
    }

    /// The command waited for input it never got: it likely needs a terminal (a sign-in, a
    /// password, a prompt). Shown under the card.
    public var needsTerminalHint: Bool {
        guard !isRunning else { return false }
        let lowered = output.lowercased()
        return Self.terminalSigns.contains { lowered.contains($0) }
    }

    static let terminalSigns = [
        "not a tty", "no tty", "inappropriate ioctl", "password:", "passphrase", "stdin is not a terminal",
        "input is not a terminal", "interactive", "could not read username", "could not read password",
    ]

    /// The host's update: output appended, the state taken.
    func applying(_ update: ShellRunUpdate) -> ShellRunView {
        var next = self
        next.directory = update.directory
        if !update.output.isEmpty, next.raw.utf8.count < ShellLimits.maxOutputBytes {
            next.raw += update.output
            next.output = TextSanitizer.multiline(next.raw, maxBytes: ShellLimits.maxOutputBytes)
        }
        next.truncated = next.truncated || update.truncated
        next.phase = Self.phase(of: update)
        if !next.isRunning { next.isStopping = false }
        return next
    }

    /// The folder the host named, before it runs.
    func `in`(_ directory: String) -> ShellRunView {
        var next = self
        next.directory = directory
        return next
    }

    func failing(_ reason: String) -> ShellRunView {
        var next = self
        next.phase = .failed(reason)
        next.isStopping = false
        return next
    }

    static func phase(of update: ShellRunUpdate) -> Phase {
        switch update.state {
        case .running: .running
        case .exited: .exited(update.exitStatus ?? 0)
        case .timedOut: .timedOut
        case .stopped: .stopped
        case .failed: .failed(update.output.isEmpty ? "Not run." : CardText.plain(update.output, maxLength: 200))
        case .unknown: .stopped
        }
    }
}

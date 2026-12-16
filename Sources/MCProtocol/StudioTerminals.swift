import Foundation

/// Where a Studio terminal (TERM1) starts: in a session's folder (its worktree, else its
/// project: the folder of CMD1's `!` commands), or in the Studio user's home folder.
public enum TerminalPlace: Codable, Sendable, Hashable {
    case session(id: String)
    case home

    /// The session it belongs to, if any.
    public var sessionId: String? {
        if case .session(let id) = self { id } else { nil }
    }

    /// The word a proof and the host log use for it (never the session id itself).
    public var kind: String {
        switch self {
        case .session: "session"
        case .home: "home"
        }
    }
}

/// A terminal's size in character cells, as the client's view lays it out.
public struct TerminalSize: Codable, Sendable, Hashable {
    public let columns: Int
    public let rows: Int

    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }

    /// Within `TerminalLimits`: what a PTY is ever given.
    public var isValid: Bool {
        TerminalLimits.columns.contains(columns) && TerminalLimits.rows.contains(rows)
    }

    /// The size a terminal starts at before its view has laid out.
    public static let standard = TerminalSize(columns: 80, rows: 24)
}

/// How a Studio terminal ended (`ServerMessage.terminalEnded`).
public struct TerminalEnd: Codable, Sendable, Hashable {
    public enum Reason: String, Codable, Sendable {
        /// The shell exited by itself: `status` says how.
        case exited
        /// Its client closed it (`ClientMessage.closeTerminal`).
        case closed
        /// The session it belongs to ended.
        case sessionEnded
        /// The Studio's Octopod quit.
        case hostStopping
        /// It did not start, or could not go on: `message` says why.
        case failed
        /// A reason from a newer host: read as ended.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public let reason: Reason
    /// The exit status of a shell that exited (128 + n for signal n); nil otherwise.
    public let status: Int32?
    /// Why it failed, in the host's fixed words; nil otherwise.
    public let message: String?

    public init(reason: Reason, status: Int32? = nil, message: String? = nil) {
        self.reason = reason
        self.status = status
        self.message = message
    }

    public static func exited(_ status: Int32) -> TerminalEnd { TerminalEnd(reason: .exited, status: status) }
    public static let closed = TerminalEnd(reason: .closed)
    public static let sessionEnded = TerminalEnd(reason: .sessionEnded)
    public static let hostStopping = TerminalEnd(reason: .hostStopping)
    public static func failed(_ message: String) -> TerminalEnd { TerminalEnd(reason: .failed, message: message) }
}

/// The limits of Studio terminals (TERM1), the same on both ends.
public enum TerminalLimits {
    /// Open terminals of one connection.
    public static let maxPerClient = 8
    /// Open terminals on the Studio, across connections.
    public static let maxOnHost = 16
    /// Bytes of one `terminalInput`: a longer paste goes in several.
    public static let maxInputBytes = 16 << 10
    /// Bytes of input the host holds for a terminal that is not reading; more is refused.
    public static let maxPendingInput = 256 << 10
    /// Bytes of one `terminalOutput`.
    public static let outputChunkBytes = 8 << 10
    /// Lines waiting in the client's push lane above which the host stops reading a
    /// terminal's output, so the program blocks instead of the link filling up.
    public static let outputBacklog = 16
    /// How long the processes of an ending terminal have after SIGHUP, before SIGKILL.
    public static let killGraceMilliseconds = 2_000
    public static let columns = 2...1_000
    public static let rows = 1...500
}

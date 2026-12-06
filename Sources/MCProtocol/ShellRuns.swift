import Foundation

/// What the composer's text is (CMD1): a shell command to run on the Studio, or a message to
/// the agent. As in Claude Code's bash mode, a message that starts with `!` is a command. A
/// leading `\!` sends the message with a literal `!` instead (Octopod's own escape).
public enum ShellInput: Equatable, Sendable {
    case command(String)
    case message(String)

    public static let prefix: Character = "!"
    static let escape = "\\!"

    /// `text` as the composer sends it (already trimmed). A lone `!` has no command, so it is
    /// a message as typed.
    public static func parse(_ text: String) -> ShellInput {
        if text.hasPrefix(escape) { return .message(String(text.dropFirst())) }
        guard text.first == prefix else { return .message(text) }
        let command = text.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? .message(text) : .command(command)
    }

    /// The draft would run as a command: the composer shows "Run on the Studio".
    public static func isCommand(_ text: String) -> Bool {
        if case .command = parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return true }
        return false
    }
}

/// The limits of a shell run (CMD1), the same on both ends.
public enum ShellLimits {
    /// UTF-8 bytes of a command: short enough that the Touch ID prompt and the card show it whole.
    public static let maxCommandBytes = 1_024
    /// A run is killed (its whole process group) after this long.
    public static let timeoutSeconds = 600
    /// Output kept and streamed per run, both streams together; the rest is read and dropped.
    public static let maxOutputBytes = 128 << 10
    /// Output of one stream of one run that goes to the agent with the next message.
    public static let contextBytes = 16 << 10
    /// Finished runs of a session kept for the next message; older ones are dropped.
    public static let maxContextRuns = 5
    /// Runs at once, across the Studio.
    public static let maxRunning = 4

    /// Not blank, at most `maxCommandBytes`, and no control character but newline and tab: no C0
    /// or C1 control, no bidi control and no zero-width or invisible format character, so what
    /// the user sees (and signs) is what runs.
    public static func isValid(_ command: String) -> Bool {
        guard command.utf8.count <= maxCommandBytes,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !command.unicodeScalars.contains { scalar in
            scalar != "\n" && scalar != "\t" && isHidden(scalar)
        }
    }

    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return value < 0x20 || (0x7F...0x9F).contains(value) || scalar.properties.generalCategory == .format
            || scalar.properties.isBidiControl
    }
}

/// One shell run as the host reports it (`ServerMessage.shellRun`): first `running`, then
/// any number of `running` updates with more output, then one finished state. `output` is
/// only what is new since the last update: the client appends it.
public struct ShellRunUpdate: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        case running
        /// Exited by itself: `exitStatus` says how.
        case exited
        /// Killed at `ShellLimits.timeoutSeconds`.
        case timedOut
        /// Killed by **Stop**.
        case stopped
        /// Did not start (`output` says why).
        case failed
        /// A state from a newer host: read as finished.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public let runId: UUID
    public let sessionId: String
    public let command: String
    public let directory: String
    public let output: String
    public let state: State
    /// The exit status of a run that exited (128 + n for signal n); nil otherwise.
    public let exitStatus: Int32?
    /// The output passed `ShellLimits.maxOutputBytes` and the rest was dropped.
    public let truncated: Bool

    public init(
        runId: UUID, sessionId: String, command: String, directory: String, output: String, state: State,
        exitStatus: Int32? = nil, truncated: Bool = false
    ) {
        self.runId = runId
        self.sessionId = sessionId
        self.command = command
        self.directory = directory
        self.output = output
        self.state = state
        self.exitStatus = exitStatus
        self.truncated = truncated
    }

    public var isFinished: Bool { state != .running }

    public func with(state: State) -> ShellRunUpdate {
        ShellRunUpdate(
            runId: runId, sessionId: sessionId, command: command, directory: directory, output: output, state: state,
            exitStatus: exitStatus, truncated: truncated)
    }

    public func with(output: String) -> ShellRunUpdate {
        ShellRunUpdate(
            runId: runId, sessionId: sessionId, command: command, directory: directory, output: output, state: state,
            exitStatus: exitStatus, truncated: truncated)
    }
}

/// What the agent learns of the commands the user ran (CMD1). Claude Code keeps a `!`
/// command and its output in the conversation as `<bash-input>`, `<bash-stdout>` and
/// `<bash-stderr>` records, which the model reads with the next prompt. Octopod's sessions
/// have no such record, so the host adds the same tags after the user's next message, once.
public enum ShellContext {
    public struct Entry: Equatable, Sendable {
        public let command: String
        public let stdout: String
        public let stderr: String
        /// Nil when it did not exit by itself.
        public let exitStatus: Int32?

        public init(command: String, stdout: String, stderr: String, exitStatus: Int32?) {
            self.command = command
            self.stdout = stdout
            self.stderr = stderr
            self.exitStatus = exitStatus
        }
    }

    /// Where the context starts in a message. The host refuses a message that holds it
    /// (`holdsBoundary`), so only the host's own context starts with it, and the host shows a
    /// user message without what follows (`shown`) before any client sees it.
    public static let boundary = "<octopod-shell-output>"
    static let separator = "\n\n" + boundary + "\n"

    /// `text`, then the boundary and each entry's tags; `text` itself without entries. The
    /// command and the output are neutralised first (`neutral`): they cannot close a tag,
    /// open one, end the context or mention a file.
    public static func attach(_ entries: [Entry], to text: String) -> String {
        guard !entries.isEmpty else { return text }
        return text + separator + entries.map(tags).joined(separator: "\n")
    }

    static func tags(_ entry: Entry) -> String {
        let status: String? = switch entry.exitStatus {
        case nil: "(stopped before it exited)"
        case 0?: nil
        case let code?: "(exit status \(code))"
        }
        let stderr = [entry.stderr.isEmpty ? nil : neutral(entry.stderr), status].compactMap { $0 }.joined(separator: "\n")
        return "<bash-input>\(neutral(entry.command))</bash-input>\n<bash-stdout>\(neutral(entry.stdout))</bash-stdout>"
            + "<bash-stderr>\(stderr)</bash-stderr>"
    }

    /// `text` with every scalar that is, or folds (NFKC) to, `<` written `‹`, and every one
    /// that is or folds to `@` written `(at)`, scalar by scalar: the agent reads no tag (not
    /// even a spaced or full-width one) and no mention in it, by SEC2's own folding rule
    /// (`TextPresence`) too. `‹` and `(at)` fold to themselves.
    public static func neutral(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let folded = String(scalar).precomposedStringWithCompatibilityMapping
            if folded.contains("@") {
                result.append(contentsOf: "(at)".unicodeScalars)
            } else if folded.contains("<") {
                result.append("‹")
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// The text holds the boundary: the host refuses it as a message.
    public static func holdsBoundary(_ text: String) -> Bool {
        text.contains(boundary)
    }

    /// A user message as the conversation shows it: without the context the host added.
    public static func shown(_ text: String) -> String {
        guard let range = text.range(of: separator) else { return text }
        return String(text[..<range.lowerBound])
    }

    /// A slash command is not a message: the context waits for the next one that is.
    public static func takesContext(_ text: String) -> Bool {
        text.drop { $0.isWhitespace }.first != "/"
    }
}

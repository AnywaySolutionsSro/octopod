import Foundation
import MCProtocol

/// What starts a Studio terminal's shell (TERM1): the user's login shell with `-l`, in a folder,
/// with an environment given whole, on a PTY of `size`.
public struct TerminalCall: Equatable, Sendable {
    public let executable: URL
    public let args: [String]
    /// The shell's whole environment: nothing else is inherited.
    public let environment: [String: String]
    public let cwd: URL
    public let size: TerminalSize

    public init(executable: URL, args: [String], environment: [String: String], cwd: URL, size: TerminalSize) {
        self.executable = executable
        self.args = args
        self.environment = environment
        self.cwd = cwd
        self.size = size
    }
}

/// Where a running terminal's output goes, and whether it may go now.
public struct TerminalSink: Sendable {
    /// False while the client's link is behind (`TerminalLimits.outputBacklog`): the terminal
    /// then stops reading, its PTY fills and the program writing to it waits.
    public let canSend: @Sendable () -> Bool
    /// Bytes the PTY wrote, at most `TerminalLimits.outputChunkBytes` at a time.
    public let output: @Sendable (Data) -> Void
    /// The foreground program changed: its name, or nil while only the shell runs.
    public let foreground: @Sendable (String?) -> Void

    public init(
        canSend: @escaping @Sendable () -> Bool, output: @escaping @Sendable (Data) -> Void,
        foreground: @escaping @Sendable (String?) -> Void
    ) {
        self.canSend = canSend
        self.output = output
        self.foreground = foreground
    }
}

/// One started terminal, as `HostEngine+Terminals` drives it.
public protocol TerminalProcess: AnyObject, Sendable {
    /// Queues input for the PTY. False, and nothing is queued, when more than
    /// `TerminalLimits.maxPendingInput` would wait.
    func write(_ data: Data) -> Bool
    /// The PTY gets the new size; its foreground program gets SIGWINCH.
    func resize(_ size: TerminalSize)
    /// Ends the shell and every process on the PTY. `run` then returns.
    func terminate()
    /// Carries the terminal's input and output until its shell has exited and what is left on
    /// its PTY was ended. Returns the shell's exit status (128 + n for signal n), or nil when it
    /// could not be collected.
    func run(_ sink: TerminalSink) async -> Int32?
}

/// Why a terminal did not start.
public enum TerminalLaunchError: Error, Equatable, Sendable {
    /// A test that did not opt in to real processes (`RealProcesses`).
    case refused
    case notExecutable
    /// A system call failed with this error number.
    case failed(errno: Int32)
}

/// Starts terminals. Tests give a fake.
public protocol TerminalLaunching: Sendable {
    func launch(_ call: TerminalCall) throws(TerminalLaunchError) -> any TerminalProcess
}

/// The real launcher: a PTY and the shell as its session's leader (`PseudoTerminal`).
public struct PseudoTerminalLauncher: TerminalLaunching {
    public init() {}

    public func launch(_ call: TerminalCall) throws(TerminalLaunchError) -> any TerminalProcess {
        try PseudoTerminal.spawn(call)
    }
}

import Darwin
import Foundation
import Synchronization

/// One shell run (CMD1), as the runner gets it: the user's login shell with `-l -c` and the
/// command typed after `!`, in the session's folder, with an environment given whole.
public struct ShellCall: Equatable, Sendable {
    public let executable: URL
    public let args: [String]
    /// The child's whole environment: nothing else is inherited.
    public let environment: [String: String]
    public let cwd: URL

    public init(executable: URL, args: [String], environment: [String: String], cwd: URL) {
        self.executable = executable
        self.args = args
        self.environment = environment
        self.cwd = cwd
    }
}

/// How a shell run ended.
public enum ShellEnding: Equatable, Sendable {
    /// It exited by itself with this status (128 + n for signal n).
    case exited(Int32)
    /// Killed at the time limit.
    case timedOut
    /// Killed by **Stop**.
    case stopped
    /// It never started.
    case notStarted
}

/// **Stop** for one run: kills its whole process group, now or as soon as the group exists.
public final class ShellControl: Sendable {
    private let state = Mutex<(stopped: Bool, killer: GroupKiller?)>((false, nil))

    public init() {}

    public var isStopped: Bool { state.withLock { $0.stopped } }

    public func stop() {
        let killer = state.withLock { current -> GroupKiller? in
            current.stopped = true
            return current.killer
        }
        killer?.kill(timedOut: false)
    }

    /// The run's group exists: a stop asked before it is carried out now.
    func attach(_ killer: GroupKiller) {
        let stopped = state.withLock { current -> Bool in
            current.killer = killer
            return current.stopped
        }
        if stopped { killer.kill(timedOut: false) }
    }
}

/// Which stream a chunk of output came from.
public enum ShellStream: Sendable, Equatable {
    case stdout, stderr
}

/// Runs a shell command, handing its output on as it comes.
public protocol ShellProcessRunning: Sendable {
    func run(
        _ call: ShellCall, timeout: Duration, control: ShellControl, output: @escaping @Sendable (ShellStream, Data) -> Void
    ) async -> ShellEnding
}

/// The real `ShellProcessRunning`: the shell as the leader of a new process group
/// (`Spawn.process`, nothing inherited but the call's environment and descriptors 0–2), with
/// its stdin closed at once, so a command that reads it sees the end of its input. At the
/// time limit, or on **Stop**, the whole group gets SIGKILL; when the leader exits, anything
/// still in its group is killed too (`GroupRun`).
public struct SpawnedShellProcess: ShellProcessRunning {
    public init() {}

    public func run(
        _ call: ShellCall, timeout: Duration, control: ShellControl, output: @escaping @Sendable (ShellStream, Data) -> Void
    ) async -> ShellEnding {
        let spec = TransportSpec(executable: call.executable, arguments: call.args, environment: call.environment, workingDirectory: call.cwd)
        guard let child = try? Spawn.process(spec) else { return .notStarted }
        close(child.stdin)
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let killer = GroupKiller(pid: child.pid)
                control.attach(killer)
                let outcome = GroupRun.collect(
                    child, killer: killer, timeout: timeout, stdout: { output(.stdout, $0) }, stderr: { output(.stderr, $0) })
                continuation.resume(returning: Self.ending(outcome, stopped: control.isStopped))
            }
        }
    }

    static func ending(_ outcome: GroupRun.Outcome, stopped: Bool) -> ShellEnding {
        if outcome.timedOut { return .timedOut }
        if stopped { return .stopped }
        return outcome.status.map(ShellEnding.exited) ?? .stopped
    }
}

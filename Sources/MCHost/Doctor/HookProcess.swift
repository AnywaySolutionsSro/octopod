import Darwin
import Foundation
import Synchronization

/// The real `HookProcessRunning`: the hook's shell as the leader of a new process group
/// (`Spawn.process`, nothing inherited but the call's environment and descriptors 0–2), in
/// the call's folder. The sample is written to its stdin, which is then closed. At the
/// timeout the whole group gets SIGKILL; when the leader exits, anything still in its
/// process group is killed too. Each stream keeps its first `maxOutputBytes`; the rest is read
/// and dropped, so the hook never blocks on a full pipe. A descendant that left the group may
/// keep a pipe open: its reader stops after `readerGrace` and closes the pipe.
public struct SpawnedHookProcess: HookProcessRunning {
    public init() {}

    /// How long the readers may go on after the group is gone (a descendant that left the
    /// group may hold a pipe).
    static let readerGrace: DispatchTimeInterval = .seconds(2)

    public func run(_ call: HookProcessCall, timeout: Duration, maxOutputBytes: Int) async -> HookProcessOutput {
        let spec = TransportSpec(executable: call.executable, arguments: call.args, environment: call.environment, workingDirectory: call.cwd)
        guard let child = try? Spawn.process(spec) else {
            return HookProcessOutput(status: nil, timedOut: false, stdout: Data(), stderr: Data())
        }
        Self.feed(call.stdin, to: child.stdin)
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: Self.collect(child, timeout: timeout, limit: maxOutputBytes))
            }
        }
    }

    /// Writes what fits without waiting (a sample is at most a few KiB, a pipe holds 16 KiB or
    /// more), then closes the pipe so the hook sees the end of its input.
    static func feed(_ data: Data, to descriptor: Int32) {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Spawn.retrying { write(descriptor, bytes.baseAddress! + offset, bytes.count - offset) }
                guard written > 0 else { break }
                offset += written
            }
        }
        close(descriptor)
    }

    private static func collect(_ child: Spawn.Child, timeout: Duration, limit: Int) -> HookProcessOutput {
        let boxes = [KeptBytes(limit: limit), KeptBytes(limit: limit)]
        let outcome = GroupRun.collect(
            child, killer: GroupKiller(pid: child.pid), timeout: timeout, stdout: boxes[0].keep, stderr: boxes[1].keep)
        return HookProcessOutput(
            status: outcome.status, timedOut: outcome.timedOut, stdout: boxes[0].value, stderr: boxes[1].value)
    }

    static func seconds(_ duration: Duration) -> Double {
        let (whole, fraction) = duration.components
        return Double(whole) + Double(fraction) / 1e18
    }
}

/// Where a hook's time limit fires. A queue of its own is served by a thread of its own when
/// Dispatch's shared pool is busy, so a held pool never lets a hook run past its limit. Its
/// work is a signal, never a wait.
private let hookDeadlines = DispatchQueue(label: "octopod.hook-process.deadlines")

/// Kills one process group (a hook's, a hidden-change scan's), at most until its leader has
/// exited and been marked so: no signal can reach a later group that reused the id. The
/// leader must be collected only after `finish`.
final class GroupKiller: Sendable {
    private let pid: pid_t
    private let state = Mutex<(exited: Bool, timedOut: Bool)>((false, false))

    init(pid: pid_t) {
        self.pid = pid
    }

    var timedOut: Bool { state.withLock { $0.timedOut } }

    func kill(timedOut: Bool) {
        state.withLock { current in
            guard !current.exited else { return }
            current.timedOut = current.timedOut || timedOut
            killpg(pid, SIGKILL)
        }
    }

    /// The leader exited (`killing`: it can be waited for, so its id is still ours): what it
    /// left in its group is killed now. From here on nothing is signalled.
    func finish(killing: Bool) {
        state.withLock { current in
            current.exited = true
            if killing { killpg(pid, SIGKILL) }
        }
    }
}

/// One stream's first `limit` bytes; the rest is dropped.
private final class KeptBytes: Sendable {
    private let limit: Int
    private let data = Mutex(Data())

    init(limit: Int) {
        self.limit = limit
    }

    var value: Data { data.withLock { $0 } }

    @Sendable func keep(_ chunk: Data) {
        data.withLock { kept in
            kept.append(chunk.prefix(max(limit - kept.count, 0)))
        }
    }
}

/// Collects one started process group (a hook's, a shell run's): its two output streams read
/// to their ends and handed on chunk by chunk, the whole group killed at `timeout`, and what
/// the leader left in its group killed when it exits. A descendant that left the group may
/// keep a pipe open: its reader stops after `SpawnedHookProcess.readerGrace` and closes it.
enum GroupRun {
    struct Outcome: Equatable {
        /// The exit status; nil when it was killed at the timeout or cannot be collected.
        let status: Int32?
        let timedOut: Bool
    }

    /// How often a reader waiting for bytes looks at its stop flag.
    static let pollMilliseconds: Int32 = 100

    static func collect(
        _ child: Spawn.Child, killer group: GroupKiller, timeout: Duration, stdout: @escaping @Sendable (Data) -> Void,
        stderr: @escaping @Sendable (Data) -> Void
    ) -> Outcome {
        let deadline = DispatchWorkItem { group.kill(timedOut: true) }
        hookDeadlines.asyncAfter(deadline: .now() + SpawnedHookProcess.seconds(timeout), execute: deadline)
        let readers = DispatchGroup()
        let stop = Mutex(false)
        for (descriptor, sink) in [(child.stdout, stdout), (child.stderr, stderr)] {
            readers.enter()
            Thread.detachNewThread {
                defer { close(descriptor); readers.leave() }
                drain(descriptor, stopped: { stop.withLock { $0 } }, into: sink)
            }
        }
        let exited = Spawn.awaitExit(child.pid)
        deadline.cancel()
        group.finish(killing: exited)
        if readers.wait(timeout: .now() + SpawnedHookProcess.readerGrace) == .timedOut {
            // A descendant outside the group holds a pipe: the readers stop and close it.
            stop.withLock { $0 = true }
            readers.wait()
        }
        let status = Spawn.reap(child.pid).map(CheckProcessRunner.exitStatus)
        let timedOut = group.timedOut
        return Outcome(status: timedOut ? nil : status, timedOut: timedOut)
    }

    /// Reads to the end, or until `stopped` says so, handing each chunk to `sink`.
    static func drain(_ descriptor: Int32, stopped: () -> Bool, into sink: (Data) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while !stopped() {
            guard Spawn.isReadable(descriptor, withinMilliseconds: pollMilliseconds) else { continue }
            let count = Spawn.retrying { read(descriptor, &buffer, buffer.count) }
            guard count > 0 else { return }
            sink(Data(buffer[..<count]))
        }
    }
}

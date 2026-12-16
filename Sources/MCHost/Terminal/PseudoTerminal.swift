import Darwin
import Foundation
import MCProtocol
import Synchronization

/// A Studio terminal's PTY and its shell (TERM1).
///
/// - **Start** (`spawn`): `posix_openpt`; the slave is opened here so the window size sticks
///   (and kept open, so the last output survives the shell's exit), then the shell opens it by path as its descriptors 0, 1 and 2 through
///   `posix_spawn` with `POSIX_SPAWN_SETSID`, which makes the PTY its controlling terminal.
///   Nothing forks; no descriptor of the host but the PTY reaches the shell
///   (`POSIX_SPAWN_CLOEXEC_DEFAULT`); no signal is ignored or blocked because the host does.
/// - **I/O** (`run`): one thread polls the master (non-blocking), a wake pipe and a deadline.
///   Output is read only while the sink can send; input waits in a bounded buffer. A second
///   thread waits for the shell to exit without collecting it, so its pid and group stay ours.
/// - **End** (`terminate`, or the shell's exit): SIGHUP to every process of the shell's session
///   (`getsid`, whatever its group) and to the shell's group, up to
///   `TerminalLimits.killGraceMilliseconds` for them to go (what they print meanwhile still goes
///   out), then SIGKILL to the same set listed again. Only then is the shell collected, so its
///   pid, which names the session, cannot pass to another process while they are signalled.
final class PseudoTerminal: TerminalProcess {
    private let pid: pid_t
    private let master: Int32
    /// The host's own descriptor of the slave, held until the end: what the shell printed last
    /// stays readable after it exited (macOS drops it once no slave descriptor is open).
    private let slave: Int32
    private let wake: (read: Int32, write: Int32)
    private let state = Mutex(State())

    private struct State {
        var pending = Data()
        var size: TerminalSize?
        var ending = false
        var exited = false
        /// The master is closed and the shell collected: nothing may be signalled any more.
        var finished = false
    }

    /// How long a poll waits at most: how soon a change of foreground program is seen.
    static let pollMilliseconds: Int32 = 200
    /// While output waits for the link, how soon the sink is asked again.
    static let backoffMilliseconds: Int32 = 10
    /// What is read from the PTY at most at a time while the terminal ends.
    static let drainBytes = 64 << 10

    private init(pid: pid_t, master: Int32, slave: Int32, wake: (Int32, Int32)) {
        self.pid = pid
        self.master = master
        self.slave = slave
        self.wake = wake
    }

    // MARK: Start

    static func spawn(_ call: TerminalCall) throws(TerminalLaunchError) -> PseudoTerminal {
        guard !RealProcesses.refused else { throw .refused }
        let path = call.executable.path(percentEncoded: false)
        guard Spawn.isExecutableFile(path) else { throw .notExecutable }
        let directory = call.cwd.path(percentEncoded: false)
        let arguments = [path] + call.args
        let environment = call.environment.map { "\($0.key)=\($0.value)" }.sorted()
        guard (arguments + environment + [directory]).allSatisfy({ !$0.utf8.contains(0) }),
              call.environment.keys.allSatisfy({ !$0.isEmpty && !$0.contains("=") }), call.size.isValid
        else { throw .failed(errno: EINVAL) }

        var opened: [Int32] = []
        defer { opened.forEach { close($0) } }
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        try checkErrno(master)
        opened.append(master)
        let slavePath = try slaveName(master)
        let slave = open(slavePath, O_RDWR | O_NOCTTY | O_CLOEXEC)
        try checkErrno(slave)
        opened.append(slave)
        prepare(slave: slave, size: call.size)
        var ends: [Int32] = [-1, -1]
        try checkErrno(pipe(&ends))
        opened += ends
        for descriptor in [master] + ends { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
        _ = fcntl(ends[1], F_SETFL, O_NONBLOCK)

        let pid = try start(path: path, arguments: arguments, environment: environment, slave: slavePath, directory: directory)
        opened = []
        return PseudoTerminal(pid: pid, master: master, slave: slave, wake: (ends[0], ends[1]))
    }

    /// The slave's path, as the shell opens it.
    private static func slaveName(_ master: Int32) throws(TerminalLaunchError) -> String {
        try checkErrno(grantpt(master))
        try checkErrno(unlockpt(master))
        var name = [CChar](repeating: 0, count: 128)
        try checkErrno(ptsname_r(master, &name, name.count))
        return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// The window size, and UTF-8 input so the line editor erases a whole character.
    private static func prepare(slave: Int32, size: TerminalSize) {
        var window = winsize(ws_row: UInt16(size.rows), ws_col: UInt16(size.columns), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(slave, TIOCSWINSZ, &window)
        var modes = termios()
        if tcgetattr(slave, &modes) == 0 {
            modes.c_iflag |= tcflag_t(IUTF8)
            _ = tcsetattr(slave, TCSANOW, &modes)
        }
    }

    private static func start(
        path: String, arguments: [String], environment: [String], slave: String, directory: String
    ) throws(TerminalLaunchError) -> pid_t {
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, 0, slave, O_RDWR, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, 0, 1))
        try check(posix_spawn_file_actions_adddup2(&actions, 0, 2))
        try check(posix_spawn_file_actions_addchdir(&actions, directory))
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        var none = sigset_t()
        var all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        try check(posix_spawnattr_setsigmask(&attributes, &none))
        try check(posix_spawnattr_setsigdefault(&attributes, &all))
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, path, &actions, &attributes, argv, envp))
        return pid
    }

    /// For calls that return an error number (0 for none).
    static func check(_ code: Int32) throws(TerminalLaunchError) {
        guard code == 0 else { throw .failed(errno: code) }
    }

    /// For calls that return -1 and set `errno`.
    static func checkErrno(_ result: Int32) throws(TerminalLaunchError) {
        guard result >= 0 else { throw .failed(errno: errno) }
    }

    // MARK: Driving

    func write(_ data: Data) -> Bool {
        state.withLock { current -> Bool in
            guard current.pending.count + data.count <= TerminalLimits.maxPendingInput else { return false }
            if !current.ending {
                current.pending.append(data)
                poke()
            }
            return true
        }
    }

    func resize(_ size: TerminalSize) {
        guard size.isValid else { return }
        state.withLock { current in
            current.size = size
            if !current.ending { poke() }
        }
    }

    /// Hangs up at once, on the caller's thread: a host that quits right after still reached
    /// them. The I/O thread waits out the grace and kills what is left.
    func terminate() {
        state.withLock { current in
            guard !current.ending, !current.finished else { return }
            current.ending = true
            signalAll(SIGHUP)
            poke()
        }
    }

    func run(_ sink: TerminalSink) async -> Int32? {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { [self] in
                Thread.detachNewThread { [self] in watchExit() }
                carry(sink)
                continuation.resume(returning: finish(sink))
            }
        }
    }

    // MARK: The I/O thread

    /// Wakes the I/O thread. Called with the state locked and never once `finished` (the pipe
    /// closes then), so no other file that took the descriptor's number is ever written.
    private func poke() {
        var byte: UInt8 = 1
        _ = Darwin.write(wake.write, &byte, 1)
    }

    private func watchExit() {
        _ = Spawn.awaitExit(pid)
        state.withLock { current in
            current.exited = true
            if !current.ending { poke() }
        }
    }

    private func carry(_ sink: TerminalSink) {
        var foreground: pid_t = pid
        var readable = true
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: TerminalLimits.outputChunkBytes, alignment: 1)
        defer { buffer.deallocate() }
        while let pending = nextStep() {
            let sending = readable && sink.canSend()
            var polled = [
                pollfd(fd: master, events: Int16((sending ? POLLIN : 0) | (pending.isEmpty ? 0 : POLLOUT)), revents: 0),
                pollfd(fd: wake.read, events: Int16(POLLIN), revents: 0),
            ]
            let limit = readable && !sending ? Self.backoffMilliseconds : Self.pollMilliseconds
            _ = Spawn.retrying { Int(poll(&polled, 2, limit)) }
            if polled[1].revents != 0 { emptyWake() }
            if polled[0].revents & Int16(POLLOUT) != 0 { send(pending) }
            if sending, polled[0].revents & Int16(POLLIN | POLLHUP) != 0 {
                readable = readOnce(sink, buffer)
            }
            noteForeground(&foreground, sink)
        }
    }

    /// The input waiting, after applying a new size; nil once the terminal ends or its shell exited.
    private func nextStep() -> Data? {
        let (pending, size, over) = state.withLock { current in
            let taken = (current.pending, current.size, current.ending || current.exited)
            current.size = nil
            return taken
        }
        if var size = size.map(Self.window) { _ = ioctl(master, TIOCSWINSZ, &size) }
        return over ? nil : pending
    }

    static func window(_ size: TerminalSize) -> winsize {
        winsize(ws_row: UInt16(size.rows), ws_col: UInt16(size.columns), ws_xpixel: 0, ws_ypixel: 0)
    }

    private func emptyWake() {
        var bytes = [UInt8](repeating: 0, count: 64)
        while read(wake.read, &bytes, bytes.count) > 0 {}
    }

    /// Writes what it can of `pending`; the rest stays queued, after anything queued since.
    private func send(_ pending: Data) {
        let written = pending.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
        state.withLock { $0.pending.removeFirst(max(0, min(written, $0.pending.count))) }
    }

    /// One read. False once the PTY reads an end: every process closed its side.
    private func readOnce(_ sink: TerminalSink, _ buffer: UnsafeMutableRawBufferPointer) -> Bool {
        let count = read(master, buffer.baseAddress, buffer.count)
        if count > 0 { sink.output(Data(buffer[..<count])) }
        return count != 0
    }

    /// While the terminal ends: what is waiting on the PTY is read, up to `drainBytes` a call, and
    /// goes only while the sink takes it (the client's link is not behind); the rest is dropped,
    /// so an ending terminal never floods the connection.
    private func drain(_ sink: TerminalSink) {
        var buffer = [UInt8](repeating: 0, count: TerminalLimits.outputChunkBytes)
        var left = Self.drainBytes
        var count = read(master, &buffer, buffer.count)
        while count > 0, left > 0 {
            if sink.canSend() { sink.output(Data(buffer[..<count])) }
            left -= count
            count = read(master, &buffer, buffer.count)
        }
    }

    private func noteForeground(_ last: inout pid_t, _ sink: TerminalSink) {
        let group = tcgetpgrp(master)
        guard group > 0, group != last else { return }
        last = group
        sink.foreground(group == pid ? nil : Self.name(of: group))
    }

    static func name(of pid: pid_t) -> String? {
        var name = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return nil }
        return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    // MARK: Ending

    /// Hangs up whatever is left, kills what outlives the grace, closes the PTY and collects
    /// the shell.
    private func finish(_ sink: TerminalSink) -> Int32? {
        state.withLock { current in
            current.ending = true
            signalAll(SIGHUP)
        }
        let deadline = ContinuousClock.now + .milliseconds(TerminalLimits.killGraceMilliseconds)
        while ContinuousClock.now < deadline, !isQuiet() {
            drain(sink)
            usleep(20_000)
        }
        drain(sink)
        state.withLock { current in
            signalAll(SIGKILL)
            current.finished = true
            close(master)
            close(slave)
            close(wake.read)
            close(wake.write)
        }
        return Spawn.reap(pid).map(Self.exitStatus)
    }

    /// The shell exited and nothing else is left on the PTY.
    private func isQuiet() -> Bool {
        processesInSession().allSatisfy { $0 == pid } && state.withLock { $0.exited }
    }

    /// Every process of the shell's session, and its group. Called only before `finished`,
    /// while the shell is uncollected: its pid, which is the session's id, is no other's.
    private func signalAll(_ signal: Int32) {
        for process in processesInSession() where process != pid {
            kill(process, signal)
        }
        killpg(pid, signal)
    }

    /// The processes of the shell's session: every job it started, in whatever group, also once
    /// the shell has exited and the session has lost the PTY. A process that started a session
    /// of its own (`setsid`, a daemon) is not one of them.
    private func processesInSession() -> [pid_t] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        return pids.prefix(max(Int(count), 0)).filter { $0 > 0 && getsid($0) == pid }
    }

    /// A wait status as a shell reports it: the exit code, or 128 + n for signal n.
    static func exitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }
}

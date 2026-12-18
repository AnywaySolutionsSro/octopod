import Darwin
import Foundation
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

/// TERM1's PTY on `/bin/sh` with a clean environment in a temporary folder. Nothing here runs a
/// login shell, a profile, or a command of the user's.
@Suite(.realProcesses, .timeLimit(.minutes(1))) struct PseudoTerminalTests {
    static let environment = ["PATH": "/usr/bin:/bin", "MARK": "only-this"]

    /// What the sink saw.
    final class Seen: Sendable {
        private let state = Mutex<(output: Data, foreground: [String?])>((Data(), []))
        let sending: Mutex<Bool>

        init(sending: Bool = true) {
            self.sending = Mutex(sending)
        }

        var text: String { String(decoding: state.withLock { $0.output }, as: UTF8.self) }
        var foreground: [String?] { state.withLock { $0.foreground } }

        var sink: TerminalSink {
            TerminalSink(
                canSend: { self.sending.withLock { $0 } },
                output: { data in self.state.withLock { $0.output.append(data) } },
                foreground: { name in self.state.withLock { $0.foreground.append(name) } })
        }
    }

    func call(_ script: String, in folder: URL, size: TerminalSize = TerminalSize(columns: 100, rows: 30)) -> TerminalCall {
        TerminalCall(
            executable: URL(fileURLWithPath: "/bin/sh"), args: ["-c", script], environment: Self.environment, cwd: folder, size: size)
    }

    @Test func itRunsInTheFolderOnAPtyOfTheSizeAndTakesInput() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let terminal = try PseudoTerminal.spawn(call(
            "stty size; pwd; echo $MARK; test -t 0 && echo tty; read line; echo got:$line; exit 3", in: folder.base))
        let seen = Seen()
        let running = Task { await terminal.run(seen.sink) }
        #expect(await eventually { seen.text.contains("only-this") })
        #expect(terminal.write(Data("hello\r".utf8)))
        #expect(await running.value == 3)
        #expect(seen.text.contains("30 100") && seen.text.contains(folder.base.path) && seen.text.contains("tty"))
        #expect(seen.text.contains("got:hello"))
        // Ended: it takes no more, and a second end changes nothing.
        terminal.terminate()
    }

    @Test func aResizeReachesTheProgramAndAnEndKillsWhatIgnoresTheHangUp() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let script = "trap 'stty size' WINCH; trap '' HUP; (trap '' HUP; exec /bin/sleep 30) & echo child:$!; "
            + "while :; do /bin/sleep 0.05; done"
        let terminal = try PseudoTerminal.spawn(call(script, in: folder.base))
        let seen = Seen()
        let running = Task { await terminal.run(seen.sink) }
        #expect(await eventually { seen.text.contains("child:") })
        terminal.resize(TerminalSize(columns: 0, rows: 0))
        terminal.resize(TerminalSize(columns: 132, rows: 50))
        #expect(await eventually { seen.text.contains("50 132") })
        let child = try #require(seen.text.components(separatedBy: "child:").last?.prefix { $0.isNumber }).description
        let pid = try #require(pid_t(child))
        let started = ContinuousClock.now
        terminal.terminate()
        terminal.terminate()
        // Taken after the end began, and dropped.
        #expect(terminal.write(Data("ls\r".utf8)))
        // Neither ignored the hang-up for long: both were killed after the grace.
        #expect(await running.value == 128 + SIGKILL)
        #expect(ContinuousClock.now - started >= .milliseconds(TerminalLimits.killGraceMilliseconds))
        // Killed; launchd collects it a moment later (until then a zombie answers `kill(pid, 0)`).
        #expect(await eventually { kill(pid, 0) == -1 && errno == ESRCH })
    }

    @Test func theForegroundProgramIsNamedWhileItRuns() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        // Keep the child in the foreground until we have observed its name.
        // The shell then becomes sleep in its own group, reported as nil.
        let terminal = try PseudoTerminal.spawn(call("set -m; /usr/bin/head -n 1; exec /bin/sleep 60", in: folder.base))
        let seen = Seen()
        let running = Task { await terminal.run(seen.sink) }
        #expect(await eventually { seen.foreground.contains("head") })
        #expect(terminal.write(Data("done\r".utf8)))
        #expect(await eventually { seen.foreground.last == .some(nil) })
        terminal.terminate()
        #expect(await running.value == 128 + SIGHUP)
    }

    @Test func outputWaitsForTheLink() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let terminal = try PseudoTerminal.spawn(call("printf hello; exit 0", in: folder.base))
        let seen = Seen(sending: false)
        let running = Task { await terminal.run(seen.sink) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(seen.text.isEmpty)
        seen.sending.withLock { $0 = true }
        #expect(await running.value == 0)
        #expect(seen.text == "hello")
    }

    /// What waits on the PTY when it ends still goes while the link takes it, and is dropped
    /// while the link is behind: an ending terminal never floods the connection.
    @Test(arguments: [true, false])
    func whatWaitsOnThePtyGoesWhenItEndsOnlyWhileTheLinkTakesIt(linkTakesIt: Bool) async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let ready = folder.base.appendingPathComponent("written").path
        let terminal = try PseudoTerminal.spawn(call("printf hello && : > written; exec /bin/sleep 30", in: folder.base))
        let seen = Seen(sending: false)
        let running = Task { await terminal.run(seen.sink) }
        // A timer cannot establish that the child wrote anything. Publish the
        // final link state atomically with termination so drain cannot race it.
        #expect(await eventually { FileManager.default.fileExists(atPath: ready) })
        #expect(seen.text.isEmpty)
        seen.sending.withLock { allowed in
            terminal.terminate()
            allowed = linkTakesIt
        }
        #expect(await running.value == 128 + SIGHUP)
        #expect(seen.text == (linkTakesIt ? "hello" : ""))
    }

    @Test func inputBeyondTheBoundIsRefused() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let terminal = try PseudoTerminal.spawn(call("/bin/sleep 30", in: folder.base))
        #expect(!terminal.write(Data(count: TerminalLimits.maxPendingInput + 1)))
        #expect(terminal.write(Data(count: TerminalLimits.maxPendingInput)))
        terminal.terminate()
        #expect(await terminal.run(Seen().sink) == 128 + SIGHUP)
    }

    @Test func whatCannotStartIsRefused() throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let missing = TerminalCall(
            executable: URL(fileURLWithPath: "/nonexistent/sh"), args: [], environment: [:], cwd: folder.base, size: .standard)
        #expect(throws: TerminalLaunchError.notExecutable) { try PseudoTerminal.spawn(missing) }
        let invalid = [
            call("echo \u{0}", in: folder.base),
            TerminalCall(executable: URL(fileURLWithPath: "/bin/sh"), args: [], environment: ["A=B": "c"], cwd: folder.base, size: .standard),
            TerminalCall(executable: URL(fileURLWithPath: "/bin/sh"), args: [], environment: ["": "c"], cwd: folder.base, size: .standard),
            call("true", in: folder.base, size: TerminalSize(columns: 0, rows: 0)),
        ]
        for call in invalid {
            #expect(throws: TerminalLaunchError.failed(errno: EINVAL)) { try PseudoTerminal.spawn(call) }
        }
        #expect(throws: TerminalLaunchError.failed(errno: ENOENT)) {
            try PseudoTerminal.spawn(TerminalCall(
                executable: URL(fileURLWithPath: "/bin/sh"), args: [], environment: [:], cwd: folder.base.appendingPathComponent("gone"),
                size: .standard))
        }
    }

    @Test func theLauncherStartsAPseudoTerminal() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let terminal = try PseudoTerminalLauncher().launch(call("exit 5", in: folder.base))
        #expect(await terminal.run(Seen().sink) == 5)
    }

    @Test func aTestThatDidNotOptInStartsNothing() throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        RealProcesses.$decided.withValue(true) {
            #expect(throws: TerminalLaunchError.refused) { try PseudoTerminalLauncher().launch(call("true", in: folder.base)) }
        }
    }

    @Test func theSmallParts() {
        #expect(throws: TerminalLaunchError.failed(errno: EPERM)) { try PseudoTerminal.check(EPERM) }
        errno = EBADF
        #expect(throws: TerminalLaunchError.failed(errno: EBADF)) { try PseudoTerminal.checkErrno(-1) }
        #expect(PseudoTerminal.name(of: -1) == nil)
        #expect(PseudoTerminal.exitStatus(3 << 8) == 3)
        #expect(PseudoTerminal.exitStatus(SIGKILL) == 137)
        let window = PseudoTerminal.window(TerminalSize(columns: 90, rows: 20))
        #expect(window.ws_col == 90 && window.ws_row == 20)
    }
}

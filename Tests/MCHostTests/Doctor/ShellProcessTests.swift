import Darwin
import Foundation
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

/// The real shell runner (CMD1), on `/bin/sh`, `/bin/echo` and `/bin/sleep` in a temporary
/// folder. Nothing here runs a command of the user's.
@Suite(.realProcesses, .timeLimit(.minutes(1))) struct ShellProcessTests {
    static let environment = ["PATH": "/usr/bin:/bin", "MARK": "only-this"]

    final class Collected: Sendable {
        private let chunks = Mutex<[(ShellStream, Data)]>([])
        func add(_ stream: ShellStream, _ data: Data) { chunks.withLock { $0.append((stream, data)) } }
        func text(_ stream: ShellStream) -> String {
            String(decoding: chunks.withLock { $0.filter { $0.0 == stream }.map(\.1).reduce(Data(), +) }, as: UTF8.self)
        }
    }

    func call(_ script: String, in folder: URL, executable: String = "/bin/sh") -> ShellCall {
        ShellCall(executable: URL(fileURLWithPath: executable), args: ["-c", script], environment: Self.environment, cwd: folder)
    }

    @Test func itStreamsBothStreamsInTheFolderWithItsStdinClosed() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let collected = Collected()
        let ending = await SpawnedShellProcess().run(
            call("/bin/echo out; /bin/echo err >&2; pwd; echo $MARK; cat; /bin/echo end; exit 4", in: folder.base),
            timeout: .seconds(20), control: ShellControl(), output: collected.add)
        #expect(ending == .exited(4))
        #expect(collected.text(.stdout) == "out\n\(folder.base.path)\nonly-this\nend\n")
        #expect(collected.text(.stderr) == "err\n")
    }

    @Test func stopKillsTheWholeGroup() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let control = ShellControl()
        let started = ContinuousClock.now
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            control.stop()
        }
        let ending = await SpawnedShellProcess().run(
            call("/bin/sleep 30 & /bin/sleep 30; wait", in: folder.base), timeout: .seconds(40), control: control, output: { _, _ in })
        #expect(ending == .stopped)
        #expect(ContinuousClock.now - started < .seconds(20))
    }

    @Test func aStopBeforeTheStartIsCarriedOutAtOnce() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let control = ShellControl()
        control.stop()
        let ending = await SpawnedShellProcess().run(
            call("/bin/sleep 30", in: folder.base), timeout: .seconds(40), control: control, output: { _, _ in })
        #expect(ending == .stopped && control.isStopped)
    }

    @Test func theTimeLimitKillsIt() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let ending = await SpawnedShellProcess().run(
            call("/bin/sleep 30", in: folder.base), timeout: .milliseconds(300), control: ShellControl(), output: { _, _ in })
        #expect(ending == .timedOut)
    }

    @Test func aShellThatCannotStartRunsNothing() async throws {
        let folder = try HookTestFolder()
        defer { folder.cleanup() }
        let ending = await SpawnedShellProcess().run(
            call("true", in: folder.base, executable: folder.base.appendingPathComponent("no-shell").path), timeout: .seconds(5),
            control: ShellControl(), output: { _, _ in })
        #expect(ending == .notStarted)
    }

    @Test func endingsReadAsTheyHappened() {
        #expect(SpawnedShellProcess.ending(GroupRun.Outcome(status: 0, timedOut: false), stopped: false) == .exited(0))
        #expect(SpawnedShellProcess.ending(GroupRun.Outcome(status: nil, timedOut: true), stopped: true) == .timedOut)
        #expect(SpawnedShellProcess.ending(GroupRun.Outcome(status: 137, timedOut: false), stopped: true) == .stopped)
        #expect(SpawnedShellProcess.ending(GroupRun.Outcome(status: nil, timedOut: false), stopped: false) == .stopped)
    }

    /// The whole way through the engine with the real runner: `/bin/sh -l -c /bin/echo …`.
    @Test func theEngineRunsAnEchoOnTheRealShell() async throws {
        let h = try await EngineHarness(scripts: [:], drivers: ComposeDrivers().drivers)
        defer { h.cleanup() }
        var state = ShellState()
        state.program = "/bin/sh"
        await h.engine.useShell(state)
        let id = try await h.start()
        let client = ClientOutbox()
        client.setFeatures(ClientFeature.current)
        let reply = await h.engine.handle(
            .runShell(sessionId: id, runId: UUID(), command: "/bin/echo hello", directory: h.projectPath), client: client)
        #expect(ShellEngineTests.updates(reply).first?.state == .running)
        #expect(await eventually { await h.engine.shell.running.isEmpty })
        let updates = ShellEngineTests.updates(await received(client))
        #expect(updates.map(\.output).joined() == "hello\n" && updates.last?.exitStatus == 0)
    }
}

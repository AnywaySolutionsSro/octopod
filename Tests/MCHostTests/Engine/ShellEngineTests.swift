import Foundation
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

/// A shell runner that runs nothing: it records each call and plays `script`.
final class FakeShell: ShellProcessRunning {
    typealias Script = @Sendable (ShellControl, @escaping @Sendable (ShellStream, Data) -> Void) async -> ShellEnding
    private let recorded = Mutex<[ShellCall]>([])
    let script: Script

    init(_ script: @escaping Script) {
        self.script = script
    }

    var calls: [ShellCall] { recorded.withLock { $0 } }

    func run(
        _ call: ShellCall, timeout: Duration, control: ShellControl, output: @escaping @Sendable (ShellStream, Data) -> Void
    ) async -> ShellEnding {
        recorded.withLock { $0.append(call) }
        return await script(control, output)
    }

    /// Runs until **Stop**.
    static let untilStopped = FakeShell { control, _ in
        while !control.isStopped { try? await Task.sleep(for: .milliseconds(5)) }
        return .stopped
    }
}

/// CMD1 on the host: `!` commands run in the session's folder with the agents' environment,
/// stream to the client that asked, stop on request, need a laptop's proof for exactly the
/// session, folder and command, and reach the agent once, with the next message.
@Suite(.timeLimit(.minutes(1))) struct ShellEngineTests {
    static let runId = UUID(uuidString: "00000000-0000-4000-8000-0000000000c1")!

    func harness(_ shell: FakeShell, log: DriveLog = DriveLog(), program: String? = "/bin/fake-shell") async throws
        -> (EngineHarness, ComposeDrivers)
    {
        let drivers = ComposeDrivers()
        let h = try await EngineHarness(scripts: [:], drivers: drivers.drivers, log: log.sink)
        var state = ShellState()
        state.runner = shell
        state.program = program
        state.flush = .milliseconds(5)
        await h.engine.useShell(state)
        return (h, drivers)
    }

    func local() -> ClientOutbox {
        let outbox = ClientOutbox()
        outbox.setFeatures(ClientFeature.current)
        return outbox
    }

    func remote(_ key: LaptopKey?) -> ClientOutbox {
        let outbox = local()
        outbox.setPresence(.remote(key: key?.raw))
        return outbox
    }

    func run(_ h: EngineHarness, _ id: String, _ command: String, runId: UUID = runId, directory: String? = nil,
             proof: PresenceProof? = nil, client: ClientOutbox?) async -> [ServerMessage] {
        await h.engine.handle(
            .runShell(sessionId: id, runId: runId, command: command, directory: directory ?? h.projectPath, proof: proof), client: client)
    }

    func settled(_ h: EngineHarness) async -> Bool {
        await eventually { await h.engine.shell.running.isEmpty }
    }

    static func updates(_ messages: [ServerMessage]) -> [ShellRunUpdate] {
        messages.compactMap { if case .shellRun(let update) = $0 { update } else { nil } }
    }

    @Test func aLocalCommandRunsInTheSessionsFolderAndStreamsToItsClient() async throws {
        let shell = FakeShell { _, output in
            output(.stdout, Data("hel".utf8))
            try? await Task.sleep(for: .milliseconds(80))
            output(.stdout, Data("lo\n".utf8))
            output(.stderr, Data("warn".utf8))
            return .exited(0)
        }
        let log = DriveLog()
        let (h, _) = try await harness(shell, log: log)
        defer { h.cleanup() }
        let id = try await h.start()
        let client = local()
        #expect(await h.engine.handle(.readShellDirectory(sessionId: id)) == [.shellDirectory(sessionId: id, directory: h.projectPath)])
        let reply = await run(h, id, "echo secret-token", client: client)
        let started = ShellRunUpdate(
            runId: Self.runId, sessionId: id, command: "echo secret-token", directory: h.projectPath, output: "", state: .running)
        #expect(reply == [.shellRun(started)])
        #expect(await settled(h))
        let updates = Self.updates(await received(client))
        #expect(updates.map(\.output).joined() == "hello\nwarn")
        #expect(updates.count >= 2 && updates.dropLast().allSatisfy { $0.state == .running })
        #expect(updates.last?.state == .exited && updates.last?.exitStatus == 0 && updates.last?.truncated == false)
        let call = try #require(shell.calls.first)
        #expect(call.executable.path == "/bin/fake-shell" && call.args == ["-l", "-c", "echo secret-token"])
        #expect(call.cwd.path == h.projectPath)
        #expect(call.environment["ANTHROPIC_API_KEY"] == nil && call.environment["PATH"] != nil)
        // The log says a command ran and how it ended, never the command.
        #expect(log.contains("running a shell command for session \(id)") && log.contains("ended: exit 0"))
        #expect(!log.contains("secret-token"))
    }

    @Test func theOutputReachesTheAgentOnceWithTheNextMessage() async throws {
        let shell = FakeShell { _, output in
            output(.stdout, Data("a\n".utf8))
            output(.stderr, Data("\u{1B}[31mbad\u{1B}[0m".utf8))
            return .exited(2)
        }
        let (h, drivers) = try await harness(shell)
        defer { h.cleanup() }
        let id = try await h.start(prompt: "fix the bug")
        _ = await run(h, id, "make", client: local())
        #expect(await settled(h))
        for text in ["/status now", "what failed?", "thanks"] {
            _ = await h.engine.handle(.sendText(sessionId: id, text: text, clientId: UUID()))
        }
        let entry = ShellContext.Entry(command: "make", stdout: "a", stderr: "bad", exitStatus: 2)
        let inputs = drivers.last?.calls.inputs.map(\.text)
        #expect(inputs == ["fix the bug", "/status now", ShellContext.attach([entry], to: "what failed?"), "thanks"])
    }

    @Test func refusalsRunNothing() async throws {
        let shell = FakeShell { _, _ in .exited(0) }
        let (h, _) = try await harness(shell)
        defer { h.cleanup() }
        let id = try await h.start()
        let older = ClientOutbox()
        #expect(await run(h, id, "ls", client: nil) == [.error(HostEngine.shellOldClient)])
        #expect(await run(h, id, "ls", client: older) == [.error(HostEngine.shellOldClient)])
        #expect(await run(h, id, "echo \u{7}", client: local()) == [.error(HostEngine.shellInvalid)])
        #expect(await run(h, "gone", "ls", client: local()) == [.error(HostErrorText.unknownSession)])
        #expect(await h.engine.handle(.readShellDirectory(sessionId: "gone")) == [.error(HostErrorText.unknownSession)])
        #expect(await run(h, id, "ls", directory: "/tmp", client: local()) == [.error(HostEngine.shellFolderChanged)])
        #expect(await h.engine.handle(.stopShell(sessionId: id, runId: Self.runId)) == [.error(HostEngine.shellNotRunning)])
        try FileManager.default.removeItem(atPath: h.projectPath)
        #expect(await run(h, id, "ls", client: local()) == [.error(HostEngine.shellNoFolder)])
        #expect(shell.calls.isEmpty)
        try h.store.rawDatabase.execute("DROP TABLE sessions")
        #expect(await h.engine.handle(.readShellDirectory(sessionId: id)) == [.error(HostErrorText.storeFailure)])
    }

    @Test func stopKillsTheRunAndNoMoreThanTheLimitRunAtOnce() async throws {
        let (h, _) = try await harness(FakeShell.untilStopped, program: nil)
        defer { h.cleanup() }
        let id = try await h.start()
        let client = local()
        let ids = (0..<ShellLimits.maxRunning).map { _ in UUID() }
        for runId in ids {
            #expect(Self.updates(await run(h, id, "sleep 30", runId: runId, client: client)).count == 1)
        }
        #expect(await run(h, id, "sleep 30", runId: UUID(), client: client) == [.error(HostEngine.shellBusy)])
        #expect(await run(h, id, "sleep 30", runId: ids[0], client: client) == [.error(HostEngine.shellBusy)])
        #expect(await h.engine.handle(.stopShell(sessionId: "other", runId: ids[0])) == [.error(HostEngine.shellNotRunning)])
        for runId in ids {
            #expect(await h.engine.handle(.stopShell(sessionId: id, runId: runId)) == [])
        }
        #expect(await settled(h))
        let finished = Self.updates(await received(client)).filter(\.isFinished)
        #expect(finished.count == ids.count && finished.allSatisfy { $0.state == .stopped && $0.exitStatus == nil })
        #expect(await h.engine.shell.context[id]?.count == ids.count)
    }

    @Test func aShellThatDoesNotStartOrRunsOutOfTimeSaysSo() async throws {
        let endings = Mutex<[ShellEnding]>([.notStarted, .timedOut])
        let shell = FakeShell { _, output in
            output(.stdout, Data("x".utf8))
            return endings.withLock { $0.removeFirst() }
        }
        let (h, _) = try await harness(shell)
        defer { h.cleanup() }
        let id = try await h.start()
        let client = local()
        _ = await run(h, id, "a", runId: UUID(), client: client)
        #expect(await settled(h))
        _ = await run(h, id, "b", runId: UUID(), client: client)
        #expect(await settled(h))
        let finished = Self.updates(await received(client)).filter(\.isFinished)
        #expect(finished.map(\.state) == [.failed, .timedOut])
        #expect(finished.first?.output == HostEngine.shellNotStarted)
        // Only the run that started goes to the agent.
        #expect(await h.engine.shell.context[id] == [ShellContext.Entry(command: "b", stdout: "x", stderr: "", exitStatus: nil)])
    }

    @Test func fromALaptopOnlyAProofForThisSessionFolderAndCommandRunsIt() async throws {
        let shell = FakeShell { _, _ in .exited(0) }
        let (h, _) = try await harness(shell)
        defer { h.cleanup() }
        let id = try await h.start()
        let laptop = LaptopKey()
        let client = remote(laptop)
        #expect(await run(h, id, "gcloud auth login", client: client) == [.error(PresenceGate.Refusal.missing.message)])
        for statement in [
            PresenceStatement.shell(sessionId: id, directory: h.projectPath, command: "gcloud auth list"),
            .shell(sessionId: "other", directory: h.projectPath, command: "gcloud auth login"),
            .shell(sessionId: id, directory: "/tmp", command: "gcloud auth login"),
        ] {
            let wrong = try laptop.proof(statement, at: h.clock.now)
            #expect(await run(h, id, "gcloud auth login", proof: wrong, client: client) == [.error(PresenceGate.Refusal.invalid.message)])
        }
        // A proof for another folder cannot be used by naming that folder either.
        let elsewhere = try laptop.proof(.shell(sessionId: id, directory: "/tmp", command: "ls"), at: h.clock.now)
        #expect(await run(h, id, "ls", directory: "/tmp", proof: elsewhere, client: client) == [.error(HostEngine.shellFolderChanged)])
        #expect(await run(h, id, "ls", client: remote(nil)) == [.error(PresenceGate.Refusal.notEnrolled.message)])
        #expect(shell.calls.isEmpty)
        let proof = try laptop.proof(.shell(sessionId: id, directory: h.projectPath, command: "gcloud auth login"), at: h.clock.now)
        #expect(Self.updates(await run(h, id, "gcloud auth login", proof: proof, client: client)).first?.state == .running)
        #expect(await settled(h))
        #expect(shell.calls.count == 1)
    }

    @Test func theWordsForEachEnding() {
        let endings: [ShellEnding] = [.exited(3), .timedOut, .stopped, .notStarted]
        #expect(endings.map(HostEngine.state(of:)) == [.exited, .timedOut, .stopped, .failed])
        #expect(endings.map(HostEngine.logWord) == ["exit 3", "timed out", "stopped", "did not start"])
        #expect(HostEngine.shellDirectory(recorded: nil, project: "/p") == "/p")
    }
}

/// What one run keeps of its output.
@Suite struct ShellOutputTests {
    @Test func theOutputIsCappedForTheClientAndForTheAgent() {
        let output = ShellOutput()
        output.append(.stdout, Data(repeating: 0x61, count: ShellLimits.maxOutputBytes - 2))
        output.append(.stderr, Data("bcd".utf8))
        #expect(output.truncated)
        let taken = output.take(final: false)
        #expect(taken.utf8.count == ShellLimits.maxOutputBytes && taken.hasSuffix("abc"))
        output.append(.stdout, Data("z".utf8))
        #expect(output.take(final: true).isEmpty)
        let context = output.context()
        #expect(context.stdout.utf8.count <= ShellLimits.contextBytes && context.stderr == "bcd")
    }

    @Test func aCharacterCutBetweenChunksWaitsForItsRest() {
        let output = ShellOutput()
        let euro = Array("€".utf8)
        output.append(.stdout, Data([0x41] + euro.prefix(2)))
        #expect(output.take(final: false) == "A")
        output.append(.stdout, Data(euro.suffix(1)))
        #expect(output.take(final: false) == "€")
        output.append(.stdout, Data(euro.prefix(1)))
        #expect(output.take(final: true) == "\u{FFFD}")
    }

    @Test func theCompletePrefixEndsOnACharacter() {
        let smile = Array("😀".utf8)
        #expect(ShellOutput.completePrefix(Data()) == 0)
        #expect(ShellOutput.completePrefix(Data("ab".utf8)) == 2)
        #expect(ShellOutput.completePrefix(Data(smile)) == 4)
        #expect(ShellOutput.completePrefix(Data(smile.prefix(3))) == 0)
        #expect(ShellOutput.completePrefix(Data([0x61] + smile.prefix(1))) == 1)
        #expect(ShellOutput.completePrefix(Data("é".utf8)) == 2)
        // Stray continuation bytes are passed on as they are.
        #expect(ShellOutput.completePrefix(Data([0x80, 0x80, 0x80])) == 3)
    }

    @Test func onlyTheLastRunsWaitForTheAgent() {
        var state = ShellState()
        for index in 0..<(ShellLimits.maxContextRuns + 2) {
            state.keep(ShellContext.Entry(command: "c\(index)", stdout: "", stderr: "", exitStatus: 0), for: "s")
        }
        #expect(state.context["s"]?.map(\.command).first == "c2")
        #expect(state.context["s"]?.count == ShellLimits.maxContextRuns)
    }
}

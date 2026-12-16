import Foundation
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

/// A terminal that runs nothing: it records what it was given and plays `script`.
final class FakeTerminal: TerminalProcess {
    typealias Script = @Sendable (FakeTerminal, TerminalSink) async -> Int32?
    private let state = Mutex<(written: [Data], sizes: [TerminalSize], terminations: Int)>(([], [], 0))
    let accepts: Bool
    let script: Script

    init(accepts: Bool = true, _ script: @escaping Script) {
        self.accepts = accepts
        self.script = script
    }

    var written: [Data] { state.withLock { $0.written } }
    var sizes: [TerminalSize] { state.withLock { $0.sizes } }
    var terminations: Int { state.withLock { $0.terminations } }

    func write(_ data: Data) -> Bool {
        state.withLock { $0.written.append(data) }
        return accepts
    }

    func resize(_ size: TerminalSize) {
        state.withLock { $0.sizes.append(size) }
    }

    func terminate() {
        state.withLock { $0.terminations += 1 }
    }

    func run(_ sink: TerminalSink) async -> Int32? {
        await script(self, sink)
    }

    /// Runs until it is terminated; then hung up.
    static let untilEnded: Script = { terminal, sink in
        while terminal.terminations == 0 {
            _ = sink.canSend()
            try? await Task.sleep(for: .milliseconds(5))
        }
        return 129
    }
}

/// Starts fake terminals, or fails as told.
final class FakeTerminalLauncher: TerminalLaunching {
    private let state = Mutex<(calls: [TerminalCall], made: [FakeTerminal])>(([], []))
    let failure: TerminalLaunchError?
    let make: @Sendable () -> FakeTerminal

    init(failure: TerminalLaunchError? = nil, make: @escaping @Sendable () -> FakeTerminal = { FakeTerminal(FakeTerminal.untilEnded) }) {
        self.failure = failure
        self.make = make
    }

    var calls: [TerminalCall] { state.withLock { $0.calls } }
    var made: [FakeTerminal] { state.withLock { $0.made } }

    func launch(_ call: TerminalCall) throws(TerminalLaunchError) -> any TerminalProcess {
        state.withLock { $0.calls.append(call) }
        if let failure { throw failure }
        let terminal = make()
        state.withLock { $0.made.append(terminal) }
        return terminal
    }
}

/// TERM1 on the host: terminals open in a session's folder or the home folder with the agents'
/// environment, stream to the client that opened them and to it alone, need a laptop's proof
/// for exactly the terminal, place and folder, and end with their client, their session and
/// the host.
@Suite(.timeLimit(.minutes(1))) struct TerminalEngineTests {
    static let size = TerminalSize(columns: 100, rows: 30)

    struct Harness {
        let h: EngineHarness
        let home: String
        let launcher: FakeTerminalLauncher
        let log: DriveLog
        let drivers: ComposeDrivers

        func cleanup() {
            h.cleanup()
            try? FileManager.default.removeItem(atPath: home)
        }
    }

    func harness(_ launcher: FakeTerminalLauncher = FakeTerminalLauncher(), home: Bool = true) async throws -> Harness {
        let drivers = ComposeDrivers()
        let log = DriveLog()
        let folder = realTemporaryDirectory() + "/mc-home-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let h = try EngineHarness(
            log: log.sink, timeline: DriveScripts.timeline(), codexPath: "/opt/codex/bin/codex", scripts: [:], drivers: drivers.drivers,
            home: home ? folder : nil)
        try await h.engine.start()
        var state = TerminalState()
        state.launcher = launcher
        state.program = "/bin/fake-shell"
        await h.engine.useTerminals(state)
        return Harness(h: h, home: folder, launcher: launcher, log: log, drivers: drivers)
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

    func open(
        _ t: Harness, _ place: TerminalPlace, id: UUID = UUID(), directory: String? = nil, size: TerminalSize = size,
        proof: PresenceProof? = nil, client: ClientOutbox?
    ) async -> [ServerMessage] {
        let folder = directory ?? (place == .home ? t.home : t.h.projectPath)
        return await t.h.engine.handle(
            .openTerminal(terminalId: id, place: place, directory: folder, size: size, proof: proof), client: client)
    }

    func settled(_ t: Harness) async -> Bool {
        await eventually { await t.h.engine.terminals.open.isEmpty }
    }

    @Test func aHomeTerminalRunsTheLoginShellThereAndStreamsToItsClient() async throws {
        let launcher = FakeTerminalLauncher {
            FakeTerminal { _, sink in
                sink.output(Data("secret-output\r\n".utf8))
                sink.foreground("vim")
                sink.foreground(nil)
                return 0
            }
        }
        let t = try await harness(launcher)
        defer { t.cleanup() }
        let client = local()
        #expect(await t.h.engine.handle(.readTerminalDirectory(place: .home)) == [.terminalDirectory(place: .home, directory: t.home)])
        let id = UUID()
        #expect(await open(t, .home, id: id, client: client) == [])
        #expect(await settled(t))
        #expect(await received(client) == [
            .terminalOpened(terminalId: id, directory: t.home),
            .terminalOutput(terminalId: id, data: Data("secret-output\r\n".utf8)),
            .terminalBusy(terminalId: id, program: "vim"),
            .terminalBusy(terminalId: id, program: nil),
            .terminalEnded(terminalId: id, end: .exited(0)),
        ])
        let call = try #require(launcher.calls.first)
        #expect(call.executable.path == "/bin/fake-shell" && call.args == ["-l"] && call.cwd.path == t.home && call.size == Self.size)
        #expect(call.environment["ANTHROPIC_API_KEY"] == nil && call.environment["PATH"] != nil)
        #expect(call.environment["TERM"] == "xterm-256color" && call.environment["COLORTERM"] == "truecolor")
        #expect(call.environment["LANG"] == "en_US.UTF-8" && call.environment["BROWSER"] == nil)
        // The log says a terminal opened and how it ended, never what it printed.
        #expect(t.log.contains("opened terminal \(id.uuidString.lowercased()) (home)") && t.log.contains("ended: exited"))
        #expect(!t.log.all.joined().contains("secret-output"))
    }

    @Test func aSessionsTerminalStartsInItsFolderAndEndsWithIt() async throws {
        let t = try await harness()
        defer { t.cleanup() }
        let id = try await t.h.start()
        let client = local()
        let place = TerminalPlace.session(id: id)
        #expect(await t.h.engine.handle(.readTerminalDirectory(place: place)) == [.terminalDirectory(place: place, directory: t.h.projectPath)])
        let terminalId = UUID()
        #expect(await open(t, place, id: terminalId, client: client) == [])
        #expect(t.launcher.calls.first?.cwd.path == t.h.projectPath)
        #expect(await t.h.engine.handle(.retire(sessionId: id)) == [])
        #expect(await settled(t))
        #expect(t.launcher.made.first?.terminations == 1)
        #expect(await received(client).last == .terminalEnded(terminalId: terminalId, end: .sessionEnded))
    }

    @Test func onlyItsClientTypesResizesAndClosesIt() async throws {
        let launcher = FakeTerminalLauncher { FakeTerminal(accepts: false, FakeTerminal.untilEnded) }
        let t = try await harness(launcher)
        defer { t.cleanup() }
        let client = local()
        let id = UUID()
        _ = await open(t, .home, id: id, client: client)
        let terminal = try #require(launcher.made.first)
        let unknown = [ServerMessage.error(HostEngine.terminalUnknown)]
        let other = local()
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data("ls\r".utf8)), client: other) == unknown)
        #expect(await t.h.engine.handle(.resizeTerminal(terminalId: id, size: Self.size), client: other) == unknown)
        #expect(await t.h.engine.handle(.closeTerminal(terminalId: id), client: other) == [])
        #expect(await t.h.engine.handle(.closeTerminal(terminalId: UUID()), client: client) == [])
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data("ls\r".utf8)), client: nil) == unknown)
        #expect(terminal.written.isEmpty && terminal.sizes.isEmpty && terminal.terminations == 0)
        // The owner: too much at once, and a terminal that does not read, are refused.
        let tooLong = Data(count: TerminalLimits.maxInputBytes + 1)
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: tooLong), client: client) == [.error(HostEngine.terminalInputTooLong)])
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data("ls\r".utf8), resume: true), client: client)
            == [.error(HostEngine.terminalNotReading)])
        #expect(terminal.written == [Data("ls\r".utf8)])
        let wide = TerminalSize(columns: 200, rows: 60)
        #expect(await t.h.engine.handle(.resizeTerminal(terminalId: id, size: wide), client: client) == [])
        #expect(await t.h.engine.handle(.resizeTerminal(terminalId: id, size: TerminalSize(columns: 1, rows: 1)), client: client)
            == [.error(HostEngine.terminalBadSize)])
        #expect(terminal.sizes == [wide])
        #expect(await t.h.engine.handle(.closeTerminal(terminalId: id), client: client) == [])
        #expect(await settled(t))
        #expect(await received(client).last == .terminalEnded(terminalId: id, end: .closed))
        #expect(await received(other).isEmpty)
    }

    /// Security review M2: a paste never arrives with a hole. After a refused piece every later
    /// one is refused, until the client resumes; a piece refused before the engine (a full lane)
    /// halts it the same way.
    @Test func afterARefusedPieceNothingIsWrittenUntilTheClientResumes() async throws {
        let launcher = FakeTerminalLauncher { FakeTerminal(accepts: false, FakeTerminal.untilEnded) }
        let t = try await harness(launcher)
        defer { t.cleanup() }
        let client = local()
        let id = UUID()
        _ = await open(t, .home, id: id, client: client)
        let terminal = try #require(launcher.made.first)
        func input(_ text: String, resume: Bool? = nil) async -> [ServerMessage] {
            await t.h.engine.handle(.terminalInput(terminalId: id, data: Data(text.utf8), resume: resume), client: client)
        }
        #expect(await input("a") == [.error(HostEngine.terminalNotReading)])
        #expect(await input("b") == [.error(HostEngine.terminalInputHalted)])
        #expect(terminal.written == [Data("a".utf8)])
        #expect(await input("c", resume: true) == [.error(HostEngine.terminalNotReading)])
        #expect(terminal.written == [Data("a".utf8), Data("c".utf8)])
        await t.h.engine.clientGone(client.id)
        #expect(await settled(t))
    }

    @Test func aPieceRefusedBeforeTheEngineHaltsTheInput() async throws {
        let t = try await harness()
        defer { t.cleanup() }
        let client = local()
        let id = UUID()
        _ = await open(t, .home, id: id, client: client)
        // Another connection's refusal, or an unknown terminal, halts nothing.
        let piece = { (terminal: UUID) in ClientMessage.terminalInput(terminalId: terminal, data: Data("x".utf8)) }
        await t.h.engine.requestRefused(piece(id), client: UUID())
        await t.h.engine.requestRefused(piece(UUID()), client: client.id)
        await t.h.engine.requestRefused(.listProjects, client: client.id)
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data("a".utf8)), client: client) == [])
        await t.h.engine.requestRefused(piece(id), client: client.id)
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data("b".utf8)), client: client)
            == [.error(HostEngine.terminalInputHalted)])
        // Too long a piece halts it too.
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data("c".utf8), resume: true), client: client) == [])
        let tooLong = Data(count: TerminalLimits.maxInputBytes + 1)
        _ = await t.h.engine.handle(.terminalInput(terminalId: id, data: tooLong), client: client)
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data("d".utf8)), client: client)
            == [.error(HostEngine.terminalInputHalted)])
        #expect(t.launcher.made.first?.written == [Data("a".utf8), Data("c".utf8)])
        await t.h.engine.clientGone(client.id)
        #expect(await settled(t))
    }

    /// Security review L1: the quit waits for the terminals' ends, within a bound.
    @Test func theQuitWaitsForTheTerminalsWithinABound() async throws {
        let stuck = FakeTerminalLauncher { FakeTerminal { _, _ in try? await Task.sleep(for: .seconds(30)); return 0 } }
        let t = try await harness(stuck)
        defer { t.cleanup() }
        _ = await open(t, .home, client: local())
        let started = ContinuousClock.now
        await t.h.engine.awaitTerminalsEnded(within: .milliseconds(100))
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(await t.h.engine.terminals.running.count == 1)
    }

    @Test func anAcceptedInputIsWritten() async throws {
        let t = try await harness()
        defer { t.cleanup() }
        let client = local()
        let id = UUID()
        _ = await open(t, .home, id: id, client: client)
        #expect(await t.h.engine.handle(.terminalInput(terminalId: id, data: Data([3])), client: client) == [])
        #expect(t.launcher.made.first?.written == [Data([3])])
        await t.h.engine.shutdownSessions(within: .seconds(5))
        // Returned only once the terminal ended.
        let left = await t.h.engine.terminals
        #expect(left.running.isEmpty && left.open.isEmpty)
        #expect(await received(client).last == .terminalEnded(terminalId: id, end: .hostStopping))
    }

    @Test func refusalsOpenNothing() async throws {
        let t = try await harness()
        defer { t.cleanup() }
        let id = try await t.h.start()
        #expect(await open(t, .home, client: nil) == [.error(HostEngine.terminalOldClient)])
        #expect(await open(t, .home, client: ClientOutbox()) == [.error(HostEngine.terminalOldClient)])
        #expect(await open(t, .home, size: TerminalSize(columns: 1, rows: 1), client: local()) == [.error(HostEngine.terminalBadSize)])
        #expect(await open(t, .session(id: "gone"), client: local()) == [.error(HostErrorText.unknownSession)])
        #expect(await t.h.engine.handle(.readTerminalDirectory(place: .session(id: "gone"))) == [.error(HostErrorText.unknownSession)])
        #expect(await open(t, .session(id: id), directory: "/tmp", client: local()) == [.error(HostEngine.terminalFolderChanged)])
        // Another spelling of the same folder is another folder.
        #expect(await open(t, .home, directory: t.home + "/../" + URL(fileURLWithPath: t.home).lastPathComponent, client: local())
            == [.error(HostEngine.terminalFolderChanged)])
        try FileManager.default.removeItem(atPath: t.home)
        #expect(await open(t, .home, client: local()) == [.error(HostEngine.terminalNoFolder)])
        #expect(t.launcher.calls.isEmpty)
    }

    @Test func withoutAHomeOrAStoreThereIsNoFolder() async throws {
        let t = try await harness(home: false)
        defer { t.cleanup() }
        #expect(await t.h.engine.handle(.readTerminalDirectory(place: .home)) == [.error(HostEngine.terminalNoHome)])
        try t.h.store.rawDatabase.execute("DROP TABLE sessions")
        #expect(await t.h.engine.handle(.readTerminalDirectory(place: .session(id: "s"))) == [.error(HostErrorText.storeFailure)])
    }

    @Test func theNumberOfTerminalsIsBounded() async throws {
        let t = try await harness()
        defer { t.cleanup() }
        let first = local()
        let id = UUID()
        for index in 0..<TerminalLimits.maxPerClient {
            #expect(await open(t, .home, id: index == 0 ? id : UUID(), client: first) == [])
        }
        let tooMany = [ServerMessage.error(HostEngine.terminalTooMany)]
        #expect(await open(t, .home, client: first) == tooMany)
        // The same id twice is refused, whoever asks.
        #expect(await open(t, .home, id: id, client: local()) == tooMany)
        let second = local()
        for _ in 0..<(TerminalLimits.maxOnHost - TerminalLimits.maxPerClient) {
            #expect(await open(t, .home, client: second) == [])
        }
        #expect(await open(t, .home, client: local()) == tooMany)
        #expect(t.launcher.calls.count == TerminalLimits.maxOnHost)
        await t.h.engine.clientGone(first.id)
        await t.h.engine.clientGone(second.id)
        #expect(await settled(t))
    }

    @Test func withoutAProgramGivenItIsTheUsersLoginShell() async throws {
        let t = try await harness()
        defer { t.cleanup() }
        var state = TerminalState()
        state.launcher = t.launcher
        await t.h.engine.useTerminals(state)
        _ = await open(t, .home, client: local())
        #expect(t.launcher.calls.first?.executable.path == LoginShellPath.userShell())
        await t.h.engine.shutdownSessions(within: .seconds(5))
        #expect(await settled(t))
    }

    @Test func aShellThatDidNotStartIsSaidSo() async throws {
        let t = try await harness(FakeTerminalLauncher(failure: .notExecutable))
        defer { t.cleanup() }
        #expect(await open(t, .home, client: local()) == [.error(HostEngine.terminalNotStarted)])
        #expect(t.log.contains("a terminal did not start"))
        #expect(await t.h.engine.terminals.open.isEmpty)
    }

    @Test func anEndingThatCannotBeReadIsSaidSo() async throws {
        let t = try await harness(FakeTerminalLauncher { FakeTerminal { _, _ in nil } })
        defer { t.cleanup() }
        let client = local()
        let id = UUID()
        _ = await open(t, .home, id: id, client: client)
        #expect(await settled(t))
        #expect(await received(client).last == .terminalEnded(terminalId: id, end: .failed(HostEngine.terminalNotCollected)))
    }

    /// A terminal ends with the connection that opened it, and waits while that link is behind.
    @Test func itEndsWithItsConnectionAndWaitsForItsLink() async throws {
        let seen = Mutex<[Bool]>([])
        let launcher = FakeTerminalLauncher {
            FakeTerminal { terminal, sink in
                seen.withLock { $0.append(sink.canSend()) }
                while terminal.terminations == 0 {
                    seen.withLock { $0.append(sink.canSend()) }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                return 129
            }
        }
        let t = try await harness(launcher)
        defer { t.cleanup() }
        let client = local()
        _ = await open(t, .home, client: client)
        #expect(await eventually { seen.withLock { $0.first } == true })
        client.notePushBacklog(TerminalLimits.outputBacklog)
        #expect(await eventually { seen.withLock { $0.last } == false })
        client.notePushBacklog(0)
        #expect(await eventually { seen.withLock { $0.last } == true })
        // Messages still on their way to the push lane count too (security review M1).
        for _ in 0..<TerminalLimits.outputBacklog { client.send(.pong(nonce: 0)) }
        #expect(client.unsent >= TerminalLimits.outputBacklog)
        #expect(await eventually { seen.withLock { $0.last } == false })
        client.finish()
        #expect(await settled(t))
        #expect(launcher.made.first?.terminations ?? 0 >= 1)
    }

    @Test func fromALaptopOnlyAProofForThisTerminalPlaceAndFolderOpensIt() async throws {
        let t = try await harness()
        defer { t.cleanup() }
        let session = try await t.h.start()
        let laptop = LaptopKey()
        let client = remote(laptop)
        let id = UUID()
        let place = TerminalPlace.session(id: session)
        #expect(await open(t, place, id: id, client: client) == [.error(PresenceGate.Refusal.missing.message)])
        for statement in [
            PresenceStatement.studioTerminal(terminalId: UUID(), place: place, directory: t.h.projectPath),
            .studioTerminal(terminalId: id, place: .home, directory: t.h.projectPath),
            .studioTerminal(terminalId: id, place: place, directory: "/tmp"),
        ] {
            let wrong = try laptop.proof(statement, at: t.h.clock.now)
            #expect(await open(t, place, id: id, proof: wrong, client: client) == [.error(PresenceGate.Refusal.invalid.message)])
        }
        // A proof for another folder cannot be used by naming that folder either: the host checks
        // the proof against its own folder.
        let elsewhere = try laptop.proof(.studioTerminal(terminalId: id, place: place, directory: "/tmp"), at: t.h.clock.now)
        #expect(await open(t, place, id: id, directory: "/tmp", proof: elsewhere, client: client)
            == [.error(PresenceGate.Refusal.invalid.message)])
        // A session the host does not know binds the folder asked for, and is refused after the check.
        let unknown = TerminalPlace.session(id: "gone")
        let gone = try laptop.proof(.studioTerminal(terminalId: id, place: unknown, directory: "/w"), at: t.h.clock.now)
        #expect(await open(t, unknown, id: id, directory: "/w", proof: gone, client: client) == [.error(HostErrorText.unknownSession)])
        #expect(await open(t, place, id: id, client: remote(nil)) == [.error(PresenceGate.Refusal.notEnrolled.message)])
        #expect(t.launcher.calls.isEmpty)
        let proof = try laptop.proof(.studioTerminal(terminalId: id, place: place, directory: t.h.projectPath), at: t.h.clock.now)
        #expect(await open(t, place, id: id, proof: proof, client: client) == [])
        #expect(t.launcher.calls.count == 1)
        // A proof opens one terminal once.
        #expect(await open(t, place, id: id, proof: proof, client: client) == [.error(PresenceGate.Refusal.replayed.message)])
        await t.h.engine.clientGone(client.id)
        #expect(await settled(t))
    }
}

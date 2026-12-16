import AppKit
import Foundation
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// TERM1 in the app: a terminal asks for its folder, is signed on a laptop for exactly that
/// terminal and folder, then streams both ways until it ends; output goes to the view's feed.
@MainActor
struct StudioTerminalClientTests {
    static let id = "s-7f3a"
    static let folder = "/Users/me/code/atelier"
    static let home = "/Users/me"
    let sent = SentMessages()

    func model(signer: FakePresenceSigner? = nil, features: Set<HostFeature> = HostFeature.current) -> AppModel {
        let sent = sent
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        model.onSend = { sent.record($0) }
        model.presenceSigner = signer
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: Fixtures.sessions, pending: [])))
        model.apply(hostFeatures: features)
        model.select(session: Self.id)
        model.show(.sessions)
        return model
    }

    var opens: [ClientMessage] {
        sent.all.filter { if case .openTerminal = $0 { true } else { false } }
    }

    /// A running session terminal, its id.
    func running(_ model: AppModel) throws -> UUID {
        model.openSessionTerminal()
        let terminal = try #require(model.terminals.terminals.last)
        model.apply(.terminalDirectory(place: terminal.place, directory: Self.folder))
        model.apply(.terminalOpened(terminalId: terminal.id, directory: Self.folder))
        return terminal.id
    }

    @Test func onTheStudioASessionTerminalOpensWithoutAProofAndStreams() throws {
        let model = model()
        var presented: [UUID] = []
        model.terminals.present = { presented.append($0) }
        #expect(model.canOpenStudioTerminal && model.canOpenSessionTerminal)
        model.openSessionTerminal()
        let terminal = try #require(model.terminals.terminals.first)
        #expect(presented == [terminal.id] && terminal.phase == .locating && terminal.title == model.selectedSession?.name)
        #expect(sent.all.last == .readTerminalDirectory(place: .session(id: Self.id)))
        #expect(StudioTerminalView.status(of: terminal) == StudioTerminalView.locatingText)
        // The view has laid out before the folder came: the start carries its size.
        model.terminals.resized(terminal.id, to: TerminalSize(columns: 120, rows: 40))
        model.terminals.resized(terminal.id, to: TerminalSize(columns: 0, rows: 0))
        model.apply(.terminalDirectory(place: .session(id: Self.id), directory: Self.folder))
        #expect(opens == [.openTerminal(
            terminalId: terminal.id, place: .session(id: Self.id), directory: Self.folder, size: TerminalSize(columns: 120, rows: 40))])
        #expect(StudioTerminalView.status(of: model.terminals.terminal(terminal.id)) == StudioTerminalView.openingText)
        // Output before the view attached is held for it, and typing before the start goes nowhere.
        model.terminals.input(terminal.id, Data("early".utf8))
        model.apply(.terminalOutput(terminalId: terminal.id, data: Data("dropped".utf8)))
        model.apply(.terminalOpened(terminalId: terminal.id, directory: Self.folder))
        #expect(model.terminals.terminal(terminal.id)?.phase == .running)
        #expect(StudioTerminalView.status(of: model.terminals.terminal(terminal.id)) == nil)
        model.apply(.terminalOutput(terminalId: terminal.id, data: Data("held ".utf8)))
        var fed = Data()
        model.terminals.attach(terminal.id) { fed.append($0) }
        model.apply(.terminalOutput(terminalId: terminal.id, data: Data("live".utf8)))
        #expect(String(decoding: fed, as: UTF8.self) == "held live")
        // Asking again shows the open one.
        model.openSessionTerminal()
        #expect(presented == [terminal.id, terminal.id] && model.terminals.terminals.count == 1)
        // Typing goes out in pieces the host takes; a resize once per change.
        model.terminals.input(terminal.id, Data(count: TerminalLimits.maxInputBytes + 1))
        let inputs = sent.all.compactMap { if case .terminalInput(_, let data, _) = $0 { data.count } else { nil } }
        #expect(inputs == [TerminalLimits.maxInputBytes, 1])
        model.terminals.resized(terminal.id, to: TerminalSize(columns: 120, rows: 40))
        model.terminals.resized(terminal.id, to: TerminalSize(columns: 90, rows: 20))
        let resizes = sent.all.filter { if case .resizeTerminal = $0 { true } else { false } }
        #expect(resizes == [.resizeTerminal(terminalId: terminal.id, size: TerminalSize(columns: 90, rows: 20))])
        // The foreground program, cleaned; then the end.
        model.apply(.terminalBusy(terminalId: terminal.id, program: "vim\u{1B}[2J"))
        #expect(model.terminals.terminal(terminal.id)?.program == "vim")
        model.apply(.terminalEnded(terminalId: terminal.id, end: .exited(0)))
        #expect(model.terminals.terminal(terminal.id)?.phase == .ended("The shell exited."))
        #expect(model.terminals.terminal(terminal.id)?.program == nil && model.terminals.live(at: .session(id: Self.id)) == nil)
        // Output after the end is not drawn; a later word does not change how it ended.
        model.apply(.terminalOutput(terminalId: terminal.id, data: Data("late".utf8)))
        model.apply(.terminalEnded(terminalId: terminal.id, end: .closed))
        #expect(String(decoding: fed, as: UTF8.self) == "held live")
        #expect(model.terminals.terminal(terminal.id)?.phase == .ended("The shell exited."))
        // Closing an ended one tells the host nothing.
        let count = sent.all.count
        model.terminals.close(terminal.id)
        #expect(sent.all.count == count && model.terminals.terminals.isEmpty)
        #expect(StudioTerminalView.status(of: nil) == StudioTerminals.closedText)
    }

    @Test func aLaptopSignsTheExactTerminalAndFolder() async throws {
        let signer = FakePresenceSigner()
        let model = model(signer: signer)
        model.openHomeTerminal()
        let terminal = try #require(model.terminals.terminals.first)
        #expect(terminal.title == AppModel.homeTerminalTitle)
        model.apply(.terminalDirectory(place: .home, directory: Self.home))
        await confirmed(model)
        #expect(signer.signed == [.studioTerminal(terminalId: terminal.id, place: .home, directory: Self.home)])
        #expect(signer.reasons.first == "open a terminal on the Studio in \(Self.home)")
        guard case .openTerminal(terminal.id, .home, Self.home, .standard, let proof?)? = opens.last else {
            Issue.record("\(sent.all)")
            return
        }
        #expect(!proof.signature.isEmpty)
        // A second home terminal is a new one; declined, it ends and nothing is sent.
        signer.declines = true
        model.openHomeTerminal()
        let second = try #require(model.terminals.terminals.last)
        #expect(second.id != terminal.id)
        model.apply(.terminalDirectory(place: .home, directory: Self.home))
        await confirmed(model)
        #expect(opens.count == 1)
        #expect(model.terminals.terminal(second.id)?.phase == .ended(StudioTerminals.declinedText))
        // A late start, other messages and unknown ids change nothing.
        model.apply(.terminalOpened(terminalId: second.id, directory: Self.home))
        model.terminals.apply(.pong(nonce: 1))
        model.apply(.terminalBusy(terminalId: UUID(), program: "vim"))
        model.terminals.close(UUID())
        #expect(model.terminals.terminal(second.id)?.phase == .ended(StudioTerminals.declinedText))
    }

    @Test func aTerminalClosedWhileConfirmingIsNotOpened() async throws {
        let signer = FakePresenceSigner()
        let model = model(signer: signer)
        model.openHomeTerminal()
        let terminal = try #require(model.terminals.terminals.first)
        model.apply(.terminalDirectory(place: .home, directory: Self.home))
        model.terminals.close(terminal.id)
        await confirmed(model)
        #expect(opens.isEmpty)
        #expect(sent.all.last == .closeTerminal(terminalId: terminal.id))
    }

    @Test func refusalsEndTheTerminalTheyName() throws {
        let model = model()
        model.openHomeTerminal()
        let home = try #require(model.terminals.terminals.last)
        model.apply(.failure(HostError(
            .refused, message: "Not opened: the Studio's home folder is not known.",
            subject: HostErrorSubject(request: RequestName.readTerminalDirectory))))
        #expect(model.terminals.terminal(home.id)?.phase == .ended("Not opened: the Studio's home folder is not known."))
        #expect(model.toast == nil)
        let id = try running(model)
        // Refused input leaves it running; a refused open ends it; others are not a terminal's.
        let subject = { (request: String) in HostErrorSubject(request: request, itemId: id.uuidString) }
        model.apply(.failure(HostError(.refused, message: "Not sent", subject: subject(RequestName.terminalInput))))
        #expect(model.terminals.terminal(id)?.phase == .running)
        model.apply(.failure(HostError(.refused, message: "Too many", subject: subject(RequestName.openTerminal))))
        #expect(model.terminals.terminal(id)?.phase == .ended("Too many"))
        #expect(!model.terminals.failed(subject(RequestName.openTerminal), "again"))
        #expect(!model.terminals.failed(HostErrorSubject(request: RequestName.readTerminalDirectory, sessionId: "other"), "x"))
        #expect(!model.terminals.failed(HostErrorSubject(request: RequestName.runShell), "x"))
    }

    /// Security review H1: while the app is locked nothing is typed into or resized in a terminal.
    @Test func whileLockedNothingIsTypedOrResized() throws {
        let model = model()
        let id = try running(model)
        var locked = true
        model.terminals.isLocked = { locked }
        let before = sent.all.count
        model.terminals.input(id, Data("rm -rf ~\r".utf8))
        model.terminals.resized(id, to: TerminalSize(columns: 99, rows: 33))
        #expect(sent.all.count == before)
        locked = false
        model.terminals.input(id, Data("ls\r".utf8))
        #expect(sent.all.last == .terminalInput(terminalId: id, data: Data("ls\r".utf8)))
    }

    /// Security review M2: after a refused piece the window says the rest was not sent, and the
    /// next input resumes the host's input; a refused size changes nothing.
    @Test func aRefusedPieceStopsThePasteAndTheNextInputResumes() throws {
        let model = model()
        let id = try running(model)
        let subject = { (request: String) in HostErrorSubject(request: request, itemId: id.uuidString) }
        #expect(model.terminals.failed(subject(RequestName.resizeTerminal), "Not done"))
        #expect(model.terminals.terminal(id)?.notice == nil)
        #expect(model.terminals.failed(subject(RequestName.terminalInput), "Not sent"))
        #expect(model.terminals.failed(subject(RequestName.terminalInput), "Not sent"))
        #expect(model.terminals.terminal(id)?.notice == StudioTerminals.inputCutText)
        #expect(StudioTerminalView.status(of: model.terminals.terminal(id)) == StudioTerminals.inputCutText)
        model.terminals.input(id, Data(count: TerminalLimits.maxInputBytes + 1))
        let pieces = sent.all.compactMap { message -> Bool? in
            if case .terminalInput(_, _, let resume) = message { resume == true } else { nil }
        }
        #expect(pieces == [true, false])
        #expect(model.terminals.terminal(id)?.notice == nil)
        model.terminals.input(id, Data("a".utf8))
        #expect(sent.all.last == .terminalInput(terminalId: id, data: Data("a".utf8)))
    }

    @Test func eachEndingSaysWhatHappened() {
        let cases: [(TerminalEnd, String)] = [
            (.exited(0), "The shell exited."),
            (.exited(130), "The shell exited with status 130."),
            (TerminalEnd(reason: .exited), "The shell exited."),
            (.closed, StudioTerminals.closedText),
            (.sessionEnded, StudioTerminals.sessionEndedText),
            (.hostStopping, StudioTerminals.hostStoppingText),
            (.failed("No shell\u{7}"), "No shell"),
            (TerminalEnd(reason: .failed), StudioTerminals.otherEndText),
            (TerminalEnd(reason: .unknown), StudioTerminals.otherEndText),
        ]
        for (end, text) in cases {
            #expect(StudioTerminals.text(for: end) == text)
        }
    }

    @Test func aDroppedLinkEndsEveryTerminal() throws {
        let model = model()
        let id = try running(model)
        model.apply(.reconnecting(attempt: 1))
        #expect(model.terminals.terminal(id)?.phase == .ended(StudioTerminals.droppedText))
        #expect(!model.canOpenStudioTerminal)
        model.openHomeTerminal()
        #expect(model.toast?.message == AppModel.terminalOffline && model.terminals.liveCount == 0)
    }

    @Test func anOlderStudioOrTooManyOpenNothing() throws {
        let older = model(features: [.structuredSessions])
        #expect(!older.canOpenStudioTerminal && older.terminalPaletteRows(for: Self.id).isEmpty)
        older.openHomeTerminal()
        #expect(older.toast?.message == AppModel.terminalUnsupported && older.terminals.terminals.isEmpty)
        let model = model()
        for _ in 0..<TerminalLimits.maxPerClient { model.openHomeTerminal() }
        model.openHomeTerminal()
        #expect(model.toast?.message == AppModel.terminalTooMany && model.terminals.liveCount == TerminalLimits.maxPerClient)
        // Without a shown session there is no session folder to open.
        model.show(.home)
        #expect(!model.canOpenSessionTerminal)
        let before = model.terminals.terminals.count
        model.openSessionTerminal()
        #expect(model.terminals.terminals.count == before)
    }

    @Test func theMenuCommandsOpenTerminalsOnlyWhileARoleRuns() async throws {
        let rig = try ShellRig()
        let idle = AppShell(environment: rig.environment(), model: model())
        let none = CommandActions(shell: idle)
        #expect(!none.canOpenStudioTerminal && !none.canOpenSessionTerminal)
        none.openHomeTerminal()
        none.openSessionTerminal()
        #expect(idle.model.terminals.terminals.isEmpty && idle.terminalWindows != nil)
        rig.store.save(role: .both, clientConfig: nil)
        let model = model()
        let running = AppShell(environment: rig.environment(), model: model)
        model.terminals.present = { _ in }
        model.apply(.connected)
        model.apply(hostFeatures: HostFeature.current)
        model.select(session: Self.id)
        model.show(.sessions)
        let live = CommandActions(shell: running)
        #expect(live.canOpenStudioTerminal && live.canOpenSessionTerminal)
        live.openHomeTerminal()
        live.openSessionTerminal()
        #expect(model.terminals.terminals.map(\.place) == [.home, .session(id: Self.id)])
        _ = AppCommands(shell: running).body
        await running.shutdown()
    }

    @Test func thePaletteOffersBothTerminals() throws {
        let model = model()
        var presented: [UUID] = []
        model.terminals.present = { presented.append($0) }
        let rows = model.terminalPaletteRows(for: Self.id)
        #expect(rows.map(\.action) == [.studioTerminal(.session(id: Self.id)), .studioTerminal(.home)])
        #expect(model.terminalPaletteRows(for: nil).map(\.action) == [.studioTerminal(.home)])
        #expect(model.perform(.studioTerminal(.session(id: Self.id)), sessionId: Self.id))
        #expect(model.perform(.studioTerminal(.home), sessionId: Self.id))
        #expect(model.perform(.studioTerminal(.session(id: "gone")), sessionId: Self.id))
        #expect(model.terminals.terminals.map(\.place) == [.session(id: Self.id), .home] && presented.count == 2)
        #expect(model.paletteWithPlaces(for: Self.id).rows.contains(rows[0]))
    }
}

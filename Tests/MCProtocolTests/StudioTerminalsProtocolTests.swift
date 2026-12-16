import Foundation
import Testing
@testable import MCProtocol

/// TERM1: interactive terminals on the Studio. The wire, the limits and the presence statement.
@Suite struct StudioTerminalsProtocolTests {
    static let proof = PresenceProof(signedAt: Date(timeIntervalSince1970: 1_000), signature: Data([1]))
    static let terminalId = UUID(uuidString: "00000000-0000-4000-8000-0000000000d1")!

    @Test func theRequestsRoundTripNeedTheFeatureAndNameTheirTerminal() throws {
        let size = TerminalSize(columns: 120, rows: 40)
        let messages: [ClientMessage] = [
            .readTerminalDirectory(place: .session(id: "s1")),
            .readTerminalDirectory(place: .home),
            .openTerminal(terminalId: Self.terminalId, place: .session(id: "s1"), directory: "/w", size: size),
            .openTerminal(terminalId: Self.terminalId, place: .home, directory: "/Users/me", size: size, proof: Self.proof),
            .terminalInput(terminalId: Self.terminalId, data: Data([0, 3, 0x1B, 0xFF, 0x61])),
            .resizeTerminal(terminalId: Self.terminalId, size: size),
            .closeTerminal(terminalId: Self.terminalId),
        ]
        for message in messages {
            #expect(try LineCodec.decode(ClientMessage.self, from: LineCodec.encode(message)) == message)
            #expect(message.requiredFeature == .studioTerminals)
            #expect(!message.isServed(by: [.shellCommands]) && message.isServed(by: [.studioTerminals]))
        }
        #expect(messages[0].errorSubject.sessionId == "s1" && messages[1].errorSubject.sessionId == nil)
        #expect(messages[2].errorSubject.sessionId == "s1" && messages[3].errorSubject.sessionId == nil)
        #expect(messages[2].requestName == RequestName.openTerminal)
        for message in messages.dropFirst(2) {
            #expect(message.errorSubject.itemId == Self.terminalId.uuidString)
        }
        #expect(messages[0].requestName == RequestName.readTerminalDirectory)
        #expect(messages[4].requestName == RequestName.terminalInput)
        #expect(messages[5].requestName == RequestName.resizeTerminal)
        #expect(messages[6].requestName == RequestName.closeTerminal)
        // Bytes travel as base64: never a NUL or a broken UTF-8 sequence on the line.
        let line = try LineCodec.encode(messages[4])
        #expect(String(decoding: line, as: UTF8.self).contains(#""data":"AAMb/2E=""#))
    }

    @Test func theAnswersRoundTrip() throws {
        let messages: [ServerMessage] = [
            .terminalDirectory(place: .home, directory: "/Users/me"),
            .terminalOpened(terminalId: Self.terminalId, directory: "/w"),
            .terminalOutput(terminalId: Self.terminalId, data: Data("\u{1B}[1mhi\r\n".utf8)),
            .terminalBusy(terminalId: Self.terminalId, program: "vim"),
            .terminalBusy(terminalId: Self.terminalId, program: nil),
            .terminalEnded(terminalId: Self.terminalId, end: .exited(130)),
            .terminalEnded(terminalId: Self.terminalId, end: .closed),
            .terminalEnded(terminalId: Self.terminalId, end: .sessionEnded),
            .terminalEnded(terminalId: Self.terminalId, end: .hostStopping),
            .terminalEnded(terminalId: Self.terminalId, end: .failed("No shell")),
        ]
        for message in messages {
            #expect(try LineCodec.decode(ServerMessage.self, from: LineCodec.encode(message)) == message)
        }
    }

    @Test func anEndingFromANewerHostReadsAsUnknown() throws {
        let line = Data(#"{"reason":"rebooted","status":null}"#.utf8)
        #expect(try LineCodec.decode(TerminalEnd.self, from: line) == TerminalEnd(reason: .unknown))
    }

    @Test func placesNameTheirKindAndSession() {
        #expect(TerminalPlace.session(id: "s1").kind == "session" && TerminalPlace.session(id: "s1").sessionId == "s1")
        #expect(TerminalPlace.home.kind == "home" && TerminalPlace.home.sessionId == nil)
    }

    @Test func sizesAreBounded() {
        #expect(TerminalSize.standard.isValid)
        #expect(TerminalSize(columns: 2, rows: 1).isValid && TerminalSize(columns: 1_000, rows: 500).isValid)
        for size in [TerminalSize(columns: 1, rows: 24), TerminalSize(columns: 80, rows: 0), TerminalSize(columns: 1_001, rows: 24),
                     TerminalSize(columns: 80, rows: 501), TerminalSize(columns: -3, rows: -3)] {
            #expect(!size.isValid)
        }
    }

    @Test func theStatementBindsTerminalPlaceAndFolder() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let statement = PresenceStatement.studioTerminal(terminalId: Self.terminalId, place: .session(id: "s1"), directory: "/w")
        let text = String(decoding: statement.message(signedAt: date), as: UTF8.self)
        #expect(text == "mc-presence-1|studio-terminal|\(Self.terminalId.uuidString.lowercased())|session|"
            + PresenceStatement.hash("s1") + "|" + PresenceStatement.hash("/w") + "|1700000000")
        let others: [PresenceStatement] = [
            .studioTerminal(terminalId: UUID(), place: .session(id: "s1"), directory: "/w"),
            .studioTerminal(terminalId: Self.terminalId, place: .session(id: "s2"), directory: "/w"),
            .studioTerminal(terminalId: Self.terminalId, place: .home, directory: "/w"),
            .studioTerminal(terminalId: Self.terminalId, place: .session(id: "s1"), directory: "/x"),
            .shell(sessionId: "s1", directory: "/w", command: ""),
        ]
        for other in others {
            #expect(other.message(signedAt: date) != statement.message(signedAt: date))
        }
    }
}

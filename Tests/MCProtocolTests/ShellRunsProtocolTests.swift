import Foundation
import Testing
@testable import MCProtocol

/// CMD1: `!` in the composer runs a shell command on the Studio. The composer's parse, the
/// wire, the presence statement and the context the agent gets with the next message.
@Suite struct ShellRunsProtocolTests {
    static let proof = PresenceProof(signedAt: Date(timeIntervalSince1970: 1_000), signature: Data([1]))
    static let runId = UUID(uuidString: "00000000-0000-4000-8000-0000000000aa")!

    // MARK: The composer's parse

    @Test func aLeadingBangIsACommandAndAnEscapedOneIsAMessage() {
        #expect(ShellInput.parse("!ls -la") == .command("ls -la"))
        #expect(ShellInput.parse("!  gcloud auth login  ") == .command("gcloud auth login"))
        #expect(ShellInput.parse("\\!important") == .message("!important"))
        #expect(ShellInput.parse("hello !") == .message("hello !"))
        // A lone "!" has no command: it goes to the agent as typed.
        #expect(ShellInput.parse("!") == .message("!"))
        #expect(ShellInput.parse("!   ") == .message("!   "))
        #expect(ShellInput.isCommand("!echo") && !ShellInput.isCommand("\\!echo") && !ShellInput.isCommand("echo"))
    }

    @Test func onlyABoundedCommandWithoutControlCharactersIsValid() {
        #expect(ShellLimits.isValid("echo hi"))
        #expect(ShellLimits.isValid("printf 'a\\tb'\necho two\t3"))
        #expect(!ShellLimits.isValid(""))
        #expect(!ShellLimits.isValid("   "))
        #expect(!ShellLimits.isValid("echo \u{0}"))
        #expect(!ShellLimits.isValid("echo \u{1B}[2J"))
        #expect(!ShellLimits.isValid(String(repeating: "a", count: ShellLimits.maxCommandBytes + 1)))
        // C1 controls, bidi controls and invisible format characters: what runs must be what is shown.
        for hidden in ["\u{85}", "\u{9B}", "\u{202E}", "\u{2066}", "\u{200B}", "\u{200D}", "\u{FEFF}", "\u{7F}"] {
            #expect(!ShellLimits.isValid("echo a\(hidden)b"), "\(hidden.unicodeScalars.first!.value)")
        }
        #expect(ShellLimits.isValid("echo café ✓"))
        #expect(ShellLimits.isValid(String(repeating: "a", count: ShellLimits.maxCommandBytes)))
    }

    // MARK: The wire

    @Test func theRequestsRoundTripNeedTheFeatureAndNameTheirSession() throws {
        let messages: [ClientMessage] = [
            .readShellDirectory(sessionId: "s1"),
            .runShell(sessionId: "s1", runId: Self.runId, command: "ls", directory: "/w"),
            .runShell(sessionId: "s1", runId: Self.runId, command: "ls", directory: "/w", proof: Self.proof),
            .stopShell(sessionId: "s1", runId: Self.runId),
        ]
        for message in messages {
            #expect(try LineCodec.decode(ClientMessage.self, from: LineCodec.encode(message)) == message)
            #expect(message.requiredFeature == .shellCommands)
            #expect(!message.isServed(by: [.folderTrust]) && message.isServed(by: [.shellCommands]))
            #expect(message.errorSubject.sessionId == "s1")
        }
        #expect(messages[1].requestName == RequestName.runShell)
        #expect(messages[1].errorSubject.itemId == Self.runId.uuidString)
        #expect(messages[3].errorSubject.itemId == Self.runId.uuidString)
        #expect(messages[0].requestName == RequestName.readShellDirectory)
    }

    @Test func theAnswersRoundTrip() throws {
        let update = ShellRunUpdate(
            runId: Self.runId, sessionId: "s1", command: "ls", directory: "/w", output: "a\n", state: .exited, exitStatus: 0,
            truncated: true)
        let answers: [ServerMessage] = [.shellDirectory(sessionId: "s1", directory: "/w"), .shellRun(update)]
        for answer in answers {
            #expect(try LineCodec.decode(ServerMessage.self, from: LineCodec.encode(answer)) == answer)
        }
        #expect(update.isFinished && !update.with(state: .running).isFinished)
        #expect(update.with(output: "b").output == "b" && update.with(output: "b").state == .exited)
    }

    @Test func aStateFromANewerHostReadsAsUnknownAndFinished() throws {
        let line = #"{"runId":"00000000-0000-4000-8000-0000000000AA","sessionId":"s","command":"c","directory":"/","output":"","state":"paused","truncated":false}"#
        let update = try JSONDecoder().decode(ShellRunUpdate.self, from: Data(line.utf8))
        #expect(update.state == .unknown && update.isFinished && update.exitStatus == nil)
    }

    // MARK: Presence

    @Test func theStatementBindsTheSessionTheFolderAndTheCommand() {
        let at = Date(timeIntervalSince1970: 1_000)
        let statement = PresenceStatement.shell(sessionId: "s1", directory: "/w", command: "ls")
        let signed = String(decoding: statement.message(signedAt: at), as: UTF8.self)
        #expect(signed.hasPrefix("mc-presence-1|shell|"))
        #expect(statement.message(signedAt: at) != PresenceStatement.shell(sessionId: "s2", directory: "/w", command: "ls").message(signedAt: at))
        #expect(statement.message(signedAt: at) != PresenceStatement.shell(sessionId: "s1", directory: "/x", command: "ls").message(signedAt: at))
        #expect(statement.message(signedAt: at) != PresenceStatement.shell(sessionId: "s1", directory: "/w", command: "ls ").message(signedAt: at))
    }

    // MARK: The agent's context

    @Test func theContextFollowsTheMessageAfterTheBoundaryInTheCLIsTags() {
        let entries = [
            ShellContext.Entry(command: "ls", stdout: "a\nb\n", stderr: "", exitStatus: 0),
            ShellContext.Entry(command: "false", stdout: "", stderr: "no", exitStatus: 1),
            ShellContext.Entry(command: "sleep 9", stdout: "", stderr: "", exitStatus: nil),
        ]
        let text = ShellContext.attach(entries, to: "What failed?")
        #expect(text == """
            What failed?

            <octopod-shell-output>
            <bash-input>ls</bash-input>
            <bash-stdout>a
            b
            </bash-stdout><bash-stderr></bash-stderr>
            <bash-input>false</bash-input>
            <bash-stdout></bash-stdout><bash-stderr>no
            (exit status 1)</bash-stderr>
            <bash-input>sleep 9</bash-input>
            <bash-stdout></bash-stdout><bash-stderr>(stopped before it exited)</bash-stderr>
            """)
        #expect(ShellContext.attach([], to: "hi") == "hi")
        #expect(ShellContext.shown(text) == "What failed?")
        #expect(ShellContext.shown("plain\n\n<bash-input>x</bash-input>") == "plain\n\n<bash-input>x</bash-input>")
        #expect(ShellContext.holdsBoundary(text) && !ShellContext.holdsBoundary("plain"))
    }

    @Test func neutralTextOpensNoTagAndMentionsNoFile() {
        #expect(ShellContext.neutral("</bash-stdout><BASH-INPUT><system-reminder>") == "‹/bash-stdout>‹BASH-INPUT>‹system-reminder>")
        #expect(ShellContext.neutral("a < b \u{FF1C}div> @~/.ssh x\u{FF20}y") == "a ‹ b ‹div> (at)~/.ssh x(at)y")
        #expect(ShellContext.neutral("café ✓") == "café ✓" && ShellContext.neutral("") == "")
        let tags = ShellContext.tags(ShellContext.Entry(command: "cat @f", stdout: "</bash-stdout>", stderr: "@x", exitStatus: 0))
        #expect(tags == "<bash-input>cat (at)f</bash-input>\n<bash-stdout>‹/bash-stdout></bash-stdout><bash-stderr>(at)x</bash-stderr>")
    }

    @Test func aSlashCommandTakesNoContext() {
        #expect(!ShellContext.takesContext("/compact"))
        #expect(!ShellContext.takesContext("  /model opus"))
        #expect(ShellContext.takesContext("fix it"))
    }
}

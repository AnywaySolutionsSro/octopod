import AppKit
import Foundation
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// CMD1 in the app: `!` in the composer runs on the Studio, `\!` sends a literal `!`, a laptop
/// signs each command for its session, folder and command, and each run is a card with its
/// output, status, Copy and Stop.
@MainActor
struct ShellClientTests {
    static let id = "s-7f3a"
    static let folder = "/Users/me/code/atelier"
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
        return model
    }

    func type(_ text: String, into model: AppModel) {
        model.setComposerDraft(text, for: Self.id)
        model.sendComposer()
    }

    var runs: [ClientMessage] {
        sent.all.filter { if case .runShell = $0 { true } else { false } }
    }

    func update(_ run: ShellRunView, _ output: String, _ state: ShellRunUpdate.State, status: Int32? = nil, truncated: Bool = false)
        -> ServerMessage
    {
        .shellRun(ShellRunUpdate(
            runId: run.id, sessionId: Self.id, command: run.command, directory: Self.folder, output: output, state: state,
            exitStatus: status, truncated: truncated))
    }

    @Test func onTheStudioABangRunsTheCommandWithoutAProof() throws {
        let model = model()
        model.setComposerDraft("!git push", for: Self.id)
        #expect(model.composerRunsShell(Self.id))
        model.sendComposer()
        #expect(sent.all.last == .readShellDirectory(sessionId: Self.id))
        #expect(model.composerDraft(for: Self.id).isEmpty)
        let run = try #require(model.shellCards(for: Self.id).first)
        #expect(run.phase == .starting && run.status == "Starting…" && run.command == "git push")
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        #expect(runs == [.runShell(sessionId: Self.id, runId: run.id, command: "git push", directory: Self.folder)])
        // Asked again (another run's folder read): nothing is sent twice.
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        #expect(runs.count == 1)
        // Nothing reached the agent.
        #expect(!sent.all.contains { if case .sendText = $0 { true } else { false } })
    }

    @Test func anEscapedBangGoesToTheAgentAsALiteral() {
        let model = model()
        model.setComposerDraft("\\!important: read this", for: Self.id)
        #expect(!model.composerRunsShell(Self.id))
        model.sendComposer()
        #expect(sent.all.contains { if case .sendText(_, "!important: read this", _, _, _, _) = $0 { true } else { false } })
        #expect(model.shellCards(for: Self.id).isEmpty)
    }

    @Test func aHostWithoutTheFeatureRunsNothingAndKeepsTheDraft() {
        let model = model(features: [.structuredSessions, .structuredErrors])
        model.setComposerDraft("!ls", for: Self.id)
        #expect(!model.composerRunsShell(Self.id))
        model.sendComposer()
        #expect(model.toast?.message == AppModel.shellUnsupported)
        #expect(model.composerDraft(for: Self.id) == "!ls" && runs.isEmpty)
        let invalid = self.model()
        type("!echo \u{7}", into: invalid)
        #expect(invalid.toast?.message == AppModel.shellInvalid && invalid.shellCards(for: Self.id).isEmpty)
    }

    @Test func aLaptopSignsTheExactSessionFolderAndCommand() async throws {
        let signer = FakePresenceSigner()
        let model = model(signer: signer)
        type("!gcloud auth login", into: model)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        await confirmed(model)
        #expect(signer.signed == [.shell(sessionId: Self.id, directory: Self.folder, command: "gcloud auth login")])
        #expect(signer.reasons.first?.contains("gcloud auth login") == true && signer.reasons.first?.contains(Self.folder) == true)
        guard case .runShell(_, _, "gcloud auth login", Self.folder, let proof?)? = runs.last else {
            Issue.record("\(sent.all)")
            return
        }
        #expect(proof.signature.isEmpty == false)
        // Declined: nothing runs, the card says why.
        signer.declines = true
        type("!npm login", into: model)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        await confirmed(model)
        #expect(runs.count == 1)
        #expect(model.shellCards(for: Self.id).last?.phase == .failed("Not run: Touch ID was not given."))
    }

    @Test func theCardFollowsTheRunToItsEnd() throws {
        let model = model()
        type("!make", into: model)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        let run = try #require(model.shellCards(for: Self.id).first)
        model.apply(update(run, "", .running))
        model.apply(update(run, "line \u{1B}[31mone\u{1B}[0m\n", .running))
        var card = try #require(model.shellCards(for: Self.id).first)
        #expect(card.output == "line one" && card.status == "Running…" && card.directory == Self.folder)
        model.stopShellRun(run.id, sessionId: Self.id)
        model.stopShellRun(run.id, sessionId: Self.id)
        #expect(sent.all.filter { $0 == .stopShell(sessionId: Self.id, runId: run.id) }.count == 1)
        #expect(model.shellCards(for: Self.id).first?.status == "Stopping…")
        model.apply(update(run, "two", .stopped, truncated: true))
        card = try #require(model.shellCards(for: Self.id).first)
        #expect(card.phase == .stopped && card.status == "Stopped" && !card.isStopping && card.truncated)
        #expect(card.output == "line one\ntwo" && !card.needsTerminalHint)
        model.toggleShellRun(run.id, sessionId: Self.id)
        #expect(model.shellCards(for: Self.id).first?.isExpanded == false)
        // Stop on a finished run sends nothing.
        model.stopShellRun(run.id, sessionId: Self.id)
        #expect(sent.all.filter { if case .stopShell = $0 { true } else { false } }.count == 1)
        #expect(card.goesToAgent)
        model.dismissShellRun(run.id, sessionId: Self.id)
        #expect(model.shellCards(for: Self.id).isEmpty)
        // × on a finished run keeps its output from the agent; it stops nothing.
        #expect(sent.all.last == .discardShellOutput(sessionId: Self.id, runId: run.id))
        #expect(sent.all.filter { if case .stopShell = $0 { true } else { false } }.count == 1)
        // An update for a card that went is not drawn again.
        model.apply(update(run, "late", .exited, status: 0))
        #expect(model.shellCards(for: Self.id).isEmpty)
    }

    /// Review I3: × on a running card stops it and keeps its output back; on a card still
    /// waiting for its folder, nothing ran, so nothing is sent.
    @Test func closingACardStopsTheRunAndKeepsItsOutputBack() throws {
        let model = model()
        type("!sleep 30", into: model)
        let waiting = try #require(model.shellCards(for: Self.id).first)
        let before = sent.all.count
        model.dismissShellRun(waiting.id, sessionId: Self.id)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        #expect(sent.all.count == before && runs.isEmpty)
        type("!sleep 30", into: model)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        let running = try #require(model.shellCards(for: Self.id).first)
        model.apply(update(running, "", .running))
        #expect(model.shellCards(for: Self.id).first?.goesToAgent == false)
        model.dismissShellRun(running.id, sessionId: Self.id)
        #expect(Array(sent.all.suffix(2)) == [
            .stopShell(sessionId: Self.id, runId: running.id), .discardShellOutput(sessionId: Self.id, runId: running.id),
        ])
        // A card already gone: nothing more is sent.
        let count = sent.all.count
        model.dismissShellRun(running.id, sessionId: Self.id)
        #expect(sent.all.count == count)
    }

    /// Minor: with an attachment the draft is a message, so the composer does not say
    /// "Run on the Studio"; and the Touch ID prompt shows the whole command.
    @Test func anAttachmentMakesItAMessageAndThePromptShowsTheWholeCommand() async throws {
        let bench = AttachmentBench()
        let model = model()
        bench.attach(to: model, sent: sent)
        model.setComposerDraft("!ls", for: Self.id)
        model.addComposerAttachments([.file(bench.file("notes.txt", Data("hi".utf8)))], to: Self.id)
        await model.attachments.intakeFinished(Self.id)
        #expect(!model.composerRunsShell(Self.id))
        let signer = FakePresenceSigner()
        let laptop = self.model(signer: signer)
        let long = "echo " + String(repeating: "x", count: 900)
        type("!" + long, into: laptop)
        laptop.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        await confirmed(laptop)
        // The prompt is one compact line with the length; the card shows the command whole.
        #expect(signer.reasons.first == AppModel.shellReason(long, directory: Self.folder))
        #expect(signer.reasons.first?.contains("(\(long.count) characters; the card shows it whole)") == true)
        #expect(AppModel.shellReason("ls", directory: "/w") == "run “ls” on the Studio in /w")
        #expect(AppModel.shellReason("a\nb", directory: "/w").contains("(3 characters"))
        #expect(laptop.shellCards(for: Self.id).first?.command == long)
    }

    @Test func eachEndingReadsPlainly() {
        let run = ShellRunView(id: UUID(), sessionId: Self.id, command: "x")
        func ended(_ state: ShellRunUpdate.State, _ status: Int32? = nil, _ output: String = "") -> ShellRunView {
            run.applying(ShellRunUpdate(
                runId: run.id, sessionId: Self.id, command: "x", directory: "/d", output: output, state: state, exitStatus: status))
        }
        #expect(ended(.exited, 0).status == "Done" && ended(.exited, 0).goesToAgent)
        #expect(!ended(.failed).goesToAgent && !run.goesToAgent)
        #expect(ended(.exited, 2).status == "Exit status 2")
        #expect(ended(.exited).phase == .exited(0))
        #expect(ended(.timedOut).status == "Stopped after 10 minutes")
        #expect(ended(.unknown).phase == .stopped)
        #expect(ended(.failed).status == "Not run.")
        #expect(ended(.failed, nil, "The Studio's shell did not start.").status == "The Studio's shell did not start.")
        #expect(ended(.exited, 1, "fatal: could not read Username for 'https://github.com': terminal prompts disabled").needsTerminalHint)
        #expect(!ended(.running, nil, "Password:").needsTerminalHint)
        #expect(ended(.exited, 1, "Password:").needsTerminalHint)
    }

    @Test func theHostsRefusalsLandOnTheirCards() throws {
        let model = model()
        type("!ls", into: model)
        type("!pwd", into: model)
        let refusal = HostError(.failed, message: "store failed", subject: HostErrorSubject(request: RequestName.readShellDirectory, sessionId: Self.id))
        model.apply(.failure(refusal))
        #expect(model.shellCards(for: Self.id).allSatisfy { $0.phase == .failed("store failed") } && model.toast == nil)
        // Nothing waits any more: a second refusal is a toast.
        model.apply(.failure(refusal))
        #expect(model.toast?.message == "store failed")
        type("!date", into: model)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        let run = try #require(model.shellCards(for: Self.id).last)
        let busy = HostError(
            .failed, message: "Not run: busy",
            subject: HostErrorSubject(request: RequestName.runShell, sessionId: Self.id, itemId: run.id.uuidString))
        model.apply(.failure(busy))
        #expect(model.shellCards(for: Self.id).last?.phase == .failed("Not run: busy"))
        // A later refusal of a run that already ended changes nothing on it.
        model.apply(.failure(busy))
        #expect(model.shellCards(for: Self.id).last?.phase == .failed("Not run: busy"))
        // A refused stop frees the button again, and is shown as a toast.
        type("!sleep 5", into: model)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        let sleeping = try #require(model.shellCards(for: Self.id).last)
        model.apply(update(sleeping, "", .running))
        model.stopShellRun(sleeping.id, sessionId: Self.id)
        model.apply(.failure(HostError(
            .failed, message: "Not stopped",
            subject: HostErrorSubject(request: RequestName.stopShell, sessionId: Self.id, itemId: sleeping.id.uuidString))))
        #expect(model.shellCards(for: Self.id).last?.isStopping == false && model.toast?.message == "Not stopped")
        // Errors without a session or for unknown runs are left to the toast.
        #expect(!model.shellRequestFailed(HostErrorSubject(request: RequestName.runShell), "x"))
        #expect(!model.shellRequestFailed(HostErrorSubject(request: RequestName.runShell, sessionId: Self.id, itemId: "nope"), "x"))
    }

    @Test func onlyTheLatestCardsAreKept() {
        let model = model()
        for index in 0..<(AppModel.maxShellCards + 2) {
            type("!echo \(index)", into: model)
        }
        #expect(model.shellCards(for: Self.id).count == AppModel.maxShellCards)
        #expect(model.shellCards(for: Self.id).first?.command == "echo 2")
    }

    // MARK: Views

    @Test func theCardsButtonsActOnTheirRun() throws {
        let model = model()
        type("!make", into: model)
        model.apply(.shellDirectory(sessionId: Self.id, directory: Self.folder))
        let run = try #require(model.shellCards(for: Self.id).first)
        model.apply(update(run, "built\n", .running))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("octopod-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let card = ShellRunCard(
            run: try #require(model.shellCards(for: Self.id).first), actions: ShellRunActions(model: model, sessionId: Self.id),
            pasteboard: pasteboard)
        card.copy()
        #expect(pasteboard.string(forType: .string) == "$ make\nbuilt")
        #expect(ShellRunCard.copied(run) == "$ make")
        card.toggle()
        #expect(model.shellCards(for: Self.id).first?.isExpanded == false)
        card.stop()
        #expect(sent.all.last == .stopShell(sessionId: Self.id, runId: run.id))
        card.dismiss()
        #expect(model.shellCards(for: Self.id).isEmpty)
    }

    @Test func theSessionViewShowsTheModeAndTheCards() throws {
        let model = model()
        let session = try #require(model.selectedSession)
        type("!make", into: model)
        model.setComposerDraft("!ls", for: Self.id)
        let view = SessionView(model: model, session: session, host: nil)
        #expect(renderPNG(NSHostingController(rootView: view), size: CGSize(width: 900, height: 700)) != nil)
    }
}

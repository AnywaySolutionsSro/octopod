import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(2))) struct ReleaseSupervisorPanelTests {
    @Test func aNewGlobalMessageInvalidatesTheSessionChoiceAndSlowPanelsDrop() async throws {
        try await withService { panel in
            let client = ClientOutbox()
            let slow = ClientOutbox(buffer: 1)
            defer { client.finish(); slow.finish() }
            for outbox in [client, slow] {
                _ = await panel.service.handle(.openSupervisor, client: outbox)
            }
            let choice = AlfredSessionRequest.Context(ids: ["one", "two"], revision: UUID(), date: panel.clock.now)
            #expect(choice.bindings.isEmpty)
            let replies = try await panel.service.publishSessionExchange(
                "List sessions", answer: "1. One\n2. Two", review: nil, client: client, choice: choice)
            #expect(replies.isEmpty)
            #expect(slow.isClosed)
            #expect(await panel.service.subscriberCount == 1)
            #expect(await panel.service.panelChoice?.client == client.id)

            let other = ThreadMessage(id: UUID(), projectPath: ThreadMessage.globalThread, role: .user,
                                      body: "A new topic", at: panel.clock.now, ideaId: nil)
            try SupervisorStore(store: panel.store).insertGlobal(other, context: nil, runId: nil)
            let stale = try await panel.service.takePanelChoice(client)
            #expect(stale == nil)
            #expect(await panel.service.panelChoice == nil)
        }
    }

    @Test func localReportsRecheckWhetherThePanelIsBusyAfterReadingStudioState() async throws {
        let gate = CheckGate()
        let reading = SupervisorLogs.Box(false)
        var app = SupervisorAppAccess()
        app.sessionRestrictions = {
            reading.withLock { $0 = true }
            await gate.wait()
            return [:]
        }
        let http = FakeHTTP(hold: true)
        let panel = try ServiceHarness(http: http, app: app)
        defer { gate.release(); http.release(); panel.cleanup() }
        let report = Task { await panel.sendGlobal("Show my suggestions") }
        try #require(await eventually { reading.withLock { $0 } })
        let question = "Which next step would you recommend?"
        #expect(await panel.sendGlobal(question) == [])
        gate.release()

        let busy = [ServerMessage.error("the supervisor is still answering")]
        #expect(await report.value == busy)
        #expect(await panel.sendGlobal("Show my suggestions") == busy)
        #expect(await panel.sendGlobal("Refresh suggestions") == busy)
        let session = try await panel.service.publishSessionExchange(
            "List sessions", answer: "None", review: nil, client: ClientOutbox())
        #expect(session == busy)
        #expect(try await panel.service.globalState().map(\.body) == [question])
        http.release()
        await panel.service.waitForRuns()
        #expect(http.requests.count == 1)
    }

    @Test func failedLocalRepliesRollBackTheQuestion() async throws {
        try await withService { panel in
            try panel.store.rawDatabase.execute("""
                CREATE TRIGGER reject_reply BEFORE INSERT ON supervisor_messages WHEN NEW.role = 'supervisor'
                BEGIN SELECT RAISE(ABORT, 'fixture'); END
                """)
            for question in ["Refresh suggestions", "Show my suggestions"] {
                #expect(await panel.sendGlobal(question) == [.error(HostErrorText.storeFailure)])
                #expect(try await panel.service.globalState().isEmpty)
            }
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func anUnreadableManagerJournalCannotAuthorizeAReview() async throws {
        try await withService { panel in
            _ = try ManagerJournal(store: panel.store).read()
            try panel.store.rawDatabase.execute("INSERT OR REPLACE INTO manager_state VALUES(1, 'broken')")
            await #expect(throws: ManagerIssue.unavailable) {
                _ = try await panel.service.studioReport(.init(family: .pip, review: true))
            }
            #expect(await panel.sendGlobal("Review pip updates") == [.error(HostErrorText.storeFailure)])
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func suggestionPagesRejectInvalidQueriesAndDistinguishEmptyFromUnavailable() async throws {
        try await withService { panel in
            let service = panel.service
            let task = SupervisorTask(kind: .chat, system: "", user: "", files: nil, fence: UntrustedFence())
            let context = await service.withHostReads(task, projects: []).toolContext
            let valid = JSONValue.object(["kind": .string("brewFormula"), "page": .number(1)])
            #expect(try await SuggestionTools.list(valid, context).get() == "(no suggestions)")
            for page in [0, 50_001] {
                await #expect(throws: ManagerIssue.invalid) {
                    _ = try await service.suggestionPage(projectPath: nil, kind: .brewFormula, page: page)
                }
                let invalid = JSONValue.object(["kind": .string("brewFormula"), "page": .number(Double(page))])
                await #expect(throws: ToolRefusal("refused: choose a kind and a positive page")) {
                    _ = try await SuggestionTools.list(invalid, context).get()
                }
            }
            try panel.store.rawDatabase.execute("DROP TABLE supervisor_suggestions")
            await #expect(throws: ToolRefusal("the suggestions feed is unavailable")) {
                _ = try await SuggestionTools.list(valid, context).get()
            }
        }
    }
}

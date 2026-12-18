import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct ReleaseSessionReadTests {
    @Test func aScopedPagePreservesEmptyProjectsAndRejectsChangedMembership() async throws {
        try await withHarness { h in
            let path = try h.makeFolder("projects/Zebra")
            let row = SessionInfo(id: "worker", name: "test", projectPath: path, status: .idle,
                                  lastActivity: h.clock.now, task: nil, drive: .structured)
            try h.store.upsert(row)
            let page = AlfredSessionRequest.Page(includeEmpty: true, offset: 1,
                                                  ordering: [h.projectPath: [], path: [row.id]], scoped: true)
            let (answer, choice) = try await h.engine.sessionDirectory(ManagerState(), page: page)
            #expect(answer.contains("Zebra\n1. test") && !answer.contains("demo"))
            #expect(choice?.ids == [row.id])
            try h.store.upsert(row.inProject(try h.makeFolder("projects/Other")))
            await #expect(throws: ManagerIssue.stale) {
                try await h.engine.sessionDirectory(ManagerState(), page: page)
            }
            try h.store.upsert(row.with(status: .done, lastActivity: h.clock.now))
            await #expect(throws: ManagerIssue.stale) {
                try await h.engine.sessionDirectory(ManagerState(), page: page)
            }
        }
    }

    @Test func combinedOutputIsCheckedEvenWhenEachLabelIsSafe() async throws {
        try await withHarness { h in
            // In the assembled line a following word makes this look like a credential flag.
            let row = SessionInfo(id: "worker", name: "-u", projectPath: h.projectPath, status: .idle,
                                  lastActivity: h.clock.now, task: nil, drive: .structured)
            try h.store.upsert(row)
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            #expect(AlfredProjects.sessionLabel(row) == "-u")
            await #expect(throws: ManagerIssue.restricted) {
                try await h.engine.sessionDirectory(state, page: .init(includeEmpty: false, offset: 0))
            }
            await #expect(throws: ManagerIssue.restricted) {
                try await h.engine.sessionContext(row, state: state)
            }
            await #expect(throws: ManagerIssue.invalid) {
                try await h.engine.prepareSessionAction(.wake, row: row, state: state)
            }
        }
    }

    @Test func contextRequiresTheSameRevisionAndAnEligibleSession() async throws {
        try await withHarness { h in
            let id = try await h.start()
            let row = try #require(try h.session(id))
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            await h.engine.flagSignIn(of: .claude)
            let reply = try await h.engine.sessionContext(row, state: state)
            #expect(reply.contains("Sign in on the Studio"))
            let paused = try await h.engine.manage(.pause, revision: state.revision)
            await #expect(throws: ManagerIssue.stale) {
                try await h.engine.sessionContext(row, state: state)
            }
            let hidden = row.inProject(h.base.path + "/.hidden")
            await #expect(throws: ManagerIssue.ineligible) {
                try await h.engine.sessionContext(hidden, state: paused)
            }
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }

    @Test func restrictedSessionsAreReportedButCannotBeControlledFromThePanel() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let h = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { h.cleanup() }
        let owner = ClientOutbox(studioApp: true)
        defer { owner.finish() }
        let id = try await h.start()
        let engine = h.engine
        let access = SupervisorAppAccess.reading({ engine }, studio: .none)
        #expect(await access.sessionRestrictions().isEmpty)
        await engine.handle(.notice(.warning(CodexSession.untrustedFolderWarning)), from: id)
        #expect(await access.sessionRestrictions() == [id: .untrustedFolder])
        let gone = SupervisorAppAccess.reading({ nil }, studio: .none)
        #expect(await gone.sessionRestrictions().isEmpty)
        for line in ["Tell demo to run tests", "Approve the request in Demo"] {
            let replies = await engine.panelSessionReply(line, screen: nil, client: owner, service: panel.service)
            #expect(replies == [.error(ManagerIssue.ineligible.rawValue)])
        }
        #expect(panel.http.requests.isEmpty)
        #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
    }

    @Test func unrelatedPanelQuestionsFallThroughAndStoreFailuresStayLocal() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let h = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { h.cleanup() }
        let owner = OutboxRecorder(ClientOutbox(studioApp: true))
        defer { owner.stop() }
        _ = await panel.service.handle(.openSupervisor, client: owner.outbox)
        func ask(_ line: String) async -> [ServerMessage]? {
            await h.engine.panelSessionReply(line, screen: .init(area: .doctor, excerpt: ""),
                                             client: owner.outbox, service: panel.service)
        }
        for line in ["What is a compiler?", "Status of something else", "Show my sessions\u{202e}"] {
            #expect(await ask(line) == nil)
        }
        _ = try await h.start()
        #expect(await ask("Show my sessions") == [])
        #expect(await ask("What is it doing about that?") == nil)
        try h.store.rawDatabase.execute("DROP TABLE sessions")
        #expect(await ask("Show my sessions") == [.error(HostErrorText.storeFailure)])
        #expect(panel.http.requests.isEmpty)
    }
}

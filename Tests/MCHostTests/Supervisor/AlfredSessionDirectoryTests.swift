import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct AlfredSessionDirectoryTests {
    private func setup(_ h: EngineHarness) async throws -> String {
        try h.prepareTelegramProject()
        let id = try await h.start(mode: .bypass)
        let row = try #require(try h.session(id))
        try h.store.upsert(row.inProject(h.base.path + "/sampleapp"))
        try h.store.setTitle("Main dev", sessionId: id)
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        return id
    }

    private let list = "List my projects and their underlying sessions."
    private let select = "Session is under project SampleApp and it's called Main dev"
    private let trigger = "Just trigger that session by writin resume"

    @Test func literalProjectNamesAndGrammarAliasesRequireAChoice() async throws {
        try await withHarness { h in
            for name in ["One", "Project One", "Other"] {
                let id = try await h.start()
                let row = try #require(try h.session(id))
                try h.store.upsert(row.inProject(h.base.path + "/" + name))
                try h.store.setTitle(name == "Other" ? "The session under Project One called Release" : "Release", sessionId: id)
            }
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let list = try await h.telegramText(.chat("The session under Project One called Release"))
            #expect(list.contains("Sessions · 2") && list.contains("\nOne\n") && list.contains("\nProject One\n"))
            #expect(!list.contains("Other"))
            #expect(try await h.telegramText(.chat(trigger)).contains("Which session"))
            _ = try await h.telegramCard("2", showing: ["Project One", "Release", "resume"])
        }
    }

    @Test func moreSessionsUsesOnlyTheRowsOnTheNewPage() async throws {
        try await withHarness { h in
            for i in 1...44 {
                try h.store.upsert(SessionInfo(id: "worker-\(i)", name: "work", projectPath: "/sample/Store",
                                               status: .idle, lastActivity: h.clock.now.addingTimeInterval(Double(i)), task: nil))
            }
            let first = try await h.telegramText(.chat("Show my sessions"))
            #expect(try await h.telegramText(.chat("worker-1")).contains("number"))
            let last = try #require(try h.session("worker-1"))
            try h.store.upsert(last.with(status: .working, lastActivity: h.clock.now.addingTimeInterval(60)))
            let next = try await h.telegramText(.chat("More sessions"))
            #expect(first.contains("worker-44") && first.contains("More sessions") && next.contains("worker-1\n"))
            #expect(!next.contains("worker-44") && next.contains("1. work"))
            let row = try #require(next.split(separator: "\n").first { $0.hasPrefix("1. ") })
            let id = try #require(row.split(separator: " ").last)
            #expect(try await h.telegramText(.chat("1")).contains(id))
            let scoped = try await h.telegramText(.chat("Show recent messages in Store"))
            #expect(scoped.contains("More sessions"))
            let again = try await h.telegramText(.chat("work"))
            #expect(again.contains("number"))
            #expect(try await h.telegramText(.chat("More sessions")).contains("Which session"))
            #expect(try await h.telegramText(.chat("Resume that session")).contains("number"))
            let choice = await h.engine.sessionQuestion
            guard case .send("Continue where you left off.") = choice?.question else {
                Issue.record("The new instruction must supersede the transcript request")
                return
            }
        }
    }

    @Test func aDisappearingCandidateCannotResolveAnAmbiguousTranscriptRequest() async throws {
        try await withHarness { h in
            let id = try await h.start()
            _ = try await h.start()
            #expect(try await h.telegramText(.chat("Show recent messages in Claude")).contains("Which session"))
            _ = await h.engine.setStatus(of: id, to: .done)
            #expect(try await h.telegramText(.chat("Demo")) == ManagerIssue.stale.rawValue)
        }
    }

    @Test func unavailableNamedTargetsStayLocalIncludingDoctor() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let h = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { h.cleanup() }
        let client = ClientOutbox(studioApp: true)
        defer { client.finish() }
        for text in [select, "Show sessions in SampleApp", "Session is under project SampleApp",
                     "Session is under project SampleApp and it's called"] {
            let message = ClientMessage.sendSupervisorMessage(text: text, context: .init(area: .doctor, excerpt: ""))
            #expect(await h.engine.handle(message, client: client).isEmpty)
            await panel.service.waitForRuns()
            #expect(try await panel.service.globalState().last?.body.contains("match") == true)
            #expect(try await h.telegramText(.chat(text)).contains("match"))
        }
        #expect(panel.http.requests.isEmpty)
    }

    @Test func aTitleCannotImpersonateAnAgentInAnotherProject() async throws {
        try await withHarness { h in
            let id = try await setup(h)
            try h.store.setTitle("Claude in Demo", sessionId: id)
            #expect(try await h.telegramText(.chat("Show recent messages in Claude in Demo")).contains("match"))
            #expect(try await h.telegramText(.chat("Show recent messages in the session named Claude in Demo")).contains(id))
            #expect(try await h.telegramText(.chat("Session is under project SampleApp")).contains(id))
        }
    }

    @Test func aFollowUpCarriesCurrentRowsAndTheOwnersFocusWithoutPrivateText() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let h = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { h.cleanup() }
        let id = try await setup(h)
        let other = try await h.start()
        await h.engine.setManagerNotifier { _ in }
        let owner = OutboxRecorder(ClientOutbox(studioApp: true))
        defer { owner.stop() }
        _ = await panel.service.handle(.openSupervisor, client: owner.outbox)
        for line in ["Show sessions in SampleApp", "What are the risks of its current permissions?"] {
            #expect(await h.engine.handle(.sendSupervisorMessage(text: line, context: nil), client: owner.outbox).isEmpty)
            await panel.service.waitForRuns()
        }
        let app = try #require(panel.http.requests.last?.text)
        #expect(app.contains("Owner selection") && app.contains("sampleapp") && app.contains("Allow everything"))
        #expect(!app.contains("Main dev"))
        _ = try await h.telegramText(.chat("Show sessions in SampleApp"))
        try await h.telegramDeferred("What are the risks of its current permissions?")
        await panel.service.waitForRuns()
        let bot = try #require(panel.http.requests.last?.text)
        #expect(bot.contains("Owner selection") && bot.contains("Allow everything"))
        #expect(bot.contains("Open session rows 2 of 2") && bot.contains("folder 2"))
        for privateText in [id, other, "Main dev", "sampleapp", h.projectPath, "Show sessions in SampleApp"] {
            #expect(!bot.contains(privateText))
        }
        try await h.telegramDeferred("What else should I check?")
        await panel.service.waitForRuns()
        #expect(panel.http.requests.last?.text.contains("Owner selection") == false)
    }

    @Test func stalePanelChoicesNeverBecomeLiveActionsOnAnotherMac() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let h = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { h.cleanup() }
        let id = try await setup(h)
        let a = OutboxRecorder(ClientOutbox(studioApp: true))
        let b = OutboxRecorder(ClientOutbox(studioApp: true))
        defer { a.stop(); b.stop() }
        for owner in [a, b] { _ = await panel.service.handle(.openSupervisor, client: owner.outbox) }
        let list = ClientMessage.sendSupervisorMessage(text: "Show my sessions", context: nil)
        let resume = ClientMessage.sendSupervisorMessage(text: "Resume the first one", context: nil)
        _ = await h.engine.handle(list, client: a.outbox)
        _ = await h.engine.handle(resume, client: b.outbox)
        #expect(try await panel.service.globalState().last?.body.contains("Which session") == true)
        _ = await h.engine.handle(list, client: a.outbox)
        try h.store.setTitle("Changed", sessionId: id)
        #expect(await h.engine.handle(resume, client: a.outbox) == [.error(ManagerIssue.stale.rawValue)])
        #expect(panel.http.requests.isEmpty && h.agents.agent(of: id)?.calls.sends.isEmpty == true)
    }

    @Test func panelFollowsTheNamedSessionAndPreservesTheExactInstruction() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let h = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { h.cleanup() }
        let id = try await setup(h)
        let owner = OutboxRecorder(ClientOutbox(studioApp: true))
        defer { owner.stop() }
        _ = await panel.service.handle(.openSupervisor, client: owner.outbox)
        func ask(_ line: String) async throws -> String {
            let result = await h.engine.handle(.sendSupervisorMessage(text: line, context: nil), client: owner.outbox)
            #expect(result.isEmpty)
            await panel.service.waitForRuns()
            return try await panel.service.globalState().last?.body ?? ""
        }
        let projects = try await ask(list)
        #expect(projects.contains("demo · 0 open sessions") && projects.contains("sampleapp\n1. Main dev"))
        #expect(try await ask("Show my sessions").contains("Main dev"))
        #expect(try await ask(select).contains(id))
        #expect(try await ask(trigger).contains("resume"))
        #expect(await owner.waitFor { $0.compactMap(\.threadValue).count >= 8 })
        #expect(owner.messages.compactMap(\.threadValue).last?.sessionReview?.session == id)
        #expect(panel.http.requests.isEmpty && h.agents.agent(of: id)?.calls.sends.isEmpty == true)
    }

    @Test func telegramChoosesByTitleProjectOrPositionWithoutRepeatingTheInstruction() async throws {
        try await withHarness { h in
            let id = try await setup(h)
            let other = try await h.start()
            try h.store.setTitle("Main dev", sessionId: other)
            let projects = try await h.telegramText(.chat(list))
            #expect(projects.contains("sampleapp") && projects.contains("demo") && projects.components(separatedBy: "Main dev").count == 3)
            #expect(try await h.telegramText(.chat(select)).contains(id))
            _ = try await h.telegramCard(trigger, showing: [id, "resume"])
            _ = try await h.telegramCard("Trigger the only session in SampleApp project", showing: [id, "Continue where you left off."])
            #expect(try await h.telegramText(.chat("Resume Main dev")).contains("Which session"))
            _ = try await h.telegramCard("the one in SampleApp", showing: [id, "Continue where you left off."])
            let all = try await h.telegramText(.chat("Show me all my sessions listed by project and session name"))
            let second = try #require(all.split(separator: "\n").first { $0.hasPrefix("2.") })
            let selected = second.contains(id) ? id : other
            #expect(try await h.telegramText(.chat("#2")).contains(selected))
            _ = try await h.telegramCard("resume", showing: [selected])
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }
}

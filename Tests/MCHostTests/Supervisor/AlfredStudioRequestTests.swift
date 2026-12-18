import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct AlfredStudioRequestTests {
    @Test func aRequestedProjectReviewProducesRealFeedItemsAndChecksAdmission() async throws {
        let host = try EngineHarness(agents: StubPool())
        defer { host.cleanup() }
        try host.prepareTelegramProject()
        let project = ProjectInfo(name: "demo", path: host.projectPath, hasGit: true)
        let panel = try ServiceHarness(store: host.store, projects: [project])
        defer { panel.cleanup() }
        let service = panel.service
        _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
        let request = AlfredSuggestions.ideas("Demo")
        #expect(await service.requestSuggestions(request, client: nil, remote: true).contains("provider access"))
        #expect(panel.http.requests.isEmpty)
        let state = try await host.admitManagerFixture()
        let admission = try #require(state.inventory?.resources.first { $0.path == project.path })
        #expect(await service.stillAdmitted(admission))
        panel.http.enqueue(.reply(Responses.ideas([Responses.idea("Improve checkout tests")])))
        #expect(await service.requestSuggestions(request, client: nil, remote: true).contains("looking for improvements"))
        await service.waitForRuns()
        let feed = try await service.suggestionPage(projectPath: nil, kind: .idea, page: 1)
        #expect(feed.items.map(\.title) == ["Improve checkout tests"])
        #expect(await service.remoteIdeaAdmissions.isEmpty)
        let restricted = try await host.engine.manage(.inventory(.exclude(admission.id)), revision: state.revision)
        #expect(!(await service.stillAdmitted(admission)) && restricted.mode == .active)
        #expect(AlfredSuggestions.match("Give me suggestions for reducing build time") == nil)
        #expect(AlfredSuggestions.match("Generate suggestions for project Example App") == .ideas("Example App"))
    }

    @Test func stoppingTheLoopRefusesARefreshWithoutStartingProcesses() async throws {
        try await withService { panel in
            let runner = UpdateScriptRunner(fixture: "brew-outdated")
            let service = SuggestionEngineTests().service(panel, runner: runner)
            service.stopInitiative()
            #expect(await service.requestSuggestions(.refresh, client: nil, remote: false).contains("shutting down"))
            #expect(await !service.initiative.ticking)
            #expect(runner.calls.isEmpty)
            #expect(await panel.service.requestSuggestions(.refresh, client: nil, remote: false).contains("unavailable"))
        }
    }

    @Test func aRequestedSweepReusesChecksAndDoesNotInstallAnything() async throws {
        try await withService { panel in
            let runner = UpdateScriptRunner(fixture: "brew-outdated")
            let service = SuggestionEngineTests().service(panel, runner: runner)
            defer { service.stopInitiative() }
            let host = try EngineHarness(supervisor: service, sharedStore: panel.store)
            defer { host.cleanup() }
            #expect(try await host.telegramText(.chat("Alfred, refresh my suggestions")).contains("refreshing"))
            #expect(await eventually { await !service.initiative.ticking })
            #expect(try await service.checkedSuggestions(projectPath: nil).items.contains { $0.subject == "ripgrep" })
            #expect(runner.calls.map(\.args) == [BrewCheck.arguments])
            #expect(try InitiativeRuns.load(panel.store)["brew"]?.failed == false)
            #expect(await service.handle(.sendSupervisorMessage(text: "Generate fresh suggestions", context: nil), client: nil) == [])
            #expect(await eventually { await !service.initiative.ticking })
            #expect(runner.calls.map(\.args) == [BrewCheck.arguments, BrewCheck.arguments])
            #expect(panel.http.requests.isEmpty)
            #expect(AlfredSuggestions.match("Suggest improvements for Demo") == .ideas("Demo"))
            #expect(try await host.telegramText(.chat("Generate ideas for missing")).contains("one project"))
        }
    }

    static let question = "What is the status of the computer and it's installed libraries? I see there are a ton of suggestions with brew cask upgrades, can you process them?"

    private func fill(_ panel: ServiceHarness, casks: [String] = ["signal", "visual-studio-code"]) throws {
        let feed = SuggestionStore(store: panel.store)
        func fact(_ name: String, cask: Bool) -> SuggestionFact {
            SuggestionFact(kind: cask ? .brewCask : .brewFormula, subject: name, projectPath: nil,
                title: "Update " + name, detail: "private details", urgency: cask ? .info : .soon,
                facts: "1.0->2.0", action: cask ? .copyCommand(BrewCheck.upgradeCask(name)) : .runUpdate(command: BrewCheck.upgrade(name)))
        }
        try feed.replace(kind: .brewFormula, with: (1...129).map { fact("pkg-\($0)", cask: false) }, now: panel.clock.now)
        try feed.replace(kind: .brewCask, with: casks.map { fact($0, cask: true) }, now: panel.clock.now)
    }

    @Test func aCompoundQuestionUsesTheEntireFeedInBothChannels() async throws {
        try await withService { panel in
            let host = try EngineHarness(supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            try fill(panel)
            let page = try await panel.service.checkedSuggestions(projectPath: nil)
            #expect(page.items.count == 50 && page.more == 81 && page.items.allSatisfy { $0.kind == .brewFormula })
            let last = try await panel.service.suggestionPage(projectPath: nil, kind: .brewFormula, page: 7)
            #expect(last.items.count == 9 && last.more == 0)
            var context = ToolContext(kind: .chat, projectPath: "", isProjectThread: false)
            context.reads.suggestionPage = { try? await panel.service.suggestionPage(projectPath: $0, kind: $1, page: $2) }
            let casks = try await SuggestionTools.list(.object(["kind": .string("brewCask")]), context).get()
            #expect(casks.contains("signal") && casks.contains("visual-studio-code") && !casks.contains("private details"))
            #expect(await panel.sendGlobal(Self.question) == [])
            await panel.service.waitForRuns()
            let reply = try #require(try await panel.service.globalState().last)
            #expect(reply.role == .supervisor && reply.body.contains("131 suggestions"))
            #expect(reply.body.contains("129 formulae") && reply.body.contains("2 casks"))
            #expect(reply.body.contains("signal") && !reply.body.contains("private details"))
            let card = try await host.telegramCard(Self.question, showing: ["131 suggestions", "brew upgrade --cask signal", "visual-studio-code"])
            try fill(panel, casks: ["signal"])
            #expect(try await host.telegramText(card) == ManagerIssue.stale.rawValue)
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func caskFollowUpGetsAHostReviewEvenFromDoctorAndTelegram() async throws {
        try await withService { panel in
            let host = try EngineHarness(supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            try fill(panel)
            let owner = OutboxRecorder(ClientOutbox(studioApp: true))
            defer { owner.stop() }
            _ = await panel.service.handle(.openSupervisor, client: owner.outbox)
            let doctor = SupervisorContext(area: .doctor, excerpt: "")
            let overview = "Can you process suggestions, give me overview so I can ask you to perform some?"
            let action = "Start with updating the casks"
            #expect(await panel.sendGlobal(overview, doctor, client: owner.outbox) == [])
            await panel.service.waitForRuns()
            #expect(try await panel.service.globalState().last?.body.contains("131 suggestions") == true)
            #expect(await panel.sendGlobal(action, doctor, client: owner.outbox) == [])
            #expect(await owner.waitFor { $0.compactMap(\.threadValue).count >= 4 })
            #expect(owner.messages.compactMap(\.threadValue).last?.updateReview?.selection == .casks)
            #expect(try await host.telegramText(.chat(overview)).contains("131 suggestions"))
            _ = try await host.telegramCard(action, showing: ["brew upgrade --cask signal", "visual-studio-code"])
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func everyChatTurnReceivesCurrentAppStateWithoutCopyingPrivateSessionContent() async throws {
        let now = TestDate().now
        var app = SupervisorAppAccess()
        app.health = { _ in StudioHealth(sampledAt: now, cpuPercent: 31, diskFreeBytes: 120_000_000_000) }
        let panel = try ServiceHarness(app: app)
        defer { panel.cleanup() }
        let host = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { host.cleanup() }
        _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
        await host.engine.setManagerNotifier { _ in }
        let id = try await host.start(mode: .bypass)
        try panel.store.setTitle("private title from session", sessionId: id)
        try fill(panel)
        panel.http.enqueue(.reply(Responses.text("Look at the priority list.")))
        #expect(await panel.sendGlobal("What should I focus on next?") == [])
        await panel.service.waitForRuns()
        let first = try #require(panel.http.requests.last?.text)
        for expected in ["Current Octopod state", "131 suggestions", "2 casks", "31%", "Manager active", "idle 1", "Allow everything"] {
            #expect(first.contains(expected), "Missing \(expected)")
        }
        #expect(!first.contains("private title from session") && !first.contains("private details"))
        try fill(panel, casks: ["signal"])
        _ = await host.engine.setStatus(of: id, to: .working)
        panel.http.enqueue(.reply(Responses.text("There is one active worker.")))
        try await host.telegramDeferred("What would you prioritize now?")
        await panel.service.waitForRuns()
        let second = try #require(panel.http.requests.last?.text)
        for expected in ["Current Octopod state", "130 suggestions", "1 cask", "31%", "working 1", "pending decisions 0"] {
            #expect(second.contains(expected), "Missing \(expected)")
        }
        for hidden in ["131 suggestions", "private title from session", "visual-studio-code", host.projectPath, id, "private details"] {
            #expect(!second.contains(hidden))
        }
    }

    @Test func theInitiatingPanelAloneReceivesAnEphemeralReviewWithFreshVitals() async throws {
        let now = TestDate().now
        var app = SupervisorAppAccess()
        app.health = { _ in
            StudioHealth(sampledAt: now, cpuPercent: 29, memoryPressure: .normal, diskFreeBytes: 120_000_000_000, thermal: .nominal)
        }
        let panel = try ServiceHarness(app: app)
        defer { panel.cleanup() }
        let initial = try ManagerJournal(store: panel.store).edit(expected: nil, event: "fixture", at: now) { $0.mode = .active }
        try fill(panel)
        let owner = OutboxRecorder(), other = OutboxRecorder()
        defer { owner.stop(); other.stop() }
        for recorder in [owner, other] {
            _ = await panel.service.handle(.openSupervisor, client: recorder.outbox)
        }
        #expect(await panel.sendGlobal(Self.question, client: owner.outbox) == [])
        for recorder in [owner, other] {
            #expect(await recorder.waitFor { $0.last?.threadValue?.role == .supervisor })
        }
        let message = try #require(owner.messages.last?.threadValue)
        #expect(message.body.contains("29%") && message.body.contains("120 GB free"))
        let copy = try JSONDecoder().decode(ThreadMessage.self, from: JSONEncoder().encode(message))
        let review = try #require(copy.updateReview)
        #expect(review.items.map(\.subject) == ["signal", "visual-studio-code"] && review.revision == initial.revision)
        #expect(other.messages.last?.threadValue?.updateReview == nil)
        #expect(try await panel.service.globalState().last?.updateReview == nil)
        let batch = try #require(ManagerUpdates(.casks, from: review.items, allPages: true))
        #expect(batch.id == (await panel.service.updatePreview(.casks, only: nil, allPages: true))?.id)
        #expect(batch.id != ManagerUpdates(.casks, from: review.items)?.id)
        #expect(await panel.service.updatePreview(.casks, only: review.items[0].id) != nil)
        let feed = SuggestionStore(store: panel.store)
        _ = try feed.dismiss(review.items[0].id)
        _ = try feed.snooze(review.items[1].id, until: now.addingTimeInterval(60))
        #expect(await panel.sendGlobal("Which cask upgrades are pending?") == [])
        let fresh = try #require(try await panel.service.globalState().last)
        #expect(fresh.body.contains("129 suggestions") && fresh.body.contains("No casks"))
        #expect(!fresh.body.contains("signal"))
        #expect(panel.http.requests.isEmpty)
    }

    @Test func reportsNeverTreatQuestionsRestrictionsOrMixedScopesAsAuthorisation() async throws {
        try await withService { panel in
            try fill(panel)
            let host = try EngineHarness(supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            #expect(try await host.telegramText(.chat(Self.question)).contains("Enable or resume"))
            let active = try await host.engine.manage(.enable, revision: ManagerState().revision)
            for text in ["How is the Mac doing?", "What are these 131 suggestions?",
                         "List outdated packages", "What cask updates are available?", "Don't update casks",
                         "How do I update casks?", "Should I upgrade casks?",
                         "There’s a Signal cask upgrade, can you process it?",
                         "Review casks and formulae", "Show suggestions but skip Docker, can you process them?"] {
                let report = try await host.telegramText(.chat(text))
                #expect(report.contains("131 suggestions"), "Unexpected response to \(text)")
                #expect(!report.contains("brew upgrade"))
            }
            for text in ["Review casks only", "Review only the Homebrew casks", "Please update my casks"] {
                _ = try await host.telegramCard(text, showing: ["brew upgrade --cask signal"])
            }
            for text in ["Tell Claude to update casks", "What projects can you see?", "Discuss this issue",
                         "Any suggestions for refactoring this parser?", "Give me suggestions for reducing build time",
                         "Show sessions in npm", "Status of Studio", "Show npm updates for my project"] {
                #expect(AlfredStudioRequest.match(text) == nil)
            }
            _ = try await host.engine.manage(.policy(.updates, .forbidden, project: nil), revision: active.revision)
            #expect(try await host.telegramText(.chat(Self.question)).contains("policy blocks"))
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func statusSeparatesUnavailableDataFromAnEmptyFeedAndNeverInventsAReview() async throws {
        try await withService { panel in
            let host = try EngineHarness(supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            let question = TelegramCommand.chat("Show my suggestions")
            #expect(try await host.telegramText(question).contains("0 suggestions"))
            let feed = SuggestionStore(store: panel.store)
            func fact(_ kind: Suggestion.Kind, _ name: String) -> SuggestionFact {
                SuggestionFact(kind: kind, subject: name, projectPath: nil, title: name, detail: "private details",
                               urgency: .soon, facts: "1.0->1.1", action: .none)
            }
            try feed.replace(kind: .environment, with: [fact(.environment, "MCP server failed"), fact(.environment, "/private/path")],
                             now: panel.clock.now)
            let status = try await host.telegramText(question)
            #expect(status.contains("2 setup warnings") && status.contains("MCP server failed") && !status.contains("/private"))
            try feed.replace(kind: .brewCask, with: [fact(.brewCask, "broken")], now: panel.clock.now)
            #expect(try await host.telegramText(.chat(Self.question)).contains("couldn’t verify"))
            try panel.store.rawDatabase.execute("DROP TABLE supervisor_suggestions")
            #expect(try await host.telegramText(question).contains("couldn’t read Suggestions"))
            #expect(panel.http.requests.isEmpty)
        }
    }
}

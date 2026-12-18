import Foundation
import MCProtocol
import Testing
@testable import MCHost

private extension SupervisorService {
    /// Simulate an offer in a format the host no longer understands.
    func replaceOfferCommandForTest() throws {
        let prior = try #require(telegramOffer)
        telegramOffer = TelegramOffer(revision: prior.revision, request: prior.request, reply: prior.reply,
                                      at: prior.at, command: "unsupported preview format")
    }
}

@Suite(.timeLimit(.minutes(1))) struct AlfredTelegramOfferTests {
    private func withManager(_ body: (ServiceHarness, EngineHarness) async throws -> Void) async throws {
        try await withService { service in
            let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
            defer { host.cleanup() }
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            await host.engine.setManagerNotifier { _ in }
            try await body(service, host)
        }
    }

    private func expectNoOffer(_ host: EngineHarness, _ service: ServiceHarness,
                               sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let before = service.http.requests.count
        let response = try await host.telegramText(.chat("do it"), sourceLocation: sourceLocation)
        await service.service.waitForRuns()
        #expect(response.contains("fresh"), sourceLocation: sourceLocation)
        #expect(service.http.requests.count == before, sourceLocation: sourceLocation)
        #expect(try ManagerJournal(store: host.store).read().learned.isEmpty, sourceLocation: sourceLocation)
    }

    @Test(arguments: [false, true]) func panelAnswerCannotSupplyATelegramProposal(previousOffer: Bool) async throws {
        try await withManager { service, host in
            if previousOffer {
                service.http.enqueue(.reply(Responses.text("/remember Telegram agreement")))
                try await host.telegramDeferred("Suggest an agreement")
                await service.service.waitForRuns()
            }
            service.http.enqueue(.reply(Responses.text("/remember Private panel discussion")))
            #expect(await service.sendGlobal("What did we discuss privately?") == [])
            await service.service.waitForRuns()
            #expect(try await service.service.globalState().last?.body == "/remember Private panel discussion")
            try await expectNoOffer(host, service)
        }
    }

    enum UnusableAnswer: CaseIterable {
        case noCommand, withheld, truncated, hiddenCharacter
    }

    @Test(arguments: UnusableAnswer.allCases)
    func missingWithheldOrTruncatedRepliesCannotOpenACard(reason: UnusableAnswer) async throws {
        try await withManager { service, host in
            let answer: String = switch reason {
            case .noCommand: "No action here."
            case .withheld: "/remember Check /Users/fixture/private"
            case .truncated: String(repeating: "text ", count: 800) + "\n/remember Hidden offer"
            case .hiddenCharacter: "/remem\u{202E}ber Altered command"
            }
            service.http.enqueue(.reply(Responses.text(answer)))
            try await host.telegramDeferred("What do you suggest?")
            await service.service.waitForRuns()
            try await expectNoOffer(host, service)
        }
    }

    @Test func unsupportedOfferFormatCannotOpenOrRepeatAReview() async throws {
        try await withManager { service, host in
            service.http.enqueue(.reply(Responses.text("My suggestion\n/remember Release on Fridays")))
            try await host.telegramDeferred("Suggest a schedule")
            await service.service.waitForRuns()
            try await service.service.replaceOfferCommandForTest()
            try await expectNoOffer(host, service)
            try await expectNoOffer(host, service)
        }
    }

    @Test func aFreshOfferOpensOneReviewAndOnlyTheExactConfirmationSavesIt() async throws {
        try await withManager { service, host in
            service.http.enqueue(.reply(Responses.text("My suggestion\n/remember Release on Fridays")))
            try await host.telegramDeferred("Suggest a schedule")
            await service.service.waitForRuns()
            let card = try await host.telegramCard("go ahead", showing: ["Release on Fridays"])
            try await expectNoOffer(host, service)
            _ = try await host.telegramText(card)
            #expect(try ManagerJournal(store: host.store).read().learned == ["Release on Fridays"])
            #expect(try await host.telegramText(card) == ManagerIssue.stale.rawValue)
        }
    }

    @Test func aProjectReplyCanOfferAWholePlanWithoutStartingAnyWorker() async throws {
        try await withManager { service, host in
            try host.prepareTelegramProject()
            _ = try await host.admitManagerFixture()
            let plan = "/list\ndemo claude Add tests\ndemo codex after=1 Update docs"
            service.http.enqueue(.reply(Responses.text(plan)))
            try await host.telegramDeferred("/askproject demo Plan tests")
            await service.service.waitForRuns()
            _ = try await host.telegramCard("yes please", showing: ["2 assignment(s)", "Add tests", "after 1", "Update docs"])
            #expect(try ManagerJournal(store: host.store).read().jobs.isEmpty)
            #expect(try host.store.sessions().isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aProviderCutOffAfterOneCompleteTaskCannotOfferThatPartialPlan(telegram: Bool) async throws {
        try await withManager { service, host in
            try host.prepareTelegramProject()
            _ = try await host.admitManagerFixture()
            let partial = "I suggest two steps.\n/list\ndemo claude Add tests"
            try #require(ManagerOffer.proposed(in: partial) != nil)
            let response = Responses.message(
                [.object(["type": .string("text"), "text": .string(partial)])], stop: "max_tokens")
            service.http.enqueue(.reply(response))
            if telegram {
                try await host.telegramDeferred("Plan two steps")
            } else {
                #expect(await service.sendGlobal("Plan two steps") == [])
            }
            await service.service.waitForRuns()
            #expect(try service.globalRows().last?.status == "error")
            #expect(try await service.service.globalState().map(\.role) == [.user])
            #expect(service.http.requests.count == 1)
            try await expectNoOffer(host, service)
            #expect(try ManagerJournal(store: host.store).read().jobs.isEmpty)
        }
    }

    @Test func aPanelReplyCutOffByTheHostCannotOfferAnAlteredCommand() async throws {
        try await withManager { service, _ in
            let answer = String(repeating: "a", count: SupervisorService.maxThreadMessageBytes - 20)
                + "\n/remember Release on Friday only after approval"
            let cut = SupervisorText.clean(answer, maxBytes: SupervisorService.maxThreadMessageBytes)
            try #require(ManagerOffer.proposed(in: cut) != nil)
            service.http.enqueue(.reply(Responses.text(answer)))
            #expect(await service.sendGlobal("Suggest a rule") == [])
            await service.service.waitForRuns()
            #expect(try service.globalRows().last?.status == "error")
            #expect(try await service.service.globalState().map(\.role) == [.user])
        }
    }

    @Test func ordinaryPanelProseStillSurvivesATokenLimit() async throws {
        try await withManager { service, _ in
            let text = "The test run started"
            service.http.enqueue(.reply(Responses.message(
                [.object(["type": .string("text"), "text": .string(text)])], stop: "max_tokens")))
            #expect(await service.sendGlobal("What happened?") == [])
            await service.service.waitForRuns()
            let rows = try service.globalRows()
            #expect(rows.last?.status == "ok")
            #expect(try await service.service.globalState().last?.body == text)
        }
    }

    @Test func expiredProposalsStayInTheThreadButCannotOpenAReview() async throws {
        try await withManager { service, host in
            service.http.enqueue(.reply(Responses.text("/remember Release on Fridays")))
            try await host.telegramDeferred("Suggest a schedule")
            await service.service.waitForRuns()
            service.clock.advance(by: 901)
            host.clock.advance(by: 901)
            try await expectNoOffer(host, service)
        }
    }

    @Test func aFailedAnswerNotifiesTheChatAndClearsThePreviousProposal() async throws {
        try await withManager { service, host in
            service.http.enqueue(.reply(Responses.text("/remember Release on Fridays")), .fail)
            try await host.telegramDeferred("Suggest a schedule")
            await service.service.waitForRuns()
            let replies = SupervisorLogs.Box<[String]>([])
            await host.engine.setManagerNotifier { text in replies.withLock { $0.append(text) } }
            try await host.telegramDeferred("Suggest an alternative")
            await service.service.waitForRuns()
            #expect(await eventually { replies.withLock { $0.first?.hasPrefix("Alfred · ") == true } })
            try await expectNoOffer(host, service)
        }
    }

    @Test func forbiddenLearningRefusesOwnerEditsLocallyAndStillAnswersQuestions() async throws {
        try await withManager { service, host in
            let malformed = "Remember that this is my private link https://internal.invalid"
            #expect(try await host.telegramText(.chat(malformed)) == ManagerOffer.invalidMemory)
            let invalid = ["Remember that\nprivate details", "I prefer\tprivate notes", "Remember that",
                           "Alfred,\nPlease\tremember  that private details", "We\u{a0}agreed\r\nthat private notes"]
            for text in invalid {
                #expect(try await host.telegramText(.chat(text)) == ManagerOffer.invalidMemory)
                await service.service.waitForRuns()
            }
            #expect(service.http.requests.isEmpty)
            let journal = ManagerJournal(store: host.store)
            let policy = try await host.telegramCard("/policy learn forbidden", showing: ["learn", "to forbidden"])
            _ = try await host.telegramText(policy)
            let before = try journal.read()
            try #require(before.authority(.learn) == .forbidden)
            for text in invalid + [
                "less sarcasm", "Please remember that Friday is a release day", "I prefer short reports",
                "Alfred, remember that the endpoint is https://internal.invalid",
                "Please remember that line one\nline two", "I prefer " + String(repeating: "a", count: 501)
            ] {
                #expect(try await host.telegramText(.chat(text)) == ManagerIssue.restricted.rawValue)
                await service.service.waitForRuns()
            }
            #expect(try journal.read() == before)
            #expect(service.http.requests.isEmpty)
            #expect(try await service.service.globalState().isEmpty)

            service.http.enqueue(.reply(Responses.text("The schedule is open.")))
            try await host.telegramDeferred("When is the next release?")
            await service.service.waitForRuns()
            #expect(service.http.requests.count == 1)
            #expect(try await service.service.globalState().last?.body == "The schedule is open.")
            service.http.enqueue(.reply(Responses.text("We tested it.")))
            try await host.telegramDeferred("Alfred,\tremember that\ntime we tried this?")
            await service.service.waitForRuns()
            #expect(service.http.requests.count == 2)
        }
    }

    enum Interruption: CaseIterable {
        case status, managerChange, newConversation, clockRollback, anotherAnswer
    }

    @Test(arguments: Interruption.allCases)
    func earlierOfferCannotBeResumedAfterAnInterruption(_ interruption: Interruption) async throws {
        try await withManager { service, host in
            service.http.enqueue(.reply(Responses.text("/remember Release on Fridays")))
            try await host.telegramDeferred("Suggest a schedule")
            await service.service.waitForRuns()
            switch interruption {
            case .status:
                #expect(try await host.telegramText(.status).contains("Manager active"))
            case .managerChange:
                let revision = try ManagerJournal(store: host.store).read().revision
                _ = try await host.engine.manage(.limit(4), revision: revision)
            case .newConversation:
                #expect(await service.service.handle(.newSupervisorConversation(thread: ThreadMessage.globalThread), client: nil) == [])
            case .clockRollback:
                service.clock.advance(by: -1)
            case .anotherAnswer:
                service.http.enqueue(.reply(Responses.text("No action needed.")))
                try await host.telegramDeferred("Anything else?")
                await service.service.waitForRuns()
            }
            try await expectNoOffer(host, service)
        }
    }
}

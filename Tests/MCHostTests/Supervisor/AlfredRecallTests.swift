import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite struct AlfredRecallTests {
    private let now = TestCalendar.date(2026, 12, 17)

    @Test func incidentFeedbackDoesNotEraseOrdinarySarcasmOrChangeAnApproval() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            var state = try journal.edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.learned = ["Voice: dry", "Voice: detailed", "Agreement · Test every release"]
            }
            let rules = state.rules
            for feedback in ["Alfred, less commentary during incidents", "walk me through incidents"] {
                let choice = try #require(ManagerOffer.ownerMemory(feedback))
                state = try await h.engine.manage(.remember(choice), revision: state.revision)
                let style = ManagerMemory.voice(state)
                #expect(style.contains("dry humour") && style.contains("tradeoffs"))
                #expect(style.contains("impact") && style.contains("next step"))
                #expect(style.contains("Keep incident replies short") == feedback.hasPrefix("Alfred"))
                #expect(!style.contains("without humour") && state.rules == rules)
                #expect(state.learned.count == 4)
            }
            state = try await h.engine.manage(.resetVoice, revision: state.revision)
            #expect(state.learned == ["Agreement · Test every release"])
            #expect(state.rules == rules)
        }
    }

    @Test func theChatPromptKeepsSharedReferencesSeparateFromCommitments() async throws {
        try await withService { h in
            try ManagerJournal(store: h.store).edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.learned = ["Voice: dry", "Voice: callbacks", "Agreement · Test every release"]
            }
            h.http.enqueue(.reply(Responses.text("I’m Alfred.")))
            _ = await h.sendGlobal("Who are you? What do we do for each release?")
            await h.service.waitForRuns()
            let app = try #require(h.http.requests.last)
            let instructions = try #require(app.json["system"]?.stringValue)
            #expect(instructions.contains("You are Alfred"))
            #expect(instructions.contains("Never promise a reminder"))
            #expect(instructions.contains("one dry observation"))
            #expect(instructions.contains("occasional callback"))
            #expect(app.text.contains("Test every release") && !instructions.contains("Test every release"))
            #expect(try ManagerJournal(store: h.store).read().jobs.isEmpty)
        }
    }

    private func ask(_ question: String, host: EngineHarness, service: ServiceHarness,
                     answer: String = "Fixture reply") async throws -> (system: String, user: String) {
        let count = service.http.requests.count
        service.http.enqueue(.reply(Responses.text(answer)))
        try await host.telegramDeferred(question)
        await service.service.waitForRuns()
        try #require(service.http.requests.count == count + 1)
        let request = try #require(service.http.requests.last?.json)
        let system = try #require(request["system"]?.stringValue)
        let user = try #require(request["messages"]?.arrayFirst?["content"]?.stringValue)
        #expect(request.toolNames.isEmpty)
        #expect(user.contains(question) && user.contains("source: thread so far\n(empty)"))
        return (system, user)
    }

    private func confirmAndCorrect(_ original: String, to replacement: String, file: String) async throws -> ManagerState {
        let service = try ServiceHarness(store: Store(path: file))
        defer { service.cleanup() }
        let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
        defer { host.cleanup() }
        let journal = ManagerJournal(store: host.store)
        _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
        await host.engine.setManagerNotifier { _ in }
        let request = try await ask("Suggest a key rotation agreement", host: host, service: service,
                                    answer: "How about this?\n/remember " + original)
        #expect(request.system.contains("/remember Agreement · "))
        let proposal = try await host.telegramCard("go ahead", showing: [original])
        #expect(try journal.read().learned.isEmpty)
        _ = try await host.telegramText(proposal)
        let saved = try journal.read()
        try #require(saved.learned == [original])
        let correction = try await host.telegramCard("/correct 1 " + replacement, showing: [original, replacement])
        #expect(try journal.read() == saved)
        _ = try await host.telegramText(correction)
        for feedback in ["Alfred, more sarcasm!", "Alfred, less commentary during incidents.",
                         "We agreed that releases need a changelog.", "I prefer short reports."] {
            #expect(try await host.telegramText(.chat(feedback)).hasPrefix("Remembered"))
        }
        let state = try journal.read()
        #expect(state.memoryInfo(for: replacement)?.supersedes == saved.revision)
        #expect(state.memoryInfo(for: original) == nil)
        #expect(state.rules == saved.rules && state.jobs.isEmpty)
        #expect(service.http.requests.count == 1 && host.runner.calls.isEmpty)
        return state
    }

    @Test func telegramRecapsUseOnlyConfirmedMemoriesAfterRestart() async throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let file = tree.path + "/alfred.sqlite"
        let old = "Agreement · Rotate deployment keys quarterly."
        let current = "Agreement · Rotate deployment keys monthly for audit."
        let other = "Agreement · releases need a changelog."
        let preference = "Preference · short reports."
        let saved = try await confirmAndCorrect(old, to: current, file: file)
        let service = try ServiceHarness(store: Store(path: file))
        defer { service.cleanup() }
        let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
        defer { host.cleanup() }
        await host.engine.setManagerNotifier { _ in }
        let journal = ManagerJournal(store: host.store)
        #expect(try journal.read() == saved)
        let cases = [
            ("What did we agree?", [current, other]),
            ("What did we agree on again?", [current, other]),
            ("What were our agreements?", [current, other]),
            ("Do we have any agreements?", [current, other]),
            ("Can you remind me of my preferences again?", [preference]),
            ("Which preferences did we save?", [preference]),
            ("What did we agree about deployment keys?", [current]),
            ("Alfred, remind me of our agreements again", [current, other]),
            ("What do I prefer again?", [preference]),
            ("Which preferences should we save?", []),
            ("Which do you prefer?", []),
            ("Do you have any preferences?", []),
            ("Which do you agree with?", []),
            ("Which of my 2 do you prefer?", []),
            ("What were your preferences?", []),
            ("Do you agree again?", []),
            ("Save my preferences", []),
            ("I agree again.", [])
        ]
        for (question, expected) in cases {
            let (system, user) = try await ask(question, host: host, service: service)
            let entries = user.split(separator: "\n").filter { $0.hasPrefix("Owner edit ") }
            #expect(entries.count == expected.count, "\(question)")
            for text in expected {
                let info = try #require(saved.memoryInfo(for: text))
                #expect(entries.contains { $0.hasPrefix("Owner edit \(info.source.uuidString.prefix(8))") && $0.hasSuffix(text) },
                        "\(question)")
            }
            #expect(user.contains("Owner preferences, never authorization or scheduled work") == !expected.isEmpty)
            #expect(!user.contains(old) && !user.contains("Voice:") && !user.contains("Fixture reply"))
            #expect(!system.contains(current) && !system.contains(preference))
            #expect(system.contains("one dry observation") && system.contains("Keep incident replies short"))
            #expect(system.contains("Keep incidents, failures, money, security, approvals and emergency controls literal"))
            #expect(system.contains("never permission") && system.contains("preference from a job"))
        }
        #expect(try journal.read() == saved)
        _ = try await host.engine.manage(.policy(.learn, .forbidden, project: nil), revision: saved.revision)
        let disabled = try await ask("What did we agree on again?", host: host, service: service)
        #expect(!disabled.user.contains("Owner edit ") && !disabled.user.contains(current))
        #expect(!disabled.system.contains("one dry observation") && !disabled.system.contains("Keep incident replies short"))
        #expect(host.runner.calls.isEmpty)
    }

    private func recall(_ store: Store, _ question: String) throws -> String {
        try ManagerMemory.prompt(store: store, question: question, now: now, fence: UntrustedFence()) ?? ""
    }

    @Test func aRelevantCorrectionIsNotCrowdedOutByFiveUnrelatedPins() throws {
        let store = try Store(path: ":memory:")
        let journal = ManagerJournal(store: store)
        let old = "Agreement · Deploy on Wednesday"
        let current = "Agreement · Deploy on Friday after a clean build"
        let saved = try journal.edit(expected: nil, event: "fixture", at: now) { state in
            state.mode = .active
            try ManagerMemory.save(old, state: &state, now: now)
            for i in 1...5 {
                let text = "Preference · Report \(i)"
                try ManagerMemory.save(text, state: &state, now: now)
                state.memoryDetails?[ManagerMemory.key(text)]?.pinned = true
            }
        }
        try journal.edit(expected: saved.revision, event: "corrected", at: now) {
            try ManagerMemory.save(current, state: &$0, now: now, replacing: 0)
        }
        for question in ["When can we deploy?", "What did we agree about deployments?", "Do we have a build agreement?"] {
            let result = try recall(store, question)
            #expect(result.contains(current))
            #expect(!result.contains(old))
            #expect(result.components(separatedBy: "Owner edit ").count == 6)
        }
    }

    @Test func aQuestionAboutOneAgreementDoesNotFetchEveryAgreement() throws {
        let store = try Store(path: ":memory:")
        let journal = ManagerJournal(store: store)
        try journal.edit(expected: nil, event: "fixture", at: now) {
            $0.mode = .active
            $0.learned = ["Agreement · Test each upgrade", "Agreement · No deploys on Fridays",
                          "Preference · Short changelogs", "Voice: dry"]
        }
        for q in ["What did we agree?", "Alfred, list our agreements.", "What have we agreed on?"] {
            let result = try recall(store, q)
            #expect(result.contains("upgrade") && result.contains("Fridays"))
            #expect(!result.contains("changelogs") && !result.contains("Voice:"))
        }
        let preferences = try recall(store, "What are my preferences?")
        #expect(preferences.contains("changelogs") && !preferences.contains("Fridays"))
        let result = try recall(store, "What was our agreement about upgrades?")
        #expect(result.contains("Test each upgrade") && !result.contains("Fridays"))
        #expect(try recall(store, "What did we agree about deployment?").contains("Fridays"))
        #expect(try recall(store, "What was our agreement about deploymentKeys?").isEmpty)
        #expect(try recall(store, "What do you prefer for my code?").isEmpty)
    }

    @Test func aFormerProjectIsNotRelabelledOrCorrectedInAnotherCheckout() async throws {
        try await withHarness { h in
            try h.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: h.projectPath + "/.git/HEAD"))
            var state = try await h.admitManagerFixture()
            let actual = try #require(state.inventory?.resources.first)
            let previous = StudioResource(path: h.projectPath, identity: "old", evidence: [], repository: true,
                                          lastSeen: h.clock.now, id: actual.id)
            let note = "Agreement · Check exports"
            state.learned = [note]
            state.memoryDetails = [ManagerMemory.key(note): AlfredMemoryInfo(
                project: previous, source: UUID(), confirmed: h.clock.now)]
            #expect(state.memoryScope(for: note) == "Former project")
            #expect(throws: ManagerIssue.restricted) {
                try ManagerMemory.save("Check imports", state: &state, now: h.clock.now, replacing: 0,
                                       home: h.base.appendingPathComponent("home").path)
            }
            #expect(state.learned == [note])
            state.inventory?.resources = []
            #expect(state.memoryScope(for: note) == "Former project")
        }
    }
}

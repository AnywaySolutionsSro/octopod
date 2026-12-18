import Foundation
import MCCore
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(2))) struct AlfredBehaviorTests {
    @Test func aLegacyStateWithoutMetadataCanRecoverOnlyGlobalEvidence() async throws {
        try await withHarness { h in
            try h.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: h.projectPath + "/.git/HEAD"))
            let admission = try await h.admitManagerFixture()
            let project = try #require(admission.inventory?.resources.first)
            let journal = ManagerJournal(store: h.store)
            let global = "Agreement · Use the release checklist"
            let scoped = "Agreement · Use the private checklist"
            let date = h.clock.now
            let first = try journal.edit(expected: admission.revision, event: "fixture", at: date) {
                $0.mode = .active
                try ManagerMemory.save(global, state: &$0, now: date)
            }
            let saved = try await h.engine.manage(.rememberFor(project.id, scoped), revision: first.revision)
            let before = try ManagerMemory.prompt(store: h.store, question: "checklist", now: date,
                                                  fence: UntrustedFence(), project: project.path)
            #expect(before?.contains(scoped) == true && before?.contains(global) == true)
            // A partial migration may preserve the project UUID but drop the
            // checkout identity. Do not recover its agreement, even on that path.
            let metadata = try #require(saved.memoryInfo(for: scoped))
            let encoded = try JSONEncoder().encode(metadata)
            var raw = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            raw["identity"] = nil
            let partial = try JSONDecoder().decode(AlfredMemoryInfo.self, from: JSONSerialization.data(withJSONObject: raw))
            let incomplete = try journal.edit(expected: saved.revision, event: "fixture", at: date) {
                $0.memoryDetails?[ManagerMemory.key(scoped)] = partial
            }
            let limited = try ManagerMemory.prompt(store: h.store, question: "checklist", now: date,
                                                   fence: UntrustedFence(), project: project.path)
            #expect(limited?.contains(scoped) == false && limited?.contains(global) == true)
            // Simulate an older encoder dropping an unknown optional metadata field.
            try journal.edit(expected: incomplete.revision, event: "fixture", at: date) { $0.memoryDetails = nil }
            let restored = try journal.read()
            #expect(restored.memoryInfo(for: global)?.source == first.revision)
            #expect(restored.memoryInfo(for: scoped) == nil)
            #expect(restored.memoryScope(for: scoped) == "Scope unavailable")
            let prompt = try ManagerMemory.prompt(store: h.store, question: "checklist", now: date, fence: UntrustedFence())
            #expect(prompt?.contains(global) == true && prompt?.contains(scoped) == false)
            let forgotten = try await h.engine.manage(.forget(1), revision: restored.revision)
            #expect(forgotten.learned == [global])
        }
    }

    @Test(.realProcesses) func editingMemoriesCannotStartEvenAnEligibleJob() async throws {
        try await withHarness(realGit: true) { h in
            _ = try HostEngineReviewTests.repository(h)
            _ = try await h.admitManagerFixture()
            let journal = ManagerJournal(store: h.store)
            let task = ManagerAssignment(project: h.projectPath, objective: "Check samples", agent: .claude)
            let initial = try journal.edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.jobs = [task]
            }
            var state = initial
            for edit in [ManagerCommand.remember("Voice: dry"), .resetVoice, .remember("Agreement · wait for review"),
                         .correctMemory(0, "Agreement · wait for CI"), .pinMemory(0, true), .forget(0)] {
                state = try await h.engine.manage(edit, revision: state.revision)
                #expect(state.jobs == [task] && state.owners.isEmpty)
            }
            #expect(try h.store.sessions().isEmpty)
            await h.engine.dispatchManager()
            #expect(try journal.read().jobs.first?.phase == .running)
        }
    }

    @Test func restoredPreferencesShapeTheActualRequestWithoutBecomingInstructions() async throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let file = tree.path + "/alfred.sqlite"
        let date = TestCalendar.date(2026, 12, 15)
        let text = "Agreement · Never deploy on Friday without a rollback check"
        let old = "Lesson · Use the export checker"
        do {
            let store = try Store(path: file)
            try ManagerJournal(store: store).edit(expected: nil, event: "fixture", at: date) {
                $0.mode = .active
                $0.learned = ["Voice: dry", "Voice: detailed", text, old]
            }
        }
        let h = try ServiceHarness(store: Store(path: file))
        defer { h.cleanup() }
        let journal = ManagerJournal(store: h.store)
        let state = try journal.read()
        #expect(state.memoryInfo(for: text)?.confirmed == date)
        h.http.enqueue(.reply(Responses.text("Check the rollback plan first.")))
        _ = await h.sendGlobal("Can we deploy on Friday?")
        await h.service.waitForRuns()
        let app = try #require(h.http.requests.last)
        let system = try #require(app.json["system"]?.stringValue)
        #expect(system.contains("You are Alfred") && system.contains("dry humour") && system.contains("tradeoffs"))
        #expect(system.contains("host executes") && !system.contains(text))
        #expect(app.text.contains(text) && !app.text.contains(old))
        h.http.enqueue(.reply(Responses.text("Review comes first.")))
        _ = await h.service.telegramMessage("Remind me about Friday") { _ in }
        await h.service.waitForRuns()
        let phone = try #require(h.http.requests.last)
        #expect(phone.text.contains(text) && !phone.text.contains("Check the rollback plan first."))
        #expect(phone.json.toolNames.isEmpty)
        let corrected = try journal.edit(expected: state.revision, event: "fixture", at: date) {
            try ManagerMemory.save("Voice: plain", state: &$0, now: date)
        }
        #expect(ManagerMemory.voice(corrected).contains("without humour"))
        try journal.edit(expected: corrected.revision, event: "fixture", at: date) { $0.learned.removeAll { $0 == text } }
        h.http.enqueue(.reply(Responses.text("No matching agreement.")))
        _ = await h.service.telegramMessage("Remind me about Friday") { _ in }
        await h.service.waitForRuns()
        let after = try #require(h.http.requests.last)
        #expect(!after.text.contains(text) && after.text.contains("without humour"))
        #expect(try journal.read().rules.isEmpty)
    }

    @Test func forbiddenLearningRemovesRecallAndPinningButLeavesForgetting() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            let state = try journal.edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.rules["learn"] = .forbidden
                $0.learned = ["Agreement · verify rollback", "Voice: detailed"]
            }
            #expect(ManagerMemory.voice(state).isEmpty)
            #expect(try ManagerMemory.prompt(store: h.store, question: "rollback", now: h.clock.now, fence: UntrustedFence()) == nil)
            for change in [ManagerCommand.pinMemory(0, true), .correctMemory(0, "Instead do this"), .remember("New preference")] {
                await #expect(throws: ManagerIssue.invalid) { try await h.engine.manage(change, revision: state.revision) }
            }
            let after = try await h.engine.manage(.forget(0), revision: state.revision)
            #expect(after.learned == ["Voice: detailed"])
        }
    }

    // Let the manager see test requests that the default session rules normally settle first.
    private func withManagerRules(_ body: (EngineHarness) async throws -> Void) async throws {
        let rules = RuleEngine(policy: Policy(allowCommands: [], escalateCommands: []), home: HostEngine.noHome)
        let h = try EngineHarness(agents: StubPool(), rules: rules)
        defer { h.cleanup() }
        try await body(h)
    }

    @Test(arguments: [true, false])
    func startupHoldsAutomaticTestGrantsUntilEmergencyRecovery(stopped: Bool) async throws {
        try await withManagerRules { h in
            try await h.engine.start(awaitingEmergencyRecovery: true)
            try h.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: h.projectPath + "/.git/HEAD"))
            _ = try await h.admitManagerFixture()
            let id = try await h.start()
            let stub = try #require(h.agents.agent(of: id))
            try ManagerJournal(store: h.store).edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.owners[id] = .assisted
                $0.rules["tests"] = .autonomous
            }
            let session = try #require(await h.sessions().first { $0.id == id })
            let request = Asked.bash("swift test", cwd: h.projectPath)
            await h.engine.approvalArrived(request, session: session)
            let pending = try #require(h.store.pendingDecisions().first)
            #expect(stub.answers(to: request.id).isEmpty)
            #expect(await h.engine.managerTestAuthority(pending) == nil)
            if stopped { _ = try await h.engine.applyTelegramEmergency(.stop) }
            await h.engine.completeEmergencyRecovery()
            await h.engine.dispatchManager()
            if stopped {
                #expect(try h.store.decision(id: pending.id)?.status != .allowed)
                #expect(await h.engine.managerTestAuthority(pending) == nil)
            } else {
                #expect(try h.store.decision(id: pending.id)?.status == .allowed)
                #expect(stub.answers(to: request.id).count == 1)
            }
        }
    }

    @Test(arguments: [ManagerAuthority.autonomous, .notify])
    func routineTestIsSettledOnceWithoutAnUrgentChannel(_ level: ManagerAuthority) async throws {
        try await withManagerRules { h in
            try h.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: h.projectPath + "/.git/HEAD"))
            _ = try await h.admitManagerFixture()
            let id = try await h.start()
            let stub = try #require(h.agents.agent(of: id))
            let notes = Mutex<[String]>([])
            await h.engine.setManagerNotifier { text in notes.withLock { $0.append(text) } }
            let state = try ManagerJournal(store: h.store).edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.owners[id] = .assisted
                $0.rules["tests"] = level
            }
            let session = try #require(await h.sessions().first { $0.id == id })
            #expect(state.control(of: session) == .assisted)
            #expect(await h.engine.inventoryAllows(session.projectPath, state: state, provider: true))
            let request = Asked.bash("swift test", cwd: h.projectPath)
            await h.engine.approvalArrived(request, session: session)
            #expect(try h.store.pendingDecisions().isEmpty)
            let record = try #require(h.store.recentResolved(limit: 1).first)
            #expect(record.status == .allowed && record.decidedBy == .rule("Manager test policy"))
            #expect(ApprovalBroker.answer(for: record, request: request, scope: nil, form: nil, switchMode: nil) == nil)
            if level == .notify {
                #expect(await eventually { notes.withLock { $0 == ["Approved swift test"] } })
            } else {
                #expect(notes.withLock { $0.isEmpty })
            }
            #expect(stub.answers(to: request.id).count == 1)
        }
    }

    @Test func restrictedOrNonStandardTestCommandsAlwaysReachTheOwner() async throws {
        try await withManagerRules { h in
            try h.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: h.projectPath + "/.git/HEAD"))
            _ = try await h.admitManagerFixture()
            let replies = Mutex<[String]>([])
            await h.engine.setManagerUrgent { text in replies.withLock { $0.append(text) } }
            let id = try await h.start()
            try ManagerJournal(store: h.store).edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.owners[id] = .assisted
                $0.rules["tests"] = .autonomous
            }
            for (command, cwd) in [("npm test unit", h.projectPath), ("swift test", h.base.path)] {
                let request = Asked.bash(command, id: UUID().uuidString, cwd: cwd)
                let (answer, row) = try await pendingRequest(h, request: request, session: id)
                #expect(PhoneScope.mayApprove(row))
                #expect(await eventually { replies.withLock { $0.contains { $0.contains(row.id.uuidString) } } })
                let grant = DecisionWish(verdict: .allow, decider: HostEngine.managerTestDecider)
                let refusal = await h.engine.decide(id: row.id, grant)
                #expect(refusal.first == .error(HostEngine.doesNotFitError))
                #expect(try h.store.decision(id: row.id)?.status == .pending)
                _ = await h.engine.handle(.decide(id: row.id, verdict: .deny, message: nil))
                #expect(await answer.value.verdict == .deny)
            }
        }
    }
}

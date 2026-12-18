import Foundation
import MCProtocol
import Testing
@testable import MCHost

struct ManagerStateTests {
    @Test func automaticManagementFollowsEnableAndLeavesOrdinaryOwnerMessagesAlone() async throws {
        let host = try EngineHarness(codexPath: "/fixture/codex", agents: StubPool())
        defer { host.cleanup() }
        let journal = ManagerJournal(store: host.store)
        let id = try await host.start()
        let existing = try #require(try host.session(id))
        let off = try journal.read()
        #expect(off.control(of: existing) == .manual)
        let enabled = try await host.engine.manage(.enable, revision: off.revision)
        #expect(enabled.control(of: existing) == .managed)
        let next = try await host.start(agent: .codex, mode: .plan)
        let created = try #require(try host.session(next))
        let restored = try ManagerJournal(store: host.store).read()
        #expect(restored.control(of: created) == .managed)
        #expect(restored.jobs.isEmpty && restored.inventory == nil && restored.mcpClients == nil)
        #expect(restored.owners.isEmpty)
        #expect(await host.engine.grantedSessionRefusal(id, working: false) != nil)
        let wire = await host.engine.reportingHealth(restored)
        #expect(wire.owners[id] == .managed && wire.owners[next] == .managed)
        let explicit = try await host.engine.manage(.transfer(session: id, to: .managed), revision: restored.revision)
        #expect(await host.engine.grantedSessionRefusal(id, working: false) == nil)
        let client = ClientOutbox(studioApp: true)
        for target in [id, next] {
            _ = await host.engine.handle(.sendText(sessionId: target, text: "Check the logs", clientId: UUID(),
                                                   mentions: nil, queue: nil), client: client)
            #expect(host.agents.agent(of: target)?.calls.sends == ["Check the logs"])
        }
        #expect(try journal.read() == explicit)
        let manual = try await host.engine.manage(.transfer(session: id, to: .manual), revision: journal.read().revision)
        let assisted = try await host.engine.manage(.transfer(session: next, to: .assisted), revision: manual.revision)
        let disabled = try await host.engine.manage(.disable, revision: assisted.revision)
        #expect(disabled.control(of: created) == .manual)
        let reenabled = try await host.engine.manage(.enable, revision: disabled.revision)
        #expect(reenabled.control(of: existing) == .manual)
        #expect(reenabled.control(of: created) == .assisted)
        #expect(try host.store.sessions().count == 2)
    }

    @Test func onlyTheGrantStartRecordsItsBindingAndPauseStillBlocksIt() async throws {
        try await withHarness { host in
            let journal = ManagerJournal(store: host.store)
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            let own = try await host.start()
            let id = try await host.start(mode: .plan)
            let session = try #require(try host.session(id))
            let request = HostEngine.NewSession(projectPath: host.projectPath, prompt: "Check tests", mode: .plan,
                agent: .claude, model: nil, effort: nil, isolation: .sameCheckout, grant: UUID())
            try await host.engine.recordManagerSession(session, request: request)
            let active = try journal.read()
            #expect(active.jobs.isEmpty && active.owners == [id: .managed])
            #expect(await host.engine.grantedSessionRefusal(own, working: false) != nil)
            #expect(await host.engine.grantedSessionRefusal(id, working: false) == nil)
            _ = try await host.engine.manage(.pause, revision: active.revision)
            #expect(await host.engine.grantedSessionRefusal(id, working: false) != nil)
        }
    }

    @Test func legacyHostAndLegacyJournalHaveDistinctDefaults() throws {
        let journal = ManagerJournal(store: try Store(path: ":memory:"))
        let live = SessionInfo(id: "old", name: "test", projectPath: "/sample", status: .idle, lastActivity: .now,
                               task: nil, drive: .structured)
        let old = try journal.edit(expected: nil, event: "fixture", at: .now) {
            $0.mode = .active
            $0.owners = ["legacy": .assisted, "personal": .manual]
        }
        var body = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        body.removeValue(forKey: "automaticSessions")
        body.removeValue(forKey: "managesAllModes")
        let bytes = try JSONSerialization.data(withJSONObject: body)
        let olderStudio = try JSONDecoder().decode(ManagerState.self, from: bytes)
        #expect(olderStudio.managesAllModes == nil)
        #expect(olderStudio.control(of: live) == .manual)
        try journal.store.rawDatabase.execute("UPDATE manager_state SET body=?", [.text(String(decoding: bytes, as: UTF8.self))])
        let recovered = try journal.read()
        #expect(recovered.managesAllModes == true)
        #expect(recovered.control(of: live) == .managed)
        #expect(recovered.owners == ["legacy": .assisted, "personal": .manual])
        #expect(recovered.revision == old.revision)
        #expect(recovered.control(of: live.with(restriction: .untrustedFolder)) == .manual)
        #expect(recovered.control(of: live.with(drive: .terminal)) == .manual)
        var lost = recovered
        var job = ManagerAssignment(project: live.projectPath, objective: "Check", agent: .claude)
        job.worker = live.id
        job.phase = .ownerHold
        lost.jobs = [job]
        #expect(lost.control(of: live) == .manual)
    }

    @Test func directInterruptHoldsAnAssignmentAndInvalidatesItsTestResult() async throws {
        try await withHarness { host in
            let id = try await host.start()
            _ = await host.engine.setStatus(of: id, to: .working)
            let journal = ManagerJournal(store: host.store)
            var job = ManagerAssignment(project: host.projectPath, objective: "Check", agent: .claude)
            job.worker = id
            job.phase = .running
            try journal.edit(expected: nil, event: "fixture", at: .now) {
                $0.mode = .paused
                $0.owners[id] = .managed
                $0.jobs = [job]
            }
            for status in [ToolCall.Status.running, .succeeded] {
                let call = ToolCall(toolUseId: "test", name: "Shell", summary: "swift test", status: status)
                try journal.observeTest(job, checkout: host.projectPath, commit: "head", call: call)
            }
            try #require(try journal.hasTestEvidence(job, checkout: host.projectPath, commit: "head", tool: "test"))
            _ = await host.engine.handle(.interrupt(sessionId: id), client: ClientOutbox(studioApp: true))
            #expect(host.agents.agent(of: id)?.calls.interrupts == 1)
            let held = try journal.read()
            #expect(held.jobs.first?.phase == .ownerHold)
            #expect(try !journal.hasTestEvidence(job, checkout: host.projectPath, commit: "head", tool: "test"))
            let returned = try await host.engine.manage(.transfer(session: id, to: .managed), revision: held.revision)
            #expect(returned.jobs.first?.phase == .ownerHold)
        }
    }

    @Test func widenedWorkerIsHeldWhenInterruptedAndAnUnsavedHoldRefusesControl() async throws {
        try await withHarness { host in
            let id = try await host.start(mode: .acceptEdits)
            let journal = ManagerJournal(store: host.store)
            var job = ManagerAssignment(project: host.projectPath, objective: "Check", agent: .claude)
            job.worker = id
            job.phase = .running
            try journal.edit(expected: nil, event: "fixture", at: .now) {
                $0.mode = .active
                $0.owners[id] = .managed
                $0.jobs = [job]
            }
            let client = ClientOutbox(studioApp: true)
            let command = ClientMessage.interrupt(sessionId: id)
            let db = host.store.rawDatabase
            try db.execute("CREATE TRIGGER reject BEFORE INSERT ON manager_state BEGIN SELECT RAISE(ABORT, 'fixture'); END")
            #expect(await host.engine.handle(command, client: client) == [.error(HostErrorText.storeFailure)])
            #expect(host.agents.agent(of: id)?.calls.interrupts == 0)
            try db.execute("DROP TRIGGER reject")
            _ = await host.engine.handle(command, client: client)
            let held = try journal.read()
            #expect(held.jobs.first?.phase == .ownerHold && held.owners[id] == .assisted)
        }
    }

    @Test func damagedJournalPreservesOrdinaryManagedSessions() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            let id = try await h.start()
            let initial = try journal.edit(expected: nil, event: "fixture", at: .now) {
                $0.mode = .active
                $0.owners[id] = .managed
            }
            try h.store.rawDatabase.execute("UPDATE manager_state SET body='broken'")
            try await h.engine.managerOwnerInput(id)
            let saved = String(decoding: try JSONEncoder().encode(initial), as: UTF8.self)
            try h.store.rawDatabase.execute("UPDATE manager_state SET body=?", [.text(saved)])
            let held = try journal.read()
            #expect(held.owners[id] == .managed)
            #expect(held.revision != initial.revision)
            _ = try journal.edit(expected: held.revision, event: "takeover", at: .now) { _ in }
            #expect(try journal.read().owners[id] == .managed)
        }
    }

    @Test func revisionsBlockOldRequestsAndSurviveRestart() throws {
        let store = try Store(path: ":memory:")
        let journal = ManagerJournal(store: store)
        let old = try journal.read()
        #expect(old.mode == .off)
        let active = try journal.edit(expected: old.revision, event: "enable", at: .now) { $0.mode = .active }
        #expect(try ManagerJournal(store: store).read() == active)
        #expect(throws: ManagerIssue.stale) {
            try journal.edit(expected: old.revision, event: "pause", at: .now) { $0.mode = .paused }
        }
        #expect(try journal.read() == active)
        #expect(throws: ManagerIssue.ineligible) {
            try journal.edit(expected: active.revision, event: "fail", at: .now) { state in
                state.mode = .paused
                throw ManagerIssue.ineligible
            }
        }
        #expect(try journal.read() == active)
    }

    @Test func commandsBindEveryParameter() throws {
        let revision = UUID()
        let transfer = ManagerCommand.transfer(session: "a", to: .managed)
        let statement = PresenceStatement.manager(transfer, revision: revision)
        #expect(statement != .manager(.transfer(session: "b", to: .managed), revision: revision))
        #expect(statement != .manager(transfer, revision: UUID()))
        let command = ClientMessage.manageSupervisor(transfer, revision: revision)
        #expect(try LineCodec.decode(ClientMessage.self, from: LineCodec.encode(command)) == command)
        #expect(!command.isServed(by: []))
        #expect(command.isServed(by: HostFeature.current))
    }

    @Test func ownershipIsRestrictedAndManualWinsOverScheduledWork() throws {
        var state = ManagerState()
        state.mode = .active
        let live = SessionInfo(id: "a", name: "test", projectPath: "/sample", status: .working, lastActivity: .now,
                               task: nil, drive: .structured)
        #expect(state.control(of: live) == .managed)
        try state.transfer(live, to: .managed)
        #expect(state.control(of: live) == .managed)
        let terminal = live.with(drive: .terminal)
        #expect(state.control(of: terminal) == .manual)
        #expect(throws: ManagerIssue.ineligible) { try state.transfer(terminal, to: .managed) }
        var job = ManagerAssignment(project: "/sample", objective: "Task", agent: .claude)
        job.worker = live.id
        job.phase = .running
        state.jobs = [job]
        try state.transfer(live, to: .assisted)
        #expect(state.jobs[0].phase == .ownerHold)
        try state.transfer(live, to: .manual)
        #expect(state.jobs[0].phase == .ownerHold)
    }
}

import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct ReleaseManagerTests {
    @Test func privilegedActionsRequireTheirSpecificPreflight() async throws {
        #expect(throws: ManagerIssue.invalid) {
            try HostEngine.deploymentRevision(.recover, live: "current", recovery: nil)
        }
        try await withHarness { h in
            var state = ManagerState()
            let review = AlfredSessionReview(session: "abc", operation: .resume, binding: "", revision: state.revision)
            let command = ManagerCommand.session(review)
            #expect(command.event == "Requested session action")
            do {
                try await h.engine.applyJournalChange(command, to: &state, sessions: [], projects: [])
                Issue.record("Session control bypassed preflight")
            } catch {
                #expect(error as? ManagerIssue == .invalid)
            }
            let old = HostEngine.TelegramIntent.change(.transfer(session: "abc", to: .managed), state.revision)
            let ticket = try JSONEncoder().encode(old).base64EncodedString()
            #expect(try await h.telegramText(.confirm(ticket)) == ManagerIssue.stale.rawValue)
        }
    }

    @Test func ownerInputCannotRunWhenTheTakeoverReceiptCannotBeSaved() async throws {
        try await withHarness { h in
            let id = try await h.start()
            let stub = try #require(h.agents.agent(of: id))
            try h.store.rawDatabase.execute("DROP TABLE IF EXISTS manager_state")
            try h.store.rawDatabase.execute("CREATE TABLE manager_state (broken INTEGER)")
            try h.store.rawDatabase.execute("DROP TABLE IF EXISTS manager_interventions")
            try h.store.rawDatabase.execute("CREATE TABLE manager_interventions (broken INTEGER)")
            let outgoing = HostEngine.Outgoing(sessionId: id, text: "Check changes", clientId: UUID(), mentions: nil, queue: false)
            let result = await h.engine.sendText(outgoing, client: nil, attachShellContext: false)
            #expect(result.contains(.error(HostErrorText.storeFailure)))
            #expect(stub.calls.sends.isEmpty)
        }
    }

    @Test func ownerControlOfAnUnsupportedWorkerRevertsToManual() async throws {
        try await withHarness { h in
            let session = try h.addSession(agent: .unknown)
            let journal = ManagerJournal(store: h.store)
            try journal.edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.owners[session.id] = .managed
                var job = ManagerAssignment(project: h.projectPath, objective: "Check", agent: .claude)
                job.worker = session.id
                job.phase = .running
                $0.jobs = [job]
            }
            try await h.engine.managerOwnerInput(session.id)
            #expect(try journal.read().owners[session.id] == .manual)
            #expect(try journal.read().jobs.first?.phase == .ownerHold)
        }
    }

    @Test func anEscalatedToolCannotBeSettledByTheManagerTestRule() async throws {
        try await withHarness { h in
            let request = Asked.tool("Bash", ["command": "swift test"], cwd: h.projectPath, escalate: true)
            let (answer, row) = try await pendingRequest(h, request: request)
            defer { answer.cancel() }
            let wish = DecisionWish(verdict: .allow, decider: HostEngine.managerTestDecider)
            if case .refused(let why) = HostEngine.settlement(of: row, for: request, wish) {
                #expect(why == HostEngine.doesNotFitError)
            } else {
                Issue.record("The escalated tool was not refused")
            }
            _ = await h.engine.interruptSession(row.sessionId)
        }
    }

    @Test func aReviewerCanBePutOnHoldThroughTelegram() async throws {
        try await withHarness { h in
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let id = try await h.start()
            let journal = ManagerJournal(store: h.store)
            try journal.edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.owners[id] = .managed
                var job = ManagerAssignment(project: h.projectPath, objective: "Review", agent: .claude)
                job.reviewer = id
                job.phase = .review
                $0.jobs = [job]
            }
            _ = await h.engine.setStatus(of: id, to: .working)
            let interrupt = try await h.telegramCard("/interrupt \(id)", showing: [id, "Assignment stays on hold"])
            #expect(try await h.telegramText(interrupt) == "Interrupt requested.")
            #expect(try journal.read().jobs.first?.phase == .ownerHold)
        }
    }

    @Test func expiredSessionChoicesAreDroppedBeforeOrdinaryChat() async throws {
        try await withService { service in
            let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
            defer { host.cleanup() }
            let active = try await host.engine.manage(.enable, revision: ManagerState().revision)
            await host.engine.setManagerNotifier { _ in }
            _ = try host.addSession(id: "expired-choice")
            await host.engine.rememberSession("expired-choice", state: active)
            #expect(await host.engine.sessionQuestion?.ids == ["expired-choice"])
            host.clock.advance(by: 301)
            service.http.enqueue(.reply(Responses.text("OK")))
            try await host.telegramDeferred("What do you suggest?")
            await service.service.waitForRuns()
            let request = try #require(service.http.requests.first?.text)
            #expect(!request.isEmpty)
            #expect(await host.engine.sessionQuestion == nil)
        }
    }

    @Test func missingFeedAndMissingCaskAreDistinctFromARunningUpdate() async throws {
        #expect(HostEngine.updateNote(.running, cask: true) == "in progress")
        #expect(await !CaskSafety.isRunning("invalid.test." + UUID().uuidString))
        try await withService { panel in
            try panel.store.rawDatabase.execute("DROP TABLE supervisor_suggestions")
            #expect(await panel.service.updatePreview(.casks, only: nil, allPages: true) == nil)
        }
    }
}

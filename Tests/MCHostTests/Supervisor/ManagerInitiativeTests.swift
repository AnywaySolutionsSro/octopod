import Foundation
import MCCore
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

/// The host and the supervisor share the same in-memory store, including across
/// a host restart. Git, drivers, credentials and provider calls are all fakes.
private struct InitiativeFixture {
    let host: EngineHarness
    let supervisor: SupervisorService
    let engine: HostEngine
    let timeline = DriveScripts.timeline()
    var journal: ManagerJournal { ManagerJournal(store: host.store) }
    var ledger: SupervisorStore { SupervisorStore(store: host.store) }
    var project: String { host.projectPath }

    init(keys: any APIKeyProvider = FakeKeys(), http: FakeHTTP = FakeHTTP()) async throws {
        let h = try EngineHarness(agents: StubPool())
        host = h
        supervisor = SupervisorService(
            store: h.store, keys: keys, budget: SupervisorBudgetConfig(billingDay: 1),
            projects: { [ProjectInfo(name: "demo", path: h.projectPath, hasGit: true)] },
            timeline: { _ in [] }, runner: SupervisorFakeGit(), git: .fake, http: http,
            clock: { h.clock.now }, calendar: TestCalendar.utc, log: { _ in }, home: h.base.path)
        engine = Self.makeEngine(h, supervisor, timeline)
        try h.makeFolder("projects/demo/.git/objects")
        try Data().write(to: h.base.appendingPathComponent("projects/demo/.git/HEAD"))
        _ = try await h.admitManagerFixture()
        try edit { $0.mode = .active }
    }

    static func makeEngine(_ h: EngineHarness, _ service: SupervisorService, _ timeline: TimelineService) -> HostEngine {
        let branch = Mutex("")
        let runner = FakeGit { args in
            let command = FakeGit.command(args)
            let candidate = String(repeating: "b", count: 40)
            if command == GitCommands.head {
                return FakeGit.ok(GitPreflight.directory(args) == h.projectPath ? String(repeating: "a", count: 40) : candidate)
            }
            if command.starts(with: ["worktree", "add", "-b"]), command.count == 6 {
                branch.withLock { $0 = command[3] }
                return FakeGit.ok("")
            }
            if command == (try GitHardening.shaped(GitCommands.status)) {
                return FakeGit.ok("# branch.oid \(candidate)\0# branch.head \(branch.withLock { $0 })\0")
            }
            throw GitToolError.refused("Unexpected fixture command")
        }
        let git = GitService(hostRoot: h.paths.root, tools: .fake, reader: runner, writer: runner)
        let runtime = ScriptedRuntime.runtime(scripts: DriveScripts.idle, clock: { Date() }, drivers: h.agents.drivers)
        return HostEngine(
            store: h.store, rules: RuleEngine(home: HostEngine.noHome),
            tmux: TmuxController(runner: h.runner, tmux: URL(fileURLWithPath: h.config.tmuxPath), server: "mc-fake"),
            notifier: nil, paths: h.paths, config: h.config, clock: { h.clock.now }, timeline: timeline,
            supervisor: service, gitTools: .none, hookProcesses: FakeHookProcesses(), git: git, review: ChangeReview.none,
            runtime: runtime.0, agentEnvironment: { ["HOME": h.base.path] }, orphanProbe: DriveScripts.probe)
    }

    func edit(_ body: (inout ManagerState) -> Void) throws {
        try journal.edit(expected: nil, event: "Fixture", at: host.clock.now, body)
    }

    func replaceAndReadmitCheckout() async throws {
        let folder = host.base.appendingPathComponent("projects/demo/.git")
        try FileManager.default.moveItem(at: folder, to: host.base.appendingPathComponent("prior"))
        try host.makeFolder("projects/demo/.git/objects")
        try Data().write(to: folder.appendingPathComponent("HEAD"))
        _ = try await host.admitManagerFixture()
    }

    @discardableResult
    func insert(_ title: String = "Check parser", prompt: String? = "Test missing delimiters", project: String? = nil,
                kind: SupervisorIdea.Kind = .idea, business: Bool = false, status: SupervisorIdea.Status = .new) throws -> UUID {
        let idea = SupervisorIdea(id: UUID(), projectPath: project ?? self.project, kind: kind, title: title,
            rationale: "Untrusted rationale", proposedPrompt: prompt, businessLogic: business, status: status,
            createdAt: host.clock.now)
        let run = SupervisorStore.Run(id: UUID(), projectPath: idea.projectPath, kind: .ideas,
                                      origin: .onDemand, startedAt: host.clock.now)
        try ledger.begin(run)
        try ledger.insert(idea, runId: run.id)
        try ledger.finish(run.id, status: "ok", error: nil, at: host.clock.now)
        host.clock.advance(by: 1)
        return idea.id
    }
}

@Suite(.timeLimit(.minutes(1))) struct ManagerInitiativeTests {
    private func refusedAsStale(_ reply: TelegramReply) -> Bool {
        guard case .text(let reason) = reply else { return false }
        return reason == ManagerIssue.stale.rawValue
    }

    @Test func aConfirmedIdeaCannotReturnThroughAnotherRoute() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.edit { $0.rules["initiative"] = .forbidden }
        let id = try f.insert()
        let command = TelegramCommand.chat("/idea \(id) claude")
        guard case .preview(_, let token) = await f.engine.handleTelegram(command) else {
            Issue.record("Missing preview")
            return
        }
        _ = await f.engine.handleTelegram(.confirm(token))
        try #require(await eventually { (try? f.journal.read().jobs.first?.phase) == .running })
        let job = try #require(try f.journal.read().jobs.first)
        let worker = try #require(job.worker)
        #expect(job.initiative == nil)
        #expect(try f.ledger.idea(id: id)?.started?.sessionId == worker)
        #expect(try f.journal.read().claimedIdeas == [id])
        #expect(await f.engine.initiativeCurrent(job.id))
        #expect(await f.supervisor.ownerSuggestion(id, project: f.project, worker: "other-worker") == nil)
        _ = await f.engine.setStatus(of: worker, to: .idle)
        try f.edit { $0.jobs[0].phase = .cancelled; $0.rules.removeAll() }
        let restarted = InitiativeFixture.makeEngine(f.host, f.supervisor, DriveScripts.timeline())
        await restarted.dispatchManager()
        #expect(try f.journal.read().jobs.count == 1)
        #expect(refusedAsStale(await restarted.handleTelegram(command)))
        let direct = ClientMessage.startSession(projectPath: f.project, prompt: "Check parser",
            origin: StartOrigin(messageId: nil, ideaId: id))
        #expect(await restarted.handle(direct) == [.error(SupervisorService.alreadyStarted)])
    }

    @Test func aScheduledIdeaCannotAlsoLaunchFromItsCard() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let id = try f.insert()
        await f.engine.dispatchManager()
        let command = TelegramCommand.chat("/idea \(id) claude")
        let direct = ClientMessage.startSession(projectPath: f.project, prompt: "Check parser",
            origin: StartOrigin(messageId: nil, ideaId: id))
        #expect(refusedAsStale(await f.engine.handleTelegram(command)))
        #expect(await f.engine.handle(direct) == [.error(SupervisorService.alreadyStarted)])
        await f.engine.dispatchManager()
        let job = try #require(try f.journal.read().jobs.first)
        try #require(job.phase == .running)
        #expect(try f.ledger.idea(id: id)?.started?.sessionId == job.worker)
        #expect(await f.engine.handle(direct) == [.error(SupervisorService.alreadyStarted)])
        #expect(try f.host.store.sessions().count == 1)
    }

    @Test func dismissedIdeaInvalidatesItsTelegramPreview() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let id = try f.insert()
        guard case .preview(_, let token) = await f.engine.handleTelegram(.chat("/idea \(id) claude")) else {
            Issue.record("Missing preview")
            return
        }
        try f.ledger.setStatus(.dismissed, of: id, reason: nil, at: f.host.clock.now)
        #expect(refusedAsStale(await f.engine.handleTelegram(.confirm(token))))
        #expect(try f.journal.read().jobs.isEmpty)
    }

    @Test func ownerPreviewMustStillMatchWhenItIsQueuedAndDelivered() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let id = try f.insert()
        let state = try f.journal.read()
        let objective = "Check parser\nUntrusted rationale"
        let command = ManagerCommand.assignIdea(id: id, project: f.project, objective: objective, agent: .claude)
        await #expect(throws: ManagerIssue.stale) {
            try await f.engine.manage(.assignIdea(id: id, project: f.project, objective: "Altered", agent: .claude),
                                      revision: state.revision)
        }
        try f.edit { $0.inventory?.resources[0].providerSince = nil }
        let legacy = try f.journal.read()
        await f.engine.dispatchManager()
        #expect(try f.journal.read() == legacy)
        await #expect(throws: ManagerIssue.stale) { try await f.engine.manage(command, revision: legacy.revision) }
        _ = try await f.host.admitManagerFixture()
        await f.engine.dispatchManager()
        #expect(try f.journal.read().jobs.isEmpty)

        // The owner can explicitly review a business question using the displayed
        // title and detail. Automatic selection never has that authority.
        let currentID = try f.insert(prompt: nil, kind: .question, business: true)
        let current = ManagerCommand.assignIdea(id: currentID, project: f.project, objective: objective, agent: .claude)
        await f.engine.holdInitiativeDispatch()
        let queued = try await f.engine.manage(current, revision: f.journal.read().revision)
        let job = try #require(queued.jobs.last)
        #expect(job.ownerIdea == currentID && job.initiative == nil)
        try f.ledger.setStatus(.dismissed, of: currentID, reason: nil, at: f.host.clock.now)
        #expect(await !f.engine.initiativeCurrent(job.id))
    }

    @Test func proposalReceiptsAndManagerClaimsExcludeEachOtherAtomically() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let id = try f.insert()
        let idea = try #require(try f.ledger.idea(id: id))
        let direct = try f.host.addSession(status: .idle)
        let state = try f.journal.read()
        try f.journal.reserveIdea(id, for: nil, session: direct, at: f.host.clock.now)
        #expect(throws: ManagerIssue.stale) {
            try f.journal.edit(expected: state.revision, event: "Conflicting claim", at: f.host.clock.now, claiming: idea) {
                $0.jobs.append(ManagerAssignment(project: f.project, objective: "Should roll back", agent: .claude))
            }
        }
        #expect(try f.journal.read() == state)
        let managed = try f.insert("Second idea")
        await f.engine.proposeInitiative()
        let queued = try f.journal.read()
        let job = try #require(queued.jobs.first)
        #expect(job.initiative == managed)
        #expect(throws: ManagerIssue.stale) {
            try f.journal.reserveIdea(managed, for: nil, session: direct, at: f.host.clock.now)
        }
        #expect(throws: ManagerIssue.stale) {
            try f.journal.reserveIdea(managed, for: job.id, session: direct, at: f.host.clock.now)
        }
        await #expect(throws: ManagerIssue.stale) {
            try await f.engine.manage(.assignIdea(id: managed, project: f.project,
                objective: "Second idea\nUntrusted rationale", agent: .claude), revision: queued.revision)
        }
        #expect(try f.journal.read() == queued)
    }

    @Test func directThreadStartsAlsoReserveTheCarriedIdeaBeforeDelivery() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let id = try f.insert()
        let message = UUID()
        try f.ledger.insert(ProposalStartTests.proposal(message, path: f.project, idea: id), runId: nil)
        let direct = ClientMessage.startSession(projectPath: f.project, prompt: "Check parser",
            origin: StartOrigin(messageId: message, ideaId: nil))
        let replies = await f.engine.handle(direct)
        guard case .sessionStarted(let worker, _)? = replies.first else {
            Issue.record("Direct suggestion did not start")
            return
        }
        #expect(try f.ledger.idea(id: id)?.started?.sessionId == worker)
        _ = await f.engine.setStatus(of: worker, to: .idle)
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
    }

    @Test func aReadmittedCheckoutCannotInheritThePreviousCheckoutsSuggestion() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert()
        try await f.replaceAndReadmitCheckout()
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
        let new = try f.insert("Fresh idea")
        _ = try await f.host.admitManagerFixture()
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.map(\.initiative) == [new])
    }

    @Test func aDelayedResponseCannotDelegateAcrossCheckoutReplacement() async throws {
        let http = FakeHTTP([.reply(Responses.ideas([Responses.idea("Earlier checkout")]))], hold: true)
        let f = try await InitiativeFixture(http: http)
        defer { http.release(10); f.host.cleanup() }
        #expect(await f.supervisor.handle(.requestIdeas(projectPath: f.project), client: nil) == [])
        try #require(await eventually { http.held == 1 })
        f.host.clock.advance(by: 1)
        try await f.replaceAndReadmitCheckout()
        let current = try f.journal.read()
        let since = try #require(current.inventory?.resources.first?.providerSince)
        f.host.clock.advance(by: 1)
        http.release()
        await f.supervisor.waitForRuns()
        let delayed = try #require(try f.ledger.openIdeas(projectPath: f.project).first)
        #expect(delayed.createdAt > since)
        await f.engine.dispatchManager()
        await f.engine.dispatchManager()
        #expect(try f.journal.read() == current)
        #expect(try f.host.store.sessions().isEmpty)

        let owner = ManagerCommand.assignIdea(id: delayed.id, project: f.project,
            objective: delayed.title + "\n" + delayed.rationale, agent: .claude)
        try #require(await f.supervisor.ownerSuggestion(delayed.id, project: f.project,
                        objective: delayed.title + "\n" + delayed.rationale) == delayed)
        await #expect(throws: ManagerIssue.stale) { try await f.engine.manage(owner, revision: current.revision) }
        #expect(try f.journal.read() == current)

        http.enqueue(.reply(Responses.ideas([Responses.idea("Fresh idea")])))
        http.release()
        #expect(await f.supervisor.handle(.requestIdeas(projectPath: f.project), client: nil) == [])
        await f.supervisor.waitForRuns()
        let fresh = try #require(try f.ledger.openIdeas(projectPath: f.project).first { $0.title == "Fresh idea" })
        await f.engine.dispatchManager()
        #expect(try f.journal.read().jobs.map(\.initiative) == [fresh.id])
    }

    @Test func aMissingSourceRunCannotAuthorizeASuggestion() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert()
        try f.host.store.rawDatabase.execute("UPDATE supervisor_ideas SET run_id = 'missing'")
        await f.engine.dispatchManager()
        #expect(try f.journal.read().jobs.isEmpty)
        try f.insert("Current checkout")
        try f.host.store.rawDatabase.execute("UPDATE supervisor_runs SET project_path = 'another checkout'")
        await f.engine.dispatchManager()
        #expect(try f.journal.read().jobs.isEmpty)
    }

    @Test func onlyCompletedUnreferencedInitiativesCanMakeRoomForAnother() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let id = try f.insert()
        try f.edit { state in
            state.jobs = (0..<32).map { index in
                var job = ManagerAssignment(project: f.project, objective: "Completed task \(index)", agent: .claude)
                job.phase = .complete
                if index > 0 { job.initiative = UUID() }
                return job
            }
            state.jobs[1].phase = .cancelled
            state.jobs[4].prerequisites = [state.jobs[2].id]
        }
        let prior = try f.journal.read()
        await f.engine.dispatchManager()
        let jobs = try f.journal.read().jobs
        #expect(jobs.count == 32)
        #expect(Array(jobs.dropLast()) == prior.jobs.filter { $0.id != prior.jobs[3].id })
        #expect(jobs.last?.initiative == id)
    }

    @Test func backgroundWorkAndUpdatesDelayInitiative() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert()
        try f.host.addSession(status: .unknown)
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
        try f.host.addSession(status: .idle)
        await f.engine.initiativeActivityFixture(background: true)
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
        await f.engine.initiativeActivityFixture(background: false, updates: true)
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
        await f.engine.initiativeActivityFixture(background: false)
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.count == 1)
    }

    @Test func onlyActionableVisibleDevelopmentSuggestionsReachTheQueue() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert("Unrelated", project: f.project + "-other")
        try f.insert("Product decision", business: true)
        try f.insert("Opinion", kind: .opinion)
        try f.insert("Question", kind: .question)
        try f.insert("Already discussed", status: .discussing)
        try f.insert("No prompt", prompt: nil)
        let started = try f.insert("Already started")
        try f.ledger.recordStart(started, kind: .idea, projectPath: f.project, sessionId: "owner", at: f.host.clock.now)
        for text in ["  ", "/settings", "Read @../another", "hidden\u{202E}", "password=secret", "token: sample"] {
            try f.insert(text)
            try f.insert("Unsafe prompt", prompt: text)
        }
        try f.insert("Too many bytes", prompt: String(repeating: "é", count: 1501))
        let allowed = try f.insert(kind: .recommendation)
        let notices = SupervisorLogs()
        await f.engine.setManagerNotifier { notice in notices.withLock { $0.append(notice) } }
        try f.edit { $0.rules["initiative|" + f.project] = .notify }
        await f.engine.dispatchManager()
        let state = try f.journal.read()
        #expect(state.jobs.map(\.initiative) == [allowed])
        #expect(state.claimedIdeas == [allowed])
        let job = try #require(state.jobs.first)
        #expect(job.objective.hasSuffix("Check parser\nTest missing delimiters"))
        #expect(!job.objective.contains("Untrusted rationale"))
        #expect(job.agent == .claude && job.phase == .queued && job.project == f.project)
        #expect(notices.withLock { $0 } == ["Queued a local check for Check parser"])
        #expect(try f.host.store.sessions().isEmpty)
    }

    @Test func sessionActivityAndOwnerQueueTakePrecedence() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert()
        for status in [SessionStatus.working, .waitingOnMe] {
            try f.host.addSession(status: status)
            await f.engine.proposeInitiative()
            #expect(try f.journal.read().jobs.isEmpty)
        }
        try f.host.addSession(status: .idle)
        let owner = ManagerAssignment(project: f.project, objective: "Owner task", agent: .codex)
        for phase in [ManagerAssignment.Phase.queued, .running, .dispatching, .review] {
            try f.edit { $0.jobs = [owner]; $0.jobs[0].phase = phase }
            let prior = try f.journal.read()
            await f.engine.proposeInitiative()
            #expect(try f.journal.read() == prior)
        }
        try f.edit { $0.jobs = [owner]; $0.jobs[0].phase = .complete }
        await f.engine.proposeInitiative()
        let job = try #require(try f.journal.read().jobs.last)
        #expect(job.initiative != nil)
        #expect(await f.engine.initiativeCurrent(job.id))
        #expect(await f.engine.initiativeCurrent(owner.id))
        #expect(await f.engine.initiativeCurrent(nil))
        #expect(await !f.engine.initiativeCurrent(UUID()))
        try f.host.addSession(status: .working)
        #expect(await !f.engine.initiativeCurrent(job.id))
        try f.host.addSession(status: .idle)
        try f.edit { $0.jobs[0].phase = .queued }
        #expect(await !f.engine.initiativeCurrent(job.id))
        #expect(await f.engine.initiativeCurrent(owner.id))
    }

    @Test func freshActivityAndRevocationDuringBudgetChecksWin() async throws {
        let keys = SuspendingKeys()
        defer { keys.release() }
        let f = try await InitiativeFixture(keys: keys)
        defer { f.host.cleanup() }
        try f.insert()
        let proposal = Task { await f.engine.proposeInitiative() }
        try #require(await eventually { keys.calls > 0 })
        try f.host.addSession(status: .working)
        keys.release()
        await proposal.value
        #expect(try f.journal.read().jobs.isEmpty)

        try f.host.addSession(status: .idle)
        await f.engine.proposeInitiative()
        let job = try #require(try f.journal.read().jobs.first)
        let before = keys.calls
        keys.hold()
        let launch = Task { await f.engine.initiativeCurrent(job.id) }
        try #require(await eventually { keys.calls > before })
        try f.edit { $0.rules["initiative"] = .forbidden }
        keys.release()
        #expect(await !launch.value)
    }

    @Test func ownerActivityDuringLaunchPreventsTheWorkerFromStarting() async throws {
        let keys = SuspendingKeys()
        keys.release()
        defer { keys.release() }
        let f = try await InitiativeFixture(keys: keys)
        defer { f.host.cleanup() }
        try f.insert()
        await f.engine.dispatchManager()
        let before = keys.calls
        keys.hold()
        let dispatch = Task { await f.engine.dispatchManager() }
        try #require(await eventually { keys.calls > before })
        let job = try #require(try f.journal.read().jobs.first)
        try #require(job.phase == .dispatching)
        let worker = try #require(job.worker)
        try f.host.addSession(status: .waitingOnMe)
        keys.release()
        await dispatch.value
        #expect(f.host.agents.agent(of: worker) == nil)
        #expect(try f.journal.read().jobs.first?.phase == .blocked)
        #expect(try f.host.store.sessions().map(\.id) == ["s-1"])
    }

    @Test func policyAndAdmissionAreRequiredThroughHandoff() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert()
        for name in ["initiative", "delegate"] {
            for level in [ManagerAuthority.ask, .forbidden] {
                try f.edit { $0.rules = [name + "|" + f.project: level] }
                await f.engine.proposeInitiative()
                #expect(try f.journal.read().jobs.isEmpty)
            }
            try f.edit { $0.rules = [name: .forbidden, name + "|" + f.project: .autonomous] }
            await f.engine.proposeInitiative()
            #expect(try f.journal.read().jobs.isEmpty)
        }
        try f.edit { $0.rules = [:]; $0.inventory?.resources[0].provider = false }
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
        try f.edit { $0.inventory?.resources[0].provider = true }
        await f.engine.proposeInitiative()
        let job = try #require(try f.journal.read().jobs.first)
        #expect(await f.engine.initiativeCurrent(job.id))
        for name in ["initiative", "delegate"] {
            try f.edit { $0.rules = [name: .ask] }
            #expect(await !f.engine.initiativeCurrent(job.id))
        }
        try f.edit { $0.rules = [:]; $0.mode = .paused }
        #expect(await !f.engine.initiativeCurrent(job.id))
        try f.edit { $0.mode = .active; $0.inventory?.resources[0].provider = false }
        #expect(await !f.engine.initiativeCurrent(job.id))
        try f.edit { $0.inventory?.resources[0].provider = true }
        let folder = f.host.base.appendingPathComponent("projects/demo/.git")
        try FileManager.default.moveItem(at: folder, to: f.host.base.appendingPathComponent("prior"))
        try f.host.makeFolder("projects/demo/.git/objects")
        try Data().write(to: folder.appendingPathComponent("HEAD"))
        #expect(await !f.engine.initiativeCurrent(job.id))
        try f.edit { $0.jobs = []; $0.claimedIdeas = nil }
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
    }

    @Test func staleHiddenAndReplacedIdeasCannotStart() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let idea = try f.insert()
        await f.engine.proposeInitiative()
        let job = try #require(try f.journal.read().jobs.first)
        let id = Suggestion.id(kind: .idea, subject: idea.uuidString)
        #expect(await f.supervisor.handle(.snoozeSuggestion(id: id, days: 1), client: nil) == [])
        #expect(await !f.engine.initiativeCurrent(job.id))
        f.host.clock.advance(by: 86_401)
        #expect(await f.engine.initiativeCurrent(job.id))
        for status in [SupervisorIdea.Status.dismissed, .accepted, .discussing] {
            try f.ledger.setStatus(status, of: idea, reason: nil, at: f.host.clock.now)
            #expect(await !f.engine.initiativeCurrent(job.id))
        }
        try f.ledger.setStatus(.new, of: idea, reason: nil, at: f.host.clock.now)
        for replacement in ["kind = 'opinion'", "kind = 'question'", "business_logic = 1", "project_path = 'different'", "run_id = 'missing'",
                            "title = 'New title'", "proposed_prompt = 'New prompt'", "proposed_prompt = NULL"] {
            try f.host.store.rawDatabase.execute("SAVEPOINT prior")
            try f.host.store.rawDatabase.execute("UPDATE supervisor_ideas SET " + replacement)
            #expect(await !f.engine.initiativeCurrent(job.id), "Unexpectedly accepted \(replacement)")
            try f.host.store.rawDatabase.execute("ROLLBACK TO prior")
            try f.host.store.rawDatabase.execute("RELEASE prior")
        }
        #expect(await f.engine.initiativeCurrent(job.id))
        try f.ledger.recordStart(idea, kind: .idea, projectPath: f.project, sessionId: "owner", at: f.host.clock.now)
        #expect(await !f.engine.initiativeCurrent(job.id))
    }

    @Test func disabledSchedulingAndBudgetStopTheHandoff() async throws {
        let keys = FakeKeys(nil)
        let f = try await InitiativeFixture(keys: keys)
        defer { f.host.cleanup() }
        try f.insert()
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().jobs.isEmpty)
        keys.set(testKey)
        await f.engine.proposeInitiative()
        let job = try #require(try f.journal.read().jobs.first)
        for budget in [SupervisorBudgetConfig(billingDay: 1, enabled: false),
                       SupervisorBudgetConfig(billingDay: 1, scheduledIdeas: false)] {
            await f.supervisor.reconfigure(budget: budget)
            #expect(await !f.engine.initiativeCurrent(job.id))
        }
        await f.supervisor.reconfigure(budget: SupervisorBudgetConfig(billingDay: 1))
        #expect(await f.engine.initiativeCurrent(job.id))
        try f.host.store.rawDatabase.execute(
            "INSERT INTO supervisor_runs (id, project_path, kind, origin, model, started_at, status, charged_usd) VALUES (?, ?, 'summary', 'onDemand', 'm', ?, 'ok', 160)",
            [.text(UUID().uuidString), .text(f.project), .real(f.host.clock.now.timeIntervalSince1970)])
        #expect(await !f.engine.initiativeCurrent(job.id))
        await f.engine.dispatchManager()
        #expect(try f.journal.read().jobs.first?.phase == .blocked)
        #expect(try f.host.store.sessions().isEmpty)
    }

    @Test func claimsAreAtomicBoundedAndSurviveRestart() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let claimed = (0..<256).map { _ in UUID() }
        try f.edit { $0.claimedIdeas = claimed }
        let first = try f.insert()
        let second = try f.insert("Test invalid characters")
        try f.host.breakTable("manager_activity")
        await f.engine.proposeInitiative()
        #expect(try f.journal.read().claimedIdeas == claimed)
        #expect(try f.journal.read().jobs.isEmpty)
        try f.host.store.rawDatabase.execute("DROP TRIGGER fail_manager_activity")
        await f.engine.proposeInitiative()
        await f.engine.proposeInitiative()
        let state = try f.journal.read()
        #expect(state.jobs.map(\.initiative) == [first])
        #expect(state.claimedIdeas == Array(claimed.dropFirst()) + [first])
        try f.edit { $0.jobs[0].phase = .cancelled }
        let resumed = InitiativeFixture.makeEngine(f.host, f.supervisor, DriveScripts.timeline())
        await resumed.dispatchManager()
        #expect(try f.journal.read().jobs.map(\.initiative) == [first, second])
        try f.edit { $0.jobs[1].phase = .complete }
        await resumed.dispatchManager()
        #expect(try f.journal.read().jobs.map(\.initiative) == [first, second])
    }

    @Test func suggestionsNeverEvictOwnerHistoryOrReplaceHeldWork() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert()
        try f.edit { state in
            state.jobs = (0..<32).map { index in
                var job = ManagerAssignment(project: f.project, objective: "Owner task \(index)", agent: .claude)
                job.phase = .complete
                return job
            }
        }
        let full = try f.journal.read()
        await f.engine.dispatchManager()
        #expect(try f.journal.read() == full)
        try f.edit { $0.jobs.removeLast() }
        await f.engine.dispatchManager()
        let first = try #require(try f.journal.read().jobs.last)
        #expect(first.initiative != nil)
        try f.insert("Another suggestion")
        for phase in [ManagerAssignment.Phase.ownerHold, .blocked] {
            try f.edit { state in
                var held = first
                held.phase = phase
                state.jobs = [held]
            }
            let before = try f.journal.read()
            await f.engine.dispatchManager()
            #expect(try f.journal.read() == before)
            #expect(await !f.engine.initiativeCurrent(first.id))
        }
    }

    @Test(arguments: [false, true])
    func workerAndReviewRequireACurrentIdeaBeforeCorrections(withdrawn: Bool) async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        let idea = try f.insert()
        await f.engine.dispatchManager()
        await f.engine.dispatchManager()
        let job = try #require(try f.journal.read().jobs.first)
        try #require(job.phase == .running)
        let worker = try #require(job.worker)
        let agent = try #require(f.host.agents.agent(of: worker))
        #expect(agent.calls.sends.count == 1)
        #expect(agent.calls.sends.first?.hasSuffix(job.objective) == true)
        let checkout = try #require(try f.host.store.launchRecord(sessionId: worker)?.workingDirectory)
        try #require(checkout.hasPrefix(f.host.base.path + "/") && checkout != f.project)
        _ = await f.engine.setStatus(of: worker, to: .idle)
        await f.engine.dispatchManager()
        let review = try #require(try f.journal.read().jobs.first)
        try #require(review.phase == .review, "Review could not start. \(review.reason ?? "No reason recorded")")
        let reviewer = try #require(review.reviewer)
        #expect(worker != reviewer)
        try f.edit { $0.rules["review"] = .ask }
        #expect(await !f.engine.initiativeCurrent(job.id))
        try f.edit { $0.jobs[0].approvedReview = true }
        #expect(await f.engine.initiativeCurrent(job.id))
        try f.edit { $0.rules["review"] = .forbidden }
        #expect(await !f.engine.initiativeCurrent(job.id))
        try f.edit { $0.rules["review"] = .autonomous }
        if withdrawn { try f.ledger.setStatus(.dismissed, of: idea, reason: nil, at: f.host.clock.now) }
        let finding = "Missing delimiters still crash the parser."
        await f.timeline.seed(sessionId: reviewer, history: [
            TimelineItem(id: "finding", at: f.host.clock.now, kind: .assistantText(text: finding))
        ])
        _ = await f.engine.setStatus(of: reviewer, to: .idle)
        await f.engine.dispatchManager()
        let result = try #require(try f.journal.read().jobs.first)
        #expect(result.phase == (withdrawn ? .blocked : .running))
        #expect(result.attempt == (withdrawn ? 0 : 1))
        #expect(agent.calls.sends.count == (withdrawn ? 1 : 2))
        #expect(agent.calls.sends.last?.contains(finding) == !withdrawn)
    }

    @Test func aQueuedSuggestionWaitsBeforePlanningAndYieldsToTheOwner() async throws {
        let f = try await InitiativeFixture()
        defer { f.host.cleanup() }
        try f.insert()
        await f.engine.dispatchManager()
        let suggestion = try #require(try f.journal.read().jobs.first)
        for status in [SessionStatus.working, .waitingOnMe] {
            try f.host.addSession(status: status)
            await f.engine.dispatchManager()
            #expect(try f.journal.read().jobs == [suggestion])
            #expect(try BoardStore(store: f.host.store).board().isEmpty)
            #expect(try f.host.store.sessions().map(\.id) == ["s-1"])
        }
        try f.host.addSession(status: .done)
        let owner = ManagerAssignment(project: f.project, objective: "Check owner task", agent: .claude)
        try f.edit { $0.jobs.append(owner) }
        await f.engine.dispatchManager()
        let jobs = try f.journal.read().jobs
        #expect(jobs.first == suggestion)
        #expect(jobs.last?.id == owner.id && jobs.last?.phase == .running)
        #expect(try BoardStore(store: f.host.store).board().map(\.id) == [owner.id])
        let worker = try #require(jobs.last?.worker)
        #expect(f.host.agents.agent(of: worker)?.calls.sends.first?.hasSuffix(owner.objective) == true)
    }
}

private extension HostEngine {
    func holdInitiativeDispatch() { managerRunning = true }

    func initiativeActivityFixture(background: Bool, updates: Bool = false) {
        backgroundTasks["s-1"] = background ? [BackgroundTaskInfo(id: "task", kind: .shell, summary: "Check")] : []
        managerBatch = updates ? UUID() : nil
    }
}

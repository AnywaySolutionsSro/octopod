import CryptoKit
import Foundation
import MCProtocol
import Testing
@testable import MCHost

extension EngineHarness {
    func admitManagerFixture() async throws -> ManagerState {
        let current = try ManagerJournal(store: store).read()
        let scan = try await engine.manage(.inventory(.scanFolder(projectPath)), revision: current.revision)
        let item = try #require(scan.inventory?.resources.first { $0.path == projectPath })
        return try await engine.manage(.inventory(.admit(item.id, provider: true)), revision: scan.revision)
    }
}

@Suite(.timeLimit(.minutes(2))) struct ManagerExecutionTests {
    @Test(.realProcesses) func listDependenciesWaitForReviewAndFailClosedOnCancellation() async throws {
        try await withHarness(realGit: true) { h in
            _ = try HostEngineReviewTests.repository(h)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let active = try await h.admitManagerFixture()
            let journal = ManagerJournal(store: h.store)
            for bad in ["after=1 Task", "after=2 Task", "after=0 Task", "after=1,1 Task", "after=1, Task", "after=1"] {
                if case .preview = await h.engine.handleTelegram(.chat("/list\ndemo claude " + bad)) {
                    Issue.record("Invalid dependency accepted")
                }
            }
            #expect(try journal.read() == active)
            let list = "/list\ndemo claude Evaluate change\ndemo codex after=1 Update docs\ndemo claude after=1,2 Final checks"
            guard case .preview(let label, let ticket) = await h.engine.handleTelegram(.chat(list)) else {
                Issue.record("Expected dependency preview")
                return
            }
            #expect(label.contains("after 1,2"))
            _ = await h.engine.handleTelegram(.confirm(ticket))
            #expect(await eventually { (try? journal.read().jobs.first?.phase) == .running })
            let jobs = try journal.read().jobs
            let first = try #require(jobs.first)
            #expect(jobs.map(\.objective) == ["Evaluate change", "Update docs", "Final checks"])
            try await h.engine.managerOwnerInput(try #require(first.worker))
            await h.engine.dispatchManager()
            let held = try journal.read()
            #expect(held.jobs.map(\.phase) == [.ownerHold, .queued, .queued])
            if case .text(let report) = await h.engine.handleTelegram(.chat("/job " + jobs[1].id.uuidString)) {
                #expect(report.contains("Update docs") && report.contains(String(first.id.uuidString.prefix(8))))
                #expect(report.contains("ownerHold"))
            } else { Issue.record("Job status must be read only") }
            _ = try await h.engine.manage(.cancel(first.id), revision: held.revision)
            #expect(await eventually { (try? journal.read().jobs.map(\.phase)) == [.cancelled, .blocked, .blocked] })
            #expect(try h.store.sessions().count == 1)
        }
    }

    @Test(.realProcesses) func telegramListConfirmsAllProjectsAndEnqueuesOnce() async throws {
        try await withHarness(realGit: true) { h in
            _ = try HostEngineReviewTests.repository(h)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let active = try await h.admitManagerFixture()
            let journal = ManagerJournal(store: h.store)
            let invalid = "/list\ndemo claude Add tests\nmissing codex Change docs"
            guard case .text = await h.engine.handleTelegram(.chat(invalid)) else { Issue.record("Partial list accepted"); return }
            #expect(try journal.read() == active)
            let text = "/list\ndemo claude Add tests\ndemo codex Change docs"
            guard case .preview(let label, let ticket) = await h.engine.handleTelegram(.chat(text)) else {
                Issue.record("Expected an exact list preview")
                return
            }
            #expect(label.contains("Add tests") && label.contains("Change docs"))
            #expect(try journal.read() == active)
            _ = await h.engine.handleTelegram(.confirm(ticket))
            _ = await h.engine.handleTelegram(.confirm(ticket))
            #expect(await eventually { (try? journal.read().jobs.first?.phase) == .running })
            let jobs = try journal.read().jobs
            #expect(jobs.map(\.objective) == ["Add tests", "Change docs"])
            #expect(jobs.last?.phase == .queued)
            #expect(try h.store.sessions().count == 1)
            try await h.engine.applyTelegramEmergency(.stop)
            #expect(try journal.read().jobs.allSatisfy { $0.phase == .cancelled })
        }
    }

    @Test func stopWinsAgainstAnOlderRevisionAndInterruptsWaitingWorkers() async throws {
        try await withHarness { h in
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let (_, row) = try await pendingRequest(h)
            let journal = ManagerJournal(store: h.store)
            let current = try journal.read()
            #expect(current.control(of: try #require(try h.session(row.sessionId))) == .managed)
            #expect(ClientMessage.manageSupervisor(.stop, revision: active.revision).requestLane == .decisions)
            _ = try await h.engine.manage(.stop, revision: active.revision)
            #expect(try h.store.decision(id: row.id)?.status == .expired)
            try await h.engine.applyTelegramEmergency(.stop)
            #expect(try journal.read().mode == .stopped)
            try await h.engine.applyTelegramEmergency(.revoke)
        }
    }

    @Test func sidebarMembershipCannotAuthorizeAProvider() async throws {
        try await withHarness { h in
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            #expect(await h.engine.admittedProject(h.projectPath, state: active) == nil)
            await #expect(throws: ManagerIssue.restricted) {
                try await h.engine.manage(.assign(project: h.projectPath, objective: "Check tests", agent: .claude),
                                          revision: active.revision)
            }
            #expect(try ManagerJournal(store: h.store).read() == active)
        }
    }

    @Test func testEvidenceRequiresAuthenticCompleteCommands() {
        func check(_ name: String, _ summary: String, whole: Bool = true) -> Bool {
            let call = ToolCall(toolUseId: "id", name: name, summary: summary, status: .succeeded, summaryIsWhole: whole)
            return HostEngine.hasSuccessfulTests([TimelineItem(id: "test", at: .now, kind: .toolCall(call))])
        }
        #expect(check("Bash", "swift test"))
        #expect(check("Shell", "go test ./..."))
        #expect(!check("Read", "swift test"))
        #expect(!check("Shell", "swift test", whole: false))
        #expect(!check("Bash", "make test install"))
    }

    @Test func studioProofIsSpecificFreshAndSingleUse() async throws {
        try await withHarness { h in
            let key = P256.Signing.PrivateKey()
            let publicKey = key.publicKey.rawRepresentation
            await h.engine.useStudioManagerKey { publicKey }
            let client = ClientOutbox(studioApp: true)
            let revision = ManagerState().revision
            let statement = PresenceStatement.manager(.enable, revision: revision)
            let now = h.clock.now
            let proof = PresenceProof(signedAt: now, signature: try key.signature(for: statement.message(signedAt: now)).derRepresentation)
            let wrong = await h.engine.handle(.manageSupervisor(.limit(7), revision: revision, proof: proof), client: client)
            #expect(wrong == [.error("Confirm this exact change in the Studio app.")])
            let message = ClientMessage.manageSupervisor(.enable, revision: revision, proof: proof)
            let accepted = await h.engine.handle(message, client: client)
            guard case .managerState(let active) = accepted.first else { Issue.record("Studio confirmation rejected"); return }
            #expect(active.mode == .active)
            #expect(await h.engine.handle(message, client: client) == [.error("Confirm this exact change in the Studio app.")])
            let old = PresenceProof(signedAt: now, signature: try key.signature(for:
                PresenceStatement.manager(.limit(4), revision: active.revision).message(signedAt: now)).derRepresentation)
            h.clock.advance(by: 180)
            let expired = await h.engine.handle(.manageSupervisor(.limit(4), revision: active.revision, proof: old), client: client)
            #expect(expired == [.error("Confirm this exact change in the Studio app.")])
        }
    }

    @Test func chatOffersCannotAuthorizeTheirOwnEffects() {
        let plan = "/list\ndemo claude Add tests\napi codex after=1 Verify external docs"
        #expect(ManagerOffer.proposed(in: "Plan for review\n" + plan) == .list([
            ManagerTask(project: "demo", objective: "Add tests", agent: .claude),
            ManagerTask(project: "api", objective: "Verify external docs", agent: .codex, after: [1])
        ]))
        #expect(ManagerOffer.proposed(in: plan + "\n/updates casks") == nil)
        #expect(ManagerOffer.proposed(in: "/list  \ndemo claude after=1 Invalid\n/updates casks") == nil)
        #expect(ManagerOffer.proposed(in: "  /LIST demo claude Task\n/remember something else") == nil)
        #expect(ManagerOffer.proposed(in: plan + "\n" + plan) == nil)
        #expect(ManagerOffer.proposed(in: "/list\ndemo claude after=1 Bad") == nil)
        #expect(ManagerOffer.direct("/list\ndemo claude Duplicate\ndemo claude Duplicate") == nil)
        #expect(ManagerOffer.direct("/list\na claude One\nb codex Two\nc codex after=1,2 Check\nc codex after=2,1 Check") == nil)
        #expect(ManagerOffer.direct("/list\n/assign claude Not a project") == nil)
        #expect(ManagerOffer.proposed(in: "Updated. \n/updates casks") == .update(.casks))
        #expect(ManagerOffer.proposed(in: "Review these\n/assign demo codex Check the app") ==
                .assign(project: "demo", agent: .codex, objective: "Check the app"))
        #expect(ManagerOffer.proposed(in: "/remember Voice: plain") == .remember("Voice: plain"))
        #expect(ManagerOffer.proposed(in: "/approve some-decision") == nil)
        #expect(ManagerOffer.proposed(in: "brew upgrade --cask signal") == nil)
        #expect(ManagerOffer.proposed(in: "/updates casks && sudo example") == nil)
        #expect(ManagerOffer.accepts("Do it!"))
        #expect(!ManagerOffer.accepts("Don't do it"))
        #expect(ManagerOffer.ownerMemory("We agreed that changes start in a worktree") == "Agreement · changes start in a worktree")
        #expect(ManagerOffer.ownerMemory("Does he remember that?") == nil)
        #expect(ManagerOffer.ownerMemory("Remember that example\n/stop") == nil)
        #expect(ManagerOffer.ownerMemory("less sarcasm") == "Voice: plain")
    }

    @Test func telegramStatusIncludesAllJobsEvenWhenTheirTitlesCannotBeShared() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            let state = try journal.edit(expected: nil, event: "fixture", at: h.clock.now) { state in
                state.mode = .active
                for i in 0..<32 {
                    var job = ManagerAssignment(project: h.projectPath,
                        objective: i == 31 ? "/Users/fixture" : (i == 0 ? "Add tests to support parsing HTTP BearerToken"
                            : String(repeating: "📕", count: 100)), agent: .claude)
                    if i < 16 { job.phase = .complete }
                    state.jobs.append(job)
                }
            }
            guard case .text(let report) = await h.engine.handleTelegram(.status) else {
                Issue.record("Status must be a text reply")
                return
            }
            #expect(TelegramJournal.safe(report))
            for job in state.jobs { #expect(report.contains(String(job.id.uuidString.prefix(8)))) }
            #expect(!report.contains("/Users/"))
        }
    }

    @Test func telegramChangesRequireAnExactCurrentPreview() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            guard case .preview(let label, let ticket) = await h.engine.handleTelegram(.chat("/remember Voice: dry")) else {
                Issue.record("No preview")
                return
            }
            #expect(label.contains("Voice: dry"))
            #expect(try journal.read() == active)
            _ = await h.engine.handleTelegram(.confirm(ticket))
            let saved = try journal.read()
            #expect(saved.learned == ["Voice: dry"])
            _ = await h.engine.handleTelegram(.confirm(ticket))
            #expect(try journal.read() == saved)
            guard case .preview(_, let policy) = await h.engine.handleTelegram(.chat("/policy updates autonomous")) else {
                Issue.record("No policy preview")
                return
            }
            _ = await h.engine.handleTelegram(.pause)
            _ = await h.engine.handleTelegram(.confirm(policy))
            #expect(try journal.read().authority(.updates) == .ask)
            guard case .preview(_, let resume) = await h.engine.handleTelegram(.resume) else { Issue.record("No resume"); return }
            _ = await h.engine.handleTelegram(.confirm(resume))
            #expect(try journal.read().mode == .active)
            _ = await h.engine.handleTelegram(.stop)
            #expect(try journal.read().mode == .stopped)
        }
    }

    @Test func telegramApprovalBindsRevisionAndNeverRunsTwice() async throws {
        try await withHarness { h in
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let (answer, row) = try await pendingRequest(h)
            let command = TelegramCommand.chat("/approve \(row.id)")
            guard case .preview(let summary, let ticket) = await h.engine.handleTelegram(command) else {
                Issue.record("Missing approval preview")
                return
            }
            #expect(summary.contains(row.detail))
            #expect(summary.contains(row.sessionId))
            _ = await h.engine.handleTelegram(.pause)
            _ = await h.engine.handleTelegram(.confirm(ticket))
            #expect(try h.store.decision(id: row.id)?.status == .pending)
            guard case .preview(_, let current) = await h.engine.handleTelegram(command) else {
                Issue.record("Missing refreshed approval")
                return
            }
            _ = await h.engine.handleTelegram(.confirm(current))
            #expect(await answer.value.verdict == .allow)
            _ = await h.engine.handleTelegram(.confirm(current))
            #expect(try h.store.decision(id: row.id)?.status == .allowed)
        }
    }

    @Test(.realProcesses) func editedBoardStopsAnOutdatedAssignment() async throws {
        try await withHarness(realGit: true) { h in
            _ = try HostEngineReviewTests.repository(h)
            let journal = ManagerJournal(store: h.store)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let active = try await h.admitManagerFixture()
            _ = try await h.engine.manage(.assign(project: h.projectPath, objective: "Check project tests", agent: .claude),
                                          revision: active.revision)
            #expect(await eventually { (try? journal.read().jobs.first?.phase) == .running })
            let job = try #require(try journal.read().jobs.first)
            let board = BoardStore(store: h.store)
            let goal = try #require(try board.board().first)
            try board.setGoal(goal.id, status: .paused, follows: nil)
            try board.setGoal(goal.id, status: .active, follows: nil)
            await h.engine.dispatchManager()
            #expect(try journal.read().jobs.first?.phase == .blocked)
            #expect(try board.board().first?.goal.status == .active)
            #expect(try board.board().first?.steps.first?.sessionId == job.worker)
            #expect(try h.store.sessions().count == 1)
        }
    }

    @Test(.realProcesses) func isolatedWorkerAndOwnershipTakeover() async throws {
        try await withHarness(realGit: true) { h in
            _ = try HostEngineReviewTests.repository(h)
            let journal = ManagerJournal(store: h.store)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let active = try await h.admitManagerFixture()
            let queued = try await h.engine.manage(.assign(project: h.projectPath, objective: "Check project tests", agent: .claude),
                                                    revision: active.revision)
            #expect(queued.jobs.count == 1)
            await h.engine.dispatchManager()
            #expect(await eventually {
                guard let phase = try? journal.read().jobs.first?.phase else { return false }
                return phase != .dispatching && phase != .queued
            })
            let state = try journal.read()
            let job = try #require(state.jobs.first)
            #expect(job.phase == .running)
            let worker = try #require(job.worker)
            let live = try #require(try h.session(worker))
            #expect(state.control(of: live) == .managed)
            #expect(live.permissionMode == .rules)
            let launch = try #require(try h.store.launchRecord(sessionId: worker))
            #expect(launch.workingDirectory != h.projectPath)
            let goal = try #require(try BoardStore(store: h.store).board().first)
            #expect(goal.id == job.id)
            #expect(goal.steps.first?.sessionId == worker)
            let empty = ClientMessage.sendText(sessionId: worker, text: "", clientId: UUID())
            _ = await h.engine.handle(empty, client: ClientOutbox(studioApp: true))
            #expect(try journal.read().jobs.first?.phase == .running)
            try await h.engine.managerOwnerInput(worker)
            let held = try journal.read()
            #expect(held.control(of: live) == .assisted)
            #expect(held.jobs.first?.phase == .ownerHold)
            await h.engine.dispatchManager()
            #expect(try h.store.sessions().count == 1)
        }
    }

    @Test func untrustedClientCannotChangeStateAndUnknownLaunchIsHeld() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            let state = try journal.read()
            let rejected = await h.engine.handle(.manageSupervisor(.enable, revision: state.revision))
            #expect(rejected == [.error("Use Octopod to control the manager.")])
            #expect(try journal.read() == state)
            var job = ManagerAssignment(project: h.projectPath, objective: "Investigate", agent: .codex)
            job.phase = .dispatching
            try journal.edit(expected: state.revision, event: "Simulated interruption", at: .now) {
                $0.mode = .active
                $0.jobs = [job]
            }
            await h.engine.dispatchManager()
            #expect(try journal.read().jobs.first?.phase == .blocked)
            #expect(try h.store.sessions().isEmpty)
        }
    }

    @Test(.realProcesses, arguments: [false, true])
    func rejectedCandidatesGetTwoFreshReviewsAndAnUncertainCorrectionNeverRepeats(lostReply: Bool) async throws {
        let timeline = DriveScripts.timeline()
        let pool = StubPool()
        let h = try EngineHarness(timeline: timeline, codexPath: "/fixture/codex", git: { EngineHarness.realGit($0) },
                                  review: ChangeReview(tools: GitFixture.tools()), agents: pool)
        defer { h.cleanup() }
        let original = try HostEngineReviewTests.repository(h)
        let base = original.head
        let journal = ManagerJournal(store: h.store)
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        let active = try await h.admitManagerFixture()
        _ = try await h.engine.manage(.assign(project: h.projectPath, objective: "Handle missing files", agent: .claude),
                                      revision: active.revision)
        try #require(await eventually { (try? journal.read().jobs.first?.phase) == .running })
        let worker = try #require(try journal.read().jobs.first?.worker)
        let agent = try #require(pool.agent(of: worker))
        let checkout = try #require(try h.store.launchRecord(sessionId: worker)?.workingDirectory)
        let tree = GitRepo.existing(URL(fileURLWithPath: checkout))
        let initialCount = agent.calls.sends.count
        var reviewers = [String]()
        for round in 0...2 {
            try tree.write("candidate.txt", "Revision \(round)")
            try tree.commitAll()
            _ = await h.engine.setStatus(of: worker, to: .idle)
            await h.engine.dispatchManager()
            let check = try #require(try journal.read().jobs.first)
            try #require(check.phase == .review)
            #expect(check.candidate == tree.head && check.attempt == round)
            let reviewer = try #require(check.reviewer)
            #expect(!reviewers.contains(reviewer) && reviewer != worker)
            reviewers.append(reviewer)
            let finding = "Missing file still crashes the application"
            let reply = TimelineItem(id: "finding", at: h.clock.now, kind: .assistantText(text: finding))
            await timeline.seed(sessionId: reviewer, history: [reply])
            if lostReply { agent.sendFailure = .timedOut("write") }
            _ = await h.engine.setStatus(of: reviewer, to: .idle)
            await h.engine.dispatchManager()
            let result = try #require(try journal.read().jobs.first)
            if lostReply || round == 2 {
                #expect(result.phase == .blocked)
                #expect(result.attempt == (lostReply ? 1 : 2))
                #expect(result.reason?.contains(lostReply ? "uncertain" : "sign-off") == true)
                break
            }
            try #require(result.phase == .running)
            #expect(result.worker == worker && result.reviewer == nil && result.candidate == nil)
            #expect(result.previousReviewers == reviewers && result.evidenceAfter == h.clock.now)
            #expect(agent.calls.sends.last?.contains(finding) == true)
        }
        agent.sendFailure = nil
        await h.engine.dispatchManager()
        #expect(agent.calls.sends.count == initialCount + (lostReply ? 0 : 2))
        #expect(try journal.read().jobs.first?.phase == .blocked)
        #expect(try BoardStore(store: h.store).board().first?.goal.status == .active)
        #expect(original.head == base)
    }

    @Test(.realProcesses) func independentReviewIsBoundToOneCleanCandidate() async throws {
        let timeline = DriveScripts.timeline()
        let h = try EngineHarness(timeline: timeline, codexPath: "/fixture/codex", git: { EngineHarness.realGit($0) },
                                  review: ChangeReview(tools: GitFixture.tools()), agents: StubPool())
        defer { h.cleanup() }
        let original = try HostEngineReviewTests.repository(h)
        let base = original.head
        let journal = ManagerJournal(store: h.store)
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        let active = try await h.admitManagerFixture()
        _ = try await h.engine.manage(.assign(project: h.projectPath, objective: "Extend the fixture", agent: .claude),
                                      revision: active.revision)
        #expect(await eventually { (try? journal.read().jobs.first?.phase) == .running })
        let worker = try #require(try journal.read().jobs.first?.worker)
        let checkout = try #require(try h.store.launchRecord(sessionId: worker)?.workingDirectory)
        let tree = GitRepo.existing(URL(fileURLWithPath: checkout))
        try tree.write("tested.txt", "checked")
        try tree.commitAll()
        let before = tree.head
        let implementation = try #require(try journal.read().jobs.first)
        func codexCheck(_ id: String, at cwd: String, exit: JSONValue = 0) -> [AgentEvent] {
            var mapper = CodexMapping.mapperInTurn()
            let fields: [String: JSONValue] = ["command": "swift test", "cwd": .string(cwd)]
            let start = CodexMapping.command(id, fields)
            let end = CodexMapping.command(id, status: "completed", fields.merging(["exitCode": exit]) { _, new in new })
            let output = CodexMapping.notification("item/commandExecution/outputDelta", ["itemId": .string(id), "delta": "OK"])
            return mapper.map(CodexMapping.started(start), at: h.clock.now)
                + mapper.map(output, at: h.clock.now)
                + mapper.map(CodexMapping.completed(end), at: h.clock.now)
        }
        func claudeCheck(_ id: String, output: String, background: Bool = false, auto: Bool = false) -> [AgentEvent] {
            var mapper = MapperHarness.mapper()
            _ = mapper.map(MapperHarness.initLine(cwd: checkout), at: h.clock.now)
            let input = #"{"command":"/bin/pwd -P && swift test","run_in_background":\#(background)}"#
            let task = auto ? #","backgroundTaskId":"bg""# : ""
            let result = #"{"stdout":"\#(output)\nOK","interrupted":false\#(task)}"#
            return mapper.map(MapperHarness.toolUse(id, input: input), at: h.clock.now)
                + mapper.map(MapperHarness.toolResult(id, structured: result), at: h.clock.now)
        }
        for (id, events) in [
            ("other", codexCheck("other", at: h.projectPath)),
            ("unknown", codexCheck("unknown", at: checkout, exit: .null)),
            ("bg", claudeCheck("bg", output: checkout, background: true)),
            ("auto", claudeCheck("auto", output: checkout, auto: true)),
            ("changed", claudeCheck("changed", output: h.projectPath)),
        ] {
            #expect(events.compactMap(\.codexToolCall).count >= 2)
            for event in events { await h.engine.handle(event, from: worker) }
            #expect(try !journal.hasTestEvidence(implementation, checkout: checkout, commit: before, tool: id))
        }
        for event in codexCheck("early", at: checkout) { await h.engine.handle(event, from: worker) }
        #expect(try journal.hasTestEvidence(implementation, checkout: checkout, commit: before, tool: "early"))
        try tree.write("tested.txt", "changed after first check")
        try tree.commitAll()
        let candidate = tree.head
        #expect(try !journal.hasTestEvidence(implementation, checkout: checkout, commit: candidate, tool: "early"))
        #expect(candidate != base)
        let valid = claudeCheck("test", output: checkout)
        #expect(valid.compactMap(\.codexToolCall).map(\.foregroundDirectory) == [checkout, checkout])
        for event in valid { await h.engine.handle(event, from: worker) }
        #expect(try journal.hasTestEvidence(implementation, checkout: checkout, commit: candidate, tool: "test"))
        #expect(try !journal.hasTestEvidence(implementation, checkout: h.projectPath, commit: candidate, tool: "test"))
        let end = try #require(valid.last?.codexItem)
        let encoded = try JSONEncoder().encode(end)
        let restored = try JSONDecoder().decode(TimelineItem.self, from: encoded)
        if case .toolCall(let call) = restored.kind { #expect(call.foregroundDirectory == nil) }
        await timeline.seed(sessionId: worker, history: [restored])
        _ = await h.engine.setStatus(of: worker, to: .idle)
        await h.engine.dispatchManager()
        let review = try #require(try journal.read().jobs.first)
        #expect(review.phase == .review)
        #expect(review.candidate == candidate)
        let reviewer = try #require(review.reviewer)
        let agent = try #require(try h.session(reviewer))
        #expect(agent.agent == .codex)
        #expect(agent.permissionMode == .plan)
        let reply = TimelineItem(id: "verdict", at: h.clock.now, kind: .assistantText(text: "REVIEW PASS \(candidate)"))
        await timeline.seed(sessionId: reviewer, history: [reply])
        _ = await h.engine.setStatus(of: reviewer, to: .idle)
        await h.engine.dispatchManager()
        #expect(try journal.read().jobs.first?.phase == .complete)
        #expect(try BoardStore(store: h.store).board().first?.goal.status == .done)
        #expect(original.head == base)
    }
}

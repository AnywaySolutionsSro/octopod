import CryptoKit
import Foundation
import MCCore
import MCPBridge
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

/// Real Git under the harness root. Drivers, test output and notifications are local fixtures.
@Suite(.timeLimit(.minutes(2))) struct AlfredRecoveryTests {
    private struct Assignment {
        let host: EngineHarness
        let journal: ManagerJournal
        let id: UUID
        let worker: String
        let tree: GitRepo
        let timeline: TimelineService

        init(_ host: EngineHarness, agent: AgentKind = .claude) async throws {
            self.host = host
            timeline = try #require(host.timeline)
            _ = try HostEngineReviewTests.repository(host)
            let admitted = try await host.admitManagerFixture()
            journal = ManagerJournal(store: host.store)
            let job = ManagerAssignment(project: host.projectPath, objective: "Check index boundaries", agent: agent)
            id = job.id
            try journal.edit(expected: admitted.revision, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.jobs = [job]
                $0.rules["review"] = .notify
            }
            await host.engine.dispatchManager()
            worker = try #require(try journal.read().jobs.first?.worker)
            let directory = try #require(try host.store.launchRecord(sessionId: worker)?.workingDirectory)
            tree = GitRepo.existing(URL(fileURLWithPath: directory))
            try tree.write("index.txt", "local candidate")
            try tree.commitAll()
        }

        func review(toolID: String = "check") async throws -> String {
            let job = try #require(try journal.read().jobs.first)
            let sha = tree.head
            let directory = try #require(try host.store.launchRecord(sessionId: worker)?.workingDirectory)
            for status in [ToolCall.Status.running, .succeeded] {
                let tool = ToolCall(toolUseId: toolID, name: job.agent == .claude ? "Bash" : "Shell",
                                    summary: job.agent == .claude ? "/bin/pwd -P && swift test" : "swift test",
                                    status: status, summaryIsWhole: true).observedIn(directory)
                let item = TimelineItem(id: toolID, at: host.clock.now, kind: .toolCall(tool))
                await host.engine.handle(.item(item), from: worker)
            }
            try #require(try journal.hasTestEvidence(job, checkout: directory, commit: sha, tool: toolID))
            _ = await host.engine.setStatus(of: worker, to: .idle)
            await host.engine.dispatchManager()
            let review = try #require(try journal.read().jobs.first)
            try #require(review.phase == .review && review.candidate == sha)
            return try #require(review.reviewer)
        }

        func verdict(_ reviewer: String, pass: Bool) async {
            let text = pass ? "REVIEW PASS \(tree.head)" : "An empty list still crashes"
            let reply = TimelineItem(id: "verdict", at: host.clock.now, kind: .assistantText(text: text))
            let notice = TimelineItem(id: "notice", at: host.clock.now, kind: .notice(text: "Finished"))
            await timeline.seed(sessionId: reviewer, history: [reply, notice])
            _ = await host.engine.setStatus(of: reviewer, to: .idle)
        }
    }

    private func harness(store: Store? = nil) throws -> EngineHarness {
        try EngineHarness(timeline: DriveScripts.timeline(), codexPath: "/fixture/codex", git: { EngineHarness.realGit($0) },
                          review: ChangeReview(tools: GitFixture.tools()), agents: StubPool(), sharedStore: store)
    }

    @Test(.realProcesses, arguments: [false, true])
    func interruptedTurnSurvivesPauseAndRestartWithoutReplay(reviewing: Bool) async throws {
        let directory = try SourceTree()
        defer { directory.cleanup() }
        let file = directory.path + "/assignments.sqlite"
        let first = try harness(store: Store(path: file))
        defer { first.cleanup() }
        let work = try await Assignment(first)
        let active = reviewing ? try await work.review() : work.worker
        let before = try work.journal.read()
        let paused = try await first.engine.manage(.pause, revision: before.revision)
        let sha = work.tree.head
        let restored = try EngineHarness(git: { _ in EngineHarness.realGit(first.paths.root) },
                                         agents: StubPool(), sharedStore: Store(path: file))
        defer { restored.cleanup() }
        let journal = ManagerJournal(store: restored.store)
        let notices = LogCollector()
        await restored.engine.setManagerNotifier { notices.onLog($0) }
        try await restored.engine.start(after: .hostCrash)
        #expect(await restored.engine.interruptedSessionIds() == [active])
        await restored.engine.dispatchManager()
        #expect(try journal.read() == paused)
        _ = try await restored.engine.manage(.resume, revision: paused.revision)
        try #require(await eventually { notices.all.contains { $0.contains("stopped unexpectedly") } })
        let blocked = try #require(try journal.read().jobs.first)
        #expect(blocked.phase == .blocked && blocked.worker == work.worker)
        #expect(blocked.reviewer == before.jobs.first?.reviewer && blocked.candidate == before.jobs.first?.candidate)
        await restored.engine.dispatchManager()
        #expect(try restored.store.sessions().count == (reviewing ? 2 : 1))
        #expect(restored.agents.agent(of: active) == nil && notices.all.count == 1)
        #expect(work.tree.head == sha && !sha.isEmpty)
    }

    @Test(.realProcesses, arguments: [ManagerAuthority.ask, .forbidden], [false, true])
    func aSupersededReviewCannotCompleteOrSendCorrections(_ authority: ManagerAuthority, pass: Bool) async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let reviewer = try await work.review()
        let worker = try #require(host.agents.agent(of: work.worker))
        let before = try work.journal.read()
        let paused = pass ? try await host.engine.manage(.pause, revision: before.revision) : before
        let restricted = try await host.engine.manage(.policy(.review, authority, project: host.projectPath),
                                                       revision: paused.revision)
        await work.verdict(reviewer, pass: pass)
        let alerts = LogCollector()
        await host.engine.setManagerUrgent { alerts.onLog($0) }
        if pass {
            await host.engine.dispatchManager()
            #expect(try work.journal.read() == restricted)
            _ = try await host.engine.manage(.resume, revision: restricted.revision)
        }
        await host.engine.dispatchManager()
        try #require(await eventually { await !host.engine.managerRunning })
        let held = try #require(try work.journal.read().jobs.first)
        #expect(held.phase == .ownerHold && held.approvedReview == nil)
        #expect(held.candidate == work.tree.head && held.attempt == 0)
        #expect(worker.calls.sends.count == 1)
        #expect(try BoardStore(store: host.store).plan(work.id)?.goal.status == .active)
        #expect(alerts.all.count == 1 && alerts.all.first?.contains(work.tree.head.prefix(12)) == true)
    }

    enum RestartEvidence: CaseIterable {
        case valid, missing, attempt, checkout, commit, laterFailure, laterStart, unmatchedEnd, differentTool, restoredFailure
    }

    @Test(.realProcesses, arguments: RestartEvidence.allCases)
    func aRestoredLiveReviewRequiresTheLatestMatchingReceipt(_ evidence: RestartEvidence) async throws {
        let directory = try SourceTree()
        defer { directory.cleanup() }
        let file = directory.path + "/assignments.sqlite"
        let host = try harness(store: Store(path: file))
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let reviewer = try await work.review()
        let before = try work.journal.read()
        let job = try #require(before.jobs.first)
        let path = try #require(try host.store.launchRecord(sessionId: work.worker)?.workingDirectory)
        let sha = work.tree.head
        let timeline = DriveScripts.timeline()
        func check(_ status: ToolCall.Status) -> TimelineItem {
            let tool = ToolCall(toolUseId: "new", name: "Bash", summary: "/bin/pwd -P && swift test",
                                status: status, summaryIsWhole: true).observedIn(path)
            return TimelineItem(id: "new", at: host.clock.now, kind: .toolCall(tool))
        }
        switch evidence {
        case .valid, .differentTool, .restoredFailure: break
        case .missing: try work.journal.clearTestEvidence(job)
        case .attempt, .checkout, .commit:
            // A valid receipt from another attempt, checkout or commit cannot apply.
            var old = job
            if evidence == .attempt { old.attempt += 1 }
            for status in [ToolCall.Status.running, .succeeded] {
                let tool = ToolCall(toolUseId: "check", name: "Bash", summary: "/bin/pwd -P && swift test",
                                    status: status, summaryIsWhole: true)
                try work.journal.observeTest(old, checkout: evidence == .checkout ? host.projectPath : path,
                                             commit: evidence == .commit ? String(repeating: "0", count: 40) : sha,
                                             call: tool)
            }
        case .laterFailure, .laterStart, .unmatchedEnd:
            let status: ToolCall.Status = evidence == .laterFailure ? .failed : (evidence == .laterStart ? .running : .succeeded)
            await host.engine.handle(.item(check(status)), from: work.worker)
            #expect(try !work.journal.hasTestEvidence(job, checkout: path, commit: sha, tool: "check"))
        }
        let restored = try EngineHarness(timeline: timeline, git: { _ in EngineHarness.realGit(host.paths.root) },
                                         agents: StubPool(), sharedStore: Store(path: file))
        defer { restored.cleanup() }
        let journal = ManagerJournal(store: restored.store)
        // The broker still owns the reviewer. Recovery does not load the idle worker.
        try await restored.engine.recoverSessions(after: .hostCrash, keeping: [reviewer])
        await restored.engine.dispatchManager()
        #expect(try journal.read() == before)
        #expect(await timeline.heldItems(work.worker) == nil)
        if evidence == .differentTool || evidence == .restoredFailure {
            await timeline.seed(sessionId: work.worker, history: [check(evidence == .differentTool ? .succeeded : .failed)])
        }
        let reply = TimelineItem(id: "final", at: host.clock.now, kind: .assistantText(text: "REVIEW PASS \(sha)"))
        await timeline.seed(sessionId: reviewer, history: [reply])
        _ = await restored.engine.setStatus(of: reviewer, to: .idle)
        await restored.engine.dispatchManager()
        let result = try #require(try journal.read().jobs.first)
        #expect(result.phase == (evidence == .valid ? .complete : .blocked))
        #expect(result.candidate == sha && result.reviewer == reviewer && result.attempt == 0)
        #expect(try BoardStore(store: restored.store).plan(work.id)?.goal.status == (evidence == .valid ? .done : .active))
        #expect(restored.agents.agent(of: reviewer) == nil && restored.agents.agent(of: work.worker) == nil)
        #expect(try restored.store.sessions().count == 2)
    }

    private func checkColdVerdict(_ work: Assignment, database: String, reviewer: String, completes: Bool) async throws {
        let timeline = DriveScripts.timeline()
        let cold = try EngineHarness(timeline: timeline, git: { _ in EngineHarness.realGit(work.host.paths.root) },
                                     agents: StubPool(), sharedStore: Store(path: database))
        defer { cold.cleanup() }
        try await cold.engine.recoverSessions(after: .hostCrash, keeping: [reviewer])
        #expect(await timeline.heldItems(work.worker) == nil)
        let reply = TimelineItem(id: "final", at: cold.clock.now, kind: .assistantText(text: "REVIEW PASS \(work.tree.head)"))
        await timeline.seed(sessionId: reviewer, history: [reply])
        _ = await cold.engine.setStatus(of: reviewer, to: .idle)
        await cold.engine.dispatchManager()
        let job = try #require(try ManagerJournal(store: cold.store).read().jobs.first)
        #expect(job.phase == (completes ? .complete : .blocked))
        #expect(try BoardStore(store: cold.store).plan(work.id)?.goal.status == (completes ? .done : .active))
    }

    enum JournalDamage: CaseIterable {
        case deferredWorker, deferredReviewer, missedEvents, failedWhileUnreadable
    }

    @Test(.realProcesses, arguments: JournalDamage.allCases)
    func aDeferredTakeoverCannotRecoverAnObsoleteReceipt(_ damage: JournalDamage) async throws {
        let directory = try SourceTree()
        defer { directory.cleanup() }
        let file = directory.path + "/assignments.sqlite"
        let host = try harness(store: Store(path: file))
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let reviewer = try await work.review()
        let job = try #require(try work.journal.read().jobs.first)
        let path = try #require(try host.store.launchRecord(sessionId: work.worker)?.workingDirectory)
        let reviewerOnly = damage == .deferredReviewer
        let session = reviewerOnly ? reviewer : work.worker
        let tool = ToolCall(toolUseId: "rerun", name: "Shell", summary: "swift test",
                            status: .failed, summaryIsWhole: true).observedIn(path)
        let failed = TimelineItem(id: "rerun", at: host.clock.now, kind: .toolCall(tool))
        // A reviewer reporting the worker's directory cannot invalidate its
        // receipt, with or without a readable Manager journal.
        if reviewerOnly {
            await host.engine.handle(.item(failed), from: reviewer)
            await host.engine.reconcileManagerTests([failed], worker: reviewer)
            #expect(try work.journal.hasTestEvidence(job, checkout: path, commit: work.tree.head, tool: "check"))
        }
        let saved = String(decoding: try JSONEncoder().encode(work.journal.read()), as: UTF8.self)
        try host.store.withDatabase { try $0.execute("UPDATE manager_state SET body='{'") }
        if damage != .failedWhileUnreadable {
            try await host.engine.managerOwnerInput(session)
        }
        if damage != .missedEvents { await host.engine.handle(.item(failed), from: session) }
        try host.store.withDatabase { try $0.execute("UPDATE manager_state SET body=?", [.text(saved)]) }
        let reopened = ManagerJournal(store: try Store(path: file))
        let held = try reopened.read()
        #expect(try reopened.hasTestEvidence(job, checkout: path, commit: work.tree.head, tool: "check") == reviewerOnly)
        if damage == .failedWhileUnreadable {
            try await checkColdVerdict(work, database: file, reviewer: reviewer, completes: false)
            return
        }
        try #require(held.jobs.first?.phase == .ownerHold)
        _ = try await host.engine.manage(.continueJob(work.id), revision: held.revision)
        try #require(await eventually { (try? reopened.read().jobs.first?.phase) == .review })
        let next = try #require(try reopened.read().jobs.first?.reviewer)
        try #require(next != reviewer)
        try await checkColdVerdict(work, database: file, reviewer: next, completes: reviewerOnly)
    }

    enum ReplayedTest: CaseIterable {
        case laterFailure, noTimeline, unfinished, anotherPass, changedCommand, genuineLast, replayOnly
        case historyOnly, resume, settling, earlierAttempt, damagedJournal, matchingDuringDamage, coldTranscript
        case roundedHistory, roundedBroker, roundedSplit, roundedPrior, roundedLast
        case cachedLast, cachedFailure, cachedPrior, cachedWithoutReceipt, cachedChangedCommand
    }

    @Test(.realProcesses, arguments: ReplayedTest.allCases)
    func replayConflictsSurviveASecondColdRestart(_ variant: ReplayedTest) async throws {
        let directory = try SourceTree()
        defer { directory.cleanup() }
        let file = directory.path + "/assignments.sqlite"
        let host = try harness(store: Store(path: file))
        defer { host.cleanup() }
        let cached = [ReplayedTest.cachedLast, .cachedFailure, .cachedPrior, .cachedWithoutReceipt, .cachedChangedCommand]
            .contains(variant)
        let codex = cached || [ReplayedTest.roundedHistory, .roundedBroker, .roundedSplit, .roundedPrior, .roundedLast].contains(variant)
        let work = try await Assignment(host, agent: codex ? .codex : .claude)
        var reviewer = try await work.review(toolID: codex ? "initial" : "check")
        let time = host.clock.now
        if variant == .earlierAttempt || codex {
            await work.verdict(reviewer, pass: false)
            if codex { host.clock.advance(by: 0.5) }
            await host.engine.dispatchManager()
            host.clock.advance(by: 2)
            try work.tree.write("index.txt", "corrected")
            try work.tree.commitAll()
            reviewer = try await work.review()
        }
        let job = try #require(try work.journal.read().jobs.first)
        if codex { try #require(job.attempt == 1 && job.evidenceAfter == time.addingTimeInterval(0.5)) }
        if variant == .replayOnly || variant == .cachedWithoutReceipt { try work.journal.clearTestEvidence(job) }
        let saved = String(decoding: try JSONEncoder().encode(work.journal.read()), as: UTF8.self)
        let damaged = variant == .damagedJournal || variant == .matchingDuringDamage
        if damaged {
            try host.store.withDatabase { try $0.execute("UPDATE manager_state SET body='{'") }
        }
        let brokers = FakeBrokers()
        brokers.process = nil
        let agents = DurablePool()
        let gate = PathGate()
        let path = try #require(try host.store.launchRecord(sessionId: work.worker)?.workingDirectory)
        agents.prepare = { driver in
            func item(_ id: String, _ status: ToolCall.Status, command: String = "swift test") -> TimelineItem {
                let tool = ToolCall(toolUseId: id, name: "Bash", summary: "/bin/pwd -P && " + command,
                                    status: status, summaryIsWhole: true).observedIn(path)
                return TimelineItem(id: id, at: time, kind: .toolCall(tool))
            }
            driver.replay = driver.greeting
            let pass = item("check", .succeeded)
            let failure = item("later", .failed)
            switch variant {
            case .laterFailure, .noTimeline, .damagedJournal: driver.replay += [.item(pass), .item(failure)]
            case .unfinished: driver.replay += [.item(pass), .item(item("later", .running))]
            case .anotherPass: driver.replay += [.item(pass), .item(item("later", .succeeded))]
            case .changedCommand: driver.replay.append(.item(item("check", .succeeded, command: "go test")))
            case .genuineLast, .replayOnly, .matchingDuringDamage:
                driver.replay += [.item(failure), .item(item("check", .running)), .item(pass)]
            case .historyOnly, .resume: driver.past = [pass, failure]
            case .earlierAttempt: driver.past = [failure]
            case .roundedHistory, .roundedBroker, .roundedSplit, .roundedPrior, .roundedLast,
                 .cachedLast, .cachedFailure, .cachedPrior, .cachedWithoutReceipt, .cachedChangedCommand:
                // Codex dates every item to the turn's start, rounded down to whole seconds.
                var mapper = CodexEventMapper(sessionId: driver.spec.sessionId)
                let prior = variant == .roundedPrior || variant == .cachedPrior
                let turn: JSONValue = ["id": "turn", "startedAt": .number(time.timeIntervalSince1970), "items": [
                    ["type": "commandExecution", "id": .string(prior ? "initial" : "check"),
                     "command": "swift test", "status": "completed", "exitCode": 0],
                    ["type": "commandExecution", "id": "later", "command": "swift test", "status": "failed", "exitCode": 1],
                ]]
                let rows = mapper.history([turn], at: time.addingTimeInterval(5))
                #expect(rows.map(\.at) == [time, time])
                if variant == .roundedBroker {
                    driver.replay += rows.map(AgentEvent.item)
                } else if variant == .roundedSplit {
                    driver.past = [TimelineItem(id: "note", at: time, kind: .notice(text: "Testing"))] + rows
                    driver.replay += rows.suffix(1).map(AgentEvent.item)
                } else {
                    let passLast = variant == .roundedLast || (cached && variant != .cachedFailure)
                    driver.past = passLast ? Array(rows.reversed()) : rows
                }
            case .coldTranscript: Issue.record("Reading a transcript launched a driver")
            case .settling:
                driver.replay.append(.item(pass))
                driver.whileAskedForOpenRequests = { await gate.pass() }
            }
        }
        var runtime = AgentRuntime(makeTransport: { _ in NoTransport() }, makeSession: agents.driver, clock: { Date() })
        runtime.broker = brokers.runtime
        let timeline = DriveScripts.timeline()
        let home = host.base.appendingPathComponent("temporary-home").path
        let noTimeline = variant == .noTimeline || variant == .roundedBroker
        let restored = try EngineHarness(timeline: noTimeline ? nil : timeline, codexPath: "/fixture/codex",
                                         git: { _ in EngineHarness.realGit(host.paths.root) },
                                         runtime: runtime, home: home, sharedStore: Store(path: file))
        defer { restored.cleanup() }
        let worker = try #require(try restored.session(work.worker))
        if variant == .coldTranscript {
            let id = try #require(try host.store.launchRecord(sessionId: work.worker)?.conversationId)
            let url = try #require(ClaudeTranscriptPath.resolve(cwd: path, sessionId: id, home: home))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let transcript = """
            {"type":"assistant","uuid":"a","timestamp":"2027-01-16T08:00:00Z","message":{"content":[{"type":"tool_use","id":"later","name":"Bash","input":{"command":"swift test"}}]}}
            {"type":"user","uuid":"b","timestamp":"2027-01-16T08:00:01Z","message":{"content":[{"type":"tool_result","tool_use_id":"later","is_error":true,"content":"failed"}]}}
            """
            try Data(transcript.utf8).write(to: url)
            await restored.engine.seedColdHistory(of: worker)
        } else if variant == .resume {
            _ = try await restored.engine.ensureRunning(worker)
        } else {
            let attach = Task { await restored.engine.reattach(worker) }
            defer { gate.open() }
            if variant == .settling {
                try #require(await eventually { gate.arrived > 0 })
                let pass = TimelineItem(id: "pass", at: time, kind: .assistantText(text: "REVIEW PASS \(work.tree.head)"))
                await timeline.seed(sessionId: reviewer, history: [pass])
                _ = await restored.engine.setStatus(of: reviewer, to: .idle)
                await restored.engine.dispatchManager()
                #expect(try work.journal.read().jobs.first?.phase == .review)
                gate.open()
            }
            await attach.value
        }
        if !noTimeline { try #require(await timeline.heldItems(work.worker)?.isEmpty == false) }
        if damaged {
            try host.store.withDatabase { try $0.execute("UPDATE manager_state SET body=?", [.text(saved)]) }
        }
        let valid = [ReplayedTest.genuineLast, .settling, .earlierAttempt, .matchingDuringDamage, .roundedPrior, .roundedLast,
                     .cachedLast, .cachedPrior, .cachedChangedCommand].contains(variant)
        #expect(try work.journal.hasTestEvidence(job, checkout: path, commit: work.tree.head, tool: "check") == valid)
        if cached {
            if variant == .cachedChangedCommand {
                // The cached ID alone cannot authorize a different command at the same timestamp.
                let changed = ToolCall(toolUseId: "check", name: "Shell", summary: "go test",
                                       status: .succeeded, summaryIsWhole: true)
                await timeline.seed(sessionId: work.worker, history: [TimelineItem(id: "check", at: time, kind: .toolCall(changed))])
            }
            let reply = TimelineItem(id: "final", at: host.clock.now, kind: .assistantText(text: "REVIEW PASS \(work.tree.head)"))
            await timeline.seed(sessionId: reviewer, history: [reply])
            _ = await restored.engine.setStatus(of: reviewer, to: .idle)
            await restored.engine.dispatchManager()
            let result = try #require(try work.journal.read().jobs.first)
            let completes = variant == .cachedLast
            #expect(result.phase != .review)
            #expect((result.phase == .complete) == completes)
            #expect(try BoardStore(store: restored.store).plan(work.id)?.goal.status == (completes ? .done : .active))
            if completes { #expect(result.attempt == 1 && result.reviewer == reviewer) }
            return
        }
        try await checkColdVerdict(work, database: file, reviewer: reviewer, completes: valid)
    }

    enum Drift: CaseIterable {
        case workerDirectory, workerMode, reviewerMode, reviewLink, restrictedReviewer
    }

    @Test(.realProcesses, arguments: Drift.allCases)
    func aChangedSessionBindingCannotAdvanceTheAssignment(_ drift: Drift) async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        switch drift {
        case .workerDirectory:
            try host.store.saveLaunch(LaunchRecord(sessionId: work.worker, agent: .claude, conversationId: nil,
                                                   workingDirectory: host.projectPath))
            _ = await host.engine.setStatus(of: work.worker, to: .idle)
        case .workerMode, .reviewerMode, .reviewLink, .restrictedReviewer:
            let reviewer = try await work.review()
            await work.verdict(reviewer, pass: true)
            if drift == .restrictedReviewer {
                await host.engine.handle(.notice(.warning(CodexSession.untrustedFolderWarning)), from: reviewer)
            } else if drift == .reviewLink {
                // Simulate a recovered journal that names the wrong reviewer for the board step.
                let other = try await host.start(mode: .plan)
                try work.journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                    $0.owners[other] = .managed
                    $0.jobs[0].reviewer = other
                }
                await work.verdict(other, pass: true)
            } else {
                let target = drift == .workerMode ? work.worker : reviewer
                #expect(await host.engine.setSessionMode(drift == .workerMode ? .plan : .rules, of: target).isEmpty)
            }
        }
        let count = try host.store.sessions().count
        await host.engine.dispatchManager()
        #expect(try work.journal.read().jobs.first?.phase == .blocked)
        #expect(try BoardStore(store: host.store).plan(work.id)?.goal.status == .active)
        #expect(try host.store.sessions().count == count)
    }

    @Test(.realProcesses) func reviewerHandoverDiscardsTheOldVerdictAndCompletesOnlyWithTheReplacement() async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let reviewer = try await work.review()
        let before = try work.journal.read()
        let held = try await host.engine.manage(.transfer(session: reviewer, to: .manual), revision: before.revision)
        #expect(held.jobs.first?.phase == .ownerHold)
        await work.verdict(reviewer, pass: true)
        await host.engine.dispatchManager()
        #expect(try work.journal.read() == held)
        let notices = LogCollector()
        await host.engine.setManagerNotifier { notices.onLog($0) }
        _ = try await host.engine.manage(.continueJob(work.id), revision: held.revision)
        try #require(await eventually { notices.all.contains { $0.contains("Reviewer") } })
        let fresh = try work.journal.read()
        let job = try #require(fresh.jobs.first)
        let replacement = try #require(job.reviewer)
        #expect(replacement != reviewer && job.previousReviewers == [reviewer] && fresh.owners[reviewer] == .manual)
        #expect(job.approvedReview == true && job.candidate == work.tree.head)
        #expect(try BoardStore(store: host.store).plan(work.id)?.steps.last?.sessionId == replacement)
        try #require(await eventually { await !host.engine.managerRunning })
        await work.verdict(replacement, pass: true)
        await host.engine.dispatchManager()
        try #require(try work.journal.read().jobs.first?.phase == .complete)
        try #require(await eventually { notices.all.contains { $0.contains("complete") } })
        #expect(notices.all.count == 2 && notices.all.last?.contains(work.tree.head.prefix(12)) == true)
    }

    @Test(.realProcesses, arguments: [false, true])
    func handbackRequiresAWorkerSlotAndAnAvailableProject(sameProject: Bool) async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        var path = host.projectPath
        if !sameProject {
            let other = try GitRepo(at: host.base.appendingPathComponent("projects/other"))
            try other.write("index.txt", "second project")
            try other.commitAll()
            path = other.path
            let scan = try await host.engine.manage(.inventory(.scanFolder(path)), revision: work.journal.read().revision)
            let folder = try #require(scan.inventory?.resources.first { $0.path == path })
            _ = try await host.engine.manage(.inventory(.admit(folder.id, provider: true)), revision: scan.revision)
        }
        var second = ManagerAssignment(project: path, objective: "Check other bounds", agent: .claude)
        // A claimed launch already reserves this checkout before its driver starts.
        if sameProject { second.phase = .dispatching }
        try work.journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
            $0.rules["review"] = .ask
            $0.workerLimit = sameProject ? 2 : 1
            $0.jobs.append(second)
        }
        _ = await host.engine.setStatus(of: work.worker, to: .idle)
        await host.engine.dispatchManager(only: work.id)
        if !sameProject { await host.engine.dispatchManager(only: second.id) }
        let busy = try work.journal.read()
        try #require(busy.jobs.map(\.phase) == [.ownerHold, sameProject ? .dispatching : .running])
        try #require(busy.jobs[0].candidate == work.tree.head && busy.jobs[0].approvedReview == nil)
        await #expect(throws: ManagerIssue.busy) {
            try await host.engine.manage(.continueJob(work.id), revision: busy.revision)
        }
        try #require(try work.journal.read() == busy)
        let started = sameProject ? 1 : 2
        #expect(try host.store.sessions().count == started)
        let free = try await host.engine.manage(.cancel(second.id), revision: busy.revision)
        _ = try await host.engine.manage(.continueJob(work.id), revision: free.revision)
        try #require(await eventually { (try? work.journal.read().jobs.first?.phase) == .review })
        let approved = try work.journal.read().jobs[0]
        #expect(approved.approvedReview == true && approved.candidate == work.tree.head && approved.reviewer != nil)
        #expect(try host.store.sessions().count == started + 1)
    }

    @Test(.realProcesses) func handbackCannotReclaimAWorkerAfterDelegationIsForbidden() async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        try await host.engine.managerOwnerInput(work.worker)
        let held = try work.journal.read()
        let restricted = try await host.engine.manage(.policy(.delegate, .forbidden, project: nil), revision: held.revision)
        await #expect(throws: ManagerIssue.stale) {
            try await host.engine.manage(.continueJob(work.id), revision: held.revision)
        }
        await #expect(throws: ManagerIssue.ineligible) {
            try await host.engine.manage(.continueJob(UUID()), revision: restricted.revision)
        }
        await #expect(throws: ManagerIssue.ineligible) {
            try await host.engine.manage(.continueJob(work.id), revision: restricted.revision)
        }
        #expect(try work.journal.read() == restricted)
        #expect(restricted.owners[work.worker] == .assisted)
    }

    @Test(.realProcesses, arguments: [false, true])
    func cancellationInterruptsOnlyTheManagedTurnAndIgnoresALateVerdict(reviewing: Bool) async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let active = reviewing ? try await work.review() : work.worker
        let agent = try #require(host.agents.agent(of: active))
        let before = try work.journal.read()
        let cancelled = try await host.engine.manage(.cancel(work.id), revision: before.revision)
        #expect(agent.calls.interrupts == 1)
        if reviewing {
            #expect(host.agents.agent(of: work.worker)?.calls.interrupts == 0)
            await work.verdict(active, pass: true)
        } else {
            _ = await host.engine.setStatus(of: active, to: .idle)
        }
        await host.engine.dispatchManager()
        #expect(try work.journal.read() == cancelled)
        #expect(cancelled.jobs.first?.phase == .cancelled && cancelled.jobs.first?.worker == work.worker)
        #expect(try BoardStore(store: host.store).plan(work.id)?.goal.status == .active)
        #expect(try host.store.sessions().count == (reviewing ? 2 : 1))
    }

    @Test(.realProcesses) func aQueuedCorrectionDoesNotCountAsANewTurnOrRetry() async throws {
        let worker = ComposeAgent()
        let drivers = ComposeDrivers([worker])
        let host = try EngineHarness(timeline: DriveScripts.timeline(), codexPath: "/fixture/codex",
                                     git: { EngineHarness.realGit($0) }, drivers: drivers.drivers)
        defer { host.cleanup() }
        let work = try await Assignment(host, agent: .codex)
        #expect(worker.calls.inputs.first?.text.contains("standalone test command") == true)
        let reviewer = try await work.review()
        #expect(try host.session(reviewer)?.agent == .claude)
        await work.verdict(reviewer, pass: false)
        worker.receipt = .queued
        await host.engine.dispatchManager()
        let blocked = try work.journal.read()
        #expect(blocked.jobs.first?.phase == .blocked && blocked.jobs.first?.reason?.contains("uncertain") == true)
        #expect(blocked.jobs.first?.attempt == 1 && blocked.jobs.first?.previousReviewers == [reviewer])
        await host.engine.dispatchManager()
        #expect(worker.calls.inputs.count == 2 && drivers.launched.count == 2)
    }

    @Test func correctionNeedsEvidenceStrictlyAfterTheTurnBoundary() {
        let boundary = Date(timeIntervalSince1970: 100)
        func check(_ offset: Double) -> TimelineItem {
            let tool = ToolCall(toolUseId: "test", name: "Shell", summary: "swift test", status: .succeeded, summaryIsWhole: true)
            return TimelineItem(id: "test", at: boundary.addingTimeInterval(offset), kind: .toolCall(tool))
        }
        #expect(!HostEngine.hasSuccessfulTests([check(-1), check(0)], after: boundary))
        #expect(HostEngine.hasSuccessfulTests([check(1)], after: boundary))
    }

    @Test func anInvalidCheckoutObservationIsDistinctFromAStreamedUpdate() {
        let call = ToolCall(toolUseId: "test", name: "Shell", summary: "swift test", status: .running, summaryIsWhole: true)
        #expect(call.foregroundDirectory == nil)
        #expect(call.observedIn("relative").foregroundDirectory == "")
        #expect(call.observedIn("/" + String(repeating: "x", count: 4096)).foregroundDirectory == "")
    }

    enum RejectedTest: CaseIterable {
        case oldTurn, dirtyCheckout, failedWrite
    }

    @Test(.realProcesses, arguments: RejectedTest.allCases)
    func aCorrectionCannotEarnAReceiptFromStaleOrUnfinishedTests(_ fault: RejectedTest) async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let reviewer = try await work.review()
        await work.verdict(reviewer, pass: false)
        await host.engine.dispatchManager()
        let job = try #require(try work.journal.read().jobs.first)
        try #require(job.attempt == 1 && job.phase == .running)
        let boundary = try #require(job.evidenceAfter)
        let time = boundary.addingTimeInterval(fault == .oldTurn ? 0 : 1)
        let checkout = try #require(try host.store.launchRecord(sessionId: work.worker)?.workingDirectory)
        let sha = work.tree.head
        for status in [ToolCall.Status.running, .succeeded] {
            if status == .succeeded {
                if fault == .dirtyCheckout { try work.tree.write("index.txt", "modified during test") }
                if fault == .failedWrite { try host.breakUpdates("manager_test_runs") }
            }
            let tool = ToolCall(toolUseId: "next", name: "Bash", summary: "/bin/pwd -P && swift test",
                                status: status, summaryIsWhole: true).observedIn(checkout)
            let item = TimelineItem(id: "next", at: time, kind: .toolCall(tool))
            await host.engine.handle(.item(item), from: work.worker)
            #expect(try !work.journal.hasTestEvidence(job, checkout: checkout, commit: sha, tool: "next"))
        }
    }

    @Test(.realProcesses, arguments: [false, true])
    func missingOrSensitiveReviewTextCannotTriggerACorrection(missing: Bool) async throws {
        let host = try harness()
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let reviewer = try await work.review()
        if missing {
            await work.timeline.remove(sessionId: reviewer)
        } else {
            let item = TimelineItem(id: "final", at: host.clock.now, kind: .assistantText(text: "token=example-value"))
            await work.timeline.seed(sessionId: reviewer, history: [item])
        }
        _ = await host.engine.setStatus(of: reviewer, to: .idle)
        await host.engine.dispatchManager()
        let job = try #require(try work.journal.read().jobs.first)
        #expect(job.phase == .blocked && job.reason?.contains("review sign-off") == true && job.attempt == 0)
        #expect(host.agents.agent(of: work.worker)?.calls.sends.count == 1)
    }

    @Test func invalidCommandsDoNotChangeTheJournalOrPublishPartialAssignments() async throws {
        let host = try EngineHarness(agents: StubPool())
        defer { host.cleanup() }
        try host.prepareTelegramProject()
        let off = try await host.admitManagerFixture()
        let task = ManagerTask(project: host.projectPath, objective: "Check index boundaries", agent: .claude)
        let journal = ManagerJournal(store: host.store)
        let client = ClientOutbox(studioApp: true)
        _ = await host.engine.handle(.manageSupervisor(.inspect, revision: off.revision), client: client)
        for command in [ManagerCommand.stop, .assignList([task])] {
            await #expect(throws: ManagerIssue.unavailable) {
                try await host.engine.manage(command, revision: off.revision)
            }
        }
        let active = try await host.engine.manage(.enable, revision: off.revision)
        let forward = ManagerTask(project: host.projectPath, objective: "Next step", agent: .claude, after: [2])
        let empty = ManagerTask(project: host.projectPath, objective: "   ", agent: .codex)
        for command in [ManagerCommand.enable, .resume, .assignList([task, task]), .assignList([task, forward]),
                        .assignList([task, empty]), .cancel(UUID()), .policy(.updates, .ask, project: host.projectPath),
                        .policy(.delegate, .ask, project: host.base.path), .limit(0), .schedule(morning: 16, evening: 12)] {
            await #expect(throws: ManagerIssue.invalid) {
                try await host.engine.manage(command, revision: active.revision)
            }
        }
        await #expect(throws: ManagerIssue.restricted) {
            try await host.engine.manage(.policy(.review, .notify, project: host.base.path), revision: active.revision)
        }
        await #expect(throws: ManagerIssue.ineligible) {
            try await host.engine.manage(.transfer(session: "lost", to: .managed), revision: active.revision)
        }
        #expect(try journal.read() == active)
        let paused = try await host.engine.manage(.pause, revision: active.revision)
        await #expect(throws: ManagerIssue.invalid) {
            try await host.engine.manage(.pause, revision: active.revision)
        }
        let disabled = try await host.engine.manage(.disable, revision: paused.revision)
        #expect(await received(client) == [.managerState(active), .managerState(paused), .managerState(disabled)])
        #expect(try host.store.sessions().isEmpty)
    }

    @Test func aFullQueuePreservesPrerequisitesAndRefusesAPartialList() async throws {
        let host = try EngineHarness(agents: StubPool())
        defer { host.cleanup() }
        try host.prepareTelegramProject()
        let admitted = try await host.admitManagerFixture()
        let journal = ManagerJournal(store: host.store)
        var jobs = (0..<32).map { ManagerAssignment(project: host.projectPath, objective: "Task \($0)", agent: .claude) }
        for i in jobs.indices { jobs[i].phase = .ownerHold }
        jobs[0].phase = .complete
        jobs[1].phase = .cancelled
        jobs[2].phase = .queued
        jobs[2].prerequisites = [jobs[0].id, jobs[3].id]
        let full = try journal.edit(expected: admitted.revision, event: "fixture", at: host.clock.now) {
            $0.mode = .active
            $0.jobs = jobs
        }
        let first = ManagerTask(project: host.projectPath, objective: "First task", agent: .claude)
        let second = ManagerTask(project: host.projectPath, objective: "Second task", agent: .claude)
        await #expect(throws: ManagerIssue.full) {
            try await host.engine.manage(.assignList([first, second]), revision: full.revision)
        }
        #expect(try journal.read() == full)
        let next = try await host.engine.manage(.assignList([first]), revision: full.revision)
        #expect(next.jobs.count == 32 && next.jobs.first == jobs[0] && next.jobs.last?.objective == first.objective)
        #expect(!next.jobs.contains(jobs[1]) && next.jobs.contains(jobs[2]))
        try #require(await eventually { (try? journal.read().jobs.last?.phase) == .blocked })
        #expect(try journal.read().jobs[1].phase == .queued)
    }

    enum StartupChange: CaseIterable {
        case commit, dirt, workerMode, revoke, cancel
    }

    private final class SuspendedGit: ProcessRunning {
        let gate = PathGate()
        let remainingStatusReads = Mutex<Int?>(nil)

        func run(_ executable: URL, _ args: [String], stdin: Data?) async throws -> ProcessResult {
            if args.contains("status"), remainingStatusReads.withLock({ remaining in
                guard let count = remaining else { return false }
                remaining = count - 1
                return count == 0
            }) { await gate.pass() }
            return try await RealGitRunner().run(executable, args, stdin: stdin)
        }
    }

    @Test(.realProcesses) func aNewReviewTurnSupersedesFeedbackDuringTheCorrectionCheck() async throws {
        let reader = SuspendedGit()
        let host = try EngineHarness(timeline: DriveScripts.timeline(), git: {
            GitService(hostRoot: $0, tools: GitFixture.tools(), reader: reader)
        }, agents: StubPool())
        defer { host.cleanup() }
        let work = try await Assignment(host)
        let reviewer = try await work.review()
        await work.verdict(reviewer, pass: false)
        // The second check validates the commit again before forwarding feedback.
        reader.remainingStatusReads.withLock { $0 = 1 }
        let dispatch = Task { await host.engine.dispatchManager() }
        defer { reader.gate.open() }
        try #require(await eventually { reader.gate.arrived > 0 })
        _ = await host.engine.setStatus(of: reviewer, to: .working)
        reader.gate.open()
        await dispatch.value
        let job = try #require(try work.journal.read().jobs.first)
        #expect(job.phase == .blocked && job.attempt == 0)
        #expect(host.agents.agent(of: work.worker)?.calls.sends.count == 1)
    }

    @Test(.realProcesses, arguments: [false, true])
    func reviewRechecksTheWorkerAndCallerAfterGitYields(ownerTakeover: Bool) async throws {
        let reader = SuspendedGit()
        let host = try EngineHarness(timeline: DriveScripts.timeline(), git: {
            GitService(hostRoot: $0, tools: GitFixture.tools(), reader: reader)
        }, agents: StubPool())
        defer { host.cleanup() }
        let work = try await Assignment(host)
        _ = await host.engine.setStatus(of: work.worker, to: .idle)
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let grant = MCPGrant(publicKey: key, role: .manager, project: host.projectPath,
                             expires: Int(host.clock.now.timeIntervalSince1970) + 3600)
        _ = try await host.engine.manage(.mcp(.enroll(grant)), revision: work.journal.read().revision)
        reader.remainingStatusReads.withLock { $0 = 0 }
        let dispatch = Task { await host.engine.mcpReply(to: .call(.review, ["assignment_id": work.id.uuidString]), key: key) }
        defer { reader.gate.open() }
        try #require(await eventually { reader.gate.arrived > 0 })
        if ownerTakeover {
            try await host.engine.managerOwnerInput(work.worker)
        } else {
            _ = try await host.engine.manage(.mcp(.revoke(grant.id)), revision: work.journal.read().revision)
        }
        let changed = try work.journal.read()
        reader.gate.open()
        _ = await dispatch.value
        #expect(try work.journal.read() == changed)
        #expect(changed.jobs.first?.phase == (ownerTakeover ? .ownerHold : .running))
        #expect(try host.store.sessions().map(\.id) == [work.worker])
    }

    @Test(.realProcesses, arguments: StartupChange.allCases)
    func reviewStartupCannotDeliverAPromptAfterTheTargetChanges(_ change: StartupChange) async throws {
        let starting = Mutex(false)
        let gate = PathGate()
        let host = try EngineHarness(sessionPath: {
            if starting.withLock({ $0 }) { await gate.pass() }
            return nil
        }, timeline: DriveScripts.timeline(), codexPath: "/fixture/codex", git: { EngineHarness.realGit($0) },
        agents: StubPool())
        defer { host.cleanup() }
        let work = try await Assignment(host)
        _ = await host.engine.setStatus(of: work.worker, to: .idle)
        starting.withLock { $0 = true }
        let launch = Task { await host.engine.dispatchManager() }
        defer { gate.open() }
        try #require(await eventually { gate.arrived > 0 })
        let dispatch = try work.journal.read()
        let reviewer = try #require(dispatch.jobs.first?.reviewer)
        try #require(dispatch.jobs.first?.phase == .dispatching)
        switch change {
        case .commit, .dirt:
            try work.tree.write("index.txt", "superseded")
            if change == .commit { try work.tree.commitAll() }
        case .workerMode:
            #expect(await host.engine.setSessionMode(.plan, of: work.worker).isEmpty)
        case .revoke:
            _ = try await host.engine.manage(.policy(.review, .forbidden, project: nil), revision: dispatch.revision)
        case .cancel:
            _ = try await host.engine.manage(.cancel(work.id), revision: dispatch.revision)
        }
        gate.open()
        await launch.value
        let driver = try #require(host.agents.agent(of: reviewer))
        #expect(driver.calls.sends.isEmpty && driver.calls.stops == 1)
        #expect(try work.journal.read().jobs.first?.phase == (change == .cancel ? .cancelled : .blocked))
        #expect(try host.store.sessions().map(\.id) == [work.worker])
        #expect(try work.tree.git("show", "HEAD:index.txt") == (change == .commit ? "superseded" : "local candidate"))
    }

    @Test func aFailedWriteOrUndeliveredAnswerCannotGrantTheNextTestRequest() async throws {
        let host = try EngineHarness(agents: StubPool(), rules: RuleEngine(
            policy: Policy(allowCommands: [], escalateCommands: []), home: HostEngine.noHome))
        defer { host.cleanup() }
        try host.prepareTelegramProject()
        let admitted = try await host.admitManagerFixture()
        let session = try await host.start()
        let stub = try #require(host.agents.agent(of: session))
        let journal = ManagerJournal(store: host.store)
        try journal.edit(expected: admitted.revision, event: "fixture", at: host.clock.now) {
            $0.mode = .active
            $0.owners[session] = .assisted
        }
        let request = Asked.bash("swift test", cwd: host.projectPath)
        let (answer, row) = try await pendingRequest(host, request: request, session: session)
        defer { answer.cancel() }
        #expect(await host.engine.managerTestAuthority(row) == nil)
        try journal.edit(expected: nil, event: "fixture", at: host.clock.now) { $0.rules["tests"] = .notify }
        let notes = LogCollector()
        await host.engine.setManagerNotifier { notes.onLog($0) }
        try host.breakUpdates("decisions")
        await host.engine.dispatchManager()
        #expect(try host.store.decision(id: row.id)?.status == .pending)
        #expect(stub.calls.answers.isEmpty)
        try host.store.withDatabase { try $0.execute("DROP TRIGGER fail_update_decisions") }
        stub.answerFailure = .timedOut("write")
        await host.engine.dispatchManager()
        let fresh = try #require(try host.store.pendingDecisions().first)
        #expect(fresh.id != row.id && fresh.ruleReason == ApprovalBroker.reaskedReason)
        stub.answerFailure = nil
        await host.engine.dispatchManager()
        #expect(try host.store.pendingDecisions() == [fresh])
        #expect(stub.calls.answers.isEmpty && notes.all.isEmpty)
        _ = await host.engine.handle(.decide(id: fresh.id, verdict: .deny, message: nil))
        #expect(await answer.value.verdict == .deny)
    }

    @Test func anUnreadableInboxDoesNotScheduleOrAuthorizeAnAction() async throws {
        try await withHarness { host in
            let journal = ManagerJournal(store: host.store)
            let state = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) { $0.mode = .active }
            try host.store.withDatabase { try $0.execute("ALTER TABLE decisions RENAME TO inaccessible") }
            await host.engine.dispatchManager()
            #expect(try journal.read() == state)
            #expect(try host.store.sessions().isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aDeferredOwnerTakeoverHoldsTheRecoveredAssignment(reviewing: Bool) async throws {
        try await withHarness { host in
            let worker = try await host.start()
            let reviewer = try await host.start(mode: .plan)
            let target = reviewing ? reviewer : worker
            var job = ManagerAssignment(project: host.projectPath, objective: "Check index", agent: .claude)
            job.worker = worker
            job.reviewer = reviewer
            job.phase = .review
            let grant = MCPGrant(publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
                                 role: .worker, project: job.project, assignment: job.id, session: worker,
                                 expires: Int(host.clock.now.timeIntervalSince1970) + 3600)
            let journal = ManagerJournal(store: host.store)
            let active = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.jobs = [job]
                $0.owners = [worker: .managed, reviewer: .managed]
                $0.mcpClients = [grant]
            }
            // Only the journal body is damaged. The separate intervention
            // table must preserve ownership when the previous body returns.
            let saved = String(decoding: try JSONEncoder().encode(active), as: UTF8.self)
            try host.store.withDatabase { try $0.execute("UPDATE manager_state SET body='{'") }
            try await host.engine.managerOwnerInput(target)
            try host.store.withDatabase { try $0.execute("UPDATE manager_state SET body=?", [.text(saved)]) }
            let recovered = try journal.read()
            #expect(recovered.revision != active.revision && recovered.owners[target] == .assisted)
            #expect(recovered.jobs.first?.phase == .ownerHold)
            #expect(recovered.jobs.first?.reason == "Owner intervened during Manager recovery.")
            #expect(recovered.mcpClients == (reviewing ? [grant] : []))
            await #expect(throws: ManagerIssue.stale) {
                try await host.engine.manage(.cancel(active.jobs[0].id), revision: active.revision)
            }
            let paused = try await host.engine.manage(.pause, revision: recovered.revision)
            #expect(try journal.read() == paused)
            #expect(paused.revision != recovered.revision && paused.jobs == recovered.jobs)
        }
    }

    @Test func anOversizedJournalEditCannotConsumeADeferredTakeover() async throws {
        try await withHarness { host in
            let journal = ManagerJournal(store: host.store)
            let worker = try await host.start()
            try journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.owners[worker] = .managed
                var job = ManagerAssignment(project: host.projectPath, objective: "Check", agent: .claude)
                job.worker = worker
                job.phase = .running
                $0.jobs = [job]
            }
            try journal.deferTakeover(worker)
            let held = try journal.read()
            #expect(held.owners[worker] == .assisted)
            #expect(throws: ManagerIssue.full) {
                try journal.edit(expected: held.revision, event: "oversized edit", at: host.clock.now) { state in
                    for index in 1...5500 { state.owners[DriveScripts.sessionId(index)] = .managed }
                }
            }
            #expect(try journal.read() == held)
            let stopped = try await host.engine.manage(.stop, revision: held.revision)
            #expect(stopped.mode == .stopped && stopped.owners[worker] == .assisted)
        }
    }

    @Test func staleRecoveryControlsKeepActivityAndAuthorityIntact() async throws {
        try await withHarness { host in
            let journal = ManagerJournal(store: host.store)
            let initial = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.learned = ["Agreement · use the checklist"]
            }
            let state = try journal.edit(expected: initial.revision, event: "metadata missing", at: host.clock.now) {
                $0.memoryDetails = [:]
            }
            for command in [ManagerCommand.acknowledgeUpdate(UUID()), .forget(1), .pinMemory(0, true)] {
                await #expect(throws: ManagerIssue.stale) {
                    try await host.engine.manage(command, revision: state.revision)
                }
            }
            #expect(try await host.engine.manage(.inspect, revision: initial.revision) == state)
            #expect(!state.recentEvents.contains(ManagerCommand.inspect.event))
        }
    }

    @Test func aReplacedLaunchClaimAndAMissingAdmissionDoNotAcquireOwnership() async throws {
        try await withHarness { host in
            let other = try host.makeFolder("projects/other/.git/objects")
            let path = URL(fileURLWithPath: other).deletingLastPathComponent().deletingLastPathComponent().path
            try Data().write(to: URL(fileURLWithPath: path + "/.git/HEAD"))
            let job = ManagerAssignment(project: path, objective: "Check index", agent: .claude)
            let request = HostEngine.NewSession(projectPath: path, prompt: job.objective, mode: .rules, agent: .claude,
                                                model: nil, effort: nil, isolation: .worktree, assignment: job.id)
            let engine = host.engine
            let journal = ManagerJournal(store: host.store)
            let initial = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) { $0.mode = .active }
            #expect(await engine.managerProject(request) == nil)
            let scan = try await engine.manage(.inventory(.scanFolder(path)), revision: initial.revision)
            let folder = try #require(scan.inventory?.resources.first { $0.path == path })
            let admitted = try await engine.manage(.inventory(.admit(folder.id, provider: true)), revision: scan.revision)
            #expect(await engine.managerProject(request)?.path == path)
            let session = try host.addSession().inProject(path)
            await #expect(throws: ManagerIssue.stale) { try await engine.recordManagerSession(session, request: request) }
            #expect(try journal.read() == admitted)
            #expect(await !engine.managerMayLaunch(request, session: session))
        }
    }

    @Test func aFailedPlanAndARevokedProjectCannotStartWorkers() async throws {
        try await withHarness { host in
            try host.prepareTelegramProject()
            let admitted = try await host.admitManagerFixture()
            let journal = ManagerJournal(store: host.store)
            var parent = ManagerAssignment(project: host.projectPath, objective: "Check index", agent: .claude)
            parent.phase = .complete
            var child = ManagerAssignment(project: host.projectPath, objective: "Check counts", agent: .claude)
            child.prerequisites = [parent.id]
            let other = ManagerAssignment(project: host.base.path, objective: "Other project", agent: .codex)
            try journal.edit(expected: admitted.revision, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.jobs = [parent, child, other]
            }
            let board = BoardStore(store: host.store)
            _ = try board.board()
            try host.breakTable("supervisor_goals")
            await host.engine.dispatchManager()
            let jobs = try journal.read().jobs
            #expect(jobs.map(\.phase) == [.complete, .blocked, .blocked])
            #expect(jobs[1].reason == "Could not verify the assignment or its worktree.")
            #expect(jobs[2].reason == ManagerIssue.restricted.rawValue)
            #expect(try board.plan(child.id) == nil)
            #expect(try host.store.sessions().isEmpty)
        }
    }

    enum LinkFailure: CaseIterable {
        case write, revision, pause
    }

    @Test(.realProcesses, arguments: LinkFailure.allCases)
    func anInterruptedBoardLinkAfterStartingDoesNotLaunchADuplicateWorker(_ failure: LinkFailure) async throws {
        let agent = ComposeAgent()
        let drivers = ComposeDrivers([agent])
        let host = try EngineHarness(timeline: DriveScripts.timeline(), git: { EngineHarness.realGit($0) },
                                     drivers: drivers.drivers)
        defer { host.cleanup() }
        _ = try HostEngineReviewTests.repository(host)
        let admitted = try await host.admitManagerFixture()
        let journal = ManagerJournal(store: host.store)
        let board = BoardStore(store: host.store)
        _ = try board.board()
        switch failure {
        case .write:
            try host.breakUpdates("supervisor_steps")
        case .revision:
            agent.whileSending = {
                _ = try? journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                    $0.jobs[0].boardRevision = nil
                }
            }
        case .pause:
            agent.whileSending = { _ = try? await host.engine.manage(.pause, revision: admitted.revision) }
        }
        try journal.edit(expected: admitted.revision, event: "fixture", at: host.clock.now) {
            $0.mode = .active
            $0.jobs = [ManagerAssignment(project: host.projectPath, objective: "Check index", agent: .claude)]
        }
        await host.engine.dispatchManager()
        agent.whileSending = nil
        if failure == .pause {
            let paused = try journal.read()
            try #require(paused.mode == .paused && paused.jobs.first?.phase == .dispatching)
            _ = try await host.engine.manage(.resume, revision: paused.revision)
            try #require(await eventually { (try? journal.read().jobs.first?.phase) == .blocked })
        }
        let job = try #require(try journal.read().jobs.first)
        let reason = failure == .pause ? "Interrupted launch" : "Board link failed"
        #expect(job.phase == .blocked && job.reason?.contains(reason) == true)
        let worker = try #require(job.worker)
        await host.engine.dispatchManager()
        #expect(agent.calls.inputs.count == 1 && drivers.launched.count == 1)
        #expect(try board.plan(job.id)?.steps.first?.sessionId == (failure == .pause ? worker : nil))
        #expect(try host.store.sessions().map(\.id) == [worker])
    }

    @Test(.realProcesses) func aPauseFromTheWorkerNoticeStopsTheRestOfTheTick() async throws {
        let host = try harness()
        defer { host.cleanup() }
        _ = try HostEngineReviewTests.repository(host)
        let admitted = try await host.admitManagerFixture()
        let journal = ManagerJournal(store: host.store)
        let state = try journal.edit(expected: admitted.revision, event: "fixture", at: host.clock.now) {
            $0.mode = .active
            $0.rules["delegate"] = .notify
            $0.jobs = ["One", "Two"].map { ManagerAssignment(project: host.projectPath, objective: $0, agent: .claude) }
        }
        let engine = host.engine
        await engine.setManagerNotifier { _ in
            _ = try? await engine.manage(.pause, revision: state.revision)
        }
        await engine.dispatchManager()
        await engine.setManagerNotifier { _ in }
        let paused = try journal.read()
        #expect(paused.mode == .paused && paused.jobs.map(\.phase) == [.running, .queued])
        let worker = try #require(paused.jobs.first?.worker)
        _ = await engine.setStatus(of: worker, to: .waitingOnMe)
        _ = try await engine.manage(.resume, revision: paused.revision)
        await engine.dispatchManager()
        #expect(try journal.read().jobs == paused.jobs)
        let current = try journal.read()
        _ = try await engine.manage(.policy(.delegate, .forbidden, project: nil), revision: current.revision)
        try #require(await eventually { (try? journal.read().jobs.map(\.phase)) == [.blocked, .blocked] })
        #expect(try host.store.sessions().map(\.id) == [worker])
        #expect(host.agents.agent(of: worker)?.calls.sends.count == 1)
    }
}

import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// Only Git runs in a real temporary checkout. Both agents and Telegram are
/// in-process fixtures. No remote, model, key or live worker is involved.
@Suite(.timeLimit(.minutes(2))) struct AlfredReviewTests {
    enum Outcome: CaseIterable {
        case interrupted, dirty, rejected, changedBeforeConfirmation, changedDuringReview
    }

    @Test(.realProcesses, arguments: Outcome.allCases)
    func reviewAuthorityFollowsTheCandidateThroughoutHandoff(_ outcome: Outcome) async throws {
        let timeline = DriveScripts.timeline()
        let pool = StubPool()
        let host = try EngineHarness(timeline: timeline, codexPath: "/fixture/codex", git: { EngineHarness.realGit($0) },
                                     review: ChangeReview(tools: GitFixture.tools()), agents: pool)
        defer { host.cleanup() }
        let original = try HostEngineReviewTests.repository(host)
        let base = original.head
        let journal = ManagerJournal(store: host.store)
        let admitted = try await host.admitManagerFixture()
        let notices = LogCollector()
        let alerts = LogCollector()
        await host.engine.setManagerNotifier { notices.onLog($0) }
        await host.engine.setManagerUrgent { alerts.onLog($0) }
        let enabled = try journal.edit(expected: admitted.revision, event: "fixture", at: host.clock.now) {
            $0.mode = .active
            $0.rules["delegate"] = .notify
            $0.rules["review"] = outcome == .changedDuringReview ? .notify : .ask
        }
        let command = ManagerCommand.assign(project: host.projectPath, objective: "Check gallery indexing", agent: .claude)
        _ = try await host.engine.manage(command, revision: enabled.revision)
        try #require(await eventually { notices.all.contains { $0.contains("Worker") } })
        let job = try #require(try journal.read().jobs.first)
        let worker = try #require(job.worker)
        let directory = try #require(try host.store.launchRecord(sessionId: worker)?.workingDirectory)
        let tree = GitRepo.existing(URL(fileURLWithPath: directory))
        try tree.write("index.txt", "first")
        if outcome != .dirty { try tree.commitAll() }
        let first = tree.head
        _ = await host.engine.setStatus(of: worker, to: outcome == .interrupted ? .interrupted : .idle)
        await host.engine.dispatchManager()

        switch outcome {
        case .dirty, .interrupted:
            let reason = outcome == .dirty ? "clean local commit" : "stopped unexpectedly"
            #expect(try journal.read().jobs.first?.phase == .blocked)
            #expect(await eventually { alerts.all.contains { $0.contains(reason) } })
            #expect(try host.store.sessions().count == 1)
        case .rejected, .changedBeforeConfirmation:
            let held = try #require(try journal.read().jobs.first)
            try #require(held.phase == .ownerHold && held.candidate == first && held.reviewer == nil)
            #expect(alerts.all.count == 1 && alerts.all.first?.contains(first.prefix(12)) == true)
            let approval = try await host.telegramCard("/continue \(job.id)", showing: [
                "independent review", String(first.prefix(20)), String(first.dropFirst(20)), job.objective
            ])
            if outcome == .rejected {
                let current = try journal.read()
                _ = try await host.engine.manage(.policy(.review, .forbidden, project: nil), revision: current.revision)
                _ = await host.engine.handleTelegram(approval)
                #expect(try journal.read().jobs.first == held)
            } else {
                try tree.write("index.txt", "second")
                try tree.commitAll()
                let second = tree.head
                #expect(first != second)
                _ = await host.engine.handleTelegram(approval)
                try #require(await eventually { (try? journal.read().jobs.first?.candidate) == second })
                let waiting = try #require(try journal.read().jobs.first)
                #expect(waiting.phase == .ownerHold && waiting.approvedReview == nil && waiting.reviewer == nil)
                #expect(try host.store.sessions().count == 1)
                let fresh = try await host.telegramCard("/continue \(job.id)", showing: [
                    String(second.prefix(20)), String(second.dropFirst(20))
                ])
                _ = await host.engine.handleTelegram(fresh)
                try #require(await eventually { (try? journal.read().jobs.first?.phase) == .review })
                _ = await host.engine.handleTelegram(fresh)
                #expect(try journal.read().jobs.first?.candidate == second)
                #expect(try host.store.sessions().count == 2)
            }
        case .changedDuringReview:
            try #require(await eventually { notices.all.contains { $0.contains("Reviewer") } })
            let reviewer = try #require(try journal.read().jobs.first?.reviewer)
            try tree.write("index.txt", "unexpected change")
            try tree.commitAll()
            let reply = TimelineItem(id: "old-review", at: host.clock.now, kind: .assistantText(text: "REVIEW PASS \(first)"))
            await timeline.seed(sessionId: reviewer, history: [reply])
            _ = await host.engine.setStatus(of: reviewer, to: .idle)
            await host.engine.dispatchManager()
            let blocked = try #require(try journal.read().jobs.first)
            #expect(blocked.phase == .blocked && blocked.reason?.contains("commit changed") == true)
        }
        #expect(original.head == base)
    }
}

import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct ReleaseSessionLaunchTests {
    @Test(arguments: [false, true])
    func aPlanRevisedBeforeLaunchCannotStartAnAgent(duringMark: Bool) async throws {
        try await withHarness { h in
            try h.prepareTelegramProject()
            let admitted = try await h.admitManagerFixture()
            let journal = ManagerJournal(store: h.store)
            let board = BoardStore(store: h.store)
            var job = ManagerAssignment(project: h.projectPath, objective: "Check index", agent: .claude)
            let draft = PlanDraft(goalId: nil, goalTitle: job.objective, projectPath: job.project,
                                  steps: [DraftStep(title: "Implement", workflow: .implement)], baseRevision: nil)
            let plan = try board.save(draft, id: job.id, at: h.clock.now)
            job.goal = job.id
            job.boardRevision = plan.goal.revision
            job.phase = .dispatching
            try journal.edit(expected: admitted.revision, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.jobs = [job]
            }
            if duringMark {
                // Simulate the board changing as the supervisor's authorship mark is saved.
                // This targets the last check before the driver starts without racing tasks.
                try h.store.rawDatabase.execute(TimelineAuthorStore.schema)
                try h.store.rawDatabase.execute("""
                    CREATE TRIGGER revise_plan AFTER INSERT ON timeline_authors BEGIN
                        UPDATE supervisor_goals SET revision = revision + 1;
                    END
                    """)
            } else {
                try board.setGoal(job.id, status: .done, follows: nil)
            }
            let request = HostEngine.NewSession(projectPath: job.project, prompt: job.objective, mode: .rules,
                                                agent: job.agent, model: nil, effort: nil, isolation: .sameCheckout,
                                                assignment: job.id)
            #expect(await h.engine.startSession(request).isStartFailure())
            #expect(try board.plan(job.id)?.goal.revision == plan.goal.revision + 1)
            #expect(try journal.read().jobs.first?.worker != nil)
            #expect(try h.store.sessions().isEmpty)
            #expect(h.recorder.specs.isEmpty)
        }
    }

    @Test func aReviewedOwnerActionWarnsBeforeHoldingAnAssignment() async throws {
        try await withHarness { h in
            let id = try await h.start()
            let row = try #require(try h.session(id))
            var job = ManagerAssignment(project: h.projectPath, objective: "Check index", agent: .claude)
            job.worker = id
            job.phase = .running
            let journal = ManagerJournal(store: h.store)
            let state = try journal.edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                $0.jobs = [job]
                $0.owners[id] = .managed
            }
            let preview = try await h.engine.prepareSessionAction(.rename("Owner check"), row: row, state: state)
            #expect(preview.summary.contains("assignment on hold"))
            #expect(try journal.read() == state)
            let changed = try await h.engine.manage(.session(preview.review), revision: state.revision)
            #expect(changed.jobs.first?.phase == .ownerHold)
            #expect(changed.control(of: row) == .assisted)
            #expect(try h.session(id)?.title == "Owner check")
        }
    }
}

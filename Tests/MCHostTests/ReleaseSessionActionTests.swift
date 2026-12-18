import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct ReleaseSessionActionTests {
    @Test func unavailableAndInvalidActionsDoNotConsumeARevision() async throws {
        try await withHarness { h in
            let id = try await h.start()
            let row = try #require(try h.session(id))
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let refused: [(AlfredSessionReview.Operation, ManagerIssue)] = [
                (.command(.export), .unsupportedAction), (.restart, .unsupportedAction),
                (.decision(UUID(), allow: true), .stale), (.transfer(.managed), .invalid),
                (.interrupt, .ineligible), (.resume, .ineligible), (.send("@file", queue: false), .ineligible),
                (.command(.stopTask(id: "../task")), .invalid), (.rename("  extra spaces  "), .invalid),
                (.permission(.rules), .invalid), (.command(.compact(instructions: "extra")), .invalid)
            ]
            for (operation, reason) in refused {
                await #expect(throws: reason) {
                    try await h.engine.prepareSessionAction(operation, row: row, state: state)
                }
            }
            #expect(try ManagerJournal(store: h.store).read() == state)
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }

    @Test func aForkPreviewRequiresTheNativeFeatureAndNoItemOverride() async throws {
        let h = try EngineHarness(codexPath: "/fixture/codex", agents: StubPool())
        defer { h.cleanup() }
        let id = try await h.start(agent: .codex)
        let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
        let row = try #require(try h.session(id))
        await h.engine.enableCodexFork()
        let preview = try await h.engine.prepareSessionAction(.command(.fork(itemId: nil)), row: row, state: state)
        #expect(preview.summary.contains("Fork the current conversation?"))
        await #expect(throws: ManagerIssue.invalid) {
            try await h.engine.prepareSessionAction(.command(.fork(itemId: "other")), row: row, state: state)
        }
        #expect(try h.store.sessions().count == 1)
    }

    @Test func anOwnerInterruptionIsConfirmedOnlyOnce() async throws {
        try await withHarness { h in
            let id = try await h.start(prompt: "Inspect this change")
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let row = try #require(try h.session(id))
            let preview = try await h.engine.prepareSessionAction(.interrupt, row: row, state: state)
            #expect(h.agents.agent(of: id)?.calls.interrupts == 0)
            _ = try await h.engine.manage(.session(preview.review), revision: state.revision)
            await #expect(throws: ManagerIssue.stale) {
                try await h.engine.manage(.session(preview.review), revision: state.revision)
            }
            #expect(h.agents.agent(of: id)?.calls.interrupts == 1)
        }
    }

    @Test func anApprovalOnlyAppliesToItsOwnSession() async throws {
        try await withHarness { h in
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let other = try await h.start()
            let (answer, request) = try await pendingRequest(h)
            defer { answer.cancel() }
            let row = try #require(try h.session(request.sessionId))
            let wrong = try #require(try h.session(other))
            let state = try ManagerJournal(store: h.store).read()
            let operation = AlfredSessionReview.Operation.decision(request.id, allow: true)
            await #expect(throws: ManagerIssue.stale) {
                try await h.engine.prepareSessionAction(operation, row: wrong, state: state)
            }
            let preview = try await h.engine.prepareSessionAction(operation, row: row, state: state)
            #expect(preview.summary.contains("Allow once"))
            _ = try await h.engine.manage(.session(preview.review), revision: state.revision)
            #expect(try h.decision(request.id)?.status == .allowed)
            #expect(h.agents.agent(of: other)?.calls.answers.isEmpty == true)
        }
    }

    @Test func anExportChecksFreshHistoryAndWritesOnlyAfterConfirmation() async throws {
        let timeline = DriveScripts.timeline()
        let h = try EngineHarness(timeline: timeline, agents: StubPool())
        defer { h.cleanup() }
        let id = try await h.start()
        let row = try #require(try h.session(id))
        let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
        await timeline.seed(sessionId: id, history: [
            TimelineItem(id: "m", at: h.clock.now, kind: .assistantText(text: "Reviewed the patch"))
        ])
        try h.store.setTitle("Changed", sessionId: id)
        await #expect(throws: ManagerIssue.stale) {
            try await h.engine.prepareSessionAction(.command(.export), row: row, state: state)
        }
        let current = try #require(try h.session(id))
        let preview = try await h.engine.prepareSessionAction(.command(.export), row: current, state: state)
        let name = SessionExport.fileName(sessionId: id, at: h.clock.now)
        let file = URL(fileURLWithPath: h.projectPath).appendingPathComponent(".octopod/exports/" + name)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        _ = try await h.engine.manage(.session(preview.review), revision: state.revision)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Reviewed the patch"))
        try h.store.removeSession(id: id)
        await #expect(throws: ManagerIssue.stale) {
            try await h.engine.prepareSessionAction(.command(.export), row: current, state: state)
        }
    }

    @Test func aReviewedResumeStartsAnInterruptedSession() async throws {
        try await withHarness { h in
            let id = try await h.start()
            await h.engine.stopAgent(of: id)
            _ = await h.engine.setStatus(of: id, to: .interrupted)
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let row = try #require(try h.session(id))
            let preview = try await h.engine.prepareSessionAction(.resume, row: row, state: state)
            _ = try await h.engine.manage(.session(preview.review), revision: state.revision)
            #expect(await eventually { await h.status(id) == .idle })
            #expect(h.recorder.specs.count == 2)
        }
    }

    @Test func reviewedSettingsReachTheDriverAndSurviveRestart() async throws {
        let agent = ComposeAgent()
        let listed = AgentModelOption(id: "sonnet", label: "Sonnet", efforts: ["low", "high"], defaultEffort: "low")
        agent.greeting = [.catalog(SessionCatalog(sessionId: "x", commands: [], agents: [], models: [listed], modes: [.rules], mcp: []))]
        let drivers = ComposeDrivers([agent])
        try await withLifecycle(drivers: drivers.drivers) { h in
            #expect(await h.engine.handle(.startSession(projectPath: h.projectPath, prompt: nil, agent: .claude)).isStarted)
            let id = try #require(try h.store.sessions().first?.id)
            try #require(await eventually { await h.engine.supervisorSessionState(sessionId: id)?.models == ["sonnet"] })
            let initial = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let row = try #require(try h.store.sessions().first)
            for invalid in [AlfredSessionReview.Operation.model("unknown"), .effort("too high")] {
                await #expect(throws: ManagerIssue.invalid) {
                    try await h.engine.prepareSessionAction(invalid, row: row, state: initial)
                }
            }
            let actions: [(AlfredSessionReview.Operation, String)] = [
                (.model("sonnet"), "Switch model to sonnet"), (.effort("high"), "Set reasoning effort to high"),
                (.restart, "Restart the agent")
            ]
            for (operation, label) in actions {
                let state = try ManagerJournal(store: h.store).read()
                let current = try #require(try h.store.sessions().first)
                let card = try await h.engine.prepareSessionAction(operation, row: current, state: state)
                #expect(card.summary.contains(label))
                _ = try await h.engine.manage(.session(card.review), revision: state.revision)
            }
            #expect(agent.calls.applied == [.model("sonnet"), .effort("high")])
            #expect(agent.calls.stops == 1)
            #expect(h.recorder.specs.last?.model == "sonnet")
            #expect(h.recorder.specs.last?.effort == "high")
        }
    }
}

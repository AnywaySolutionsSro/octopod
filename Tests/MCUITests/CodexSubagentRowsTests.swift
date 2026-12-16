import Foundation
import MCProtocol
import Testing
@testable import MCUI

/// CDX3: Codex's subagents as the host reports them: an `Agent` call each, and while it runs
/// a background agent naming that call. Each is one row; the inspector shows the live ones,
/// the Agents view all of them; none stops alone.
@MainActor
struct CodexSubagentRowsTests {
    typealias F = AgentsFixtures
    let sent = SentMessages()
    static let names = ["/root/app_review", "/root/geometry_review", "/root/audit_review"]

    static func call(_ index: Int, status: ToolCall.Status = .running, durationMs: Int? = nil) -> TimelineItem {
        TimelineItem(id: "call_\(index)", at: Fixtures.ago(60), kind: .toolCall(ToolCall(
            toolUseId: "call_\(index)", name: "Agent", summary: names[index], detail: status == .running ? nil : "Done.",
            status: status, durationMs: durationMs)))
    }

    static func task(_ index: Int) -> BackgroundTaskInfo {
        BackgroundTaskInfo(
            id: "01a223fb-0000-7000-8000-00000000001\(index)", kind: .agent, summary: names[index], startedAt: Fixtures.ago(60),
            toolUseId: "call_\(index)")
    }

    static func session(status: SessionStatus, tasks: [BackgroundTaskInfo]) -> SessionInfo {
        F.session(F.codexId, status: status, tasks: tasks, agent: .codex)
    }

    @Test func threeLiveSubagentsThenThreeFinishedOnes() throws {
        let running = [Self.call(0), Self.call(1), Self.call(2)]
        let model = F.model(
            sessions: [Self.session(status: .working, tasks: [Self.task(0), Self.task(1), Self.task(2)])], shown: F.codexId,
            items: running, sent: sent)
        let rows = model.agentRows(for: F.codexId)
        #expect(rows.map(\.title) == ["Ship the gallery grid"] + Self.names)
        #expect(rows.dropFirst().allSatisfy { $0.kind == .task(.agent) && $0.state == .running && $0.stop == nil })
        #expect(rows[1].opening == .capsule(stripId: try #require(model.timelines[F.codexId]?.agentCalls.first?.stripId), itemId: "call_0"))
        #expect(InspectorAgents(rows).live.count == 3)
        // Each subagent counts once, though it is a running call and a live task.
        #expect(model.runningAgents(in: F.codexId) == 3)
        // Idle with them still at work: "3 in background".
        model.apply(.event(seq: 2, .sessionUpdated(Self.session(status: .idle, tasks: [Self.task(0), Self.task(1), Self.task(2)]))))
        #expect(try #require(model.shownSession).backgroundTasks.count == 3)

        // They end: the host's list empties and each call ends; one was interrupted.
        model.apply(.timeline(sessionId: F.codexId, items: [
            Self.call(0, status: .succeeded, durationMs: 9_000), Self.call(1, status: .succeeded, durationMs: 9_000),
            Self.call(2, status: .failed, durationMs: 9_000),
        ], reset: true))
        model.apply(.event(seq: 3, .sessionUpdated(Self.session(status: .idle, tasks: []))))
        let ended = model.agentRows(for: F.codexId)
        #expect(ended.dropFirst().map(\.state) == [.done, .done, .failed])
        let inspector = InspectorAgents(ended)
        #expect(inspector.live.isEmpty && inspector.finished == 3 && inspector.finishedText == "3 finished")
        #expect(model.runningAgents(in: F.codexId) == 0)
    }

    @Test func onlyClaudeStopsABackgroundAgentAlone() {
        #expect(AgentRows.stopsAlone(.agent, agent: .claude))
        #expect(AgentRows.stopsAlone(.shell, agent: .codex))
        #expect(!AgentRows.stopsAlone(.agent, agent: .codex))
        // A Codex task without its call opens nothing.
        let record = AgentTaskRecord(id: "t", kind: .shell, summary: "npm run dev", firstSeen: Fixtures.now, endedAt: nil)
        #expect(AgentRows.task(record, agent: .codex, stops: [], now: Fixtures.now).opening == .none)
    }
}

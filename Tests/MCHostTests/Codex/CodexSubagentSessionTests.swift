import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// CDX3: a `CodexSession` tells its live subagents as background agents, after its terminals;
/// it refuses to stop one alone, and forgets them with their thread.
@Suite(.timeLimit(.minutes(2))) struct CodexSubagentSessionTests {
    typealias H = CodexHarness
    typealias S = CodexStep
    typealias C = CodexCommandsTests
    static let subagent = "01a223fb-0000-7000-8000-000000000011"

    static func activity(_ id: String, _ kind: String) -> AgentScript.Step {
        S.note("item/completed", [
            "item": ["type": "subAgentActivity", "id": .string(id), "kind": .string(kind), "agentThreadId": .string(subagent), "agentPath": "/root/app_review"],
            "threadId": .string(H.thread), "turnId": "turn-1",
        ])
    }

    static func isBackground(_ event: AgentEvent) -> Bool {
        if case .background = event { true } else { false }
    }

    @Test func aLiveSubagentIsABackgroundAgentUntilItEnds() async throws {
        let one: JSONValue = ["data": [["processId": "proc-1", "command": "sleep 60"]]]
        let harness = try await H.started([], then: [
            Self.activity("call_app", "started"),
            S.expect("thread/backgroundTerminals/clean"), S.reply([:]), S.expect("thread/backgroundTerminals/list"), S.reply(one),
            // The subagent ends while the second clean waits for its list.
            S.expect("thread/backgroundTerminals/clean"), S.reply([:]), Self.activity("done-1", "completed"),
            S.expect("thread/backgroundTerminals/list"), S.reply(one),
        ])
        let agent = BackgroundTaskInfo(
            id: Self.subagent, kind: .agent, summary: "/root/app_review", startedAt: CodexMapping.t0, toolUseId: "call_app")
        #expect(await harness.events.wait { $0.contains(.background([agent])) })
        // Codex has no request that stops one subagent: nothing is asked of it.
        await #expect(throws: AgentFailure.refused(CodexSession.subagentStopRefusal)) {
            _ = try await harness.session.perform(.stopTask(id: Self.subagent))
        }
        _ = try await harness.session.perform(.cleanBackground)
        _ = try await harness.session.perform(.cleanBackground)
        // The terminals come first, the subagents after them; an ended subagent leaves.
        let shell = BackgroundTaskInfo(id: "proc-1", kind: .shell, summary: "sleep 60", startedAt: CodexMapping.t0)
        #expect(await harness.events.wait { $0.last(where: Self.isBackground) == .background([shell]) })
        #expect(harness.events.all.filter(Self.isBackground) == [.background([agent]), .background([shell, agent]), .background([shell])])
        #expect(!harness.methods.contains("thread/backgroundTerminals/terminate"))
    }

    @Test func aNewConversationForgetsTheOldThreadsSubagents() async throws {
        let harness = try await H.started([], then: [Self.activity("call_app", "started")] + C.cleaned + [
            S.expect("thread/start"), S.reply(C.opened(C.next)),
        ])
        #expect(await harness.events.wait { $0.contains(where: Self.isBackground) })
        #expect(try await harness.session.perform(.newConversation) == .done)
        #expect(await harness.events.wait { $0.last(where: Self.isBackground) == .background([]) })
    }
}

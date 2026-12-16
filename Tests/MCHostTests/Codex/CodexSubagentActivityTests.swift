import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// CDX3: Codex's newer subagents, reported only by `subAgentActivity` items. Each one is one
/// `Agent` row and, while it runs, a background agent; its first end is its only end. The
/// fixture `codex/lines-subagents-v2.jsonl` is constructed, not recorded.
struct CodexSubagentActivityTests {
    typealias M = CodexMapping
    let t0 = M.t0
    static let app = "01a223fb-0000-7000-8000-000000000011"
    static let names = ["/root/app_review", "/root/geometry_review", "/root/audit_review"]

    private func openedMapper() -> CodexEventMapper {
        var mapper = CodexEventMapper(sessionId: "s1")
        _ = mapper.threadOpened(["thread": ["id": .string(M.thread)], "model": "gpt-6.3"], mode: .rules, subscription: nil)
        _ = mapper.map(M.notification("turn/started", ["threadId": .string(M.thread), "turn": ["id": "turn-1"]]), at: t0)
        return mapper
    }

    private func activity(
        _ id: String, _ kind: String, thread: String = app, path: String = "/root/app_review"
    ) -> JSONRPCMessage {
        M.notification("item/completed", [
            "item": ["type": "subAgentActivity", "id": .string(id), "kind": .string(kind), "agentThreadId": .string(thread), "agentPath": .string(path)],
            "threadId": .string(M.thread),
        ])
    }

    private func calls(_ events: [AgentEvent]) -> [ToolCall] {
        events.compactMap(\.codexToolCall)
    }

    /// The acceptance turn: three subagents run at once, end once each, and a repeated end
    /// adds nothing.
    @Test func threeSubagentsAreThreeRowsThatEndOnce() throws {
        var mapper = openedMapper()
        let messages = try CodexFixture.messages("lines-subagents-v2")
        var events: [[AgentEvent]] = []
        var liveAfterStarts = -1
        for (index, message) in messages.enumerated() {
            events.append(mapper.map(message, at: t0 + TimeInterval(index)))
            if index == 6 { liveAfterStarts = mapper.liveSubagents.count }
        }
        #expect(liveAfterStarts == 3)
        let started = events[1...6].flatMap(calls)
        #expect(started.map(\.summary) == Self.names)
        #expect(started.allSatisfy { $0.name == CodexEventMapper.agentTool && $0.status == .running })
        // Every row is an `Agent` call: there is no notice line at all.
        #expect(!events.joined().contains { if case .item(let item) = $0, case .notice = item.kind { true } else { false } })
        // Tokens and the last message of a subagent's own thread land on its row.
        #expect(calls(events[8]).map(\.tokens) == [5_200])
        #expect(calls(events[9]).map(\.detail) == ["The app target builds; two warnings."])
        // Each completed ends its row once, with how long it ran; the start item twice is one end.
        let ended = events[10...15].flatMap(calls)
        #expect(ended.map(\.toolUseId) == ["call_app", "call_geo", "call_audit"])
        #expect(ended.map(\.status) == [.succeeded, .succeeded, .succeeded])
        #expect(ended.map(\.durationMs) == [9_000, 9_000, 9_000])
        #expect(ended.first?.detail == "The app target builds; two warnings." && ended.first?.tokens == 5_200)
        #expect(mapper.liveSubagents.isEmpty)
        // A follow-up and the second end of the same subagent add no line and change nothing.
        #expect(events[17].isEmpty && events[18].isEmpty)
        // The turn's end does not touch them; the wait is an `Agents` call.
        #expect(calls(events[19]).isEmpty)
        #expect(calls(events[16]).map(\.name) == [CodexEventMapper.collabTool])
        let agentRows = Set(events.joined().compactMap(\.codexToolCall).filter { $0.name == CodexEventMapper.agentTool }.map(\.toolUseId))
        #expect(agentRows.count == 3)
    }

    @Test func liveSubagentsAreBackgroundAgentsNamingTheirRows() {
        var mapper = openedMapper()
        _ = mapper.map(activity("call_app", "started"), at: t0)
        let usage = M.notification("thread/tokenUsage/updated", ["threadId": .string(Self.app), "tokenUsage": ["total": ["totalTokens": 40]]])
        _ = mapper.map(usage, at: t0 + 1)
        #expect(mapper.liveSubagents == [BackgroundTaskInfo(
            id: Self.app, kind: .agent, summary: "/root/app_review", startedAt: t0, toolUseId: "call_app", tokens: 40)])
    }

    @Test func aSubagentOutlivesItsTurnButNotTheProcess() {
        var mapper = openedMapper()
        _ = mapper.map(activity("call_app", "started"), at: t0)
        let turnEnd = mapper.map(M.notification("turn/completed", [
            "threadId": .string(M.thread), "turn": ["id": "turn-1", "status": "completed"],
        ]), at: t0 + 1)
        #expect(calls(turnEnd).isEmpty && mapper.liveSubagents.count == 1)
        let exit = calls(mapper.processEnded(M.crashed, at: t0 + 3))
        #expect(exit.map(\.status) == [.failed] && exit.map(\.detail) == [CodexEventMapper.closedDetail])
        #expect(exit.map(\.durationMs) == [3_000])
        #expect(mapper.liveSubagents.isEmpty)
    }

    @Test func anInterruptedSubagentFailsAndKeepsItsMessage() {
        var mapper = openedMapper()
        _ = mapper.map(activity("call_app", "started"), at: t0)
        let ended = calls(mapper.map(activity("stop-1", "interrupted"), at: t0 + 2))
        #expect(ended.map(\.status) == [.failed] && ended.map(\.detail) == [CodexEventMapper.interruptedDetail])
        // Its later completion is not a second end.
        #expect(mapper.map(activity("done-1", "completed"), at: t0 + 3).isEmpty)
    }

    @Test func anEndWithoutAStartIsARowOfItsOwnThatEndsOnce() {
        var mapper = openedMapper()
        let ended = calls(mapper.map(activity("done-1", "completed", path: ""), at: t0))
        #expect(ended.map(\.toolUseId) == ["done-1"] && ended.map(\.status) == [.succeeded])
        #expect(ended.map(\.summary) == [CodexEventMapper.unnamedSubagent])
        #expect(mapper.map(activity("done-2", "completed"), at: t0).isEmpty)
        // A start that comes after its end opens nothing either.
        #expect(mapper.map(activity("call_app", "started"), at: t0).isEmpty)
        #expect(mapper.liveSubagents.isEmpty)
    }

    @Test func aSecondStartOrAnIdOfAnotherKindOpensNothing() {
        var mapper = openedMapper()
        _ = mapper.map(activity("call_app", "started"), at: t0)
        #expect(mapper.map(activity("call_again", "started"), at: t0).isEmpty)
        _ = mapper.map(M.notification("item/completed", [
            "item": ["type": "agentMessage", "id": "taken", "text": "hi"], "threadId": .string(M.thread),
        ]), at: t0)
        #expect(mapper.map(activity("taken", "started", thread: "other"), at: t0).isEmpty)
        #expect(mapper.map(activity("taken", "completed", thread: "other-2"), at: t0).isEmpty)
        #expect(mapper.map(activity("u1", "somethingNew"), at: t0).isEmpty)
    }

    @Test func aSubagentsOwnThreadShowsOnlyItsMessages() {
        var mapper = openedMapper()
        _ = mapper.map(activity("call_app", "started"), at: t0)
        func own(_ item: JSONValue, thread: String = Self.app) -> [AgentEvent] {
            mapper.map(M.notification("item/completed", ["item": item, "threadId": .string(thread)]), at: t0 + 1)
        }
        let message: JSONValue = ["type": "agentMessage", "id": "m1", "text": "Found it.\u{1B}[31m"]
        #expect(calls(own(message)).map(\.detail) == ["Found it."])
        #expect(own(message).isEmpty)
        #expect(own(["type": "agentMessage", "id": "m2", "text": "  "]).isEmpty)
        #expect(own(M.command("c1", status: "completed")).isEmpty)
        #expect(own(message, thread: "01a223fb-0000-7000-8000-0000000000ff").isEmpty)
        #expect(mapper.map(M.notification("item/started", ["item": message, "threadId": .string(Self.app)]), at: t0).isEmpty)
        // A spawn call's thread (the older subagents) keeps its prompt as its detail.
        let spawn: JSONValue = [
            "type": "collabAgentToolCall", "id": "s1", "tool": "spawnAgent", "status": "completed", "senderThreadId": .string(M.thread),
            "receiverThreadIds": ["01a223fb-0000-7000-8000-000000000022"],
        ]
        _ = mapper.map(M.notification("item/completed", ["item": spawn, "threadId": .string(M.thread)]), at: t0)
        #expect(own(message, thread: "01a223fb-0000-7000-8000-000000000022").isEmpty)
        // An end after the message keeps the message.
        #expect(calls(mapper.map(activity("done", "completed"), at: t0 + 2)).map(\.detail) == ["Found it."])
    }

    @Test func historyShowsSubagentsDone() {
        var mapper = CodexEventMapper(sessionId: "s1")
        let turn: JSONValue = ["id": "turn-0", "items": [
            ["type": "subAgentActivity", "id": "call_app", "kind": "started", "agentThreadId": .string(Self.app), "agentPath": "/root/app_review"],
            ["type": "subAgentActivity", "id": "done-1", "kind": "completed", "agentThreadId": .string(Self.app), "agentPath": "/root/app_review"],
        ]]
        let rows = mapper.history([turn], at: t0)
        #expect(rows.map(\.id) == ["call_app"])
        #expect(rows.compactMap(\.toolCall).map(\.status) == [.succeeded])
        #expect(mapper.liveSubagents.isEmpty)
    }

    @Test func aSubagentForgottenToMakeRoomIsClosed() {
        var mapper = openedMapper()
        for index in 0..<CodexEventMapper.maxSpawnedAgents {
            _ = mapper.map(activity("call-\(index)", "started", thread: "sub-\(index)"), at: t0)
        }
        #expect(mapper.liveSubagents.count == CodexEventMapper.maxSpawnedAgents)
        let newcomer = calls(mapper.map(activity("call-new", "started", thread: "sub-new"), at: t0 + 1))
        #expect(newcomer.map(\.toolUseId) == ["call-0", "call-new"])
        #expect(newcomer.map(\.status) == [.failed, .running])
        #expect(mapper.liveSubagents.count == CodexEventMapper.maxSpawnedAgents)
        // An ended one forgotten says nothing.
        _ = mapper.map(activity("end-1", "completed", thread: "sub-1"), at: t0 + 2)
        for index in 0..<2 {
            _ = mapper.map(activity("more-\(index)", "started", thread: "more-\(index)"), at: t0 + 3)
        }
        #expect(!mapper.spawned.entries.contains { $0.key == "sub-1" })
    }

    @Test func aRunTooLongHasNoDuration() {
        var mapper = openedMapper()
        _ = mapper.map(activity("call_app", "started"), at: t0)
        let late = t0 + TimeInterval(CodexEventMapper.maxDurationMs / 1_000 + 1)
        #expect(calls(mapper.map(activity("done", "completed"), at: late)).map(\.durationMs) == [nil])
    }

    @Test func forgettingSubagentsLeavesTheSpawnCalls() {
        var mapper = openedMapper()
        _ = mapper.map(activity("call_app", "started"), at: t0)
        let spawn: JSONValue = [
            "type": "collabAgentToolCall", "id": "s1", "tool": "spawnAgent", "status": "completed", "senderThreadId": .string(M.thread),
            "receiverThreadIds": ["01a223fb-0000-7000-8000-000000000022"],
        ]
        _ = mapper.map(M.notification("item/completed", ["item": spawn, "threadId": .string(M.thread)]), at: t0)
        mapper.forgetSubagents()
        #expect(mapper.liveSubagents.isEmpty)
        #expect(mapper.spawned.entries.map(\.key) == ["01a223fb-0000-7000-8000-000000000022"])
    }
}

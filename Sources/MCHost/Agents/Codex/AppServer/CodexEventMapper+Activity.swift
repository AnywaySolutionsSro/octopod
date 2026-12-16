import Foundation
import MCProtocol

/// Codex's newer subagents (multi-agent v2, CDX3). Codex no longer sends a `spawnAgent` call
/// for them: it reports each one with `subAgentActivity` items on the parent's thread, keyed
/// by the subagent's thread (`agentThreadId`). Each subagent is one `Agent` row, the row of
/// its `started` item, which later reports change in place: the timeline gets one line per
/// subagent, and the Agents view a row with its name, state, timing, tokens and last message.
///
/// - `started` opens the row, running. A second `started` for the same thread is ignored.
/// - The first `completed` or `interrupted` ends it, with how long it ran. Codex reports
///   `completed` each time one of the subagent's turns ends, so a subagent woken again by a
///   follow-up (`interacted`) reports it again: every report after the first end adds no
///   line and changes nothing. A `wait_agent` call is only an `Agents` row: it never ends one.
/// - `interacted` (a message or follow-up sent to it) shows nothing.
/// - An end for a thread with no known start is a row of its own, already ended.
/// - Read from history, a row is never running: Codex may not keep the end, so a subagent
///   read there is shown done.
/// - The row is not closed with its turn: a subagent may outlive it. It is closed as failed
///   only when the process ends, or when the table forgets it to make room.
/// - The subagent's own thread is otherwise not shown, but its completed `agentMessage`
///   becomes the row's detail, and its token reports its count (`subagentTokens`).
extension CodexEventMapper {
    static let activityStarted = "started"
    static let activityCompleted = "completed"
    static let activityInterrupted = "interrupted"
    static let unnamedSubagent = "subagent"
    static let interruptedDetail = "Interrupted"
    static let closedDetail = "Stopped: Codex ended before it finished"

    mutating func subagentActivity(_ item: CodexSubAgentActivity, at now: Date) -> [AgentEvent] {
        switch item.kind {
        case Self.activityStarted: subagentStarted(item, at: now)
        case Self.activityCompleted: subagentEnded(item, failed: false, at: now)
        case Self.activityInterrupted: subagentEnded(item, failed: true, at: now)
        default: []
        }
    }

    /// The subagents still at work, oldest first, as background agents: an idle session with
    /// one is not finished. Each names its row (`toolUseId`); the id is its thread.
    var liveSubagents: [BackgroundTaskInfo] {
        let live = spawned.entries.filter { $0.value.isActivity && $0.value.call.status == .running }
        return live.prefix(BackgroundTaskInfo.maxTasks).map { entry in
            BackgroundTaskInfo(
                id: entry.key, kind: .agent, summary: entry.value.call.summary, startedAt: entry.value.at,
                toolUseId: entry.value.callId, tokens: entry.value.call.tokens)
        }
    }

    /// Every subagent still at work, closed as failed: the process is gone.
    mutating func closeSubagents(at now: Date) -> [AgentEvent] {
        spawned.entries.filter { $0.value.isActivity && $0.value.call.status == .running }.flatMap { entry in
            endSubagent(entry.key, entry.value, status: .failed, detail: Self.closedDetail, at: now)
        }
    }

    /// The session left the thread: its subagents are no longer followed.
    mutating func forgetSubagents() {
        for entry in spawned.entries where entry.value.isActivity {
            spawned.remove(entry.key)
        }
    }

    /// A message of a subagent's own thread: its last completed `agentMessage` is its row's
    /// detail. Anything else of that thread says nothing.
    mutating func subagentMessage(_ params: JSONValue) -> [AgentEvent] {
        guard let thread = WireField.id(params, "threadId"), var spawn = spawned.value(thread), spawn.isActivity,
              let raw = params["item"], case .agentMessage(let message)? = CodexThreadItem.decode(raw),
              let text = Self.text(message.text, maxBytes: CodexShown.detailBytes), text != spawn.call.detail
        else { return [] }
        spawn.call = Self.rebuilt(spawn.call, detail: text)
        spawned.set(thread, spawn)
        return show(spawn.callId, .tool, .toolCall(spawn.call), final: spawn.call.status != .running, at: spawn.at)
    }

    private mutating func subagentStarted(_ item: CodexSubAgentActivity, at now: Date) -> [AgentEvent] {
        guard spawned.value(item.agentThreadId) == nil, accepts(item.id, as: .tool) else { return [] }
        let call = ToolCall(
            toolUseId: item.id, name: Self.agentTool, summary: Self.subagentName(item), status: readingHistory ? .succeeded : .running)
        return remember(item.agentThreadId, CodexSpawn(callId: item.id, at: now, call: call, isActivity: true))
            + show(item.id, .tool, .toolCall(call), final: call.status != .running, at: now)
    }

    /// The first end of a subagent ends its row; any later one changes nothing.
    private mutating func subagentEnded(_ item: CodexSubAgentActivity, failed: Bool, at now: Date) -> [AgentEvent] {
        let detail = failed ? Self.interruptedDetail : nil
        if let spawn = spawned.value(item.agentThreadId) {
            guard spawn.isActivity, spawn.call.status == .running else { return [] }
            return endSubagent(item.agentThreadId, spawn, status: failed ? .failed : .succeeded, detail: detail, at: now)
        }
        guard accepts(item.id, as: .tool) else { return [] }
        let call = ToolCall(
            toolUseId: item.id, name: Self.agentTool, summary: Self.subagentName(item), detail: detail,
            status: failed ? .failed : .succeeded)
        return remember(item.agentThreadId, CodexSpawn(callId: item.id, at: now, call: call, isActivity: true))
            + show(item.id, .tool, .toolCall(call), final: true, at: now)
    }

    /// Ends a running subagent's row: its status, how long it ran, and `detail` unless its
    /// message is already there.
    private mutating func endSubagent(
        _ thread: String, _ spawn: CodexSpawn, status: ToolCall.Status, detail: String?, at now: Date
    ) -> [AgentEvent] {
        let ended = Self.ended(spawn, status: status, detail: detail, at: now)
        spawned.set(thread, ended)
        return show(ended.callId, .tool, .toolCall(ended.call), final: true, at: ended.at)
    }

    /// Keeps a subagent; one forgotten to make room that still ran is closed as failed.
    private mutating func remember(_ thread: String, _ spawn: CodexSpawn) -> [AgentEvent] {
        guard let forgotten = spawned.set(thread, spawn)?.value, forgotten.isActivity, forgotten.call.status == .running
        else { return [] }
        let ended = Self.ended(forgotten, status: .failed, detail: Self.closedDetail, at: spawn.at)
        return show(ended.callId, .tool, .toolCall(ended.call), final: true, at: ended.at)
    }

    private static func ended(_ spawn: CodexSpawn, status: ToolCall.Status, detail: String?, at now: Date) -> CodexSpawn {
        var spawn = spawn
        let ran = max(0, now.timeIntervalSince(spawn.at)) * 1_000
        let call = spawn.call
        spawn.call = ToolCall(
            toolUseId: call.toolUseId, name: call.name, summary: call.summary, detail: call.detail ?? detail, status: status,
            durationMs: ran <= Double(maxDurationMs) ? Int(ran.rounded()) : nil, tokens: call.tokens)
        return spawn
    }

    /// The subagent's path as Codex names it (`/root/app_review`).
    private static func subagentName(_ item: CodexSubAgentActivity) -> String {
        let name = CodexShown.line(item.agentPath, maxLength: CodexShown.nameLength)
        return name.isEmpty ? unnamedSubagent : name
    }
}

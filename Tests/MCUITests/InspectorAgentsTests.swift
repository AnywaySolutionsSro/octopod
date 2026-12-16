import Foundation
import MCProtocol
import Testing
@testable import MCUI

/// AGT1: the inspector's Agents part lists only the subagents and tasks still at work; the
/// finished ones stay in the Agents view, reached by "N finished".
struct InspectorAgentsTests {
    func row(_ id: String, kind: AgentRow.Kind = .subagent, state: AgentRow.State) -> AgentRow {
        AgentRow(
            id: id, kind: kind, title: id, state: state, startedAt: nil, elapsed: nil, steps: nil,
            opening: .none, stop: nil, stopNote: nil)
    }

    @Test func aRowIsFinishedOnlyInAnEndState() {
        let finished: [AgentRow.State] = [.done, .failed, .stopped]
        let live: [AgentRow.State] = [.running, .waiting(shells: 1), .needsYou, .idle]
        #expect(finished.allSatisfy { row("r", state: $0).isFinished })
        #expect(live.allSatisfy { !row("r", state: $0).isFinished })
    }

    @Test func finishedRowsLeaveThePartAndAreCounted() {
        let rows = [
            row("main", kind: .main, state: .running),
            row("a", state: .done),
            row("b", state: .running),
            row("c", kind: .task(.shell), state: .stopped),
            row("d", kind: .task(.agent), state: .failed),
            row("e", kind: .task(.shell), state: .running),
        ]
        let agents = InspectorAgents(rows)
        #expect(agents.live.map(\.id) == ["b", "e"])
        #expect(agents.finished == 3)
        #expect(agents.countText == "2 running")
        #expect(agents.finishedText == "3 finished")
        #expect(agents.note == nil)
    }

    @Test func withNothingLiveThePartSaysSo() {
        let done = InspectorAgents([row("main", kind: .main, state: .idle), row("a", state: .done)])
        #expect(done.live.isEmpty)
        #expect(done.countText == nil)
        #expect(done.finishedText == "1 finished")
        #expect(done.note == InspectorAgents.noneRunning)
        let none = InspectorAgents([row("main", kind: .main, state: .idle)])
        #expect(none.finishedText == nil)
        #expect(none.note == InspectorAgents.empty)
    }

    /// PAR1: with a parallel limit the live rows are counted against it; finished ones never are.
    @Test func liveRowsAreCountedAgainstTheLimit() {
        let rows = [
            row("main", kind: .main, state: .running), row("a", state: .running), row("b", state: .needsYou),
            row("c", kind: .task(.shell), state: .done),
        ]
        let within = InspectorAgents(rows, limit: 4)
        #expect(within.countText == "2 of 4 running")
        #expect(within.overLimitNotice == nil)
        let over = InspectorAgents(rows, limit: 1)
        #expect(over.countText == "2 of 1 running")
        #expect(over.overLimitNotice?.contains("over this session’s limit of 1") == true)
        #expect(InspectorAgents(rows).overLimitNotice == nil)
        #expect(InspectorAgents([row("c", state: .done)], limit: 1).countText == nil)
    }
}

import Foundation

/// What the inspector's Agents part shows (AGT1): the subagents and background tasks still at
/// work, and how many have finished. A finished one (done, failed or stopped) leaves the part
/// as soon as it ends; the Agents view (⌘⇧A) keeps every row.
public struct InspectorAgents: Equatable, Sendable {
    static let empty = "No subagents or background tasks."
    static let noneRunning = "None running now."

    /// The subagents and tasks still at work, in the Agents view's order.
    public let live: [AgentRow]
    /// How many subagents and tasks have finished.
    public let finished: Int
    /// The session's parallel limit (PAR1); nil for none.
    public let limit: Int?

    /// From the Agents view's rows; the main agent is left out. `limit` is the session's
    /// parallel limit, which the live rows are counted against.
    public init(_ rows: [AgentRow], limit: Int? = nil) {
        let others = rows.filter { $0.kind != .main }
        live = others.filter { !$0.isFinished }
        finished = others.count - live.count
        self.limit = limit
    }

    /// The part's header count: "2 running", "2 of 4 running" with a parallel limit, or nil
    /// when none is.
    public var countText: String? {
        live.isEmpty ? nil : ParallelLimitsModel.count(live.count, limit: limit) + " running"
    }

    /// The notice for more live work than the limit (Octopod stops nothing); nil within it.
    public var overLimitNotice: String? {
        ParallelLimitsModel.overLimitNotice(running: live.count, limit: limit)
    }

    /// The link to the Agents view's finished rows: "3 finished", or nil for none.
    public var finishedText: String? {
        finished == 0 ? nil : "\(finished) finished"
    }

    /// The part's note when nothing is at work; nil while something is.
    public var note: String? {
        guard live.isEmpty else { return nil }
        return finished == 0 ? Self.empty : Self.noneRunning
    }
}

extension AgentRow {
    /// It has ended: done, failed or stopped.
    public var isFinished: Bool {
        switch state {
        case .done, .failed, .stopped: true
        case .running, .waiting, .needsYou, .idle: false
        }
    }
}

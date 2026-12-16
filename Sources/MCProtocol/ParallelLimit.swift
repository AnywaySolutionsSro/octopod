import Foundation

/// The most subagents and background tasks a session's agent is asked to run at the same
/// time (PAR1). A session gets its limit when it starts (`ClientMessage.startSession`,
/// `resumeConversation`) and keeps it: the host tells the agent the number when it launches
/// it, and the agent's own concurrency setting caps its subagents there. Nil everywhere
/// means no limit: Octopod tells the agent nothing and sets nothing.
public enum ParallelLimit {
    /// The limits a session can have.
    public static let range = 1...16

    public static func isValid(_ value: Int) -> Bool {
        range.contains(value)
    }
}

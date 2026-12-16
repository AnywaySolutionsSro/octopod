import Foundation

/// What a session's agent is told about its parallel limit (PAR1, `ParallelLimit`): the
/// number, and to fan independent work out up to it. Claude reads it appended to its system
/// prompt (`ClaudeLaunch`), Codex in its developer instructions (`CodexLaunch.config`).
enum ParallelPrompt {
    /// The first words of the text, so a reader of the prompt knows where it comes from.
    static let marker = "Octopod parallel limit:"

    /// The guidance for `limit` (in `ParallelLimit.range`).
    static func guidance(limit: Int) -> String {
        guard limit > 1 else {
            return marker + " run at most 1 subagent or background task at a time in this session."
                + " Do not start another one while one is running; do the work in order."
        }
        return marker + " run at most \(limit) subagents or background tasks at the same time in this session."
            + " When the work splits into independent parts (separate files, separate questions, separate checks),"
            + " fan it out: start up to \(limit) subagents or background tasks in parallel instead of doing the parts"
            + " one after another. Keep dependent steps in order, and never have more than \(limit) running at once."
    }
}

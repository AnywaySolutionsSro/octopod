import Foundation

/// One item of the conversation list: a row of the agent's timeline, or a `!` command run on
/// the Studio (CMD1, CMD2). The runs are this client's own; the host's timeline never holds
/// them, so the list places each one after the row that was newest when it was run
/// (`ShellRunView.after`) and the rows that came later follow it.
enum ConversationEntry: Equatable, Identifiable {
    case row(TimelineRow)
    case shell(ShellRunView)

    /// A run's id says it is a run, so it never meets a row's id: SwiftUI reports both in
    /// view by these ids (`ConversationList.rowsShown`).
    var id: String {
        switch self {
        case .row(let row): row.id
        case .shell(let run): Self.shellId(run.id)
        }
    }

    /// The timeline row, for what only rows have (the turn cursor, a strip's calls).
    var row: TimelineRow? {
        if case .row(let row) = self { row } else { nil }
    }

    static func shellId(_ runId: UUID) -> String {
        "shell:" + runId.uuidString
    }

    /// The rows with the runs among them, each run after its row, runs of one row in the
    /// order they were run. A run whose row is not drawn (above the window, set aside, or
    /// gone) or that came before any row goes first: it is older than the rows drawn.
    static func merge(_ rows: [TimelineRow], _ runs: [ShellRunView]) -> [ConversationEntry] {
        guard !runs.isEmpty else { return rows.entries }
        let drawn = Set(rows.map(\.id))
        var byRow: [String: [ShellRunView]] = [:]
        var first: [ShellRunView] = []
        for run in runs {
            if let after = run.after, drawn.contains(after) {
                byRow[after, default: []].append(run)
            } else {
                first.append(run)
            }
        }
        return first.map(ConversationEntry.shell)
            + rows.flatMap { [ConversationEntry.row($0)] + (byRow[$0.id] ?? []).map(ConversationEntry.shell) }
    }
}

extension Array where Element == TimelineRow {
    /// The rows as list entries, with no runs among them.
    var entries: [ConversationEntry] {
        map(ConversationEntry.row)
    }
}

import Foundation
import MCProtocol

/// `list_suggestions` (spec §17.5): what the quiet feed holds, so a chat can answer "what
/// needs my attention?". One line per item, urgency, kind and title, never the command an
/// item's card would run. A project's conversation lists only that project's items (S5).
enum SuggestionTools {
    static let listSuggestions = "list_suggestions"
    /// The most the list returns, in UTF-8 bytes.
    static let maxBytes = 6 << 10
    /// The longest title a line shows, in UTF-8 bytes.
    static let maxTitleBytes = 200

    static let group = SupervisorToolGroup(
        name: "suggestions", tools: all,
        guidance: "When the user asks what needs their attention, call \(listSuggestions): it lists the quiet suggestions "
            + "feed (updates, disk, clean-up, ideas). Filter by kind to reach categories missing from the first page. "
            + "Kinds include brewCask, brewFormula, npmGlobal, pnpmGlobal, pipUser, agentUpdate, agentUnsupported, "
            + "macOSUpdate, diskPressure, environment, cleanupReview, idea, stepReady, reviewReady and briefing. "
            + "For package updates, offer a Manager preview using /updates casks, "
            + "/updates formulae, /updates npm, /updates pnpm or /updates pip on its own final line. "
            + "Use only the requested category. The owner confirms the exact operations. Never claim execution from a preview.")

    static let all: [SupervisorTool] = [
        SupervisorTool(
            name: listSuggestions,
            description: "Visible suggestions. Project threads require project scope. With kind, page starts at 1 (20 items).",
            inputSchema: SupervisorTool.schema([
                "scope": .object(["type": .string("string"), "enum": .array([.string("all"), .string("project")])]),
                "kind": .object(["type": .string("string")]),
                "page": .object(["type": .string("integer"), "minimum": .number(1), "maximum": .number(50_000)]),
            ]),
            kinds: [.chat], needsProject: false, handler: .read(list(_:_:))),
    ]

    /// The feed of the run's scope as lines, within `maxBytes`, then how many were left out.
    @Sendable static func list(_ input: JSONValue, _ context: ToolContext) async -> Result<String, ToolRefusal> {
        let scope = input["scope"]?.stringValue ?? (context.isProjectThread ? "project" : "all")
        let projectPath: String?
        switch (scope, context.isProjectThread) {
        case ("all", false): projectPath = nil
        case ("project", true): projectPath = context.projectPath
        case ("project", false): return .failure(ToolRefusal("refused: this conversation is not about one project"))
        case ("all", true): return .failure(ToolRefusal("refused: a project's conversation lists only its own suggestions"))
        default: return .failure(ToolRefusal("refused: scope is all or project"))
        }
        let feed: (items: [Suggestion], more: Int)
        if input["kind"] != nil || input["page"] != nil {
            guard let raw = input["kind"]?.stringValue, let kind = Suggestion.Kind(rawValue: raw), kind != .unknown,
                  case .number(let number) = input["page"] ?? .number(1), let page = Int(exactly: number),
                  (1...50_000).contains(page) else { return .failure(ToolRefusal("refused: choose a kind and a positive page")) }
            guard let result = await context.reads.suggestionPage(projectPath, kind, page) else {
                return .failure(ToolRefusal("the suggestions feed is unavailable"))
            }
            feed = (result.items.filter { $0.kind == kind }, result.more)
        } else {
            feed = await context.reads.suggestions(projectPath)
        }
        // The read is the project's already; an item of another project is still never shown.
        let items = projectPath.map { path in feed.items.filter { $0.projectPath == path } } ?? feed.items
        return .success(text(items, more: feed.more))
    }

    /// One line per item while they fit in `maxBytes`, then "… and N more".
    static func text(_ items: [Suggestion], more: Int) -> String {
        var lines: [String] = []
        var bytes = 0
        // Room for the last line.
        let budget = maxBytes - 64
        for item in items {
            let line = "\(item.urgency.rawValue) · \(item.kind.rawValue) · "
                + SupervisorText.line(TextSanitizer.plain(item.title, maxLength: maxTitleBytes), maxBytes: maxTitleBytes)
            guard bytes + line.utf8.count + 1 <= budget else { break }
            lines.append(line)
            bytes += line.utf8.count + 1
        }
        let left = items.count - lines.count + min(max(more, 0), maxCounted)
        if lines.isEmpty { lines.append("(no suggestions)") }
        if left > 0 { lines.append("… and \(left) more") }
        return lines.joined(separator: "\n")
    }

    /// A count of items left out larger than this is shown as this.
    static let maxCounted = 1_000_000
}

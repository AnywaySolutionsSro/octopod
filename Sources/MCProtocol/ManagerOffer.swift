import Foundation

/// A proposal is never authority. Only this small grammar can populate an owner
/// preview. Project names in an offer must be resolved again before confirmation.
public enum ManagerOffer: Equatable, Sendable {
    case update(UpdateSelection)
    case assign(project: String, agent: AgentKind, objective: String)
    case list([ManagerTask])
    case remember(String)

    public var label: String {
        switch self {
        case .update(.casks): "Review Homebrew casks…"
        case .update(.formulae): "Review Homebrew formulae…"
        case .update(let scope): "Review \(scope.rawValue) updates…"
        case .assign: "Review assignment…"
        case .list: "Review plan…"
        case .remember: "Review memory…"
        }
    }

    public static func accepts(_ text: String) -> Bool {
        ["yes", "yes please", "do it", "go ahead", "run it", "please do", "proceed"].contains(
            text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!\n")))
    }

    private static let memoryPrefixes = [
        ("please remember that ", ""), ("remember that ", ""),
        ("we agreed that ", "Agreement · "), ("i prefer ", "Preference · ")
    ]

    private static func ownerLine(_ text: String) -> String {
        var line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.lowercased().hasPrefix("alfred, ") { line = String(line.dropFirst(8)) }
        return line
    }

    /// Validation failure must not turn a local memory edit into provider chat.
    /// A question such as "Remember that time we tried this?" stays conversational.
    public static func isMemoryStatement(_ text: String) -> Bool {
        // Fold whitespace only for routing. ownerMemory validates the original input.
        let folded = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let line = ownerLine(folded).lowercased()
        guard !line.hasSuffix("?") else { return false }
        // Include an incomplete request that ends at the prefix itself.
        let statement = line + " "
        return memoryPrefixes.contains { statement.hasPrefix($0.0) }
    }

    public static let invalidMemory = "I couldn’t save that. Use a short statement on one line, without links or code."

    /// Direct owner text only. Inferences from models and workers require review.
    public static func ownerMemory(_ text: String) -> String? {
        let line = ownerLine(text)
        guard !line.contains(where: \.isNewline), !line.contains("://"), !line.contains("`"),
              !line.contains("?"), line.utf8.count <= 480 else { return nil }
        let lower = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        switch lower {
        case "less sarcasm", "be less sarcastic", "no jokes": return "Voice: plain"
        case "less commentary during incidents", "keep incident updates short": return "Voice: brief incidents"
        case "walk me through incidents", "give me more detail during incidents": return "Voice: detailed incidents"
        case "more sarcasm", "be more sarcastic", "be sarcastic": return "Voice: dry"
        case "keep it short", "be more concise": return "Voice: concise"
        case "give me more detail", "be more detailed": return "Voice: detailed"
        case "be more direct", "lead with your recommendation": return "Voice: direct"
        case "be gentler", "be more diplomatic": return "Voice: diplomatic"
        case "no more running jokes", "stop making callbacks": return "Voice: no callbacks"
        case "bring back the running jokes": return "Voice: callbacks"
        default: break
        }
        for (prefix, type) in memoryPrefixes {
            if lower.hasPrefix(prefix) {
                let detail = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                guard detail.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
                return type + detail
            }
        }
        return nil
    }

    public static func proposalCommand(in reply: String) -> String? {
        let lines = reply.split(whereSeparator: \.isNewline)
        guard let last = lines.last else { return nil }
        let command: String
        if let header = lines.firstIndex(where: { line in
            line.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() == "/list"
        }) {
            guard lines[header] == "/list" else { return nil }
            command = lines[header...].joined(separator: "\n")
        } else {
            command = String(last)
        }
        guard command.hasPrefix("/"), direct(command) != nil else { return nil }
        return command
    }

    public static func proposed(in reply: String) -> Self? {
        proposalCommand(in: reply).flatMap(direct)
    }

    public static func taskList(_ lines: [String]) -> [ManagerTask]? {
        guard (1...12).contains(lines.count) else { return nil }
        var tasks = [ManagerTask]()
        for line in lines {
            let parts = line.split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 3, !parts[0].hasPrefix("/"),
                  let agent = AgentKind(rawValue: parts[1]), agent != .unknown,
                  let task = ManagerTask.listEntry(project: parts[0], agent: agent, line: parts[2], index: tasks.count)
            else { return nil }
            tasks.append(task)
        }
        return ManagerTask.distinct(tasks) ? tasks : nil
    }

    public static func direct(_ text: String) -> Self? {
        if text.hasPrefix("/list\n") {
            return taskList(text.split(whereSeparator: \.isNewline).dropFirst().map(String.init)).map(Self.list)
        }
        if let scope = UpdateSelection.request(text) { return .update(scope) }
        let parts = text.split(maxSplits: 3, whereSeparator: \.isWhitespace).map(String.init)
        if parts.count == 4, parts[0] == "/assign", let agent = AgentKind(rawValue: parts[2]), agent != .unknown {
            return .assign(project: parts[1], agent: agent, objective: parts[3])
        }
        if text.hasPrefix("/remember "), text.utf8.count <= 510 {
            return .remember(String(text.dropFirst(10)))
        }
        return nil
    }
}

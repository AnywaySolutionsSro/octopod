import Foundation
import MCProtocol

/// A request from the paired owner. The text of a message stays verbatim.
struct AlfredSessionRequest: Sendable {
    enum Action: Sendable {
        case status, send(String), interrupt, decision(Bool), transfer(SessionControlMode)
        case context, operation(AlfredSessionReview.Operation)

        /// A new parser rule must not implicitly expand what a provider can propose.
        var allowsProviderOffer: Bool {
            switch self {
            case .send, .interrupt: true
            default: false
            }
        }
    }

    let target: String
    let action: Action

    /// A reply can narrow the last list or complete its question. Keep only the
    /// IDs actually shown, in display order. Nothing survives a host restart.
    struct Context: Sendable {
        let ids: [String]
        var question: Action?
        let revision: UUID
        let date: Date
        var exchange: UUID?
        var nextPage: Page?
        var partial = false
        var bindings: [String: String] = [:]

        func valid(at now: Date, state: ManagerState) -> Bool {
            guard revision == state.revision, (0..<300).contains(now.timeIntervalSince(date)) else { return false }
            if let current = TelegramBridge.Exchange.current {
                return exchange != nil && exchange == current.preceding
            }
            return exchange == nil
        }
    }

    struct Page: Sendable {
        let includeEmpty: Bool
        let offset: Int
        // Keep only the original display order. Never use these IDs as choices.
        var ordering: [String: [String]]?
        var scoped = false
    }

    static func directory(_ text: String) -> Page? {
        if case .sessions = AlfredActivity.match(text) { return Page(includeEmpty: false, offset: 0) }
        guard text.utf8.count <= 400, !text.contains(where: \.isNewline) else { return nil }
        let subject = line(text).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(#/[?!.]+$/#, with: "")
            .replacing(#/^(?:show|list|give|display|tell)(?: me)? (?:a list of )?/#, with: "")
            .replacing(#/^(?:all (?:of )?)?(?:my |our |the )?(?:octopod )?/#, with: "")
        if subject.wholeMatch(of: #/projects (?:and|with|including|along with) (?:all )?(?:their |the )?(?:underlying |open |active |associated )?sessions(?: (?:under|in|for) each(?: project)?)?/#) != nil {
            return Page(includeEmpty: true, offset: 0)
        }
        guard subject.wholeMatch(of: #/(?:open |active )?sessions (?:listed |grouped |sorted |organized )?(?:by|per|with) project(?: name)?(?: (?:and|\+) (?:their )?session names?)?/#) != nil else { return nil }
        return Page(includeEmpty: false, offset: 0)
    }

    static func line(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/(?i)^(?:(?:(?:hi|hey|hello),?\s+)?alfred[,!]?\s+)?(?:please\s+)?(?:(?:can|could|would|will)\s+you\s+(?:please\s+)?)?/#, with: "")
    }

    /// The provider can suggest a message or interruption for a target the
    /// owner actually named. It cannot pick an ID from local context, make a
    /// decision, change ownership or supply a confirmation.
    static func offer(in reply: String, from owner: String) -> String? {
        let lines = reply.split(whereSeparator: \.isNewline)
        guard !lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("/") }),
              let last = lines.last.map(String.init),
              last.hasPrefix("Tell ") || last.hasPrefix("Interrupt "),
              let parsed = parse(last), parsed.action.allowsProviderOffer else { return nil }
        let words = owner.lowercased().replacing(#/[^\p{L}\p{N}_.-]+/#, with: " ")
        let target = parsed.target.lowercased().replacing(#/[^\p{L}\p{N}_.-]+/#, with: " ")
        guard (" " + words + " ").contains(" " + target + " ") else { return nil }
        return last
    }

    static func parse(_ line: String) -> Self? {
        // Delimit the target before reading the instruction. Never parse its
        // content as another request or silently drop a second instruction.
        if line.contains(#/(?i)^(?:tell|ask) me\b/#) { return nil }
        if let m = line.wholeMatch(of: #/(?is:send (?:a message )?to ([^:\n]{1,200}?)\s*:\s*(.+))/#) {
            return Self(target: String(m.1), action: .send(String(m.2)))
        }
        if let m = line.wholeMatch(of: #/(?i:send ([^:\n]+) to (.{1,200}))/#) {
            return Self(target: String(m.2), action: .send(String(m.1)))
        }
        if let m = line.wholeMatch(of: #/(?is:(?:tell|ask|instruct|have|message|send)\s+([^:\n]{1,200}?)(?:\s+to\s+|\s*:\s*|,\s+)(.+))/#) {
            return Self(target: String(m.1), action: .send(String(m.2)))
        }
        if let m = line.wholeMatch(of: #/(?is:ask ([^:\n]{1,200}?) ((?:if|what|how|why|when|whether) .+))/#) {
            return Self(target: String(m.1), action: .send(String(m.2)))
        }
        let question = line.replacing(#/[?!.]+$/#, with: "").replacing(#/(?i:,? please)$/#, with: "")
        if let m = line.wholeMatch(of: #/(?is:queue (?:a message )?(?:in |for |to )?([^:\n]{1,200}?)\s*:\s*(.+))/#) {
            return Self(target: String(m.1), action: .operation(.send(String(m.2), queue: true)))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:show|read|summarize|summarise|give me|catch me up on)(?: me)?(?: the)?(?: recent| latest)? (?:context|conversation|messages|activity|progress|transcript) (?:of|from|in|for|on) (.+))/#) {
            return Self(target: String(m.1), action: .context)
        }
        if let m = question.wholeMatch(of: #/(?i:(?:what did|what has) (.+?) (?:say|do|done|change|finish|said)(?: last| so far)?)/#) {
            return Self(target: String(m.1), action: .context)
        }
        if let m = question.wholeMatch(of: #/(?i:rename (.+?) to (.+))/#) {
            return Self(target: String(m.1), action: .operation(.rename(String(m.2))))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:set|change|switch) (?:the )?(model|effort|mode|permissions?|permission mode) (?:of|for|in|on) (.+?) to (.+))/#) {
            let value = String(m.3)
            let operation: AlfredSessionReview.Operation
            switch m.1.lowercased() {
            case "model": operation = .model(value)
            case "effort": operation = .effort(value.lowercased())
            default:
                guard let mode = PermissionMode.allCases.first(where: { $0.telegramLabel.lowercased() == value.lowercased() }) else { return nil }
                operation = .permission(mode)
            }
            return Self(target: String(m.2), action: .operation(operation))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:change|set|switch) (.+?) to (allow everything|accept edits|plan|rules engine))/#),
           let mode = PermissionMode.allCases.first(where: { $0.telegramLabel.lowercased() == m.2.lowercased() }) {
            return Self(target: String(m.1), action: .operation(.permission(mode)))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:stop (?:background )?task|remove queued message) ([\w.-]+) (?:from|in|on) (.+))/#) {
            let id = String(m.1)
            return Self(target: String(m.2), action: .operation(.command(
                question.lowercased().hasPrefix("stop") ? .stopTask(id: id) : .queueDelete(id: id))))
        }
        if let m = question.wholeMatch(of: #/(?i:(restart|wake|resume interrupted|compact|fork|export|end|close|start a new conversation in|review changes in|review uncommitted changes in|reload skills in|reload plugins in|clean background tasks in) (.+))/#) {
            let action: AlfredSessionReview.Operation
            switch m.1.lowercased() {
            case "restart": action = .restart
            case "wake": action = .wake
            case "resume interrupted": action = .resume
            case "end", "close": action = .end
            case "compact": action = .command(.compact(instructions: nil))
            case "fork": action = .command(.fork(itemId: nil))
            case "export": action = .command(.export)
            case "reload skills in": action = .command(.reloadSkills)
            case "reload plugins in": action = .command(.reloadPlugins)
            case "clean background tasks in": action = .command(.cleanBackground)
            case "start a new conversation in": action = .command(.newConversation)
            default: action = .command(.review(.uncommitted))
            }
            return Self(target: String(m.2), action: .operation(action))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:what['’]s|what is|how['’]s|how is) (.+?) (?:doing|working on))/#) {
            return Self(target: String(m.1), action: .status)
        }
        if let m = question.wholeMatch(of: #/(?i:(?:(?:what['’]s|what is) (?:happening|going on|running) (?:in|on|with)|(?:show|list)(?: me)?(?: my| the)? (?:open |active )?sessions (?:in|for|on)|(?:what['’]s |what is |show me |check )?(?:the )?status (?:of|for)) (.+))/#) {
            return Self(target: String(m.1), action: .status)
        }
        if let m = question.wholeMatch(of: #/(?i:(?:stop|interrupt|pause) ([^,\n]+)(?:, .+)?)/#) {
            return Self(target: String(m.1), action: .interrupt)
        }
        if let m = line.wholeMatch(of: #/(?is:(?:just )?trigger ([^:\n]{1,200}?) by (?:writin[g]?|sending|saying) (.+))/#) {
            return Self(target: String(m.1), action: .send(String(m.2)))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:just )?(?:continue|resume|trigger)(?: working| work)?(?: in| on| with)? (.+))/#) {
            return Self(target: String(m.1), action: .send("Continue where you left off."))
        }
        if let m = question.wholeMatch(of: #/(?i:(approve|deny|reject) (?:the )?(?:pending )?(?:request|approval|decision)(?: in| on| for| from)? (.+))/#) {
            return Self(target: String(m.2), action: .decision(m.1.lowercased() == "approve"))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:manage|take over) (.+))/#) {
            return Self(target: String(m.1), action: .transfer(.managed))
        }
        if let m = question.wholeMatch(of: #/(?i:(?:set|switch) (.+?) to (managed|manual|assisted))/#),
           let mode = SessionControlMode(rawValue: m.2.lowercased()) {
            return Self(target: String(m.1), action: .transfer(mode))
        }
        return nil
    }

    private static func key(_ text: String) -> String {
        text.lowercased().replacing(#/["“”]/#, with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Match complete names, never a project prefix or the first active row.
    /// Keep every explicit qualifier, including a project plus a custom title.
    static func matches(_ target: String, _ session: SessionInfo) -> Bool {
        let raw = key(target)
        let folder = key(AlfredProjects.folder(session.projectPath))
        let agent = session.agent.rawValue
        let names = [session.id, session.name, session.title, agent, folder]
            .compactMap { $0 }.map(key).filter { !$0.isEmpty && $0 != "[withheld]" }
        let phrase = raw.replacing(#/^(?:the |my )?(?:existing |current |open )?/#, with: "")
        func refersToSession(_ part: String) -> Bool {
            if part == "\(agent) one" { return true }
            let name = part.replacing(#/^session (?:called |named )?/#, with: "")
                .replacing(#/ session$/#, with: "")
            return names.contains { item in
                [item, "\(agent) \(item)", "\(item) \(agent)"].contains(name) || item == part
            }
        }
        if let named = description(phrase) {
            let possible = [folder, "project \(folder)", "the \(folder)", "the project \(folder)"]
            return folder != "[withheld]" && possible.contains(named.project)
                && [session.name, session.title].compactMap { $0 }.map(key).contains(named.title)
        }
        if let literal = phrase.wholeMatch(of: #/session (?:called|named) (.+)/#) {
            return [session.name, session.title].compactMap { $0 }.map(key).contains(String(literal.1))
        }
        // Strip grammar only at the edges. Words such as "Project One" are
        // part of the name and must never disappear from a qualifier.
        if let m = phrase.wholeMatch(of: #/(.+?) (?:in|for|on|of|under) (.+)/#) {
            guard folder != "[withheld]" else { return false }
            let subject = String(m.1)
            let generic = ["session", "session is", "only session", "one", "only one"].contains(subject)
            let project = String(m.2)
            let qualified = project == folder || project == "\(folder) project" || project == "the \(folder) project"
                || (generic && project == "project \(folder)")
            return qualified && (generic || refersToSession(subject))
        }
        return names.contains(raw) || refersToSession(phrase)
    }

    static func explicitLookup(_ line: String) -> Bool {
        let phrase = key(line)
        return phrase.contains(#/^(?:the |my )?(?:only )?session (?:is )?(?:in|under|called|named)\b/#)
            || phrase.contains(#/^(?:show|list)(?: me)?(?: my| the)? (?:open |active )?sessions /#)
    }

    static func description(_ line: String) -> (project: String, title: String)? {
        let phrase = key(line).replacing(#/^(?:my |the )/#, with: "")
        guard let m = phrase.wholeMatch(of: #/session (?:is )?(?:under|in) (.+?) (?:and (?:it['’]s |it is )?)?(?:called|named) (.+)/#) else { return nil }
        return (String(m.1), String(m.2))
    }

    static func refersToPrevious(_ target: String) -> Bool {
        let key = key(target).replacing(#/^the /#, with: "")
        return ["that session", "this session", "that one", "it", "him", "them", "that", "there"].contains(key)
    }

    static func selection(_ target: String, ids: [String]) -> [String]? {
        if refersToPrevious(target) { return ids }
        let key = key(target).replacing(#/^the /#, with: "")
        let ordinal = key.replacing(#/^(?:number |session |#)/#, with: "").replacing(#/ (?:one|session)$/#, with: "")
        let number = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5][ordinal] ?? Int(ordinal)
        guard let number, number > 0 else { return nil }
        return number <= ids.count ? [ids[number - 1]] : []
    }
}

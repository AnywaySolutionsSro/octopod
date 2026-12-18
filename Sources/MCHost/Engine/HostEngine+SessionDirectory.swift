import Foundation
import MCProtocol

extension HostEngine {
    enum SessionResolution {
        case reply(String, AlfredSessionRequest.Context? = nil)
        case context(SessionInfo)
        case decision(SessionInfo, Bool)
        case action(SessionInfo, AlfredSessionReview.Operation)
        case missing(AlfredSessionRequest.Action)
    }

    /// The two owner interfaces use the same local directory. A model never
    /// supplies a session ID, a positional choice or an approval.
    func sessionDirectory(_ state: ManagerState, page: AlfredSessionRequest.Page,
                          rows: [SessionInfo]? = nil, question: AlfredSessionRequest.Action? = nil) throws
        -> (String, AlfredSessionRequest.Context?) {
        let roots = AlfredProjects.exclusions(state)
        let sessions: [SessionInfo]
        if let rows {
            sessions = rows
        } else if page.scoped, let ordering = page.ordering {
            let candidates = Set(ordering.values.joined())
            sessions = try sessionCandidates(question ?? .status, state: state).filter { candidates.contains($0.id) }
        } else {
            sessions = try AlfredProjects.sessions(store.sessions(), excluding: roots)
        }
        let groups = Dictionary(grouping: sessions, by: \.projectPath)
        var labels = Dictionary(uniqueKeysWithValues: groups.keys.map { ($0, AlfredProjects.folder($0)) })
        if page.includeEmpty {
            for project in scanProjects() where AlfredProjects.visible(project.path, excluding: roots) {
                labels[project.path] = AlfredProjects.folder(project.path, name: project.name)
            }
        }
        // Check the whole directory before serving a page, including projects
        // that sort after its last row and projects with no open sessions.
        if let original = page.ordering, original.count != labels.count { throw ManagerIssue.stale }
        var ordering = [String: [String]]()
        var sections = [(String, [String])]()
        for (path, label) in labels.sorted(by: { ($0.value.lowercased(), $0.key) < ($1.value.lowercased(), $1.key) }) {
            let group = groups[path] ?? []
            let ids: [String]
            if let original = page.ordering {
                guard let previous = original[path], Set(previous) == Set(group.map(\.id)) else { throw ManagerIssue.stale }
                ids = previous
            } else {
                ids = group.sorted {
                    $0.lastActivity == $1.lastActivity ? $0.id < $1.id : $0.lastActivity > $1.lastActivity
                }.map(\.id)
            }
            ordering[path] = ids
            sections.append((label, ids))
        }
        guard !sections.isEmpty else {
            return ("Nothing here yet.", nil)
        }
        let heading = page.includeEmpty ? "Projects" : "Open projects"
        var lines = [question == nil ? "\(heading) · \(sections.count)   Sessions · \(sessions.count)"
                     : "Which session? Send its number, name or project."]
        var shown = [SessionInfo]()
        var budget = 3440
        var position = 0
        var next: AlfredSessionRequest.Page?
        // Count empty projects as one entry and repeat headings at page breaks.
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        pages: for (project, ids) in sections {
            let sorted = ids.compactMap { byID[$0] }
            let count = max(1, sorted.count)
            if position + count <= page.offset { position += count; continue }
            var heading = project + "\n"
            for index in 0..<count {
                if position < page.offset { position += 1; continue }
                let line: String
                if sorted.isEmpty {
                    line = "\(project) · 0 open sessions"
                } else {
                    let row = sorted[index]
                    let status = row.status == .waitingOnMe ? "waiting" : row.status.rawValue
                    let mode = state.control(of: flagged(row)).rawValue
                    let title = project == "[withheld]" ? "[withheld]" : AlfredProjects.sessionLabel(row)
                    line = heading + "\(shown.count + 1). \(title) · \(row.agent.rawValue) · \(status) · \(mode) · \(row.permissionMode.telegramLabel) · \(AlfredProjects.label(row.id))"
                }
                budget -= line.utf16.count + 1
                guard budget >= 0, shown.count < 35 else {
                    next = .init(includeEmpty: page.includeEmpty, offset: position, ordering: ordering, scoped: rows != nil || page.scoped)
                    lines.append("For more, say “More sessions”.")
                    break pages
                }
                lines.append(line)
                if !sorted.isEmpty { shown.append(sorted[index]) }
                position += 1
                heading = ""
            }
        }
        let partial = page.offset > 0 || next != nil
        if partial && question != nil {
            lines[0] = "Which session? Choose a number on this page."
        } else if question == nil && !shown.isEmpty {
            lines.append(shown.count == 1 && !partial ? "Say “Resume that session” or “Show recent messages in it”."
                         : "Choose a number, name or project, or say “Resume the second one”.")
        }
        let text = lines.joined(separator: "\n")
        guard TelegramJournal.safe(text) else { throw ManagerIssue.restricted }
        var choice = sessionChoice(shown, question: question, state: state, page: next)
        choice.partial = partial
        return (text, choice)
    }

    func sessionChoice(_ rows: [SessionInfo], question: AlfredSessionRequest.Action?, state: ManagerState,
                       page: AlfredSessionRequest.Page? = nil) -> AlfredSessionRequest.Context {
        .init(ids: rows.map(\.id), question: question, revision: state.revision, date: clock(),
              exchange: TelegramBridge.Exchange.current?.id, nextPage: page,
              bindings: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, sessionReference($0)) }))
    }

    /// A worker may keep making progress while the owner chooses a row.
    /// The exact confirmation is additionally bound to current status and activity.
    private func sessionReference(_ row: SessionInfo) -> String {
        Self.telegramDigest([row.id, row.name, row.title ?? "", row.agent.rawValue, row.projectPath,
                             checkoutRoot(of: row).path, conversationIdentity(row.id) ?? ""].joined(separator: "\u{0}"))
    }

    func resolveSession(_ text: String, state: ManagerState, context: AlfredSessionRequest.Context?) throws -> SessionResolution? {
        let line = AlfredSessionRequest.line(text)
        let simple = line.lowercased().replacing(#/[?!.]+$/#, with: "")
        let last = context.flatMap { $0.valid(at: clock(), state: state) ? $0 : nil }
        if let page = AlfredSessionRequest.directory(text) {
            let (answer, choice) = try sessionDirectory(state, page: page)
            return .reply(answer, choice)
        }
        if ["more sessions", "next sessions", "next page", "more"].contains(simple), let page = last?.nextPage {
            let (answer, choice) = try sessionDirectory(state, page: page, question: last?.question)
            return .reply(answer, choice)
        }
        let parsed = AlfredSessionRequest.parse(line)
        if context?.question != nil && last == nil && parsed == nil {
            return .reply("That choice expired. Please name the session and instruction again.")
        }
        let request: AlfredSessionRequest
        let narrowing: Bool
        if let parsed {
            request = parsed
            narrowing = false
        } else if let last, ["resume", "continue"].contains(simple), !last.ids.isEmpty {
            request = .init(target: "that session", action: .send("Continue where you left off."))
            narrowing = true
        } else if let action = last?.question, !ManagerOffer.accepts(text) {
            if ["cancel", "never mind", "nevermind", "forget it"].contains(simple) {
                return .reply("Cancelled. Nothing was sent.")
            }
            request = .init(target: simple, action: action)
            narrowing = true
        } else if AlfredSessionRequest.explicitLookup(simple) || last?.ids.isEmpty == false {
            request = .init(target: simple, action: .status)
            narrowing = last != nil
        } else {
            return nil
        }

        let rows = try sessionCandidates(request.action, state: state)
        let matches: [SessionInfo]
        let selection = AlfredSessionRequest.selection(request.target, ids: last?.ids ?? [])
        if var previous = last, previous.partial {
            // An undisplayed name may duplicate a displayed one. Keep the
            // lookup local, and retain the latest intent, even on page two.
            let pronoun = AlfredSessionRequest.refersToPrevious(request.target)
            let named = narrowing && selection == nil && (previous.question != nil ||
                rows.contains { AlfredSessionRequest.matches(request.target, $0) })
            if pronoun || named {
                if case .status = request.action { previous.question = nil }
                else { previous.question = request.action }
                previous.exchange = TelegramBridge.Exchange.current?.id
                return .reply("Please choose a number on the displayed page. Say “More sessions” if offered.", previous)
            }
        }
        if let selection {
            guard !selection.isEmpty else { return .reply("Which session? Please name the project and agent.") }
            matches = rows.filter { selection.contains($0.id) }
            guard matches.count == selection.count else { throw ManagerIssue.stale }
        } else {
            matches = rows.filter { row in
                (!narrowing || last?.ids.contains(row.id) == true) && AlfredSessionRequest.matches(request.target, row)
            }
        }
        if let last, narrowing || selection != nil {
            // A name or project could previously have meant more than one
            // row. Losing one candidate must never choose another by default.
            let expected = Set(selection ?? last.ids)
            let actual = rows.filter { expected.contains($0.id) }
            guard actual.count == expected.count, actual.allSatisfy({
                last.bindings[$0.id] == sessionReference($0)
            }) else { throw ManagerIssue.stale }
        }
        guard let row = matches.first else {
            if parsed == nil && last?.question == nil && !AlfredSessionRequest.explicitLookup(simple) { return nil }
            return .missing(request.action)
        }
        // A status lookup always returns a directory, even for one match.
        // Keep decisions unbound until the channel verifies its pending request.
        if matches.count == 1 {
            switch request.action {
            case .context: return .context(row)
            case .decision(let allow): return .decision(row, allow)
            case .operation(let action): return .action(row, action)
            case .send(let body): return .action(row, .send(body, queue: false))
            case .interrupt: return .action(row, .interrupt)
            case .transfer(let mode): return .action(row, .transfer(mode))
            case .status: break
            }
        }
        let question: AlfredSessionRequest.Action?
        if case .status = request.action { question = nil } else { question = request.action }
        let (answer, choice) = try sessionDirectory(state, page: .init(includeEmpty: false, offset: 0),
                                                   rows: matches, question: question)
        return .reply(answer, choice)
    }
}

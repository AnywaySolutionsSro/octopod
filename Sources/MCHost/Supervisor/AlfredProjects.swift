import Foundation
import MCCore
import MCProtocol

/// Only a complete, single-purpose question can bypass ordinary chat.
enum AlfredActivity {
    case ownership, sessions, projects(AlfredProjects)

    static func match(_ text: String) -> Self? {
        // Reserve the entire verb before the natural-language length and
        // single-line checks. A bad argument must never become paid chat.
        let parts = text.split(whereSeparator: \.isWhitespace)
        if parts.first?.lowercased() == "/projects" {
            guard text.utf8.count <= 256, !text.contains(where: \.isNewline) else { return .projects(.invalidPage) }
            if parts.count == 1 { return .projects(.command(1)) }
            guard parts.count == 2, parts[1].wholeMatch(of: /[1-9][0-9]{0,3}/) != nil,
                  let page = Int(parts[1]) else { return .projects(.invalidPage) }
            return .projects(.command(page))
        }
        guard text.utf8.count <= 256, !text.contains(where: \.isNewline) else { return nil }
        let line = parts.joined(separator: " ").lowercased().replacing("’", with: "'")
        guard !line.contains("/") else { return nil }
        let question = line.replacing(#/[?!.]+$/#, with: "")
            .replacing(#/^(?:(?:hi|hey|hello),? )?alfred,? /#, with: "")
            .replacing(#/^(?:please )?(?:(?:can|could|would) you (?:please )?)?(?:tell me |show me |show |list )?/#, with: "")
            .replacing(#/,? please$/#, with: "")
            .replacing(#/ (?:in|on) octopod\b/#, with: "")
            .replacing(#/\bcurrently /#, with: "")
            .replacing(#/ (?:right now|now|currently)$/#, with: "")

        let how = question.replacing(#/^how (?:do i|can i|to) /#, with: "")
        let ownership = how != question && (
            how.wholeMatch(of: /(?:change|transfer) (?:session )?ownership(?: of (?:a |my |the )?sessions?)?(?: to alfred)?/) != nil ||
            how.wholeMatch(of: /transfer (?:a |my |the )?sessions?(?: to alfred)?/) != nil
        )
        if ownership || question.wholeMatch(of: /who (?:owns|manages|controls) (?:my |the )?sessions/) != nil ||
            question.wholeMatch(of: /(?:how does (?:session )?ownership work|(?:session )?ownership(?: help)?)/) != nil {
            return .ownership
        }
        if question.wholeMatch(of: /(?:what's|what is|what do i have) (?:running|active|open)/) != nil {
            return .projects(.open)
        }
        let subject = question
            .replacing(#/^(?:which|what)(?: are)? /#, with: "")
            .replacing(#/^(?:do you )?(?:see|access|have access to) /#, with: "")
            .replacing(#/^(?:all )?(?:of )?(?:my |our |the |any )?(?:octopod )?/#, with: "")
        guard let match = subject.wholeMatch(of: /(?:(?:active|open|running) )?(projects|sessions)(?: (.+))?/) else { return nil }
        if let tail = match.2 {
            let listing = tail.wholeMatch(of: /(?:(?:do )?(?:i|we|you) have |are )?(?:active|open|running)/)
            let have = tail.wholeMatch(of: /(?:(?:do )?(?:i|we|you) have|are there)/)
            let see = tail.wholeMatch(of: /(?:(?:do|can) you |(?:that )?you (?:can )?)(?:see|access|have access to|know about)/)
            let visible = tail.wholeMatch(of: /are (?:you aware of|(?:available|visible)(?: to you)?)/)
            guard listing != nil || have != nil || see != nil || visible != nil else { return nil }
        }
        if match.1 == "sessions" { return .sessions }
        return .projects(question.contains(/\b(?:active|open|running)\b/) ? .open : .all)
    }
}

/// A display-only join of the explicit Projects list and the Studio's open
/// sessions. Provider admission never supplies, or follows from, this list.
enum AlfredProjects: Equatable {
    case all, open, command(Int), invalidPage

    var page: Int? {
        if case .command(let page) = self { return page }
        return nil
    }

    static func exclusions(_ state: ManagerState) -> Set<String> {
        let roots = state.inventory?.resources.filter { $0.status == .excluded }.map(\.path) ?? []
        return Set(roots + roots.map(HostEngine.resolved))
    }

    // Keep the scanner's path for joins, but screen both spellings. The
    // longest existing ancestor still resolves when a session folder is gone.
    static func visible(_ path: String, excluding roots: Set<String>) -> Bool {
        [path, HostEngine.resolved(path)].allSatisfy { candidate in
            !candidate.split(separator: "/").contains(where: { $0.hasPrefix(".") })
                && !roots.contains { candidate == $0 || candidate.hasPrefix($0 + "/") }
        }
    }

    static func sessions(_ rows: [SessionInfo], excluding roots: Set<String>) -> [SessionInfo] {
        rows.filter { [.working, .waitingOnMe, .idle].contains($0.status) && visible($0.projectPath, excluding: roots) }
    }

    static func label(_ name: String) -> String {
        guard name.utf16.count <= 60, !name.hasPrefix("."), name.wholeMatch(of: /[\p{L}\p{N}_. -]+/) != nil,
              !SensitiveNames.isSensitive(component: name), !SupervisorContext.isSecretRelated(text: name),
              TelegramJournal.safe(name) else { return "[withheld]" }
        return name
    }

    static func folder(_ path: String, name: String? = nil) -> String {
        if SensitiveNames.isSensitive(path: path) || SensitiveNames.isSensitive(path: HostEngine.resolved(path)) {
            return "[withheld]"
        }
        return label(name ?? (path as NSString).lastPathComponent)
    }

    /// Only a screened display label can leave the Studio in an owner reply.
    static func sessionLabel(_ row: SessionInfo) -> String {
        let fallback = label(row.name)
        guard fallback != "[withheld]", let title = row.title,
              !SupervisorNotesStore.looksSecret(title), label(title) != "[withheld]" else { return fallback }
        return title
    }

    static func sessionTarget(_ row: SessionInfo) -> String {
        let project = folder(row.projectPath)
        let title = project == "[withheld]" ? "[withheld]" : sessionLabel(row)
        return "\(project) · \(title) · \(row.agent.rawValue) · \(row.id)"
    }

    func reply(projects: [ProjectInfo]?, sessions: [SessionInfo], state: ManagerState,
               assignmentIDs: [String]? = nil, omitAside: inout Bool) -> String {
        guard self != .invalidPage else { return ManagerIssue.invalid.rawValue }
        guard let projects else { return "The Studio project list is unavailable. Try again in Projects." }
        let excluded = Self.exclusions(state)
        let rows = Self.sessions(sessions, excluding: excluded)
        if self == .open, rows.isEmpty { return "No open sessions to show in Octopod." }

        let groups = Dictionary(grouping: rows, by: \.projectPath)
        let listed = projects.filter { Self.visible($0.path, excluding: excluded) && (self != .open || groups[$0.path] != nil) }
        let paths = Set(listed.map(\.path))
        let others = groups.keys.filter { !paths.contains($0) }.sorted()
        let current = page ?? 1
        let limit = 24
        let idsPerPage = 10
        let pages = max((listed.count + others.count + limit - 1) / limit,
                        ((assignmentIDs?.count ?? 0) + idsPerPage - 1) / idsPerPage, 1)
        guard (1...pages).contains(current) else { return ManagerIssue.invalid.rawValue }
        var lines = [heading(projects: listed.count, sessions: rows.count, folders: groups.count)]
        if page == nil && !ManagerMemory.voiceProfile(state).plain,
           let aside = observation(projects: listed.count, sessions: rows) {
            if !omitAside { lines.append(aside) }
            omitAside.toggle()
        }

        func activity(_ path: String, name: String) -> String {
            guard let group = groups[path] else { return "\(name) · 0 open sessions" }
            let working = group.count { $0.status == .working }
            let waiting = group.count { $0.status == .waitingOnMe }
            return "\(name) · \(working) working · \(waiting) waiting · \(group.count - working - waiting) idle"
        }
        let offset = (current - 1) * limit
        let shown = listed.dropFirst(offset).prefix(limit)
        for project in shown {
            lines.append(activity(project.path, name: Self.folder(project.path, name: project.name)))
        }
        let extra = others.dropFirst(max(0, offset - listed.count)).prefix(limit - shown.count)
        if !extra.isEmpty {
            lines.append("Other folders with open sessions · \(others.count)")
            for path in extra {
                lines.append(activity(path, name: Self.folder(path)))
            }
        }
        if let assignmentIDs {
            lines.append("Provider-approved assignment IDs · " + (assignmentIDs.isEmpty ? "none" : String(assignmentIDs.count)))
            lines += assignmentIDs.dropFirst((current - 1) * idsPerPage).prefix(idsPerPage)
        } else {
            lines.append("Provider access is separate. Use /projects in Telegram for approved assignment IDs.")
        }
        if pages > 1 {
            if self == .open {
                lines.append("\(groups.count - limit) more. Check Sessions in Octopod.")
            } else {
                let next = current < pages ? " · For more, send /projects \(current + 1)" : ""
                lines.append("Page \(current) of \(pages)\(next)")
            }
        }
        let report = lines.joined(separator: "\n")
        return TelegramJournal.safe(report) ? report : "I can’t display this list safely. Check Projects in Octopod."
    }

    private func heading(projects: Int, sessions: Int, folders: Int) -> String {
        let count = sessions == 1 ? "1 open session" : "\(sessions) open sessions"
        if self == .open {
            return "I can see \(count) in " + (folders == 1 ? "1 folder." : "\(folders) folders.")
        }
        if projects == 0 { return "No Studio projects to show · \(count)" }
        if page != nil { return "Studio projects · \(projects) · \(count)" }
        let listed = projects == 1 ? "1 Studio project" : "\(projects) Studio projects"
        return "I can see \(listed) and \(count)."
    }

    private func observation(projects: Int, sessions: [SessionInfo]) -> String? {
        if sessions.isEmpty {
            return projects == 0 ? nil : "Perfect attendance from the folders. The sessions, less so."
        }
        if sessions.allSatisfy({ $0.status == .idle }) {
            return "‘Open’ is doing all the work here. Everything’s idle."
        }
        if sessions.contains(where: { $0.status == .waitingOnMe }) { return "I’d start with what’s waiting on you." }
        if sessions.allSatisfy({ $0.status == .working }) {
            return "Every open session is working. I’ll resist the urge to interrupt for a progress report."
        }
        return nil
    }
}

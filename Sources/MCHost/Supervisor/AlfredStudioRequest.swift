import Foundation
import MCProtocol

/// Read the same data as Home. Text can select a family for review, never a
/// command, package name or permission. Only the host's suggestions supply those.
struct AlfredStudioRequest: Sendable {
    let family: UpdateSelection?
    let review: Bool

    static func match(_ text: String) -> Self? {
        if let request = AlfredSessionRequest.parse(AlfredSessionRequest.line(text)) {
            switch request.action {
            case .status: break
            default: return nil
            }
        }
        guard !text.hasPrefix("/"), !text.contains("://"), !text.contains("\u{60}") else { return nil }
        let line = AlfredSessionRequest.line(text).lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.contains(#/^(tell|ask|send|message|instruct|have|stop|interrupt|continue|resume|manage|switch|approve|deny|reject|remember|queue|rename|set|change|restart|compact|fork|export|end|close|wake|reload)\b/#),
              !line.contains(#/\bsessions? (?:in|on|for|named|called)\b/#),
              !line.contains(#/^(?:what(?:'s| is) (?:the )?)?status (?:of|for) (?:studio|npm|pnpm|pip|casks?|formulae)[?.!]*$/#)
        else { return nil }
        // A group selected after an overview has the same meaning on every
        // screen. Normalize only the leading verb, keeping all qualifiers.
        let intent = line.replacing(#/^(?:let['’]s |just )?(?:start|begin) (?:with|by) (?:updating |upgrading |installing |applying )?/#, with: "update ")
        let direct = UpdateSelection.request(intent.replacing(#/^review /#, with: "update "))
        let overview = line.contains(#/^(?:(?:summari[sz]e|process|give me (?:an? )?(?:overview|summary) of) (?:the |my |these |all )?suggestions|suggestions (?:summary|overview))(?:[.?!]*$|,? (?:give me |so i can |and (?:give|show) me ))/#)
        let suggestions = line.contains(#/\b(outdated (packages|libraries)|installed (packages|libraries)|package updates?|(?:home)?brew (casks?|updates?|upgrades?))\b/#)
            || line.contains(#/\b(suggestions (feed|list|panel|on home|in octopod)|(?:home|octopod|my|the|these|those|pending|[0-9]+) suggestions)\b/#)
            || line.contains(#/^(?:show|list|check|review)(?: me)? suggestions (?:but|and|except|excluding|without) /#)
            || line.contains(#/^(?:show|list|check|review|what|how many|which|can you see|do you see|why)\b.*\bsuggestions(?: are there| do (?:i|we) have| can you see)?[.!?]*$/#)
        let machine = line.contains(#/\b(computer|machine|mac|mac studio|studio|host|system)\b/#)
            && line.contains(#/\b(status|health|healthy|doing|running|disk|memory|cpu|pressure|space|thermal)\b/#)
        var families = [UpdateSelection]()
        if line.contains(#/\bcasks?\b/#) { families.append(.casks) }
        if line.contains(#/\b(formulas?|formulae)\b/#) { families.append(.formulae) }
        if line.contains(#/\bnpm\b/#) { families.append(.npm) }
        if line.contains(#/\bpnpm\b/#) { families.append(.pnpm) }
        if line.contains(#/\bpip\b/#) { families.append(.pip) }
        let packages = !families.isEmpty && intent.contains(#/\b(updates?|upgrades?|updating|upgrading|outdated|review|process|list|show|pending)\b/#)
            && !line.contains(#/\b(in|on|for) (?:my |the )?(?:project|repo|repository|build|app)\b/#)
        guard direct != nil || overview || suggestions || machine || packages else { return nil }
        let family = families.count == 1 ? families.first : nil
        let limited = line.contains(#/\b(no|not|never|don't|don’t|without|avoid|except|skip|exclude|excluding|only|minor|major|if|unless|later|tomorrow|tonight|macos|sudo)\b/#)
            || text.contains(#/["“”;\n]/#)
        let request = intent.contains(#/(?:^|[.,?!] | (?:and |then ))(?:(?:can|could|will|would) you )?(?:please )?(?:process|handle|apply|install|review|run|upgrade|update|take care of|go ahead with) (?:all )?(?:the |my |those |these )?(?:them|those|these|(?:(?:home)?brew )?(?:casks|formulae|formulas|npm|pnpm|pip)(?: (?:updates|upgrades|packages))?)(?: please)?[.!?]*$/#)
        return Self(family: family, review: direct != nil || (!limited && request))
    }
}

struct AlfredStudioReport: Sendable {
    let text: String
    let batch: ManagerUpdates?
    let revision: UUID
}

extension SupervisorService {
    /// The idea list is separately paged. Count its tail, without reading any
    /// more idea bodies or sending them to the chat.
    func studioSuggestions() throws -> AlfredAppContext.Feed {
        let feed = SuggestionStore(store: sessions)
        let rows = try feed.allVisible(now: clock(), projectPath: nil)
        let ideas = try ideaSuggestions(projectPath: nil, feed: feed)
        return .init(rows: rows, ideas: ideas.items.count + ideas.more)
    }

    static func studioCounts(_ rows: [Suggestion], ideas: Int) -> String {
        let groups: [(String, [Suggestion.Kind])] = [
            ("casks", [.brewCask]), ("formulae", [.brewFormula]), ("npm", [.npmGlobal]),
            ("pnpm", [.pnpmGlobal]), ("pip", [.pipUser]), ("system updates", [.macOSUpdate]),
            ("setup warnings", [.environment]), ("agent notices", [.agentUnsupported, .agentUpdate]),
            ("disk and cleanup", [.diskPressure, .cleanupReview]), ("project work", [.stepReady, .reviewReady]),
            ("briefings", [.briefing]), ("other", [.unknown])
        ]
        let total = rows.count + ideas
        var parts = ["\(total) " + (total == 1 ? "suggestion" : "suggestions")]
        for (label, kinds) in groups {
            let count = rows.count { kinds.contains($0.kind) }
            if count > 0 {
                let singular = label == "formulae" ? "formula" : (label.hasSuffix("s") ? String(label.dropLast()) : label)
                parts.append("\(count) \(count == 1 ? singular : label)")
            }
        }
        if ideas > 0 { parts.append(ideas == 1 ? "1 project idea" : "\(ideas) project ideas") }
        return parts.joined(separator: " · ")
    }

    func studioReport(_ request: AlfredStudioRequest, manager: ManagerState? = nil) async throws -> AlfredStudioReport {
        let snapshot = await alfredContext(manager: manager, requestingHealth: true)
        guard let state = snapshot.manager else { throw ManagerIssue.unavailable }
        var lines = [String]()
        if let vitals = snapshot.vitals {
            lines.append("Studio now · " + vitals)
        } else {
            lines.append("I couldn’t get a current CPU, memory or disk reading from the Studio.")
        }
        func report(_ batch: ManagerUpdates? = nil) -> AlfredStudioReport {
            AlfredStudioReport(text: lines.joined(separator: "\n\n"), batch: batch, revision: state.revision)
        }
        lines.append(snapshot.activity)
        guard let feed = snapshot.feed else {
            lines.append("I couldn’t read Suggestions. No updates started.")
            return report()
        }
        lines.append(feed.counts)
        let important = feed.rows.filter {
            $0.projectPath == nil && [.environment, .agentUnsupported, .macOSUpdate, .diskPressure].contains($0.kind)
        }.prefix(4).compactMap { row -> String? in
            let title = SupervisorText.line(row.title, maxBytes: 120)
            guard !title.contains("/"), TelegramJournal.safe(title), !SupervisorContext.isSecretRelated(text: title) else { return nil }
            return "• " + title
        }
        if !important.isEmpty {
            lines.append("Also worth checking\n" + important.joined(separator: "\n"))
        }
        let items = feed.rows.filter { row in
            if let family = request.family { return row.kind == family.kind }
            return UpdateSelection.allCases.contains { $0.kind == row.kind }
        }
        let shown = items.prefix(8).map { row in
            let line = AlfredProjects.label(row.subject) + "  " + SupervisorText.line(row.facts, maxBytes: 65).replacing("->", with: " → ")
            return TelegramJournal.safe(line) ? line : "[withheld]"
        }
        if !shown.isEmpty {
            let more = items.count > shown.count ? "\n… and \(items.count - shown.count) more." : ""
            lines.append("Outdated packages from the latest checks\n" + shown.joined(separator: "\n") + more)
        }
        if let family = request.family, items.isEmpty {
            lines.append("No \(family.rawValue) updates in the current suggestions.")
            return report()
        }
        guard request.review else {
            if !items.isEmpty {
                let example = request.family ?? UpdateSelection.allCases.first { scope in items.contains { $0.kind == scope.kind } }
                if let example { lines.append("To see the exact changes, say “Review \(example.rawValue) updates”.") }
            }
            return report()
        }
        guard let family = request.family else {
            lines.append("Which updates should I review? Name one group, such as Homebrew casks or formulae.")
            return report()
        }
        guard state.mode == .active, state.authority(.updates) != .forbidden, state.updateClaim == nil else {
            if state.updateClaim != nil { lines.append("An update is on hold. Check Activity before trying again.") }
            else if state.mode != .active { lines.append("Enable or resume Manager to review these updates.") }
            else { lines.append("Your update policy blocks installation.") }
            return report()
        }
        guard let batch = ManagerUpdates(family, from: items.map(Self.cleaned), allPages: true) else {
            lines.append("I couldn’t verify the update list. Nothing started.")
            return report()
        }
        lines.append("I’ve prepared \(items.count) \(family.rawValue) for review. Nothing runs until you confirm.")
        return report(batch)
    }
}

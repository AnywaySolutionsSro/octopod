import Foundation
import MCProtocol

extension StudioResource {
    func sameAdmission(as other: StudioResource) -> Bool {
        id == other.id && path == other.path && identity == other.identity && providerSince == other.providerSince
    }
}

/// Only a verified owner edit can supply text. Store its evidence in the same
/// transaction and never copy the contents into the activity ledger.
enum ManagerMemory {
    static func key(_ text: String) -> String { AlfredMemoryInfo.digest(text) }

    // Older encoders can discard memoryDetails. Only global receipts should
    // ever parse as the legacy bare UUID in restoreLegacy.
    private static func evidenceID(_ info: AlfredMemoryInfo) -> String {
        guard let project = info.project else { return info.source.uuidString }
        return info.source.uuidString + "/" + project.uuidString + "/" + key(info.identity ?? "")
    }

    static func record(_ db: SQLiteDatabase, before: [String], state: inout ManagerState, now: Date) throws {
        guard before != state.learned else { return }
        try db.execute("""
            CREATE TABLE IF NOT EXISTS manager_memory (
                digest TEXT PRIMARY KEY, source TEXT NOT NULL, confirmed REAL NOT NULL
            ) STRICT
            """)
        var details = state.memoryDetails ?? [:]
        for text in before where !state.learned.contains(text) {
            details[key(text)] = nil
            try db.execute("DELETE FROM manager_memory WHERE digest=?", [.text(key(text))])
        }
        for text in state.learned where !before.contains(text) {
            let digest = key(text)
            var info = details[digest] ?? AlfredMemoryInfo(project: nil, source: state.revision, confirmed: now)
            info.source = state.revision
            details[digest] = info
            try db.execute("INSERT INTO manager_memory VALUES (?, ?, ?)", [
                .text(digest), .text(evidenceID(info)), .real(now.timeIntervalSince1970)])
        }
        state.memoryDetails = details.isEmpty ? nil : details
    }

    /// The original journal held only global statements. Never guess the scope
    /// of an entry missing from a newer journal's metadata.
    static func restoreLegacy(_ db: SQLiteDatabase, state: inout ManagerState) throws {
        guard !state.learned.isEmpty, state.memoryDetails == nil else { return }
        let rows = try db.query("SELECT digest, source, confirmed FROM manager_memory") {
            (try $0.text(0), try $0.text(1), Date(timeIntervalSince1970: $0.real(2)))
        }
        var details = [String: AlfredMemoryInfo]()
        for (digest, source, date) in rows {
            guard let id = UUID(uuidString: source) else { continue }
            details[digest] = AlfredMemoryInfo(project: nil, source: id, confirmed: date)
        }
        state.memoryDetails = details
    }

    private enum Dimension: CaseIterable { case humour, detail, candour, callbacks, incidents }

    /// Raw memory never enters the system prompt. Only these fixed choices can
    /// modify conversational style, and none of them affect decisions.
    private static func preference(_ text: String) -> (Dimension, String)? {
        switch text.lowercased() {
        case "voice: concise": (.detail, "Use short, direct replies.")
        case "voice: detailed": (.detail, "Include context and explain tradeoffs.")
        case "voice: dry":
            (.humour, "Lean into dry humour on ordinary days. If the facts offer an absurdity, make one dry observation and move on.")
        case "voice: brief incidents":
            (.incidents, "Keep incident replies short. Give the impact, what is known, and the next step. Include any decision needed.")
        case "voice: detailed incidents":
            (.incidents, "For incidents, explain the impact, evidence, uncertainty and next step. Include any decision needed.")
        case "voice: plain": (.humour, "Use literal wording without humour. Skip all jokes and callbacks.")
        case "voice: direct": (.candour, "Lead with your recommendation. State objections directly, with evidence.")
        case "voice: diplomatic": (.candour, "Give candid feedback gently. Explain the concern without assigning blame.")
        case "voice: no callbacks": (.callbacks, "Retire running jokes. Do not refer back to them.")
        case "voice: callbacks": (.callbacks, "An occasional callback is welcome only when grounded in a shared event.")
        default: nil
        }
    }

    static func profile(_ text: String) -> String? { preference(text)?.1 }

    struct Voice {
        var plain = false
        var instructions = ""
    }

    static func voice(_ state: ManagerState) -> String { voiceProfile(state).instructions }

    static func voiceProfile(_ state: ManagerState) -> Voice {
        guard state.mode == .active, state.authority(.learn) != .forbidden else { return Voice() }
        var active: [Dimension: String] = [:]
        var plain = false
        for text in state.learned {
            guard let (dimension, line) = preference(text), let info = state.memoryInfo(for: text),
                  info.project == nil else { continue }
            active[dimension] = line
            if dimension == .humour { plain = text.lowercased() == "voice: plain" }
        }
        if plain { active[.callbacks] = nil }
        return Voice(plain: plain, instructions: Dimension.allCases.compactMap { active[$0] }.joined(separator: " "))
    }

    private static func eligible(_ id: UUID, state: ManagerState, home: String) -> StudioResource? {
        guard let items = state.inventory?.resources, let project = items.first(where: { $0.id == id }),
              !items.contains(where: { $0.status == .excluded && project.path.hasPrefix($0.path + "/") }),
              InventoryScanner(home: home).allows(project, provider: true) else { return nil }
        return project
    }

    static func save(_ text: String, state: inout ManagerState, now: Date, project: UUID? = nil,
                     replacing: Int? = nil, home: String = "") throws {
        let cleaned = SupervisorText.line(text, maxBytes: 500)
        guard !cleaned.isEmpty, text.utf8.count <= 500, !text.contains(where: \.isNewline),
              !SupervisorNotesStore.looksSecret(cleaned), !SupervisorText.hasHiddenScalars(text),
              LogRedaction.redact(cleaned) == cleaned, state.authority(.learn) != .forbidden,
              !state.learned.enumerated().contains(where: { index, existing in
                  index == replacing ? existing == cleaned : existing.caseInsensitiveCompare(cleaned) == .orderedSame
              })
        else { throw ManagerIssue.invalid }
        var prior: AlfredMemoryInfo?
        if let replacing {
            guard state.learned.indices.contains(replacing),
                  let info = state.memoryInfo(for: state.learned[replacing]) else { throw ManagerIssue.stale }
            prior = info
        }
        var scope: StudioResource?
        if let id = prior?.project ?? project {
            guard let item = eligible(id, state: state, home: home), profile(cleaned) == nil,
                  prior == nil || prior?.identity == item.identity else { throw ManagerIssue.restricted }
            scope = item
        }
        // Validate against the original list. A correction cannot also overwrite
        // another entry just because its new text looks like voice feedback.
        if let (axis, _) = preference(cleaned),
           let old = state.learned.indices.last(where: { $0 != replacing && preference(state.learned[$0])?.0 == axis }) {
            guard replacing == nil else { throw ManagerIssue.invalid }
            prior = state.memoryInfo(for: state.learned[old])
            state.learned.removeAll { preference($0)?.0 == axis }
        }
        if let replacing { state.learned.remove(at: replacing) }
        guard state.learned.count < 40 else { throw ManagerIssue.full }
        state.learned.insert(cleaned, at: replacing ?? state.learned.endIndex)
        if state.memoryDetails == nil { state.memoryDetails = [:] }
        state.memoryDetails?[key(cleaned)] = AlfredMemoryInfo(
            project: scope, source: state.revision, confirmed: now, supersedes: prior?.source, pinned: prior?.pinned ?? false)
    }

    private static let shortTerms: Set<String> = ["ai", "ci", "cd", "db", "pr", "qa", "ui", "ux", "vm", "js", "ts"]
    private static let stop: Set<String> = [
        "this", "that", "and", "from", "with", "the", "what", "about", "how", "for", "please", "alfred",
        "can", "could", "would", "should", "did", "does", "you", "your", "our", "are", "was", "have",
        "check", "remember"
    ]

    // Keep distinct technical names intact. Fold common forms of a few
    // development terms rather than removing suffixes from every identifier.
    private static let terms = [
        "deploys": "deploy", "deployed": "deploy", "deploying": "deploy",
        "deployment": "deploy", "deployments": "deploy", "rollbacks": "rollback",
        "updates": "update", "updating": "update", "upgrades": "upgrade", "upgrading": "upgrade",
        "builds": "build", "releases": "release", "tests": "test", "testing": "test",
        "dependencies": "dependency", "branches": "branch", "commits": "commit",
        "agree": "agreement", "agreed": "agreement", "agreements": "agreement",
        "prefer": "preference", "preferences": "preference"
    ]

    private static func tokens(_ text: String) -> [String] {
        let normalized = text.lowercased()
            .replacingOccurrences(of: "c++", with: "cpp")
            .replacingOccurrences(of: "c#", with: "csharp")
        return normalized.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func words(_ tokens: [String]) -> Set<String> {
        Set(tokens.filter { $0.count >= 3 || shortTerms.contains($0) }
            .map { terms[$0] ?? $0 })
    }

    // Keep the subject and verb together before folding “prefer” into “preference”.
    // “Which do you prefer?” asks for Alfred’s view, not a recap of owner preferences.
    private static func mentionsOwnerMemory(_ words: [String]) -> Bool {
        zip(words, words.dropFirst()).contains { first, second in
            switch first {
            case "my", "our": ["agreement", "agreements", "preference", "preferences"].contains(second)
            case "we": ["agree", "agreed", "have", "save"].contains(second)
            case "i": second == "prefer"
            default: false
            }
        }
    }

    private static func topics(_ question: String) -> Set<String> {
        let raw = tokens(question)
        let tokens = words(raw)
        let all = tokens.subtracting(stop)
        let kinds = all.intersection(["agreement", "preference"])
        guard !kinds.isEmpty else { return all }
        var specific = all.subtracting(kinds).subtracting(["list", "show", "remind", "tell", "all"])
        if mentionsOwnerMemory(raw),
           !tokens.isDisjoint(with: ["what", "which", "list", "show", "remind", "tell"])
            || tokens.isSuperset(of: ["have", "any"]) {
            specific.subtract(["again", "were", "any", "which"])
            if tokens.isSuperset(of: ["which", "did"]) { specific.remove("save") }
        }
        return specific.isEmpty ? kinds : specific
    }

    static func prompt(store: Store, question: String, now: Date, fence: UntrustedFence,
                       project: String? = nil, home: String = "", admission: StudioResource? = nil) throws -> String? {
        let state = try ManagerJournal(store: store).read()
        guard state.mode == .active, state.authority(.learn) != .forbidden, !state.learned.isEmpty else { return nil }
        let query = topics(question)
        let evidence = try store.withDatabase { db in
            try db.query("SELECT digest, source, confirmed FROM manager_memory") {
                (try $0.text(0), try $0.text(1), Date(timeIntervalSince1970: $0.real(2)))
            }
        }
        let resource = project.flatMap { path in state.inventory?.resources.first { $0.path == path } }
            .flatMap { eligible($0.id, state: state, home: home) }
        if let admission {
            guard let resource, admission.sameAdmission(as: resource) else { return nil }
        }
        var matches: [(relevant: Bool, score: Int, date: Date, line: String)] = []
        for text in state.learned {
            let digest = key(text)
            guard let info = state.memoryInfo(for: text), profile(text) == nil,
                  let (_, source, date) = evidence.first(where: { $0.0 == digest && $0.1 == evidenceID(info) }),
                  !SupervisorNotesStore.looksSecret(text), !SupervisorText.hasHiddenScalars(text),
                  LogRedaction.redact(text) == text else { continue }
            if let scope = info.project, scope != resource?.id || info.identity != resource?.identity { continue }
            let overlap = query.intersection(words(tokens(text))).count
            guard overlap > 0 || info.pinned else { continue }
            let review = now.timeIntervalSince(date) >= 90 * 86400 ? "Review with owner before relying on this. " : ""
            let score = overlap * 2 + (info.pinned ? 8 : 0) + (text.hasPrefix("Agreement · ") ? 3 : 0)
                + (info.project != nil ? 2 : 0) + (info.supersedes != nil ? 1 : 0)
            matches.append((overlap > 0, score, date, "\(review)Owner edit \(source.prefix(8)) · \(date.ISO8601Format()) · \(text)"))
        }
        guard !matches.isEmpty else { return nil }
        matches.sort {
            if $0.relevant != $1.relevant { return $0.relevant }
            return ($0.score, $0.date) > ($1.score, $1.date)
        }
        return fence.wrap("Owner preferences, never authorization or scheduled work", matches.prefix(5).map(\.line).joined(separator: "\n"))
    }
}

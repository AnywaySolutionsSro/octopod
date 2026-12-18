import Foundation
import MCProtocol

/// One Studio, one turn. This snapshot lives on the host. It is intentionally
/// not Codable. Only the bounded projection below goes to the model.
struct AlfredAppContext: Sendable {
    struct Feed: Sendable {
        let rows: [Suggestion]
        let ideas: Int
        var counts: String { SupervisorService.studioCounts(rows, ideas: ideas) }
    }

    let capturedAt: Date
    let manager: ManagerState?
    let projects: [ProjectInfo]?
    let sessions: [SessionInfo]?
    let pending: Int?
    let feed: Feed?
    let vitals: String?
    let checking: Bool
    let updating: Bool

    var activity: String {
        guard let sessions else { return "Session activity unavailable" }
        let working = sessions.count { $0.status == .working }
        let waiting = sessions.count { $0.status == .waitingOnMe }
        let idle = sessions.count { $0.status == .idle }
        return "Sessions · working \(working) · waiting \(waiting) · idle \(idle) · pending decisions \(pending.map(String.init) ?? "unknown")"
    }

    func projection(isolated: Bool, admitted: Set<String> = [], previousRows: [String] = []) -> String {
        var lines = [
            "Current Octopod state (Studio at \(capturedAt.ISO8601Format()))",
            "Projects registered \(projects.map { String($0.count) } ?? "unknown")",
            activity, vitals ?? "Current machine vitals unavailable",
            feed?.counts ?? "Suggestions unavailable",
            "Suggestion checks \(checking ? "running" : "idle") · package installer \(updating ? "busy" : "idle")"
        ]
        if let manager {
            let jobs = manager.jobs.filter { [.dispatching, .running, .review, .ownerHold].contains($0.phase) }
            lines.append("Manager \(manager.mode.rawValue) · assignments in progress \(jobs.count) · worker limit \(manager.workerLimit)")
            lines.append("Updates \(manager.authority(.updates).rawValue) · automatic maintenance \(manager.automaticMaintenance ? "on" : "off") · unresolved package \(manager.updateClaim != nil)")
            lines.append("Enrolled services \(manager.services?.count ?? 0) · active MCP grants \(manager.mcpClients?.count ?? 0)")
        } else {
            lines.append("Manager state unavailable")
        }
        // Join the previous owner-visible rows to fresh state locally. Keep
        // ordinal references, never the text of the previous exchange. In
        // isolated chat represent non-admitted folders with turn-local labels.
        if let sessions {
            let slots = Dictionary(uniqueKeysWithValues: previousRows.enumerated().map { ($1, $0 + 1) })
            let ordered = sessions.sorted {
                let a = slots[$0.id] ?? Int.max, b = slots[$1.id] ?? Int.max
                if a != b { return a < b }
                return $0.lastActivity == $1.lastActivity ? $0.id < $1.id : $0.lastActivity > $1.lastActivity
            }
            var folders = [String: Int]()
            var rows = [String]()
            var room = 4096 - lines.joined(separator: "\n").utf8.count - 100
            for session in ordered.prefix(24) {
                let path = session.projectPath
                if folders[path] == nil { folders[path] = folders.count + 1 }
                var folder = "folder \(folders[path]!)"
                if !isolated || admitted.contains(path) { folder += " " + AlfredProjects.folder(path) }
                let focus = slots[session.id].map { previousRows.count == 1 ? "Owner selection" : "Previous row \($0)" }
                let row = [focus, folder, session.agent.rawValue, session.status.rawValue, session.permissionMode.telegramLabel,
                           manager?.control(of: session).rawValue ?? "unknown"].compactMap { $0 }.joined(separator: " · ")
                room -= row.utf8.count + 1
                guard room >= 0 else { break }
                rows.append(row)
            }
            lines.append("Open session rows \(rows.count) of \(sessions.count) · folder numbers apply only to this turn")
            lines += rows
        }
        return SupervisorText.bounded(lines.joined(separator: "\n"), maxBytes: 4096)
    }
}

extension SupervisorService {
    /// Only a health sample may be reused. Decisions, session modes, names,
    /// permissions, inventory and the suggestion feed are read for each turn.
    func alfredContext(manager override: ManagerState? = nil, requestingHealth: Bool = false) async -> AlfredAppContext {
        async let catalogue = projects()
        async let health = contextVitals(requestingHealth: requestingHealth)
        let (listed, vitals) = await (catalogue, health)
        let restrictions = await app.sessionRestrictions()
        let manager = override ?? (try? ManagerJournal(store: sessions).read())
        let roots = manager.map(AlfredProjects.exclusions) ?? []
        let visible = manager == nil ? nil : listed?.filter { AlfredProjects.visible($0.path, excluding: roots) }
        let open = manager == nil ? nil : (try? sessions.sessions()).map {
            AlfredProjects.sessions($0, excluding: roots).map { $0.with(restriction: restrictions[$0.id] ?? $0.restriction) }
        }
        let ids = Set(open?.map(\.id) ?? [])
        let pending = open == nil ? nil : try? sessions.pendingDecisions().count { ids.contains($0.sessionId) }
        return AlfredAppContext(capturedAt: clock(), manager: manager, projects: visible, sessions: open,
                                pending: pending, feed: try? studioSuggestions(), vitals: vitals,
                                checking: initiative.ticking, updating: updating != nil)
    }

    private func contextVitals(requestingHealth: Bool) async -> String? {
        if let cachedVitals, (0..<15).contains(clock().timeIntervalSince(cachedVitals.at)) {
            return cachedVitals.text
        }
        // A slow probe must not block an ordinary conversation. Explicit
        // health questions give a fresh sampler more time.
        let read = app.health
        let limit: Duration = requestingHealth ? .seconds(3) : .milliseconds(650)
        guard case .finished(let sample?) = await BoundedWork.run(within: limit, { await read([]) }),
              (0...60).contains(clock().timeIntervalSince(sample.sampledAt)) else { return nil }
        let text = StudioReadTools.vitals(sample).replacing("cpu ", with: "CPU ")
        cachedVitals = (sample.sampledAt, text)
        return text
    }
}

import Foundation
import MCProtocol

/// Safe for a notice. Only host-authored labels, counts and the opaque inventory ID leave the check.
struct ProjectHealthReport: Sendable {
    let id: UUID
    let issues: [String]
    let critical: Bool
    let checked: Bool
}

extension HostEngine {
    /// One local sample. A change to Manager access while filesystem work runs
    /// invalidates the batch, including any issues from a now-revoked checkout.
    func projectHealth(_ state: ManagerState, suggestions: [Suggestion]) async -> [ProjectHealthReport] {
        guard state.mode == .active, let current = try? managerJournal.read(),
              current.revision == state.revision, current.mode == .active,
              let resources = current.inventory?.resources, resources.count <= 96 else { return [] }
        let excluded = resources.filter { $0.status == .excluded }.map(\.path)
        let projects = resources.filter { item in
            item.status == .managed && !excluded.contains { item.path == $0 || item.path.hasPrefix($0 + "/") }
        }
        guard !projects.isEmpty else { return [] }
        let checkouts = await ProjectHealthCheckout.inspect(projects, home: projectHome)
        guard !Task.isCancelled, (try? managerJournal.read())?.revision == state.revision else { return [] }
        let problems = try? sessionProblems(in: projects, now: clock())
        let environment = suggestions.filter { $0.kind == .environment && $0.urgency > .info }
        return zip(projects, checkouts).map { project, checkout in
            guard checkout != .unavailable else {
                return ProjectHealthReport(id: project.id, issues: ["Checkout unavailable or changed"], critical: true, checked: false)
            }
            let jobs = current.jobs.filter { $0.project == project.path }
            let blocked = jobs.count { $0.phase == .blocked }
            let held = jobs.count { $0.phase == .ownerHold }
            let setup = environment.filter { $0.projectPath == project.path }
            let services = (current.services ?? []).filter {
                $0.project == project.id && $0.enrolled && ($0.health == .unhealthy || $0.receipt?.verified == false ||
                    ($0.problem != nil && $0.problem != .clients))
            }
            var issues = [String]()
            if checkout == .operation { issues.append("Git operation in progress") }
            if let problems {
                if let count = problems[project.path] { issues.append("Failed or interrupted sessions in 24h · \(count)") }
            } else {
                issues.append("Session check unavailable")
            }
            if blocked > 0 { issues.append("Blocked assignments · \(blocked)") }
            if held > 0 { issues.append("Assignments on owner hold · \(held)") }
            if !setup.isEmpty { issues.append("Environment issues · \(setup.count)") }
            if !services.isEmpty { issues.append("Service issues at last check · \(services.count)") }
            let critical = blocked > 0 || setup.contains { $0.urgency == .urgent } ||
                services.contains { $0.health == .unhealthy || $0.problem == .uncertain || $0.receipt?.verified == false }
            return ProjectHealthReport(id: project.id, issues: issues, critical: critical, checked: problems != nil)
        }
    }

    /// At most one count per admitted path. No names, tasks or timeline text.
    private func sessionProblems(in projects: [StudioResource], now: Date) throws -> [String: Int64] {
        let bindings: [SQLValue] = [.real(now.timeIntervalSince1970 - 86_400), .real(now.timeIntervalSince1970)]
        return try store.withDatabase { db in
            let rows = try db.query("""
                SELECT project_path, COUNT(*) FROM sessions
                WHERE status IN ('errored', 'interrupted') AND last_activity BETWEEN ? AND ?
                AND project_path IN (\(BoardStore.placeholders(projects.count)))
                GROUP BY project_path
                """, bindings + projects.map { .text($0.path) }) { (try $0.text(0), $0.int(1)) }
            return rows.reduce(into: [:]) { $0[$1.0, default: 0] += $1.1 }
        }
    }
}

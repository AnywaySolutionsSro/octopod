import Foundation

/// A point-in-time report. No process names, command lines or repository contents.
public struct AlfredHealth: Codable, Hashable, Sendable {
    public struct Project: Codable, Hashable, Sendable, Identifiable {
        public let id: UUID
        public let issues: [String]
        public let checked: Bool

        public init(id: UUID, issues: [String], checked: Bool) {
            self.id = id
            self.issues = issues
            self.checked = checked
        }
    }

    public let sampledAt: Date
    public let host: [String]
    public let projects: [Project]
    public let decisions: [String]
    public let routine: Int

    public init(sampledAt: Date, host: [String], projects: [Project], decisions: [String], routine: Int) {
        self.sampledAt = sampledAt
        self.host = host
        self.projects = projects
        self.decisions = decisions
        self.routine = routine
    }

    public var overview: String {
        let checked = projects.count { $0.checked }
        let attention = projects.count { !$0.issues.isEmpty }
        let studio = host.isEmpty ? "No resource warnings" : host.joined(separator: " · ")
        return "Studio · \(studio)\nProjects · \(checked) checked · \(attention) flagged · \(projects.count - checked) incomplete"
    }
}

public extension ManagerState {
    var automaticMaintenance: Bool {
        mode == .active && routineUpdates == true && [.notify, .autonomous].contains(authority(.updates))
    }

    static let routineConsent = "While idle, Alfred can install supported minor and patch updates for global npm and pnpm tools and user pip tools. Dependencies can change. Major and disruptive upgrades still need confirmation."
}

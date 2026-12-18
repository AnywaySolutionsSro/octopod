import Foundation

/// Management is separate from the driver permission mode. A worker cannot upgrade either.
public enum SessionControlMode: String, Codable, Hashable, Sendable, CaseIterable {
    case manual, assisted, managed
}

public enum ManagerMode: String, Codable, Hashable, Sendable {
    case off, active, paused, stopped
}

public enum ManagerAuthority: String, Codable, Hashable, Sendable, CaseIterable {
    case forbidden, ask, notify, autonomous
}

public enum ManagerCapability: String, Codable, Hashable, Sendable, CaseIterable {
    case delegate, review, learn, initiative, updates, tests, services, deploy, recover
}

public struct ManagerAssignment: Codable, Hashable, Sendable, Identifiable {
    public enum Phase: String, Codable, Hashable, Sendable {
        case queued, dispatching, running, ownerHold, review, blocked, cancelled, complete
    }
    public let id: UUID
    public let project: String
    public let objective: String
    public let agent: AgentKind
    public var phase: Phase = .queued
    public var worker: String?
    public var reviewer: String?
    public var reason: String?
    public var goal: UUID?
    public var boardRevision: Int?
    public var step: UUID?
    public var reviewStep: UUID?
    public var attempt = 0
    public var candidate: String?
    public var approvedReview: Bool?
    public var evidenceAfter: Date?
    public var initiative: UUID?
    /// An owner-selected suggestion keeps its identity without acquiring the
    /// scheduling restrictions of a self-directed assignment.
    public var ownerIdea: UUID?
    public var previousReviewers: [String]?
    /// Ordering only. A prerequisite never grants access to another checkout.
    public var prerequisites: [UUID]?

    public init(project: String, objective: String, agent: AgentKind, id: UUID = UUID()) {
        self.id = id
        self.project = project
        self.objective = objective
        self.agent = agent
    }
}

public struct ManagerState: Codable, Hashable, Sendable {
    public var mode: ManagerMode = .off
    public var revision = UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
    /// Missing on the wire from a Studio that still requires explicit transfers.
    public var automaticSessions: Bool? = true
    /// Older Studios reject management of Accept edits and Allow everything.
    public var managesAllModes: Bool? = true
    public var owners: [String: SessionControlMode] = [:]
    public var rules: [String: ManagerAuthority] = [:]
    public var jobs: [ManagerAssignment] = []
    public var workerLimit = 3
    public var morning = 8
    public var evening = 20
    public var inventory: StudioInventory?
    public var services: [DevelopmentService]?
    public var deployment: DeploymentState?
    public var updateClaim: ManagerUpdateClaim?
    /// Only a new, explicit grant may opt in. Older update grants covered owner commands.
    public var routineUpdates: Bool?
    /// Projected for authenticated subscribers only. A sample never changes a signed revision.
    public var health: AlfredHealth?
    public var learned: [String] = []
    public var memoryDetails: [String: AlfredMemoryInfo]?
    public var recentEvents: [String] = []
    public var claimedIdeas: [UUID]?
    public var mcpClients: [MCPGrant]?
    public var mcpReports: [MCPReport]?

    public init() {}

    public func control(of session: SessionInfo) -> SessionControlMode {
        guard mode != .off, session.drive == .structured, session.restriction == nil,
              session.agent != .unknown, managesAllModes == true || !session.permissionMode.runNeedsPresence
        else { return .manual }
        if let choice = owners[session.id] { return choice }
        // An assignment must retain its own durable binding, including after a crash.
        return automaticSessions == true && !hasAssignment(session.id) ? .managed : .manual
    }

    public func hasAssignment(_ id: String) -> Bool {
        jobs.contains {
            [.dispatching, .running, .review, .ownerHold].contains($0.phase) &&
                ($0.worker == id || $0.reviewer == id)
        }
    }

    public func authority(_ capability: ManagerCapability, project: String? = nil) -> ManagerAuthority {
        let global = rules[capability.rawValue] ?? ([.tests, .updates, .services, .deploy, .recover].contains(capability) ? .ask : .autonomous)
        guard global != .forbidden, let project else { return global }
        return rules[capability.rawValue + "|" + project] ?? global
    }
}

/// Only owner-specified inputs travel across the wire. The host chooses each job ID and phase.
public struct ManagerTask: Codable, Hashable, Sendable {
    public let project: String
    public let objective: String
    public let agent: AgentKind

    /// One-based references into the same, atomically confirmed task list.
    public let after: [Int]?

    public init(project: String, objective: String, agent: AgentKind, after: [Int]? = nil) {
        self.project = project
        self.objective = objective
        self.agent = agent
        self.after = after
    }

    /// Only list entry points interpret the optional ordering prefix. Prose
    /// from a single assignment, model reply or repository never does.
    public static func listEntry(project: String, agent: AgentKind, line: String, index: Int) -> ManagerTask? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        guard text.hasPrefix("after=") else { return ManagerTask(project: project, objective: text, agent: agent) }
        let parts = text.dropFirst(6).split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isWhitespace)
        guard parts.count == 2, parts[0].utf8.count <= 32 else { return nil }
        let refs = parts[0].split(separator: ",", omittingEmptySubsequences: false)
        let values = refs.compactMap { Int($0) }
        let objective = parts[1].trimmingCharacters(in: .whitespaces)
        guard !objective.isEmpty, values.map(String.init).joined(separator: ",") == parts[0] else { return nil }
        let task = ManagerTask(project: project, objective: objective, agent: agent, after: values)
        return task.validOrder(at: index) ? task : nil
    }

    public func validOrder(at index: Int) -> Bool {
        guard let after else { return true }
        return !after.isEmpty && after.count <= index && Set(after).count == after.count &&
            after.allSatisfy { $0 > 0 && $0 <= index }
    }

    /// Ordering gates a task. Changing the gates cannot duplicate the work.
    public static func distinct(_ tasks: [ManagerTask]) -> Bool {
        Set(tasks.map { ManagerTask(project: $0.project, objective: $0.objective, agent: $0.agent) }).count == tasks.count
    }
}

/// Commands name values and immutable IDs. No untyped command line is accepted.
public enum ManagerCommand: Codable, Sendable, Hashable {
    case session(AlfredSessionReview)
    case inspect, enable, pause, resume, stop, disable
    case transfer(session: String, to: SessionControlMode)
    case assign(project: String, objective: String, agent: AgentKind)
    case assignIdea(id: UUID, project: String, objective: String, agent: AgentKind)
    case assignList([ManagerTask])
    case cancel(UUID)
    case continueJob(UUID)
    case policy(ManagerCapability, ManagerAuthority, project: String?)
    /// Dedicated wire shape. An old policy signature cannot enroll automatic installs.
    case automaticUpdates(ManagerAuthority)
    case schedule(morning: Int, evening: Int)
    case limit(Int)
    case remember(String)
    case rememberFor(UUID, String)
    case correctMemory(Int, String)
    case pinMemory(Int, Bool)
    case resetVoice
    case forget(Int)
    case inventory(InventoryCommand)
    case service(ServiceCommand)
    case deployment(DeploymentCommand)
    case mcp(MCPAccessChange)
    case update(UpdateSelection, only: String?, digest: String)
    case acknowledgeUpdate(UUID)
}

/// A proposal for an existing structured session, checked again by the Studio.
/// The panel and the private bot both acknowledge the same concrete action.
public struct AlfredSessionReview: Codable, Sendable, Hashable {
    public enum Operation: Codable, Sendable, Hashable {
        case send(String, queue: Bool), interrupt, rename(String), restart, resume, wake, end
        case decision(UUID, allow: Bool), transfer(SessionControlMode)
        case model(String), effort(String), permission(PermissionMode), command(SessionCommand)
    }

    public let session: String
    public let operation: Operation
    public let binding: String
    public let revision: UUID

    public init(session: String, operation: Operation, binding: String, revision: UUID) {
        self.session = session
        self.operation = operation
        self.binding = binding
        self.revision = revision
    }
}

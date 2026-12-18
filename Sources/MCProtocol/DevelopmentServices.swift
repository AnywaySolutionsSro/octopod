import Foundation

/// A selector for an existing Compose container. The host resolves every path, ID and port.
public enum ServiceCommand: Codable, Hashable, Sendable {
    case inspect(project: UUID, name: String, service: String)
    case enroll(UUID), refresh(UUID), forget(UUID)
    case run(UUID, ServiceOperation)
}

public enum ServiceOperation: String, Codable, Hashable, Sendable, CaseIterable {
    case start, stop, restart
}

/// The host publishes only typed, bounded observations. Never include Docker's diagnostic text.
public struct DevelopmentService: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Hashable, Sendable {
        case running, exited, created
    }
    public enum Health: String, Codable, Hashable, Sendable {
        case healthy, unhealthy, starting, unknown = ""
    }
    public enum Problem: String, Error, Codable, Hashable, Sendable {
        case unavailable, ambiguous, unsupported, changed, clients, unknownClients, stale, uncertain

        public var message: String {
            switch self {
            case .unavailable: "Check Docker Desktop and its local socket, then refresh."
            case .ambiguous: "Check both Compose names. Exactly one existing container is required."
            case .unsupported: "Needs setup. Check the Compose file, default network, fixed loopback TCP ports and volume settings."
            case .changed: "The checkout, Compose definition or container changed. Forget this entry, inspect it and enroll again."
            case .clients: "Other containers or active clients may be using this service. Disconnect them and refresh."
            case .unknownClients: "Cannot verify clients. Check local listeners and Docker networking, then refresh."
            case .stale: "Service state changed. Refresh and review before acting."
            case .uncertain: "Outcome uncertain. Check Docker Desktop before refreshing. Octopod will not retry."
            }
        }
    }

    public struct Target: Codable, Hashable, Sendable {
        public let container: String
        public let file: String
        public let definition: String
        public let configHash: String
        public let ports: [Int]
        public let volumes: Int

        public init(container: String, file: String, definition: String, configHash: String, ports: [Int], volumes: Int) {
            self.container = container
            self.file = file
            self.definition = definition
            self.configHash = configHash
            self.ports = ports
            self.volumes = volumes
        }
    }

    public struct Receipt: Codable, Hashable, Sendable, Identifiable {
        public let id: UUID
        public let action: ServiceOperation
        public let previousStart: String
        public var verified = false

        public init(id: UUID, action: ServiceOperation, previousStart: String) {
            self.id = id
            self.action = action
            self.previousStart = previousStart
        }
    }

    public let id: UUID
    public let project: UUID
    public let name: String
    public let service: String
    public var enrolled = false
    public var target: Target?
    public var status: Status?
    public var health: Health?
    public var started: String?
    public var problem: Problem?
    public var checked: Date?
    public var receipt: Receipt?

    public init(project: UUID, name: String, service: String) {
        id = UUID()
        self.project = project
        self.name = name
        self.service = service
    }

    public var canEnroll: Bool { !enrolled && target != nil && problem == nil }

    public func permits(_ operation: ServiceOperation) -> Bool {
        guard enrolled, target != nil, problem == nil, receipt?.verified != false, let status else { return false }
        return operation == .start ? status != .running : status == .running
    }

    public var observedEffect: Bool {
        guard let receipt else { return false }
        if receipt.action == .stop { return status == .exited }
        return status == .running && started != nil && started != receipt.previousStart
    }

    public var summary: String {
        var lines = ["\(name) / \(service) · " + (enrolled ? "Enrolled" : "Preview")]
        if let target {
            lines.append("\(target.file) · \(target.definition.prefix(12)) · container \(target.container.prefix(12))")
            let ports = target.ports.map(String.init).joined(separator: ", ")
            lines.append("Local TCP \(ports.isEmpty ? "none" : ports) · \(target.volumes) volume(s)")
        }
        if let status {
            let check = health.flatMap { $0 == .unknown ? nil : $0.rawValue } ?? "no health report"
            lines.append("\(status.rawValue) · \(check)")
        }
        if let receipt {
            let result = receipt.verified ? "verified" : "unconfirmed"
            lines.append("\(receipt.action.rawValue.capitalized) · \(result) · \(receipt.id.uuidString.prefix(8))")
        }
        if let problem { lines.append(problem.message) }
        return lines.joined(separator: "\n")
    }

    public func confirmation(_ operation: ServiceOperation) -> String {
        let risk = operation == .start ? "This runs the existing container’s code." :
            "This interrupts the service. Check for unsaved work."
        return "\(operation.rawValue.capitalized) this service on the Studio?\n\n\(summary)\n\n\(risk) Octopod keeps volumes."
    }
}

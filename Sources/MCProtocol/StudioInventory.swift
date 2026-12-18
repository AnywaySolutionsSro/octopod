import Foundation

public enum InventoryCommand: Codable, Hashable, Sendable {
    case scan, scanFolder(String)
    case include(UUID), exclude(UUID), forget(UUID), admit(UUID, provider: Bool)
}

public struct StudioInventory: Codable, Hashable, Sendable {
    public var resources: [StudioResource] = []
    public var truncated = false
    public var scannedAt: Date?
    public init() {}
}

public struct StudioResource: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Hashable, Sendable {
        case observed = "Observed", managed = "Managed", excluded = "Excluded"
        case unavailable = "Unavailable", needsSetup = "Needs setup"
    }

    public let id: UUID
    public let path: String
    public let identity: String
    public let kind: String
    public let evidence: [String]
    public let lastSeen: Date
    public var status: Status
    public var provider: Bool
    /// Beginning of uninterrupted provider admission for this inventory identity.
    public var providerSince: Date?

    public init(path: String, identity: String, evidence: [String], repository: Bool, lastSeen: Date, id: UUID = UUID()) {
        self.id = id
        self.path = path
        self.identity = identity
        self.evidence = evidence
        self.kind = repository ? "Git repository" : "Development folder"
        self.lastSeen = lastSeen
        self.status = repository ? .observed : .needsSetup
        self.provider = false
    }
}

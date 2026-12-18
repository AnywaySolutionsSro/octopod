import Foundation

/// Only a native Manager command can change these grants. The client keeps the
/// Ed25519 private key. The host, subscribers and presence proofs see the public key.
public enum MCPAccessChange: Codable, Hashable, Sendable {
    case enroll(MCPGrant)
    case revoke(UUID)
}

public struct MCPGrant: Codable, Hashable, Sendable, Identifiable {
    public enum Role: String, Codable, Hashable, Sendable { case manager, worker }
    public enum Control: String, Codable, Hashable, Sendable {
        case start, send, interrupt
    }

    public let id: UUID
    public let publicKey: Data
    public let role: Role
    public let project: String
    public let assignment: UUID?
    public let session: String?
    public let controls: [Control]
    public let expires: Int
    // Set by the host after enrollment, never supplied by a client.
    public var projectIdentity: String?
    public var claims: [UUID]?

    public init(id: UUID = UUID(), publicKey: Data, role: Role, project: String, assignment: UUID? = nil,
                session: String? = nil, controls: [Control] = [], expires: Int) {
        self.id = id
        self.publicKey = publicKey
        self.role = role
        self.project = project
        self.assignment = assignment
        self.session = session
        self.controls = controls
        self.expires = expires
    }
}

/// A worker's claim is displayed separately from the Manager's verification.
public struct MCPReport: Codable, Hashable, Sendable {
    public let assignment: UUID
    public let session: String
    public let text: String
    public let result: Bool

    public init(assignment: UUID, session: String, text: String, result: Bool) {
        self.assignment = assignment
        self.session = session
        self.text = text
        self.result = result
    }
}

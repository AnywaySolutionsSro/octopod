import CryptoKit
import Foundation

/// A scope identifies one enrollment, never a project with a similar name.
public struct AlfredMemoryInfo: Codable, Hashable, Sendable {
    public let project: UUID?
    public let identity: String?
    public var source: UUID
    public let confirmed: Date
    public let supersedes: UUID?
    public var pinned: Bool

    public init(project: StudioResource?, source: UUID, confirmed: Date, supersedes: UUID? = nil, pinned: Bool = false) {
        self.project = project?.id
        identity = project?.identity
        self.source = source
        self.confirmed = confirmed
        self.supersedes = supersedes
        self.pinned = pinned
    }

    public static func digest(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }
}

public extension ManagerState {
    func memoryInfo(for text: String) -> AlfredMemoryInfo? {
        memoryDetails?[AlfredMemoryInfo.digest(text)]
    }

    func memoryScope(for text: String) -> String {
        guard let info = memoryInfo(for: text) else { return "Scope unavailable" }
        guard let id = info.project else { return "Global" }
        guard let project = inventory?.resources.first(where: { $0.id == id && $0.identity == info.identity }) else {
            return "Former project"
        }
        return URL(fileURLWithPath: project.path).lastPathComponent
    }
}

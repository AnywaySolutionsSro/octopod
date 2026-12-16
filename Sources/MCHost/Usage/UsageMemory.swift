import Foundation
import MCProtocol

/// Why a kept usage file was not read.
enum UsageMemoryError: Error, Equatable {
    case tooLarge
    case otherVersion(Int)
}

/// Each agent's last subscription windows, kept in `usage.json` in the host folder (0600,
/// replaced atomically) so a restart does not lose them (`HostEngine+UsageMemory`). Claude's
/// windows arrive only from a live session or a probe the user asks for; without this file
/// they would stay unknown after every restart until one of those happens.
struct UsageMemory: Codable, Equatable {
    static let version = 1
    static let maxBytes = 16_384
    /// Windows kept per agent; the agents report a handful.
    static let maxWindows = 8

    var version = Self.version
    var agents: [Entry]

    init(agents: [Entry]) {
        self.agents = agents
    }

    /// One agent's windows as `AgentLimits` held them.
    struct Entry: Codable, Equatable {
        let agent: AgentKind
        let windows: [Window]
        let rejected: Bool
        let usingOverage: Bool
        let observedAt: Date
    }

    /// One window, with its early reset (`resetEarlyAt`) and whether a probe read it.
    struct Window: Codable, Equatable {
        let window: UsageWindow
        let probed: Bool
    }

    /// The kept windows; nil when there is no file. Throws for a file that is not ours, too
    /// large, unreadable or from another version.
    static func load(from url: URL) throws -> UsageMemory? {
        guard let data = try HostPaths.existingFile(url.path)?.data else { return nil }
        guard data.count <= maxBytes else { throw UsageMemoryError.tooLarge }
        let memory = try JSONDecoder().decode(UsageMemory.self, from: data)
        guard memory.version == version else { throw UsageMemoryError.otherVersion(memory.version) }
        return memory
    }

    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try HostPaths.replaceAtomically(try encoder.encode(self), at: url.path, mode: 0o600)
    }
}

extension HostPaths {
    /// Each agent's last usage windows (`UsageMemory`).
    public var usageMemory: URL { root.appendingPathComponent("usage.json") }
}

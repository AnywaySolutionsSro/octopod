import Foundation
import MCProtocol

/// One row of a project's Artifacts tab: an artifact and the session that listed it.
public struct ProjectArtifact: Identifiable, Hashable, Sendable {
    public let sessionId: String
    public let sessionName: String
    public let artifact: ArtifactInfo

    public var id: String { ArtifactsModel.key(artifact, sessionId: sessionId) }
}

/// The project page's **Artifacts** tab (ART2): the newest artifacts across the project's
/// sessions, live and ended. The client lists each session as the session's own panel does
/// (`listArtifacts`), so every path is the host's checked one (inside the project or the
/// session's scratchpad, no symlink escape, no secrets) and every download names the session
/// that listed it. The host has no listing of its own for a project.
enum ProjectArtifacts {
    /// The sessions listed, most recently active first.
    static let maxSessions = 20
    /// The rows shown, newest first.
    static let maxShown = 200

    /// The sessions to list: the most recently active `maxSessions`.
    static func listed(_ sessions: [SessionRowModel]) -> [SessionRowModel] {
        Array(sessions.sorted { $0.lastActivity > $1.lastActivity }.prefix(maxSessions))
    }

    /// The listed artifacts of `sessions`, each file once (the first session in `sessions`
    /// that lists it keeps it: sessions in one checkout list the same changed files), newest
    /// first, at most `maxShown`.
    static func rows(_ sessions: [SessionRowModel], listings: [String: [ArtifactInfo]]) -> [ProjectArtifact] {
        var seen: Set<String> = []
        var rows: [ProjectArtifact] = []
        for session in listed(sessions) {
            for artifact in listings[session.id] ?? [] where seen.insert(artifact.projectPath + "/" + artifact.relativePath).inserted {
                rows.append(ProjectArtifact(sessionId: session.id, sessionName: session.name, artifact: artifact))
            }
        }
        let sorted = rows.sorted {
            ($0.artifact.modifiedAt, $1.artifact.relativePath) > ($1.artifact.modifiedAt, $0.artifact.relativePath)
        }
        return Array(sorted.prefix(maxShown))
    }
}

extension ArtifactsModel {
    /// Lists every session the tab shows again.
    func refresh(sessions: [SessionRowModel]) {
        for session in ProjectArtifacts.listed(sessions) {
            refresh(sessionId: session.id)
        }
    }

    /// One of the tab's sessions is still being listed.
    func isLoading(_ sessions: [SessionRowModel]) -> Bool {
        ProjectArtifacts.listed(sessions).contains { loading.contains($0.id) }
    }

    /// The row ⌘O opens: the selected one while it is shown, else the first.
    func selected<Row>(_ rows: [Row], key: (Row) -> String) -> Row? {
        rows.first { key($0) == selectedKey } ?? rows.first
    }
}

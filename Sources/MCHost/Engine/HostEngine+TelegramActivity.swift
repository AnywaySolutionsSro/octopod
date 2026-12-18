import Foundation
import MCProtocol

extension HostEngine {
    func telegramActivity(_ text: String, state: ManagerState) throws -> String? {
        guard let request = AlfredActivity.match(text) else { return nil }
        switch request {
        case .ownership:
            return """
            Enable Manager once. My supervision is automatic for unrestricted structured Claude and Codex sessions in Plan, Rules engine, Accept edits and Allow everything. Each keeps its permissions. Terminal sessions stay manual. I respect saved exceptions and assignment holds.
            Say “Show my sessions”, “Tell Claude in demo to run the tests” or “Manage the demo session”.
            Use /sessions for IDs and ownership. To change one session, send
            /transfer sessionID manual|assisted|managed
            Replace sessionID and choose one mode. Choose managed for Alfred. Check the preview and confirm. Manager must be active to act. Starting new assignments needs separate project access.
            """
        case .sessions:
            return try telegramSessions(state)
        case .projects(let scope):
            let listed = knownProjects()
            let ids = scope.page != nil ? telegramAssignmentIDs(state, listed: listed) : nil
            return try scope.reply(projects: listed, sessions: store.sessions(), state: state,
                                   assignmentIDs: ids, omitAside: &omitProjectAside)
        }
    }

    func telegramSessions(_ state: ManagerState) throws -> String {
        let (answer, choice) = try sessionDirectory(state, page: .init(includeEmpty: false, offset: 0))
        sessionQuestion = choice
        return answer
    }
}

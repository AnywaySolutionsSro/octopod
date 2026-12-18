import Foundation
import MCProtocol

extension HostEngine {
    typealias SessionPreview = (summary: String, review: AlfredSessionReview)

    func prepareSessionAction(_ operation: AlfredSessionReview.Operation, row: SessionInfo,
                              state: ManagerState) async throws -> SessionPreview {
        let preview = try sessionActionPreview(operation, row: row, state: state)
        if operation == .command(.export) {
            try await ensureExportHistory(preview.review)
        }
        return preview
    }

    private func ensureExportHistory(_ review: AlfredSessionReview) async throws {
        guard let row = try session(review.session) else { throw ManagerIssue.stale }
        await seedColdHistory(of: row)
        guard let held = await timeline?.heldItems(row.id), !held.isEmpty else { throw ManagerIssue.unsupportedAction }
        guard let current = try session(row.id),
              try sessionActionPreview(review.operation, row: current, state: managerJournal.read()).review == review else {
            throw ManagerIssue.stale
        }
    }

    /// Only typed operations with a complete, reproducible preview may cross
    /// either confirmation boundary. Never dispatch a model-supplied command.
    func sessionActionPreview(_ operation: AlfredSessionReview.Operation, row: SessionInfo,
                              state: ManagerState) throws -> SessionPreview {
        guard state.mode == .active else { throw ManagerIssue.unavailable }
        guard row.drive == .structured, row.agent != .unknown, drive.paused[row.id] == nil,
              !compose.modeSwitches.contains(row.id),
              telegramVisible(row, excluding: AlfredProjects.exclusions(state)) else { throw ManagerIssue.ineligible }
        switch operation {
        case .send(_, true), .command(.review), .command(.queueDelete), .command(.cleanBackground):
            guard row.agent == .codex else { throw ManagerIssue.unsupportedAction }
        case .command(.reloadPlugins):
            guard row.agent == .claude else { throw ManagerIssue.unsupportedAction }
        case .command(.fork):
            guard row.agent == .codex, compose.codexForkEnabled else { throw ManagerIssue.unsupportedAction }
        case .command(.export):
            guard timeline != nil else { throw ManagerIssue.unsupportedAction }
        case .model, .effort, .restart:
            guard lifecycle != nil else { throw ManagerIssue.unsupportedAction }
        default: break
        }
        let current = supervisorSessionState(sessionId: row.id)
        let summary: String
        switch operation {
        case .decision(let id, let allow):
            guard try store.decision(id: id)?.sessionId == row.id else { throw ManagerIssue.stale }
            summary = try telegramDecision(id, allow: allow, state: state)
        case .transfer(let mode):
            var checked = state
            let previous = state.control(of: flagged(row))
            guard previous != mode else { throw ManagerIssue.invalid }
            try checked.transfer(flagged(row), to: mode)
            let warning = mode == .managed ? "\nExisting standing grants may become active." : ""
            summary = "Switch \(AlfredProjects.sessionTarget(row)) from \(previous.rawValue) to \(mode.rawValue)?" + warning
        case .send(let text, let queue):
            guard !queue || row.status == .working,
                  case .preview(let label, _) = try telegramSessionPreview(row, message: text, state: state, queue: queue) else {
                throw ManagerIssue.ineligible
            }
            summary = label
        case .interrupt:
            guard case .preview(let label, _) = try telegramSessionPreview(row, message: nil, state: state) else {
                throw ManagerIssue.ineligible
            }
            summary = label
        default:
            let action = try sessionActionLabel(operation, row: row, current: current)
            var lines = [action, AlfredProjects.sessionTarget(row),
                         "Currently \(row.status.rawValue) · \(row.permissionMode.telegramLabel)"]
            if row.permissionMode == .bypass || operation == .permission(.bypass) {
                lines.append("Allow everything lets this agent run commands, delete files and push changes without further approval.")
            }
            if state.hasAssignment(row.id) { lines.append("This puts the assignment on hold until you return it.") }
            summary = lines.joined(separator: "\n")
        }
        guard TelegramJournal.previewParts(summary) != nil else { throw ManagerIssue.invalid }
        let binding = Self.telegramDigest([telegramBinding(row), current?.effort ?? "", summary].joined(separator: "\u{0}"))
        return (summary, AlfredSessionReview(session: row.id, operation: operation, binding: binding, revision: state.revision))
    }

    private func sessionActionLabel(_ operation: AlfredSessionReview.Operation, row: SessionInfo,
                                    current: SupervisorSessionState?) throws -> String {
        switch operation {
        case .resume:
            guard [.interrupted, .errored].contains(row.status) else { throw ManagerIssue.ineligible }
            return "Resume this conversation?"
        case .command(.stopTask(let id)), .command(.queueDelete(let id)):
            guard [.idle, .working].contains(row.status), id.utf8.count <= 128,
                  id.wholeMatch(of: /[\w.-]+/) != nil else { throw ManagerIssue.invalid }
            return operation == .command(.stopTask(id: id)) ? "Stop background task \(id)?" : "Delete queued message \(id)?"
        default:
            guard row.status == .idle else { throw ManagerIssue.ineligible }
        }
        switch operation {
        case .rename(let title):
            guard case .success(let checked) = SessionTitle.check(title), checked == title, title != row.title,
                  TelegramJournal.safe(title), !SupervisorNotesStore.looksSecret(title) else { throw ManagerIssue.invalid }
            return "Rename this session to “\(title)”?"
        case .model(let model):
            guard current?.models.contains(model) == true, model != row.model else { throw ManagerIssue.invalid }
            return "Switch model to \(model)?"
        case .effort(let effort):
            guard SessionControlTools.isEffortName(effort), current?.effort != effort else { throw ManagerIssue.invalid }
            return "Set reasoning effort to \(effort)?"
        case .permission(let permission):
            guard permission != row.permissionMode else { throw ManagerIssue.invalid }
            return "Change permission mode to \(permission.telegramLabel)? This can restart the agent."
        case .restart: return "Restart the agent on its current conversation?"
        case .wake: return "Wake this agent?"
        case .end: return "End this session? This closes its terminals and removes its timeline and attachments from Octopod."
        case .command(.compact(nil)): return "Compact this conversation?"
        case .command(.newConversation): return "Start a new conversation and clear this session’s current context?"
        case .command(.review(.uncommitted)): return "Ask the agent to review uncommitted changes?"
        case .command(.fork(nil)): return "Fork the current conversation?"
        case .command(.export): return "Write the conversation as Markdown in the project folder on the Studio? This can include private messages."
        case .command(.reloadPlugins): return "Reload agent plugins?"
        case .command(.reloadSkills): return "Reload agent skills?"
        case .command(.cleanBackground): return "Clean up background tasks?"
        default: throw ManagerIssue.invalid
        }
    }

    /// The Manager revision consumes the card before any driver await, even on failure.
    func performSessionReview(_ review: AlfredSessionReview, revision: UUID) async throws -> ManagerState {
        let id = review.session
        let state = try managerJournal.read()
        guard revision == review.revision, revision == state.revision, let row = try session(id),
              try sessionActionPreview(review.operation, row: row, state: state).review == review else {
            throw ManagerIssue.stale
        }
        if review.operation == .command(.export) { try await ensureExportHistory(review) }
        func claim(ownerInput: Bool) throws {
            let claimed = try managerJournal.edit(expected: revision, event: "Requested session action", at: clock()) { _ in }
            reportManager(claimed)
            if ownerInput { try managerOwnerInput(id) }
        }
        // Transfers claim their own revision. A permission change acquires its
        // own mode lock, and answering an approval does not take over a worker.
        let reserveMode: Bool
        switch review.operation {
        case .transfer: reserveMode = false
        case .decision: try claim(ownerInput: false); reserveMode = false
        case .permission: try claim(ownerInput: true); reserveMode = false
        default: try claim(ownerInput: true); reserveMode = true
        }
        if reserveMode { compose.modeSwitches.insert(id) }
        defer { if reserveMode { compose.modeSwitches.remove(id) } }
        let replies: [ServerMessage]
        switch review.operation {
        case .transfer(let mode):
            return try await manage(.transfer(session: id, to: mode), revision: revision)
        case .decision(let request, let allow):
            replies = await decide(id: request, DecisionWish(verdict: allow ? .allow : .deny))
        case .permission(let mode):
            replies = await setSessionMode(mode, of: id)
        case .send(let text, let queue):
            replies = await sendText(Outgoing(sessionId: id, text: text, clientId: UUID(), mentions: nil, queue: queue),
                                     client: nil, attachShellContext: false)
        case .interrupt: replies = await interruptSession(id)
        case .rename(let title): replies = renameSession(id, title: title)
        case .restart: replies = await handle(.restartSession(sessionId: id))
        case .resume: replies = await handle(.resumeSession(sessionId: id))
        case .wake: replies = await wakeSession(id)
        case .end: replies = await retire(id)
        case .model(let value): replies = await handle(.setSessionModel(sessionId: id, model: value, effort: nil))
        case .effort(let value): replies = await handle(.setSessionModel(sessionId: id, model: nil, effort: value))
        case .command(let command): replies = await runCommand(command, in: id, client: nil)
        }
        for reply in replies {
            switch reply {
            case .error, .failure: throw ManagerIssue.sessionFailed
            default: break
            }
        }
        return try managerJournal.read()
    }
}

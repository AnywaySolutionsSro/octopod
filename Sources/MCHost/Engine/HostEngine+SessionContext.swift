import Foundation
import MCProtocol

extension HostEngine {
    func sessionCandidates(_ action: AlfredSessionRequest.Action, state: ManagerState) throws -> [SessionInfo] {
        let all = try store.sessions()
        let roots = AlfredProjects.exclusions(state)
        let resumable = all.filter { [.interrupted, .errored].contains($0.status) && telegramVisible($0, excluding: roots) }
        let open = AlfredProjects.sessions(all, excluding: roots)
        switch action {
        case .operation(.resume): return resumable
        case .context: return open + resumable
        default: return open
        }
    }

    /// Explicit local read. The transcript never becomes a prompt or a future
    /// turn's instruction. A cold read restores the same history the UI uses.
    func sessionContext(_ row: SessionInfo, state: ManagerState) async throws -> String {
        let roots = AlfredProjects.exclusions(state)
        guard row.drive == .structured, telegramVisible(row, excluding: roots) else { throw ManagerIssue.ineligible }
        let conversation = conversationIdentity(row.id)
        let excerpts = await supervisorExcerpts(of: row, limit: 6)
        let activity = await supervisorSessionActivity(sessionId: row.id, limit: 4)
        guard conversation == conversationIdentity(row.id), let current = supervisorSessionState(sessionId: row.id),
              current.session.projectPath == row.projectPath, current.session.agent == row.agent,
              current.session.drive == .structured, telegramVisible(current.session, excluding: roots),
              try managerJournal.read().revision == state.revision else { throw ManagerIssue.stale }
        let session = current.session
        var lines = [AlfredProjects.sessionTarget(row),
                     "\(session.status.rawValue) · \(session.permissionMode.telegramLabel) · Pending approvals \(current.pendingApprovals)"]
        if let model = session.model, AlfredProjects.label(model) == model { lines.append("Model \(model)") }
        if current.needsLogin { lines.append("Sign in on the Studio to continue.") }
        if !activity.isEmpty {
            let recent = SessionReadTools.describe(activity: activity)
            if let safe = Self.excerptLine(recent, bytes: 580) { lines.append("Recent activity · " + safe) }
        }
        lines.append(excerpts.isEmpty ? "No recent conversation text is available." : "Recent messages (excerpts)")
        for item in excerpts {
            lines.append(Self.excerptLine(item, bytes: 400) ?? "[sensitive message withheld]")
        }
        let result = lines.joined(separator: "\n")
        guard TelegramJournal.safe(result) else { throw ManagerIssue.restricted }
        return result
    }

    private static func excerptLine(_ item: String, bytes: Int) -> String? {
        guard item.utf8.count <= 16_384, !SessionReadTools.touchesSecrets(item),
              !SupervisorNotesStore.looksSecret(item), TelegramJournal.safe(item, limit: 16_384) else { return nil }
        return SupervisorText.line(item, maxBytes: bytes)
    }

    func panelSessionReply(_ text: String, screen: SupervisorContext?, client: ClientOutbox?,
                           service: SupervisorService) async -> [ServerMessage]? {
        guard text.utf8.count <= SupervisorService.maxThreadMessageBytes, !SupervisorText.hasHiddenScalars(text),
              AlfredStudioRequest.match(text) == nil, AlfredSuggestions.match(text) == nil else { return nil }
        do {
            let context = try await service.takePanelChoice(client)
            guard context != nil || AlfredSessionRequest.directory(text) != nil ||
                    AlfredSessionRequest.parse(AlfredSessionRequest.line(text)) != nil ||
                    AlfredSessionRequest.explicitLookup(AlfredSessionRequest.line(text)) else { return nil }
            guard let client, client.canManage else {
                return [.error("Use Octopod on the Studio or a paired Mac to access a session.")]
            }
            let state = try managerJournal.read()
            guard let resolution = try resolveSession(text, state: state, context: context) else {
                guard let context, context.valid(at: clock(), state: state), screen?.area != .doctor else { return nil }
                return await service.sendGlobal(text, context: screen, client: client, previousRows: context.ids)
            }
            let answer: String
            var review: AlfredSessionReview?
            var choice: AlfredSessionRequest.Context?
            switch resolution {
            case .reply(let body, let selection):
                answer = body
                choice = selection
            case .missing(let action):
                if case .status = action {
                    let line = AlfredSessionRequest.line(text)
                    guard AlfredSessionRequest.explicitLookup(line) else { return nil }
                    return try await service.publishSessionExchange(text, answer: "I couldn’t match an open session. Ask “Show my sessions” for the current list.", review: nil, client: client)
                }
                return [.error("I couldn’t match an available session. Try its project, agent or session ID.")]
            case .context(let row):
                answer = try await sessionContext(row, state: state)
                choice = sessionChoice([row], question: nil, state: state)
            case .decision(let row, let allow):
                guard telegramVisible(row, excluding: AlfredProjects.exclusions(state)) else { throw ManagerIssue.ineligible }
                let pending = try store.pendingDecisions().filter { $0.sessionId == row.id }
                guard pending.count == 1, let decision = pending.first else {
                    return [.error("Choose one pending decision in Octopod.")]
                }
                let preview = try await prepareSessionAction(.decision(decision.id, allow: allow), row: row, state: state)
                answer = preview.summary
                review = preview.review
            case .action(let row, let operation):
                guard telegramVisible(row, excluding: AlfredProjects.exclusions(state)) else { throw ManagerIssue.ineligible }
                let preview = try await prepareSessionAction(operation, row: row, state: state)
                answer = preview.summary
                review = preview.review
            }
            return try await service.publishSessionExchange(text, answer: answer, review: review, client: client, choice: choice)
        } catch {
            return [.error((error as? ManagerIssue)?.rawValue ?? HostErrorText.storeFailure)]
        }
    }
}

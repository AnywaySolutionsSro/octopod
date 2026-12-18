import Foundation
import MCProtocol

extension PermissionMode {
    var telegramLabel: String {
        switch self {
        case .rules: "Rules engine"
        case .plan: "Plan"
        case .acceptEdits: "Accept edits"
        case .bypass: "Allow everything"
        }
    }
}

extension HostEngine {
    func rememberSession(_ id: String, state: ManagerState) {
        guard let row = try? session(id), telegramVisible(row, excluding: AlfredProjects.exclusions(state)) else {
            sessionQuestion = nil
            return
        }
        sessionQuestion = sessionChoice([row], question: nil, state: state)
    }

    /// The local resolver has no provider tools. Fail closed on ambiguous,
    /// expired or withdrawn choices, even if only one session remains open.
    func sessionConversation(_ text: String, state: ManagerState, context: AlfredSessionRequest.Context?) async throws -> TelegramReply? {
        guard !text.hasPrefix("/") else { return nil }
        let line = AlfredSessionRequest.line(text)
        let simple = line.lowercased().replacing(#/[?!.]+$/#, with: "")
        switch simple {
        case "what needs my approval", "show pending approvals", "show my pending decisions", "what needs my attention":
            return await handleTelegram(.pending)
        case "resume alfred", "resume manager", "resume management":
            return await handleTelegram(.resume)
        default: break
        }
        if let m = simple.wholeMatch(of: #/(approve|deny|reject) (?:the )?request ([a-f0-9-]{36})/#),
           let id = UUID(uuidString: String(m.2)) {
            return try await telegramControl((m.1 == "approve" ? "/approve " : "/deny ") + id.uuidString, state: state)
        }

        guard let resolution = try resolveSession(text, state: state, context: context) else { return nil }
        switch resolution {
        case .reply(let answer, let choice):
            sessionQuestion = choice
            return .text(answer)
        case .missing:
            return .text("I couldn’t match an open session. Say “Show my sessions”, then name the project, agent or session.")
        case .context(let row):
            let answer = try await sessionContext(row, state: state)
            sessionQuestion = sessionChoice([row], question: nil, state: state)
            return .text(answer)
        case .action(let row, .send(let message, false)):
            return try telegramSessionPreview(row, message: message, state: state)
        case .action(let row, .interrupt): return try telegramSessionPreview(row, message: nil, state: state)
        case .decision(let row, let allow):
            let pending = try store.pendingDecisions().filter { $0.sessionId == row.id }
            guard pending.count == 1, let decision = pending.first else {
                return .text("I need one pending decision for this session. Ask “What needs my approval?”")
            }
            return try await telegramControl((allow ? "/approve " : "/deny ") + decision.id.uuidString, state: state)
        case .action(let row, .transfer(let mode)):
            if state.control(of: flagged(row)) == mode {
                return .text("This session is already \(mode.rawValue). No change needed.")
            }
            return try await telegramControl("/transfer \(row.id) \(mode.rawValue)", state: state)
        case .action(let row, let operation):
            let preview = try await prepareSessionAction(operation, row: row, state: state)
            return try TelegramIntent.change(.session(preview.review), state.revision).preview(preview.summary)
        }
    }
}

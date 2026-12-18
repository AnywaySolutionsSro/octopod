import Foundation
import MCPBridge
import MCProtocol
import MCSocket

extension HostEngine {
    public nonisolated func listenForMCP(in helpers: URL) throws -> UnixSocketServer? {
        let helper = helpers.appendingPathComponent(MCPLink.program)
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return nil }
        return try MCPLink.listen(path: paths.root.appendingPathComponent(MCPLink.socketName).path, helper: helper) {
            [weak self] key, request in
            await self?.mcpReply(to: request, key: key) ?? .refused
        }
    }

    /// The peer identity comes from a verified signature. No caller-supplied
    /// type, session or project can expand the enrolled scope.
    private struct MCPContext {
        let state: ManagerState
        let client: MCPGrant
        let sessions: [SessionInfo]

        var jobs: [ManagerAssignment] { state.jobs.filter { $0.project == client.project } }

        func permits(_ tool: MCPTool) -> Bool {
            guard tool.role == client.role else { return false }
            if let control = tool.control, !client.controls.contains(control) { return false }
            if let capability = tool.authority {
                guard [.notify, .autonomous].contains(state.authority(capability, project: client.project)),
                      [.notify, .autonomous].contains(state.authority(.delegate, project: client.project))
                else { return false }
            }
            return true
        }

        func worker(of job: ManagerAssignment) throws -> SessionInfo {
            guard job.project == client.project,
                  let worker = sessions.first(where: { $0.id == job.worker }),
                  state.permitsMCPWorker(worker, for: job) else { throw ManagerIssue.ineligible }
            return worker
        }

        func status(_ session: SessionInfo) -> String {
            let assignment = jobs.first { $0.worker == session.id || $0.reviewer == session.id }
            let jobID = assignment?.id.uuidString ?? "none"
            return "\(session.id) · \(session.agent.rawValue) · \(session.status.rawValue) · assignment \(jobID)"
        }
    }

    private func mcpContext(_ key: Data) throws -> MCPContext {
        try Task.checkCancellation()
        let state = try managerJournal.read()
        guard state.mode == .active, let grant = state.mcpClients?.first(where: { $0.publicKey == key }),
              grant.expires > Int(clock().timeIntervalSince1970),
              inventoryAllows(grant.project, state: state, provider: true),
              scanExplicitProjects().contains(where: { $0.path == grant.project && $0.isGitRepository }) ||
                  admittedProject(grant.project, state: state) != nil,
              grant.projectIdentity == (try Self.mcpProjectIdentity(grant.project))
        else { throw ManagerIssue.restricted }
        // The driver reports live restrictions separately from the persisted session.
        let sessions = try store.sessions().map(flagged).filter {
            $0.projectPath == grant.project && $0.drive == .structured && $0.restriction == nil
        }
        let context = MCPContext(state: state, client: grant, sessions: sessions)
        if let assignment = grant.assignment {
            guard let job = context.jobs.first(where: { $0.id == assignment }) else { throw ManagerIssue.ineligible }
            if grant.controls == [.start] {
                guard job.phase == .queued, job.worker == nil else { throw ManagerIssue.ineligible }
            } else {
                guard try context.worker(of: job).id == grant.session else { throw ManagerIssue.ineligible }
            }
        } else if grant.role != .manager || !grant.controls.isEmpty {
            throw ManagerIssue.ineligible
        }
        return context
    }

    func mcpReply(to request: MCPRequest, key: Data) async -> MCPReply {
        do {
            let context = try mcpContext(key)
            switch request {
            case .discover:
                return .tools(MCPTool.allCases.filter(context.permits))
            case .call(let tool, let args):
                guard tool.valid(args), context.permits(tool) else { throw ManagerIssue.restricted }
                return try await performMCP(tool, args, context)
            }
        } catch { return .refused }
    }

    private func performMCP(_ tool: MCPTool, _ args: [String: String], _ context: MCPContext) async throws -> MCPReply {
        let client = context.client
        let jobID = args["assignment_id"].flatMap(UUID.init(uuidString:)) ?? client.assignment
        let job = context.jobs.first { $0.id == jobID }
        switch tool {
        case .list:
            return .text(context.sessions.prefix(100).map(context.status).joined(separator: "\n"))
        case .status:
            guard let session = context.sessions.first(where: { $0.id == args["session_id"] }) else { throw ManagerIssue.invalid }
            return .text(context.status(session))
        case .assignment, .brief:
            guard let job, Self.shareableMCPText(job.objective) else { throw ManagerIssue.invalid }
            return .text("\(job.id) · \(job.phase.rawValue)\n\(job.objective)")
        case .progress, .result:
            guard let job, let text = args["text"], Self.shareableMCPText(text) else { throw ManagerIssue.invalid }
            let worker = try context.worker(of: job)
            let report = MCPReport(assignment: job.id, session: worker.id, text: text, result: tool == .result)
            try recordMCP(tool, context, target: job.id) { state in
                state.mcpReports = [report] + (state.mcpReports ?? []).prefix(15)
            }
            return .text("Recorded for verification.")
        case .review, .start:
            guard let job, !managerRunning, mcpDispatch == nil else { throw ManagerIssue.ineligible }
            if tool == .review {
                let worker = try context.worker(of: job)
                guard [.idle, .done].contains(worker.status) else { throw ManagerIssue.ineligible }
            } else {
                guard client.assignment == job.id, job.phase == .queued, job.worker == nil else { throw ManagerIssue.ineligible }
            }
            try recordMCP(tool, context, target: job.id) { _ in }
            mcpDispatch = (job.id, context.client, tool == .review)
            defer { mcpDispatch = nil }
            await dispatchManager(only: job.id)
            return .text("Manager checked this assignment for dispatch. Read its current status before retrying.")
        case .send, .interrupt:
            return try await performMCPControl(tool, args, context)
        }
    }

    /// Rechecked during checkout, driver start and initial prompt delivery.
    /// A native pass never depends on MCP. The Manager serializes all passes.
    func mcpDispatchAllowed(_ job: ManagerAssignment, state: ManagerState) -> Bool {
        guard let origin = mcpDispatch else { return true }
        let client = origin.client
        guard !Task.isCancelled, state.mode == .active, client.role == .manager,
              job.id == origin.assignment, job.project == client.project,
              let current = state.jobs.first(where: { $0.id == job.id && $0.project == job.project }),
              origin.review == (job.candidate != nil), state.mcpClients?.contains(client) == true,
              client.expires > Int(clock().timeIntervalSince1970),
              let identity = try? Self.mcpProjectIdentity(job.project), client.projectIdentity == identity,
              [.autonomous, .notify].contains(state.authority(.delegate, project: job.project))
        else { return false }
        if origin.review {
            guard [.running, .dispatching].contains(current.phase),
                  let worker = job.worker, current.worker == worker,
                  state.owners[worker] == .managed, drive.restrictions[worker] == nil else { return false }
            return [.autonomous, .notify].contains(state.authority(.review, project: job.project))
        }
        return [.queued, .dispatching].contains(current.phase) && client.assignment == job.id && client.controls == [.start]
    }

    private static func shareableMCPText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !SupervisorText.hasHiddenScalars(text) && !SupervisorNotesStore.looksSecret(text) &&
            LogRedaction.redact(text) == text
    }

    private func recordMCP(
        _ tool: MCPTool, _ context: MCPContext, target: UUID, change: (inout ManagerState) throws -> Void
    ) throws {
        try Task.checkCancellation()
        let client = context.client
        guard client.expires > Int(clock().timeIntervalSince1970) else { throw ManagerIssue.stale }
        let label = "MCP " + client.id.uuidString + " · " + tool.rawValue + " · " + target.uuidString
        let changed = try managerJournal.edit(expected: context.state.revision, event: label, at: clock(), change)
        reportManager(changed)
        if let capability = tool.authority, let notify = managerNotifier,
           changed.authority(capability, project: client.project) == .notify ||
               changed.authority(.delegate, project: client.project) == .notify {
            Task { await notify("MCP client \(client.id.uuidString.prefix(8)) requested \(tool.rawValue).") }
        }
    }

    private func performMCPControl(
        _ tool: MCPTool, _ args: [String: String], _ context: MCPContext
    ) async throws -> MCPReply {
        guard let sessionID = args["session_id"], sessionID == context.client.session,
              let request = args["request_id"].flatMap(UUID.init(uuidString:)),
              context.client.claims?.contains(request) != true,
              grantedSessionRefusal(sessionID, working: tool == .interrupt) == nil
        else { throw ManagerIssue.ineligible }

        let inputID = UUID()
        let text = args["text"] ?? ""
        if tool == .send {
            guard Self.shareableMCPText(text), GrantText.refusal(text) == nil,
                  !GrantText.folded(text).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("!"),
                  !ShellContext.holdsBoundary(text), !Self.hasControlCharacters(text),
                  await markGrantAuthored(inputID, sessionId: sessionID)
            else { throw ManagerIssue.invalid }
        }

        // Recheck after the timeline hop. Consume the request UUID durably
        // before any driver call. No automatic launch, shell context or retry.
        let current = try mcpContext(context.client.publicKey)
        guard current.state.revision == context.state.revision, !managerRunning,
              grantedSessionRefusal(sessionID, working: tool == .interrupt) == nil,
              let driver = liveDriver(sessionID) else { throw ManagerIssue.stale }
        if tool == .send {
            guard let job = current.jobs.first(where: { $0.id == current.client.assignment }),
                  job.goal == job.id, let plan = try BoardStore(store: store).plan(job.id),
                  plan.goal.status == .active, plan.goal.revision == job.boardRevision,
                  plan.steps.contains(where: { $0.id == job.step && $0.sessionId == sessionID })
            else { throw ManagerIssue.stale }
        }
        try recordMCP(tool, current, target: request) { state in
            try state.claimMCPRequest(request, for: current.client)
        }
        do {
            if tool == .interrupt {
                try await driver.interrupt()
                return .text("Interrupt requested.")
            }
            let input = AgentInput(clientId: inputID, text: text, mentions: [], queueForNextTurn: false)
            let receipt = try await driver.send(input)
            if receipt == .startedTurn { _ = setStatus(of: sessionID, to: .working) }
            return .text(receipt == .queued ? "Queued." : "Delivered.")
        } catch {
            return .uncertain
        }
    }
}

extension ManagerState {
    /// Compare the full grant, including earlier claims, inside the journal transaction.
    mutating func claimMCPRequest(_ request: UUID, for client: MCPGrant) throws {
        guard var clients = mcpClients, let i = clients.firstIndex(of: client) else { throw ManagerIssue.stale }
        var claims = clients[i].claims ?? []
        guard claims.count < 64, !claims.contains(request) else { throw ManagerIssue.invalid }
        claims.append(request)
        clients[i].claims = claims
        mcpClients = clients
    }
}

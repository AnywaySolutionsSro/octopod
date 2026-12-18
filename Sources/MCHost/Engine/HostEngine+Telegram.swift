import CryptoKit
import Foundation
import MCProtocol

/// Only called by the enrolled Telegram bridge. Each signed-in chat has a one-use
/// callback bound to a specific message. Never decode a wire ClientMessage here.
extension HostEngine {
    /// An emergency receipt survives a restart until the local change is durable.
    /// This path does not depend on a working network, bot credential or model.
    @discardableResult
    public func applyTelegramEmergency(_ command: TelegramCommand) async throws -> ManagerMode? {
        guard command == .stop || command == .revoke else { throw ManagerIssue.invalid }
        if command == .stop {
            let current = try managerJournal.read()
            if current.mode != .off {
                return try await manage(.stop, revision: current.revision).mode
            }
        }
        try await revokeStandingGrants()
        // A damaged Manager journal cannot undo or block a verified revocation.
        return try? managerJournal.read().mode
    }

    enum TelegramIntent: Codable {
        case change(ManagerCommand, UUID)
        case decision(UUID, Bool, String, UUID)
        case control(String, String?, UUID, String)

        func preview(_ summary: String) throws -> TelegramReply {
            guard TelegramJournal.previewParts(summary) != nil else {
                return .text("Cannot show the complete preview safely. Select a smaller action or review it in Octopod.")
            }
            return .preview(summary: summary, action: try JSONEncoder().encode(self).base64EncodedString())
        }
    }

    public func handleTelegram(
        _ command: TelegramCommand, reply: (@Sendable (String) async -> Void)? = nil
    ) async -> TelegramReply {
        let context = sessionQuestion
        sessionQuestion = nil
        do {
            let offer = command.emergency ? nil : try await supervisor?.takeTelegramOffer(for: command)
            let state: ManagerState
            let change: ManagerCommand
            switch command {
            case .status, .pending:
                state = try managerJournal.read()
                let sessions = try store.sessions()
                let excluded = AlfredProjects.exclusions(state)
                let visible = Set(sessions.filter { telegramVisible($0, excluding: excluded) }.map(\.id))
                let pending = try store.pendingDecisions().filter { visible.contains($0.sessionId) }
                if command == .pending {
                    return .text(pending.isEmpty ? "No pending decisions." : pending.prefix(12).map {
                        "\($0.id) · \($0.toolName) · \($0.sessionId)"
                    }.joined(separator: "\n") + "\nSay “Approve the request in demo” with your project name, or “Deny request” or “Approve request” followed by the decision ID for an exact preview.")
                }
                // Reserve room for every ID in a full queue, even when a title
                // contains private data or multi-scalar emoji.
                let ids = state.jobs.map { "\($0.id.uuidString.prefix(8)) · \($0.phase.rawValue)" }
                let jobs = zip(state.jobs, ids).map { job, id in
                    guard TelegramJournal.safe(job.objective) else { return id }
                    let title = String(job.objective.prefix(40))
                    return title.utf16.count <= 80 && TelegramJournal.safe(title) ? id + " · " + title : id
                }
                let header = "Manager \(state.mode.rawValue) · \(sessions.count) sessions · \(pending.count) pending\n"
                let footer = "\n/job id for details · /help for commands"
                let report = header + jobs.joined(separator: "\n") + footer
                // Joining safe titles can still create sensitive patterns across newlines.
                return .text(TelegramJournal.safe(report) ? report : header + ids.joined(separator: "\n") + footer)
            case .pause, .resume:
                state = try managerJournal.read()
                if command == .resume {
                    return try TelegramIntent.change(.resume, state.revision).preview("Resume Alfred and his queued work on this Studio?")
                }
                change = .pause
            case .stop:
                try await applyTelegramEmergency(.stop)
                return .text("Manager stopped or off. Standing grants revoked. Check in-flight actions in /activity.")
            case .revoke:
                let mode = try await applyTelegramEmergency(.revoke)
                return .text(TelegramJournal.revokeReceipt(mode))
            case .confirm(let action):
                state = try managerJournal.read()
                guard let data = Data(base64Encoded: action),
                      let intent = try? JSONDecoder().decode(TelegramIntent.self, from: data) else { throw ManagerIssue.stale }
                switch intent {
                case .change(let request, let revision):
                    guard revision == state.revision else { throw ManagerIssue.stale }
                    // Legacy transfer cards lack a conversation binding.
                    if case .transfer = request { throw ManagerIssue.stale }
                    change = request
                case .control(let id, let message, let revision, let binding):
                    guard state.revision == revision, let current = try session(id),
                          binding == telegramBinding(current) else { throw ManagerIssue.stale }
                    return try await telegramSessionControl(current, message: message, state: state)
                case .decision(let id, let allow, let digest, let revision):
                    guard state.revision == revision else { throw ManagerIssue.stale }
                    let summary = try telegramDecision(id, allow: allow, state: state)
                    guard Self.telegramDigest(summary) == digest else { throw ManagerIssue.stale }
                    let messages = await decide(id: id, DecisionWish(verdict: allow ? .allow : .deny))
                    if messages.contains(where: { if case .error = $0 { return true }; return false }) {
                        return .text("Decision \(id) could not be delivered. Check /pending before trying again.")
                    }
                    let outcome = try store.decision(id: id)?.status.rawValue ?? "unavailable"
                    return .text("Decision \(id) · \(outcome)")
                }
            case .chat(let text):
                state = try managerJournal.read()
                if let activity = try telegramActivity(text, state: state) { return .text(activity) }
                if text.hasPrefix("/askproject ") {
                    let parts = text.split(maxSplits: 2, whereSeparator: \.isWhitespace)
                    guard parts.count == 3, state.mode == .active, let supervisor,
                          let notify = reply ?? managerNotifier else { throw ManagerIssue.unavailable }
                    let project = try telegramProject(String(parts[1]), state: state)
                    return await supervisor.telegramMessage(String(parts[2]), memoryProject: project,
                                                            revision: state.revision, notify: notify)
                }
                let memory = ManagerOffer.ownerMemory(text)
                if state.mode == .active, memory != nil || ManagerOffer.isMemoryStatement(text) {
                    guard let preference = memory else {
                        if state.authority(.learn) == .forbidden { throw ManagerIssue.restricted }
                        return .text(ManagerOffer.invalidMemory)
                    }
                    switch state.authority(.learn) {
                    case .autonomous, .notify:
                        _ = try await manage(.remember(preference), revision: state.revision)
                        return .text("Remembered · " + preference)
                    case .ask:
                        return try TelegramIntent.change(.remember(preference), state.revision).preview("Remember this?\n" + preference)
                    case .forbidden:
                        throw ManagerIssue.restricted
                    }
                }
                if let supervisor, let request = AlfredSuggestions.match(text) {
                    return .text(await supervisor.requestSuggestions(request, client: nil, remote: true))
                }
                if let supervisor, let request = AlfredStudioRequest.match(text) {
                    let report = try await supervisor.studioReport(request, manager: state)
                    guard let batch = report.batch else { return .text(report.text) }
                    return try TelegramIntent.change(.update(batch.selection, only: nil, digest: batch.id), report.revision)
                        .preview(report.text + "\n\n" + batch.summary)
                }
                if let response = try await telegramControl(text, state: state) { return response }
                if let response = try await sessionConversation(text, state: state, context: context) { return response }
                if ManagerOffer.accepts(text) {
                    guard state.mode == .active else { throw ManagerIssue.unavailable }
                    if let offer, offer.revision == state.revision {
                        if let review = try await sessionConversation(offer.command, state: state, context: nil) { return review }
                        if let review = try await telegramControl(offer.command, state: state) { return review }
                    }
                    return .text("No current proposal in this chat. Send a fresh instruction.")
                }
                guard let supervisor, let notify = reply ?? managerNotifier else { throw ManagerIssue.unavailable }
                let previous = context.flatMap { $0.valid(at: clock(), state: state) ? $0.ids : nil }
                return await supervisor.telegramMessage(text, revision: state.revision, previousRows: previous ?? [], notify: notify)
            }
            let latest = try await manage(change, revision: state.revision)
            if case .session(let review) = change {
                rememberSession(review.session, state: latest)
                return .text("Session action accepted for \(review.session).")
            }
            if case .deployment = change {
                return .text(latest.deployment?.summary ?? change.event)
            }
            if case .service(let request) = change {
                let selected = latest.services?.first { service in
                    switch request {
                    case .inspect(let project, let name, let label):
                        service.project == project && service.name == name && service.service == label
                    case .enroll(let id), .refresh(let id), .run(let id, _), .forget(let id):
                        service.id == id
                    }
                }
                guard let selected else { return .text(change.event) }
                return .text("\(change.event)\n\(selected.id.uuidString.prefix(8)) · \(selected.summary)")
            }
            return .text(change.event)
        } catch {
            return .text((error as? ManagerIssue)?.rawValue ?? HostErrorText.storeFailure)
        }
    }

    static func telegramDigest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func telegramProject(_ name: String, state: ManagerState) throws -> StudioResource {
        let matches = managerProjects(state).filter { $0.name == name || Self.telegramDigest($0.path).prefix(12) == name }
        guard matches.count == 1, let project = matches.first,
              let resource = state.inventory?.resources.first(where: { $0.path == project.path }) else { throw ManagerIssue.invalid }
        return resource
    }

    func telegramAssignmentIDs(_ state: ManagerState, listed: [ProjectInfo]?) -> [String] {
        managerProjects(state, listed: listed).map {
            "\(Self.telegramDigest($0.path).prefix(12)) · \(AlfredProjects.folder($0.path))"
        }
    }

    private func managerProjects(_ state: ManagerState, listed: [ProjectInfo]? = nil) -> [ProjectInfo] {
        var seen = Set<String>()
        let extra = state.inventory?.resources.compactMap { admittedProject($0.path, state: state) } ?? []
        return ((listed ?? scanProjects()) + extra).filter {
            $0.isGitRepository && seen.insert($0.path).inserted && inventoryAllows($0.path, state: state, provider: true)
        }
    }

    private func telegramPath(_ path: String) -> String {
        path.hasPrefix(projectHome + "/") ? "~" + path.dropFirst(projectHome.count) : path
    }

    func conversationIdentity(_ id: String) -> String? {
        registry.conversation(of: id) ?? storedLaunch(id).conversationId
    }

    func telegramBinding(_ session: SessionInfo) -> String {
        Self.telegramDigest([session.id, session.name, session.title ?? "", session.agent.rawValue,
                             session.projectPath, checkoutRoot(of: session).path,
                             session.permissionMode.rawValue, session.model ?? "", session.status.rawValue,
                             conversationIdentity(session.id) ?? "",
                             String(session.lastActivity.timeIntervalSince1970.bitPattern)].joined(separator: "\u{0}"))
    }

    func telegramVisible(_ row: SessionInfo, excluding roots: Set<String>) -> Bool {
        flagged(row).restriction == nil && AlfredProjects.label(row.id) != "[withheld]"
            && AlfredProjects.visible(row.projectPath, excluding: roots)
    }

    /// An owner-confirmed message is direct input to an existing agent. It
    /// grants no project access to Alfred, new assignments or standing grants.
    func telegramControlRefusal(_ row: SessionInfo, message: String?, state: ManagerState) -> String? {
        guard state.mode == .active else {
            return state.mode == .off ? "Choose Enable Manager in Octopod first." : "Management is paused. Say “Resume Alfred” first."
        }
        guard row.drive == .structured, row.agent != .unknown, drive.paused[row.id] == nil,
              telegramVisible(row, excluding: AlfredProjects.exclusions(state)) else { return ManagerIssue.ineligible.rawValue }
        if compose.modeSwitches.contains(row.id) {
            return "Session permissions are changing. Wait for the change to finish, then ask again."
        }
        if let message {
            guard row.status == .idle || row.status == .working else {
                return "This session is waiting or unavailable. Ask “What needs my approval?” or check it in Octopod."
            }
            guard TelegramJournal.safe(message), GrantText.refusal(message) == nil,
                  !sessionTextNeedsPresence(message, session: row), !SupervisorNotesStore.looksSecret(message)
            else { return "I can’t send that safely. Use plain text without secrets, file mentions or commands." }
        } else if row.status != .working && row.status != .waitingOnMe {
            return "There’s no active turn to interrupt. The session is \(row.status.rawValue)."
        }
        return nil
    }

    func telegramSessionPreview(_ session: SessionInfo, message: String?, state: ManagerState,
                                queue: Bool = false) throws -> TelegramReply {
        if let reason = telegramControlRefusal(session, message: message, state: state) { return .text(reason) }
        let target = AlfredProjects.sessionTarget(session)
        let effect = state.hasAssignment(session.id) ? "Assignment stays on hold until you return it."
            : "Session stays \(state.control(of: session).rawValue)."
        var lines = [message == nil ? "Interrupt this turn?" : "Send to this \(session.status.rawValue) session?",
                     target, session.permissionMode.telegramLabel, effect]
        if let message {
            if queue {
                lines[0] = "Queue after the current turn? It may run under the permissions in force then."
            } else if session.status == .working {
                lines.append("The current turn may still use earlier permissions, including Allow everything. This message can steer it immediately.")
            }
            if session.permissionMode == .bypass {
                lines.append("This agent can run commands, delete files and push changes without further approval.")
            } else if session.permissionMode == .acceptEdits {
                lines.append("This agent can edit files without further approval.")
            }
            lines += ["Message to the agent", message, "End of message"]
        }
        return try TelegramIntent.control(session.id, message, state.revision, telegramBinding(session))
            .preview(lines.joined(separator: "\n"))
    }

    private func telegramSessionControl(_ session: SessionInfo, message: String?, state: ManagerState) async throws -> TelegramReply {
        let id = session.id
        if let reason = telegramControlRefusal(session, message: message, state: state) { return .text(reason) }
        // Reserve the mode across driver startup and the write. A pending
        // change could otherwise give the instruction more authority than shown.
        compose.modeSwitches.insert(id)
        defer { compose.modeSwitches.remove(id) }
        let responses: [ServerMessage]
        if let message {
            responses = await sendText(Outgoing(sessionId: id, text: message, clientId: UUID(), mentions: nil, queue: false),
                                       client: nil, attachShellContext: false)
        } else {
            try managerOwnerInput(id)
            responses = await interruptSession(id)
        }
        if responses.contains(where: { if case .error = $0 { return true }; return false }) {
            return .text("Delivery uncertain. Inspect the session before retrying.")
        }
        if state.hasAssignment(id), let current = try? managerJournal.read(), current.mode == .active,
           current.jobs.contains(where: { $0.phase == .ownerHold && ($0.worker == id || $0.reviewer == id) }) {
            rememberSession(id, state: current)
        } else {
            rememberSession(id, state: state)
        }
        return .text(message == nil ? "Interrupt requested." : "Sent to \(id).")
    }

    func telegramDecision(_ id: UUID, allow: Bool, state: ManagerState) throws -> String {
        guard let row = try store.decision(id: id), row.status == .pending,
              let session = try session(row.sessionId), session.drive == .structured,
              telegramVisible(session, excluding: AlfredProjects.exclusions(state)),
              session.status == .waitingOnMe, liveDriver(row.sessionId) != nil,
              !row.detailTruncated, row.question == nil, row.plan == nil, row.form == nil,
              !SupervisorContext.isSecretRelated(row), !row.detail.isEmpty else { throw ManagerIssue.ineligible }
        let label = allow ? "Allow once" : "Deny"
        let project = AlfredProjects.folder(session.projectPath)
        let context = "\(session.agent.rawValue) · \(session.permissionMode.rawValue) · \(telegramBinding(session).prefix(12))"
        return "\(label) · \(project) · \(row.sessionId) · \(row.id)\n\(context)\n\(row.toolName)\nAgent request follows\n\(row.detail)\n" +
            row.notes.joined(separator: "\n") + "\nEnd of request. \(label)?"
    }

    func telegramControl(_ text: String, state: ManagerState) async throws -> TelegramReply? {
        let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let verb = parts.first?.lowercased() ?? ""
        let arg = parts.count == 2 ? String(parts[1]) : ""
        let values = arg.split(whereSeparator: \.isWhitespace).map(String.init)
        func preview(_ command: ManagerCommand, _ summary: String) throws -> TelegramReply {
            try TelegramIntent.change(command, state.revision).preview(summary)
        }
        if let scope = UpdateSelection.request(text) ?? (verb == "/updates" ? values.first.flatMap(UpdateSelection.init(rawValue:)) : nil) {
            guard state.mode == .active, let supervisor, state.authority(.updates) != .forbidden else {
                throw ManagerIssue.unavailable
            }
            let only = verb == "/updates" && values.count > 1 ? Suggestion.id(kind: scope.kind, subject: values[1]) : nil
            guard verb != "/updates" || values.count <= 2 else { throw ManagerIssue.invalid }
            guard let batch = await supervisor.updatePreview(scope, only: only, allPages: only == nil) else {
                return .text("No matching updates in the current suggestions.")
            }
            let request = ManagerCommand.update(scope, only: only, digest: batch.id)
            // Only the scheduled health check can authorize a background install.
            // A request to install now always reviews the foreground command.
            return try preview(request, batch.summary)
        }
        switch verb {
        case "/help", "/start":
            return .text("""
            Octopod commands
            Try “Show my sessions”, “Tell Claude in demo to run the tests” or “Stop the demo session”.
            /status · /health · /job jobID · /sessions · /projects [page] · /pending · /activity
            /assign project claude|codex objective
            /list then one project claude|codex objective per line
            Add after=1,2 before an objective to wait for earlier reviews.
            /send sessionID text · /interrupt sessionID
            /cancel jobID · /continue jobID · /transfer sessionID manual|assisted|managed
            /approve decisionID · /deny decisionID
            /suggestions · /idea id claude|codex · /updates casks|formulae|npm|pnpm|pip [package]
            /checkedupdate · /mcp · /revokemcp id
            /inventory · /scan · /admit id · /exclude id · /include id · /forgetproject id
            /services · /inspectservice inventoryID name service · /service id enroll|refresh|forget|start|stop|restart
            /deployment · /deploy 20hex 20hex · /recover · /deploycheck · /enrolldeploy · /forgetdeploy
            /inspectdeploy owner/repo staging|production tag deploy.yml recover.yml healthHost
            /remember text · /rememberfor project text · /askproject project question
            /memory [page] · /correct number text · /pin number · /unpin number · /forget number · /resetvoice
            /schedule morningHour eveningHour · /limit workers
            /policy [capability level [projectID]] · /pause · /resume · /stop · /revoke
            """)
        case "/health":
            guard values.isEmpty else { throw ManagerIssue.invalid }
            return .text(healthSummary(state))
        case "/sessions":
            return .text(try telegramSessions(state))
        case "/activity":
            let pending = state.updateClaim.map {
                (managerBatch == nil ? "Interrupted. Inspect before /checkedupdate" : "In progress") + " · " + $0.label + "\n"
            } ?? ""
            return .text((pending + state.recentEvents.joined(separator: "\n")).nonemptyManagerText)
        case "/checkedupdate":
            guard managerBatch == nil, let claim = state.updateClaim else { throw ManagerIssue.invalid }
            return try preview(.acknowledgeUpdate(claim.id), "I checked this interrupted update. Clear the hold without retrying?\n\(claim.label)")
        case "/mcp":
            return .text((state.mcpClients ?? []).map {
                "\($0.id.uuidString.prefix(8)) · \($0.role.rawValue) · \(telegramPath($0.project))"
            }.joined(separator: "\n").nonemptyManagerText)
        case "/revokemcp":
            let matches = (state.mcpClients ?? []).filter { $0.id.uuidString.lowercased().hasPrefix(arg.lowercased()) }
            guard arg.count >= 8, matches.count == 1, let grant = matches.first else { throw ManagerIssue.invalid }
            return try preview(.mcp(.revoke(grant.id)), "Revoke \(grant.role.rawValue) \(grant.id) for \(telegramPath(grant.project))?")
        case "/send", "/interrupt":
            let args = arg.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
            guard args.count == (verb == "/send" ? 2 : 1), let session = try session(args[0]) else {
                throw ManagerIssue.ineligible
            }
            return try telegramSessionPreview(session, message: args.count == 2 ? args[1] : nil, state: state)
        case "/suggestions":
            let rows = await supervisor?.suggestions(projectPath: nil).items ?? []
            return .text(rows.prefix(40).map { "\($0.kind.rawValue) · \($0.subject.prefix(60))" }.joined(separator: "\n").nonemptyManagerText)
        case "/idea":
            guard values.count == 2, values[0].count >= 8,
                  let agent = AgentKind(rawValue: values[1]), agent != .unknown else { throw ManagerIssue.invalid }
            let rows = await supervisor?.suggestions(projectPath: nil).items.filter {
                $0.kind == .idea && $0.subject.lowercased().hasPrefix(values[0].lowercased())
            } ?? []
            guard rows.count == 1, let item = rows.first, let path = item.projectPath,
                  case .openIdea(let id) = item.action, !state.hasClaimedIdea(id),
                  await supervisor?.ownerSuggestion(id, project: path) != nil else { throw ManagerIssue.stale }
            let objective = item.title + "\n" + item.detail
            return try preview(.assignIdea(id: id, project: path, objective: objective, agent: agent),
                "Assign this suggestion to \(agent.rawValue) in a new worktree of \(telegramPath(path))?\n\n\(objective)")
        case "/approve", "/deny":
            guard let id = UUID(uuidString: arg) else { throw ManagerIssue.invalid }
            let allow = verb == "/approve"
            let summary = try telegramDecision(id, allow: allow, state: state)
            return try TelegramIntent.decision(id, allow, Self.telegramDigest(summary), state.revision).preview(summary)
        case "/assign", "/list":
            let lines = verb == "/list" ? arg.split(whereSeparator: \.isNewline).map(String.init) : [arg]
            guard (1...12).contains(lines.count) else { throw ManagerIssue.invalid }
            let projects = managerProjects(state)
            let entries: [ManagerTask]
            if verb == "/list", let list = ManagerOffer.taskList(lines) {
                entries = list
            } else if verb == "/assign", case .assign(let name, let agent, let text) = ManagerOffer.direct("/assign " + arg) {
                entries = [ManagerTask(project: name, objective: text, agent: agent)]
            } else { throw ManagerIssue.invalid }
            let tasks = try entries.map { task -> ManagerTask in
                let matches = projects.filter { $0.name == task.project || Self.telegramDigest($0.path).prefix(12) == task.project }
                guard matches.count == 1, let project = matches.first else { throw ManagerIssue.invalid }
                return ManagerTask(project: project.path, objective: task.objective, agent: task.agent, after: task.after)
            }
            guard ManagerTask.distinct(tasks) else { throw ManagerIssue.invalid }
            let summary = tasks.enumerated().map { index, task in
                let order = task.after.map { " · after " + $0.map(String.init).joined(separator: ",") } ?? ""
                return "\(index + 1). \(telegramPath(task.project)) · \(task.agent.rawValue)\(order)\n\(task.objective)"
            }.joined(separator: "\n\n")
            return try preview(.assignList(tasks), "Queue \(tasks.count) assignment(s) in new worktrees with separate reviews?\n\n" + summary)
        case "/job", "/cancel", "/continue":
            let jobs = state.jobs.filter { $0.id.uuidString.lowercased().hasPrefix(arg.lowercased()) }
            guard arg.count >= 8, jobs.count == 1, let job = jobs.first else { throw ManagerIssue.invalid }
            if verb == "/job" {
                var lines = ["\(job.id) · \(job.phase.rawValue)", "\(job.agent.rawValue) · \(telegramPath(job.project))",
                             String(job.objective.prefix(600))]
                if let reason = job.reason { lines.append(reason) }
                for id in job.prerequisites ?? [] {
                    let phase = state.jobs.first(where: { $0.id == id })?.phase.rawValue ?? "archived"
                    lines.append("After \(id.uuidString.prefix(8)) · \(phase)")
                }
                if let worker = job.worker { lines.append("Worker \(worker) · corrections \(job.attempt)/2") }
                if let reviewer = job.reviewer { lines.append("Reviewer \(reviewer)") }
                if let sha = job.candidate { lines.append("Local candidate \(sha.prefix(20)) \(sha.dropFirst(20))") }
                return .text(lines.joined(separator: "\n"))
            }
            if verb == "/continue" {
                let review = job.candidate.map { sha in
                    " Approve one independent review of \(sha.prefix(20)) \(sha.dropFirst(20))?"
                } ?? ""
                return try preview(.continueJob(job.id), "Return \(job.id) to managed ownership?\(review)\n\(job.objective)")
            }
            return try preview(.cancel(job.id), "Cancel \(job.id) and interrupt its managed work?\n\(job.objective)")
        case "/transfer":
            guard values.count == 2, let mode = SessionControlMode(rawValue: values[1]),
                  let session = try session(values[0]) else { throw ManagerIssue.invalid }
            guard telegramVisible(session, excluding: AlfredProjects.exclusions(state)) else { throw ManagerIssue.ineligible }
            let transfer = try sessionActionPreview(.transfer(mode), row: session, state: state)
            return try preview(.session(transfer.review), transfer.summary)
        case "/inventory":
            let rows = state.inventory?.resources ?? []
            return .text(rows.prefix(32).map {
                "\($0.id.uuidString.prefix(8)) · \($0.status.rawValue) · \(URL(fileURLWithPath: $0.path).lastPathComponent)"
            }.joined(separator: "\n").nonemptyManagerText)
        case "/scan":
            return try preview(.inventory(.scan), "Scan configured and standard development roots on this Studio for project metadata?")
        case "/deployment": return .text(state.deployment?.summary ?? "No deployment target enrolled.")
        case "/inspectdeploy", "/enrolldeploy", "/forgetdeploy", "/deploy", "/recover", "/deploycheck":
            let action: DeploymentCommand
            switch verb {
            case "/inspectdeploy":
                guard values.count == 6, let environment = DeploymentTarget.Environment(rawValue: values[1]) else {
                    throw ManagerIssue.invalid
                }
                let target = DeploymentTarget(repository: values[0], environment: environment, tag: values[2],
                                              deploy: values[3], recover: values[4], healthHost: values[5])
                guard target.valid else { throw ManagerIssue.invalid }
                action = .inspect(target)
            case "/deploy":
                guard values.count == 2, values.allSatisfy({ $0.count == 20 }) else { throw ManagerIssue.invalid }
                action = .deploy(values.joined())
            case "/enrolldeploy": action = .enroll
            case "/forgetdeploy": action = .forget
            case "/recover": action = .recover
            default: action = .refresh
            }
            guard let summary = action.confirmation(in: state) else { throw ManagerIssue.invalid }
            return try preview(.deployment(action), summary)
        case "/services":
            let rows = state.services ?? []
            return .text(rows.map {
                "\($0.id.uuidString.prefix(8)) · \($0.name)/\($0.service) · \($0.status?.rawValue ?? "unknown")"
            }.joined(separator: "\n").nonemptyManagerText)
        case "/inspectservice":
            guard values.count == 3, values[0].count >= 8 else { throw ManagerIssue.invalid }
            let matches = state.inventory?.resources.filter { $0.id.uuidString.lowercased().hasPrefix(values[0].lowercased()) } ?? []
            guard matches.count == 1, let project = matches.first else { throw ManagerIssue.invalid }
            return try preview(.service(.inspect(project: project.id, name: values[1], service: values[2])),
                               "Inspect local Compose \(values[1]) / \(values[2]) in \(telegramPath(project.path))?")
        case "/service":
            guard values.count == 2, values[0].count >= 8 else { throw ManagerIssue.invalid }
            let rows = state.services?.filter { $0.id.uuidString.lowercased().hasPrefix(values[0].lowercased()) } ?? []
            guard rows.count == 1, let service = rows.first else { throw ManagerIssue.invalid }
            switch values[1] {
            case "enroll":
                guard service.canEnroll else { throw ManagerIssue.invalid }
                return try preview(.service(.enroll(service.id)), "Enroll until revoked?\n" + service.summary)
            case "refresh": return try preview(.service(.refresh(service.id)), "Refresh status?\n" + service.summary)
            case "forget": return try preview(.service(.forget(service.id)), "Forget service?\n" + service.summary)
            default:
                guard let operation = ServiceOperation(rawValue: values[1]), service.permits(operation) else { throw ManagerIssue.invalid }
                return try preview(.service(.run(service.id, operation)), service.confirmation(operation))
            }
        case "/admit", "/exclude", "/include", "/forgetproject":
            let matches = state.inventory?.resources.filter { $0.id.uuidString.lowercased().hasPrefix(arg.lowercased()) } ?? []
            guard arg.count >= 8, matches.count == 1, let resource = matches.first else { throw ManagerIssue.invalid }
            let action: InventoryCommand = switch verb {
            case "/admit": .admit(resource.id, provider: true)
            case "/exclude": .exclude(resource.id)
            case "/include": .include(resource.id)
            default: .forget(resource.id)
            }
            let path = telegramPath(resource.path)
            let effect = verb == "/admit" ? "Allow managed work and provider access" : String(verb.dropFirst())
            return try preview(.inventory(action), "\(effect) · \(path) · \(resource.id)?")
        case "/resetvoice":
            return try preview(.resetVoice, "Reset communication preferences and keep all other agreements?")
        case "/memory":
            let pages = max(1, (state.learned.count + 3) / 4)
            guard let page = Int(arg.isEmpty ? "1" : arg), (1...pages).contains(page) else { throw ManagerIssue.invalid }
            var lines = state.learned.indices.dropFirst((page - 1) * 4).prefix(4).map { index -> String in
                let text = state.learned[index]
                let info = state.memoryInfo(for: text)
                let pin = info?.pinned == true ? " · pinned" : ""
                let evidence = info.map { " · \($0.confirmed.ISO8601Format()) · \($0.source.uuidString.prefix(8))" } ?? ""
                return "\(index + 1). \(text)\n\(state.memoryScope(for: text))\(pin)\(evidence)"
            }
            if page < pages { lines.append("Next · /memory \(page + 1)") }
            return .text(lines.joined(separator: "\n").nonemptyManagerText)
        case "/rememberfor":
            let parts = arg.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { throw ManagerIssue.invalid }
            let project = try telegramProject(String(parts[0]), state: state)
            let line = String(parts[1])
            return try preview(.rememberFor(project.id, line), "Remember only for \(telegramPath(project.path))?\n" + line)
        case "/correct", "/pin", "/unpin":
            let parts = arg.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let first = parts.first, let n = Int(first), n > 0, n <= state.learned.count else { throw ManagerIssue.invalid }
            let old = state.learned[n - 1]
            guard state.memoryInfo(for: old) != nil else { throw ManagerIssue.stale }
            let scope = state.memoryScope(for: old)
            if verb == "/correct" {
                guard parts.count == 2 else { throw ManagerIssue.invalid }
                let replacement = String(parts[1])
                return try preview(.correctMemory(n - 1, replacement), "Correct memory · \(scope)?\n\(old)\nReplace with\n\(replacement)")
            }
            guard parts.count == 1 else { throw ManagerIssue.invalid }
            let label = verb == "/pin" ? "Pin for every matching conversation" : "Unpin"
            return try preview(.pinMemory(n - 1, verb == "/pin"), "\(label) · \(scope)?\n\(old)")
        case "/remember":
            return try preview(.remember(arg), "Save this memory for later conversations?\n" + arg)
        case "/forget":
            guard let n = Int(arg), n > 0, n <= state.learned.count else { throw ManagerIssue.invalid }
            return try preview(.forget(n - 1), "Forget this memory?\n" + state.learned[n - 1])
        case "/schedule":
            guard values.count == 2, let am = Int(values[0]), let pm = Int(values[1]) else { throw ManagerIssue.invalid }
            return try preview(.schedule(morning: am, evening: pm), "Set everyday briefings to \(am):00 and \(pm):00 Studio time?")
        case "/limit":
            guard let limit = Int(arg) else { throw ManagerIssue.invalid }
            return try preview(.limit(limit), "Change the worker limit from \(state.workerLimit) to \(limit)?")
        case "/policy":
            if values.isEmpty {
                return .text(ManagerCapability.allCases.map { "\($0.rawValue) · \(state.authority($0).rawValue)" }.joined(separator: "\n"))
            }
            guard [2, 3].contains(values.count), let kind = ManagerCapability(rawValue: values[0]),
                  let level = ManagerAuthority(rawValue: values[1]) else { throw ManagerIssue.invalid }
            var project: String?
            if values.count == 3 {
                let matches = managerProjects(state).filter { Self.telegramDigest($0.path).prefix(12) == values[2] }
                guard matches.count == 1, let resolved = matches.first else { throw ManagerIssue.invalid }
                project = resolved.path
            }
            let scope = project.map(telegramPath) ?? "all projects"
            let before = state.authority(kind, project: project).rawValue
            let warning = kind == .tests && [.notify, .autonomous].contains(level)
                ? "\nTest runners execute project code with the Studio account’s access. Enable only for trusted projects." : ""
            let question = "Change \(kind.rawValue) for \(scope) from \(before) to \(level.rawValue) until revoked?"
            if kind == .updates && [.notify, .autonomous].contains(level) {
                guard project == nil else { throw ManagerIssue.invalid }
                return try preview(.automaticUpdates(level), question + "\n" + ManagerState.routineConsent)
            }
            return try preview(.policy(kind, level, project: project), question + warning)
        default:
            return verb.hasPrefix("/") ? .text("Unknown command. Use /help.") : nil
        }
    }
}

private extension String {
    var nonemptyManagerText: String { isEmpty ? "Nothing here yet." : self }
}

import Foundation
import MCProtocol

extension HostEngine {
    var managerJournal: ManagerJournal { ManagerJournal(store: store) }

    public func setManagerNotifier(_ send: @escaping @Sendable (String) async -> Void) {
        managerNotifier = send
    }

    public func setManagerUrgent(_ send: @escaping @Sendable (String) async -> Void) {
        managerUrgent = send
    }

    public func setManagerTelegram(_ bridge: TelegramBridge) {
        managerNotifier = { [weak bridge] text in await bridge?.notify(text) }
        managerUrgent = { [weak bridge] text in await bridge?.notifyDecision(text) }
        managerNoticeQueue = { [weak bridge] text, urgent in
            await bridge?.enqueueNotice(text, urgent: urgent) == true
        }
    }

    func reportManager(_ state: ManagerState) {
        for (id, client) in managerSubscribers {
            guard client.canManage else {
                managerSubscribers[id] = nil
                continue
            }
            client.send(.managerState(reportingHealth(state)))
        }
    }

    /// Validate every item in the same journal transaction before scheduling any work.
    private func enqueueAssignments(_ tasks: [ManagerTask], in state: inout ManagerState) throws {
        guard state.mode == .active else { throw ManagerIssue.unavailable }
        guard (1...12).contains(tasks.count), ManagerTask.distinct(tasks) else { throw ManagerIssue.invalid }
        var ids: [UUID] = []
        for task in tasks {
            guard task.validOrder(at: ids.count) else { throw ManagerIssue.invalid }
            let path = task.project
            let objective = task.objective
            guard admittedProject(path, state: state) != nil,
                  state.authority(.delegate, project: path) != .forbidden else { throw ManagerIssue.restricted }
            guard task.agent != .unknown, !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  objective.utf8.count <= 4000, !SupervisorText.hasHiddenScalars(objective),
                  !SupervisorNotesStore.looksSecret(objective), GrantText.refusal(objective) == nil,
                  !Self.textNeedsPresence(objective, agent: task.agent, base: path, roots: [path])
            else { throw ManagerIssue.invalid }
            let needed = Set(state.jobs.filter { $0.phase == .queued }.flatMap { $0.prerequisites ?? [] })
            if state.jobs.count >= 32, let i = state.jobs.firstIndex(where: {
                [.cancelled, .complete].contains($0.phase) && !needed.contains($0.id)
            }) {
                state.jobs.remove(at: i)
            }
            guard state.jobs.count < 32 else { throw ManagerIssue.full }
            var job = ManagerAssignment(project: path, objective: objective, agent: task.agent)
            job.prerequisites = task.after?.map { ids[$0 - 1] }
            ids.append(job.id)
            state.jobs.append(job)
        }
    }

    func manage(_ command: ManagerCommand, revision: UUID) async throws -> ManagerState {
        if command == .inspect { return try managerJournal.read() }
        if case .session(let review) = command {
            return try await performSessionReview(review, revision: revision)
        }
        if case .inventory(let action) = command {
            return try await updateInventory(action, revision: revision)
        }
        if case .service(let action) = command {
            return try await updateService(action, revision: revision)
        }
        if case .deployment(let action) = command {
            return try await updateDeployment(action, revision: revision)
        }
        if case .update(let selection, let only, let digest) = command {
            return try await startManagerUpdates(selection, only: only, digest: digest, revision: revision)
        }
        var source: SupervisorIdea?
        if case .assignIdea(let id, let project, let objective, _) = command {
            guard let idea = await supervisor?.ownerSuggestion(id, project: project, objective: objective)
            else { throw ManagerIssue.stale }
            source = idea
        }
        // The journal and launch records share one store queue. Read the
        // checkout before entering the revision-checked edit transaction.
        if case .continueJob(let id) = command {
            let current = try managerJournal.read()
            guard current.revision == revision else { throw ManagerIssue.stale }
            guard let job = current.jobs.first(where: { $0.id == id }), assignmentTree(job) != nil
            else { throw ManagerIssue.ineligible }
        }
        let sessions = try store.sessions().map(flagged)
        let projects = scanProjects()
        let emergency = command == .stop || command == .pause
        let revoke = command == .stop || command == .disable
        func record(_ change: (inout ManagerState) throws -> Void) throws -> ManagerState {
            do {
                return try managerJournal.edit(expected: emergency ? nil : revision, event: command.event,
                                               at: clock(), claiming: source, revokeGrants: revoke, change)
            } catch where command == .stop && (error as? ManagerIssue) != .unavailable {
                log("host: cannot save Emergency stop: \(error)")
                throw ManagerIssue.stopFailed
            }
        }
        let state = try record { state in
            try applyJournalChange(command, to: &state, sessions: sessions, projects: projects)
        }
        if state.mode != .active {
            latestManagerHealth = nil
            lastMaintenance = .distantPast
        }
        reportManager(state)
        switch command {
        case .mcp, .remember, .rememberFor, .correctMemory, .pinMemory, .forget, .resetVoice:
            return state
        default: break
        }
        if state.mode != .active || state.authority(.updates) == .forbidden { managerBatchCancelled = true }
        if case .policy(.updates, _, _) = command { managerBatchCancelled = true }
        if case .automaticUpdates = command { managerBatchCancelled = true }
        if revoke {
            let controlled = sessions.filter {
                command == .stop && state.control(of: $0) != .manual && [.working, .waitingOnMe].contains($0.status)
            }
            try await revokeStandingGrants(interrupting: controlled)
        }
        if case .cancel(let id) = command, let job = state.jobs.first(where: { $0.id == id }),
           let worker = job.reviewer ?? job.worker, state.owners[worker] == .managed {
            _ = await interruptSession(worker)
        }
        if state.mode == .active { Task { await self.dispatchManager() } }
        return try managerJournal.read()
    }

    /// Commands with their own preflight must never be accepted as ordinary journal edits.
    func applyJournalChange(_ command: ManagerCommand, to state: inout ManagerState,
                            sessions: [SessionInfo], projects: [ProjectInfo]) throws {
        switch command {
        case .inspect, .session, .update, .inventory, .service, .deployment:
            throw ManagerIssue.invalid
        case .acknowledgeUpdate(let id):
            guard managerBatch == nil, state.updateClaim?.id == id else { throw ManagerIssue.stale }
            state.updateClaim = nil
        case .mcp(let change):
            try changeMCPAccess(change, state: &state, sessions: sessions, projects: projects)
        case .enable:
            guard state.mode == .off else { throw ManagerIssue.invalid }
            state.mode = .active
        case .disable:
            state.mode = .off
            state.mcpClients = nil
            state.owners = state.owners.filter { $0.value != .managed }
            for i in state.jobs.indices where ![.cancelled, .complete].contains(state.jobs[i].phase) {
                state.jobs[i].phase = .ownerHold
            }
        case .resume:
            guard [.paused, .stopped].contains(state.mode) else { throw ManagerIssue.invalid }
            state.mode = .active
        case .pause:
            guard state.mode == .active else { throw ManagerIssue.invalid }
            state.mode = .paused
        case .stop:
            guard state.mode != .off else { throw ManagerIssue.unavailable }
            state.mode = .stopped
            state.mcpClients = nil
            for i in state.jobs.indices where ![.cancelled, .complete].contains(state.jobs[i].phase) {
                state.jobs[i].phase = .cancelled
            }
        case .transfer(let id, let to):
            guard state.mode != .off, let session = sessions.first(where: { $0.id == id }) else {
                throw ManagerIssue.ineligible
            }
            try state.transfer(session, to: to)
        case .assign(let path, let objective, let agent):
            try enqueueAssignments([ManagerTask(project: path, objective: objective, agent: agent)], in: &state)
        case .assignIdea(let id, let path, let objective, let agent):
            try enqueueAssignments([ManagerTask(project: path, objective: objective, agent: agent)], in: &state)
            state.jobs[state.jobs.count - 1].ownerIdea = id
        case .assignList(let tasks):
            try enqueueAssignments(tasks, in: &state)
        case .cancel(let id):
            guard let i = state.jobs.firstIndex(where: { $0.id == id }), state.jobs[i].phase != .complete
            else { throw ManagerIssue.invalid }
            state.jobs[i].phase = .cancelled
        case .continueJob(let id):
            guard state.mode == .active, let i = state.jobs.firstIndex(where: { $0.id == id }),
                  state.jobs[i].phase == .ownerHold,
                  let worker = state.jobs[i].worker,
                  let session = sessions.first(where: { $0.id == worker }),
                  session.projectPath == state.jobs[i].project, session.permissionMode == .rules,
                  state.authority(.delegate, project: session.projectPath) != .forbidden,
                  state.authority(.review, project: session.projectPath) != .forbidden,
                  inventoryAllows(session.projectPath, state: state, provider: true) else { throw ManagerIssue.ineligible }
            guard state.hasWorkerSlot(in: session.projectPath) else { throw ManagerIssue.busy }
            try state.transfer(session, to: .managed)
            state.jobs[i].phase = .running
            state.jobs[i].approvedReview = state.jobs[i].candidate != nil
            state.jobs[i].reason = nil
            if let reviewer = state.jobs[i].reviewer {
                state.jobs[i].previousReviewers = (state.jobs[i].previousReviewers ?? []) + [reviewer]
                state.jobs[i].reviewer = nil
            }
        case .policy(let capability, let level, let project):
            if project != nil, ![.delegate, .review, .initiative, .tests, .services].contains(capability) {
                throw ManagerIssue.invalid
            }
            if let project {
                if level == .notify || level == .autonomous {
                    guard inventoryAllows(project, state: state, provider: capability != .services) else {
                        throw ManagerIssue.restricted
                    }
                } else if !projects.contains(where: { $0.path == project }),
                          !inventoryAllows(project, state: state, provider: false) {
                    throw ManagerIssue.invalid
                }
            }
            if project != nil, state.authority(capability) == .forbidden, level != .forbidden { throw ManagerIssue.restricted }
            state.rules[capability.rawValue + (project.map { "|" + $0 } ?? "")] = level
            if capability == .updates { state.routineUpdates = false }
        case .automaticUpdates(let level):
            guard [.notify, .autonomous].contains(level) else { throw ManagerIssue.invalid }
            state.rules[ManagerCapability.updates.rawValue] = level
            state.routineUpdates = true
        case .limit(let limit):
            guard (1...16).contains(limit) else { throw ManagerIssue.invalid }
            state.workerLimit = limit
        case .schedule(let morning, let evening):
            guard (0...23).contains(morning), (0...23).contains(evening), morning < evening else { throw ManagerIssue.invalid }
            state.morning = morning
            state.evening = evening
        case .remember(let text):
            try ManagerMemory.save(text, state: &state, now: clock())
        case .rememberFor(let project, let text):
            try ManagerMemory.save(text, state: &state, now: clock(), project: project, home: projectHome)
        case .correctMemory(let index, let text):
            try ManagerMemory.save(text, state: &state, now: clock(), replacing: index, home: projectHome)
        case .pinMemory(let index, let pinned):
            guard state.learned.indices.contains(index), state.authority(.learn) != .forbidden else {
                throw ManagerIssue.invalid
            }
            let key = ManagerMemory.key(state.learned[index])
            guard state.memoryDetails?[key] != nil else { throw ManagerIssue.stale }
            state.memoryDetails?[key]?.pinned = pinned
        case .resetVoice:
            state.learned.removeAll { ManagerMemory.profile($0) != nil }
        case .forget(let index):
            guard state.learned.indices.contains(index) else { throw ManagerIssue.stale }
            state.learned.remove(at: index)
        }
    }

    /// Interrupt controlled sessions even if a grant or its audit receipt could not be written.
    func revokeStandingGrants(interrupting sessions: [SessionInfo] = []) async throws {
        let result = Result { try GrantStore(store: store).revoke(nil, at: clock()) }
        for session in sessions { _ = await interruptSession(session.id) }
        if case .failure(let error) = result {
            log("host: cannot verify standing grant revocation: \(error)")
            throw ManagerIssue.grantsPending
        }
        await supervisor?.broadcastGrants()
    }
}

extension ManagerCommand {
    var event: String {
        switch self {
        case .enable: "Manager enabled"
        case .disable: "Manager disabled"
        case .pause: "Manager paused"
        case .resume: "Manager resumed"
        case .stop: "Emergency stop requested"
        case .transfer(_, let mode): "Ownership changed to " + mode.rawValue
        case .assign, .assignIdea: "Assignment queued"
        case .assignList(let tasks): "Queued \(tasks.count) assignments"
        case .cancel: "Assignment cancelled"
        case .continueJob: "Assignment returned to management and review approved"
        case .policy(let kind, let level, _): kind.rawValue + " set to " + level.rawValue
        case .automaticUpdates(let level): "Routine automatic updates · " + level.rawValue
        case .limit(let count): "Worker limit changed to " + String(count)
        case .schedule: "Briefing hours changed"
        case .remember, .rememberFor: "Memory saved"
        case .correctMemory: "Memory corrected"
        case .pinMemory(_, let pin): pin ? "Memory pinned" : "Memory unpinned"
        case .resetVoice: "Personality reset"
        case .forget: "Memory removed"
        case .inspect: "Manager status"
        case .mcp(.enroll(let grant)): "Enrolled MCP client " + grant.id.uuidString
        case .mcp(.revoke(let id)): "Revoked MCP client " + id.uuidString
        case .inventory: "Studio inventory changed"
        case .deployment(.inspect): "Inspected GitHub deployment target"
        case .deployment(.enroll): "Enrolled GitHub deployment target"
        case .deployment(.forget): "Forgot GitHub deployment target"
        case .deployment(.deploy): "Confirmed deployment"
        case .deployment(.recover): "Confirmed recovery"
        case .deployment(.refresh): "Checked deployment evidence"
        case .service(.inspect), .service(.refresh): "Checked Compose service"
        case .service(.enroll): "Reviewed Compose enrollment"
        case .service(.forget): "Forgot Compose service"
        case .service(.run(_, let action)): "Requested Compose " + action.rawValue
        case .update(let selection, _, _): "Confirmed " + selection.rawValue + " updates"
        case .session: "Requested session action"
        case .acknowledgeUpdate(let id): "Owner checked interrupted update \(id)"
        }
    }
}

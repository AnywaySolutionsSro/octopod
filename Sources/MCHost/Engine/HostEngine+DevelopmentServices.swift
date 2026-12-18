import Foundation
import MCProtocol

extension HostEngine {
    /// Only the application composition root installs a live runner. Neither a login
    /// shell, a Docker context nor the repository supplies the executable or arguments.
    public func configureDevelopmentServices() {
        serviceRunner = CheckProcessRunner(
            directory: URL(fileURLWithPath: Self.noHome),
            environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": Self.noHome, "DOCKER_CONFIG": Self.noHome],
            timeout: .seconds(20), outputLimit: 64 * 1024, groups: ProcessGroups())
    }

    func updateService(_ command: ServiceCommand, revision: UUID) async throws -> ManagerState {
        guard maintenanceAllowed else { throw ManagerIssue.unavailable }
        let prior = try managerJournal.read()
        guard prior.revision == revision else { throw ManagerIssue.stale }
        let existing = prior.services ?? []
        let service: DevelopmentService
        switch command {
        case .inspect(let id, let name, let label):
            guard ComposeAdapter.validName(name), ComposeAdapter.validName(label),
                  !existing.contains(where: { $0.name == name && $0.service == label }) else { throw ManagerIssue.invalid }
            guard existing.count < 16 else { throw ManagerIssue.full }
            service = DevelopmentService(project: id, name: name, service: label)
        case .refresh(let id), .enroll(let id), .run(let id, _), .forget(let id):
            guard let found = existing.first(where: { $0.id == id }) else { throw ManagerIssue.stale }
            if case .forget = command {
                guard found.receipt?.verified != false else { throw ManagerIssue.restricted }
                let state = try managerJournal.edit(expected: revision, event: ManagerCommand.service(command).event, at: clock()) {
                    $0.services?.removeAll { $0.id == id }
                }
                reportManager(state)
                return state
            }
            if case .enroll = command, !found.canEnroll { throw ManagerIssue.invalid }
            if case .run(_, let action) = command, !found.permits(action) { throw ManagerIssue.invalid }
            service = found
        }
        guard prior.mode == .active, !serviceBusy, let serviceRunner else { throw ManagerIssue.unavailable }
        guard let project = prior.inventory?.resources.first(where: { $0.id == service.project }),
              project.status == .managed, prior.authority(.services, project: project.path) != .forbidden,
              inventoryAllows(project.path, state: prior, provider: false) else { throw ManagerIssue.restricted }
        serviceBusy = true
        defer { serviceBusy = false }
        let scanner = InventoryScanner(home: projectHome)
        let adapter = ComposeAdapter(runner: serviceRunner, scanner: scanner)
        var fresh = await adapter.observe(service, project: project, at: clock())
        let label = "\(service.name)/\(service.service)"
        var event = ManagerCommand.service(command).event + " · " + label
        if let receipt = fresh.receipt, !receipt.verified {
            if fresh.observedEffect {
                fresh.receipt?.verified = true
                event = "Reconciled Compose \(receipt.action.rawValue) · \(label) · \(receipt.id)"
            } else if fresh.problem == nil {
                fresh.problem = .uncertain
            }
        } else if fresh.problem == nil {
            switch command {
            case .enroll, .run:
                // Docker inspection suspended this task. Bind both enrollment and
                // dispatch to the same checkout and file immediately before commit.
                guard maintenanceAllowed, let target = fresh.target, let started = fresh.started,
                      (try? scanner.composeDefinition(project).fingerprint) == target.definition
                else { throw ManagerIssue.stale }
                if fresh.status != service.status || fresh.started != service.started {
                    fresh.problem = .stale
                } else if case .run(_, let operation) = command {
                    return try await performService(operation, service: fresh, target: target, started: started,
                                                    project: project, adapter: adapter, revision: revision)
                } else if case .enroll = command {
                    fresh.enrolled = true
                    event = "Enrolled Compose service · " + label
                }
            default: break
            }
        }
        if let problem = fresh.problem { event += " · " + problem.message }
        let state = try managerJournal.edit(expected: revision, event: event, at: clock()) { state in
            var rows = existing
            if let index = rows.firstIndex(where: { $0.id == service.id }) {
                rows[index] = fresh
            } else {
                rows.append(fresh)
            }
            state.services = rows
        }
        reportManager(state)
        return state
    }

    private func performService(_ action: ServiceOperation, service: DevelopmentService, target: DevelopmentService.Target,
                                started: String, project: StudioResource, adapter: ComposeAdapter, revision: UUID) async throws -> ManagerState {
        // Consume the exact revision in a transaction before the only effect.
        let token = UUID()
        let label = "Compose \(action.rawValue) · \(service.name)/\(service.service) · \(token)"
        let claimed = try managerJournal.edit(expected: revision, event: "Dispatching " + label, at: clock()) { state in
            guard let i = state.services?.firstIndex(where: { $0.id == service.id }) else { throw ManagerIssue.stale }
            // A crash cannot make this command safe to repeat automatically.
            state.services?[i].problem = .uncertain
            state.services?[i].receipt = .init(id: token, action: action, previousStart: started)
        }
        reportManager(claimed)
        let sent: Bool
        do {
            try await adapter.execute(action, target: target)
            sent = true
        } catch { sent = false }
        // The claim is durable. Leave verification to Refresh on the next host
        // instead of starting another Docker process while this host exits.
        guard maintenanceAllowed else { return try managerJournal.read() }
        var result = service
        if let current = try managerJournal.read().services?.first(where: { $0.receipt?.id == token }) {
            result = await adapter.observe(current, project: project, at: clock())
        }
        let verified = sent && result.observedEffect && result.receipt?.id == token
        if verified { result.receipt?.verified = true } else { result.problem = .uncertain }
        let state = try managerJournal.edit(expected: nil, event: (verified ? "Verified " : "Uncertain ") + label, at: clock()) { state in
            if let i = state.services?.firstIndex(where: { $0.receipt?.id == token }) {
                state.services?[i] = result
            }
        }
        reportManager(state)
        return state
    }
}

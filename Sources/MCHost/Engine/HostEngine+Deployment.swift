import Foundation
import MCProtocol

extension HostEngine {
    public func useDeploymentKeychain(_ backend: any KeychainBackend) {
        useDeploymentKeychain(backend, configuration: URLSessionExchanger.makeConfiguration)
    }

    func useDeploymentKeychain(_ backend: any KeychainBackend,
                               configuration: @escaping @Sendable () -> URLSessionConfiguration) {
        deploymentAPI = DeploymentAPI(backend: backend) { request in
            try await DeploymentAPI.https(request, configuration: configuration())
        }
    }

    static func deploymentRevision(_ action: DeploymentCommand, live: String, recovery: String?) throws -> String {
        switch action {
        case .deploy(let sha): return sha
        case .recover:
            guard let recovery else { throw ManagerIssue.invalid }
            return recovery
        default: return live
        }
    }

    private func deploymentClient(_ target: DeploymentTarget) throws -> GitHubDeployment {
        guard let deploymentAPI else { throw DeploymentState.Problem.credentials }
        return try deploymentAPI.connect(target)
    }

    /// Shutdown can interrupt preflight without cancelling this request or
    /// changing the journal revision. Recheck before each new call or claim.
    private func checkDeploymentPreflight() throws {
        try Task.checkCancellation()
        guard !drive.stopping else { throw ManagerIssue.stale }
    }

    /// A maintenance tick only reads evidence for a recorded operation. This is
    /// also the recovery path after a restart during dispatch. Stop automatic
    /// polling after 30 minutes. The owner can still request a fresh check.
    func reconcileDeployment(firstTick: Bool = false) async {
        guard !deploymentBusy, let state = try? managerJournal.read(), state.mode == .active,
              let operation = state.deployment?.operation, operation.unresolved,
              firstTick || operation.status == .waiting || clock().timeIntervalSince(operation.started) < 1800 else { return }
        _ = try? await updateDeployment(.refresh, revision: state.revision)
    }

    func updateDeployment(_ action: DeploymentCommand, revision: UUID) async throws -> ManagerState {
        guard maintenanceAllowed else { throw ManagerIssue.unavailable }
        let state = try managerJournal.read()
        guard state.revision == revision else { throw ManagerIssue.stale }
        guard action.confirmation(in: state) != nil else { throw ManagerIssue.restricted }
        let event = ManagerCommand.deployment(action).event
        // Revocation wins a race against preflight. Once claimed, an unresolved
        // deployment must retain its evidence and cannot be forgotten.
        if action == .forget {
            return try recordDeployment(nil, replacing: state, event: event)
        }
        guard !deploymentBusy else { throw ManagerIssue.stale }
        deploymentBusy = true
        defer { deploymentBusy = false }
        if case .inspect(let target) = action {
            guard LogRedaction.redact(target.summary) == target.summary else { throw ManagerIssue.invalid }
            var preview = DeploymentState(target: target)
            do {
                let api = try deploymentClient(target)
                let pin = try await api.inspect()
                try checkDeploymentPreflight()
                let live = try await api.health()
                try checkDeploymentPreflight()
                guard live.healthy else { throw DeploymentState.Problem.unavailable }
                try await api.verify(live.revision)
                preview.pin = pin
                preview.live = live
            } catch {
                preview.problem = (error as? DeploymentState.Problem) ?? .unavailable
            }
            try checkDeploymentPreflight()
            return try recordDeployment(preview, replacing: state, event: event)
        }
        guard var current = state.deployment, let pin = current.pin, let live = current.live else { throw ManagerIssue.invalid }
        if action == .refresh, let operation = current.operation {
            return try await checkDeployment(current, pin: pin, operation: operation, state: state)
        }

        let revisionToShip = try Self.deploymentRevision(action, live: live.revision, recovery: current.recovery)
        let api: GitHubDeployment
        do {
            api = try deploymentClient(current.target)
            try await api.verify(revisionToShip)
            try checkDeploymentPreflight()
            guard try await api.inspect() == pin else { throw DeploymentState.Problem.changed }
            try checkDeploymentPreflight()
            guard try await api.health() == live else { throw DeploymentState.Problem.changed }
        } catch {
            try checkDeploymentPreflight()
            current.problem = (error as? DeploymentState.Problem) ?? .unavailable
            return try recordDeployment(current, replacing: state, event: "Deployment preflight blocked")
        }

        try checkDeploymentPreflight()
        current.problem = nil
        if action == .enroll {
            current.enrolled = true
            return try recordDeployment(current, replacing: state, event: event)
        }

        // Rechecking the signed revision after the network awaits catches a
        // policy change, pause, revoked target or second confirmation. Commit
        // the operation before sending the only POST. A missing reply stays
        // uncertain across restarts, even if the request never left the Mac.
        var operation = DeploymentState.Operation(recovering: action == .recover, revision: revisionToShip, started: clock())
        if !operation.recovering { current.recovery = live.revision }
        current.operation = operation
        current.problem = .uncertain
        let claimed = try recordDeployment(current, replacing: state,
            event: "\(event) · \(current.target.repository) · \(current.target.environment.rawValue) · \(operation.summary)")
        do {
            operation.run = try await api.dispatch(operation, pin: pin, expected: live.revision)
            operation.status = .waiting
            current.operation = operation
            current.problem = nil
        } catch {
            return try managerJournal.read()
        }
        return try recordDeployment(current, replacing: claimed, event: operation.summary, receipt: true)
    }

    private func checkDeployment(_ before: DeploymentState, pin: DeploymentState.Pin,
                                 operation: DeploymentState.Operation, state: ManagerState) async throws -> ManagerState {
        var current = before
        var operation = operation
        do {
            let api = try deploymentClient(current.target)
            let run = try? await api.run(operation, pin: pin)
            if let run { operation.run = run.id }
            if let run, run.status != "completed", clock().timeIntervalSince(operation.started) < 1800 {
                operation.unverifiedSite = nil
                operation.status = .waiting
                current.problem = nil
            } else {
                // Keep a recovered run ID and the prior site evidence for restart.
                guard maintenanceAllowed else { throw DeploymentState.Problem.uncertain }
                operation.unverifiedSite = nil
                let observed = try await api.health()
                operation.unverifiedSite = observed
                guard let run, run.status == "completed", let conclusion = run.conclusion,
                      observed.revision == operation.revision || observed.revision == current.live?.revision
                else { throw DeploymentState.Problem.uncertain }
                operation.unverifiedSite = nil
                current.live = observed
                if conclusion == "success", observed.healthy, observed.revision == operation.revision {
                    current.problem = nil
                    operation.status = .succeeded
                    if operation.recovering { current.recovery = nil }
                } else {
                    current.problem = .failed
                    operation.status = .failed
                }
            }
        } catch {
            operation.status = .uncertain
            current.problem = .uncertain
        }
        current.operation = operation
        guard current != before else { return try managerJournal.read() }
        let result = try recordDeployment(current, replacing: state, event: operation.summary, receipt: true)
        guard maintenanceAllowed, let notify = managerNotifier else { return result }
        await notify(current.summary)
        // A pause, revocation or removal may have advanced the revision while notifying.
        return try managerJournal.read()
    }

    /// A policy change invalidates a proposed action but must never erase the
    /// receipt of one already dispatched. Match the exact persisted operation.
    private func recordDeployment(_ change: DeploymentState?, replacing state: ManagerState, event: String,
                                  receipt: Bool = false) throws -> ManagerState {
        let result = try managerJournal.edit(expected: receipt ? nil : state.revision, event: event, at: clock()) {
            guard $0.deployment == state.deployment else { throw ManagerIssue.stale }
            $0.deployment = change
        }
        reportManager(result)
        return result
    }
}

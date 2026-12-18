import Foundation
import MCProtocol

extension HostEngine {
    /// Reserve exactly one visible, pinned package. A restart can leave a claim to inspect,
    /// never a queued instruction to run again.
    func startRoutineUpdate(_ item: Suggestion, revision: UUID) async throws -> ManagerState {
        guard maintenanceAllowed, let supervisor, managerBatch == nil else { throw ManagerIssue.unavailable }
        guard item.maintenanceRisk == .routine, let batch = await supervisor.routinePreview(item),
              managerBatch == nil else { throw ManagerIssue.stale }
        let before = try managerJournal.read()
        guard before.revision == revision else { throw ManagerIssue.stale }
        guard before.updateClaim == nil else { throw ManagerIssue.uncertainUpdate }
        guard permitsRoutineUpdate(before) else { throw ManagerIssue.restricted }
        let key = "routine \(item.id) \(item.facts)"
        guard try !MaintenanceReceipts(store: store).unseen([key], at: clock()).isEmpty else {
            throw ManagerIssue.stale
        }
        let claim = ManagerUpdateClaim(batch: batch.id, authority: before.authority(.updates),
                                       selection: batch.selection, item: item)
        let state = try managerJournal.edit(expected: revision, event: "Checking routine update · " + claim.label,
                                            at: clock()) { $0.updateClaim = claim }
        managerBatch = claim.id
        managerBatchCancelled = false
        reportManager(state)
        Task { await runRoutineUpdate(claim, service: supervisor, revision: state.revision) }
        return state
    }

    private func permitsRoutineUpdate(_ state: ManagerState) -> Bool {
        guard maintenanceAllowed, state.automaticMaintenance,
              !state.jobs.contains(where: { [.queued, .dispatching, .running, .review].contains($0.phase) }),
              !serviceBusy, !deploymentBusy, !supervisorHeavyWork(), backgroundTasks.values.allSatisfy(\.isEmpty),
              let sessions = try? store.sessions() else { return false }
        return sessions.allSatisfy { [.idle, .done, .interrupted, .errored].contains($0.status) }
    }

    /// A version query can suspend long enough for a new incident, feed or
    /// session. Read health before the final synchronous authority check.
    private func stillAuthorized(_ claim: ManagerUpdateClaim, revision: UUID, service: SupervisorService) async -> Bool {
        guard maintenanceAllowed, let monitor = managerMonitor, let state = try? managerJournal.read(),
              state.revision == revision, state.updateClaim == claim else { return false }
        let reading = await monitor.managerReading(at: clock())
        let threshold = config.effectiveHousekeeping.lowDiskBytes(totalBytes: reading.diskTotalBytes.map(Int64.init))
        guard AlfredVitals(reading, minimumFree: threshold).ready,
              let snapshot = try? await service.checkedSuggestions(projectPath: nil), snapshot.more == 0,
              snapshot.items.contains(claim.item),
              !snapshot.items.contains(where: { $0.kind == .environment && $0.projectPath == nil }) else { return false }
        let reports = await projectHealth(state, suggestions: snapshot.items)
        let managed = state.inventory?.resources.count { $0.status == .managed } ?? 0
        guard reports.count == managed, reports.allSatisfy({ $0.checked && !$0.critical }),
              let current = try? await service.checkedSuggestions(projectPath: nil),
              current.more == 0, current.items == snapshot.items,
              maintenanceAllowed, (0...60).contains(clock().timeIntervalSince(reading.sampledAt)),
              managerBatch == claim.id, !managerBatchCancelled, let latest = try? managerJournal.read(),
              latest.revision == revision, latest.updateClaim == claim else { return false }
        return permitsRoutineUpdate(latest)
    }

    private func runRoutineUpdate(_ claim: ManagerUpdateClaim, service: SupervisorService, revision: UUID) async {
        defer { managerBatch = nil }
        let result = await service.runManagedUpdate(claim.item, routine: true) { [weak self] in
            guard await self?.stillAuthorized(claim, revision: revision, service: service) == true else {
                return "Routine update no longer authorized"
            }
            return nil
        }

        let event: String
        let hold: Bool
        if result == .succeeded {
            event = "Verified routine update · " + claim.label
            hold = false
        } else if case .refused = result {
            // The recheck can change or the owner can revoke authority. Nothing ran.
            event = "Skipped routine update · " + claim.label
            hold = false
        } else {
            event = "Routine update failed or could not be verified · " + claim.label
            hold = true
        }
        let saved = try? managerJournal.edit(expected: nil, event: event, at: clock()) { current in
            guard current.updateClaim?.id == claim.id else { throw ManagerIssue.stale }
            if !hold { current.updateClaim = nil }
        }
        if let saved { reportManager(saved) }
        // Preserve the actual outcome of an installer that already started.
        // A hold still visible on restart can alert from the next sweep.
        guard maintenanceAllowed else { return }
        if hold || saved == nil {
            await notifyUpdateHold(claim)
        } else if result == .succeeded && claim.authority == .notify {
            await managerNotifier?(event)
        }
    }
}

extension SupervisorService {
    func routinePreview(_ item: Suggestion) -> ManagerUpdates? {
        guard let updates, updating == nil, !updates.gate.isRunning,
              let plan = UpdatePlan(kind: item.kind), plan.pinsVersion,
              let command = plan.command(name: item.subject, facts: item.facts, tools: updates.tools),
              item.action == .runUpdate(command: command),
              let selection = UpdateSelection.allCases.first(where: { $0.kind == item.kind }),
              let batch = updatePreview(selection, only: item.id), batch.items == [item] else { return nil }
        return batch
    }
}

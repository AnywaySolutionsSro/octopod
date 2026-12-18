import AppKit
import Foundation
import MCProtocol

extension HostEngine {
    func startManagerUpdates(
        _ selection: UpdateSelection, only: String?, digest: String, revision: UUID,
        appRunning: @escaping CaskSafety.AppRunning = CaskSafety.isRunning
    ) async throws -> ManagerState {
        guard maintenanceAllowed, let supervisor, managerBatch == nil else { throw ManagerIssue.unavailable }
        guard let batch = await supervisor.updatePreview(selection, only: only, allPages: digest.hasPrefix("all:")),
              batch.id == digest else {
            throw ManagerIssue.stale
        }
        guard maintenanceAllowed, managerBatch == nil else { throw ManagerIssue.stale }
        let state = try managerJournal.edit(expected: revision, event: "Started \(batch.items.count) \(selection.rawValue) updates", at: clock()) {
            guard $0.updateClaim == nil else { throw ManagerIssue.uncertainUpdate }
            guard $0.mode == .active, $0.authority(.updates) != .forbidden else { throw ManagerIssue.restricted }
        }
        reportManager(state)
        let token = UUID()
        managerBatch = token
        managerBatchCancelled = false
        Task { await runManagerUpdates(batch, service: supervisor, token: token, appRunning: appRunning) }
        return state
    }

    // Before reserving an item the slot must be free. After the asynchronous
    // package and app checks it must still hold this exact reservation.
    private func updateState(_ token: UUID, claim: ManagerUpdateClaim? = nil) -> ManagerState? {
        guard maintenanceAllowed, managerBatch == token, !managerBatchCancelled,
              let state = try? managerJournal.read(), state.updateClaim == claim,
              state.mode == .active, state.authority(.updates) != .forbidden else { return nil }
        return state
    }

    static func updateNote(_ result: UpdateState, cask: Bool) -> String {
        switch result {
        case .succeeded: return "update command succeeded"
        case .failed(let status):
            return "failed (exit \(status))" + (cask ? ". Check the log for local administrator steps." : "")
        case .refused(let why): return "skipped, " + SupervisorText.line(why, maxBytes: 140)
        case .running: return "in progress"
        }
    }

    private func runManagerUpdates(_ batch: ManagerUpdates, service: SupervisorService, token: UUID,
                                   appRunning: @escaping CaskSafety.AppRunning) async {
        defer { if managerBatch == token { managerBatch = nil } }
        var results = [String]()
        for item in batch.items {
            guard let before = updateState(token) else {
                results.append("Stopped before \(item.subject).")
                break
            }
            let claim = ManagerUpdateClaim(batch: batch.id, authority: before.authority(.updates),
                                           selection: batch.selection, item: item)
            guard let claimed = try? managerJournal.edit(expected: before.revision, event: "Checking " + claim.label,
                at: clock(), { $0.updateClaim = claim }) else {
                results.append("Could not save an update receipt. Stopped before \(item.subject).")
                break
            }
            reportManager(claimed)
            let result = await service.runManagedUpdate(item, appRunning: appRunning) { [weak self] in
                guard await self?.updateState(token, claim: claim) != nil else { return "Manager stopped" }
                return nil
            }
            let note = Self.updateNote(result, cask: item.kind == .brewCask)
            let row = "\(item.subject) · \(note)"
            results.append(row)
            guard let state = try? managerJournal.edit(expected: nil, event: row, at: clock(), { state in
                guard state.updateClaim == claim else { throw ManagerIssue.stale }
                state.updateClaim = nil
            }) else {
                results.append("Could not record this result. Inspect the package before continuing.")
                break
            }
            reportManager(state)
        }
        guard maintenanceAllowed else { return }
        await managerNotifier?(results.joined(separator: "\n"))
    }
}

extension SupervisorService {
    func updatePreview(_ selection: UpdateSelection, only: String?, allPages: Bool = false) -> ManagerUpdates? {
        if allPages || only != nil {
            guard let feed = try? SuggestionStore(store: sessions).allVisible(now: clock(), projectPath: nil) else { return nil }
            return ManagerUpdates(selection, from: feed.filter { $0.kind == selection.kind }.map(Self.cleaned),
                                  only: only, allPages: allPages)
        }
        return ManagerUpdates(selection, from: suggestions(projectPath: nil).items, only: only)
    }

    func runManagedUpdate(_ item: Suggestion, routine: Bool = false,
                          appRunning: @escaping CaskSafety.AppRunning = CaskSafety.isRunning,
                          authorized: @escaping @Sendable () async -> String?) async -> UpdateState {
        guard let updates, let check = updateChecks.first(where: { $0.kinds.contains(item.kind) }) else {
            return .refused(UpdateRunner.Refusal.notRunnable)
        }
        guard updating == nil else { return .refused(UpdateRunner.Refusal.busy) }
        guard let selection = UpdateSelection.allCases.first(where: { $0.kind == item.kind }),
              let latest = updatePreview(selection, only: item.id),
              latest.id == ManagerUpdates(selection, from: [item])?.id else { return .refused(UpdateRunner.Refusal.changed) }
        updating = item.id
        let recheck = RecordingCheck(check)
        let clients = Array(subscribers[Self.suggestionsKey]?.values ?? [:].values)
        let log = UpdateLog()
        broadcast(.updateProgress(id: item.id, state: .running, logTail: ""), to: Self.suggestionsKey)
        let result = await updates.run(item, recheck: recheck, routine: routine, managerPreflight: {
            if item.kind == .brewCask,
               let reason = await CaskSafety.blocker(item.subject, runner: updates.checkRunner, running: appRunning) {
                return reason
            }
            return await authorized()
        }) { tail in
            log.set(tail)
            for client in clients { client.send(.updateProgress(id: item.id, state: .running, logTail: tail)) }
        }
        broadcast(.updateProgress(id: item.id, state: result, logTail: log.value), to: Self.suggestionsKey)
        finishUpdate(item, state: result, recheck: recheck)
        return result
    }
}

enum CaskSafety {
    typealias AppRunning = @Sendable (String) async -> Bool
    static let isRunning: AppRunning = { id in
        await MainActor.run { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
    }

    static let bundles = [
        "signal": "org.whispersystems.signal-desktop",
        "visual-studio-code": "com.microsoft.VSCode",
        "docker-desktop": "com.docker.docker",
        "docker": "com.docker.docker",
        "iterm2": "com.googlecode.iterm2",
        "google-chrome": "com.google.Chrome",
        "firefox": "org.mozilla.firefox"
    ]

    static func blocker(_ name: String, runner: any ProcessRunning, running: AppRunning) async -> String? {
        guard let bundle = bundles[name] else { return "Cannot verify whether this app is open. Use its manual command." }
        guard !(await running(bundle)) else { return "Save work and quit \(name) before updating." }
        if bundle == "com.docker.docker" {
            // A closed window is not evidence that Docker Desktop's engine has stopped.
            guard let probe = try? await runner.run(URL(fileURLWithPath: "/usr/bin/pgrep"),
                ["-f", "/com[.]docker[.](backend|virtualization|hyperkit)"], stdin: nil), probe.status == 1
            else { return "Docker may still be running. Check containers and quit Docker Desktop first." }
        }
        return nil
    }
}

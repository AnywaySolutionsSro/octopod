import Foundation
import MCProtocol

extension HostEngine {
    func updateInventory(_ action: InventoryCommand, revision: UUID) async throws -> ManagerState {
        let prior = try managerJournal.read()
        guard prior.revision == revision else { throw ManagerIssue.stale }
        let scanner = InventoryScanner(home: projectHome)
        var inventory = prior.inventory ?? StudioInventory()
        let date = clock()
        switch action {
        case .scan, .scanFolder:
            let roots: [String]
            if case .scanFolder(let path) = action {
                guard path.utf8.count <= 768, path.hasPrefix("/") else { throw ManagerIssue.invalid }
                roots = [path]
            } else {
                let configured = config.projectSourceURLs(home: projectHome).map { $0.url.path }
                roots = configured + ["code", "Developer", "Projects", "src", "workspace", "repos"].map { projectHome + "/" + $0 }
            }
            inventory = await Task.detached(priority: .utility) { [inventory] in
                scanner.scan(roots: roots, previous: inventory, at: date)
            }.value
        default:
            try scanner.apply(action, to: &inventory)
        }
        // A receipt can only be verified against its original checkout. Exclusion
        // still revokes access, but forgetting or replacing its UUID would orphan it.
        let unresolved = Set((prior.services ?? []).filter { $0.receipt?.verified == false }.map(\.project))
        for var original in prior.inventory?.resources ?? [] where unresolved.contains(original.id) {
            guard let index = inventory.resources.firstIndex(where: { $0.path == original.path }) else {
                throw ManagerIssue.uncertainService
            }
            if inventory.resources[index].id != original.id {
                original.status = .unavailable
                original.provider = false
                original.providerSince = nil
                inventory.resources[index] = original
            }
        }
        // A project path can be reused. Keep admission time across scans only
        // for the same identity with uninterrupted provider permission.
        for i in inventory.resources.indices where inventory.resources[i].provider {
            let id = inventory.resources[i].id
            let previous = prior.inventory?.resources.first { $0.id == id && $0.provider }
            inventory.resources[i].providerSince = previous?.providerSince ?? date
        }
        let state = try managerJournal.edit(expected: revision, event: ManagerCommand.inventory(action).event, at: date) { state in
            state.restrictInterruptedPermissions(in: inventory)
            state.inventory = inventory
            let managed = Set(inventory.resources.filter { $0.status == .managed }.map(\.id))
            state.services?.removeAll { !managed.contains($0.project) && $0.receipt?.verified != false }
            for index in state.jobs.indices {
                let job = state.jobs[index]
                guard ![.complete, .cancelled].contains(job.phase) else { continue }
                let forgotten = prior.inventory?.resources.contains { item in
                    job.project == item.path && !inventory.resources.contains(where: { $0.id == item.id })
                } == true
                if forgotten || !inventoryAllows(job.project, state: state, provider: true) {
                    state.jobs[index].phase = .ownerHold
                    state.jobs[index].reason = "Studio inventory access changed. Check project admission."
                }
            }
        }
        latestManagerHealth = nil
        lastMaintenance = .distantPast
        reportManager(state)
        return state
    }

    /// Direct sidebar access never confers Manager or provider access.
    func inventoryAllows(_ path: String, state: ManagerState, provider: Bool) -> Bool {
        guard let inventory = state.inventory else { return false }
        guard !inventory.resources.contains(where: {
            $0.status == .excluded && (path == $0.path || path.hasPrefix($0.path + "/"))
        }) else { return false }
        guard let item = inventory.resources.first(where: { $0.path == path }) else { return false }
        return InventoryScanner(home: projectHome).allows(item, provider: provider)
    }

    /// Restricted to manager dispatch. Ordinary project requests continue to
    /// resolve only explicit sources. The client never supplies filesystem identity.
    func admittedProject(_ path: String, state: ManagerState) -> ProjectInfo? {
        guard state.inventory?.resources.contains(where: { $0.path == path && $0.status == .managed }) == true,
              inventoryAllows(path, state: state, provider: true) else { return nil }
        return ProjectInfo(name: URL(fileURLWithPath: path).lastPathComponent, path: path, hasGit: true)
    }
}

private extension ManagerState {
    /// Project rules are indexed by path, which a later checkout can reuse.
    /// Removing the override could expose a more permissive global default.
    mutating func restrictInterruptedPermissions(in next: StudioInventory) {
        let before = inventory?.resources.filter { $0.status == .managed } ?? []
        let after = next.resources.filter { $0.status == .managed }
        // Check the union so even a legacy rule set before first admission
        // can't silently take effect when a new checkout uses the same path.
        for path in Set(before.map(\.path)).union(after.map(\.path)) {
            let old = before.first { $0.path == path }
            let current = after.first { $0.path == path }
            let local = old?.id == current?.id && old?.identity == current?.identity
            if local && old?.provider == current?.provider { continue }
            for kind in ManagerCapability.allCases where !local || kind != .services {
                let key = kind.rawValue + "|" + path
                if rules[key] == .notify || rules[key] == .autonomous { rules[key] = .ask }
            }
        }
    }
}

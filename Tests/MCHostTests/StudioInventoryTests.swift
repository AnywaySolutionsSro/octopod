import Darwin
import Foundation
import MCProtocol
import Testing
@testable import MCHost

struct StudioInventoryTests {
    @Test func aCheckoutReplacedByAFileLosesAccessAndLeavesOnlyUnverifiedReceipts() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        await host.engine.useProjectHome(tree.path)
        let repo = try tree.folder("work/sample", git: true)
        try tree.file("work/sample/.git/HEAD")
        try tree.folder("work/sample/.git/objects")
        let journal = await host.engine.managerJournal
        let initial = try journal.read()
        for path in ["relative", "/" + String(repeating: "a", count: 768)] {
            await #expect(throws: ManagerIssue.invalid) {
                try await host.engine.updateInventory(.scanFolder(path), revision: initial.revision)
            }
        }
        let scan = try await host.engine.updateInventory(.scanFolder(repo.path), revision: initial.revision)
        let id = try #require(scan.inventory?.resources.first?.id)
        let admitted = try await host.engine.updateInventory(.admit(id, provider: true), revision: scan.revision)
        // An older observation of a child cannot override an excluded parent.
        var excluded = admitted
        var parent = StudioResource(path: tree.path + "/work", identity: "parent", evidence: [],
                                    repository: true, lastSeen: .now)
        parent.status = .excluded
        excluded.inventory?.resources.append(parent)
        #expect(await host.engine.inventoryAllows(repo.path, state: admitted, provider: true))
        #expect(await !host.engine.inventoryAllows(repo.path, state: excluded, provider: true))
        let before = try journal.edit(expected: admitted.revision, event: "fixture", at: .now) { state in
            state.jobs = [ManagerAssignment.Phase.complete, .cancelled, .running].map { phase in
                var job = ManagerAssignment(project: repo.path, objective: "Check sample", agent: .claude)
                job.phase = phase
                return job
            }
            var pending = DevelopmentService(project: id, name: "sample", service: "db")
            pending.enrolled = true
            pending.receipt = .init(id: UUID(), action: .stop, previousStart: "last")
            state.services = [pending, DevelopmentService(project: id, name: "sample", service: "cache")]
        }
        try FileManager.default.moveItem(at: repo, to: tree.root.appendingPathComponent("moved"))
        try tree.file("work/sample")
        #expect(await host.engine.admittedProject(repo.path, state: before) == nil)
        let after = try await host.engine.updateInventory(.scanFolder(repo.path), revision: before.revision)
        let lost = try #require(after.inventory?.resources.first)
        #expect(lost.status == .unavailable && !lost.provider)
        #expect(after.jobs.map(\.phase) == [.complete, .cancelled, .ownerHold])
        #expect(after.services?.count == 1)
        #expect(after.services?.first?.receipt == before.services?.first?.receipt)
    }

    @Test func anUnreadableOrNonLocalCheckoutCannotKeepItsAdmission() throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let repo = try tree.folder("code/sample", git: true)
        try tree.file("code/sample/.git/HEAD")
        try tree.folder("code/sample/.git/objects")
        let scanner = InventoryScanner(home: tree.path)
        var scanned = scanner.scan(roots: [repo.path], previous: .init())
        let id = try #require(scanned.resources.first?.id)
        try scanner.apply(.admit(id, provider: true), to: &scanned)
        let item = try #require(scanned.resources.first)
        #expect(scanner.allows(item, provider: true))
        var remote = scanner
        remote.descriptorFlags = { fd in
            ReviewFileReader.descriptorPath(fd) == repo.path ? 0 : ProjectFiles.mountFlags(ofDescriptor: fd)
        }
        #expect(!remote.allows(item, provider: true))
        var noRoot = scanner
        noRoot.openRoot = { -1 }
        #expect(!noRoot.allows(item, provider: false))
        try #require(chmod(repo.path, 0o100) == 0)
        defer { _ = chmod(repo.path, 0o700) }
        #expect(!scanner.allows(item, provider: false))
    }

    @Test func aLinkedWorktreeAndHomeCannotBecomeInventoryRoots() throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let scanner = InventoryScanner(home: tree.path)
        let linked = try tree.folder("worktree")
        try tree.file("worktree/.git")
        try tree.file("worktree/package.json")
        try tree.folder("worktree/nested")
        try tree.file("worktree/nested/Package.swift")
        let result = scanner.scan(roots: [tree.path, linked.path, "relative"], previous: .init())
        #expect(result.resources.isEmpty)
    }

    @Test func reachingTheInventoryLimitPreservesExclusionsAndReportsTheRemainder() throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let scanner = InventoryScanner(home: tree.path)
        let roots = try (0...96).map { index in
            let folder = try tree.folder("workspace-\(index)")
            try tree.file("workspace-\(index)/package.json")
            return folder.path
        }
        var result = scanner.scan(roots: roots, previous: .init())
        #expect(result.truncated && result.resources.count == 96)
        let item = try #require(result.resources.first)
        #expect(throws: ManagerIssue.invalid) { try scanner.apply(.include(item.id), to: &result) }
        #expect(throws: ManagerIssue.stale) { try scanner.apply(.forget(UUID()), to: &result) }
        #expect(throws: ManagerIssue.invalid) { try scanner.apply(.scanFolder(roots[0]), to: &result) }
        try scanner.apply(.exclude(item.id), to: &result)
        let next = scanner.scan(roots: roots.reversed(), previous: result)
        #expect(next.truncated && next.resources.first?.status == .excluded)
        #expect(next.resources.map(\.id) == result.resources.map(\.id))
    }

    @Test func ambiguousOrHardLinkedComposeFilesNeverSupplyAnExecutionFingerprint() throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let repo = try tree.folder("code/demo", git: true)
        try tree.folder("code/demo/.git/objects")
        try tree.file("code/demo/.git/HEAD")
        try tree.file("code/demo/compose.yaml")
        let scanner = InventoryScanner(home: tree.path)
        var items = scanner.scan(roots: [repo.path], previous: .init())
        let id = try #require(items.resources.first?.id)
        try scanner.apply(.admit(id, provider: false), to: &items)
        let item = try #require(items.resources.first)
        let original = repo.appendingPathComponent("compose.yaml")
        try FileManager.default.linkItem(at: original, to: repo.appendingPathComponent("other.yaml"))
        #expect(throws: DevelopmentService.Problem.changed) { try scanner.composeDefinition(item) }
        try tree.file("code/demo/docker-compose.yml")
        let rescanned = try #require(scanner.scan(roots: [repo.path], previous: items).resources.first)
        #expect(throws: DevelopmentService.Problem.unsupported) { try scanner.composeDefinition(rescanned) }
    }

    @Test func aSidebarPathCannotPreauthorizeAnUnknownCheckout() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        try host.makeFolder("projects/demo/.git/objects")
        try Data().write(to: URL(fileURLWithPath: host.projectPath + "/.git/HEAD"))
        await host.engine.useProjectHome(host.base.path)
        let path = host.projectPath
        let journal = ManagerJournal(store: host.store)
        let command = ManagerCommand.policy(.tests, .autonomous, project: path)
        let enabled = try await host.engine.manage(.enable, revision: ManagerState().revision)
        await #expect(throws: ManagerIssue.restricted) {
            try await host.engine.manage(command, revision: enabled.revision)
        }
        // Simulate older project rules created from a sidebar entry before admission.
        let prior = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
            $0.rules["tests|" + path] = .autonomous
            $0.rules["services|" + path] = .notify
        }
        let git = URL(fileURLWithPath: path + "/.git")
        try FileManager.default.moveItem(at: git, to: host.base.appendingPathComponent("prior"))
        try host.makeFolder("projects/demo/.git/objects")
        try Data().write(to: git.appendingPathComponent("HEAD"))
        let scanned = try await host.engine.manage(.inventory(.scanFolder(path)), revision: prior.revision)
        let project = try #require(scanned.inventory?.resources.first)
        let local = try await host.engine.manage(.inventory(.admit(project.id, provider: false)), revision: scanned.revision)
        #expect(local.authority(.services, project: path) == .ask)
        await #expect(throws: ManagerIssue.restricted) {
            try await host.engine.manage(command, revision: local.revision)
        }
        let allowed = try await host.engine.manage(.policy(.services, .notify, project: path), revision: local.revision)
        let managed = try await host.engine.manage(.inventory(.admit(project.id, provider: true)), revision: allowed.revision)
        #expect(managed.authority(.tests, project: path) == .ask)
        #expect(managed.authority(.services, project: path) == .notify)
        let trusted = try await host.engine.manage(command, revision: managed.revision)
        #expect(trusted.authority(.tests, project: path) == .autonomous)
    }

    @Test(arguments: ["swap", "forget", "exclude", "local", "missing"])
    func automaticProjectRulesNeverPassToAReplacementOrReadmittedCheckout(_ change: String) async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        await host.engine.useProjectHome(tree.path)
        let repo = try tree.folder("code/demo", git: true)
        try tree.file("code/demo/.git/HEAD")
        try tree.folder("code/demo/.git/objects")
        let journal = ManagerJournal(store: host.store)
        func update(_ action: InventoryCommand) async throws -> ManagerState {
            try await host.engine.manage(.inventory(action), revision: journal.read().revision)
        }
        let scan = try await update(.scan)
        let item = try #require(scan.inventory?.resources.first { $0.path == repo.path })
        let approved = try await update(.admit(item.id, provider: true))
        try journal.edit(expected: approved.revision, event: "fixture", at: host.clock.now) {
            $0.mode = .active
            $0.rules["tests|" + repo.path] = .autonomous
            $0.rules["services|" + repo.path] = .notify
            $0.rules["initiative|" + repo.path] = .forbidden
            $0.rules["review|" + repo.path] = .ask
            $0.rules["tests|" + repo.path + "-other"] = .notify
        }
        let unchanged = try await update(.scan)
        #expect(unchanged.authority(.tests, project: repo.path) == .autonomous)
        switch change {
        case "forget":
            _ = try await update(.forget(item.id))
        case "exclude":
            _ = try await update(.exclude(item.id))
            _ = try await update(.include(item.id))
        case "local":
            _ = try await update(.admit(item.id, provider: false))
        default:
            let git = repo.appendingPathComponent(".git")
            let backup = tree.root.appendingPathComponent("moved")
            try FileManager.default.moveItem(at: git, to: backup)
            if change == "missing" {
                _ = try await update(.scan)
                try FileManager.default.moveItem(at: backup, to: git)
            } else {
                try tree.folder("code/demo/.git/objects")
                try tree.file("code/demo/.git/HEAD")
            }
        }
        let current = try await update(.scan)
        let replacement = try #require(current.inventory?.resources.first { $0.path == repo.path })
        let after = try await update(.admit(replacement.id, provider: true))
        #expect(after.authority(.tests, project: repo.path) == .ask)
        #expect(after.authority(.services, project: repo.path) == (change == "local" ? .notify : .ask))
        #expect(after.authority(.initiative, project: repo.path) == .forbidden)
        #expect(after.authority(.review, project: repo.path) == .ask)
        #expect(after.authority(.tests, project: repo.path + "-other") == .notify)
    }

    @Test func explicitAccessUsesManagerRevisionAndNeverAddsASidebarProject() async throws {
        let h = try EngineHarness()
        let tree = try SourceTree()
        defer { h.cleanup(); tree.cleanup() }
        await h.engine.useProjectHome(tree.path)
        let repo = try tree.folder("work/repo", git: true)
        try tree.file("work/repo/.git/HEAD")
        try tree.folder("work/repo/.git/objects")
        let before = await h.engine.knownProjects()
        let revision = ManagerState().revision
        let scan = try await h.engine.manage(.inventory(.scanFolder(repo.path)), revision: revision)
        let item = try #require(scan.inventory?.resources.first)
        #expect(await !h.engine.inventoryAllows(h.projectPath, state: scan, provider: false))
        #expect(await h.engine.admittedProject(repo.path, state: scan) == nil)
        await #expect(throws: ManagerIssue.stale) {
            _ = try await h.engine.manage(.inventory(.admit(item.id, provider: true)), revision: revision)
        }
        let managed = try await h.engine.manage(.inventory(.admit(item.id, provider: true)), revision: scan.revision)
        #expect(await h.engine.admittedProject(repo.path, state: managed)?.path == repo.path)
        let excluded = try await h.engine.manage(.inventory(.exclude(item.id)), revision: managed.revision)
        #expect(await h.engine.admittedProject(repo.path, state: excluded) == nil)
        #expect(await h.engine.knownProjects() == before)
    }

    @Test func admissionIsBoundToBothCheckoutAndRepository() throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let repo = try tree.folder("code/demo", git: true)
        try tree.file("code/demo/.git/HEAD")
        try tree.folder("code/demo/.git/objects")
        try tree.file("code/demo/Package.swift")
        try tree.file("code/demo/compose.yaml")
        try tree.folder("Documents/private", git: true)
        try tree.link("code/alias", to: repo.path)
        let scanner = InventoryScanner(home: tree.path)
        var inventory = scanner.scan(roots: [tree.path + "/code", tree.path + "/Documents"], previous: .init())
        let item = try #require(inventory.resources.first)
        #expect(inventory.resources.count == 1)
        #expect(item.path == repo.path)
        #expect(item.status == .observed)
        #expect(item.evidence.contains("Package.swift"))
        #expect(!scanner.allows(item, provider: true))
        try scanner.apply(.admit(item.id, provider: false), to: &inventory)
        #expect(scanner.allows(inventory.resources[0], provider: false))
        #expect(!scanner.allows(inventory.resources[0], provider: true))
        try scanner.apply(.admit(item.id, provider: true), to: &inventory)
        #expect(scanner.allows(inventory.resources[0], provider: true))
        try FileManager.default.moveItem(at: repo.appendingPathComponent(".git"), to: tree.root.appendingPathComponent("moved"))
        try tree.folder("code/demo/.git/objects")
        try tree.file("code/demo/.git/HEAD")
        #expect(!scanner.allows(inventory.resources[0], provider: true))
        #expect(throws: ManagerIssue.stale) { try scanner.apply(.admit(item.id, provider: true), to: &inventory) }
        inventory = scanner.scan(roots: [repo.path], previous: inventory)
        #expect(inventory.resources[0].status == .observed)
        #expect(!inventory.resources[0].provider)
    }

    @Test func exclusionsSurviveRescanAndLinksNeverInheritAdmission() throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let root = try tree.folder("work")
        try tree.folder("work/node")
        try tree.file("work/node/package.json")
        let scanner = InventoryScanner(home: tree.path)
        var inventory = scanner.scan(roots: [root.path], previous: .init())
        let item = try #require(inventory.resources.first)
        #expect(item.status == .needsSetup)
        #expect(throws: ManagerIssue.ineligible) { try scanner.apply(.admit(item.id, provider: true), to: &inventory) }
        try scanner.apply(.exclude(item.id), to: &inventory)
        inventory = scanner.scan(roots: [root.path], previous: inventory)
        #expect(inventory.resources.first?.status == .excluded)
        try scanner.apply(.include(item.id), to: &inventory)
        try FileManager.default.moveItem(at: root, to: tree.root.appendingPathComponent("other"))
        try tree.link("work", to: tree.path + "/other")
        inventory = scanner.scan(roots: [root.path], previous: inventory)
        #expect(inventory.resources.first?.status == .unavailable)
        try scanner.apply(.forget(item.id), to: &inventory)
        #expect(inventory.resources.isEmpty)
    }
}

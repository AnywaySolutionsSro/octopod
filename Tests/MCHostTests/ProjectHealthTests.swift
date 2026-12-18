import Darwin
import Foundation
import MCProtocol
import Testing
@testable import MCHost

struct ProjectHealthTests {
    private func admit(_ tree: SourceTree, _ host: EngineHarness) async throws -> ManagerState {
        await host.engine.useProjectHome(tree.path)
        try tree.folder("work/project/.git/objects")
        try tree.file("work/project/.git/HEAD")
        let scanner = InventoryScanner(home: tree.path)
        var inventory = scanner.scan(roots: [tree.path + "/work"], previous: .init())
        let item = try #require(inventory.resources.first)
        try scanner.apply(.admit(item.id, provider: false), to: &inventory)
        return try ManagerJournal(store: host.store).edit(expected: nil, event: "Admitted", at: host.clock.now) {
            $0.mode = .active
            $0.inventory = inventory
        }
    }

    @Test func localAdmissionIsEnoughAndRevocationInvalidatesOldSnapshots() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let state = try await admit(tree, host)
        let item = try #require(state.inventory?.resources.first)
        try tree.file("work/project/uncommitted")
        try tree.file("work/project/.git/index.lock")
        let health = await host.engine.projectHealth(state, suggestions: [])
        #expect(health.count == 1)
        let report = try #require(health.first)
        #expect(report.id == item.id)
        #expect(report.checked && report.issues.isEmpty && !report.critical)
        let revoked = try await host.engine.manage(.inventory(.exclude(item.id)), revision: state.revision)
        #expect(await host.engine.projectHealth(revoked, suggestions: []).isEmpty)
        #expect(await host.engine.projectHealth(state, suggestions: []).isEmpty)
        #expect(host.runner.calls.isEmpty)
    }

    @Test func ignoresOtherStatusesExcludedParentsAndSuspendedManagement() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let state = try await admit(tree, host)
        let item = try #require(state.inventory?.resources.first)
        let journal = ManagerJournal(store: host.store)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await host.engine.projectHealth(state, suggestions: [])
        }
        #expect(await cancelled.value.isEmpty)
        let restricted = try journal.edit(expected: state.revision, event: "Excluded", at: host.clock.now) {
            for status in [StudioResource.Status.excluded, .needsSetup, .unavailable, .observed] {
                let path = tree.path + (status == .excluded ? "/work" : "/" + status.rawValue)
                var other = StudioResource(path: path, identity: "fixture", evidence: [],
                                           repository: true, lastSeen: host.clock.now)
                other.status = status
                $0.inventory?.resources.append(other)
            }
        }
        #expect(await host.engine.projectHealth(restricted, suggestions: []).isEmpty)
        let paused = try journal.edit(expected: restricted.revision, event: "Paused", at: host.clock.now) {
            $0.inventory?.resources = [item]
            $0.mode = .paused
        }
        #expect(await host.engine.projectHealth(paused, suggestions: []).isEmpty)
    }

    @Test func aMissingCheckoutDoesNotHideResultsForAnotherProject() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        try tree.folder("work/other/.git/objects")
        try tree.file("work/other/.git/HEAD")
        let scanner = InventoryScanner(home: tree.path)
        var inventory = scanner.scan(roots: [tree.path + "/work"], previous: .init())
        let other = try #require(inventory.resources.first)
        try scanner.apply(.admit(other.id, provider: true), to: &inventory)
        try FileManager.default.moveItem(atPath: other.path, toPath: tree.path + "/moved")
        let state = try await admit(tree, host)
        let item = try #require(state.inventory?.resources.first)
        let journal = ManagerJournal(store: host.store)
        let batch = try journal.edit(expected: state.revision, event: "Two checkouts", at: host.clock.now) {
            $0.inventory?.resources.append(contentsOf: inventory.resources)
        }
        let reports = await host.engine.projectHealth(batch, suggestions: [])
        #expect(reports.map(\.id) == [item.id, other.id])
        #expect(reports.map(\.checked) == [true, false])
        #expect(reports.map(\.critical) == [false, true])
        #expect(reports.first?.issues.isEmpty == true)
    }

    @Test func includesOnlyMatchingRecentProblemsAndNoPrivateText() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let state = try await admit(tree, host)
        let item = try #require(state.inventory?.resources.first)
        let now = host.clock.now
        let other = tree.path + "/elsewhere"
        let secret = "private text from a repository or error"
        let sessions: [(String, SessionStatus, TimeInterval)] = [
            (item.path, .errored, -100), (item.path, .interrupted, -86_400), (item.path, .errored, -86_401),
            (item.path, .waitingOnMe, 0), (item.path, .working, -1), (item.path, .errored, 1), (other, .errored, 0)
        ]
        for (path, status, age) in sessions {
            try host.store.upsert(SessionInfo(id: UUID().uuidString, name: secret, projectPath: path, status: status,
                                              lastActivity: now.addingTimeInterval(age), task: secret))
        }
        func suggestion(_ path: String?, _ urgency: Suggestion.Urgency, _ kind: Suggestion.Kind = .environment) -> Suggestion {
            Suggestion(id: UUID().uuidString, kind: kind, subject: secret, projectPath: path, title: secret,
                       detail: secret, urgency: urgency, facts: secret, action: .none, firstSeen: now)
        }
        let suggestions = [suggestion(item.path, .soon), suggestion(item.path, .info), suggestion(nil, .urgent),
                           suggestion(other, .urgent), suggestion(item.path, .urgent, .idea)]
        let advisory = await host.engine.projectHealth(state, suggestions: suggestions)
        let report = try #require(advisory.first)
        #expect(report.issues == ["Failed or interrupted sessions in 24h · 2", "Environment issues · 1"])
        #expect(report.checked && !report.critical)
        let urgent = await host.engine.projectHealth(state, suggestions: [suggestion(item.path, .urgent)])
        #expect(urgent.first?.critical == true)

        let withJobs = try ManagerJournal(store: host.store).edit(expected: state.revision, event: "Jobs", at: now) {
            for phase in [ManagerAssignment.Phase.running, .queued, .blocked, .review, .ownerHold, .cancelled, .complete] {
                var job = ManagerAssignment(project: item.path, objective: secret, agent: .claude)
                job.phase = phase
                job.reason = secret
                $0.jobs.append(job)
            }
            var otherJob = ManagerAssignment(project: other, objective: secret, agent: .codex)
            otherJob.phase = .blocked
            $0.jobs.append(otherJob)
        }
        let reports = await host.engine.projectHealth(withJobs, suggestions: suggestions)
        let blocked = try #require(reports.first)
        #expect(blocked.checked && blocked.critical)
        #expect(blocked.issues == ["Failed or interrupted sessions in 24h · 2", "Blocked assignments · 1",
                                   "Assignments on owner hold · 1", "Environment issues · 1"])
        #expect(!blocked.issues.joined().contains(secret))
        #expect(!blocked.issues.joined().contains(tree.path))
    }

    @Test func serviceProblemsComeFromExistingEnrollmentOnly() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let state = try await admit(tree, host)
        let item = try #require(state.inventory?.resources.first)
        let journal = ManagerJournal(store: host.store)
        var service = DevelopmentService(project: item.id, name: "private-name", service: "private-label")
        service.enrolled = true
        service.status = .exited
        var busy = service
        busy.problem = .clients
        var preview = service
        preview.enrolled = false
        preview.health = .unhealthy
        var other = DevelopmentService(project: UUID(), name: "other", service: "other")
        other.enrolled = true
        other.health = .unhealthy
        let quiet = try journal.edit(expected: state.revision, event: "Services", at: host.clock.now) {
            $0.services = [service, busy, preview, other]
        }
        #expect(await host.engine.projectHealth(quiet, suggestions: []).first?.issues.isEmpty == true)
        service.status = .running
        service.health = .unhealthy
        var unknown = busy
        unknown.problem = .unavailable
        let broken = try journal.edit(expected: quiet.revision, event: "Failed checks", at: host.clock.now) {
            $0.services = [service, unknown]
        }
        let reports = await host.engine.projectHealth(broken, suggestions: [])
        let report = try #require(reports.first)
        #expect(report.checked && report.critical)
        #expect(report.issues == ["Service issues at last check · 2"])
        let uncertain = try journal.edit(expected: broken.revision, event: "Unconfirmed", at: host.clock.now) {
            unknown.problem = nil
            unknown.receipt = .init(id: UUID(), action: .start, previousStart: "private")
            $0.services = [unknown]
        }
        #expect(await host.engine.projectHealth(uncertain, suggestions: []).first?.critical == true)
        #expect(host.runner.calls.isEmpty)
    }

    @Test func checksMarkerTypesWithoutOpeningFilesOrFollowingLinks() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let state = try await admit(tree, host)
        try tree.text("work/project/.git/MERGE_HEAD", "private branch information")
        try tree.text("work/project/.git/config", "[core]\nfsmonitor = untrusted")
        try tree.folder("work/project/.git/rebase-apply")
        let operation = await host.engine.projectHealth(state, suggestions: [])
        let active = try #require(operation.first)
        #expect(active.checked && !active.critical)
        #expect(active.issues == ["Git operation in progress"])
        try tree.link("work/project/.git/REVERT_HEAD", to: tree.path + "/work/project/.git/MERGE_HEAD")
        let tampered = await host.engine.projectHealth(state, suggestions: [])
        let invalid = try #require(tampered.first)
        #expect(!invalid.checked && invalid.critical)
        #expect(invalid.issues == ["Checkout unavailable or changed"])
        #expect(host.runner.calls.isEmpty)
    }

    @Test func rejectsReplacedRepositoryAndCheckoutEvenBetweenAdmissionAndMarkerLookup() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let state = try await admit(tree, host)
        let item = try #require(state.inventory?.resources.first)
        let project = tree.root.appendingPathComponent("work/project")
        try FileManager.default.moveItem(at: project.appendingPathComponent(".git"), to: tree.root.appendingPathComponent("old"))
        #expect(ProjectHealthCheckout.markers(in: item) == .unavailable)
        try tree.folder("work/project/.git/objects")
        try tree.file("work/project/.git/HEAD")
        try tree.file("work/project/.git/CHERRY_PICK_HEAD")
        #expect(ProjectHealthCheckout.markers(in: item) == .unavailable)
        let changed = await host.engine.projectHealth(state, suggestions: [])
        #expect(changed.first?.checked == false)
        #expect(changed.first?.issues == ["Checkout unavailable or changed"])
        try FileManager.default.moveItem(at: project, to: tree.root.appendingPathComponent("elsewhere"))
        try tree.link("work/project", to: tree.path + "/elsewhere")
        #expect(ProjectHealthCheckout.markers(in: item) == .unavailable)
        #expect(await host.engine.projectHealth(state, suggestions: []).first?.checked == false)
    }

    @Test func unreadableMarkerDirectoryAndLostSessionDataNeverLookHealthy() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let state = try await admit(tree, host)
        let item = try #require(state.inventory?.resources.first)
        try host.store.withDatabase { try $0.execute("ALTER TABLE sessions RENAME TO missing_sessions") }
        let reports = await host.engine.projectHealth(state, suggestions: [])
        let incomplete = try #require(reports.first)
        #expect(!incomplete.checked && incomplete.issues == ["Session check unavailable"])
        let git = item.path + "/.git"
        #expect(chmod(git, 0o400) == 0)
        defer { _ = chmod(git, 0o700) }
        #expect(ProjectHealthCheckout.markers(in: item) == .unavailable)
    }
}

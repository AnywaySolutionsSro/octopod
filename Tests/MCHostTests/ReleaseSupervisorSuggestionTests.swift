import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(2))) struct ReleaseSupervisorSuggestionTests {
    @Test func aCancelledSweepSkipsRemainingChecksAndRefusesAnOverlappingRequest() async throws {
        try await withService { panel in
            let gate = CheckGate()
            let first = ScriptedCheck("first", gate: gate, .facts([InitiativeFacts.formula("demo")], skipped: 0))
            let next = ScriptedCheck("next")
            let service = SupervisorInitiativeTests().service(panel, checks: [first, next])
            defer { service.stopInitiative(); gate.release() }
            let started = await service.requestSuggestions(.refresh, client: nil, remote: false)
            try #require(started.contains("refreshing 2"))
            try #require(await eventually { first.runs == 1 })
            let duplicate = await service.requestSuggestions(.refresh, client: nil, remote: true)
            #expect(duplicate.contains("already running"))
            service.stopInitiative()
            gate.release()
            await service.initiativeLoop.ended()
            #expect(!((await service.initiative).ticking))
            #expect(first.runs == 1 && next.runs == 0)
            #expect(try InitiativeRuns.load(panel.store).isEmpty)
            #expect(try await service.checkedSuggestions(projectPath: nil).items.isEmpty)
        }
    }

    @Test func refreshSkipsPendingChecksAndKeepsResultsWhenTheScheduleWriteFails() async throws {
        try await withService { panel in
            let pending = ScriptedCheck("pending", .notReady)
            let ready = ScriptedCheck("ready", .facts([InitiativeFacts.formula("demo")], skipped: 0))
            let service = SupervisorInitiativeTests().service(panel, checks: [pending, ready])
            defer { service.stopInitiative() }
            try panel.store.rawDatabase.execute("""
                CREATE TRIGGER reject_schedule BEFORE INSERT ON supervisor_initiative_runs
                BEGIN SELECT RAISE(ABORT, 'fixture'); END
                """)
            let started = await service.requestSuggestions(.refresh, client: nil, remote: false)
            try #require(started.contains("refreshing 2"))
            try #require(await eventually { await !service.initiative.ticking })
            #expect(pending.runs == 1 && ready.runs == 1)
            let schedule = await service.initiative.schedule
            #expect(schedule.lastRuns["pending"] == nil)
            #expect(schedule.lastRuns["ready"]?.failed == false)
            #expect(try InitiativeRuns.load(panel.store).isEmpty)
            #expect(try await service.checkedSuggestions(projectPath: nil).items.map(\.subject) == ["demo"])
            #expect(panel.logs.withLock { $0 }.contains("initiative: could not persist the requested check schedule"))
        }
    }

    @Test func missingCatalogueNeverFallsBackToAProjectOnDisk() async throws {
        try await withService { panel in
            let service = SupervisorService(
                store: panel.store, keys: panel.keys, budget: .init(billingDay: 1), projects: { nil },
                timeline: { _ in [] }, runner: panel.git, git: .fake, http: panel.http, clock: { panel.clock.now },
                calendar: TestCalendar.utc, log: { _ in }, home: panel.home.path)
            #expect(await service.listedProjects().isEmpty)
            let reply = await service.requestSuggestions(.ideas("demo"), client: nil, remote: false)
            #expect(reply.contains("couldn’t read the Studio projects"))
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func ideaRequestsExplainBudgetAndLedgerFailuresBeforeAnyProviderCall() async throws {
        try await withService(keys: FakeKeys(nil)) { panel in
            let service = panel.service
            let request = AlfredSuggestions.ideas(panel.project.info.name)
            let refusal = await service.requestSuggestions(request, client: nil, remote: false)
            #expect(refusal.contains("no API key stored"))
            panel.keys.set(testKey)
            try panel.store.rawDatabase.execute("""
                CREATE TRIGGER reject_start BEFORE INSERT ON supervisor_runs
                BEGIN SELECT RAISE(ABORT, 'fixture'); END
                """)
            let failure = await service.requestSuggestions(request, client: nil, remote: false)
            #expect(failure.contains(HostErrorText.storeFailure))
            #expect(try panel.globalRows().isEmpty)
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func anObservedProjectIsInsufficientForARemoteReview() async throws {
        try await withService { panel in
            var inventory = StudioInventory()
            inventory.resources = [StudioResource(path: panel.path, identity: "fixture", evidence: [],
                                                   repository: true, lastSeen: panel.clock.now)]
            try ManagerJournal(store: panel.store).edit(expected: nil, event: "fixture", at: panel.clock.now) {
                $0.mode = .active
                $0.inventory = inventory
            }
            let reply = await panel.service.requestSuggestions(.ideas("demo"), client: nil, remote: true)
            #expect(reply.contains("provider access"))
            #expect(try panel.globalRows().isEmpty)
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func revocationStopsTheFirstOrNextProviderRequest(beforeFirst: Bool) async throws {
        let host = try EngineHarness(agents: StubPool())
        defer { host.cleanup() }
        try host.prepareTelegramProject()
        _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
        let state = try await host.admitManagerFixture()
        let resource = try #require(state.inventory?.resources.first { $0.path == host.projectPath })
        let project = ProjectInfo(name: "demo", path: host.projectPath, hasGit: true)
        let gate = CheckGate()
        let gathering = SupervisorLogs.Box(false)
        let read = Responses.toolUse("read_file", .object(["path": .string("README.md")]))
        let http = FakeHTTP([.reply(read)], hold: true)
        let panel = try ServiceHarness(http: http, store: host.store, projects: [project]) { _ in
            gathering.withLock { $0 = true }
            if beforeFirst { await gate.wait() }
            return []
        }
        defer { gate.release(); http.release(10); panel.cleanup() }
        let service = panel.service
        let reply = await service.requestSuggestions(.ideas("demo"), client: nil, remote: true)
        try #require(reply.contains("looking for improvements"))
        try #require(await eventually { beforeFirst ? gathering.withLock { $0 } : http.held == 1 })
        _ = try await host.engine.manage(.inventory(.exclude(resource.id)), revision: state.revision)
        gate.release()
        http.release(10)
        await service.waitForRuns()

        #expect(http.requests.count == (beforeFirst ? 0 : 1))
        let errors = try panel.store.rawDatabase.query("SELECT error FROM supervisor_runs WHERE status = 'error'") {
            try $0.text(0)
        }
        #expect(errors == [ManagerIssue.restricted.rawValue])
        #expect(await service.remoteIdeaAdmissions.isEmpty)
        #expect(try await service.suggestionPage(projectPath: nil, kind: .idea, page: 1).items.isEmpty)
    }
}

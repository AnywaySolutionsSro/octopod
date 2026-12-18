import Foundation
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct MaintenanceUpdateTests {
    private static let outdated = #"{"prettier":{"current":"3.1.0","latest":"3.2.0"},"eslint":{"current":"8.0.0","latest":"9.0.0"}}"#
    private static let installed = #"{"dependencies":{"prettier":{"version":"3.2.0"}}}"#
    private static let install = ["install", "-g", "--ignore-scripts", "prettier@3.2.0"]
    private static let verify = ["ls", "-g", "--depth=0", "--json", "--no-package-lock-only"]

    @Test func classificationNeverInfersPermissionFromACommandOrAnUnknownVersion() {
        func risk(_ kind: Suggestion.Kind, _ name: String, _ facts: String, _ args: [String] = []) -> MaintenanceRisk {
            let action: Suggestion.Action = args.isEmpty ? .none : .runUpdate(command: args)
            return UpdateRunnerTests.item(kind: kind, subject: name, facts: facts, action: action).maintenanceRisk
        }
        let npm = ["/opt/homebrew/bin/npm", "install", "-g", "prettier@3.10.0"]
        #expect(risk(.npmGlobal, "prettier", "3.9.9->3.10.0", npm) == .routine)
        #expect(risk(.npmGlobal, "prettier", "3.9.9->3.10.0") == .review)
        #expect(risk(.npmGlobal, "prettier", "3.9.9->3.10.1", npm) == .review)
        #expect(risk(.npmGlobal, "prettier", "3.9.9->3.10.0", npm + ["--force"]) == .review)
        for version in ["3.10.0", "3.11.0", "4.0.0", "3.9", "03.9.0", "-3.1.0", "3.1.0-rc", "3.1.0+build",
                        "3.1.0 ", "3.1.0->3.2.0", "3.1.0.0", "3..0", "3.1.x", String(repeating: "3", count: 300)] {
            #expect(risk(.npmGlobal, "prettier", version + "->3.10.0", npm) == .review)
        }
        #expect(risk(.npmGlobal, "prettier", "0.9.0->0.9.1", Array(npm.dropLast()) + ["prettier@0.9.1"]) == .review)
        for name in ["codex", "claude-code", "npm", "pnpm", "node", "npx", "npm-check-updates", "@x/prettier", "--force"] {
            #expect(risk(.npmGlobal, name, "1.0.0->1.0.1", Array(npm.dropLast()) + ["\(name)@1.0.1"]) == .review)
        }
        #expect(risk(.pipUser, "pip", "24.0.0->24.2.1", ["/usr/bin/python3"] + PipCheck.upgrade("pip", "24.2.1")) == .review)
        #expect(risk(.npmGlobal, "node", "20.1.0->22.0.0") == .major)
        #expect(risk(.brewFormula, "node", "20.1.0->22.0.0") == .major)
        #expect(risk(.brewFormula, "jq", "1.1.1->1.1.2", ["/opt/homebrew/bin/brew"] + BrewCheck.upgrade("jq")) == .review)
        #expect(risk(.brewCask, "signal", "7.0.0->8.0.0") == .major)
        #expect(risk(.brewCask, "signal", "7.0.0,12->8.0.0,20") == .major)
        #expect(risk(.brewCask, "signal", "7.0.0->7.0.1") == .review)
        #expect(risk(.brewCask, "docker-desktop", "4.0.0->4.1.0,12") == .major)
        #expect(risk(.macOSUpdate, "os", "17A") == .major)
        #expect(risk(.agentUnsupported, "codex", "installed 0.1.0") == .major)
        #expect(risk(.agentUpdate, "codex", "0.1.0->0.1.1") == .review)
        #expect(risk(.idea, "prettier", "1.0.0->2.0.0", npm) == .review)
    }

    /// The harness and the service use independent in-memory stores. The package checks
    /// and updater share only this fake. No package tool or agent is launched.
    private final class Runner: ProcessRunning, Sendable {
        let response: String
        let status: Int32
        let holdCheck: CheckGate?
        let holdInstall: CheckGate?
        let recorded = Mutex<[[String]]>([])
        var calls: [[String]] { recorded.withLock { $0 } }

        init(response: String = installed, status: Int32 = 0, holdCheck: CheckGate? = nil, holdInstall: CheckGate? = nil) {
            self.response = response
            self.status = status
            self.holdCheck = holdCheck
            self.holdInstall = holdInstall
        }

        func run(_ executable: URL, _ args: [String], stdin: Data?) async throws -> ProcessResult {
            #expect(executable.path == "/opt/homebrew/bin/npm")
            #expect(stdin == nil)
            recorded.withLock { $0.append(args) }
            if args == NpmCheck.arguments {
                await holdCheck?.wait()
                return ProcessResult(status: 1, stdout: Data(outdated.utf8), stderr: Data())
            }
            if args == install {
                await holdInstall?.wait()
                return ProcessResult(status: status, stdout: Data(), stderr: Data())
            }
            #expect(args == verify)
            return ProcessResult(status: 0, stdout: Data(response.utf8), stderr: Data())
        }
    }

    private struct Fixture {
        let feed: ServiceHarness
        let supervisor: SupervisorService
        let host: EngineHarness
        let healthy: HealthMonitor
        let journal: ManagerJournal
        let item: Suggestion
        let state: ManagerState
        let notices = LogCollector()
        let alerts = LogCollector()

        init(_ runner: Runner, authority: ManagerAuthority = .autonomous, urgentAvailable: Bool = true) async throws {
            feed = try ServiceHarness()
            let result = await NpmCheck().run(CheckRunner(outdated), tools: InitiativeFixtures.homebrew)
            guard case .facts(let facts, _) = result else { throw CancellationError() }
            try SuggestionStore(store: feed.store).replace(kind: .npmGlobal, with: facts, now: feed.clock.now)
            supervisor = SuggestionEngineTests().service(feed, runner: runner, checks: [NpmCheck()])
            item = try #require(await supervisor.suggestions(projectPath: nil).items.first { $0.subject == "prettier" })
            host = try EngineHarness(supervisor: supervisor)
            let clock = host.clock
            healthy = HealthMonitor {
                StudioHealth(sampledAt: clock.now, cpuPercent: 10, memoryPressure: .normal,
                             diskFreeBytes: 120_000_000_000, diskTotalBytes: 300_000_000_000, thermal: .nominal)
            }
            await host.engine.observeManagerHealth(healthy)
            journal = ManagerJournal(store: host.store)
            let (send, urgent) = (notices.onLog, alerts.onLog)
            await host.engine.setManagerNotifier { send($0) }
            if urgentAvailable { await host.engine.setManagerUrgent { urgent($0) } }
            state = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.rules["updates"] = authority
                $0.routineUpdates = true
            }
        }

        func cleanup() {
            host.cleanup()
            feed.cleanup()
        }

        func wait() async throws -> ManagerState {
            let engine = host.engine
            try #require(await eventually { await engine.managerBatch == nil })
            return try journal.read()
        }
    }

    @Test(arguments: [true, false])
    func aSweepEndingDuringSamplingCannotNotifyOrReserve(shutdown: Bool) async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        let gate = CheckGate()
        defer { gate.release(); f.cleanup() }
        let engine = f.host.engine
        let entered = Mutex(false)
        let when = f.host.clock.now
        let monitor = HealthMonitor {
            entered.withLock { $0 = true }
            await gate.wait()
            return StudioHealth(sampledAt: when, cpuPercent: 12, memoryPressure: .normal,
                                diskFreeBytes: 120_000_000_000, thermal: .nominal)
        }
        defer { withExtendedLifetime(monitor) {} }
        await engine.observeManagerHealth(monitor)
        let sweep = Task { await engine.maintainDevelopment() }
        try #require(await eventually { entered.withLock { $0 } })
        if shutdown { await engine.shutdownSessions() } else { sweep.cancel() }
        gate.release()
        await sweep.value
        let result = try await f.wait()
        #expect(result == f.state)
        #expect(await engine.latestManagerHealth == nil)
        #expect(f.notices.all.isEmpty && f.alerts.all.isEmpty && runner.calls.isEmpty)
        let key = "routine \(f.item.id) \(f.item.facts)"
        #expect(try MaintenanceReceipts(store: f.host.store).unseen([key], at: when, recording: false) == [key])
    }

    @Test(arguments: [true, false])
    func stoppedOrCancelledRequestsCannotReserveAPackage(shutdown: Bool) async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let engine = f.host.engine
        if shutdown { await engine.shutdownSessions() }
        let item = f.item
        let revision = f.state.revision
        let request = Task {
            if !shutdown { withUnsafeCurrentTask { $0?.cancel() } }
            return try await engine.startRoutineUpdate(item, revision: revision)
        }
        await #expect(throws: ManagerIssue.unavailable) { try await request.value }
        let result = try await f.wait()
        #expect(result == f.state && runner.calls.isEmpty)
        let key = "routine \(item.id) \(item.facts)"
        #expect(try MaintenanceReceipts(store: f.host.store).unseen([key], at: f.host.clock.now, recording: false) == [key])
    }

    @Test(arguments: [Int32(0), 1])
    func quittingDuringInstallationRecordsTheOutcomeWithoutSending(status: Int32) async throws {
        let gate = CheckGate()
        let runner = Runner(status: status, holdInstall: gate)
        let f = try await Fixture(runner, authority: .notify)
        defer { gate.release(); f.cleanup() }
        let engine = f.host.engine
        let claimed = try await engine.startRoutineUpdate(f.item, revision: f.state.revision)
        try #require(await eventually { runner.calls.count == 2 })
        await engine.shutdownSessions()
        gate.release()
        let result = try await f.wait()
        #expect(result.updateClaim == (status == 0 ? nil : claimed.updateClaim))
        #expect(result.recentEvents.first?.contains(status == 0 ? "Verified" : "failed") == true)
        #expect(f.notices.all.isEmpty && f.alerts.all.isEmpty)
    }

    enum Drift: CaseIterable { case highLoad, staleReading, setup, project, truncatedFeed, shutdown, quitDuringReading }

    @Test(arguments: Drift.allCases)
    func anAutomaticInstallerRechecksHealthAfterAWaitingVersionQuery(_ drift: Drift) async throws {
        let gate = CheckGate()
        let runner = Runner(holdCheck: gate)
        let f = try await Fixture(runner)
        defer { gate.release(); f.cleanup() }
        let engine = f.host.engine
        let clock = f.host.clock
        if drift == .project {
            try f.host.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: f.host.projectPath + "/.git/HEAD"))
            _ = try await f.host.admitManagerFixture()
        }
        await engine.maintainDevelopment()
        try #require(await eventually { runner.calls == [NpmCheck.arguments] })
        let monitor = HealthMonitor {
            if drift == .quitDuringReading { await engine.shutdownSessions() }
            return StudioHealth(sampledAt: clock.now.addingTimeInterval(drift == .staleReading ? -61 : 0),
                                cpuPercent: drift == .highLoad ? 96 : 12, memoryPressure: .normal,
                                diskFreeBytes: 120_000_000_000, thermal: .nominal)
        }
        defer { withExtendedLifetime(monitor) {} }
        await engine.observeManagerHealth(monitor)
        let feed = SuggestionStore(store: f.feed.store)
        switch drift {
        case .shutdown:
            await engine.shutdownSessions()
        case .project:
            let warning = SuggestionFact(kind: .environment, subject: "setup", projectPath: f.host.projectPath,
                                         title: "Setup failed", detail: "", urgency: .urgent, facts: "blocked", action: .none)
            try feed.replace(kind: .environment, with: [warning], now: f.feed.clock.now)
        case .setup:
            let warning = SuggestionFact(kind: .environment, subject: "setup", projectPath: nil,
                                         title: "Setup failed", detail: "", urgency: .soon, facts: "blocked", action: .none)
            try feed.replace(kind: .environment, with: [warning], now: f.feed.clock.now)
        case .truncatedFeed:
            let rows = (1...SuggestionStore.maxShown).map { InitiativeFacts.formula("tool-\($0)") }
            try feed.replace(kind: .brewFormula, with: rows, now: f.feed.clock.now.addingTimeInterval(1))
            let current = try await f.supervisor.checkedSuggestions(projectPath: nil)
            try #require(current.more > 0 && current.items.contains(f.item))
        default: break
        }
        gate.release()
        let result = try await f.wait()
        #expect(result.updateClaim == nil)
        #expect(result.recentEvents.first?.contains("Skipped") == true)
        #expect(runner.calls == [NpmCheck.arguments])
        #expect(f.alerts.all.isEmpty)
    }

    @Test func newSetupWarningsAndMajorChangesAreGroupedWithNoAutomaticLaunch() async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let feed = SuggestionStore(store: f.feed.store)
        let now = f.feed.clock.now
        let warning = SuggestionFact(kind: .environment, subject: "missing", projectPath: nil,
                                     title: "Setup", detail: "", urgency: .soon, facts: "setup", action: .none)
        try feed.replace(kind: .environment, with: [warning], now: now)
        let major = (1...8).map { i in
            SuggestionFact(kind: .macOSUpdate, subject: "system-\(i)", projectPath: nil,
                           title: i == 1 ? "Private /Users/example/fixture" : "System \(i)",
                           detail: "", urgency: .soon, facts: "build-\(i)", action: .openSoftwareUpdate)
        }
        try feed.replace(kind: .macOSUpdate, with: major, now: now)
        await f.host.engine.maintainDevelopment()
        let text = try #require(f.notices.all.first)
        #expect(text.contains("And 3 more.") && !text.contains("/Users/"))
        #expect(f.notices.all.count == 1 && f.alerts.all.isEmpty && runner.calls.isEmpty)
        #expect(try await f.host.telegramText(.chat("/health")).contains("setup warnings"))
        f.host.clock.advance(by: 901)
        await f.host.engine.maintainDevelopment()
        #expect(f.notices.all.count == 1 && runner.calls.isEmpty)
    }

    @Test func aBusyCheckLeavesTheRoutineUpdateForTheNextIdleInterval() async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let engine = f.host.engine
        let clock = f.host.clock
        let monitor = HealthMonitor {
            StudioHealth(sampledAt: clock.now, cpuPercent: 12, memoryPressure: .normal,
                         diskFreeBytes: 120_000_000_000, thermal: .nominal)
        }
        await engine.observeManagerHealth(monitor)
        try f.host.addSession(status: .working)
        await engine.maintainDevelopment()
        #expect(runner.calls.isEmpty && f.notices.all.count == 1)
        #expect(try f.journal.read().updateClaim == nil)
        try f.host.addSession(status: .idle)
        clock.advance(by: 899)
        await engine.maintainDevelopment()
        #expect(runner.calls.isEmpty)
        clock.advance(by: 1)
        await engine.maintainDevelopment()
        let settled = try await f.wait()
        #expect(settled.updateClaim == nil)
        #expect(runner.calls == [NpmCheck.arguments, Self.install, Self.verify])
        #expect(f.notices.all.count == 1 && f.alerts.all.isEmpty)
    }

    @Test func anUnreadableReceiptLedgerDefersWorkWithoutReportingSuccess() async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let engine = f.host.engine
        let clock = f.host.clock
        let monitor = HealthMonitor {
            StudioHealth(sampledAt: clock.now, cpuPercent: 12, memoryPressure: .normal,
                         diskFreeBytes: 120_000_000_000, thermal: .nominal)
        }
        await engine.observeManagerHealth(monitor)
        try f.host.store.withDatabase { db in
            try db.execute("CREATE TABLE manager_receipts (invalid TEXT)")
        }
        await engine.maintainDevelopment()
        #expect(runner.calls.isEmpty && f.notices.all.isEmpty && f.alerts.all.isEmpty)
        #expect(try f.journal.read().revision == f.state.revision)
        try f.host.store.withDatabase { db in try db.execute("DROP TABLE manager_receipts") }
        clock.advance(by: 900)
        await engine.maintainDevelopment()
        _ = try await f.wait()
        #expect(runner.calls == [NpmCheck.arguments, Self.install, Self.verify])
        #expect(f.notices.all.count == 1)
    }

    @Test func scheduledMaintenanceRequiresRenewedConsentAndOnlyAlertsForTheMajorUpgrade() async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let legacy = try f.journal.edit(expected: f.state.revision, event: "fixture", at: f.host.clock.now) {
            $0.routineUpdates = nil
        }
        let clock = f.host.clock
        let monitor = HealthMonitor {
            StudioHealth(sampledAt: clock.now, cpuPercent: 12, memoryPressure: .normal,
                         diskFreeBytes: 120_000_000_000, thermal: .nominal)
        }
        let engine = f.host.engine
        await engine.observeManagerHealth(monitor)
        await engine.maintainDevelopment()
        #expect(runner.calls.isEmpty && f.notices.all.count == 1)
        let notice = try #require(f.notices.all.first)
        #expect(notice.contains("eslint") && !notice.contains("prettier"))
        #expect(try f.journal.read().revision == legacy.revision)
        _ = try await f.host.telegramCard("/updates npm", showing: ["prettier", "eslint"])
        let consent = try await f.host.telegramCard("/policy updates autonomous", showing: ["minor", "patch", "Dependencies"])
        _ = try await f.host.telegramText(consent)
        #expect(try f.journal.read().automaticMaintenance)
        clock.advance(by: 901)
        await engine.maintainDevelopment()
        let settled = try await f.wait()
        #expect(settled.updateClaim == nil)
        #expect(runner.calls == [NpmCheck.arguments, Self.install, Self.verify])
        #expect(f.notices.all == [notice] && f.alerts.all.isEmpty)
        let result = await engine.reportingHealth(settled)
        #expect(result.health?.routine == 1 && result.health?.decisions.count == 1)
        #expect(try f.journal.read().health == nil)
        clock.advance(by: 901)
        await engine.maintainDevelopment()
        #expect(f.notices.all.count == 1 && runner.calls.count == 3)
        #expect(try await f.host.telegramText(.chat("/health")).contains("automatic maintenance on"))
    }

    @Test(arguments: [ManagerAuthority.autonomous, .notify])
    func oneClaimAndOneVersionVerifiedBeforeSuccess(_ authority: ManagerAuthority) async throws {
        let gate = CheckGate()
        let runner = Runner(holdInstall: gate)
        let f = try await Fixture(runner, authority: authority)
        defer { gate.release(); f.cleanup() }
        try f.host.addSession(status: .idle)
        let claimed = try await f.host.engine.startRoutineUpdate(f.item, revision: f.state.revision)
        #expect(claimed.updateClaim?.item == f.item)
        #expect(claimed.updateClaim?.authority == authority)
        try #require(await eventually { runner.calls.count == 2 })
        #expect(try f.journal.read().updateClaim == claimed.updateClaim)
        await #expect(throws: ManagerIssue.unavailable) {
            try await f.host.engine.startRoutineUpdate(f.item, revision: claimed.revision)
        }
        gate.release()
        let done = try await f.wait()
        #expect(done.updateClaim == nil)
        #expect(done.recentEvents.first?.contains("Verified") == true)
        #expect(runner.calls == [NpmCheck.arguments, Self.install, Self.verify])
        #expect(f.alerts.all.isEmpty)
        #expect(f.notices.all.count == (authority == .notify ? 1 : 0))
        #expect(await f.supervisor.suggestions(projectPath: nil).items.map(\.subject) == ["eslint"])
    }
}

extension MaintenanceUpdateTests {
    @Test func staleHiddenAndBusyRequestsDoNotGetAClaim() async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let engine = f.host.engine
        await #expect(throws: ManagerIssue.stale) { try await engine.startRoutineUpdate(f.item, revision: UUID()) }
        let major = try #require(await f.supervisor.suggestions(projectPath: nil).items.first { $0.subject == "eslint" })
        await #expect(throws: ManagerIssue.stale) { try await engine.startRoutineUpdate(major, revision: f.state.revision) }
        let forbidden = try f.journal.edit(expected: nil, event: "fixture", at: f.host.clock.now) {
            $0.rules = ["updates|project": .autonomous]
        }
        await #expect(throws: ManagerIssue.restricted) {
            try await engine.startRoutineUpdate(f.item, revision: forbidden.revision)
        }
        let paused = try f.journal.edit(expected: nil, event: "fixture", at: f.host.clock.now) {
            $0.mode = .paused
            $0.rules = ["updates": .notify]
        }
        await #expect(throws: ManagerIssue.restricted) {
            try await engine.startRoutineUpdate(f.item, revision: paused.revision)
        }
        let busy = try f.journal.edit(expected: nil, event: "fixture", at: f.host.clock.now) {
            $0.mode = .active
            $0.jobs = [ManagerAssignment(project: "demo", objective: "Check", agent: .claude)]
        }
        await #expect(throws: ManagerIssue.restricted) {
            try await engine.startRoutineUpdate(f.item, revision: busy.revision)
        }
        #expect(try SuggestionStore(store: f.feed.store).dismiss(f.item.id))
        await #expect(throws: ManagerIssue.stale) { try await engine.startRoutineUpdate(f.item, revision: busy.revision) }
        #expect(try f.journal.read() == busy)
        #expect(runner.calls.isEmpty)
    }

    enum Interruption: CaseIterable { case revoke, revision, owner, session, background }

    @Test(arguments: Interruption.allCases)
    func authorityVisibilityAndIdlenessMustSurviveTheRecheck(_ change: Interruption) async throws {
        let gate = CheckGate()
        let runner = Runner(holdCheck: gate)
        let f = try await Fixture(runner)
        defer { gate.release(); f.cleanup() }
        let active = try await f.host.engine.startRoutineUpdate(f.item, revision: f.state.revision)
        try #require(await eventually { runner.calls == [NpmCheck.arguments] })
        switch change {
        case .revoke:
            _ = try await f.host.engine.manage(.policy(.updates, .ask, project: nil), revision: active.revision)
        case .revision:
            try f.journal.edit(expected: nil, event: "changed", at: f.host.clock.now) { $0.morning = 9 }
        case .owner:
            #expect(try SuggestionStore(store: f.feed.store).dismiss(f.item.id))
        case .session:
            try f.host.addSession(status: .waitingOnMe)
        case .background:
            let session = try f.host.addSession(status: .idle)
            let task = BackgroundTaskInfo(id: "t1", kind: .shell, summary: "Check")
            await f.host.engine.handle(.background([task]), from: session.id)
        }
        gate.release()
        let done = try await f.wait()
        #expect(done.updateClaim == nil)
        #expect(done.recentEvents.first?.contains("Skipped") == true)
        #expect(runner.calls == [NpmCheck.arguments])
        #expect(f.alerts.all.isEmpty && f.notices.all.isEmpty)
    }

    @Test func requestingOneRoutineToolOnAFullDiskOnlyOpensAPreview() async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let clock = f.host.clock
        let monitor = HealthMonitor {
            StudioHealth(sampledAt: clock.now, cpuPercent: 12, memoryPressure: .normal,
                         diskFreeBytes: 120, thermal: .nominal)
        }
        _ = try await f.host.telegramCard("/updates npm prettier", showing: ["prettier"])
        await f.host.engine.observeManagerHealth(monitor)
        await f.host.engine.maintainDevelopment()
        _ = try await f.host.telegramCard("/updates npm prettier", showing: ["prettier"])
        #expect(f.alerts.all.first?.contains("low disk space") == true)
        #expect(runner.calls.isEmpty && f.state.automaticMaintenance)
    }

    @Test func interruptedInstallAlertsOnceAndNeverStartsAnotherPackage() async throws {
        let runner = Runner()
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let claim = ManagerUpdateClaim(batch: "interrupted", authority: .autonomous, selection: .npm, item: f.item)
        let clock = f.host.clock
        let monitor = HealthMonitor {
            StudioHealth(sampledAt: clock.now, cpuPercent: 12, memoryPressure: .normal,
                         diskFreeBytes: 120_000_000_000, thermal: .nominal)
        }
        try f.journal.edit(expected: nil, event: "fixture", at: clock.now) { $0.updateClaim = claim }
        await f.host.engine.observeManagerHealth(monitor)
        await f.host.engine.maintainDevelopment()
        #expect(f.alerts.all.count == 1 && f.alerts.all.first?.contains("Inspect") == true)
        #expect(try await f.host.telegramText(.chat("/health")).contains("update on hold"))
        clock.advance(by: 901)
        await f.host.engine.maintainDevelopment()
        await f.host.engine.notifyUpdateHold(claim)
        #expect(f.alerts.all.count == 1 && runner.calls.isEmpty)
    }

    @Test(arguments: [Int32(1), 0])
    func installerFailureOrUnverifiedVersionHoldsWithoutRetry(_ status: Int32) async throws {
        let runner = Runner(response: #"{"dependencies":{"prettier":{"version":"3.1.0"}}}"#, status: status)
        let f = try await Fixture(runner)
        defer { f.cleanup() }
        let claimed = try await f.host.engine.startRoutineUpdate(f.item, revision: f.state.revision)
        let done = try await f.wait()
        #expect(done.updateClaim == claimed.updateClaim)
        #expect(done.recentEvents.first?.contains("failed") == true)
        #expect(await f.supervisor.suggestions(projectPath: nil).items.contains(f.item))
        await #expect(throws: ManagerIssue.uncertainUpdate) {
            try await f.host.engine.startRoutineUpdate(f.item, revision: done.revision)
        }
        #expect(f.notices.all.isEmpty)
        #expect(f.alerts.all.count == 1)
        #expect(runner.calls.count == (status == 0 ? 3 : 2))
    }

    @Test(arguments: [false, true])
    func lostReceiptCannotAnnounceSuccessOrReleaseTheClaim(replaced: Bool) async throws {
        let gate = CheckGate()
        let runner = Runner(holdInstall: gate)
        let f = try await Fixture(runner, authority: .notify, urgentAvailable: false)
        defer { gate.release(); f.cleanup() }
        _ = try await f.host.engine.startRoutineUpdate(f.item, revision: f.state.revision)
        try #require(await eventually { runner.calls.count == 2 })
        if replaced {
            try f.journal.edit(expected: nil, event: "fixture", at: f.host.clock.now) {
                $0.updateClaim = ManagerUpdateClaim(batch: "another", authority: .ask, selection: .npm, item: f.item)
            }
        } else {
            try f.host.breakTable("manager_activity")
        }
        let claimed = try f.journal.read()
        gate.release()
        let state = try await f.wait()
        #expect(state == claimed)
        #expect(f.notices.all.count == 1)
        #expect(f.notices.all.first?.contains("Inspect") == true)
        #expect(f.alerts.all.isEmpty)
    }

    @Test(arguments: [0, 1, 2])
    func duplicateOrEditableInstallationsDoNotAuthorizeAnUpdate(_ variant: Int) async throws {
        let row = #"{"name":"black","version":"25.1.1","latest_version":"25.1.2"}"#
        let link = #"{"name":"Black","version":"25.1.1","latest_version":"25.1.2","editable_project_location":"dev"}"#
        let runner = CheckRunner(["[\(row),\(row)]", "[\(link)]", "[\(link),\(row)]"][variant])
        let item = UpdateRunnerTests.item(kind: .pipUser, subject: "black", facts: "25.1.1->25.1.2",
            action: .runUpdate(command: ["/opt/homebrew/bin/python3"] + PipCheck.upgrade("black", "25.1.2")))
        let result = await UpdateRunnerTests.updates(runner).run(item, recheck: PipCheck(), routine: true,
                                                                  managerPreflight: { nil }) { _ in }
        #expect(result == .refused(UpdateRunner.Refusal.changed))
        #expect(runner.calls.map(\.args) == [PipCheck.arguments])
    }

    @Test func verificationIsBoundedAndUsesOnlyTheDirectInstalledVersion() async throws {
        let pnpm = #"{"typescript":{"current":"5.4.0","latest":"5.6.2"}}"#
        let pip = #"[{"name":"Black","version":"25.1.1","latest_version":"25.1.2"}]"#
        let pyOK = #"[{"name":"BLACK","version":"25.1.2"}]"#
        let pnpmOK = #"[{"dependencies":{"typescript":{"version":"5.6.2"}}}]"#
        let pnpmArgs = ["add", "-g", "--ignore-scripts", "typescript@5.6.2"]
        let pnpmProbe = ["list", "-g", "--depth", "0", "--json", "--no-lockfile-only"]
        let pipArgs = ["-E", "-m", "pip", "install", "--user", "--upgrade", "--only-binary=:all:", "black==25.1.2"]
        let pipProbe = ["-E", "-m", "pip", "list", "--user", "--format=json", "--disable-pip-version-check"]
        let cases: [(any InitiativeCheck, String, [String], [String], [String], String, [String])] = [
            (PnpmCheck(), pnpm, PnpmCheck.arguments, pnpmArgs, pnpmProbe, pnpmOK, ["{}", "[]", "[{},{}]"]),
            (PipCheck(), pip, PipCheck.arguments, pipArgs, pipProbe, pyOK, [
                "{}", "[]", #"[{"name":"BlacK","version":"25.1.2"}]"#,
                #"[{"name":"black","version":"25.1.2"},{"name":"Black","version":"25.0.0"}]"#,
                #"[{"name":"black","version":"25.1.2","editable_project_location":"dev"}]"#,
            ]),
            (NpmCheck(), Self.outdated, NpmCheck.arguments, Self.install, Self.verify, Self.installed, [
                "[]", "{}", "not JSON", String(repeating: " ", count: CheckLimits.outputLimit) + Self.installed,
                #"{"dependencies":{"prettier":{"missing":true,"version":"3.2.0"}}}"#,
                #"{"dependencies":{"prettier":{"name":"other","version":"3.2.0"}}}"#,
            ]),
        ]
        for (check, feed, read, install, list, expected, bad) in cases {
            guard case .facts(let facts, _) = await check.run(CheckRunner(feed), tools: InitiativeFixtures.homebrew)
            else { throw CancellationError() }
            let fact = try #require(facts.first(where: { $0.subject != "eslint" }))
            let item = UpdateRunnerTests.suggestion(fact)
            for reply in [expected] + bad {
                let runner = UpdateScriptRunner(check: .output(status: 0, stdout: Data(feed.utf8)),
                                                update: .output(status: 0, stdout: Data(reply.utf8)))
                let result = await UpdateRunnerTests.updates(runner).run(item, recheck: check, routine: true,
                                                                          managerPreflight: { nil }) { _ in }
                #expect(result == (reply == expected ? .succeeded : .failed(status: UpdateRunner.notFinishedStatus)))
                #expect(runner.calls.map(\.args) == [read, install, list])
                #expect(Set(runner.calls.map(\.executable)).count == 1)
            }
        }
        let runner = CheckRunner("")
        let disallowed = UpdateRunnerTests.item(kind: .brewFormula)
        let result = await UpdateRunnerTests.updates(runner).run(disallowed, recheck: BrewCheck(), routine: true,
                                                                  managerPreflight: { nil }) { _ in }
        #expect(result == .refused(UpdateRunner.Refusal.unsafe))
        #expect(runner.calls.isEmpty)
    }
}

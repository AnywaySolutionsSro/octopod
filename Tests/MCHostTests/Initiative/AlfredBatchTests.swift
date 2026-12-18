import Foundation
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

/// Simulate suspension in the package manager and changes to the persistent
/// claim on either side of the installation. Every command uses a fixture.
@Suite(.timeLimit(.minutes(1))) struct AlfredBatchTests {
    private final class Runner: ProcessRunning, Sendable {
        let entered = Mutex(false)
        let gate = CheckGate()
        let script = UpdateScriptRunner(fixture: "brew-outdated")
        let holdInstall: Bool
        let installer = Mutex<CheckProcessRunner?>(nil)

        init(holdInstall: Bool = false) { self.holdInstall = holdInstall }

        func run(_ executable: URL, _ args: [String], stdin: Data?) async throws -> ProcessResult {
            if holdInstall ? args.first == "upgrade" : args == BrewCheck.arguments {
                entered.withLock { $0 = true }
                await gate.wait()
            }
            if args.first == "upgrade", let installer = installer.withLock({ $0 }) {
                return try await installer.run(executable, args, stdin: stdin)
            }
            return try await script.run(executable, args, stdin: stdin)
        }
    }

    private func withFeed(_ runner: any ProcessRunning,
                          perform: (EngineHarness, SupervisorService, ManagerState, ManagerUpdates, LogCollector) async throws -> Void) async throws {
        let feed = try ServiceHarness()
        defer { feed.cleanup() }
        let fixtures = SuggestionEngineTests()
        try await fixtures.stockFeed(feed)
        let service = fixtures.service(feed, runner: runner)
        let host = try EngineHarness(supervisor: service)
        defer { host.cleanup() }
        let log = LogCollector()
        await host.engine.setManagerNotifier { log.onLog($0) }
        let active = try await host.engine.manage(.enable, revision: ManagerState().revision)
        let batch = try #require(await service.updatePreview(.formulae, only: nil))
        try #require(batch.items.count == 2)
        try await perform(host, service, active, batch, log)
    }

    @Test func pauseDuringRecheckPreventsBothInstallsAndRejectsADuplicateBatch() async throws {
        let runner = Runner()
        defer { runner.gate.release() }
        try await withFeed(runner) { h, service, state, batch, log in
            let engine = h.engine
            _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            try #require(await eventually { runner.entered.withLock { $0 } })
            let journal = ManagerJournal(store: h.store)
            let current = try journal.read()
            #expect(current.updateClaim?.item == batch.items.first)
            await #expect(throws: ManagerIssue.unavailable) {
                try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: current.revision)
            }
            let other = try #require(batch.items.last)
            #expect(await service.runManagedUpdate(other) { nil } == .refused(UpdateRunner.Refusal.busy))
            _ = try await engine.manage(.pause, revision: current.revision)
            runner.gate.release()
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(runner.script.calls.map(\.args) == [BrewCheck.arguments])
            #expect(log.all.last?.contains("skipped, Manager stopped") == true)
            #expect(log.all.last?.contains("Stopped before \(other.subject)") == true)
            let paused = try journal.read()
            #expect(paused.updateClaim == nil && paused.mode == .paused)
            await #expect(throws: ManagerIssue.restricted) {
                try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: paused.revision)
            }
        }
    }

    @Test func aReplacedClaimDuringRecheckStopsBeforeInstallation() async throws {
        let runner = Runner()
        defer { runner.gate.release() }
        try await withFeed(runner) { h, _, state, batch, log in
            let engine = h.engine
            _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            try #require(await eventually { runner.entered.withLock { $0 } })
            let journal = ManagerJournal(store: h.store)
            let current = try journal.read()
            let original = try #require(current.updateClaim)
            let replacement = ManagerUpdateClaim(batch: batch.id, authority: original.authority,
                                                 selection: .formulae, item: original.item)
            let held = try journal.edit(expected: current.revision, event: "Replacement claim", at: h.clock.now) {
                $0.updateClaim = replacement
            }
            runner.gate.release()
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(runner.script.calls.map(\.args) == [BrewCheck.arguments])
            #expect(try journal.read() == held)
            #expect(log.all == ["\(original.item.subject) · skipped, Manager stopped\nCould not record this result. Inspect the package before continuing."])
        }
    }

    @TaskLocal private static var cancelOnFeedRead = false

    @Test func cancellationDuringPreviewDoesNotConsumeTheConfirmation() async throws {
        let feed = try ServiceHarness()
        defer { feed.cleanup() }
        try await SuggestionEngineTests().stockFeed(feed)
        let now = feed.clock.now
        let service = SupervisorService(
            store: feed.store, keys: feed.keys, budget: SupervisorBudgetConfig(billingDay: 1), projects: { [] },
            timeline: { _ in [] }, runner: feed.git, git: .fake, http: feed.http, clock: {
                // The preview reads the feed clock after the engine has suspended.
                if Self.cancelOnFeedRead { withUnsafeCurrentTask { $0?.cancel() } }
                return now
            }, calendar: TestCalendar.utc, log: { _ in })
        let h = try EngineHarness(supervisor: service)
        defer { h.cleanup() }
        let engine = h.engine
        let state = try await engine.manage(.enable, revision: ManagerState().revision)
        let batch = try #require(await service.updatePreview(.formulae, only: nil))
        let request = Task {
            try await Self.$cancelOnFeedRead.withValue(true) {
                try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            }
        }
        await #expect(throws: ManagerIssue.stale) { try await request.value }
        #expect(request.isCancelled)
        try #require(await eventually { await engine.managerBatch == nil })
        #expect(try ManagerJournal(store: h.store).read() == state)
    }

    @Test func shutdownRefusesNewBatches() async throws {
        let runner = UpdateScriptRunner(fixture: "brew-outdated")
        try await withFeed(runner) { h, _, state, batch, log in
            let engine = h.engine
            await engine.shutdownSessions()
            await #expect(throws: ManagerIssue.unavailable) {
                try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            }
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(try ManagerJournal(store: h.store).read() == state)
            #expect(log.all.isEmpty && runner.calls.isEmpty)
        }
    }

    @Test func shutdownAfterAuthorizationPreventsThePendingInstallerLaunch() async throws {
        let runner = Runner(holdInstall: true)
        defer { runner.gate.release() }
        try await withFeed(runner) { h, service, state, batch, log in
            let engine = h.engine
            let launches = LogCollector()
            // Use the same groups as the initiative loop, as UpdateRunner.standard does.
            var process = CheckProcessRunner(directory: h.base, environment: [:], timeout: .seconds(1),
                                             outputLimit: 1024, groups: service.initiativeLoop.groups)
            process.spawn = { spec, _ throws(TransportFailure) in
                launches.onLog(spec.arguments.joined(separator: " "))
                throw .notRunning
            }
            runner.installer.withLock { $0 = process }
            _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            // The final preflight has returned. Only the handoff to the process runner is pending.
            try #require(await eventually { runner.entered.withLock { $0 } })
            let journal = ManagerJournal(store: h.store)
            let first = try #require(batch.items.first)
            #expect(try journal.read().updateClaim?.item == first)
            await engine.shutdownSessions()
            runner.gate.release()
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(launches.all.isEmpty)
            #expect(runner.script.calls.map(\.args) == [BrewCheck.arguments])
            let settled = try journal.read()
            #expect(settled.recentEvents.first == "\(first.subject) · failed (exit \(UpdateRunner.notFinishedStatus))")
            #expect(settled.updateClaim == nil)
            #expect(log.all.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func shutdownRecordsTheCurrentOutcomeWithoutFurtherCommandsOrNotifications(installing: Bool) async throws {
        let runner = Runner(holdInstall: installing)
        defer { runner.gate.release() }
        try await withFeed(runner) { h, _, state, batch, log in
            let engine = h.engine
            _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            try #require(await eventually { runner.entered.withLock { $0 } })
            await engine.shutdownSessions()
            runner.gate.release()
            try #require(await eventually { await engine.managerBatch == nil })
            let first = try #require(batch.items.first)
            let commands = installing ? [BrewCheck.arguments, BrewCheck.upgrade(first.subject)] : [BrewCheck.arguments]
            #expect(runner.script.calls.map(\.args) == commands)
            let settled = try ManagerJournal(store: h.store).read()
            let outcome = installing ? "update command succeeded" : "skipped, Manager stopped"
            #expect(settled.recentEvents.first == "\(first.subject) · \(outcome)")
            #expect(settled.updateClaim == nil)
            #expect(log.all.isEmpty)
        }
    }

    @Test func failedClaimRollsBackBeforeCheckingAnyPackage() async throws {
        let runner = UpdateScriptRunner(fixture: "brew-outdated")
        try await withFeed(runner) { h, _, state, batch, log in
            let engine = h.engine
            try h.store.withDatabase { db in
                try db.execute("""
                    CREATE TRIGGER reject_claim BEFORE INSERT ON manager_activity
                    WHEN NEW.event LIKE 'Checking %'
                    BEGIN SELECT RAISE(FAIL, 'test claim failure'); END
                    """)
            }
            let started = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(try ManagerJournal(store: h.store).read() == started)
            #expect(runner.calls.isEmpty)
            let first = try #require(batch.items.first)
            #expect(log.all == ["Could not save an update receipt. Stopped before \(first.subject)."])
        }
    }

    @Test(arguments: [false, true])
    func failedJournalWriteStopsBeforeLaunchingAnotherPackage(replaced: Bool) async throws {
        let gate = CheckGate()
        defer { gate.release() }
        let runner = UpdateScriptRunner(check: .output(status: 0, stdout: InitiativeFixtures.data("brew-outdated")), gate: gate)
        try await withFeed(runner) { h, service, state, batch, log in
            let engine = h.engine
            _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            try #require(await eventually { runner.calls.count == 2 })
            let journal = ManagerJournal(store: h.store)
            let claimed = try journal.read()
            let claim = try #require(claimed.updateClaim)
            await #expect(throws: ManagerIssue.stale) {
                try await engine.manage(.acknowledgeUpdate(claim.id), revision: claimed.revision)
            }
            if replaced {
                try journal.edit(expected: claimed.revision, event: "Replacement claim", at: h.clock.now) {
                    $0.updateClaim = ManagerUpdateClaim(batch: batch.id, authority: claim.authority,
                                                       selection: .formulae, item: claim.item)
                }
            } else {
                try h.store.withDatabase { db in
                    try db.execute("""
                        CREATE TRIGGER reject_result BEFORE INSERT ON manager_state
                        BEGIN SELECT RAISE(FAIL, 'test write failure'); END
                        """)
                }
            }
            let before = try journal.read()
            gate.release()
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(try journal.read() == before && before.updateClaim?.item == batch.items.first)
            let remaining = try #require(await service.updatePreview(.formulae, only: nil))
            await #expect(throws: ManagerIssue.uncertainUpdate) {
                try await engine.startManagerUpdates(.formulae, only: nil, digest: remaining.id, revision: before.revision)
            }
            #expect(runner.calls.count == 2)
            #expect(log.all == ["\(claim.item.subject) · update command succeeded\n"
                + "Could not record this result. Inspect the package before continuing."])
        }
    }

    @Test func anUnavailableRunnerOrMissingCheckNeverRequestsAuthorization() async throws {
        let feed = try ServiceHarness()
        defer { feed.cleanup() }
        let fixtures = SuggestionEngineTests()
        try await fixtures.stockFeed(feed)
        let item = try #require(await feed.service.updatePreview(.formulae, only: nil)?.items.first)
        let runner = UpdateScriptRunner(fixture: "brew-outdated")
        for service in [feed.service, fixtures.service(feed, runner: runner, checks: [])] {
            let result = await service.runManagedUpdate(item) {
                Issue.record("An unavailable update reached preflight")
                return "blocked"
            }
            #expect(result == .refused(UpdateRunner.Refusal.notRunnable))
            #expect(await service.updating == nil)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func theFirstRecheckCannotAuthorizeANewerVersionOfTheNextItem() async throws {
        let newer = #"{"formulae":[{"name":"ripgrep","installed_versions":["14.1.0"],"current_version":"14.1.2"}],"casks":[]}"#
        let runner = UpdateScriptRunner(check: .output(status: 0, stdout: Data(newer.utf8)))
        try await withFeed(runner) { h, service, state, batch, log in
            let engine = h.engine
            _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(runner.calls.map(\.args) == [BrewCheck.arguments])
            #expect(log.all == [batch.items.map { "\($0.subject) · skipped, " + UpdateRunner.Refusal.changed }.joined(separator: "\n")])
            let latest = try #require(await service.updatePreview(.formulae, only: nil))
            #expect(latest.items.map(\.facts) == ["14.1.0->14.1.2"])
            #expect(try ManagerJournal(store: h.store).read().updateClaim == nil)
            #expect(await service.updating == nil)
        }
    }

    @Test func aFailedPackageIsReportedWithItsOwnExitStatusAndTheFeedStillUpdates() async throws {
        let runner = UpdateScriptRunner(fixture: "brew-outdated", update: .output(status: 8, stdout: Data("failed".utf8)))
        try await withFeed(runner) { h, service, state, batch, log in
            let watcher = OutboxRecorder()
            defer { watcher.stop() }
            _ = await service.handle(.openSuggestions, client: watcher.outbox)
            let engine = h.engine
            _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(log.all.last?.components(separatedBy: "failed (exit 8)").count == 3)
            #expect(try ManagerJournal(store: h.store).read().updateClaim == nil)
            #expect(await eventually { SuggestionEngineTests.progress(watcher.messages).contains(.failed(status: 8)) })
        }
    }

    @Test func pausingDuringTheAppProbePreventsTheCaskInstall() async throws {
        let runner = UpdateScriptRunner(fixture: "brew-outdated", update: .output(status: 1, stdout: Data()))
        try await withFeed(runner) { h, service, state, _, log in
            let engine = h.engine
            let casks = try #require(await service.updatePreview(.casks, only: nil))
            _ = try await engine.startManagerUpdates(.casks, only: nil, digest: casks.id, revision: state.revision,
                                                      appRunning: { _ in
                do {
                    _ = try await engine.manage(.pause, revision: state.revision)
                } catch {
                    Issue.record(error)
                }
                return false
            })
            try #require(await eventually { await engine.managerBatch == nil })
            #expect(runner.calls.map(\.executable) == [SuggestionEngineTests.brew, "/usr/bin/pgrep"])
            #expect(runner.calls.first?.args == BrewCheck.arguments)
            #expect(log.all == ["docker · skipped, Manager stopped"])
            let settled = try ManagerJournal(store: h.store).read()
            #expect(settled.mode == .paused && settled.updateClaim == nil)
        }
    }

    @Test(arguments: [Int32(0), 1])
    func casksCheckTheAppAndDockerEngineAndReportEachOutcome(probeStatus: Int32) async throws {
        let feed = try ServiceHarness()
        defer { feed.cleanup() }
        let json = Data("""
            {"formulae":[],"casks":[
                {"name":"docker","installed_versions":["1"],"current_version":"2"},
                {"name":"mystery","installed_versions":["1"],"current_version":"2"},
                {"name":"signal","installed_versions":["1"],"current_version":"2"}
            ]}
            """.utf8)
        let checks = CheckRunner(stdout: json)
        let result = await BrewCheck().run(checks, tools: InitiativeFixtures.homebrew)
        guard case .facts(let facts, _) = result else { throw CancellationError() }
        try SuggestionStore(store: feed.store).replace(kind: .brewCask, with: facts, now: feed.clock.now)

        // Only a pgrep exit of 1 permits the simulated installer. It too exits 1.
        let runner = UpdateScriptRunner(check: .output(status: 0, stdout: json),
                                        update: .output(status: probeStatus, stdout: Data("denied".utf8)))
        let service = SuggestionEngineTests().service(feed, runner: runner)
        let host = try EngineHarness(supervisor: service)
        defer { host.cleanup() }
        let watcher = OutboxRecorder()
        defer { watcher.stop() }
        _ = await service.handle(.openSuggestions, client: watcher.outbox)
        let engine = host.engine
        let owner = LogCollector(), probes = LogCollector()
        await engine.setManagerNotifier { owner.onLog($0) }
        let active = try await engine.manage(.enable, revision: ManagerState().revision)
        let batch = try #require(await service.updatePreview(.casks, only: nil))
        _ = try await engine.startManagerUpdates(.casks, only: nil, digest: batch.id, revision: active.revision,
                                                  appRunning: { bundle in
            probes.onLog(bundle)
            return bundle == "org.whispersystems.signal-desktop"
        })
        try #require(await eventually { await engine.managerBatch == nil })
        #expect(probes.all == ["com.docker.docker", "org.whispersystems.signal-desktop"])
        let brew = SuggestionEngineTests.brew
        let check = CheckRunner.Call(executable: brew, args: BrewCheck.arguments)
        let probe = CheckRunner.Call(executable: "/usr/bin/pgrep", args: ["-f", "/com[.]docker[.](backend|virtualization|hyperkit)"])
        let install = CheckRunner.Call(executable: brew, args: ["upgrade", "--cask", "docker"])
        #expect(runner.calls == (probeStatus == 1 ? [check, probe, install, check, check] : [check, probe, check, check]))
        let docker = probeStatus == 1
            ? "failed (exit 1). Check the log for local administrator steps."
            : "skipped, Docker may still be running. Check containers and quit Docker Desktop first."
        let rows = ["docker · " + docker, "mystery · skipped, Cannot verify whether this app is open. Use its manual command.",
                    "signal · skipped, Save work and quit signal before updating."]
        #expect(owner.all == [rows.joined(separator: "\n")])
        let settled = try ManagerJournal(store: host.store).read()
        #expect(settled.updateClaim == nil)
        #expect(settled.recentEvents.filter { rows.contains($0) } == Array(rows.reversed()))
        #expect(await watcher.waitFor {
            $0.contains(.updateProgress(id: "brewCask:signal", state: .refused("Save work and quit signal before updating."), logTail: ""))
        })
        if probeStatus == 1 {
            #expect(watcher.messages.contains(.updateProgress(id: "brewCask:docker", state: .failed(status: 1),
                                                             logTail: "$ brew upgrade --cask docker\ndenied")))
        }
        #expect(await service.updatePreview(.casks, only: nil)?.id == batch.id)
    }

    @Test func exactUserPhrasesAndUnexpectedActions() {
        #expect(UpdateSelection.request("please update my global npm packages") == .npm)
        #expect(UpdateSelection.request("Upgrade pnpm packages") == .pnpm)
        #expect(UpdateSelection.request("Update pip user packages") == .pip)
        let item = Suggestion(id: "npmGlobal:a", kind: .npmGlobal, subject: "a", projectPath: nil,
                              title: "a", detail: "", urgency: .soon, facts: "1->2",
                              action: .openSoftwareUpdate, firstSeen: Date())
        #expect(ManagerUpdates(.npm, from: [item]) == nil)
    }
}

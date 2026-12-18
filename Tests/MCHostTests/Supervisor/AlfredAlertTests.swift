import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(2))) struct AlfredAlertTests {
    private struct Fixture {
        let feed: ServiceHarness
        let host: EngineHarness
        let monitor: HealthMonitor
        let claim: ManagerUpdateClaim
        let journal: ManagerJournal

        init(hold: Bool = true, pressure: MemoryPressure = .critical) async throws {
            feed = try ServiceHarness()
            let alerts = SuggestionStore(store: feed.store)
            let system = SuggestionFact(kind: .macOSUpdate, subject: "system", projectPath: nil,
                title: "System update", detail: "", urgency: .soon, facts: "build-1", action: .openSoftwareUpdate)
            try alerts.replace(kind: .macOSUpdate, with: [system], now: feed.clock.now)
            host = try EngineHarness(supervisor: SuggestionEngineTests().service(feed, runner: NoProcessRunner()))
            let clock = host.clock
            monitor = HealthMonitor {
                StudioHealth(sampledAt: clock.now, cpuPercent: 12, memoryPressure: pressure,
                             diskFreeBytes: 120_000_000_000, diskTotalBytes: 300_000_000_000, thermal: .nominal)
            }
            await host.engine.observeManagerHealth(monitor)
            let item = UpdateRunnerTests.item(kind: .npmGlobal, subject: "prettier", facts: "3.1.0->3.2.0")
            claim = ManagerUpdateClaim(batch: "interrupted", authority: .autonomous, selection: .npm, item: item)
            journal = ManagerJournal(store: host.store)
            try journal.edit(expected: nil, event: "fixture", at: clock.now) {
                $0.mode = .active
                $0.updateClaim = hold ? claim : nil
                $0.rules["updates"] = .autonomous
                $0.routineUpdates = true
            }
        }

        func cleanup() {
            host.cleanup()
            feed.cleanup()
        }
    }

    enum Failure: CaseIterable { case unpaired, unwritable }

    @Test(arguments: Failure.allCases)
    func onlyPersistedAlertsStartTheSevenDayWindow(_ failure: Failure) async throws {
        let f = try await Fixture()
        defer { f.cleanup() }
        let engine = f.host.engine
        let clock = f.host.clock
        let folder = f.host.base.appendingPathComponent("alerts")
        let offline = f.host.base.appendingPathComponent("offline")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("telegram.json")
        let keys = RecordingKeychain()
        let bridge = TelegramBridge(directory: folder, studio: "Studio", keychain: keys,
            send: { _ in Issue.record("Unexpected transport request"); throw TelegramError.invalid },
            clock: { clock.now }, automatic: false, emergency: { _ in .off }, handle: { _, _ in .text("unused") })
        let empty = TelegramJournal(owner: .init(revision: UUID(), bot: 10, user: 20, chat: 30, since: clock.now), offset: 1)
        func outbox() throws -> [TelegramJournal.Delivery] {
            try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file)).outbox
        }
        await engine.setManagerTelegram(bridge)
        if failure == .unwritable { try empty.write(to: file) }
        await bridge.start()
        if failure == .unwritable { try FileManager.default.moveItem(at: folder, to: offline) }
        await engine.maintainDevelopment()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(await engine.latestManagerHealth?.decisions == ["System update · build-1"])
        switch failure {
        case .unpaired:
            try empty.write(to: file)
            await bridge.start()
        case .unwritable:
            try FileManager.default.moveItem(at: offline, to: folder)
        }
        clock.advance(by: 899)
        await engine.maintainDevelopment()
        #expect(try outbox().isEmpty)
        clock.advance(by: 1)
        await engine.maintainDevelopment()
        let queued = try outbox()
        #expect(queued.map(\.routine) == [false, false, true])
        #expect(queued.map(\.expires) == [900, 900, 86400].map { clock.now.addingTimeInterval($0) })
        #expect(queued.first?.text.contains("Inspect") == true)
        #expect(queued.contains { $0.text.contains("memory pressure critical") })
        #expect(queued.last?.text.contains("System update · build-1") == true)

        // Simulate a drained outbox and a restart so the Telegram text filter
        // cannot hide a missed receipt.
        await bridge.stop()
        try empty.write(to: file)
        await bridge.start()
        clock.advance(by: 7 * 86400 - 900)
        await engine.maintainDevelopment()
        #expect(try outbox().isEmpty)
        clock.advance(by: 900)
        await engine.maintainDevelopment()
        #expect(try outbox().map(\.text) == queued.map(\.text))
        await engine.managerNotifier?("Routine")
        await engine.managerUrgent?("Decision")
        #expect(try outbox().suffix(2).map(\.routine) == [true, false])
        #expect(try outbox().suffix(2).map(\.text) == ["Routine", "Decision"])
        #expect(keys.calls.isEmpty)
        #expect(try f.journal.read().updateClaim == f.claim)
    }

    @Test(arguments: [true, false])
    func cancellingDuringAnUrgentNoticeLeavesLaterAlertsForTheNextCheck(hold: Bool) async throws {
        let f = try await Fixture(hold: hold)
        defer { f.cleanup() }
        let engine = f.host.engine
        let first = LogCollector()
        await engine.setManagerNotifier { first.onLog($0) }
        await engine.setManagerUrgent { text in
            first.onLog(text)
            withUnsafeCurrentTask { $0?.cancel() }
        }
        await Task { await engine.maintainDevelopment() }.value
        #expect(first.all.count == 1)
        #expect(first.all.first?.hasPrefix(hold ? "Inspect" : "Health needs attention") == true)
        let next = LogCollector()
        await engine.setManagerNotifier { next.onLog($0) }
        await engine.setManagerUrgent { next.onLog($0) }
        f.host.clock.advance(by: 900)
        await engine.maintainDevelopment()
        #expect(next.all.count == (hold ? 2 : 1))
        #expect(next.all.last?.contains("System update") == true)
    }

    @Test(arguments: [-61.0, 1.0])
    func invalidSampleTimeDoesNotConsumeTheIntervalOrAlert(offset: Double) async throws {
        let f = try await Fixture()
        defer { f.cleanup() }
        let engine = f.host.engine
        let when = f.host.clock.now.addingTimeInterval(offset)
        let invalid = HealthMonitor { StudioHealth(sampledAt: when, memoryPressure: .critical) }
        let notices = LogCollector()
        await engine.setManagerNotifier { notices.onLog($0) }
        await engine.observeManagerHealth(invalid)
        await engine.maintainDevelopment()
        #expect(notices.all.isEmpty)
        #expect(await engine.latestManagerHealth == nil)
        await engine.observeManagerHealth(f.monitor)
        await engine.maintainDevelopment()
        #expect(notices.all.count == 3)
    }

    @Test func noNotifierLeavesOnlyCurrentProblemsForTheNextSweep() async throws {
        let f = try await Fixture()
        defer { f.cleanup() }
        let engine = f.host.engine
        await engine.maintainDevelopment()
        #expect(await engine.latestManagerHealth?.decisions.count == 1)
        let feed = SuggestionStore(store: f.feed.store)
        let now = f.feed.clock.now
        let items = ["one", "two"].map { name in
            SuggestionFact(kind: .macOSUpdate, subject: name, projectPath: nil,
                title: "Private /Users/example/\(name)", detail: "", urgency: .soon, facts: name, action: .openSoftwareUpdate)
        }
        try feed.replace(kind: .macOSUpdate, with: items, now: now)
        let warnings = [SuggestionFact(kind: .environment, subject: "setup", projectPath: nil, title: "Missing",
            detail: "", urgency: .soon, facts: "blocked", action: .none),
            InitiativeFacts.environment("hook", projectPath: f.feed.path)]
        try feed.replace(kind: .environment, with: warnings, now: now)
        try feed.replace(kind: .brewFormula, with: (1...SuggestionStore.maxShown).map { InitiativeFacts.formula("tool-\($0)") }, now: now)
        let notices = LogCollector()
        await engine.setManagerNotifier { notices.onLog($0) }
        f.host.clock.advance(by: 900)
        await engine.maintainDevelopment()
        let health = try #require(await engine.latestManagerHealth)
        #expect(health.host.contains("visible suggestions only · checks incomplete"))
        #expect(health.host.contains("1 setup warnings"))
        #expect(notices.all.count == 3)
        #expect(notices.all.last == "Updates for your review\nCheck macOSUpdate in Suggestions\n/health · /suggestions")
        #expect(!notices.all.joined().contains("/Users/"))
    }

    @Test(arguments: [true, false])
    func pauseOrAnAlreadyReservedVersionPreventsTheRoutineUpdate(pause: Bool) async throws {
        let f = try await Fixture(hold: false, pressure: .normal)
        defer { f.cleanup() }
        let item = SuggestionFact(kind: .npmGlobal, subject: "prettier", projectPath: nil, title: "prettier", detail: "",
            urgency: .soon, facts: "3.1.0->3.2.0", action: .runUpdate(command: ["/opt/homebrew/bin/npm", "install", "-g", "prettier@3.2.0"]))
        try SuggestionStore(store: f.feed.store).replace(kind: .npmGlobal, with: [item], now: f.feed.clock.now)
        let engine = f.host.engine
        let before = try f.journal.read()
        let receipts = MaintenanceReceipts(store: f.host.store)
        let key = "routine \(item.id) \(item.facts)"
        if !pause { #expect(try receipts.unseen([key], at: f.host.clock.now) == [key]) }
        await engine.setManagerNotifier { [weak engine] text in
            #expect(text.contains("System update"))
            if pause { _ = try? await engine?.manage(.pause, revision: before.revision) }
        }
        await engine.maintainDevelopment()
        let state = try f.journal.read()
        #expect(state.mode == (pause ? .paused : .active))
        #expect(state.updateClaim == nil)
        #expect(await engine.managerBatch == nil)
        #expect(try receipts.unseen([key], at: f.host.clock.now, recording: false) == (pause ? [key] : []))
    }

    @Test func excludedOrUncheckedProjectsDoNotLookHealthy() async throws {
        let f = try await Fixture(hold: false, pressure: .normal)
        let tree = try SourceTree()
        defer { f.cleanup(); tree.cleanup() }
        try tree.folder("work/project/.git/objects")
        try tree.file("work/project/.git/HEAD")
        let engine = f.host.engine
        await engine.useProjectHome(tree.path)
        let scanner = InventoryScanner(home: tree.path)
        var inventory = scanner.scan(roots: [tree.path + "/work"], previous: .init())
        let item = try #require(inventory.resources.first)
        try scanner.apply(.admit(item.id, provider: false), to: &inventory)
        try f.journal.edit(expected: nil, event: "Admitted", at: f.host.clock.now) { $0.inventory = inventory }
        try f.host.store.withDatabase { try $0.execute("ALTER TABLE sessions RENAME TO missing_sessions") }
        await engine.maintainDevelopment()
        let unchecked = try #require(await engine.latestManagerHealth?.projects.first)
        #expect(!unchecked.checked && unchecked.issues == ["Session check unavailable"])
        var parent = StudioResource(path: tree.path + "/work", identity: "fixture", evidence: [],
                                    repository: true, lastSeen: f.host.clock.now)
        parent.status = .excluded
        try f.journal.edit(expected: nil, event: "Excluded", at: f.host.clock.now) { $0.inventory?.resources.append(parent) }
        f.host.clock.advance(by: 900)
        await engine.maintainDevelopment()
        let skipped = try #require(await engine.latestManagerHealth)
        #expect(skipped.host.contains("project checks incomplete") && skipped.projects.isEmpty)
    }

    @Test func aRunningInstallerIsNotAnInterruptedUpdate() async throws {
        let gate = CheckGate()
        let output = InitiativeFixtures.data("brew-outdated")
        let runner = UpdateScriptRunner(check: .output(status: 0, stdout: output), gate: gate)
        let feed = try ServiceHarness()
        defer { feed.cleanup() }
        let suggestions = SuggestionEngineTests()
        try await suggestions.stockFeed(feed)
        let service = suggestions.service(feed, runner: runner)
        let host = try EngineHarness(supervisor: service)
        defer { gate.release(); host.cleanup() }
        let engine = host.engine
        let state = try await engine.manage(.enable, revision: ManagerState().revision)
        let batch = try #require(await service.updatePreview(.formulae, only: nil))
        let notices = LogCollector()
        await engine.setManagerUrgent { notices.onLog($0) }
        let when = host.clock.now
        let monitor = HealthMonitor { StudioHealth(sampledAt: when) }
        await engine.observeManagerHealth(monitor)
        _ = try await engine.startManagerUpdates(.formulae, only: nil, digest: batch.id, revision: state.revision)
        try #require(await eventually { runner.calls.count >= 2 })
        #expect(try ManagerJournal(store: host.store).read().updateClaim != nil)
        await engine.maintainDevelopment()
        let report = try #require(await engine.latestManagerHealth)
        #expect(!report.host.contains(where: { $0.contains("update on hold") }))
        #expect(notices.all.isEmpty)
        gate.release()
        try #require(await eventually { await engine.managerBatch == nil })
    }
}

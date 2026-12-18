import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// One local store for the service and its host. The fixture clock, provider
/// and delivery callbacks are the only sources of time and external input.
@Suite(.timeLimit(.minutes(1))) struct AlfredDayTests {
    @Test func aTelegramProjectQuestionHasOneScopeForOneTurnOnly() async throws {
        let service = try ServiceHarness()
        defer { service.cleanup() }
        let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
        defer { host.cleanup() }
        let home = service.home
        let manager = FileManager.default
        await host.engine.useProjectHome(home.path)
        var state = try await host.engine.manage(.enable, revision: ManagerState().revision)
        for name in ["gallery", "private-ledger"] {
            let project = home.appendingPathComponent("code/" + name)
            try manager.createDirectory(at: project.appendingPathComponent(".git/objects"), withIntermediateDirectories: true)
            try Data().write(to: project.appendingPathComponent(".git/HEAD"))
            state = try await host.engine.manage(.inventory(.scanFolder(project.path)), revision: state.revision)
            let item = try #require(state.inventory?.resources.first { $0.path == project.path })
            state = try await host.engine.manage(.inventory(.admit(item.id, provider: true)), revision: state.revision)
            let note = "Agreement · Archive the " + name + " report"
            state = try await host.engine.manage(.rememberFor(item.id, note), revision: state.revision)
        }
        let notes = LogCollector()
        await host.engine.setManagerNotifier { notes.onLog($0) }
        service.http.enqueue(.reply(Responses.text("Archive the gallery report.")))
        try await host.telegramDeferred("/askproject gallery Which report did we agree to archive?")
        await service.service.waitForRuns()
        let query = try #require(service.http.requests.first)
        #expect(query.text.contains("Archive the gallery report"))
        #expect(!query.text.contains("private-ledger") && !query.text.contains(home.path))
        try #require(await eventually { notes.all.first?.contains("gallery report") == true })
        #expect(notes.all.count == 1)
        service.http.enqueue(.reply(Responses.text("Which project?")))
        try await host.telegramDeferred("Which report should I archive?")
        await service.service.waitForRuns()
        #expect(service.http.requests.count == 2)
        let plain = try #require(service.http.requests.last)
        #expect(!plain.text.contains("gallery report") && !plain.text.contains("private-ledger report"))
        #expect(!plain.text.contains("Which report did we agree"))
        var old = try #require(state.inventory?.resources.first { $0.path.hasSuffix("/gallery") })
        old.providerSince = .distantPast
        let stale = try ManagerMemory.prompt(store: service.store, question: "archive", now: service.clock.now,
                                             fence: UntrustedFence(), project: old.path, home: home.path, admission: old)
        #expect(stale == nil)
        #expect(host.runner.calls.isEmpty)
    }

    @Test func aWeekOfBriefingsIncludesOnlyFreshLocalReadingsAndNeverRepeatsASlot() async throws {
        let service = try ServiceHarness(keys: FakeKeys(nil))
        defer { service.cleanup() }
        let notices = LogCollector()
        let log = LogCollector()
        let journal = ManagerJournal(store: service.store)
        let first = TestCalendar.date(2026, 12, 14, 8, 1)
        try journal.edit(expected: nil, event: "fixture", at: first) {
            $0.mode = .active
            $0.jobs = [ManagerAssignment(project: "/fixture/confidential", objective: "sensitive title", agent: .codex)]
        }
        let clock = service.clock
        // Restart the host each morning with the same journal.
        for day in 0..<7 {
            let morning = first.addingTimeInterval(Double(day) * 86400)
            let h = try EngineHarness(log: log.onLog, supervisor: service.service, sharedStore: service.store)
            defer { h.cleanup() }
            clock.advance(by: morning.timeIntervalSince(clock.now))
            h.clock.advance(by: morning.timeIntervalSince(h.clock.now))
            await h.engine.setManagerNotifier { notices.onLog($0) }
            let monitor = HealthMonitor {
                StudioHealth(sampledAt: clock.now, cpuPercent: 8, memoryPressure: .normal,
                             diskFreeBytes: 120_000_000_000, thermal: .nominal)
            }
            await h.engine.observeManagerHealth(monitor)
            await h.engine.maintainDevelopment()
            for hour in [0, 12] {
                if hour == 12 {
                    clock.advance(by: 43200)
                    h.clock.advance(by: 43200)
                }
                await h.engine.managerBriefing()
                await h.engine.managerBriefing()
                let message = try #require(notices.all.last)
                #expect(message.hasPrefix(hour == 0 ? "Morning briefing" : "Evening briefing"))
                #expect(message.contains("Studio · No resource warnings") == (hour == 0))
                #expect(!message.contains("sensitive") && !message.contains("/fixture"))
                #expect(message.contains("1 queued"))
            }
            #expect(notices.all.count == 2 * (day + 1))
            #expect(h.runner.calls.isEmpty)
        }
        #expect(notices.all.count { $0.contains("Last seven days") } == 1)
        #expect(service.http.requests.isEmpty)
        #expect(!log.all.contains { $0.contains("could not read briefing") })
    }

    private func enableWithWarning(_ h: EngineHarness, service: ServiceHarness, at now: Date) throws {
        service.clock.advance(by: now.timeIntervalSince(service.clock.now))
        h.clock.advance(by: now.timeIntervalSince(h.clock.now))
        try ManagerJournal(store: h.store).edit(expected: nil, event: "fixture", at: now) { $0.mode = .active }
        let ledger = SupervisorStore(store: h.store)
        let run = SupervisorStore.Run(id: UUID(), projectPath: "/sample", kind: .chat,
                                      origin: .onDemand, startedAt: now.addingTimeInterval(-3600))
        try ledger.begin(run)
        try ledger.settle(run.id, reserved: 0, charged: 161, usage: SupervisorUsage())
    }

    @Test(arguments: [false, true])
    func aMorningBriefingAndBudgetWarningCanSurviveLatePairing(dismiss: Bool) async throws {
        let service = try ServiceHarness()
        defer { service.cleanup() }
        let now = TestCalendar.date(2026, 12, 14, 8, 10)
        let h = try EngineHarness(supervisor: service.service, sharedStore: service.store)
        defer { h.cleanup() }
        let clock = h.clock
        try enableWithWarning(h, service: service, at: now)
        let bridge = TelegramBridge(directory: h.base, studio: "Studio", keychain: RecordingKeychain(),
            send: { _ in Issue.record("Unexpected transport request"); throw TelegramError.invalid },
            clock: { clock.now }, automatic: false, emergency: { _ in .off }, handle: { _, _ in .text("unused") })
        await h.engine.setManagerTelegram(bridge)
        await bridge.start()
        await h.engine.managerBriefing()
        let local = try SuggestionStore(store: h.store).visible(now: now, projectPath: nil).items
        #expect(local.map(\.title) == ["Morning briefing"])
        if dismiss {
            let card = try #require(local.first)
            #expect(await service.service.handle(.dismissSuggestion(id: card.id), client: nil).isEmpty)
            #expect(try SuggestionStore(store: h.store).visible(now: now, projectPath: nil).items.isEmpty)
        }
        let file = h.base.appendingPathComponent("telegram.json")
        let owner = TelegramJournal.Owner(revision: UUID(), bot: 10, user: 20, chat: 30, since: now)
        try TelegramJournal(owner: owner, offset: 1).write(to: file)
        await bridge.start()
        service.clock.advance(by: 60)
        clock.advance(by: 60)
        await h.engine.managerBriefing()
        await h.engine.managerBriefing()
        let deliveries = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file)).outbox
        #expect(deliveries.first?.text.hasPrefix("Alfred’s budget") == true)
        if dismiss {
            #expect(deliveries.count == 1 && deliveries.allSatisfy(\.routine))
            service.clock.advance(by: 12 * 3600)
            clock.advance(by: 12 * 3600)
            await h.engine.managerBriefing()
            let evening = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file)).outbox
            #expect(evening.count == 2 && evening.last?.text.hasPrefix("Evening briefing") == true)
        } else {
            #expect(deliveries.count == 2 && deliveries.allSatisfy(\.routine))
            #expect(deliveries.last?.text.hasPrefix("Morning briefing") == true)
        }
        #expect(service.http.requests.isEmpty && h.runner.calls.isEmpty)
    }

    enum Change: CaseIterable { case dismiss, snooze, mute, pause, cancel, expiry, shutdown }

    @Test(arguments: Change.allCases)
    func anOwnerChangeDuringTheBudgetHandoffStopsTheFollowingBriefing(_ change: Change) async throws {
        let service = try ServiceHarness()
        defer { service.cleanup() }
        let h = try EngineHarness(supervisor: service.service, sharedStore: service.store)
        let gate = CheckGate()
        defer { gate.release(); h.cleanup() }
        let now = TestCalendar.date(2026, 12, 15, 8, 10)
        try enableWithWarning(h, service: service, at: now)
        let notices = LogCollector()
        let engine = h.engine
        await engine.setManagerNotifier { text in
            notices.onLog(text)
            if notices.all.count == 1 { await gate.wait() }
        }
        let task = Task { await engine.managerBriefing() }
        try #require(await eventually { notices.all.first?.hasPrefix("Alfred’s budget") == true })
        await engine.managerBriefing()
        #expect(notices.all.count == 1)
        let card = try #require(try SuggestionStore(store: h.store).visible(now: now, projectPath: nil).items.first)
        let journal = ManagerJournal(store: h.store)
        switch change {
        case .dismiss:
            #expect(await service.service.handle(.dismissSuggestion(id: card.id), client: nil).isEmpty)
        case .snooze:
            #expect(await service.service.handle(.snoozeSuggestion(id: card.id, days: 1), client: nil).isEmpty)
        case .mute:
            let mute = ClientMessage.muteSuggestions(kind: .briefing, subject: "weekly", muted: true)
            #expect(await service.service.handle(mute, client: nil).isEmpty)
        case .pause:
            _ = try await engine.manage(.pause, revision: journal.read().revision)
        case .cancel:
            task.cancel()
        case .expiry:
            service.clock.advance(by: 7200)
            h.clock.advance(by: 7200)
        case .shutdown:
            await engine.shutdownSessions()
        }
        gate.release()
        await task.value
        #expect(notices.all.count == 1)
        if change == .pause { _ = try await engine.manage(.resume, revision: journal.read().revision) }
        await engine.managerBriefing()
        if change == .pause || change == .cancel {
            #expect(notices.all.count == 2 && notices.all.last?.hasPrefix("Morning briefing") == true)
        } else {
            #expect(notices.all.count == 1)
        }
        #expect(service.http.requests.isEmpty && h.runner.calls.isEmpty)
    }

    @Test func aLocalOnlyHostPublishesItsCardOnce() async throws {
        let service = try ServiceHarness()
        defer { service.cleanup() }
        let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
        defer { host.cleanup() }
        let now = TestCalendar.date(2026, 12, 15, 8, 10)
        try enableWithWarning(host, service: service, at: now)
        let engine = host.engine
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await engine.managerBriefing()
        }.value
        #expect(try SuggestionStore(store: host.store).visible(now: now, projectPath: nil).items.isEmpty)
        await host.engine.managerBriefing()
        #expect(try await service.service.managerNotices().isEmpty)
        #expect(try SuggestionStore(store: host.store).visible(now: now, projectPath: nil).items.map(\.title) == ["Morning briefing"])
    }

    @Test func forecastsWaitForOneDayAndKeepUnknownLedgerKindsPrivate() async throws {
        let service = try ServiceHarness()
        defer { service.cleanup() }
        let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
        defer { host.cleanup() }
        let now = TestCalendar.date(2026, 12, 1, 8, 10)
        try enableWithWarning(host, service: service, at: now)
        // Simulate reopening a ledger from a version that knew another run kind.
        try host.store.withDatabase { try $0.execute("UPDATE supervisor_runs SET kind = 'retired-kind'") }
        let notices = LogCollector()
        await host.engine.setManagerNotifier { notices.onLog($0) }
        let monitor = HealthMonitor { StudioHealth(sampledAt: now, memoryPressure: .warning) }
        defer { withExtendedLifetime(monitor) {} }
        await host.engine.observeManagerHealth(monitor)
        await host.engine.maintainDevelopment()
        await host.engine.managerBriefing()
        #expect(notices.all.count == 2)
        let budget = try #require(notices.all.first)
        #expect(budget.hasPrefix("Alfred’s budget") && !budget.contains("memory pressure"))
        let first = try #require(notices.all.last)
        #expect(first.contains("memory pressure") && !first.contains("projected this period"))
        service.clock.advance(by: 86400)
        host.clock.advance(by: 86400)
        await host.engine.managerBriefing()
        let second = try #require(notices.all.last)
        #expect(second.contains("Other · ") && second.contains("projected this period"))
        #expect(!notices.all.joined().contains("retired-kind"))
        #expect(service.http.requests.isEmpty && host.runner.calls.isEmpty)
    }

    @Test func databaseFailureDoesNotSendInventedFactsAndTheNextTickRecovers() async throws {
        let service = try ServiceHarness(keys: FakeKeys(nil))
        defer { service.cleanup() }
        let log = LogCollector()
        let notices = LogCollector()
        let now = TestCalendar.date(2026, 12, 15, 8, 5)
        service.clock.advance(by: now.timeIntervalSince(service.clock.now))
        let h = try EngineHarness(log: log.onLog, supervisor: service.service, sharedStore: service.store)
        defer { h.cleanup() }
        h.clock.advance(by: now.timeIntervalSince(h.clock.now))
        await h.engine.setManagerNotifier { notices.onLog($0) }
        let journal = ManagerJournal(store: h.store)
        await h.engine.managerBriefing()
        try journal.edit(expected: nil, event: "fixture", at: now) { $0.mode = .active }
        try h.store.withDatabase { db in try db.execute("CREATE TABLE manager_notices (unavailable INTEGER)") }
        await h.engine.managerBriefing()
        #expect(log.all.contains("manager: could not read briefing facts") && notices.all.isEmpty)
        try h.store.withDatabase { db in try db.execute("DROP TABLE manager_notices") }
        await h.engine.managerBriefing()
        #expect(notices.all.count == 1 && notices.all.first?.hasPrefix("Morning briefing") == true)
        #expect(service.http.requests.isEmpty && h.runner.calls.isEmpty)
    }

    @Test func aCriticalProjectIssueReportsOnlyItsIdentifierAndRevocationClearsTheCache() async throws {
        try await withHarness { h in
            try h.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: h.projectPath + "/.git/HEAD"))
            let admitted = try await h.admitManagerFixture()
            let project = try #require(admitted.inventory?.resources.first)
            let journal = ManagerJournal(store: h.store)
            let state = try journal.edit(expected: admitted.revision, event: "fixture", at: h.clock.now) {
                $0.mode = .active
                var job = ManagerAssignment(project: h.projectPath, objective: "sensitive title", agent: .claude)
                job.phase = .blocked
                $0.jobs = [job]
            }
            let alerts = LogCollector()
            let monitor = HealthMonitor {
                StudioHealth(sampledAt: h.clock.now, cpuPercent: 6, memoryPressure: .normal,
                             diskFreeBytes: 120_000_000_000, thermal: .nominal)
            }
            await h.engine.observeManagerHealth(monitor)
            await h.engine.setManagerUrgent { alerts.onLog($0) }
            await h.engine.maintainDevelopment()
            let summary = try await h.telegramText(.chat("/health"))
            let incident = try #require(alerts.all.first)
            for message in [incident, summary] {
                #expect(message.contains(project.id.uuidString.prefix(8)))
                #expect(message.contains("Blocked assignments · 1"))
                #expect(!message.contains("sensitive") && !message.contains(h.projectPath))
            }
            h.clock.advance(by: 901)
            await h.engine.maintainDevelopment()
            #expect(alerts.all.count == 1)
            _ = try await h.engine.manage(.inventory(.exclude(project.id)), revision: state.revision)
            #expect(try await h.telegramText(.chat("/health")).contains("Waiting for Alfred"))
        }
    }
}

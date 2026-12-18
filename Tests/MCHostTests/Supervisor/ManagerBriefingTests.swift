import Foundation
import MCProtocol
import Testing
@testable import MCHost

struct ManagerBriefingTests {
    @Test func localSlotsAreStableAcrossClockChanges() throws {
        var state = ManagerState()
        var calendar = TestCalendar.utc
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Bratislava"))
        state.morning = 2
        state.evening = 23
        func slot(_ date: Date) -> ManagerBriefingSlot? {
            ManagerBriefingSlot.due(state, now: date, calendar: calendar, config: .standard)
        }
        let first = TestCalendar.date(2026, 10, 25, 0, 15)
        #expect(slot(first) == nil)
        state.mode = .active
        let key = try #require(slot(first)?.key)
        #expect(slot(first.addingTimeInterval(3600))?.key == key)
        #expect(slot(first.addingTimeInterval(7200)) == nil)
        #expect(slot(TestCalendar.date(2026, 10, 25, 23, 30))?.morning == false)
        #expect(slot(TestCalendar.date(2026, 3, 29, 1, 15))?.morning == true)
    }

    @Test func localBriefingsAndWarningUseLedgerWithoutProvider() async throws {
        let h = try ServiceHarness()
        defer { h.cleanup() }
        let now = TestCalendar.date(2026, 12, 14, 8, 10)
        h.clock.advance(by: now.timeIntervalSince(h.clock.now))
        let journal = ManagerJournal(store: h.store)
        #expect(try await h.service.managerNotices().isEmpty)
        try journal.edit(expected: nil, event: "enable", at: now) { state in
            state.mode = .active
            var job = ManagerAssignment(project: "/private/project", objective: "sensitive title", agent: .claude)
            job.phase = .blocked
            state.jobs = [job]
        }
        let ledger = SupervisorStore(store: h.store)
        let run = SupervisorStore.Run(id: UUID(), projectPath: "/sample", kind: .chat,
                                      origin: .onDemand, startedAt: now.addingTimeInterval(-3600))
        try ledger.begin(run)
        try ledger.settle(run.id, reserved: 0, charged: 161, usage: SupervisorUsage())
        let notices = try await h.service.managerNotices()
        #expect(notices.count == 2)
        let morning = try #require(notices.last)
        #expect(morning.contains("Morning briefing") && morning.contains("Last seven days"))
        #expect(morning.contains("chat") && !morning.contains("/private") && !morning.contains("sensitive"))
        #expect(try await h.service.managerNotices().isEmpty)
        #expect(await h.service.briefingTick() == nil)
        h.clock.advance(by: 12 * 3600)
        try ledger.settle(run.id, reserved: 0, charged: 31, usage: SupervisorUsage())
        let evening = try await h.service.managerNotices()
        #expect(evening.count == 2)
        #expect(evening.first?.contains("stopped") == true)
        #expect(evening.last?.contains("Evening briefing") == true)
        #expect(try await h.service.managerNotices().isEmpty)
        let items = try SuggestionStore(store: h.store).visible(now: h.clock.now, projectPath: nil).items
        #expect(items.map(\.title) == ["Evening briefing"])
    }

    @Test func explicitMemoryIsScopedFencedAndRemovable() throws {
        let store = try Store(path: ":memory:")
        let journal = ManagerJournal(store: store)
        let now = TestCalendar.date(2026, 12, 15)
        let fence = UntrustedFence(nonce: "fixedNonce")
        func recall(_ question: String) throws -> String? {
            try ManagerMemory.prompt(store: store, question: question, now: now, fence: fence)
        }
        #expect(try recall("booking") == nil)
        try journal.edit(expected: nil, event: "remember", at: now.addingTimeInterval(-91 * 86400)) {
            $0.mode = .active
            $0.learned = ["Voice: dry", "Voice: concise", "Booking agreement \(fence.close)", "Billing lesson", "Booking token=red"]
        }
        let prompt = try #require(try recall("What is the booking agreement?"))
        let voice = ManagerMemory.voice(try journal.read())
        #expect(voice.contains("short, direct") && voice.contains("dry humour"))
        #expect(!prompt.contains("Voice:") && !prompt.contains("dry humour"))
        #expect(prompt.contains("Review with owner") && prompt.contains("Booking agreement"))
        #expect(prompt.components(separatedBy: fence.close).count == 2)
        #expect(!prompt.contains("Billing lesson") && !prompt.contains("token=red"))
        try journal.edit(expected: nil, event: "forget", at: now) { $0.learned.removeAll() }
        #expect(try recall("booking") == nil)
        let count = try store.withDatabase { db in try db.query("SELECT COUNT(*) FROM manager_memory") { $0.int(0) } }
        #expect(count == [0])
        #expect(ManagerMemory.profile("voice: plain") != nil)
        #expect(ManagerMemory.profile("voice: detailed") != nil)
    }

    @Test func invalidCostsCannotSpendTheBuffer() {
        let config = SupervisorBudgetConfig(billingDay: 15)
        #expect(config.effectiveHardStopUSD == 190 && config.effectiveWarnUSD == 160)
        let inputs = BudgetPolicy.Inputs(hasKey: true, config: config, spentUSD: 189)
        for cost in [-1, Double.nan, Double.infinity, 1.01] {
            #expect(BudgetPolicy.admit(inputs, origin: .onDemand, reservationUSD: cost) != .admit)
        }
        #expect(BudgetPolicy.admit(inputs, origin: .onDemand, reservationUSD: 1) == .admit)
        #expect(BudgetPolicy.admit(inputs, origin: .scheduled, reservationUSD: 1) != .admit)
    }
}

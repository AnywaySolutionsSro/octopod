import Foundation
import MCProtocol

extension HostEngine {
    func managerBriefing() async {
        guard maintenanceAllowed, let supervisor, let state = try? managerJournal.read(), state.mode == .active else { return }
        do {
            _ = try await supervisor.managerNotices { notice in
                await self.deliverManagerBriefing(notice)
            }
        } catch {
            log("manager: could not read briefing facts")
        }
    }

    private func deliverManagerBriefing(_ notice: String) async -> Bool {
        guard maintenanceAllowed, (try? managerJournal.read())?.mode == .active else { return false }
        // A local-only host has no remote delivery to wait for.
        guard let send = noticeSender(urgent: false) else { return true }
        var body = notice
        if let health = latestManagerHealth, (0...1800).contains(clock().timeIntervalSince(health.sampledAt)),
           notice.hasPrefix("Morning briefing") || notice.hasPrefix("Evening briefing") {
            body += "\n" + health.overview
        }
        return await send(body)
    }
}

struct ManagerBriefingSlot: Equatable {
    let key: String
    let morning: Bool
    let weekly: Bool

    /// Pick one slot, including an evening slot just before midnight. The key
    /// uses calendar components so a repeated autumn hour cannot create a second delivery.
    static func due(_ state: ManagerState, now: Date, calendar: Calendar, config: BriefingConfig) -> Self? {
        guard state.mode == .active, config.enabled else { return nil }
        let today = calendar.startOfDay(for: now)
        for day in [today, calendar.date(byAdding: .day, value: -1, to: today)!] {
            for morning in [false, true] {
                let hour = morning ? state.morning : state.evening
                guard (0...23).contains(hour),
                      let slot = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day),
                      calendar.isDate(slot, inSameDayAs: day),
                      (0..<7200).contains(now.timeIntervalSince(slot)) else { continue }
                let date = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
                let key = "\(date.year!)-\(date.month!)-\(date.day!)-" + (morning ? "morning" : "evening")
                return Self(key: key, morning: morning, weekly: morning && date.weekday == config.weeklyDay)
            }
        }
        return nil
    }
}

extension SupervisorService {
    private typealias ScheduledNotice = (key: String, body: String, slot: ManagerBriefingSlot?)

    /// Local facts only. Does not read the API key or start a model call.
    func managerNotices(deliver: @Sendable (String) async -> Bool = { _ in true }) async throws -> [String] {
        guard !sendingManagerNotices else { return [] }
        sendingManagerNotices = true
        defer { sendingManagerNotices = false }
        var accepted = [String]()
        for notice in try scheduledNotices() {
            guard !Task.isCancelled else { break }
            if let slot = notice.slot, try !briefingStillDue(slot) { continue }
            if await deliver(notice.body), try claimNotice(notice.key) {
                accepted.append(notice.body)
            }
        }
        return accepted
    }

    /// The budget handoff can suspend after the local card appears. Check the
    /// exact slot on that card again, including on retries after late pairing.
    private func briefingStillDue(_ slot: ManagerBriefingSlot) throws -> Bool {
        let now = clock()
        let state = try ManagerJournal(store: sessions).read()
        guard ManagerBriefingSlot.due(state, now: now, calendar: calendar, config: config.briefings) == slot else { return false }
        let feed = SuggestionStore(store: sessions)
        return try !BriefingSchedule.Due.allCases.contains { due in
            try feed.isPutAway(.briefing, subject: due.rawValue, facts: slot.key, kinds: [.briefing], now: now)
        }
    }

    private func scheduledNotices() throws -> [ScheduledNotice] {
        let state = try ManagerJournal(store: sessions).read()
        guard state.mode == .active else { return [] }
        let now = clock()
        var notices = [ScheduledNotice]()
        let period = currentPeriod()
        let refused = (billingStop?.until ?? .distantPast) > now
        let spent = try period.map { try ledger.spent(in: $0) }
        if let period, let spent, config.enabled, let warning = config.effectiveWarnUSD,
           let stop = config.effectiveHardStopUSD, spent >= warning || refused {
            let stopped = spent >= stop || refused
            let key = (stopped ? "stop-" : "warning-") + String(Int(period.start.timeIntervalSince1970))
            if try !noticeExists(key) {
                let mode = stopped ? "Metered requests stopped." : "Only on-demand requests can run."
                notices.append((key, "Alfred’s budget · \(BudgetPolicy.usd(spent)) including reservations. \(mode)", nil))
            }
        }
        guard let slot = ManagerBriefingSlot.due(state, now: now, calendar: calendar, config: config.briefings),
              !briefingPutAway(now: now), try !noticeExists(slot.key) else { return notices }
        let waiting = try sessions.pendingDecisions().count
        let counts = Dictionary(grouping: state.jobs, by: \.phase)
        let active = state.jobs.filter { [.running, .dispatching, .review].contains($0.phase) }
        let blocked = state.jobs.filter { [.ownerHold, .blocked].contains($0.phase) }
        let title = slot.morning ? "Morning briefing" : "Evening briefing"
        var lines = [
            "\(waiting) pending decisions · \(blocked.count) assignments need attention.",
            "\(active.count) in progress · \(counts[.queued]?.count ?? 0) queued · \(counts[.complete]?.count ?? 0) complete.",
        ]
        if !blocked.isEmpty {
            lines.append("Check " + blocked.prefix(5).map { String($0.id.uuidString.prefix(8)) }.joined(separator: ", "))
        }
        if let period, let spent {
            lines.append("API estimate including reservations · \(BudgetPolicy.usd(spent)) this period.")
            lines += try ledger.forecast(period: period, now: now)
        }
        if slot.weekly {
            let week = calendar.date(byAdding: .day, value: -7, to: now)!
            let total = try ledger.spent(in: DateInterval(start: week, end: now))
            lines.append("Last seven days · \(BudgetPolicy.usd(total)) in API charges and reservations.")
        }
        let fact = SuggestionFact(
            kind: .briefing, subject: slot.weekly ? "weekly" : "daily", projectPath: nil,
            title: title, detail: lines.joined(separator: " "), urgency: .info, facts: slot.key, action: .none)
        // Publish to Suggestions once. A failed Telegram handoff retries the
        // current facts only while this slot is due, without reposting the card.
        let local = "feed-" + slot.key
        if try !noticeExists(local) {
            let feed = SuggestionStore(store: sessions)
            try feed.post(fact, now: now)
            try feed.retire(kinds: [.briefing], keeping: [fact.id], now: now)
            _ = try claimNotice(local)
            pushChangedFeeds()
        }
        notices.append((slot.key, ([title] + lines).joined(separator: "\n"), slot))
        return notices
    }

    private func noticeExists(_ key: String) throws -> Bool {
        try sessions.withDatabase { db in
            try db.execute("CREATE TABLE IF NOT EXISTS manager_notices (slot TEXT PRIMARY KEY) STRICT")
            return try !db.query("SELECT 1 FROM manager_notices WHERE slot=?", [.text(key)]) { $0.int(0) }.isEmpty
        }
    }

    private func claimNotice(_ key: String) throws -> Bool {
        return try sessions.withDatabase { db in
            try !db.query("INSERT OR IGNORE INTO manager_notices VALUES (?) RETURNING 1", [.text(key)]) { $0.int(0) }.isEmpty
        }
    }
}

extension SupervisorStore {
    /// Linear projection of settled charges. Reservations are shown separately in the total.
    func forecast(period: DateInterval, now: Date) throws -> [String] {
        let elapsed = now.timeIntervalSince(period.start)
        guard elapsed >= 86400 else { return [] }
        let factor = period.duration / elapsed
        return try store.withDatabase { db in
            try db.query("""
                SELECT kind, SUM(charged_usd) FROM supervisor_runs
                WHERE started_at >= ? AND started_at < ? AND charged_usd > 0
                GROUP BY kind ORDER BY SUM(charged_usd) DESC LIMIT 8
                """, [.real(period.start.timeIntervalSince1970), .real(now.timeIntervalSince1970)]) { row in
                    let kind = try SupervisorRunKind(rawValue: row.text(0))?.rawValue ?? "Other"
                    return "\(kind) · \(BudgetPolicy.usd(row.real(1) * factor)) projected this period."
                }
        }
    }
}
